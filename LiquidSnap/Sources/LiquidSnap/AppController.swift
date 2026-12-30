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

    func applicationDidFinishLaunching(_ notification: Notification) {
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
            if !CGPreflightScreenCaptureAccess() { CGRequestScreenCaptureAccess() }
            return
        }
        if ask { requestAccessibility() }
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(2))
            self?.startWhenAllowed(ask: false)
        }
    }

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
        add("Tuning…", #selector(showTuning))
        add("Quit LiquidSnap", #selector(quit))
    }

    @objc private func toggle() { coordinator.isEnabled.toggle() }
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
