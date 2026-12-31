import AppKit
import ApplicationServices
import SnapCore
import SwiftUI

@MainActor
final class AppController: NSObject, NSApplicationDelegate, NSMenuDelegate {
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
    private var preferences = Preferences(saved: UserDefaults.standard.data(forKey: "preferences")) {
        didSet {
            UserDefaults.standard.set(preferences.encoded(), forKey: "preferences")
            dockPicker.preferences = preferences
            coordinator.preferences = preferences
            shelf.preferences = preferences
            folders.preferences = preferences
            edits.preferences = preferences
            menuBar.preferences = preferences
        }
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
        statusItem = item
        startWhenAllowed(ask: true)
    }

    /// Accessibility can be granted while the app runs, so this re-checks until it is.
    private func startWhenAllowed(ask: Bool) {
        guard !started else { return }
        if AXIsProcessTrusted() {
            started = true
            coordinator.start()
            startMorphs()
            if !CGPreflightScreenCaptureAccess() { CGRequestScreenCaptureAccess() }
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
        dockPicker.preferences = preferences
        coordinator.preferences = preferences
        folders.preferences = preferences
        edits.preferences = preferences
        menuBar.preferences = preferences
        menuBar.onSetEdge = { [weak self] in self?.preferences.barEdge = $0 }
        shelf.workOn = { [weak self] in let p = Pointer.location; self?.edits.open($0, beside: CGRect(x: p.x - 8, y: p.y - 8, width: 16, height: 16)) }
        shelf.preferences = preferences
        shelf.frames = coordinator.frames
        shelf.openFrame = { [weak self] in self?.coordinator.open($0) }
        shelf.start()
        coordinator.dockApp = { [weak self] in self?.dockPicker.hovered }
        pointer.onMove = { [weak self] in
            self?.dockPicker.pointerMoved($0)
            self?.coordinator.pointerMoved($0)
            if self?.menuBar.claims($0) != true { self?.shelf.pointerMoved($0) }
            self?.menuBar.pointerMoved($0)
            self?.folders.pointerMoved($0)
            self?.edits.pointerMoved($0)
            Note.pointerMoved($0)
        }
        pointer.onPress = { [weak self] in self?.fileDrag.press(); self?.dockPicker.pressed($0); self?.shelf.pressed($0); self?.folders.pressed($0); self?.edits.pressed($0); self?.menuBar.pressed($0) }
        pointer.onDrag = { [weak self] p in
            guard let self else { return }
            if self.fileDrag.files.isEmpty { _ = self.fileDrag.moved() }
            self.folders.dragged(p, holding: self.fileDrag.files)
            if !self.fileDrag.files.isEmpty { self.dockPicker.dragged(p) }
        }
        pointer.onRelease = { [weak self] in self?.folders.released(); self?.dockPicker.released(); self?.fileDrag.end() }
        pointer.onKey = { [weak self] in self?.dockPicker.typed() }
        pointer.onDoubleTap = { [weak self] p in
            Task { @MainActor in
                guard let self else { return }
                if await self.menuBar.openNow(at: p) { return }
                if self.shelf.openNow(at: p) { return }
                if await self.dockPicker.openNow(at: p) { return }
                guard let hit = await AXQueues.run(pid: -1, { FinderItem.files(at: p) }), let first = hit.urls.first else { return }
                if FinderItem.isFolder(first), hit.urls.count == 1 { if self.preferences.takeFilesOut { self.folders.browse(first, at: p, over: hit.frame) } }
                else if self.preferences.editFiles { self.edits.open(hit.urls, beside: hit.frame) }
            }
        }
        pointer.start()
    }

    func applicationWillTerminate(_ notification: Notification) { shelf.stop() }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        func add(_ title: String, _ action: Selector?, _ key: String = "", on: Bool = false) {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.target = self
            item.state = on ? .on : .off
            item.keyEquivalentModifierMask = [.control, .option]
            menu.addItem(item)
        }
        if !AXIsProcessTrusted() { add("Allow Accessibility (needed to move windows)…", #selector(requestAccessibility)) }
        if !CGPreflightScreenCaptureAccess() { add("Allow Screen Recording (needed for animation)…", #selector(requestScreenRecording)) }
        if menu.numberOfItems > 0 { menu.addItem(.separator()) }
        add("Snapping", #selector(toggle), on: coordinator.isEnabled)
        add("Undo", #selector(undo), "z")
        add("Collapse Group into Dock", #selector(collapseGroup), "m")
        add("Restore Group", #selector(restoreGroup), "r")
        menu.addItem(.separator())
        let saved = NSMenu()
        for frame in coordinator.frames.frames { saved.addItem(ActionItem(frame.name) { [weak self] in self?.coordinator.open(frame) }) }
        if !coordinator.frames.frames.isEmpty {
            let item = NSMenuItem(title: "Frames", action: nil, keyEquivalent: "")
            item.submenu = saved
            menu.addItem(item)
        }
        add("Windows from the Dock", #selector(toggleDock), on: preferences.dockOnRest)
        add("Screenshots at the Edge", #selector(toggleShelf), on: preferences.catchScreenshots)
        let looks = NSMenu()
        for look in Look.available {
            let item = NSMenuItem(title: look.name, action: #selector(chooseLook(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = look.rawValue
            item.state = preferences.look.usable == look ? .on : .off
            looks.addItem(item)
        }
        let lookItem = NSMenuItem(title: "Look", action: nil, keyEquivalent: "")
        lookItem.submenu = looks
        menu.addItem(lookItem)
        menu.addItem(.separator())
        add("Tuning…", #selector(showTuning))
        add("Quit LiquidSnap", #selector(quit))
    }

    @objc private func toggle() { coordinator.isEnabled.toggle() }
    @objc private func toggleShelf() { preferences.catchScreenshots.toggle() }
    @objc private func toggleDock() { preferences.dockOnRest.toggle() }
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
