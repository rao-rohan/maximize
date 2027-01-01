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
        // macOS asks about a new app that pictures the screen, on top of everything else.
        // So does the program that records this, on macOS 15 more than once.
        for _ in 0..<10 {
            guard let allow = await systemButton(["Allow"], seconds: 3) else { break }
            await click(allow)
            await pause(1000)
        }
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
        guard let toggle = await settingsSwitch("Open LiquidSnap at login") else { check(false, "settings have the switch for opening at login"); return }
        await click(toggle)
        await pause(1500)
        check(SMAppService.mainApp.status == .enabled, "switched on in settings, macOS opens it at login")
        await click(toggle)
        await pause(1500)
        check(SMAppService.mainApp.status != .enabled, "and switched off, no longer")
        await key(13, nil, .maskCommand)
        letGoOfModifiers()
        await pause(1000)
        check(await settingsSwitch("Open LiquidSnap at login") == nil, "Command-W closes settings")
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
        guard Self.outputs > 1 else { say("      this Mac has one sound output, so there is nothing to switch to"); return }
        guard let use = await buttonNamed("Use") else { check(false, "the other output is offered: \(await buttons().map(\.label))"); return }
        await click(use)
        await pause(1200)
        check(Self.output != before, "Use switches to the other: \(Self.name(before)) to \(Self.name(Self.output))")
        await pause(600)
        if let back = await buttonNamed("Use") { await click(back); await pause(1000) }
        check(Self.output == before, "and back")
    }

    private func song() async {
        openWith(["-g", "-a", "Music", "/tmp/Tide.m4a"])
        await pause(8000)
        // Music's welcome, the first time it is opened.
        if let music = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.Music").first,
           let begin = await Self.button(["Start Listening", "Continue"], in: music.processIdentifier) {
            await click(begin)
            await pause(3000)
            openWith(["-g", "-a", "Music", "/tmp/Tide.m4a"])
            await pause(3000)
        }
        // Resting there makes macOS ask whether LiquidSnap may talk to Music.
        guard await rest(on: .nowPlaying) != nil else { check(false, "the playing icon is in the menu bar"); return }
        if let allow = await systemButton(["Allow", "OK"]) { await click(allow); await pause(1500) } else { say("      macOS didn't ask about Music") }
        let said = await rest(on: .nowPlaying) ?? []
        check(said.contains { $0.contains("Tide") }, "resting there names the song: \(said)")
        guard let button = await control(["Pause", "Play"]) else { check(false, "it can be paused: \(await buttons().map(\.label))"); return }
        let wasPlaying = await control(["Pause"]) != nil, other = wasPlaying ? "Play" : "Pause"
        await click(button)
        check(await becomes(within: 2000) { await control([other]) != nil }, "the button answers at once: now \(await buttons().map(\.label))")
        await pause(8000) // By now it shows what Music says itself.
        check(await control([other]) != nil, "and Music did it: \(await buttons().map(\.label))")
    }

    private func meeting() async {
        _ = await rest(on: .clock)
        guard let ask = await buttonNamed("Allow") else { check(false, "the clock offers the next meeting: \(await buttons().map(\.label))"); return }
        await click(ask)
        await pause(3000)
        guard let allow = await systemButton(["Allow Full Access", "OK", "Allow"]) else { check(false, "macOS asks about the calendar"); return }
        await click(allow)
        await pause(2000)
        openWith(["-n", "-g", "-a", Bundle.main.bundlePath, "--args", "--drive-meeting"])
        await pause(5000)
        let said = await rest(on: .clock) ?? []
        check(said.contains("Harbour review"), "once allowed, the clock names the next meeting: \(said)")
    }

    private func openWith(_ arguments: [String]) {
        do { _ = try Process.run(URL(fileURLWithPath: "/usr/bin/open"), arguments: arguments) } catch { say("      open failed: \(error)") }
    }

    private func fullScreen() async {
        openWith(["-a", "Terminal"])
        await pause(2500)
        guard let window = await window(of: "Terminal"),
              let dock = DockIcons.pid else { check(false, "test setup: Terminal and the Dock"); return }
        func set(_ on: Bool) async {
            for _ in 0..<4 {
                let error = await AXQueues.run(pid: window.pid) { AXUIElementSetAttributeValue(window.element, "AXFullScreen" as CFString, on ? kCFBooleanTrue : kCFBooleanFalse) }
                await pause(2500)
                let now = await AXQueues.run(pid: window.pid) { (try? AXWindow.copy(window.element, "AXFullScreen")) as? Bool == true }
                if now == on { return }
                say("      full screen \(on): error \(error.rawValue), now \(now)")
            }
        }
        func isShown() -> Bool { window.windowID.map { id in ListedWindow.current().contains { $0.key == id } } ?? false }
        await set(true)
        openWith(["-a", "Finder"])
        await pause(2500)
        check(!isShown(), "test setup: Terminal fills a screen of its own, out of sight")
        guard let icon = await AXQueues.run(pid: dock, { DockIcons.frame(appName: "Terminal", dock: dock) }) else { check(false, "test setup: Terminal in the Dock"); return }
        await move(to: CGPoint(x: icon.midX, y: icon.minY - 200), seconds: 0.4)
        await move(to: CGPoint(x: icon.midX, y: icon.midY), seconds: 0.5)
        await pause(2200)
        let found = await cards()
        let listed = ListedWindow.elsewhere(pid: window.pid).map(\.title), menu = await AXQueues.run(pid: window.pid) { AXWindow.menus(pid: window.pid).map { $0.map(\.title) } }
        say("      windows elsewhere: \(listed), menu: \(menu)")
        check(found.contains { $0.label.contains("bash") }, "resting on its app in the Dock shows it all the same: \(found.map(\.label))")
        if let card = found.first(where: { $0.label.contains("bash") }) {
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

    /// The switch on the same row as a line of text.
    private func settingsSwitch(_ text: String) async -> CGRect? {
        guard let pid = liquidSnap else { return nil }
        return await AXQueues.run(pid: pid) {
            let app = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(app, 1)
            var row: CGRect?, switches: [CGRect] = []
            func walk(_ e: AXUIElement, _ depth: Int) {
                guard depth < 30 else { return }
                let role = (try? AXWindow.copy(e, kAXRoleAttribute)) as? String
                let said = [kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute].compactMap { (try? AXWindow.copy(e, $0)) as? String }
                if let frame = try? AXWindow.frame(of: e) {
                    if role == kAXCheckBoxRole { switches.append(frame) }
                    if said.contains(text) { row = frame }
                }
                for child in (try? AXWindow.copy(e, kAXChildrenAttribute)) as? [AXUIElement] ?? [] { walk(child, depth + 1) }
            }
            for w in (try? AXWindow.copy(app, kAXWindowsAttribute)) as? [AXUIElement] ?? [] { walk(w, 0) }
            return row.flatMap { row in switches.first { abs($0.midY - row.midY) < 12 } }
        }
    }

    /// The same in whatever window macOS asks its questions.
    private func systemButton(_ names: [String], seconds: Int = 10) async -> CGRect? {
        let mine: Set<pid_t> = [liquidSnap ?? 0, ProcessInfo.processInfo.processIdentifier]
        for _ in 0..<seconds * 2 {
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
                guard depth < 30 else { return nil }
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
    /// Going by what can play, as the app does.
    private static var outputs: Int {
        var size = UInt32(0), address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size)
        var all = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &all)
        return all.filter { id in
            var streams = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreams, mScope: kAudioObjectPropertyScopeOutput, mElement: kAudioObjectPropertyElementMain), bytes = UInt32(0)
            return AudioObjectGetPropertyDataSize(id, &streams, 0, nil, &bytes) == noErr && bytes > 0
        }.count
    }
    private static func name(_ id: AudioDeviceID) -> String {
        var name: Unmanaged<CFString>?, size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        var address = AudioObjectPropertyAddress(mSelector: kAudioObjectPropertyName, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        guard withUnsafeMutablePointer(to: &name, { AudioObjectGetPropertyData(id, &address, 0, nil, &size, $0) }) == noErr else { return "none" }
        return (name?.takeRetainedValue() as String?) ?? "none"
    }
}
