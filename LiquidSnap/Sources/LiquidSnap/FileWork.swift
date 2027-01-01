import AppKit
import SnapCore

/// Moves and copies files, never over an existing one, and offers to undo it.
@MainActor
enum FileWork {
    struct Step: Sendable { let from: URL; let to: URL; let copied: Bool }

    nonisolated static func free(_ name: String, in folder: URL) -> URL {
        folder.appendingPathComponent(FileNames.free(name) { FileManager.default.fileExists(atPath: folder.appendingPathComponent($0).path) })
    }

    nonisolated static func place(_ files: [URL], in folder: URL, copy: Bool) -> (steps: [Step], failed: Int) {
        var steps: [Step] = [], failed = 0
        let fm = FileManager.default
        for file in files {
            // Already there: nothing to do.
            if !copy, file.deletingLastPathComponent().standardizedFileURL == folder.standardizedFileURL { continue }
            // A folder can't go inside itself.
            if (folder.standardizedFileURL.path + "/").hasPrefix(file.standardizedFileURL.path + "/") { failed += 1; continue }
            let to = free(file.lastPathComponent, in: folder)
            do {
                if copy { try fm.copyItem(at: file, to: to) } else { try fm.moveItem(at: file, to: to) }
                steps.append(Step(from: file, to: to, copied: copy))
            } catch { failed += 1 }
        }
        return (steps, failed)
    }

    static func undo(_ steps: [Step]) {
        Task.detached {
            for s in steps.reversed() {
                if s.copied { try? FileManager.default.trashItem(at: s.to, resultingItemURL: nil) }
                else if !FileManager.default.fileExists(atPath: s.from.path) { try? FileManager.default.moveItem(at: s.to, to: s.from) }
            }
        }
    }

    static func placeAndTell(_ files: [URL], in folder: URL, copy: Bool, look: Look) async {
        let result = await Task.detached { place(files, in: folder, copy: copy) }.value
        let name = FileManager.default.displayName(atPath: folder.path)
        guard let first = result.steps.first else {
            if result.failed > 0 { Note.show(String(localized: "Couldn’t put it in “\(name)”"), look: look) }
            return
        }
        let what = result.steps.count == 1 ? "“\(first.to.lastPathComponent)”" : String(localized: "\(result.steps.count) items")
        let text = copy ? String(localized: "Copied \(what) to “\(name)”") : String(localized: "Moved \(what) to “\(name)”")
        Note.show(text, look: look, actions: [
            (String(localized: "Undo"), { undo(result.steps) }),
            (String(localized: "Show in Finder"), { NSWorkspace.shared.activateFileViewerSelecting(result.steps.map(\.to)) }),
        ], seconds: 7)
    }
}

/// What Finder or the Dock shows at a point, through Accessibility.
enum FinderItem {
    /// Finder's or the Dock's own element at a point. The system-wide question fails on macOS 26
    /// while something is being dragged, so this asks the app whose window is there.
    private static func element(at p: CGPoint) -> AXUIElement? {
        func ask(_ pid: pid_t) -> AXUIElement? {
            let app = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(app, 0.5)
            var found: AXUIElement?
            AXUIElementCopyElementAtPosition(app, Float(p.x), Float(p.y), &found)
            return found
        }
        if let dock = DockIcons.pid, let item = ask(dock), let role = (try? AXWindow.copy(item, kAXRoleAttribute)) as? String, role == kAXDockItemRole { return item }
        guard let finder = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first?.processIdentifier else { return nil }
        // Where no window is, there is the desktop.
        if let top = topWindow(at: p), top.pid != finder { return nil }
        return ask(finder)
    }

    /// The window a person would say is there. Overlays that only draw over the desktop don't count.
    private static func topWindow(at p: CGPoint) -> ListedWindow? { ListedWindow.current().first { $0.frame.contains(p) && ($0.appName == "Finder" || !isSeeThrough($0, at: p)) } }

    /// Whether a window is only laid over others, as desktop pets and screen decorations are. The
    /// window list can't tell. But such a window is of no kind macOS knows and has nothing in it at
    /// this point, while the unusual windows of real apps have their controls there.
    private static func isSeeThrough(_ w: ListedWindow, at p: CGPoint) -> Bool {
        let known = [kAXStandardWindowSubrole, kAXDialogSubrole, kAXSystemDialogSubrole, kAXFloatingWindowSubrole, kAXSystemFloatingWindowSubrole]
        let app = AXUIElementCreateApplication(w.pid)
        AXUIElementSetMessagingTimeout(app, 0.25)
        var found: AXUIElement?
        switch AXUIElementCopyElementAtPosition(app, Float(p.x), Float(p.y), &found) {
        case .success:
            guard let found else { return true }
            let role = (try? AXWindow.copy(found, kAXRoleAttribute)) as? String
            if role == kAXApplicationRole { return true } // The app, but none of its windows.
            let subrole = (try? AXWindow.copy(found, kAXSubroleAttribute)) as? String
            if role == kAXWindowRole, !known.contains(subrole ?? "") { return true }
            Log.note("a window is in the way: \(role ?? "no role"), \(subrole ?? "no subrole")")
            return false
        case .noValue: return true // It says itself that nothing is there.
        case let error:
            // An app that answers, only not about this point, has nothing there. One that doesn't
            // answer at all may well have a window there.
            if error == .notImplemented, (try? AXWindow.copy(app, kAXRoleAttribute)) as? String == kAXApplicationRole { return true }
            Log.note("a window is in the way and doesn't say what it is: \(error.rawValue)")
            return false
        }
    }

    /// Blocks on the app under the pointer, so call it on an AX queue.
    static func url(at p: CGPoint) -> (url: URL, frame: CGRect)? {
        guard var e = element(at: p) else { return nil }
        let start = e
        for _ in 0..<4 {
            AXUIElementSetMessagingTimeout(e, AXWindow.messagingTimeout)
            let role = (try? AXWindow.copy(e, kAXRoleAttribute)) as? String
            if role == kAXWindowRole || role == kAXScrollAreaRole || role == kAXListRole || role == kAXOutlineRole { break }
            if let hit = link(e) { return hit }
            if role == kAXRowRole { // List view: the name's cell has the address.
                for cell in children(e) { for inner in [cell] + children(cell) { if let hit = link(inner) { return (hit.url, (try? AXWindow.frame(of: e)) ?? hit.frame) } } }
            }
            guard let up = AXWindow.related(e, kAXParentAttribute) else { break }
            e = up
        }
        // The sidebar shows only names.
        guard let name = (try? AXWindow.copy(start, kAXValueAttribute)) as? String ?? (try? AXWindow.copy(start, kAXTitleAttribute)) as? String,
              let frame = try? AXWindow.frame(of: start), let place = place(named: name) else { return nil }
        return (place, frame)
    }

    /// The folders in the Finder window at a point, as far as Finder names them in time.
    struct Nearby {
        let window: CGRect?
        let folders: [(url: URL, frame: CGRect)]
        /// What lay over that window without hiding it.
        let over: Set<WindowKey>
        /// Nil as well if another window is there now, or this one has moved.
        func folder(at p: CGPoint) -> (url: URL, frame: CGRect)? {
            guard let hit = folders.first(where: { $0.frame.contains(p) }), ListedWindow.current().first(where: { $0.frame.contains(p) && !over.contains($0.key) })?.frame == window else { return nil }
            return hit
        }
    }
    static func nearby(_ p: CGPoint) -> Nearby? {
        let end = ProcessInfo.processInfo.systemUptime + 0.5
        guard let finder = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first?.processIdentifier else { return nil }
        let window = topWindow(at: p)
        let over = ListedWindow.current().prefix { $0.key != window?.key }.filter { $0.frame.contains(p) }.map(\.key)
        if let window, window.pid != finder { return nil }
        guard var list = element(at: p) else { return nil }
        for _ in 0..<8 {
            AXUIElementSetMessagingTimeout(list, AXWindow.messagingTimeout)
            let role = (try? AXWindow.copy(list, kAXRoleAttribute)) as? String
            if role == kAXListRole || role == kAXOutlineRole { break }
            guard let up = AXWindow.related(list, kAXParentAttribute) else { return nil }
            list = up
        }
        var found: [(url: URL, frame: CGRect)] = [], next = children(list).map { ($0, 0) }
        while !next.isEmpty, found.count < 200, ProcessInfo.processInfo.systemUptime < end {
            let (e, depth) = next.removeFirst()
            if let hit = link(e) { found.append(hit) }
            else if (try? AXWindow.copy(e, kAXRoleAttribute)) as? String == kAXRowRole {
                if let url = address(e), let frame = try? AXWindow.frame(of: e) { found.append((url, frame)) }
            } else if depth < 2 { next += children(e).map { ($0, depth + 1) } }
        }
        return Nearby(window: window?.frame, folders: found.filter { isFolder($0.url) && (window?.frame.intersects($0.frame) ?? true) }, over: Set(over))
    }

    /// The file at a point, with the rest of the selection if it is part of one.
    static func files(at p: CGPoint) -> (urls: [URL], frame: CGRect)? {
        guard let hit = url(at: p) else { return nil }
        guard var e = element(at: p) else { return ([hit.url], hit.frame) }
        for _ in 0..<8 {
            AXUIElementSetMessagingTimeout(e, AXWindow.messagingTimeout)
            for key in [kAXSelectedChildrenAttribute, kAXSelectedRowsAttribute] {
                let chosen = (try? AXWindow.copy(e, key)) as? [AXUIElement] ?? []
                let urls = chosen.prefix(200).compactMap { address($0) }
                if urls.contains(hit.url) { return (urls, hit.frame) }
            }
            guard let up = AXWindow.related(e, kAXParentAttribute) else { break }
            e = up
        }
        return ([hit.url], hit.frame)
    }

    /// An item's address, which can be a few levels inside it.
    private static func address(_ e: AXUIElement, depth: Int = 0) -> URL? {
        if let hit = link(e) { return hit.url }
        guard depth < 3 else { return nil }
        for c in children(e) { if let u = address(c, depth: depth + 1) { return u } }
        return nil
    }

    private static func children(_ e: AXUIElement) -> [AXUIElement] { (try? AXWindow.copy(e, kAXChildrenAttribute)) as? [AXUIElement] ?? [] }
    private static func link(_ e: AXUIElement) -> (url: URL, frame: CGRect)? {
        // Finder gives a file by ID; the path is needed to compare and show it.
        guard let raw = (try? AXWindow.copy(e, kAXURLAttribute)) as? URL, raw.isFileURL, let frame = try? AXWindow.frame(of: e) else { return nil }
        return ((raw as NSURL).filePathURL?.standardizedFileURL ?? raw.standardizedFileURL, frame)
    }

    private static func place(named name: String) -> URL? {
        let fm = FileManager.default, home = fm.homeDirectoryForCurrentUser
        let common = ["Desktop", "Documents", "Downloads", "Movies", "Music", "Pictures"].map { home.appendingPathComponent($0) }
        let volumes = fm.mountedVolumeURLs(includingResourceValuesForKeys: nil, options: .skipHiddenVolumes) ?? []
        return ([home, URL(fileURLWithPath: "/Applications")] + common + volumes).first { $0.lastPathComponent == name || fm.displayName(atPath: $0.path) == name }
    }

    static func isFolder(_ url: URL) -> Bool {
        let v = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
        return v?.isDirectory == true && v?.isPackage != true
    }
}
