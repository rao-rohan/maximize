import AppKit
import AVFoundation
import PDFKit
import SnapCore

/// The editors that need a hand on them: signature, private details, timeline; then the share menu
/// and Quick Look. Works on made-up files on the desktop, and checks the files that come out.
extension DemoDriver {
    func editors() async {
        _ = started
        letGoOfModifiers()
        let desktop = home.appendingPathComponent("Desktop")
        let paper = desktop.appendingPathComponent("Agreement.pdf"), film = desktop.appendingPathComponent("Film.mov")
        do {
            try EditCheck.letter(paper)
            try await EditCheck.movie(film, size: CGSize(width: 640, height: 360), seconds: 6, sound: nil)
        } catch { check(false, "test setup: the files: \(error)"); return }
        guard let finder = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first?.processIdentifier else { check(false, "test setup: Finder"); return }
        await AXQueues.run(pid: finder) { for w in AXWindow.windows(pid: finder, appName: "Finder") where w.windowID != nil { w.setMinimized(true) } }
        await pause(3000)
        let made = { (stem: String) in
            ((try? FileManager.default.contentsOfDirectory(at: desktop, includingPropertiesForKeys: nil)) ?? [])
                .first { $0.lastPathComponent.hasPrefix(stem) && $0.lastPathComponent != paper.lastPathComponent && $0.lastPathComponent != film.lastPathComponent }
        }

        await signing(paper, finder, made)
        await hiding(paper, finder, made)
        await trimming(film, finder, made)
        await animating(film, finder, made)
        await sharing(paper, finder)
        for file in [paper, film] { try? FileManager.default.removeItem(at: file) }
        await quickLook()
    }

    /// Rests on a file on the desktop and opens one of its tools.
    private func open(_ tool: String, on file: URL, _ finder: pid_t) async -> Bool {
        let name = file.lastPathComponent
        guard let icon = await desktopIcon(name, finder) else { check(false, "test setup: \(name) shows on the desktop"); return false }
        await move(to: CGPoint(x: icon.midX, y: icon.midY), seconds: 0.5)
        await pause(400)
        await doubleTap()
        await pause(1500)
        await type(String(tool.prefix(4)).lowercased())
        await pause(700)
        guard let row = await buttonNamed(tool) else { check(false, "\(name) offers \(tool): \(await buttons().map(\.label))"); return false }
        await click(row)
        await pause(1500)
        return true
    }

    func desktopIcon(_ name: String, _ finder: pid_t) async -> CGRect? {
        let stem = (name as NSString).deletingPathExtension
        return await AXQueues.run(pid: finder) {
            func walk(_ e: AXUIElement, _ depth: Int) -> CGRect? {
                let title = (try? AXWindow.copy(e, "AXFilename")) as? String ?? (try? AXWindow.copy(e, kAXTitleAttribute)) as? String
                if title == name || title == stem, let f = try? AXWindow.frame(of: e) { return f }
                guard depth < 8 else { return nil }
                for c in (try? AXWindow.copy(e, kAXChildrenAttribute)) as? [AXUIElement] ?? [] { if let f = walk(c, depth + 1) { return f } }
                return nil
            }
            return walk(AXUIElementCreateApplication(finder), 0)
        }
    }

    /// Where an editor's canvas is, worked out from its two buttons. Waits until they rest.
    private func canvas(_ size: CGSize) async -> CGRect? {
        var last = CGRect.null
        for _ in 0..<20 {
            let all = await buttons()
            if let done = all.first(where: { $0.label == "Done" })?.frame, let cancel = all.first(where: { $0.label == "Cancel" })?.frame {
                if done == last {
                    let left = cancel.minX - 18, right = done.maxX + 18, bottom = done.maxY + 8
                    return CGRect(x: (left + right - size.width) / 2, y: bottom - 82 - size.height, width: size.width, height: size.height)
                }
                last = done
            }
            await pause(250)
        }
        return nil
    }

    private func stroke(_ points: [CGPoint], in r: CGRect) async {
        func at(_ p: CGPoint) -> CGPoint { CGPoint(x: r.minX + p.x * r.width, y: r.minY + p.y * r.height) }
        guard let first = points.first else { return }
        await move(to: at(first), seconds: 0.4)
        await press()
        for p in points.dropFirst() { let q = at(p); await drag(by: CGPoint(x: q.x - cursor.x, y: q.y - cursor.y), seconds: 0.25) }
        await pause(150)
        await release()
        await pause(300)
    }

    private func finish() async {
        if let done = await buttonNamed("Done") { await click(done) } else { check(false, "the editor has a Done button") }
    }

    /// Waits for a new file whose name starts so.
    private func result(_ stem: String, _ made: (String) -> URL?) async -> URL? {
        for _ in 0..<60 { if let u = made(stem) { await pause(600); return u }; await pause(250) }
        return nil
    }

    private static let page = CGSize(width: 355, height: 460) // A letter page, as `EditorView.fit` sizes it.

    private func signing(_ paper: URL, _ finder: pid_t, _ made: (String) -> URL?) async {
        guard await open("Sign…", on: paper, finder) else { return }
        guard let pad = await canvas(CGSize(width: 320, height: 130)) else { check(false, "the first time, it asks for a signature: \(await buttons().map(\.label))"); return }
        await stroke([CGPoint(x: 0.1, y: 0.7), CGPoint(x: 0.3, y: 0.2), CGPoint(x: 0.45, y: 0.8), CGPoint(x: 0.6, y: 0.3), CGPoint(x: 0.9, y: 0.6)], in: pad)
        await finish()
        await pause(1500)
        guard let sheet = await canvas(Self.page) else { check(false, "then shows it on the page"); return }
        // From where it starts, near the bottom right, up to the middle of the page.
        await stroke([CGPoint(x: 0.7, y: 0.82), CGPoint(x: 0.4, y: 0.5)], in: sheet)
        await finish()
        guard let signed = await result("Agreement signed", made) else { check(false, "signing makes a new file"); return }
        let ink = Self.ink(signed, CGRect(x: 0.2, y: 0.4, width: 0.45, height: 0.2)), before = Self.ink(paper, CGRect(x: 0.2, y: 0.4, width: 0.45, height: 0.2))
        check(ink > before + 100, "the drawn signature is where it was dragged to: \(before) then \(ink) dark points")
        check(PDFDocument(url: signed)?.string?.contains("Agreement") == true, "and the text is still text")
        try? FileManager.default.removeItem(at: signed)
        await pause(6000)
    }

    /// Dark points within a part of the first page, given in fractions from the top left.
    private static func ink(_ file: URL, _ part: CGRect) -> Int {
        guard let document = PDFDocument(url: file), let page = document.page(at: 0), let image = try? PDFEdits.image(page, scale: 1) else { return 0 }
        withExtendedLifetime(document) {}
        let w = image.width, h = image.height
        var pixels = [UInt8](repeating: 255, count: w * h)
        guard let c = CGContext(data: &pixels, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return 0 }
        c.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        var n = 0
        for y in Int(part.minY * CGFloat(h))..<Int(part.maxY * CGFloat(h)) {
            for x in Int(part.minX * CGFloat(w))..<Int(part.maxX * CGFloat(w)) where pixels[y * w + x] < 128 { n += 1 }
        }
        return n
    }

    private func hiding(_ paper: URL, _ finder: pid_t, _ made: (String) -> URL?) async {
        guard await open("Hide Private Details", on: paper, finder) else { return }
        guard let sheet = await canvas(Self.page) else { check(false, "private details opens the page: \(await buttons().map(\.label))"); return }
        // One more, over an empty part of the page.
        let corner = CGRect(x: 0.15, y: 0.6, width: 0.3, height: 0.1)
        await stroke([corner.origin, CGPoint(x: corner.maxX, y: corner.maxY)], in: sheet)
        await finish()
        guard let safe = await result("Agreement", made) else { check(false, "hiding makes a new file"); return }
        let text = PDFDocument(url: safe)?.string ?? ""
        check(!text.contains("emma@"), "the address it found is gone from the copy")
        let total = 612 * 792 * Double(corner.width * corner.height), dark = Double(Self.ink(safe, corner))
        check(dark > total * 0.85, "and the part covered by hand is black: \(Int(dark / total * 100))%")
        check(PDFDocument(url: paper)?.string?.contains("emma@") == true, "the original is as it was")
        try? FileManager.default.removeItem(at: safe)
        await pause(6000)
    }

    private func trimming(_ film: URL, _ finder: pid_t, _ made: (String) -> URL?) async {
        guard await open("Trim…", on: film, finder) else { return }
        guard let all = await canvas(CGSize(width: 360, height: 262)) else { check(false, "trimming opens the timeline: \(await buttons().map(\.label))"); return }
        let track = CGRect(x: all.minX, y: all.maxY - 48, width: all.width, height: 48)
        await stroke([CGPoint(x: 0.02, y: 0.5), CGPoint(x: 0.25, y: 0.5)], in: track)
        await stroke([CGPoint(x: 0.98, y: 0.5), CGPoint(x: 0.75, y: 0.5)], in: track)
        await finish()
        guard let short = await result("Film", made) else { check(false, "trimming makes a new file"); return }
        let seconds = (try? await MediaEdits.seconds(short)) ?? 0
        check(abs(seconds - 3) < 0.3, String(format: "both ends dragged in by a quarter leave half of 6 s: %.2f s", seconds))
        try? FileManager.default.removeItem(at: short)
        await pause(6000)
    }

    private func animating(_ film: URL, _ finder: pid_t, _ made: (String) -> URL?) async {
        guard await open("Animated GIF…", on: film, finder) else { return }
        guard let all = await canvas(CGSize(width: 360, height: 262)) else { check(false, "the GIF tool opens the timeline: \(await buttons().map(\.label))"); return }
        let track = CGRect(x: all.minX, y: all.maxY - 48, width: all.width, height: 48)
        // It starts with five of the six seconds.
        await stroke([CGPoint(x: 5.0 / 6 - 0.01, y: 0.5), CGPoint(x: 1.0 / 3, y: 0.5)], in: track)
        await finish()
        guard let gif = await result("Film", made) else { check(false, "the GIF tool makes a new file"); return }
        var count = 0
        for _ in 0..<40 where count < 2 { await pause(250); count = CGImageSourceCreateWithURL(gif as CFURL, nil).map(CGImageSourceGetCount) ?? 0 }
        check(gif.pathExtension == "gif" && (20...28).contains(count), "two seconds become an animated GIF: \(count) pictures, \(gif.lastPathComponent)")
        try? FileManager.default.removeItem(at: gif)
        await pause(6000)
    }

    /// Windows on any level, by who owns them. Menus and system panels are above the ordinary ones.
    func windows() -> [(id: UInt32, owner: String, size: CGSize)] {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return list.compactMap { info in
            guard let id = info[kCGWindowNumber as String] as? UInt32, let owner = info[kCGWindowOwnerName as String] as? String,
                  let b = info[kCGWindowBounds as String] as? [String: Any], let r = CGRect(dictionaryRepresentation: b as CFDictionary) else { return nil }
            return (id, owner, r.size)
        }
    }

    private func sharing(_ paper: URL, _ finder: pid_t) async {
        let before = Set(windows().map(\.id))
        guard await open("Share…", on: paper, finder) else { return }
        // The tool's own panel is one of them, so more than that has to be new. macOS can take
        // seconds to fill its menu.
        var new = windows()
        for _ in 0..<40 {
            new = windows().filter { !before.contains($0.id) && $0.size.width > 100 && $0.size.height > 60 }
            if new.count >= 2 { break }
            await pause(250)
        }
        await pause(1500)
        check(new.count >= 2, "Share opens the system's share menu: \(new.map { "\($0.owner) \($0.size)" })")
        // Closes the menu, clears what was typed, closes the panel.
        for _ in 0..<3 { await key(53); await pause(900) }
        check(await buttons().isEmpty, "Escape closes it again: \(await buttons().map(\.label))")
        await move(to: CGPoint(x: 900, y: 980), seconds: 0.4); await pause(1200)
    }

    private func quickLook() async {
        let folder = home.appendingPathComponent("Pictures/LiquidSnap"), picture = folder.appendingPathComponent("Look.png")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        guard let image = try? PhotoEdits.draw(CGSize(width: 1200, height: 800), opaque: true, { c in
            c.setFillColor(CGColor(srgbRed: 0.2, green: 0.6, blue: 0.5, alpha: 1)); c.fill(CGRect(x: 0, y: 0, width: 1200, height: 800))
        }), let data = try? PhotoEdits.data(image, .png, quality: 1), (try? data.write(to: picture)) != nil else { check(false, "test setup: a picture"); return }
        defer { try? FileManager.default.removeItem(at: picture) }
        await pause(6000)
        let middle = NSScreen.screens[0].frame.height / 2
        await move(to: CGPoint(x: 300, y: middle), seconds: 0.3)
        await move(to: CGPoint(x: 0, y: middle), seconds: 0.4)
        await pause(1800)
        guard let item = await elements(kAXImageRole).first(where: { $0.label == "Look.png" }) else { check(false, "test setup: the picture is at the edge: \(await elements(kAXImageRole).map(\.label))"); return }
        await click(item.frame)
        await pause(600)
        let before = Set(windows().map(\.id))
        func preview() -> CGSize? { windows().first { !before.contains($0.id) && $0.size.width > 250 && $0.size.height > 200 }?.size }
        await key(49, " ")
        await pause(2000)
        check(preview() != nil, "Space looks at the chosen picture: \(preview() ?? .zero)")
        await key(49, " ")
        await pause(1500)
        check(await becomes { preview() == nil }, "and again puts it away")
        await move(to: CGPoint(x: 900, y: middle), seconds: 0.4)
        await pause(1500)
    }
}
