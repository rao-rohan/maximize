import AppKit
import ApplicationServices
import SnapCore

@MainActor
final class SpikeController: NSObject, NSApplicationDelegate {
    private let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 760, height: 420),
                                  styleMask: [.titled, .closable, .miniaturizable, .resizable],
                                  backing: .buffered, defer: false)
    private let movingPopup = NSPopUpButton(), anchorPopup = NSPopUpButton()
    private let modePopup = NSPopUpButton()
    private let status = NSTextField(wrappingLabelWithString: "")
    private let logScroll = NSTextView.scrollableTextView()
    private var log: NSTextView? { logScroll.documentView as? NSTextView }
    private var actionButtons: [NSButton] = []
    private var windows: [AXWindow] = []
    private var reports: [HandoffReport] = []
    private var lastMove: (window: AXWindow, frame: CGRect)?
    private var busy = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        buildMenu()
        buildWindow()
        refresh()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    // MARK: Actions

    @objc private func refresh() {
        exclusively {
            let me = ProcessInfo.processInfo.processIdentifier
            let apps = NSWorkspace.shared.runningApplications.filter {
                $0.activationPolicy == .regular && $0.processIdentifier != me && !$0.isTerminated
            }
            // All apps at once, so one that hangs doesn't add its delay to the rest.
            let tasks = apps.map { app in
                let pid = app.processIdentifier, name = app.localizedName ?? "?"
                return Task { await AXQueues.run(pid: pid) { AXWindow.windows(pid: pid, appName: name) } }
            }
            var found: [AXWindow] = []
            for task in tasks { found += await task.value }
            self.windows = found.sorted { ($0.appName, $0.title) < ($1.appName, $1.title) }
            for (popup, index) in [(self.movingPopup, 0), (self.anchorPopup, 1)] {
                popup.removeAllItems()
                // Added through the menu because addItem(withTitle:) merges duplicate titles.
                for w in self.windows {
                    popup.menu?.addItem(NSMenuItem(title: "\(w.appName) - \(w.title.prefix(50))", action: nil, keyEquivalent: ""))
                }
                if index < self.windows.count { popup.selectItem(at: index) }
            }
            self.showPermissions()
        }
    }

    @objc private func runOnce() { start(times: 1) }
    @objc private func runFive() { start(times: 5) }

    private func start(times: Int) {
        let m = movingPopup.indexOfSelectedItem, a = anchorPopup.indexOfSelectedItem
        guard windows.indices.contains(m), windows.indices.contains(a), m != a else {
            status.stringValue = "Choose two different windows."; return
        }
        let moving = windows[m], anchor = windows[a]
        var options = HandoffOptions()
        options.reflow = modePopup.indexOfSelectedItem == 0
        exclusively {
            for i in 1...times {
                self.status.stringValue = "Run \(i) of \(times)"
                do {
                    let report = try await HandoffRunner.run(moving: moving, anchor: anchor, options: options)
                    self.reports.append(report)
                    self.lastMove = (moving, report.original)
                    self.showLog()
                    if i < times {
                        try? await Task.sleep(for: .milliseconds(700))
                        let undo = await HandoffRunner.restore(moving, to: report.original)
                        if undo.error == .timedOut { throw HandoffFailure("The app stopped responding, so the series ended early.") }
                        try? await Task.sleep(for: .milliseconds(700))
                    }
                } catch {
                    self.status.stringValue = error.localizedDescription
                    return
                }
            }
            self.status.stringValue = "Done. Copy the results when you've finished every app."
        }
    }

    @objc private func undo() {
        guard let move = lastMove else { status.stringValue = "Nothing to restore."; return }
        exclusively {
            let result = await HandoffRunner.restore(move.window, to: move.frame)
            self.status.stringValue = result.error.map { "Restore failed: \($0)" } ?? "Restored."
        }
    }

    @objc private func copyResults() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(resultsText, forType: .string)
        status.stringValue = "Copied. Contains app names and numbers, no window titles."
    }

    @objc private func requestAccessibility() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }

    @objc private func requestScreenRecording() { _ = CGRequestScreenCaptureAccess() }

    private func exclusively(_ work: @escaping @MainActor () async -> Void) {
        guard !busy else { return }
        busy = true
        actionButtons.forEach { $0.isEnabled = false }
        Task { @MainActor in
            await work()
            self.busy = false
            self.actionButtons.forEach { $0.isEnabled = true }
        }
    }

    // MARK: Display

    private var resultsText: String {
        let os = ProcessInfo.processInfo.operatingSystemVersionString
        let screens = NSScreen.screens.map {
            "\(Int($0.frame.width))x\(Int($0.frame.height)) @\($0.backingScaleFactor)x \($0.maximumFramesPerSecond) Hz"
        }.joined(separator: ", ")
        return "macOS \(os); \(screens)\n\n\(HandoffReport.header)\n" + reports.map(\.row).joined(separator: "\n")
    }

    private func showLog() {
        log?.string = resultsText
        log?.scrollToEndOfDocument(nil)
    }

    private func showPermissions() {
        var lines: [String] = []
        if !AXIsProcessTrusted() {
            lines.append("Accessibility is off. The spike needs it to list and move windows. Allow it, then click Refresh.")
        }
        if !CGPreflightScreenCaptureAccess() {
            lines.append("Screen Recording is off. Windows will move without animation. After allowing it, quit and reopen.")
        }
        if lines.isEmpty { lines.append("\(windows.count) windows found.") }
        status.stringValue = lines.joined(separator: "\n")
    }

    private func buildWindow() {
        window.title = "LiquidSnap Handoff Spike"
        window.isReleasedWhenClosed = false
        modePopup.addItems(withTitles: ["Reflow (pin, then recapture)", "Stretch snapshot"])
        for popup in [movingPopup, anchorPopup] {
            popup.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        let grid = NSGridView(views: [
            [NSTextField(labelWithString: "Move"), movingPopup],
            [NSTextField(labelWithString: "Next to"), anchorPopup],
            [NSTextField(labelWithString: "Mode"), modePopup],
        ])
        actionButtons = [
            NSButton(title: "Refresh", target: self, action: #selector(refresh)),
            NSButton(title: "Run", target: self, action: #selector(runOnce)),
            NSButton(title: "Run 5 times", target: self, action: #selector(runFive)),
            NSButton(title: "Restore", target: self, action: #selector(undo)),
        ]
        let others = [
            NSButton(title: "Copy Results", target: self, action: #selector(copyResults)),
            NSButton(title: "Allow Accessibility", target: self, action: #selector(requestAccessibility)),
            NSButton(title: "Allow Screen Recording", target: self, action: #selector(requestScreenRecording)),
        ]
        log?.isEditable = false
        log?.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        let stack = NSStackView(views: [grid, NSStackView(views: actionButtons), NSStackView(views: others), status, logScroll])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.edgeInsets = NSEdgeInsets(top: 16, left: 16, bottom: 16, right: 16)
        window.contentView = stack
        NSLayoutConstraint.activate([
            logScroll.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -32),
            logScroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 160),
        ])
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func buildMenu() {
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "Quit", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let item = NSMenuItem()
        item.submenu = appMenu
        let main = NSMenu()
        main.addItem(item)
        NSApp.mainMenu = main
    }
}
