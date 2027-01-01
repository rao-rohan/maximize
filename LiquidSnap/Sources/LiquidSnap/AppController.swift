import AppKit
import ApplicationServices
import SnapCore
import SwiftUI

@MainActor
final class AppController: NSObject, NSApplicationDelegate, NSMenuDelegate, NSWindowDelegate {
    private let coordinator = Coordinator()
    private var statusItem: NSStatusItem?
    private var tuningWindow: NSWindow?
    private var started = false
    private var terminated: (any DispatchSourceSignal)?
    private let pointer = Pointer()
    private let dockPicker = DockPicker()
    private let shelf = EdgeShelf()
    private let folders = FolderColumns()
    private let edits = EditPanel()
    private let menuBar = MenuBar()
    private let fileDrag = FileDrag()
    private let hotKey = HotKey()
    private lazy var model = SettingsModel(preferences)
    private var settingsWindow: NSWindow?, welcomeWindow: NSWindow?
    private var isPaused = false { didSet { if isPaused != oldValue { pauseChanged() } } }
    private var preferences = Preferences(saved: UserDefaults.standard.data(forKey: "preferences")) {
        didSet {
            guard preferences != oldValue else { return }
            UserDefaults.standard.set(preferences.encoded(), forKey: "preferences")
            model.preferences = preferences
            spread()
        }
    }

    /// Hands the settings to every part.
    private func spread() {
        dockPicker.preferences = preferences
        coordinator.preferences = preferences
        coordinator.isEnabled = preferences.joinWindows && !isPaused
        shelf.preferences = preferences
        folders.preferences = preferences
        edits.preferences = preferences
        menuBar.preferences = preferences
        switch preferences.shortcut {
        case .doubleTap(let key):
            hotKey.clear()
            pointer.watched = switch key { case .option: .option; case .control: .control; case .command: .command }
        case .keys(let code, let modifiers, _):
            pointer.watched = nil
            if !hotKey.set(code: code, modifiers: modifiers) {
                // Keys that would do nothing are worse than the usual shortcut.
                model.shortcutTaken = true
                preferences.shortcut = .doubleTap(.option)
            }
        }
    }

    private func pauseChanged() {
        coordinator.isEnabled = preferences.joinWindows && !isPaused
        menuBar.isRunning = !isPaused
        if isPaused { shelf.stop(); dockPicker.close(); folders.close(); edits.close() } else { shelf.start() }
        statusItem?.button?.appearsDisabled = isPaused
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // `kill` should put the system's screenshot settings back too.
        signal(SIGTERM, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        source.setEventHandler { MainActor.assumeIsolated { NSApp.terminate(nil) } }
        source.resume()
        terminated = source
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(systemSymbolName: "drop.halffull", accessibilityDescription: "LiquidSnap")
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        // macOS remembers a hidden icon, also after the app was killed.
        item.isVisible = true
        statusItem = item
        menuBar.apps.ownItem = item
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        Log.note("LiquidSnap \(version) on macOS \(ProcessInfo.processInfo.operatingSystemVersionString), accessibility \(AXIsProcessTrusted()), screen recording \(CGPreflightScreenCaptureAccess())")
        let isNew = !UserDefaults.standard.bool(forKey: "welcomed")
        UserDefaults.standard.set(true, forKey: "welcomed")
        if isNew, !UserDefaults.standard.bool(forKey: "skipWelcome") { showWelcome() }
        startWhenAllowed(ask: !isNew)
    }

    /// Accessibility can be granted while the app runs, so this re-checks until it is.
    private func startWhenAllowed(ask: Bool) {
        guard !started else { return }
        if AXIsProcessTrusted() {
            started = true
            Log.note("accessibility is allowed")
            coordinator.start()
            startMorphs()
            if !CGPreflightScreenCaptureAccess(), welcomeWindow?.isVisible != true { CGRequestScreenCaptureAccess() }
            // For the end-to-end test.
            if UserDefaults.standard.bool(forKey: "showSettings") { showSettings() }
            return
        }
        if ask { requestAccessibility() }
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(2))
            self?.startWhenAllowed(ask: false)
        }
    }

    private func startMorphs() {
        if UserDefaults.standard.bool(forKey: "barApps") { preferences.barApps = true }
        // For the end-to-end test: turns a feature on without touching saved settings elsewhere.
        if UserDefaults.standard.bool(forKey: "catchScreenshots") { preferences.catchScreenshots = true }
        if UserDefaults.standard.bool(forKey: "dropIntoWindows") { preferences.dropIntoWindows = true }
        spread()
        menuBar.isRunning = true
        menuBar.onSetEdge = { [weak self] in self?.preferences.barEdge = $0 }
        shelf.workOn = { [weak self] in self?.edit($0, at: Pointer.location) }
        shelf.preferences = preferences
        shelf.frames = coordinator.frames
        shelf.openFrame = { [weak self] in self?.coordinator.open($0) }
        shelf.start()
        coordinator.onNameDisplay = { [weak self] in self?.preferences.frameName = $0 }
        coordinator.dockApp = { [weak self] in self?.dockPicker.hovered }
        pointer.onMove = { [weak self] in
            guard self?.isPaused == false else { return }
            self?.dockPicker.pointerMoved($0)
            self?.coordinator.pointerMoved($0)
            if self?.menuBar.claims($0) != true { self?.shelf.pointerMoved($0) }
            self?.menuBar.pointerMoved($0)
            self?.folders.pointerMoved($0)
            self?.edits.pointerMoved($0)
            Note.pointerMoved($0)
        }
        pointer.onPress = { [weak self] p in
            guard let self else { return }
            fileDrag.press(); dockPicker.pressed(p); shelf.pressed(p)
            // A click on an edit that came from the columns, or on its note, isn't one beside them.
            if !(folders.isOpen && (edits.claims(p) || Note.claims(p))) { folders.pressed(p) }
            edits.pressed(p); menuBar.pressed(p)
        }
        pointer.onDrag = { [weak self] p in
            guard let self, !self.isPaused else { return }
            if self.fileDrag.files.isEmpty { _ = self.fileDrag.moved() }
            self.folders.dragged(p, holding: self.fileDrag.files)
            if !self.fileDrag.files.isEmpty { self.dockPicker.dragged(p) }
        }
        pointer.onRelease = { [weak self] in self?.menuBar.released(); self?.folders.released(); self?.dockPicker.released(); self?.fileDrag.end() }
        pointer.onKey = { [weak self] in self?.dockPicker.typed() }
        pointer.onDoubleTap = { [weak self] in self?.shortcut(at: $0) }
        hotKey.onPress = { [weak self] in self?.shortcut(at: Pointer.location) }
        pointer.start()
    }

    /// The shortcut does what fits what is under the pointer.
    private func shortcut(at p: CGPoint) {
        guard !isPaused else { return }
        // First what this app itself shows there.
        if let urls = shelf.files(at: p) {
            if preferences.editFiles, !urls.isEmpty { shelf.close(); edit(urls, at: p) }
            return
        }
        let open = folders.file(at: p)
        if open.isHere {
            guard preferences.editFiles, let url = open.url else { return }
            folders.startEditing()
            edits.open([url], beside: open.frame, onChange: { [weak self] in self?.folders.show(changed: $0) }, onClose: { [weak self] in self?.folders.endEditing() })
            return
        }
        Task { @MainActor in
            if await menuBar.openNow(at: p) { return }
            if shelf.openNow(at: p) { return }
            if await dockPicker.openNow(at: p) { return }
            guard let hit = await AXQueues.run(pid: -1, { FinderItem.files(at: p) }), let first = hit.urls.first else { return }
            if FinderItem.isFolder(first), hit.urls.count == 1 { if preferences.takeFilesOut { folders.browse(first, at: p, over: hit.frame) } }
            else if preferences.editFiles { edits.open(hit.urls, beside: hit.frame) }
        }
    }

    private func edit(_ urls: [URL], at p: CGPoint) { edits.open(urls, beside: CGRect(x: p.x - 8, y: p.y - 8, width: 16, height: 16)) }

    func applicationWillTerminate(_ notification: Notification) { shelf.stop(); menuBar.apps.stop() }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        func add(_ title: String, _ action: Selector?, _ key: String = "", on: Bool = false) {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.target = self
            item.state = on ? .on : .off
            item.keyEquivalentModifierMask = [.control, .option]
            menu.addItem(item)
        }
        if !AXIsProcessTrusted() { add(String(localized: "Allow Accessibility (needed to move windows)…"), #selector(requestAccessibility)) }
        if !CGPreflightScreenCaptureAccess() { add(String(localized: "Allow Screen Recording (needed for animation)…"), #selector(requestScreenRecording)) }
        if menu.numberOfItems > 0 { menu.addItem(.separator()) }
        menu.addItem(ActionItem(String(localized: "Try Each One…")) { [weak self] in if let self { Tour.start(preferences) } })
        add(isPaused ? String(localized: "Resume LiquidSnap") : String(localized: "Pause LiquidSnap"), #selector(togglePause))
        menu.addItem(.separator())
        add(String(localized: "Undo"), #selector(undo), "z")
        add(String(localized: "Collapse Group into Dock"), #selector(collapseGroup), "m")
        add(String(localized: "Restore Group"), #selector(restoreGroup), "r")
        menu.addItem(.separator())
        let saved = NSMenu()
        for frame in coordinator.frames.frames { saved.addItem(ActionItem(frame.name) { [weak self] in self?.coordinator.open(frame) }) }
        if !coordinator.frames.frames.isEmpty {
            let item = NSMenuItem(title: String(localized: "Frames"), action: nil, keyEquivalent: "")
            item.submenu = saved
            menu.addItem(item)
        }
        menu.addItem(ActionItem(String(localized: "Finder"), on: preferences.dropIntoFolders) { [weak self] in self?.preferences.dropIntoFolders.toggle() })
        menu.addItem(ActionItem(String(localized: "Menu Bar"), on: preferences.barOnRest) { [weak self] in self?.preferences.barOnRest.toggle() })
        menu.addItem(ActionItem(String(localized: "Dock"), on: preferences.dockOnRest) { [weak self] in self?.preferences.dockOnRest.toggle() })
        menu.addItem(ActionItem(String(localized: "Edge"), on: preferences.catchScreenshots) { [weak self] in self?.preferences.catchScreenshots.toggle() })
        menu.addItem(ActionItem(String(localized: "Windows"), on: preferences.joinWindows) { [weak self] in self?.preferences.joinWindows.toggle() })
        let looks = NSMenu()
        for look in Look.available {
            let item = NSMenuItem(title: look.name, action: #selector(chooseLook(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = look.rawValue
            item.state = preferences.look.usable == look ? .on : .off
            looks.addItem(item)
        }
        let lookItem = NSMenuItem(title: String(localized: "Look"), action: nil, keyEquivalent: "")
        lookItem.submenu = looks
        menu.addItem(lookItem)
        menu.addItem(.separator())
        menu.addItem(ActionItem(String(localized: "Settings…")) { [weak self] in self?.showSettings() })
        add(String(localized: "Tuning…"), #selector(showTuning))
        add(String(localized: "Quit LiquidSnap"), #selector(quit))
    }

    @objc private func togglePause() { isPaused.toggle() }
    @objc private func chooseLook(_ item: NSMenuItem) {
        if let look = (item.representedObject as? String).flatMap(Look.init) { preferences.look = look }
    }
    @objc private func undo() { coordinator.undo() }
    @objc private func collapseGroup() { coordinator.collapseFront() }
    @objc private func restoreGroup() { coordinator.restoreCollapsed() }
    @objc private func quit() { NSApp.terminate(nil) }
    @objc private func requestAccessibility() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }
    @objc private func requestScreenRecording() { CGRequestScreenCaptureAccess() }

    private func window(_ view: some View, _ title: String, _ style: NSWindow.StyleMask) -> NSWindow {
        let window = NSWindow(contentViewController: NSHostingController(rootView: view))
        window.title = title
        window.styleMask = style
        window.isReleasedWhenClosed = false
        window.delegate = self
        // SwiftUI sizes the window only later, which would leave it off to the side of a small screen.
        if let view = window.contentViewController?.view { window.setContentSize(view.fittingSize) }
        window.center()
        return window
    }

    /// In the Dock while one of its windows is open, so it can be found behind others.
    private func front() {
        if NSApp.mainMenu == nil { NSApp.mainMenu = WindowMenu.make() }
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    func windowWillClose(_ notification: Notification) {
        guard let closed = notification.object as? NSWindow else { return }
        if closed === settingsWindow { settingsWindow = nil }
        if closed === welcomeWindow { welcomeWindow = nil }
        if settingsWindow == nil, welcomeWindow == nil { NSApp.setActivationPolicy(.accessory) }
    }

    /// Opening the app again, from Applications say, shows its settings.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if welcomeWindow == nil { showSettings() }
        return false
    }

    func showSettings() {
        model.onChange = { [weak self] in if self?.preferences != $0 { self?.preferences = $0 } }
        model.store = coordinator.frames
        model.openFrame = { [weak self] in self?.coordinator.open($0) }
        model.bringIn = { [weak self] in self?.shelf.bringIn() ?? 0 }
        model.putAllAway = { [weak self] in
            guard let self else { return }
            if self.preferences.barApps { self.menuBar.apps.putAllAway() } else { self.preferences.barApps = true }
        }
        model.retakeIcons = { [weak self] in Task { await self?.menuBar.apps.photograph() } }
        model.allowSwitches = { [weak self] in self?.menuBar.apps.allowFolder() }
        model.needsSwitches = { [weak self] in self?.menuBar.apps.needsFolder ?? false }
        model.showGuide = { [weak self] in self?.showWelcome() }
        model.refresh()
        let window = settingsWindow ?? window(SettingsView(model: model), "LiquidSnap", [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView])
        settingsWindow = window
        front()
        window.makeKeyAndOrderFront(nil)
    }

    private func showWelcome() {
        model.onChange = { [weak self] in if self?.preferences != $0 { self?.preferences = $0 } }
        welcomeWindow?.close()
        let new = window(WelcomeView(model: model) { [weak self] in self?.welcomeWindow?.close() }, String(localized: "Welcome to LiquidSnap"), [.titled, .closable])
        welcomeWindow = new
        front()
        new.makeKeyAndOrderFront(nil)
    }

    @objc private func showTuning() {
        if tuningWindow == nil {
            let view = TuningView(tuning: coordinator.tuning) { [weak self] in self?.coordinator.tuning = $0 }
            let window = NSWindow(contentViewController: NSHostingController(rootView: view))
            window.title = "LiquidSnap Tuning"
            window.styleMask = [.titled, .closable]
            window.isReleasedWhenClosed = false
            tuningWindow = window
        }
        NSApp.activate(ignoringOtherApps: true)
        tuningWindow?.makeKeyAndOrderFront(nil)
    }
}

/// A menu item that runs a closure.
@MainActor
final class ActionItem: NSMenuItem {
    private let work: @MainActor () -> Void
    init(_ title: String, on: Bool = false, _ work: @escaping @MainActor () -> Void) {
        self.work = work
        super.init(title: title, action: #selector(run), keyEquivalent: "")
        target = self
        state = on ? .on : .off
    }
    required init(coder: NSCoder) { fatalError("not used") }
    @objc private func run() { work() }
}
