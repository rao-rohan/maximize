import AppKit
import CoreAudio
import EventKit
import ServiceManagement
import SnapCore

/// The installed app: opening at login, the lines about macOS's own icons that need a permission,
/// and a window that fills a screen of its own.
extension DemoDriver {
    func system() async {
        _ = started
        letGoOfModifiers()
        await login()
        await soundOutput()
        await song()
        await meeting()
        await fullScreen()
    }

    /// From a second copy of the app, started by itself, because macOS asks who started a program.
    static func addMeeting() -> Bool {
        let store = EKEventStore()
        guard EKEventStore.authorizationStatus(for: .event) == .fullAccess else { return false }
        let event = EKEvent(eventStore: store)
        event.title = "Harbour review"
        event.startDate = Date(timeIntervalSinceNow: 1800); event.endDate = Date(timeIntervalSinceNow: 3600)
        if let calendar = store.defaultCalendarForNewEvents { event.calendar = calendar } else {
            let calendar = EKCalendar(for: .event, eventStore: store)
            calendar.title = "Work"
            guard let source = store.sources.first(where: { $0.sourceType == .local }) ?? store.sources.first else { return false }
            calendar.source = source
            guard (try? store.saveCalendar(calendar, commit: true)) != nil else { return false }
            event.calendar = calendar
        }
        return (try? store.save(event, span: .thisEvent, commit: true)) != nil
    }

    private func login() async {
        check(SMAppService.mainApp.status != .enabled, "not opened at login at first")
        let switched = "Open LiquidSnap at login"
        guard let toggle = await control([switched]) else { check(false, "settings have the switch for opening at login"); return }
        await click(toggle)
        await pause(1500)
        check(SMAppService.mainApp.status == .enabled, "switched on in settings, macOS opens it at login")
        await click(toggle)
        await pause(1500)
        check(SMAppService.mainApp.status != .enabled, "and switched off, no longer")
        await key(13, nil, .maskCommand) // Close settings.
        letGoOfModifiers()
        await pause(800)
    }

    /// Rests on one of macOS's icons and returns what the drip says.
    private func rest(on icon: BarIcon) async -> [String]? {
        await move(to: CGPoint(x: 700, y: 400), seconds: 0.3)
        await pause(900)
        let bar = NSScreen.screens[0].frame.width
        // Where it is, asked the way the app does.
        var place: CGRect?
        for x in stride(from: bar - 20, to: bar / 2, by: -12) {
            let hit = await AXQueues.run(pid: -2) { BarItems.icon(at: CGPoint(x: x, y: 12)) }
            if hit?.icon == icon { place = hit?.frame; break }
        }
        guard let place else { return nil }
        await move(to: CGPoint(x: place.midX, y: place.midY), seconds: 0.5)
        await pause(2200)
        return await elements(kAXStaticTextRole).map(\.label)
    }

    private func soundOutput() async {
        let before = Self.output
        guard let said = await rest(on: .sound) else { check(false, "the sound icon is in the menu bar"); return }
        check(said.contains { $0.contains(Self.name(before)) }, "resting on sound says where it plays: \(said)")
        guard let use = await buttonNamed("Use") else { check(false, "the other output is offered: \(await buttons().map(\.label))"); return }
        await click(use)
        await pause(1200)
        check(Self.output != before, "Use switches to the other: \(Self.name(before)) to \(Self.name(Self.output))")
        await pause(600)
        if let back = await buttonNamed("Use") { await click(back); await pause(1000) }
        check(Self.output == before, "and back")
    }

    private func song() async {
        let open = Process()
        open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        open.arguments = ["-g", "-a", "Music", "/tmp/Tide.m4a"]
        try? open.run()
        await pause(9000)
        // Resting there makes macOS ask whether LiquidSnap may talk to Music.
        guard await rest(on: .nowPlaying) != nil else { check(false, "the playing icon is in the menu bar"); return }
        if let allow = await systemButton(["Allow", "OK"]) { await click(allow); await pause(1500) } else { say("      macOS didn't ask about Music") }
        let said = await rest(on: .nowPlaying) ?? []
        check(said.contains { $0.contains("Tide") }, "resting there names the song: \(said)")
        guard let button = await control(["Pause", "Play"]) else { check(false, "it can be paused: \(await buttons().map(\.label))"); return }
        let label = await buttons().map(\.label)
        await click(button)
        await pause(2500)
        check(await buttons().map(\.label) != label, "the button pauses or plays: \(label) then \(await buttons().map(\.label))")
    }

    private func meeting() async {
        _ = await rest(on: .clock)
        guard let ask = await buttonNamed("Allow") else { check(false, "the clock offers the next meeting: \(await buttons().map(\.label))"); return }
        await click(ask)
        await pause(3000)
        guard let allow = await systemButton(["Allow Full Access", "OK", "Allow"]) else { check(false, "macOS asks about the calendar"); return }
        await click(allow)
        await pause(2000)
        let add = Process()
        add.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        add.arguments = ["-n", "-g", "-W", "-a", Bundle.main.bundlePath, "--args", "--drive-meeting"]
        try? add.run()
        await pause(5000)
        let said = await rest(on: .clock) ?? []
        check(said.contains("Harbour review"), "once allowed, the clock names the next meeting: \(said)")
    }

    private func fullScreen() async {
        guard let window = await window(of: "Terminal"), let finder = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first,
              let dock = DockIcons.pid else { check(false, "test setup: Terminal and the Dock"); return }
        func set(_ on: Bool) async { await AXQueues.run(pid: window.pid) { _ = AXUIElementSetAttributeValue(window.element, "AXFullScreen" as CFString, on ? kCFBooleanTrue : kCFBooleanFalse) }; await pause(3000) }
        func isShown() -> Bool { window.windowID.map { id in ListedWindow.current().contains { $0.key == id } } ?? false }
        await set(true)
        finder.activate()
        await pause(2500)
        check(!isShown(), "test setup: Terminal fills a screen of its own, out of sight")
        guard let icon = await AXQueues.run(pid: dock, { DockIcons.frame(appName: "Terminal", dock: dock) }) else { check(false, "test setup: Terminal in the Dock"); return }
        await move(to: CGPoint(x: icon.midX, y: icon.minY - 200), seconds: 0.4)
        await move(to: CGPoint(x: icon.midX, y: icon.midY), seconds: 0.5)
        await pause(2200)
        let found = await cards()
        check(!found.isEmpty, "resting on its app in the Dock shows it all the same: \(found.map(\.label))")
        if let card = found.first {
            await click(card.frame)
            await pause(3000)
            check(isShown(), "and a click goes there")
        }
        await set(false)
    }

    // MARK: Finding things in other programs

    /// The frame of a button or switch with one of these names, in LiquidSnap's own windows.
    private func control(_ names: [String]) async -> CGRect? {
        guard let pid = liquidSnap else { return nil }
        return await Self.button(names, in: pid)
    }

    /// The same in whatever window macOS asks its questions.
    private func systemButton(_ names: [String]) async -> CGRect? {
        let mine: Set<pid_t> = [liquidSnap ?? 0, ProcessInfo.processInfo.processIdentifier]
        for _ in 0..<20 {
            let list = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]] ?? []
            var seen = mine
            for info in list where (info[kCGWindowLayer as String] as? Int ?? 0) >= 0 {
                guard let pid = info[kCGWindowOwnerPID as String] as? pid_t, seen.insert(pid).inserted, let found = await Self.button(names, in: pid) else { continue }
                say("      macOS asks, through \(info[kCGWindowOwnerName as String] ?? "?")")
                return found
            }
            await pause(500)
        }
        return nil
    }

    private static func button(_ names: [String], in pid: pid_t) async -> CGRect? {
        await AXQueues.run(pid: pid) {
            let app = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(app, 1)
            func walk(_ e: AXUIElement, _ depth: Int) -> CGRect? {
                let role = (try? AXWindow.copy(e, kAXRoleAttribute)) as? String
                if role == kAXButtonRole || role == kAXCheckBoxRole {
                    let said = [kAXTitleAttribute, kAXDescriptionAttribute].compactMap { (try? AXWindow.copy(e, $0)) as? String }
                    guard said.contains(where: names.contains) else { return nil }
                    return try? AXWindow.frame(of: e)
                }
                guard depth < 14 else { return nil }
                for child in (try? AXWindow.copy(e, kAXChildrenAttribute)) as? [AXUIElement] ?? [] { if let f = walk(child, depth + 1) { return f } }
                return nil
            }
            for w in (try? AXWindow.copy(app, kAXWindowsAttribute)) as? [AXUIElement] ?? [] { if let f = walk(w, 0) { return f } }
            return nil
        }
    }

    private static var output: AudioDeviceID {
        var id = AudioDeviceID(0), size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &id)
        return id
    }
    private static func name(_ id: AudioDeviceID) -> String {
        var name: Unmanaged<CFString>?, size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        var address = AudioObjectPropertyAddress(mSelector: kAudioObjectPropertyName, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        guard withUnsafeMutablePointer(to: &name, { AudioObjectGetPropertyData(id, &address, 0, nil, &size, $0) }) == noErr else { return "none" }
        return (name?.takeRetainedValue() as String?) ?? "none"
    }
}
