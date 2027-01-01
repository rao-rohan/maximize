import AppKit
import SnapCore

/// Keeps menu bar apps out of the bar, under one arrow.
///
/// macOS 26 and later draw every icon themselves and have a switch for each app, so this turns
/// those off and on. Before that, a very wide divider pushes the icons off the screen's left end.
@MainActor
final class BarApps: NSObject {
    /// One app as the drip lists it.
    struct App {
        let name: String
        let icon: NSImage?
        /// Nil for LiquidSnap itself.
        fileprivate let found: BarItems.Found?
    }

    var preferences = Preferences() {
        didSet {
            if preferences.barApps != oldValue.barApps { arrange() }
            if preferences.barIconsOwn != oldValue.barIconsOwn, !preferences.barIconsOwn { Task { await photograph() } }
        }
    }
    /// Off while paused, so the icons come back.
    var isRunning = false { didSet { if isRunning != oldValue { arrange() } } }
    var onArrow: () -> Void = {}
    /// The apps went under the arrow for the first time.
    var onFirstTime: () -> Void = {}
    /// LiquidSnap's own icon, which goes under the arrow as well.
    weak var ownItem: NSStatusItem?

    static var usesSwitches: Bool { if #available(macOS 26, *) { true } else { false } }
    private static let hiding: CGFloat = 10_000
    private static let ownName = "LiquidSnap"

    private let folder = SwitchFolder()
    private var arrow: NSStatusItem?, divider: NSStatusItem?
    private var pictures: [pid_t: NSImage] = [:]
    private var isArranging = false
    private var launches: (any NSObjectProtocol)?

    /// Apps whose switch LiquidSnap turned off. Saved, so that they can be turned on again even
    /// after it was killed.
    private var putAway = Set(UserDefaults.standard.stringArray(forKey: "barPutAway") ?? []) {
        didSet { UserDefaults.standard.set(putAway.sorted(), forKey: "barPutAway") }
    }
    /// Apps the person moved back up into the bar.
    private var kept = Set(UserDefaults.standard.stringArray(forKey: "barKept") ?? []) {
        didSet { UserDefaults.standard.set(kept.sorted(), forKey: "barKept") }
    }
    /// Apps macOS has no switch for, once the person has been told.
    private var told: Set<String> = []

    private var space: ScreenSpace { ScreenSpace(primaryHeight: NSScreen.screens.first?.frame.height ?? 0) }
    private var isWanted: Bool { preferences.barApps && isRunning }

    /// The icons stay in the bar until macOS's folder of switches is allowed.
    var needsFolder: Bool { Self.usesSwitches && !folder.isAllowed }

    var arrowFrame: CGRect? { (arrow?.button?.window?.frame).map(space.flip) }

    // MARK: Putting away and bringing back

    /// Puts the arrow in place and the apps under it, or takes it away so every icon is back.
    func arrange() {
        guard isWanted else { removeArrow(); return }
        guard arrow == nil, !isArranging else { return }
        isArranging = true
        Task { @MainActor in
            defer { isArranging = false }
            let found = await everything()
            guard isWanted else { return }
            await photograph(found)
            guard isWanted else { return }
            addArrow(beside: found)
            showOwnIcon()
            try? await Task.sleep(for: .milliseconds(400))
            await hide(found)
            Log.note("menu bar arranged, \(found.filter { !$0.item.isSystem }.count) apps")
            announce()
        }
    }

    private func addArrow(beside found: [BarItems.Found]) {
        let place = BarOrder.divider(found.map(\.item).filter { $0.frame.minX > 0 }, barEnd: NSScreen.screens.first?.frame.maxX ?? 0)
        // Where macOS remembers a status item's place, counted from the right end of the bar.
        UserDefaults.standard.set(place + 1, forKey: "NSStatusItem Preferred Position LiquidSnapArrow")
        let arrow = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        arrow.autosaveName = "LiquidSnapArrow"
        arrow.button?.image = NSImage(systemSymbolName: "chevron.down", accessibilityDescription: String(localized: "Menu bar apps"))
        arrow.button?.target = self; arrow.button?.action = #selector(arrowPressed)
        self.arrow = arrow
        guard !Self.usesSwitches else {
            launches = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.appLaunched() }
            }
            return
        }
        UserDefaults.standard.set(place + 2, forKey: "NSStatusItem Preferred Position LiquidSnapDivider")
        let divider = NSStatusBar.system.statusItem(withLength: 1)
        divider.autosaveName = "LiquidSnapDivider"
        divider.button?.setAccessibilityElement(false)
        self.divider = divider
    }

    private func removeArrow() {
        for item in [divider, arrow] { if let item { NSStatusBar.system.removeStatusItem(item) } }
        divider = nil; arrow = nil
        if let launches { NSWorkspace.shared.notificationCenter.removeObserver(launches) }
        launches = nil
        ownItem?.isVisible = true
        guard Self.usesSwitches, !putAway.isEmpty else { return }
        let all = putAway
        Task { broughtBack(all, await folder.turn(all, on: true)) }
    }

    /// Every icon back, before the app is gone.
    func stop() {
        ownItem?.isVisible = true
        guard Self.usesSwitches, !putAway.isEmpty else { return }
        broughtBack(putAway, folder.turnNow(putAway, on: true))
    }

    private func broughtBack(_ owners: Set<String>, _ result: SwitchFolder.Turned) {
        if !result.refused { putAway.subtract(owners) }
        Log.note("menu bar switches on: \(result.changed.sorted()), refused: \(result.refused)")
    }

    /// Puts every app away again, also the ones moved up into the bar.
    func putAllAway() {
        kept = []
        guard arrow != nil else { arrange(); return }
        showOwnIcon()
        if Self.usesSwitches { Task { await hide(await everything()) } } else { removeArrow(); arrange() }
    }

    private func showOwnIcon() { ownItem?.isVisible = kept.contains(Self.ownName) }
    private func widen(_ on: Bool) { divider?.length = on ? Self.hiding : 1 }

    private func hide(_ found: [BarItems.Found]) async {
        guard Self.usesSwitches else { widen(true); return }
        guard isWanted, folder.isAllowed else { return }
        var names: [String: String] = [:]
        for app in found where !app.item.isSystem { if let owner = app.owner, !kept.contains(owner) { names[owner] = app.name } }
        let result = await folder.turn(Set(names.keys), on: false)
        putAway.formUnion(result.changed)
        Log.note("menu bar switches off: \(result.changed.sorted()), not listed: \(result.unlisted.sorted()), refused: \(result.refused)")
        // Paused or switched off meanwhile.
        guard isWanted else { removeArrow(); return }
        if result.refused { Note.show(String(localized: "macOS didn’t let LiquidSnap move your menu bar icons"), look: preferences.look); return }
        let news = result.unlisted.subtracting(told)
        told.formUnion(news)
        for owner in news.sorted() { Note.show(String(localized: "macOS can’t hide the icon of \(names[owner] ?? owner), so it stays in the menu bar"), look: preferences.look) }
    }

    /// An app that starts later belongs under the arrow too, once macOS has listed its icon.
    private func appLaunched() {
        guard folder.isAllowed else { return }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(4))
            guard isWanted else { return }
            let found = await everything().filter { app in app.owner.map { !putAway.contains($0) } ?? false }
            await photograph(found)
            await hide(found)
        }
    }

    /// Shows once where the apps went, when the mouse has been let go of for a moment.
    private func announce() {
        guard !UserDefaults.standard.bool(forKey: "barAnnounced"), !needsFolder else { return }
        UserDefaults.standard.set(true, forKey: "barAnnounced")
        Task { @MainActor in
            repeat { try? await Task.sleep(for: .seconds(1)) } while NSEvent.pressedMouseButtons != 0
            if isWanted { onFirstTime() }
        }
    }

    func allowFolder() {
        guard folder.ask(), isWanted else { return }
        Task { @MainActor in
            let found = await everything()
            await photograph(found)
            await hide(found)
            announce()
        }
    }

    @objc private func arrowPressed() { onArrow() }

    // MARK: What is under the arrow

    private func everything() async -> [BarItems.Found] {
        let apps = BarItems.apps
        return await AXQueues.run(pid: -2) { BarItems.all(apps) }
    }

    /// In the order they have in the bar, from the right.
    func hidden() async -> [App] {
        guard let arrowFrame else { return [] }
        let found = await everything().filter { app in
            guard !app.item.isSystem else { return false }
            // Until the folder is allowed the icons are in the bar, and their menus open from here too.
            return Self.usesSwitches ? needsFolder || app.owner.map(putAway.contains) ?? false : app.item.frame.midX < arrowFrame.minX
        }.sorted { $0.item.frame.minX > $1.item.frame.minX }
        let own = ownItem?.isVisible == false ? [App(name: Self.ownName, icon: NSApp.applicationIconImage, found: nil)] : []
        return own + found.map { App(name: $0.name, icon: icon(for: $0), found: $0) }
    }

    private func icon(for app: BarItems.Found) -> NSImage? {
        if !preferences.barIconsOwn, let picture = pictures[app.item.pid] { return picture }
        return NSRunningApplication(processIdentifier: app.item.pid)?.icon
    }

    /// Pictures of the icons as they look in the bar. Kept in memory only.
    func photograph(_ known: [BarItems.Found]? = nil) async {
        guard !preferences.barIconsOwn, CGPreflightScreenCaptureAccess(), let screen = NSScreen.screens.first else { return }
        // Icons put away come back for the picture.
        let isAway = known == nil && arrow != nil, off = putAway
        if isAway { if Self.usesSwitches { _ = await folder.turn(off, on: true) } else { widen(false) }; try? await Task.sleep(for: .milliseconds(1200)) }
        let found: [BarItems.Found]
        if let known { found = known } else { found = await everything() }
        let bar = space.flip(screen.frame)
        if let content = try? await WindowCapture.shareableContent() {
            for app in found where !app.item.isSystem && bar.contains(app.item.frame) {
                guard let image = try? await WindowCapture.background(app.item.frame, without: [], display: CGMainDisplayID(), in: content) else { continue }
                pictures[app.item.pid] = NSImage(cgImage: image, size: app.item.frame.size)
            }
        }
        guard isAway, isWanted else { return }
        if Self.usesSwitches { _ = await folder.turn(off, on: false) } else { widen(true) }
    }

    /// Opens an app's own menu.
    func press(_ app: App) {
        guard let found = app.found else { ownItem?.menu?.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil); return }
        let pid = found.item.pid
        Task { @MainActor in
            // A switched-off icon still answers. One pushed off the screen has to come back,
            // because macOS opens the menu under it.
            if !Self.usesSwitches { widen(false); try? await Task.sleep(for: .milliseconds(350)) }
            await AXQueues.run(pid: pid) { _ = AXUIElementPerformAction(found.element, kAXPressAction as CFString) }
            guard !Self.usesSwitches else { return }
            // Put them away once the app's menu or window is closed again.
            try? await Task.sleep(for: .milliseconds(700))
            for _ in 0..<1200 {
                let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
                let open = list.contains { ($0[kCGWindowOwnerPID as String] as? Int32) == pid && ($0[kCGWindowLayer as String] as? Int ?? 0) > Int(CGWindowLevelForKey(.statusWindow)) }
                if !open { break }
                try? await Task.sleep(for: .milliseconds(250))
            }
            widen(true)
        }
    }

    // MARK: Back up, and down again

    /// Gives an app its place in the menu bar back.
    func bringUp(_ app: App) {
        guard let found = app.found else { kept.insert(Self.ownName); showOwnIcon(); return }
        Task { @MainActor in
            guard Self.usesSwitches else { await dragPastArrow(found); return }
            guard let owner = found.owner, putAway.contains(owner) else { return }
            kept.insert(owner)
            broughtBack([owner], await folder.turn([owner], on: true))
            try? await Task.sleep(for: .milliseconds(1200))
            await makeRoom(for: found.item.pid)
        }
    }

    /// A bar that is too full hides icons by itself, maybe the new one, so the furthest goes away.
    private func makeRoom(for pid: pid_t) async {
        guard let screen = NSScreen.screens.first, let front = NSWorkspace.shared.frontmostApplication?.processIdentifier else { return }
        let menus = await AXQueues.run(pid: front) { BarItems.menusEnd(front) } ?? 0
        let start = max(menus, screen.auxiliaryTopRightArea?.minX ?? 0) + (arrowFrame?.width ?? 0)
        let shown = await everything().filter { app in app.item.isSystem || app.owner.map { !putAway.contains($0) } ?? true }
        let gone = Set(BarOrder.overflow(shown.map(\.item), keep: pid, from: start, to: screen.frame.maxX))
        guard !gone.isEmpty else { return }
        let apps = shown.filter { gone.contains($0.item.pid) }
        kept.subtract(apps.compactMap(\.owner))
        await hide(apps)
    }

    /// Moves an icon to the visible side of the arrow, the way a person would: with a Command-drag.
    private func dragPastArrow(_ app: BarItems.Found) async {
        widen(false)
        try? await Task.sleep(for: .milliseconds(500))
        let back = Pointer.location
        if let from = await everything().first(where: { $0.item.pid == app.item.pid })?.item.frame, let to = arrowFrame {
            func post(_ type: CGEventType, _ p: CGPoint) async {
                let e = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: p, mouseButton: .left)
                e?.flags = type == .mouseMoved ? [] : .maskCommand
                e?.post(tap: .cghidEventTap)
                try? await Task.sleep(for: .milliseconds(12))
            }
            let a = CGPoint(x: from.midX, y: from.midY), b = CGPoint(x: to.maxX + 4, y: from.midY)
            await post(.leftMouseDown, a)
            for i in 1...20 { await post(.leftMouseDragged, CGPoint(x: a.x + (b.x - a.x) * CGFloat(i) / 20, y: a.y)) }
            await post(.leftMouseUp, b)
            await post(.mouseMoved, back)
        }
        try? await Task.sleep(for: .milliseconds(400))
        widen(true)
    }

    /// Which app's icon is at a point in the bar, for dragging it down. Nil where macOS itself
    /// moves icons past the arrow.
    func draggable(at p: CGPoint) async -> String? {
        guard Self.usesSwitches, arrow != nil, folder.isAllowed else { return nil }
        return await everything().first { app in
            !app.item.isSystem && app.item.frame.contains(p) && app.owner.map { !putAway.contains($0) } ?? false
        }?.owner
    }

    /// An icon was dragged down out of the bar.
    func takeDown(_ owner: String) {
        kept.remove(owner)
        Task { @MainActor in
            await hide(await everything().filter { $0.owner == owner })
            // macOS itself turns an icon off that is dragged out of the bar. It belongs under the
            // arrow all the same, and back in the bar when LiquidSnap quits.
            if isWanted, await folder.isOff(owner) { putAway.insert(owner) }
        }
    }
}
