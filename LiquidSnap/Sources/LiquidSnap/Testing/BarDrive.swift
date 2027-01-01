import AppKit
import SnapCore

/// The menu bar: a line about macOS's own icons, and other apps under one arrow.
extension DemoDriver {
    func menuBar() async {
        _ = started
        letGoOfModifiers()
        // The drip may just be showing where the apps went.
        for _ in 0..<50 { if await buttons().isEmpty { break }; await pause(200) }
        let screen = NSScreen.screens[0].frame
        await move(to: CGPoint(x: screen.width - 60, y: 200), seconds: 0.3)
        await move(to: CGPoint(x: screen.width - 60, y: 12), seconds: 0.4)
        await pause(1800)
        let said = await elements(kAXStaticTextRole).map(\.label)
        let year = String(Calendar.current.component(.year, from: .now))
        check(said.contains { $0.contains(year) }, "resting on the clock says something about it: \(said)")
        await away()
        check(await elements(kAXStaticTextRole).isEmpty, "and it goes away again")
        await underTheArrow()
    }

    private func underTheArrow() async {
        guard let other = NSWorkspace.shared.runningApplications.first(where: { $0.localizedName == "ExtraTest" }) else { check(false, "test setup: another menu bar app"); return }
        let pid = other.processIdentifier
        if BarApps.usesSwitches {
            check(isOn(other) == true, "macOS 26 and later: the other app's icon stays until the folder is allowed")
            await restOnArrow()
            check(await buttonNamed("ExtraTest") != nil, "its menu can be opened from the arrow all the same: \(await buttons().map(\.label))")
            guard let allow = await buttonNamed("Allow") else { check(false, "the drip asks for the folder"); return }
            await click(allow)
            await pause(3500) // The open panel, already in the right folder.
            await key(36)
            await move(to: CGPoint(x: 700, y: 500), seconds: 0.4)
            await pause(3500)
            check(await buttonNamed("ExtraTest") != nil, "once allowed, the drip shows by itself where the apps went: \(await buttons().map(\.label))")
            await pause(3500)
            check(await buttons().isEmpty, "and goes away again")
        }
        check(await isAway(other), "the other app's icon is put away")

        await restOnArrow()
        guard let app = await buttonNamed("ExtraTest") else { check(false, "resting on the arrow shows it: \(await buttons().map(\.label))"); return }
        check(true, "resting on the arrow shows it")
        await click(app)
        check(await menuOpens(pid), "clicking it opens the app's own menu")
        await pause(700)
        await key(53)
        await pause(1500)
        check(await isAway(other), "and the icon is away again afterwards")

        await restOnArrow()
        if let own = await buttonNamed("LiquidSnap"), let mine = liquidSnap {
            await click(own)
            check(await menuOpens(mine), "LiquidSnap's own icon is there too, with its menu")
            await pause(500)
            await key(53)
            await pause(500)
        } else { check(false, "LiquidSnap's own icon is under the arrow") }

        await away()
        await restOnArrow()
        guard let held = await buttonNamed("ExtraTest") else { check(false, "the arrow opens again"); return }
        await move(to: CGPoint(x: held.midX, y: held.midY), seconds: 0.4)
        await press()
        await drag(by: CGPoint(x: -60, y: 10 - cursor.y), seconds: 0.6)
        await release()
        await pause(2500)
        check(await !isAway(other), "dragged up, it is back in the menu bar")
        await away()
        guard BarApps.usesSwitches else { return }

        guard let icon = await AXQueues.run(pid: pid, { BarItems.all([(pid, "", nil)]).first?.item.frame }) else { check(false, "its icon can be found"); return }
        await move(to: CGPoint(x: icon.midX, y: icon.midY), seconds: 0.4)
        command = true
        await press()
        await pause(200)
        await drag(by: CGPoint(x: 0, y: 200), seconds: 0.6)
        await release()
        command = false
        letGoOfModifiers()
        await pause(2000)
        check(await isAway(other), "dragged down with Command, it is put away again")
        await away()
        await restOnArrow()
        check(await buttonNamed("ExtraTest") != nil, "and is under the arrow: \(await buttons().map(\.label))")
        await away()
    }

    private func away() async {
        await move(to: CGPoint(x: 700, y: 500), seconds: 0.4)
        await pause(1000)
    }
    private func restOnArrow() async {
        guard let arrow = await barArrow() else { check(false, "the arrow is in the menu bar"); return }
        await move(to: CGPoint(x: arrow.midX, y: arrow.midY), seconds: 0.4)
        await pause(1800)
    }

    /// What macOS's own switch for the app says. Nil if it has none.
    private func isOn(_ app: NSRunningApplication) -> Bool? {
        let list = home.appendingPathComponent("Library/Group Containers/group.com.apple.controlcenter/Library/Preferences/group.com.apple.controlcenter").path as CFString
        CFPreferencesSynchronize(list, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        guard let data = CFPreferencesCopyValue("trackedApplications" as CFString, list, kCFPreferencesCurrentUser, kCFPreferencesAnyHost) as? Data,
              let owner = BarSwitches.owner(id: app.bundleIdentifier, file: app.executableURL) else { return nil }
        return BarSwitches(data)?.isOn(owner)
    }
    private func isAway(_ app: NSRunningApplication) async -> Bool {
        if BarApps.usesSwitches { return isOn(app) == false }
        let pid = app.processIdentifier
        return await AXQueues.run(pid: pid) { BarItems.all([(pid, "", nil)]).first?.item.frame.minX }.map { $0 < 0 } ?? false
    }

    /// An open menu is a window of the app above the menu bar's level.
    private func menuOpens(_ pid: pid_t) async -> Bool {
        for _ in 0..<30 {
            let list = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]] ?? []
            if list.contains(where: { $0[kCGWindowOwnerPID as String] as? Int32 == pid && $0[kCGWindowLayer as String] as? Int == Int(CGWindowLevelForKey(.popUpMenuWindow)) }) { return true }
            await pause(100)
        }
        return false
    }

    var liquidSnap: pid_t? {
        let me = ProcessInfo.processInfo.processIdentifier
        let list = CGWindowListCopyWindowInfo(.optionAll, kCGNullWindowID) as? [[String: Any]] ?? []
        return list.first { $0[kCGWindowOwnerName as String] as? String == "LiquidSnap" && $0[kCGWindowOwnerPID as String] as? Int32 != me }?[kCGWindowOwnerPID as String] as? Int32
    }

    /// The arrow, among the app's menu bar items.
    private func barArrow() async -> CGRect? {
        guard let pid = liquidSnap else { return nil }
        let frames: [CGRect] = await AXQueues.run(pid: pid) { BarItems.all([(pid, "", nil)]).map(\.item.frame) }
        say("LiquidSnap's menu bar items: \(frames)")
        return frames.filter { $0.width < 60 && $0.minX > 0 }.min { $0.minX < $1.minX }
    }
}
