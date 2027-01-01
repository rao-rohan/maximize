import AppKit
import ApplicationServices
import SnapCore

/// Performs the demo with synthetic mouse input and checks where real windows end up:
/// `LiquidSnap --drive <main app> <second app> <third app>`
///
/// Runs in a separate process from the app under test and shares no state with it, so it sees
/// only what a user would. It can't judge how anything looks; record the screen for that.
@MainActor
final class DemoDriver: NSObject, NSApplicationDelegate {
    private var failures = 0
    private let clock = ContinuousClock()
    lazy var started = clock.now

    func applicationDidFinishLaunching(_ notification: Notification) {
        Task { @MainActor in
            if CommandLine.arguments.contains("--drive-settings") { await SettingsPictures.take(); exit(0) }
            if CommandLine.arguments.contains("--drive-prepare"), CommandLine.arguments.contains("--edge") { Self.prepareEdge(); exit(0) }
            if CommandLine.arguments.contains("--drive-prepare") { // Settings for the next copy to start with.
                var p = Preferences(saved: UserDefaults.standard.data(forKey: "preferences"))
                if CommandLine.arguments.contains("--limits") {
                    p.shortcut = .doubleTap(.command); p.joinLimit = 2; p.frameName = .never; p.dockOnRest = false
                } else {
                    p.shortcut = .keys(code: 40, modifiers: Shortcut.control | Shortcut.option | Shortcut.command, label: "⌃⌥⌘K")
                    p.barApps = true; p.barEdge = "right"; p.dockOnRest = false
                }
                UserDefaults.standard.set(p.encoded(), forKey: "preferences")
                // LiquidSnap's own icon back in the bar, for its menu.
                UserDefaults.standard.set(["LiquidSnap"], forKey: "barKept")
                exit(0)
            }
            if CommandLine.arguments.contains("--drive-meeting") { exit(Self.addMeeting() ? 0 : 1) }
            if CommandLine.arguments.contains("--drive-edits") { exit(await EditCheck.run() == 0 ? 0 : 1) }
            if CommandLine.arguments.contains("--extra") { // Another app's menu bar icon, for the test.
                extra = NSStatusBar.system.statusItem(withLength: 30)
                extra?.button?.title = "Tx"
                let menu = NSMenu()
                menu.addItem(withTitle: "The other app’s own menu", action: nil, keyEquivalent: "")
                extra?.menu = menu
                return
            }
            if CommandLine.arguments.contains("--drive-files") { await files() } else if CommandLine.arguments.contains("--drive-more") { await more() } else if CommandLine.arguments.contains("--drive-extras") { await extras() } else if CommandLine.arguments.contains("--drive-limits") { await limits() } else if CommandLine.arguments.contains("--drive-editors") { await editors() } else if CommandLine.arguments.contains("--drive-bar") { await menuBar() } else if CommandLine.arguments.contains("--drive-system") { await system() } else if CommandLine.arguments.contains("--drive-edge") { await edge() } else { await run() }
            print(failures == 0 ? "\nE2E PASSED" : "\nE2E FAILED: \(failures)")
            fflush(stdout)
            exit(failures == 0 ? 0 : 1)
        }
    }

    func say(_ text: String) {
        print(String(format: "%6.2fs  %@", (clock.now - started) / .seconds(1), text)); fflush(stdout)
    }
    func check(_ ok: Bool, _ text: String) { say((ok ? "ok    " : "FAIL  ") + text); if !ok { failures += 1 } }
    /// Waits at least this long. With nothing in hand also until LiquidSnap is done: these Macs
    /// differ in speed by ten times from one run to the next.
    func pause(_ ms: Int) async {
        try? await Task.sleep(for: .milliseconds(ms))
        guard ms >= 500, NSEvent.pressedMouseButtons & 1 == 0 else { return }
        var used = appTime()
        for _ in 0..<20 {
            try? await Task.sleep(for: .milliseconds(200))
            let now = appTime()
            if now - used < 0.02 { return }
            used = now
        }
    }

    /// The processor time the app under test has used so far, in seconds.
    private func appTime() -> Double {
        var base = mach_timebase_info_data_t()
        mach_timebase_info(&base)
        return NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "").reduce(0) { sum, app in
            var info = rusage_info_v2()
            let pid = app.processIdentifier
            let isRead = pid != getpid() && withUnsafeMutablePointer(to: &info) {
                $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V2, $0) }
            } == 0
            return isRead ? sum + Double(info.ri_user_time + info.ri_system_time) * Double(base.numer) / Double(base.denom) / 1e9 : sum
        }
    }

    /// Whether something becomes true in time.
    func becomes(within ms: Int = 5000, _ condition: () async -> Bool) async -> Bool {
        for _ in 0..<(ms / 100) { if await condition() { return true }; try? await Task.sleep(for: .milliseconds(100)) }
        return await condition()
    }

    private func run() async {
        _ = started
        let names = Array(CommandLine.arguments.drop { $0 != "--drive" }.dropFirst())
        check(AXIsProcessTrusted(), "Accessibility granted")
        check(CGPreflightScreenCaptureAccess(), "Screen Recording granted")
        guard names.count == 3, let screen = NSScreen.screens.first else { check(false, "usage: --drive <main> <second> <third>"); return }
        let area = ScreenSpace(primaryHeight: screen.frame.height).flip(screen.visibleFrame)
        say("area \(area) scale \(screen.backingScaleFactor) \(screen.maximumFramesPerSecond) Hz")

        var found: [AXWindow] = []
        for name in names {
            guard let w = await window(of: name) else { check(false, "\(name) has a window"); return }
            found.append(w)
        }
        let main = found[0], second = found[1], third = found[2]
        let w = area.width, h = area.height
        await place(main, CGRect(x: area.minX + 0.04 * w, y: area.minY + 0.07 * h, width: 0.42 * w, height: 0.72 * h))
        await place(third, CGRect(x: area.minX + 0.68 * w, y: area.minY + 0.60 * h, width: 0.28 * w, height: 0.34 * h))
        await place(second, CGRect(x: area.minX + 0.62 * w, y: area.minY + 0.10 * h, width: 0.30 * w, height: 0.30 * h))
        await pause(800)
        guard let mainStart = frame(main), let secondStart = frame(second), let thirdStart = frame(third) else { check(false, "windows are listed"); return }

        // A bridge that breaks: approach, then pull away and release. Nothing should snap.
        await grab(second)
        await drag(by: CGPoint(x: mainStart.maxX + 45 - secondStart.minX, y: 0), seconds: 0.9)
        await pause(600)
        await drag(by: CGPoint(x: 230, y: 0), seconds: 0.7)
        await release()
        await pause(900)
        if let f = frame(second) {
            check(f.size == secondStart.size && f.minX > mainStart.maxX + 150, "pulling away breaks the bridge, no snap: \(f)")
            // Snap.
            await grab(second)
            await drag(by: CGPoint(x: mainStart.maxX + 32 - f.minX, y: 0), seconds: 1.1)
        }
        await pause(900)
        say("release near main")
        await release()
        await pause(2200)
        guard let m1 = frame(main), let s1 = frame(second) else { check(false, "windows still on screen"); return }
        check(m1 == mainStart, "main window didn't move: \(m1)")
        check(abs(s1.minX - m1.maxX - 10) <= 1 && abs(s1.minY - m1.minY) <= 1, "second snapped with a 10 pt gap: \(s1)")
        check(abs(s1.height - m1.height) <= 20, "second matched main's height: \(s1.height) vs \(m1.height)")

        // Third window under the second: main + stack.
        await grab(third)
        await drag(by: CGPoint(x: s1.minX + 14 - thirdStart.minX, y: s1.maxY + 26 - thirdStart.minY), seconds: 1.2)
        await pause(900)
        say("release under second")
        await release()
        await pause(2200)
        guard let m2 = frame(main), let s2 = frame(second), let t2 = frame(third) else { check(false, "windows still on screen"); return }
        check(abs(t2.minX - s2.minX) <= 1 && abs(t2.width - s2.width) <= 12, "stack shares a column: \(s2) \(t2)")
        check(abs(t2.minY - s2.maxY - 10) <= 20 && t2.minY >= s2.maxY, "third is under second with a gap")
        check(abs(t2.maxY - m2.maxY) <= 20 && abs(s2.minY - m2.minY) <= 1, "stack is as tall as main: \(m2)")

        // Divider.
        let divider = CGPoint(x: m2.maxX + 5, y: m2.midY - 60)
        await move(to: divider, seconds: 0.4)
        await press()
        await drag(by: CGPoint(x: 90, y: 0), seconds: 1.0)
        await pause(200)
        await release()
        await pause(1500)
        guard let m3 = frame(main), let s3 = frame(second), let t3 = frame(third) else { check(false, "windows still on screen"); return }
        check(m3.width > m2.width + 20, "divider widened main: \(m2.width) to \(m3.width)")
        check(abs(s3.minX - m3.maxX - 10) <= 12 && abs(t3.minX - s3.minX) <= 1, "stack followed the divider: \(s3) \(t3)")

        let (m4, s4, t4) = await joinedWindows(main, second, third, m3)
        // Yellow button collapses all three.
        if let button = await AXQueues.run(pid: main.pid, { main.minimizeButtonFrame() }) {
            await move(to: CGPoint(x: button.midX, y: button.midY), seconds: 0.5)
            await pause(200)
            say("click minimize")
            await press()
            await pause(40)
            await release()
            await pause(2200)
            for _ in 0..<80 { if [main, second, third].allSatisfy({ frame($0) == nil }) { break }; await pause(100) }
            await pause(1000)
            check([main, second, third].allSatisfy { frame($0) == nil }, "all three windows are minimized")
        } else { check(false, "main has a minimize button") }

        // Control-Option-R restores them.
        for down in [true, false] {
            let key = CGEvent(keyboardEventSource: nil, virtualKey: 15, keyDown: down)
            key?.flags = [.maskControl, .maskAlternate]
            key?.post(tap: .cghidEventTap)
        }
        // The Dock brings windows back one at a time, which takes over 4 s on a slow Mac.
        let asked = clock.now
        func restored() -> Bool { frame(main) == m4 && frame(second) == s4 && frame(third) == t4 }
        while !restored(), clock.now - asked < .seconds(15) { await pause(100) }
        check(restored(), "restore returns every window to its place")
        await pause(1500)
        check(restored(), "and they stay there")
        let leftover = (CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]] ?? []).filter {
            $0[kCGWindowOwnerName as String] as? String == "LiquidSnap" && $0[kCGWindowLayer as String] as? Int == Int(CGWindowLevelForKey(.statusWindow))
        }
        say("overlay panels on screen: \(leftover.count)")
        await dockPicker(main)
    }

    /// Moves the group by one window, stretches it by its glass, and tries another layout.
    private func joinedWindows(_ main: AXWindow, _ second: AXWindow, _ third: AXWindow, _ start: CGRect) async -> (CGRect, CGRect, CGRect) {
        func now() -> [CGRect] { [main, second, third].map { frame($0) ?? .null } }
        let before = now()
        await grab(second)
        // macOS holds a dragged window back near other edges, so its own movement is the measure.
        var trail: [String] = []
        for _ in 0..<6 {
            await drag(by: CGPoint(x: 10, y: 18), seconds: 0.2)
            trail.append("\(Int(cursor.y - before[1].minY - 9))→\(Int((frame(second)?.minY ?? 0) - before[1].minY))")
        }
        await pause(150)
        var during = now()
        for _ in 0..<45 { // The others may be a step behind on a slow Mac.
            if hypot(during[0].minX - before[0].minX - during[1].minX + before[1].minX, during[0].minY - before[0].minY - during[1].minY + before[1].minY) <= 3 { break }
            await pause(100)
            during = now()
        }
        let by = CGPoint(x: during[1].minX - before[1].minX, y: during[1].minY - before[1].minY)
        say("pointer → window, down: \(trail), usable height ends at \(ScreenSpace(primaryHeight: NSScreen.screens[0].frame.height).flip(NSScreen.screens[0].visibleFrame).maxY)")
        check(by.x > 30 && by.y > 20 && abs(during[0].minX - before[0].minX - by.x) <= 3 && abs(during[0].minY - before[0].minY - by.y) <= 3,
              "the others follow while one is dragged by \(by): \(before[0].origin) to \(during[0].origin)")
        await release()
        await pause(1500)
        let moved = now()
        check(zip(before, moved).allSatisfy { abs($1.minX - $0.minX - by.x) <= 2 && abs($1.minY - $0.minY - by.y) <= 2 && $0.size == $1.size },
              "the whole group moved by the same amount: \(moved)")

        await move(to: CGPoint(x: moved[1].maxX + 5, y: moved[1].midY), seconds: 0.4)
        await press()
        await drag(by: CGPoint(x: 150, y: 0), seconds: 0.8)
        await release()
        await pause(1500)
        let wide = now()
        check(wide[0].width > moved[0].width + 30 && wide[1].width > moved[1].width + 20, "dragging the outer glass widens every window: \(wide.map(\.width))")
        check(abs(wide[1].minX - wide[0].maxX - 10) <= 12, "and keeps them joined")

        // Rest on the glass: the pill comes up. Open the layouts and choose Columns.
        await move(to: CGPoint(x: wide[0].midX, y: wide[0].minY - 5), seconds: 0.5)
        await pause(1300)
        if let button = await buttons().first(where: { $0.label == "Layout" }) {
            await click(button.frame)
            await pause(900)
            if let columns = await buttons().first(where: { $0.label == "Columns" }) {
                await click(columns.frame)
                await pause(2500)
                let f = now()
                check(f[0].minY == f[1].minY && abs(f[1].minY - f[2].minY) <= 1 && f.map(\.minX) == f.map(\.minX).sorted() && Set(f.map(\.minX)).count == 3,
                      "the Columns layout puts them side by side: \(f)")
            } else { check(false, "the layouts come up") }
        } else { check(false, "pointing at the glass shows the pill") }
        await move(to: CGPoint(x: 960, y: 960), seconds: 0.3)
        await pause(800)
        let end = now()
        return (end[0], end[1], end[2])
    }

    func click(_ r: CGRect) async {
        await move(to: CGPoint(x: r.midX, y: r.midY), seconds: 0.4)
        await pause(150)
        await press()
        await release()
    }

    // MARK: Dock picker

    /// Rests on an app in the Dock, filters its windows by typing, and brings a minimized one back.
    private func dockPicker(_ finder: AXWindow) async {
        for folder in ["/Library", "/Users"] {
            let open = Process()
            open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            open.arguments = [folder]
            try? open.run()
            await pause(1500)
        }
        func all() async -> [AXWindow] {
            await AXQueues.run(pid: finder.pid) { AXWindow.windows(pid: finder.pid, appName: finder.appName, minimizedToo: true) }
        }
        guard let library = await all().first(where: { $0.title == "Library" }) else { check(false, "test setup: a second Finder window"); return }
        await AXQueues.run(pid: finder.pid) { library.setMinimized(true) }
        await pause(1500)
        guard let dock = DockIcons.pid, let icon = await AXQueues.run(pid: dock, { DockIcons.frame(appName: finder.appName, dock: dock) }) else {
            check(false, "test setup: Finder is in the Dock"); return
        }
        let titles = await all().map(\.title)
        await move(to: CGPoint(x: icon.midX, y: icon.minY - 200), seconds: 0.4)
        await move(to: CGPoint(x: icon.midX, y: icon.midY), seconds: 0.5)
        await pause(1800)
        var cards = await cards()
        check(cards.count == titles.count, "resting on Finder shows its \(titles.count) windows: \(cards.map(\.label))")
        check(cards.contains { $0.label.hasPrefix("Library") && $0.label.contains("Minimized") }, "the minimized one is there too")
        guard let first = cards.first else { return }
        // Up into the cards: they must stay.
        await move(to: CGPoint(x: first.frame.midX, y: first.frame.midY), seconds: 0.5)
        await pause(900)
        check(await self.cards().count == titles.count, "they stay while the pointer is on them")
        for (letter, code) in [("l", 37), ("i", 34), ("b", 11)] as [(String, CGKeyCode)] {
            for down in [true, false] {
                let key = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down)
                var unit = Array(letter.utf16)
                key?.keyboardSetUnicodeString(stringLength: unit.count, unicodeString: &unit)
                key?.post(tap: .cghidEventTap)
            }
            await pause(150)
        }
        await pause(1200)
        cards = await self.cards().filter { $0.shown }
        check(cards.count == 1 && cards[0].label.hasPrefix("Library"), "typing \"lib\" leaves one: \(cards.map(\.label))")
        guard let card = cards.first(where: { $0.label.hasPrefix("Library") }) else { return }
        await move(to: CGPoint(x: card.frame.midX, y: card.frame.midY), seconds: 0.4)
        await pause(300)
        await press()
        await release()
        await pause(2500)
        check(frame(library) != nil, "clicking it brings the window back")
        check(ListedWindow.current().first?.key == library.windowID, "and to the front")
        // Moving away tucks them back.
        await move(to: CGPoint(x: icon.midX, y: icon.midY), seconds: 0.6)
        await pause(1500)
        check(await !self.cards().isEmpty, "resting again shows them again")
        await move(to: CGPoint(x: icon.midX + 300, y: icon.minY - 500), seconds: 0.4)
        await pause(1500)
        check(await self.cards().isEmpty, "moving away tucks them back")

        // A window on its own melts into the Dock and pours back out.
        await AXQueues.run(pid: finder.pid) { library.raise() }
        await pause(500)
        guard let button = await AXQueues.run(pid: finder.pid, { library.minimizeButtonFrame() }) else { check(false, "it has a yellow button"); return }
        await click(button)
        await pause(2500)
        check(frame(library) == nil, "a single window melts into the Dock")
    }

    /// The Dock picker's drops.
    func cards() async -> [(label: String, frame: CGRect, shown: Bool)] {
        await buttons().filter { $0.frame.width > 150 }.map { ($0.label, $0.frame, $0.frame.height > 100) }
    }

    /// Every button LiquidSnap shows, as another app sees them, through Accessibility.
    func buttons() async -> [(label: String, frame: CGRect)] { await elements(kAXButtonRole) }

    func elements(_ role: String, identifier: String? = nil) async -> [(label: String, frame: CGRect)] {
        let me = ProcessInfo.processInfo.processIdentifier
        let list = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]] ?? []
        guard let pid = list.first(where: { $0[kCGWindowOwnerName as String] as? String == "LiquidSnap" && $0[kCGWindowOwnerPID as String] as? Int32 != me })?[kCGWindowOwnerPID as String] as? Int32 else { return [] }
        return await AXQueues.run(pid: pid) {
            let app = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(app, 2)
            var found: [(String, CGRect)] = []
            func walk(_ e: AXUIElement, _ depth: Int) {
                guard depth < 12 else { return }
                if (try? AXWindow.copy(e, kAXRoleAttribute)) as? String == role,
                   identifier == nil || (try? AXWindow.copy(e, kAXIdentifierAttribute)) as? String == identifier,
                   let label = [kAXDescriptionAttribute, kAXValueAttribute].lazy.compactMap({ (try? AXWindow.copy(e, $0)) as? String }).first(where: { !$0.isEmpty }), let f = try? AXWindow.frame(of: e) {
                    found.append((label, f))
                    return
                }
                for child in (try? AXWindow.copy(e, kAXChildrenAttribute)) as? [AXUIElement] ?? [] { walk(child, depth + 1) }
            }
            for w in (try? AXWindow.copy(app, kAXWindowsAttribute)) as? [AXUIElement] ?? [] { walk(w, 0) }
            return found
        }
    }

    // MARK: Joined windows, the rest of what can be done with them

    func rightClick() async {
        for type in [CGEventType.rightMouseDown, .rightMouseUp] {
            let e = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: cursor, mouseButton: .right)
            e?.flags = []
            e?.post(tap: .cghidEventTap)
            await pause(20)
        }
    }

    private func more() async {
        _ = started
        letGoOfModifiers()
        guard let main = await window(of: "TextEdit"), let second = await window(of: "Terminal") else { check(false, "test setup: TextEdit and Terminal have windows"); return }
        // Nothing in the way.
        let finder = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first?.processIdentifier
        var finderWindows: [AXWindow] = []
        if let finder {
            finderWindows = await AXQueues.run(pid: finder) {
                let all = AXWindow.windows(pid: finder, appName: "Finder", minimizedToo: true)
                for w in all where !w.isMinimized { w.setMinimized(true) }
                return all
            }
            await pause(3000)
        }
        let a = CGRect(x: 180, y: 120, width: 620, height: 560), b = CGRect(x: 1080, y: 240, width: 560, height: 360)
        await place(main, a); await place(second, b)
        for w in [main, second] { await AXQueues.run(pid: w.pid) { w.raise() } }
        await pause(800)
        guard let m0 = frame(main), let s0 = frame(second) else { check(false, "test setup: both are on screen"); return }

        func join() async -> Bool {
            guard let f = frame(second), let m = frame(main) else { return false }
            await grab(second)
            await drag(by: CGPoint(x: m.maxX + 30 - f.minX, y: m.minY + 20 - f.minY), seconds: 1.1)
            await pause(700)
            await release()
            await pause(2200)
            guard let x = frame(second), let y = frame(main) else { return false }
            return abs(x.minX - y.maxX - 10) <= 2 && abs(x.minY - y.minY) <= 2
        }
        func shortcut(_ code: CGKeyCode) async { await key(code, nil, [.maskControl, .maskAlternate]); letGoOfModifiers() }
        func isAt(_ w: AXWindow, _ f: CGRect, _ slack: CGFloat = 3) -> Bool {
            frame(w).map { abs($0.minX - f.minX) <= slack && abs($0.minY - f.minY) <= slack && abs($0.width - f.width) <= slack && abs($0.height - f.height) <= slack } ?? false
        }

        check(await join(), "two windows join")
        await shortcut(6) // Z
        await pause(2000)
        check(isAt(main, m0) && frame(second).map { abs($0.width - s0.width) <= 3 && abs($0.height - s0.height) <= 3 } == true, "undo gives the window its old size back: \(frame(second) ?? .null)")
        await place(second, b); await pause(500)

        check(await join(), "they join again")
        // A click on one brings the other forward too.
        if let finder, let cover = finderWindows.first {
            await AXQueues.run(pid: finder) { cover.setMinimized(false) }
            await pause(1200)
            await place(cover, CGRect(x: 240, y: 200, width: 560, height: 420))
            await AXQueues.run(pid: finder) { cover.raise() }
            NSRunningApplication(processIdentifier: finder)?.activate()
            await pause(1200)
            if let s = frame(second) { await move(to: CGPoint(x: s.maxX - 60, y: s.maxY - 60), seconds: 0.4); await press(); await release() }
            await pause(1500)
            let order = ListedWindow.current().map(\.key)
            let at = [main, second, cover].map { w in w.windowID.flatMap { order.firstIndex(of: $0) } ?? 99 }
            check(max(at[0], at[1]) < at[2], "a click on one brings both in front of another window: \(at)")
            await AXQueues.run(pid: finder) { cover.setMinimized(true) }
            await pause(1500)
        } else { check(false, "test setup: a Finder window") }

        // The glass: right-click, save as a frame.
        guard let m1 = frame(main), let s1 = frame(second) else { check(false, "still on screen"); return }
        let between = CGPoint(x: m1.maxX + 5, y: m1.midY)
        await move(to: between, seconds: 0.4)
        await pause(200)
        await rightClick()
        await pause(900)
        await type("save"); await pause(200); await key(36)
        await pause(1200)
        await type("Work"); await key(36)
        func saved() -> Bool { UserDefaults.standard.synchronize(); return FrameStore().frames.contains { $0.name == "Work" && $0.slots.count == 2 } }
        for _ in 0..<40 { await pause(250); if saved() { break } } // A slow Mac is still typing.
        await pause(1000)
        check(saved(), "right-clicking the glass saves a frame: \(FrameStore().frames.map(\.name))")

        // Twice on the glass between them parts them.
        await move(to: CGPoint(x: between.x, y: between.y + 60), seconds: 0.4)
        await pause(200)
        for n in [1, 2] as [Int64] {
            for t in [CGEventType.leftMouseDown, .leftMouseUp] {
                let e = CGEvent(mouseEventSource: nil, mouseType: t, mouseCursorPosition: cursor, mouseButton: .left)
                e?.setIntegerValueField(.mouseEventClickState, value: n)
                e?.flags = []
                e?.post(tap: .cghidEventTap)
                await pause(40)
            }
        }
        await pause(1200)
        await grab(second)
        await drag(by: CGPoint(x: 260, y: 60), seconds: 1.2)
        await release()
        await pause(1500)
        check(isAt(main, m1) && !isAt(second, s1), "a double-click on the glass parts them: only one moved")

        // The saved frame, from the edge of the screen.
        await place(second, b); await pause(500)
        await move(to: CGPoint(x: 0, y: 540), seconds: 0.6)
        await pause(1600)
        if let work = await buttonNamed("Work") {
            await click(work)
            await pause(4500)
            check(isAt(main, m1, 14) && isAt(second, s1, 14), "opening the frame at the edge puts them back: \(frame(main) ?? .null) \(frame(second) ?? .null)")
        } else { check(false, "the frame is at the edge of the screen: \(await buttons().map(\.label))") }

        await takeOut(main, second, s0.size)
        await movedByOthers(main, second, join: join)
        await place(main, a); await pause(1500)

        // Option held: nothing joins.
        await place(second, b); await pause(600)
        if let f = frame(second), let m = frame(main) {
            option = true
            await grab(second)
            await drag(by: CGPoint(x: m.maxX + 30 - f.minX, y: m.minY + 20 - f.minY), seconds: 1.1)
            await pause(700)
            await release()
            option = false; letGoOfModifiers()
            await pause(1500)
            // macOS 15 and later may tile the window itself on an Option-drag, so only the join is checked.
            check(isAt(main, m) && frame(second).map { abs($0.minX - m.maxX - 10) > 3 } == true, "with Option held nothing joins: \(frame(second) ?? .null)")
        }

        // Down with the yellow button, back with a click in the Dock.
        await place(second, b); await pause(600)
        check(await join(), "joined once more")
        if let button = await AXQueues.run(pid: main.pid, { main.minimizeButtonFrame() }), let dock = DockIcons.pid {
            let before = [frame(main), frame(second)]
            await click(button)
            await pause(3500)
            check(frame(main) == nil && frame(second) == nil, "both melt into the Dock")
            if let icon = await AXQueues.run(pid: dock, { DockIcons.frame(appName: "TextEdit", dock: dock) }) {
                await move(to: CGPoint(x: icon.midX, y: icon.midY), seconds: 0.5)
                await pause(150)
                await press(); await release()
                await move(to: CGPoint(x: 960, y: 760), seconds: 0.4)
                for _ in 0..<60 { if [frame(main), frame(second)] == before { break }; await pause(100) }
                check([frame(main), frame(second)] == before, "a click on the app in the Dock brings both back: \(frame(main) ?? .null) \(frame(second) ?? .null)")
            } else { check(false, "test setup: TextEdit in the Dock") }
        } else { check(false, "TextEdit has a yellow button") }
        await shortcutAndPause()
    }

    /// However fast the hand, joined windows stay together. Command takes one out.
    private func takeOut(_ main: AXWindow, _ second: AXWindow, _ size: CGSize) async {
        func together() -> Bool { frame(main).flatMap { m in frame(second).map { abs($0.minX - m.maxX - 10) <= 3 && abs($0.minY - m.minY) <= 3 } } ?? false }
        guard let m = frame(main) else { check(false, "still on screen"); return }
        await grab(second)
        await drag(by: CGPoint(x: 380, y: 60), seconds: 0.12)
        await release()
        // macOS itself drops the start of such a drag, so how far they went differs.
        check(await becomes { together() && frame(main).map { $0.minX - m.minX > 150 } == true }, "pulled away fast, they stay together: \(frame(main) ?? .null) \(frame(second) ?? .null)")
        await pause(1200)
        await grab(second)
        await drag(by: CGPoint(x: -380, y: -60), seconds: 0.5)
        await release()
        await pause(1500)
        guard let s = frame(second) else { check(false, "still on screen"); return }
        command = true
        await grab(second)
        await drag(by: CGPoint(x: 30, y: 10), seconds: 0.5)
        await pause(300); await release()
        command = false
        check(await becomes { frame(second).map { hypot($0.minX - s.minX, $0.minY - s.minY) <= 4 } == true }, "with Command, let go too soon: it goes back to the other, \(frame(second) ?? .null)")
        await pause(1500)
        let before = frame(main)
        command = true
        await grab(second)
        await drag(by: CGPoint(x: 300, y: 160), seconds: 0.9)
        await release()
        command = false; letGoOfModifiers()
        check(await becomes { frame(second).map { abs($0.height - size.height) <= 20 && abs($0.width - size.width) <= 20 } == true }, "Command takes one out, with its old size back, \(size): \(frame(second) ?? .null)")
        check(frame(main) == before, "and the other stays")
        await pause(1500)
    }

    /// Another window manager, and the system's own tiling.
    private func movedByOthers(_ main: AXWindow, _ second: AXWindow, join: () async -> Bool) async {
        let away = CGRect(x: 1080, y: 420, width: 560, height: 360)
        await place(second, CGRect(x: 1080, y: 240, width: 560, height: 360)); await pause(600)
        check(await join(), "test setup: joined for the next part")
        await place(second, away) // As a window manager's shortcut does.
        await pause(2500)
        await grab(main)
        await drag(by: CGPoint(x: 0, y: 80), seconds: 0.8)
        await release()
        await pause(1500)
        check(frame(second).map { abs($0.minX - away.minX) <= 3 && abs($0.minY - away.minY) <= 3 } == true, "a joined window that another app moves leaves the group: \(frame(second) ?? .null)")
        guard #available(macOS 15, *) else { return }

        await grab(second)
        await drag(by: CGPoint(x: -cursor.x, y: 400 - cursor.y), seconds: 1)
        await hover(900)
        await drag(by: CGPoint(x: -cursor.x, y: 1), seconds: 0.3) // macOS tiles only right at the edge.
        await pause(400)
        await release()
        func isTiled() -> Bool { frame(second).map { $0.minX < 20 && $0.height > 700 } ?? false }
        let tiled = await becomes(within: 4000) { isTiled() }
        check(tiled, "the system tiles a window let go at the edge: \(frame(second) ?? .null)")
        await pause(2500)
        check(isTiled() == tiled, "and it stays there, \(frame(second) ?? .null)")
        guard let m = frame(main) else { return }
        await grab(second)
        await drag(by: CGPoint(x: 1200 - cursor.x, y: 300 - cursor.y), seconds: 1)
        await hover(500)
        if let f = frame(second) { await drag(by: CGPoint(x: m.maxX + 30 - f.minX, y: m.minY + 20 - f.minY), seconds: 0.8) }
        await hover(700)
        await release()
        check(await becomes { frame(second).map { abs($0.minX - m.maxX - 10) <= 3 && abs($0.minY - m.minY) <= 3 } == true }, "dragged off the edge it joins as usual: \(frame(second) ?? .null) \(m)")
        await pause(1500)
        command = true
        await grab(second)
        await drag(by: CGPoint(x: 260, y: 200), seconds: 0.8)
        await release()
        command = false; letGoOfModifiers()
        await pause(1500)
    }

    /// Joining from above, every layout, renaming and updating a frame, opening it with an app quit,
    /// and the Dock picker's keys.
    private func extras() async {
        _ = started
        letGoOfModifiers()
        guard let main = await window(of: "TextEdit"), let second = await window(of: "Terminal"),
              let finder = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first?.processIdentifier else { check(false, "test setup: the windows"); return }
        func finderWindows() async -> [AXWindow] { await AXQueues.run(pid: finder) { AXWindow.windows(pid: finder, appName: "Finder", minimizedToo: true).filter { $0.windowID != nil } } }
        let all = await finderWindows()
        await AXQueues.run(pid: finder) { for w in all where !w.isMinimized { w.setMinimized(true) } }
        await pause(3000)
        await place(main, CGRect(x: 180, y: 480, width: 620, height: 380)); await place(second, CGRect(x: 1080, y: 120, width: 560, height: 330))
        for w in [main, second] { await AXQueues.run(pid: w.pid) { w.raise() } }
        await pause(800)
        func union() -> CGRect { [main, second].compactMap(frame).reduce(CGRect.null) { $0.union($1) } }
        func onGlass() -> CGPoint { CGPoint(x: union().minX + 60, y: union().minY - 5) }

        // Above.
        if let f = frame(second), let m = frame(main) {
            await grab(second)
            await drag(by: CGPoint(x: m.minX + 20 - f.minX, y: m.minY - 30 - f.maxY), seconds: 1.2)
            await pause(700); await release(); await pause(2400)
        }
        if let f = frame(second), let m = frame(main) {
            check(abs(m.minY - f.maxY - 10) <= 20 && f.maxY <= m.minY && abs(f.minX - m.minX) <= 2 && abs(f.width - m.width) <= 20, "a window joins above another: \(f) \(m)")
        }

        // Save, rename, always show the name.
        func menu(_ item: String) async {
            await move(to: CGPoint(x: 960, y: 960), seconds: 0.3); await pause(500)
            await move(to: onGlass(), seconds: 0.4); await pause(200)
            await rightClick(); await pause(900)
            await type(item); await pause(250); await key(36)
            await pause(1200)
        }
        func saved(_ name: String) -> SavedFrame? { FrameStore().frames.first { $0.name == name } }
        await menu("save"); await type("Morning"); await key(36); await pause(1800)
        let first = saved("Morning")
        check(first != nil, "saved: \(FrameStore().frames.map(\.name))")
        await menu("rena"); await type("Evening"); await key(36); await pause(1500)
        check(saved("Evening")?.id == first?.id && saved("Morning") == nil, "Rename gives it another name: \(FrameStore().frames.map(\.name))")
        await menu("always")
        await move(to: CGPoint(x: 1300, y: 960), seconds: 0.3); await pause(1500)
        check(await buttonNamed("Evening") != nil, "the name can stay on the glass: \(await buttons().map(\.label))")
        await menu("always")
        await move(to: CGPoint(x: 1300, y: 960), seconds: 0.3); await pause(1500)
        check(await buttonNamed("Evening") == nil, "or show only when pointing")

        // Every layout with two, then with a third window.
        var stayed = true, closed = true
        func choose(_ name: String) async -> Bool {
            await move(to: CGPoint(x: 1300, y: 960), seconds: 0.3); await pause(700)
            await move(to: onGlass(), seconds: 0.4); await pause(1300)
            guard let b = await buttonNamed("Layout") else { return false }
            await click(b); await pause(900)
            guard let c = await buttonNamed(name) else { say("      offered: \(await buttons().map(\.label))"); return false }
            let all = [main, second] + (await finderWindows().first.map { [$0] } ?? [])
            func places() -> [CGRect?] { all.map(frame) }
            let before = places()
            await click(c)
            _ = await becomes(within: 8000) { places() != before }
            // And until they have come to rest.
            var last = places()
            for _ in 0..<10 { await pause(700); let now = places(); if now == last { break }; last = now }
            if await buttonNamed(name) == nil { stayed = false }
            await key(53)
            if await !becomes({ await buttonNamed(name) == nil }) { closed = false }
            return true
        }
        check(await choose("Columns") && frame(second).flatMap { s in frame(main).map { abs($0.minY - s.minY) <= 2 && !$0.intersects(s) } } == true, "above and below become side by side")
        await menu("update"); await pause(800)
        check(saved("Evening").map { "\($0.slots)" } != first.map { "\($0.slots)" }, "Update keeps the new layout")
        check(await choose("Rows") && frame(second).flatMap { s in frame(main).map { abs($0.minX - s.minX) <= 2 && !$0.intersects(s) } } == true, "and above each other again")
        if let third = await finderWindows().first {
            await AXQueues.run(pid: finder) { third.setMinimized(false) }
            await pause(1200)
            _ = await choose("Columns")
            await place(third, CGRect(x: 1000, y: 560, width: 760, height: 360))
            await AXQueues.run(pid: finder) { third.raise() }
            NSRunningApplication(processIdentifier: finder)?.activate()
            await pause(800)
            if let f = frame(third) {
                let u = union()
                await grab(third)
                await drag(by: CGPoint(x: u.maxX + 30 - f.minX, y: u.minY + 20 - f.minY), seconds: 1.3)
                await pause(700); await release(); await pause(2600)
            }
            func trio() -> [CGRect] { [main, second, third].map { frame($0) ?? .null } }
            var seen = [trio()]
            for name in ["Grid", "Main + stack", "Bento"] {
                let done = await choose(name), t = trio()
                let apart = !t[0].intersects(t[1]) && !t[1].intersects(t[2]) && !t[0].intersects(t[2]) && !t.contains(.null)
                check(done && apart, "\(name) places all three without overlap: \(t)")
                seen.append(t)
            }
            check(Set(seen.map { "\($0)" }).count >= 3, "and they differ")
            check(stayed && closed, "the layouts stay open to try another, until Escape: \(stayed) \(closed)")
            command = true
            if frame(third) != nil {
                await grab(third)
                await drag(by: CGPoint(x: 240, y: 260), seconds: 0.6)
                await release(); await pause(1800)
            }
            command = false; letGoOfModifiers()
            await AXQueues.run(pid: finder) { third.setMinimized(true) }
            await pause(1800)
        } else { check(false, "test setup: a Finder window") }

        // Open the frame with one of its apps quit.
        await menu("part")
        NSRunningApplication(processIdentifier: second.pid)?.terminate()
        await pause(2500)
        check(NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.Terminal").isEmpty, "test setup: Terminal has quit")
        await move(to: CGPoint(x: 300, y: 540), seconds: 0.3)
        await move(to: CGPoint(x: 0, y: 540), seconds: 0.4)
        await pause(1600)
        if let b = await buttonNamed("Evening") {
            await click(b)
            await pause(9000)
            if let again = await window(of: "Terminal"), let f = frame(again), let m = frame(main) {
                check(abs(f.minY - m.minY) <= 3 && !f.intersects(m) && min(abs(f.minX - m.maxX), abs(m.minX - f.maxX)) <= 24, "opening a frame starts an app that had quit: \(f) \(m)")
            } else { check(false, "Terminal is back") }
        } else { check(false, "the frame is at the edge: \(await buttons().map(\.label))") }

        // The Dock picker by keyboard.
        await move(to: CGPoint(x: 1300, y: 760), seconds: 0.4); await pause(1200)
        guard let dock = DockIcons.pid, let icon = await AXQueues.run(pid: dock, { DockIcons.frame(appName: "Finder", dock: dock) }) else { check(false, "test setup: Finder in the Dock"); return }
        await move(to: CGPoint(x: icon.midX, y: icon.midY), seconds: 0.5)
        await pause(1800)
        let before = await cards(), count = await finderWindows().count
        guard before.count >= 3 else { check(false, "test setup: three Finder windows, not \(before.map(\.label))"); return }
        await key(13, "w", .maskCommand); letGoOfModifiers()
        await pause(2000)
        let left = await cards().filter(\.shown), now = await finderWindows().count
        check(left.count == before.count - 1 && now == count - 1, "Command-W closes the chosen window and leaves the rest: \(before.count) then \(left.count), \(count) then \(now)")
        await key(124)
        await pause(300)
        await key(36)
        let asked = clock.now
        var title: String?
        repeat {
            await pause(200)
            let front = ListedWindow.current().first?.key
            title = await finderWindows().first { $0.windowID == front }?.title
        } while title == nil && clock.now - asked < .seconds(9)
        say(String(format: "      after %.1f s, in front: %@", (clock.now - asked) / .seconds(1), ListedWindow.current().first?.appName ?? "nothing"))
        check(left.count > 1 && title.map { left[1].label.hasPrefix($0) } == true, "an arrow and Return bring the next one to the front: \(title ?? "none"), from \(left.map(\.label))")
        await move(to: CGPoint(x: 1300, y: 700), seconds: 0.4); await pause(1000)
        check(await cards().isEmpty, "and the drops are gone")
    }

    /// The most windows that may join, a name that never shows, deleting a frame, double-tapping
    /// Command, and Escape.
    private func limits() async {
        _ = started
        letGoOfModifiers()
        guard let main = await window(of: "TextEdit"), let second = await window(of: "Terminal"),
              let finder = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first?.processIdentifier,
              let third = await AXQueues.run(pid: finder, { AXWindow.windows(pid: finder, appName: "Finder", minimizedToo: true).filter { $0.windowID != nil } }).first else { check(false, "test setup: three windows"); return }
        await AXQueues.run(pid: finder) { for w in AXWindow.windows(pid: finder, appName: "Finder") where w.windowID != third.windowID { w.setMinimized(true) }; third.setMinimized(false) }
        await pause(2500)
        await place(main, CGRect(x: 180, y: 120, width: 480, height: 480)); await place(second, CGRect(x: 1100, y: 200, width: 480, height: 330))
        await place(third, CGRect(x: 1060, y: 640, width: 760, height: 320))
        for w in [main, second, third] { await AXQueues.run(pid: w.pid) { w.raise() } }
        await pause(800)
        func join(_ w: AXWindow, to edge: CGRect) async {
            guard let f = frame(w) else { return }
            await grab(w)
            await drag(by: CGPoint(x: edge.maxX + 30 - f.minX, y: edge.minY + 20 - f.minY), seconds: 1.2)
            await pause(700); await release()
        }
        if let m = frame(main) { await join(second, to: m); await pause(2400) }
        guard let m = frame(main), let s = frame(second), let t = frame(third) else { check(false, "test setup: all on screen"); return }
        check(abs(s.minX - m.maxX - 10) <= 2, "two may join, though the bridge began with a third window: \(m) \(s)")

        NSRunningApplication(processIdentifier: finder)?.activate()
        await pause(600)
        await join(third, to: s)
        var note = false
        let released = clock.now
        while !note, clock.now - released < .seconds(3) { note = await elements(kAXStaticTextRole).contains { $0.label.contains("no room") }; await pause(100) }
        check(note, "a third is refused, and a note says so")
        await pause(1500)
        check(frame(third).map { abs($0.minX - t.minX) <= 2 && abs($0.minY - t.minY) <= 2 && abs($0.width - t.width) <= 2 } == true, "it goes back to where it was: \(t), \(frame(third) ?? .null)")
        check(frame(main) == m && frame(second) == s, "and the two stay as they were")

        // A saved frame whose name never shows.
        let glass = CGPoint(x: m.minX + 60, y: min(m.minY, s.minY) - 5)
        await move(to: CGPoint(x: 960, y: 980), seconds: 0.3); await pause(500)
        await move(to: glass, seconds: 0.4); await pause(200)
        await rightClick(); await pause(900)
        await type("save"); await pause(250); await key(36); await pause(1200)
        await type("Quiet"); await key(36); await pause(1800)
        check(FrameStore().frames.contains { $0.name == "Quiet" }, "saved: \(FrameStore().frames.map(\.name))")
        await move(to: CGPoint(x: 960, y: 980), seconds: 0.3); await pause(900)
        await move(to: glass, seconds: 0.4); await pause(1500)
        let shown = await buttons().map(\.label)
        check(!shown.contains { $0.hasPrefix("Quiet") }, "set to never, pointing at the glass doesn't show the name: \(shown)")

        // Deleting it at the edge.
        await move(to: CGPoint(x: 300, y: 560), seconds: 0.3)
        await move(to: CGPoint(x: 0, y: 560), seconds: 0.4); await pause(1600)
        if let b = await buttonNamed("Quiet") {
            await move(to: CGPoint(x: b.midX, y: b.midY), seconds: 0.4); await pause(300)
            await rightClick(); await pause(900)
            await type("dele"); await pause(250); await key(36); await pause(1500)
            check(!FrameStore().frames.contains { $0.name == "Quiet" }, "Delete removes it")
            check(await buttonNamed("Quiet") == nil, "from the edge as well")
        } else { check(false, "the frame is at the edge: \(await buttons().map(\.label))") }
        check(frame(main) == m && frame(second) == s, "its windows stay as they were")
        await move(to: CGPoint(x: 1300, y: 760), seconds: 0.4); await pause(1500)

        // Command instead of Option. Not Control: twice is also macOS's shortcut for Dictation.
        guard let dock = DockIcons.pid, let icon = await AXQueues.run(pid: dock, { DockIcons.frame(appName: "Finder", dock: dock) }) else { check(false, "test setup: Finder in the Dock"); return }
        await move(to: CGPoint(x: icon.midX, y: icon.midY), seconds: 0.5); await pause(900)
        await doubleTap(); await pause(1500)
        check(await cards().isEmpty, "set to Command, Option does nothing")
        await doubleTap(55, .maskCommand); letGoOfModifiers(); await pause(1800)
        let all = await cards().filter(\.shown)
        check(all.count > 1, "double-tapping Command shows the windows: \(all.map(\.label))")
        guard all.count > 1 else { return }
        await type("zzz"); await pause(900)
        check(await cards().filter(\.shown).isEmpty, "typing what no window is called leaves none")
        await key(53); await pause(1200)
        check(await cards().filter(\.shown).count == all.count, "Escape clears the typing")
        await key(53); await pause(1500)
        check(await cards().isEmpty, "and pressed again closes the drops")
    }

    /// Recorded keys instead of a double-tap, pausing, and the drip at the side of the screen.
    private func shortcutAndPause() async {
        guard let dock = DockIcons.pid, let icon = await AXQueues.run(pid: dock, { DockIcons.frame(appName: "Finder", dock: dock) }) else { check(false, "test setup: Finder in the Dock"); return }
        func ask() async {
            await move(to: CGPoint(x: icon.midX, y: icon.midY), seconds: 0.4)
            await pause(700)
            await key(40, nil, [.maskControl, .maskAlternate, .maskCommand]); letGoOfModifiers()
            await pause(1800)
        }
        func leave() async { await move(to: CGPoint(x: 960, y: 760), seconds: 0.4); await pause(1200) }
        await move(to: CGPoint(x: icon.midX, y: icon.midY), seconds: 0.4)
        await pause(1500)
        check(await cards().isEmpty, "with resting switched off, the Dock stays as it is")
        await leave()
        await ask()
        check(await !cards().isEmpty, "recorded keys show the app's windows")
        await leave()
        // A minimized window still shows how it looked, also where macOS gives no picture of one.
        if let finder = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first?.processIdentifier,
           let window = await AXQueues.run(pid: finder, { AXWindow.windows(pid: finder, appName: "Finder", minimizedToo: true) }).first {
            await AXQueues.run(pid: finder) { window.setMinimized(false) }
            await pause(1500)
            await ask()
            await leave()
            await AXQueues.run(pid: finder) { window.setMinimized(true) }
            await pause(1500)
            await ask()
            let pictured = await elements(kAXButtonRole, identifier: "picture").map(\.label)
            check(pictured.contains { $0.hasPrefix(window.title) && $0.contains("Minimized") }, "a minimized window shows how it last looked: \(window.title) in \(pictured)")
            await leave()
        } else { check(false, "test setup: a Finder window") }
        if await choose("Try Each One…") {
            await pause(1200)
            let first = await elements(kAXStaticTextRole).map(\.label).joined()
            if let next = await restingButton("Next", wait: { await pause($0) }) { await click(next); await pause(1200) }
            let then = await elements(kAXStaticTextRole).map(\.label).joined()
            check(!first.isEmpty && !then.isEmpty && first != then, "the menu says how to try each thing, one at a time: \(first), then \(then)")
            if let done = await restingButton("Done", wait: { await pause($0) }) { await click(done); await pause(1000) }
        } else { check(false, "the menu offers to try each one") }
        check(await choose("Pause LiquidSnap"), "the menu offers Pause")
        await pause(800)
        await ask()
        check(await cards().isEmpty, "paused, the keys do nothing")
        await leave()
        check(await choose("Resume LiquidSnap"), "the menu offers Resume")
        await pause(1500)
        await ask()
        check(await !cards().isEmpty, "resumed, they work again")
        await leave()
        let screen = NSScreen.screens[0].frame
        await move(to: CGPoint(x: screen.width - 200, y: 620), seconds: 0.3)
        await move(to: CGPoint(x: screen.width - 1, y: 620), seconds: 0.3)
        await pause(1800)
        check(await buttonNamed("ExtraTest") != nil, "the menu bar apps come out at the side: \(await buttons().map(\.label))")
        await leave()
    }

    /// Chooses an item from LiquidSnap's own menu.
    private func choose(_ title: String) async -> Bool {
        let me = ProcessInfo.processInfo.processIdentifier
        let list = CGWindowListCopyWindowInfo(.optionAll, kCGNullWindowID) as? [[String: Any]] ?? []
        let pids = Set(list.filter { $0[kCGWindowOwnerName as String] as? String == "LiquidSnap" }.compactMap { $0[kCGWindowOwnerPID as String] as? Int32 }).subtracting([me])
        guard let pid = pids.first else { return false }
        return await AXQueues.run(pid: pid) {
            for icon in BarItems.all([(pid, "", nil)]) {
                AXUIElementPerformAction(icon.element, kAXPressAction as CFString) // Times out while the menu is open.
                func find(_ e: AXUIElement, _ depth: Int) -> AXUIElement? {
                    if (try? AXWindow.copy(e, kAXTitleAttribute)) as? String == title { return e }
                    guard depth < 4 else { return nil }
                    return ((try? AXWindow.copy(e, kAXChildrenAttribute)) as? [AXUIElement] ?? []).lazy.compactMap { find($0, depth + 1) }.first
                }
                for _ in 0..<10 {
                    Thread.sleep(forTimeInterval: 0.6) // A slow Mac takes a while to open it.
                    if let item = find(icon.element, 0) { AXUIElementPerformAction(item, kAXPressAction as CFString); return true }
                }
                AXUIElementPerformAction(icon.element, kAXCancelAction as CFString)
            }
            return false
        }
    }

    // MARK: Files and edges

    var home: URL { FileManager.default.homeDirectoryForCurrentUser }

    private func files() async {
        _ = started
        letGoOfModifiers()
        await folders()
        await edits()
        await intoWindow()
        await shelf()
    }

    func buttonNamed(_ prefix: String) async -> CGRect? { await buttons().first { $0.label.hasPrefix(prefix) }?.frame }

    /// The same once it has stopped moving: where a person would aim.
    func restingButton(_ prefix: String, wait: (Int) async -> Void) async -> CGRect? {
        var r = await buttonNamed(prefix)
        for _ in 0..<15 {
            await wait(150)
            let now = await buttonNamed(prefix)
            if let now, now == r { return now }
            r = now
        }
        return r
    }

    /// Drags a file through nested folders, then takes it out again.
    private func folders() async {
        let fm = FileManager.default, root = home.appendingPathComponent("Documents/Demo")
        try? fm.removeItem(at: root)
        for path in ["Clients/Juniper Studio/2026", "Clients/Maple", "Clients/Orchard", "Photos"] {
            try? fm.createDirectory(at: root.appendingPathComponent(path), withIntermediateDirectories: true)
        }
        for name in ["Invoice 12.pdf", "Invoice 13.pdf"] { try? Data("%PDF-1.4".utf8).write(to: root.appendingPathComponent(name)) }
        let open = Process()
        open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        open.arguments = [root.path]
        try? open.run()
        await pause(3000)
        guard let finder = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first?.processIdentifier,
              let w = await AXQueues.run(pid: finder, { AXWindow.windows(pid: finder, appName: "Finder").first { $0.title == "Demo" } }) else { check(false, "test setup: the Demo window"); return }
        await place(w, CGRect(x: 200, y: 160, width: 720, height: 420))
        await pause(800)
        func icon(_ name: String) async -> CGRect? {
            await AXQueues.run(pid: finder) {
                func walk(_ e: AXUIElement, _ depth: Int) -> CGRect? {
                    if (try? AXWindow.copy(e, "AXFilename")) as? String == name, let f = try? AXWindow.frame(of: e) { return f }
                    guard depth < 12 else { return nil }
                    for c in (try? AXWindow.copy(e, kAXChildrenAttribute)) as? [AXUIElement] ?? [] { if let f = walk(c, depth + 1) { return f } }
                    return nil
                }
                return walk(w.element, 0)
            }
        }
        func hold(_ file: String) async -> Bool {
            // Finder shows a returned file after a moment.
            for _ in 0..<10 { if await icon(file) != nil { break }; await pause(400) }
            guard let f = await icon(file), let c = await icon("Clients") else { check(false, "test setup: \(file) and Clients are visible"); return false }
            await move(to: CGPoint(x: f.midX, y: f.midY), seconds: 0.4)
            await press()
            await pause(150)
            await drag(by: CGPoint(x: c.midX - f.midX, y: c.midY - f.midY), seconds: 0.9)
            await hover(1300)
            // Finder can be busy for a second or two on these Macs, and the app has to wait for it.
            for _ in 0..<10 where await buttons().isEmpty { say("      waiting for the columns"); await hover(300) }
            return true
        }
        func steer(_ name: String, settle: Int = 900) async -> Bool {
            guard let r = await restingButton(name, wait: { await hover($0) }) else { check(false, "\(name) is offered: \(await buttons().map(\.label))"); return false }
            await drag(by: CGPoint(x: r.midX - cursor.x, y: r.midY - cursor.y), seconds: 0.5)
            await hover(settle)
            return true
        }
        guard await hold("Invoice 12.pdf") else { return }
        check(await buttonNamed("Juniper Studio") != nil, "resting a file on a folder opens it in columns")
        if await steer("Juniper Studio"), await steer("2026", settle: 500) {
            await release()
            await pause(1500)
            check(fm.fileExists(atPath: root.appendingPathComponent("Clients/Juniper Studio/2026/Invoice 12.pdf").path), "the file went two folders deep")
            check(!fm.fileExists(atPath: root.appendingPathComponent("Invoice 12.pdf").path), "and left its old place")
            if let undo = await buttonNamed("Undo") {
                await click(undo)
                await pause(1200)
                check(fm.fileExists(atPath: root.appendingPathComponent("Invoice 12.pdf").path), "Undo brings it back")
            } else { check(false, "the note offers Undo") }
        } else { await release() }
        await pause(800)

        // The next invoice: the same place is on top. Then find a folder by typing.
        if await hold("Invoice 13.pdf") {
            let rows = await buttons().sorted { $0.frame.minY < $1.frame.minY }.map(\.label)
            check(rows.first == "Juniper Studio", "the last place for an invoice is first: \(rows)")
            await type("maple")
            await pause(900)
            if await steer("Maple", settle: 300) {
                await release()
                await pause(1200)
                check(fm.fileExists(atPath: root.appendingPathComponent("Clients/Maple/Invoice 13.pdf").path), "typing part of a name finds a folder to drop into")
            } else { await release() }
        }
        await pause(6500) // The note leaves by itself.

        // Take it out again: Option twice on the folder.
        if let c = await icon("Clients") {
            await move(to: CGPoint(x: c.midX, y: c.midY), seconds: 0.4)
            await doubleTap()
            await pause(1300)
            check(await buttonNamed("Maple") != nil, "double-tapping Option on a folder shows what is inside")
            await key(125); await key(125); await key(36)
            await pause(900)
            check(await buttonNamed("Invoice 13.pdf") != nil, "the arrows and Return reach a file: \(await buttons().map(\.label))")
            await key(53)
            await pause(700)
            check(await buttons().isEmpty, "Escape closes the columns")
        }

        // A new folder on the way, then a copy with Option.
        if await hold("Invoice 12.pdf") {
            if let new = await elements(kAXStaticTextRole).first(where: { $0.label.contains("New Folder") })?.frame {
                await drag(by: CGPoint(x: new.midX - cursor.x, y: new.midY - cursor.y), seconds: 0.5)
                await hover(1400)
                await type("Winter"); await key(36)
                await pause(900)
                let made = root.appendingPathComponent("Clients/Winter")
                for _ in 0..<30 { if fm.fileExists(atPath: made.path) { break }; await hover(150) }
                check(fm.fileExists(atPath: made.path), "resting on New Folder and typing a name makes one")
                // It comes up under the file, so let go right there.
                do {
                    await hover(900)
                    option = true
                    await hover(500)
                    await release()
                    await pause(1500)
                    option = false; letGoOfModifiers()
                    check(fm.fileExists(atPath: made.appendingPathComponent("Invoice 12.pdf").path) && fm.fileExists(atPath: root.appendingPathComponent("Invoice 12.pdf").path), "with Option held the file is copied")
                }
            } else { await release(); check(false, "New Folder is offered: \(await elements(kAXStaticTextRole).map(\.label))") }
            await pause(6500)
        }

        // Folders in the Dock and in the sidebar.
        let inbox = home.appendingPathComponent("Downloads/Bills")
        try? fm.removeItem(at: inbox)
        try? fm.createDirectory(at: inbox, withIntermediateDirectories: true)
        if let f = await icon("Invoice 12.pdf"), let dock = DockIcons.pid, let folder = await AXQueues.run(pid: dock, { DockIcons.frame(appName: "Downloads", dock: dock) }) {
            await move(to: CGPoint(x: f.midX, y: f.midY), seconds: 0.4)
            await press(); await pause(150)
            await drag(by: CGPoint(x: folder.midX - f.midX, y: folder.midY - f.midY), seconds: 1)
            await hover(2200)
            if await steer("Bills", settle: 2200) {
                await release()
                await pause(1800)
                check(fm.fileExists(atPath: inbox.appendingPathComponent("Invoice 12.pdf").path), "a folder in the Dock opens in columns and takes the file")
                if let undo = await buttonNamed("Undo") { await click(undo); await pause(1500) }
            } else { await release() }
            try? fm.moveItem(at: inbox.appendingPathComponent("Invoice 12.pdf"), to: root.appendingPathComponent("Invoice 12.pdf"))
            try? fm.removeItem(at: inbox)
            await pause(6000)
        } else { check(false, "test setup: Downloads is in the Dock") }
        let row = await AXQueues.run(pid: finder) { () -> CGRect? in
            func walk(_ e: AXUIElement, _ depth: Int) -> CGRect? {
                if (try? AXWindow.copy(e, kAXRoleAttribute)) as? String == kAXStaticTextRole, (try? AXWindow.copy(e, kAXValueAttribute)) as? String == "Documents" { return try? AXWindow.frame(of: e) }
                guard depth < 10 else { return nil }
                for c in (try? AXWindow.copy(e, kAXChildrenAttribute)) as? [AXUIElement] ?? [] { if let f = walk(c, depth + 1) { return f } }
                return nil
            }
            return walk(w.element, 0)
        }
        if let row, let f = await icon("Invoice 12.pdf") {
            await move(to: CGPoint(x: f.midX, y: f.midY), seconds: 0.4)
            await press(); await pause(150)
            await drag(by: CGPoint(x: row.midX - f.midX, y: row.midY - f.midY), seconds: 0.9)
            await hover(2000)
            check(await buttonNamed("Demo") != nil, "a folder in the sidebar opens in columns: \(await buttons().map(\.label))")
            await drag(by: CGPoint(x: f.midX - cursor.x, y: f.midY + 200 - cursor.y), seconds: 0.6)
            await pause(500)
            await release()
            await pause(2000)
            check(await buttonNamed("Demo") == nil && fm.fileExists(atPath: root.appendingPathComponent("Invoice 12.pdf").path), "moving away closes them and leaves the file")
        } else { check(false, "test setup: Documents in the sidebar") }
    }

    /// A synthetic shortcut can leave its modifiers held for everything after it.
    func letGoOfModifiers() {
        let e = CGEvent(keyboardEventSource: nil, virtualKey: 58, keyDown: false)
        e?.type = .flagsChanged; e?.flags = []
        e?.post(tap: .cghidEventTap)
    }

    /// Edits a photo right where it sits, on the desktop.
    private func edits() async {
        let fm = FileManager.default, desktop = home.appendingPathComponent("Desktop")
        let photo = desktop.appendingPathComponent("Harbour.jpg")
        guard let image = try? PhotoEdits.draw(CGSize(width: 1600, height: 1000), opaque: true, { c in
            for i in 0..<40 { c.setFillColor(CGColor(srgbRed: CGFloat(i) / 40, green: 0.5, blue: 0.9, alpha: 1)); c.fill(CGRect(x: i * 40, y: 0, width: 40, height: 1000)) }
        }), let data = try? PhotoEdits.data(image, .jpeg, quality: 1), (try? data.write(to: photo)) != nil else { check(false, "test setup: a photo"); return }
        await pause(3000)
        guard let finder = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first?.processIdentifier else { return }
        // The desktop belongs to Finder too.
        let spot = await AXQueues.run(pid: finder) { () -> CGRect? in
            func walk(_ e: AXUIElement, _ depth: Int) -> CGRect? {
                let name = (try? AXWindow.copy(e, "AXFilename")) as? String ?? (try? AXWindow.copy(e, kAXTitleAttribute)) as? String
                if name?.hasPrefix("Harbour") == true, let f = try? AXWindow.frame(of: e) { return f }
                guard depth < 8 else { return nil }
                for c in (try? AXWindow.copy(e, kAXChildrenAttribute)) as? [AXUIElement] ?? [] { if let f = walk(c, depth + 1) { return f } }
                return nil
            }
            return walk(AXUIElementCreateApplication(finder), 0)
        }
        guard let spot else { check(false, "test setup: the photo shows on the desktop"); return }
        await move(to: CGPoint(x: spot.midX, y: spot.midY), seconds: 0.5)
        await pause(300)
        let hit = await AXQueues.run(pid: finder) { FinderItem.files(at: CGPoint(x: spot.midX, y: spot.midY)) }
        check(hit?.urls == [photo.standardizedFileURL], "the file under the pointer is known: \(String(describing: hit))")
        await doubleTap()
        await pause(1500)
        var rows = await buttons().map(\.label)
        check(rows.contains("Make Smaller") && rows.contains("More"), "double-tapping Option on a photo shows what can be done: \(rows)")
        await type("dup")
        await pause(600)
        rows = await buttons().map(\.label)
        check(rows == ["Duplicate"], "typing finds a tool: \(rows)")
        await key(36)
        await pause(1500)
        check(fm.fileExists(atPath: desktop.appendingPathComponent("Harbour copy.jpg").path), "Return does it, into a new file")
        if let undo = await buttonNamed("Undo") {
            await click(undo)
            await pause(1000)
            check(!fm.fileExists(atPath: desktop.appendingPathComponent("Harbour copy.jpg").path), "Undo takes it away")
        } else { check(false, "the note offers Undo") }

        // Crop to a square in the panel.
        await move(to: CGPoint(x: spot.midX, y: spot.midY), seconds: 0.4)
        await doubleTap()
        await pause(1000)
        check(await buttons().min { $0.frame.minY < $1.frame.minY }?.label == "Duplicate", "the last tool used is first")
        await type("crop")
        await pause(300)
        await key(36)
        await pause(1500)
        if let square = await restingButton("Square", wait: { await pause($0) }) {
            await click(square)
            await pause(800)
            if let done = await restingButton("Done", wait: { await pause($0) }) { await click(done) }
            await pause(2000)
            let made = desktop.appendingPathComponent("Harbour cropped.jpg")
            let size = (try? PhotoEdits.load(made)).map { [$0.width, $0.height] }
            check(size == [1000, 1000], "cropped to a square: \(size ?? [])")
        } else { check(false, "Crop opens with its shapes: \(await buttons().map(\.label))") }
        await pause(500)
        for name in ["Harbour.jpg", "Harbour cropped.jpg"] { try? fm.removeItem(at: desktop.appendingPathComponent(name)) }
        await key(53)
        await pause(6500)
    }

    /// Takes a file from a Finder window to a minimized one, by way of the Dock.
    private func intoWindow() async {
        let fm = FileManager.default, root = home.appendingPathComponent("Documents/Demo")
        try? Data("note".utf8).write(to: root.appendingPathComponent("Note.txt"))
        try? fm.createDirectory(at: home.appendingPathComponent("Documents/Inbox"), withIntermediateDirectories: true)
        let open = Process()
        open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        open.arguments = [home.appendingPathComponent("Documents/Inbox").path]
        try? open.run()
        await pause(2500)
        guard let finder = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first?.processIdentifier, let dock = DockIcons.pid,
              let inbox = await AXQueues.run(pid: finder, { AXWindow.windows(pid: finder, appName: "Finder").first { $0.title == "Inbox" } }),
              dock != 0 else { check(false, "test setup: the Inbox window"); return }
        await place(inbox, CGRect(x: 700, y: 200, width: 640, height: 400))
        await AXQueues.run(pid: finder) { inbox.setMinimized(true) }
        await pause(1800)
        let source = await AXQueues.run(pid: finder) { () -> CGRect? in
            guard let w = AXWindow.windows(pid: finder, appName: "Finder").first(where: { $0.title == "Demo" }) else { return nil }
            w.raise()
            func walk(_ e: AXUIElement, _ depth: Int) -> CGRect? {
                if (try? AXWindow.copy(e, "AXFilename")) as? String == "Note.txt", let f = try? AXWindow.frame(of: e) { return f }
                guard depth < 12 else { return nil }
                for c in (try? AXWindow.copy(e, kAXChildrenAttribute)) as? [AXUIElement] ?? [] { if let f = walk(c, depth + 1) { return f } }
                return nil
            }
            return walk(w.element, 0)
        }
        // Measured now: a minimized window adds an icon, and the Dock's others move over.
        guard let icon = await AXQueues.run(pid: dock, { DockIcons.frame(appName: "Finder", dock: dock) }) else { check(false, "test setup: Finder in the Dock"); return }
        guard let source else { check(false, "test setup: the note in the Demo window"); return }
        await move(to: CGPoint(x: source.midX, y: source.midY), seconds: 0.4)
        await press()
        await pause(150)
        await drag(by: CGPoint(x: icon.midX - source.midX, y: icon.midY - source.midY), seconds: 1)
        await hover(1500)
        // Drops are pressed where they come to rest, not on their way.
        var cards = await cards()
        for _ in 0..<20 {
            await hover(250)
            let now = await self.cards()
            if now.count == cards.count, now.count > 1, zip(now, cards).allSatisfy({ hypot($0.frame.minX - $1.frame.minX, $0.frame.minY - $1.frame.minY) < 1 }) { break }
            cards = now
        }
        check(cards.contains { $0.label.hasPrefix("Inbox") }, "resting a file on the Dock brings the app's windows: \(cards.map(\.label))")
        if let card = cards.first(where: { $0.label.hasPrefix("Inbox") }) {
            await drag(by: CGPoint(x: card.frame.midX - cursor.x, y: card.frame.midY - cursor.y), seconds: 0.7)
            await hover(1800)
            let f = frame(inbox)
            check(f != nil, "slowing down in one opens the real window")
            // Long enough for macOS to bring forward whatever the file waits over.
            await hover(3000)
            check(ListedWindow.current().first?.key == inbox.windowID, "and it stays in front while the file is on its way: \(ListedWindow.current().first?.appName ?? "nothing")")
            if let f { await drag(by: CGPoint(x: f.midX + 60 - cursor.x, y: f.midY + 40 - cursor.y), seconds: 0.6); await pause(800) }
            await release()
            await pause(1200)
            check(fm.fileExists(atPath: home.appendingPathComponent("Documents/Inbox/Note.txt").path), "letting go puts the file there")
            await move(to: CGPoint(x: 1500, y: 860), seconds: 0.5)
            let left = clock.now
            await pause(2000)
            while frame(inbox) != nil, clock.now - left < .seconds(9) { await pause(100) }
            check(frame(inbox) == nil, String(format: "and the window goes back into the Dock, after %.1f s", (clock.now - left) / .seconds(1)))
        } else { await release() }
        await pause(800)
    }

    private var extra: NSStatusItem?

    func doubleTap(_ key: CGKeyCode = 58, _ flag: CGEventFlags = .maskAlternate) async {
        for _ in 0..<2 {
            for down in [true, false] {
                let e = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: down)
                e?.type = .flagsChanged
                e?.flags = down ? flag : []
                e?.post(tap: .cghidEventTap)
                await pause(60)
            }
        }
    }

    private func shelf() async {
        let h = NSScreen.screens[0].frame.height
        // A real screenshot with the system's own shortcut (Command-Shift-3).
        for down in [true, false] {
            let key = CGEvent(keyboardEventSource: nil, virtualKey: 20, keyDown: down)
            key?.flags = [.maskCommand, .maskShift]
            key?.post(tap: .cghidEventTap)
        }
        let folder = home.appendingPathComponent("Pictures/LiquidSnap")
        func landed() -> [String] { (try? FileManager.default.contentsOfDirectory(atPath: folder.path))?.filter { !$0.hasPrefix(".") } ?? [] }
        let asked = clock.now
        while landed().isEmpty, clock.now - asked < .seconds(12) { await pause(200) }
        check(!landed().isEmpty, "a real screenshot lands in the shelf's folder: \(landed())")
        await pause(1500)
        await move(to: CGPoint(x: 300, y: h / 2), seconds: 0.3)
        await move(to: CGPoint(x: 0, y: h / 2), seconds: 0.4)
        await pause(1500)
        let shown = await shelfItems()
        check(!shown.isEmpty && Set(shown.map(\.label)).isSubset(of: Set(landed())), "resting at the edge shows it: \(shown.map(\.label))")
        // Search for a word that can only come from reading the picture.
        await pause(4000)
        await type("zebra")
        await pause(700)
        check(await shelfItems().isEmpty, "searching for something else hides it")
        await key(53)
        await pause(500)
        check(await !shelfItems().isEmpty, "Escape clears the search")
        await type("finder")
        // Reading a picture can take a while on a slow Mac.
        for _ in 0..<20 { await pause(700); if await !shelfItems().isEmpty { break } }
        check(await !shelfItems().isEmpty, "it is found by a word in the picture")
        await key(53)
        await pause(400)
        if let first = await shelfItems().first {
            // Drag it out into a Finder window, which the last scene left empty of it.
            let demo = home.appendingPathComponent("Documents/Demo")
            func drop(at p: CGPoint) async {
                await move(to: CGPoint(x: first.frame.midX, y: first.frame.midY), seconds: 0.3)
                await carry(to: p)
                await pause(1800)
            }
            func has(_ folder: URL) -> Bool { FileManager.default.fileExists(atPath: folder.appendingPathComponent(first.label).path) }
            await drop(at: CGPoint(x: 860, y: 500))
            check(has(demo), "dragging it out drops the file into a Finder window")
            await move(to: CGPoint(x: 0, y: h / 2), seconds: 0.5)
            await pause(1200)
            if has(demo) { try? FileManager.default.moveItem(at: demo.appendingPathComponent(first.label), to: folder.appendingPathComponent(first.label)); await pause(1500) }
            await drop(at: CGPoint(x: 1560, y: 930))
            check(has(home.appendingPathComponent("Desktop")), "and onto the desktop")
        }
        await move(to: CGPoint(x: 900, y: h / 2), seconds: 0.4)
        await pause(1500)
        check(await shelfItems().isEmpty, "moving away closes the shelf")
    }

    private func shelfItems() async -> [(label: String, frame: CGRect)] { await elements(kAXImageRole).filter { $0.frame.width > 100 } }

    func key(_ code: CGKeyCode, _ text: String? = nil, _ flags: CGEventFlags = []) async {
        for down in [true, false] {
            let key = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down)
            key?.flags = flags
            if let text {
                let unit = Array(text.utf16)
                key?.keyboardSetUnicodeString(stringLength: unit.count, unicodeString: unit)
            }
            key?.post(tap: .cghidEventTap)
        }
        await pause(90)
    }
    func type(_ text: String) async { for c in text { await key(0, String(c)) } }

    // MARK: Windows

    func frame(_ w: AXWindow) -> CGRect? { ListedWindow.current().first { $0.key == w.windowID }?.frame }

    private func place(_ w: AXWindow, _ target: CGRect) async {
        // An app that has only just launched can drop or undo a request, so check and ask again.
        for attempt in 1...8 {
            await AXQueues.run(pid: w.pid) {
                w.raise()
                _ = FrameApplier.apply(target: target, original: target, visible: target, to: w)
            }
            await pause(400)
            if let f = frame(w), abs(f.minX - target.minX) <= 2, abs(f.minY - target.minY) <= 2,
               abs(f.width - target.width) <= 30, abs(f.height - target.height) <= 30 { return }
            say("\(w.appName) is not in place after attempt \(attempt)")
            await pause(600)
        }
        check(false, "test setup: \(w.appName) can be placed")
    }

    func window(of name: String) async -> AXWindow? {
        for _ in 0..<20 {
            for app in NSWorkspace.shared.runningApplications where app.localizedName == name {
                let pid = app.processIdentifier
                if let w = await AXQueues.run(pid: pid, { AXWindow.windows(pid: pid, appName: name) }).first(where: { $0.windowID != nil }) { return w }
            }
            await pause(500)
        }
        return nil
    }

    // MARK: Mouse

    var cursor = CGPoint(x: 400, y: 400)

    private var option = false
    var command = false
    private func post(_ type: CGEventType) {
        let e = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: cursor, mouseButton: .left)
        e?.flags = command ? .maskCommand : option ? .maskAlternate : [] // Otherwise the last shortcut's modifiers stay held, and Finder copies.
        e?.post(tap: .cghidEventTap)
    }
    func press() async { post(.leftMouseDown); await pause(60) }
    func release() async { post(.leftMouseUp); await pause(30) }

    /// Takes hold of the title bar near its right end, clear of tabs and traffic lights.
    private func grab(_ w: AXWindow) async {
        guard let f = frame(w) else { return }
        // macOS 27 has a button there in Finder's windows, and nothing just past the title.
        let x = if #available(macOS 27, *), w.appName == "Finder" { f.minX + f.width * 0.5 } else { f.maxX - 60 }
        await move(to: CGPoint(x: x, y: f.minY + 9), seconds: 0.4)
        await press()
    }

    /// Holds something almost still. A real hand is never quite still, and macOS only looks for
    /// what is under a held file when the pointer moves.
    private func hover(_ ms: Int) async {
        let until = clock.now + .milliseconds(ms), at = cursor
        var right = true
        while clock.now < until {
            cursor = CGPoint(x: at.x + (right ? 1 : 0), y: at.y); right.toggle()
            post(.leftMouseDragged)
            await pause(40)
        }
    }

    func move(to p: CGPoint, seconds: Double) async { await travel(to: p, seconds, .mouseMoved) }
    /// Takes the file under the pointer somewhere else. Nobody lets go before they see it in hand,
    /// and on a slow Mac macOS takes seconds to put it there.
    func carry(to p: CGPoint, seconds: Double = 1.2) async {
        await pause(500)
        let board = NSPasteboard(name: .drag), before = board.changeCount, start = cursor
        await press()
        await drag(by: CGPoint(x: p.x - start.x, y: p.y - start.y), seconds: seconds)
        for _ in 0..<20 where board.changeCount == before { say("      the file isn't in hand yet"); await hover(250) }
        await hover(900)
        await release()
    }

    func drag(by d: CGPoint, seconds: Double) async {
        await travel(to: CGPoint(x: cursor.x + d.x, y: cursor.y + d.y), seconds, .leftMouseDragged)
    }

    private func travel(to end: CGPoint, _ seconds: Double, _ type: CGEventType) async {
        let start = cursor, from = clock.now
        while true {
            let t = min(1, (clock.now - from) / .seconds(seconds))
            let e = t * t * (3 - 2 * t)
            cursor = CGPoint(x: start.x + (end.x - start.x) * e, y: start.y + (end.y - start.y) * e)
            post(type)
            if t >= 1 { return }
            await pause(8)
        }
    }
}
