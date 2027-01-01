import AppKit
import SnapCore

/// The rest of the screen edge (AirDrops, another folder, peeking, keeping, several files at once),
/// a saved frame with an app that is gone, and looking into and taking files out of a folder.
extension DemoDriver {
    private var shelf: URL { home.appendingPathComponent("Pictures/LiquidSnap") }
    private static var extraFolder: URL { FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Documents/Extra") }

    /// Settings and a saved frame for the next copy to start with.
    static func prepareEdge() {
        var p = Preferences()
        p.catchAirDrops = true; p.extraShelfFolder = extraFolder.path; p.dockOnRest = false
        try? FileManager.default.createDirectory(at: extraFolder, withIntermediateDirectories: true)
        UserDefaults.standard.set(p.encoded(), forKey: "preferences")
        let visible = CGRect(x: 0, y: 25, width: 1920, height: 970)
        let group = SnapGroup(key: 1, frame: CGRect(x: 200, y: 140, width: 420, height: 460), gap: 10)
            .adding(2, size: CGSize(width: 420, height: 460), to: 1, edge: .right, visible: visible)?
            .adding(3, size: CGSize(width: 420, height: 460), to: 2, edge: .right, visible: visible)
        guard let group else { return }
        FrameStore().save(SavedFrame(name: "Office", group: group, visible: visible, apps: [
            1: ("com.apple.TextEdit", "TextEdit"), 2: ("com.example.gone", "Gone"), 3: ("com.apple.Terminal", "Terminal"),
        ]))
    }

    func edge() async {
        _ = started
        letGoOfModifiers()
        guard let finder = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first?.processIdentifier else { check(false, "test setup: Finder"); return }
        await AXQueues.run(pid: finder) { for w in AXWindow.windows(pid: finder, appName: "Finder") where w.windowID != nil { w.setMinimized(true) } }
        await move(to: CGPoint(x: 900, y: 700), seconds: 0.3)
        await pause(2500)
        await landing()
        await keeping()
        await missingApp()
        await intoFolder(finder)
    }

    private func picture(_ url: URL, _ shade: CGFloat) -> Bool {
        guard let image = try? PhotoEdits.draw(CGSize(width: 900, height: 600), opaque: true, { c in
            c.setFillColor(CGColor(srgbRed: shade, green: 0.5, blue: 1 - shade, alpha: 1)); c.fill(CGRect(x: 0, y: 0, width: 900, height: 600))
        }), let data = try? PhotoEdits.data(image, .png, quality: 1) else { return false }
        return (try? data.write(to: url)) != nil
    }

    private func appears(_ url: URL, within ms: Int = 8000) async -> Bool {
        for _ in 0..<(ms / 100) { if FileManager.default.fileExists(atPath: url.path) { return true }; await pause(100) }
        return false
    }

    private func landing() async {
        let fm = FileManager.default, downloads = home.appendingPathComponent("Downloads"), temporary = fm.temporaryDirectory
        for name in ["Beach.png", "Plain.png", "Poster.png"] { for f in [shelf, downloads, Self.extraFolder] { try? fm.removeItem(at: f.appendingPathComponent(name)) } }

        // macOS marks what arrives by AirDrop like this.
        let beach = temporary.appendingPathComponent("Beach.png"), mark = Data("0081;65a1b2c3;sharingd;5B7C8A90-0000-4000-8000-000000000001".utf8)
        guard picture(beach, 0.8), picture(downloads.appendingPathComponent("Plain.png"), 0.1),
              mark.withUnsafeBytes({ setxattr(beach.path, "com.apple.quarantine", $0.baseAddress, mark.count, 0, 0) }) == 0,
              (try? fm.moveItem(at: beach, to: downloads.appendingPathComponent("Beach.png"))) != nil else { check(false, "test setup: a file marked as an AirDrop"); return }
        check(await appears(shelf.appendingPathComponent("Beach.png")), "a file marked as an AirDrop moves from Downloads to the edge")
        var peeked = false
        for _ in 0..<15 { if await elements(kAXImageRole).contains(where: { $0.label == "Beach.png" }) { peeked = true; break }; await pause(150) }
        check(peeked, "and peeks out")
        check(fm.fileExists(atPath: downloads.appendingPathComponent("Plain.png").path), "an ordinary download stays where it is")
        await pause(6000)
        check(await elements(kAXImageRole).isEmpty, "the peek goes away by itself")

        let poster = temporary.appendingPathComponent("Poster.png"), words = Self.extraFolder.appendingPathComponent("List.txt")
        guard picture(poster, 0.4), (try? Data("eggs".utf8).write(to: words)) != nil,
              (try? fm.moveItem(at: poster, to: Self.extraFolder.appendingPathComponent("Poster.png"))) != nil else { check(false, "test setup: the other folder"); return }
        check(await appears(shelf.appendingPathComponent("Poster.png")), "a picture saved in the other folder moves too")
        check(fm.fileExists(atPath: words.path), "a text file there doesn't")
        try? fm.removeItem(at: downloads.appendingPathComponent("Plain.png"))
        await pause(6500)
        await takePeek()
    }

    private func takePeek() async {
        let fm = FileManager.default, desktop = home.appendingPathComponent("Desktop/Ticket.png"), made = fm.temporaryDirectory.appendingPathComponent("Ticket.png")
        for u in [desktop, made, shelf.appendingPathComponent("Ticket.png")] { try? fm.removeItem(at: u) }
        guard picture(made, 0.95), (try? fm.moveItem(at: made, to: Self.extraFolder.appendingPathComponent("Ticket.png"))) != nil else { check(false, "test setup: a third picture"); return }
        defer { for u in [desktop, shelf.appendingPathComponent("Ticket.png")] { try? fm.removeItem(at: u) } }
        var peek: CGRect?
        for _ in 0..<50 where peek == nil { await pause(150); peek = await item("Ticket.png") }
        await pause(500) // It springs out.
        peek = await item("Ticket.png") ?? peek
        guard let peek else { check(false, "the third picture peeks out"); return }
        await move(to: CGPoint(x: peek.midX, y: peek.midY), seconds: 0.4)
        await pause(200)
        if await item("Ticket.png") == nil { say("      the peek was over before the pointer got there") }
        await carry(to: CGPoint(x: 1500, y: 880), seconds: 1.0)
        check(await appears(desktop, within: 4000), "a picture can be dragged out while it peeks")
        await pause(1500)
    }

    private func openEdge() async {
        let middle = NSScreen.screens[0].frame.height / 2
        await move(to: CGPoint(x: 300, y: middle), seconds: 0.3)
        await move(to: CGPoint(x: 0, y: middle), seconds: 0.4)
        await pause(1800)
    }
    private func item(_ name: String) async -> CGRect? { await elements(kAXImageRole).first { $0.label == name }?.frame }

    private func keeping() async {
        await openEdge()
        if let a = await item("Beach.png"), let b = await item("Poster.png") { check(abs(a.midY - b.midY) < 2, "two pictures are side by side: \(a) \(b)") }
        guard let beach = await item("Beach.png") else { check(false, "both are at the edge: \(await elements(kAXImageRole).map(\.label))"); return }
        await move(to: CGPoint(x: beach.midX, y: beach.midY), seconds: 0.4); await pause(300)
        await doubleTap(); await pause(1500)
        check(await buttonNamed("Make Smaller") != nil, "double-tapping Option on one shows what can be done to it: \(await buttons().map(\.label))")
        await key(53); await pause(900)
        await openEdge()
        await move(to: CGPoint(x: beach.midX, y: beach.midY), seconds: 0.4); await pause(300)
        await rightClick(); await pause(900)
        await type("keep"); await pause(250); await key(36); await pause(1000)
        check(await elements(kAXStaticTextRole).contains { $0.label == "Kept" }, "Keep puts a file in its own row at the top: \(await elements(kAXStaticTextRole).map(\.label))")

        guard let a = await item("Beach.png"), let b = await item("Poster.png") else { check(false, "the shelf grows, so both files are still shown"); return }
        await click(a); await pause(400)
        command = true
        await click(b); await pause(400)
        command = false
        await key(8, "c", .maskCommand); letGoOfModifiers(); await pause(500)
        let copied = (NSPasteboard.general.readObjects(forClasses: [NSURL.self]) as? [URL] ?? []).map(\.lastPathComponent)
        check(Set(copied) == ["Beach.png", "Poster.png"], "Command-click chooses several, Command-C copies them: \(copied)")
        await key(51, nil, .maskCommand); letGoOfModifiers(); await pause(1800)
        let gone = ["Beach.png", "Poster.png"].allSatisfy { !FileManager.default.fileExists(atPath: shelf.appendingPathComponent($0).path) }
        check(gone, "Command-Delete puts them in the Trash")
        await move(to: CGPoint(x: 900, y: 700), seconds: 0.4); await pause(1500)
    }

    private func missingApp() async {
        guard let main = await window(of: "TextEdit"), let second = await window(of: "Terminal") else { check(false, "test setup: TextEdit and Terminal"); return }
        await openEdge()
        guard let b = await buttonNamed("Office") else { check(false, "test setup: the frame is at the edge: \(await buttons().map(\.label))"); return }
        await click(b)
        var joined = false
        for _ in 0..<40 {
            await pause(250)
            if let m = frame(main), let s = frame(second), abs(s.minX - m.maxX - 10) <= 3, abs(s.minY - m.minY) <= 3 { joined = true; break }
        }
        check(joined, "a frame with an app that is gone opens the others, side by side: \(frame(main) ?? .null) \(frame(second) ?? .null)")
        await move(to: CGPoint(x: 1300, y: 800), seconds: 0.4); await pause(4000)
    }

    /// A clear window of an app that isn't Finder.
    private func overlay(at r: CGRect) -> NSWindow {
        let window = NSWindow(contentRect: ScreenSpace(primaryHeight: NSScreen.screens[0].frame.height).flip(r), styleMask: .borderless, backing: .buffered, defer: false)
        window.isOpaque = false; window.backgroundColor = .clear; window.hasShadow = false
        window.isReleasedWhenClosed = false; window.ignoresMouseEvents = true
        window.orderFrontRegardless()
        return window
    }

    /// Edits a file without leaving the columns.
    private func editInside(_ folder: URL, _ sketch: CGRect) async {
        let made = folder.appendingPathComponent("Sketch copy.png")
        await move(to: CGPoint(x: sketch.midX, y: sketch.midY), seconds: 0.3); await pause(400)
        await doubleTap(); await pause(1500)
        var tool = await buttonNamed("Make Smaller"), row = await buttonNamed("Plan.txt")
        check(tool != nil && row != nil, "double-tapping Option on a file in a column opens its edits beside it: \(await buttons().map(\.label))")
        await key(53); await pause(1000)
        tool = await buttonNamed("Make Smaller"); row = await buttonNamed("Plan.txt")
        check(tool == nil && row != nil, "Escape closes the edits and leaves the columns")
        await doubleTap(); await pause(1500)
        await type("dup"); await pause(500); await key(36)
        check(await appears(made), "an edit there makes its file")
        check(await becomes { await buttonNamed("Sketch copy.png") != nil }, "which shows in the column: \(await buttons().map(\.label))")
        if let undo = await restingButton("Undo", wait: { await pause($0) }) {
            await click(undo)
            let isGone = await becomes { !FileManager.default.fileExists(atPath: made.path) }
            check(isGone, "Undo takes it away again")
            let isOut = await becomes {
                let copy = await buttonNamed("Sketch copy.png"), other = await buttonNamed("Plan.txt")
                return copy == nil && other != nil
            }
            check(isOut, "also from the column, which stays: \(await buttons().map(\.label))")
        } else { check(false, "the note offers Undo") }
        if let plan = await buttonNamed("Plan.txt") { await move(to: CGPoint(x: plan.midX, y: plan.midY), seconds: 0.4) }
        await pause(800)
    }

    private func intoFolder(_ finder: pid_t) async {
        let fm = FileManager.default, desktop = home.appendingPathComponent("Desktop"), papers = desktop.appendingPathComponent("Papers")
        let taken = desktop.appendingPathComponent("Plan.txt")
        for u in [papers, taken] { try? fm.removeItem(at: u) }
        guard (try? fm.createDirectory(at: papers, withIntermediateDirectories: true)) != nil,
              (try? Data("The plan".utf8).write(to: papers.appendingPathComponent("Plan.txt"))) != nil, picture(papers.appendingPathComponent("Sketch.png"), 0.6) else { check(false, "test setup: a folder"); return }
        defer { for u in [papers, taken] { try? fm.removeItem(at: u) } }
        await pause(3000)
        var place = await desktopIcon("Papers", finder)
        for _ in 0..<5 where place == nil { await pause(1000); place = await desktopIcon("Papers", finder) }
        guard let icon = place else { check(false, "test setup: the folder shows on the desktop"); return }
        // Something that only draws over the desktop, as desktop pets do.
        let pet = overlay(at: icon.insetBy(dx: -60, dy: -60))
        await pause(800)
        await move(to: CGPoint(x: icon.midX, y: icon.midY), seconds: 0.5); await pause(400)
        await doubleTap(); await pause(1600)
        let found = await buttonNamed("Sketch.png")
        check(found != nil, "the folder opens in a column, also under another app's see-through window: \(await buttons().map(\.label))")
        pet.orderOut(nil)
        guard let sketch = found else { return }
        await click(sketch); await pause(600)
        let before = Set(windows().map(\.id))
        func preview() -> CGSize? { windows().first { !before.contains($0.id) && $0.size.width > 250 && $0.size.height > 200 }?.size }
        await key(49, " "); await pause(2000)
        check(preview() != nil, "Space looks at a file in a folder: \(preview() ?? .zero)")
        await key(49, " "); await pause(1500)
        check(await becomes { preview() == nil }, "and again puts it away")
        await editInside(papers, sketch)
        guard let plan = await buttonNamed("Plan.txt") else { check(false, "the column is still there"); return }
        await move(to: CGPoint(x: plan.midX, y: plan.midY), seconds: 0.4)
        await carry(to: CGPoint(x: 1500, y: 880))
        check(await appears(taken, within: 4000) && !fm.fileExists(atPath: papers.appendingPathComponent("Plan.txt").path), "dragging a file out of the folder moves it to the desktop")
        await pause(1500)
    }
}
