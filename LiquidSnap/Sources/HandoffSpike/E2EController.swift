import AppKit
import ApplicationServices
import SnapCore

/// Unattended test against real windows of other apps:
/// `HandoffSpike --e2e <anchor app> <moving app>...`
///
/// Checks where windows end up, that no overlay remains, that Restore works, and that a stopped
/// app doesn't block this one. It can't judge how the animation looks.
@MainActor
final class E2EController: NSObject, NSApplicationDelegate {
    private var reports: [HandoffReport] = []
    private var failures: [String] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        Task { @MainActor in
            await run()
            print("\n\(HandoffReport.header)\n" + reports.map(\.row).joined(separator: "\n"))
            print(failures.isEmpty ? "\nE2E PASSED" : "\nE2E FAILED\n- " + failures.joined(separator: "\n- "))
            fflush(stdout)
            exit(failures.isEmpty ? 0 : 1)
        }
    }

    private func check(_ condition: Bool, _ name: String) {
        print("\(condition ? "ok  " : "FAIL") \(name)")
        fflush(stdout)
        if !condition { failures.append(name) }
    }

    private func run() async {
        let names = Array(CommandLine.arguments.drop { $0 != "--e2e" }.dropFirst())
        check(AXIsProcessTrusted(), "Accessibility is granted")
        check(CGPreflightScreenCaptureAccess(), "Screen Recording is granted")
        guard AXIsProcessTrusted() else { return }
        guard let anchorName = names.first, names.count > 1 else {
            check(false, "usage: --e2e <anchor app> <moving app>..."); return
        }
        guard let screen = NSScreen.screens.first, let anchor = await window(of: anchorName) else {
            check(false, "\(anchorName) has a window"); return
        }
        let area = ScreenSpace(primaryHeight: screen.frame.height).flip(screen.visibleFrame)
        print("visible area \(area), scale \(screen.backingScaleFactor), \(screen.maximumFramesPerSecond) Hz")
        let anchorStart = CGRect(x: area.minX + 40, y: area.minY + 40, width: area.width * 0.4, height: area.height * 0.75)
        _ = await HandoffRunner.restore(anchor, to: anchorStart)

        for name in names.dropFirst() {
            guard let moving = await window(of: name) else { check(false, "\(name) has a window"); continue }
            let start = CGRect(x: area.midX + 60, y: area.minY + 140, width: area.width * 0.35, height: area.height * 0.4)
            for reflow in [true, false] {
                for i in 1...3 {
                    await snap(moving, beside: anchor, from: start, reflow: reflow,
                               label: "\(name) \(reflow ? "reflow" : "stretch") \(i)")
                }
            }
        }
        if let last = names.last, let moving = await window(of: last) { await testStoppedApp(moving, anchor: anchor) }
    }

    private func snap(_ moving: AXWindow, beside anchor: AXWindow, from start: CGRect, reflow: Bool, label: String) async {
        _ = await HandoffRunner.restore(moving, to: start)
        try? await Task.sleep(for: .milliseconds(500))
        var options = HandoffOptions()
        options.reflow = reflow
        do {
            let report = try await HandoffRunner.run(moving: moving, anchor: anchor, options: options)
            reports.append(report)
            guard let settled = report.settled,
                  let beside = await AXQueues.run(pid: anchor.pid, { try? anchor.readFrame() }) else {
                check(false, "\(label): frames can be read"); return
            }
            check(abs(settled.minX - beside.maxX - options.gap) <= 1, "\(label): gap is \(options.gap)")
            check(abs(settled.minY - beside.minY) <= 1, "\(label): tops align")
            // Apps that resize in steps (Terminal) stop short by less than one text row.
            check(abs(settled.height - beside.height) <= 24, "\(label): height matches within one text row")
            check(report.frames > 0 && report.windowCaptureMS != nil, "\(label): was animated")
            check(overlayCount == 0, "\(label): no overlay left on screen")
            let undo = await HandoffRunner.restore(moving, to: report.original)
            check(undo.actual == report.original, "\(label): restore returns the original frame")
        } catch { check(false, "\(label): \(error.localizedDescription)") }
    }

    /// Stops the app with SIGSTOP, as a hang would, and times this app's main thread meanwhile.
    private func testStoppedApp(_ moving: AXWindow, anchor: AXWindow) async {
        kill(moving.pid, SIGSTOP)
        defer { kill(moving.pid, SIGCONT) }
        let clock = ContinuousClock()
        let started = clock.now
        var longestGap = Duration.zero
        let monitor = Task { @MainActor in
            var last = clock.now
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(5))
                longestGap = max(longestGap, clock.now - last)
                last = clock.now
            }
        }
        let report = try? await HandoffRunner.run(moving: moving, anchor: anchor, options: HandoffOptions())
        monitor.cancel()
        if let report { reports.append(report) }
        print("stopped app: returned after \(clock.now - started), longest main-thread gap \(longestGap)")
        check(clock.now - started < .seconds(5), "stopped app: run ends within 5 s")
        check(longestGap < .milliseconds(150), "stopped app: main thread stays responsive")
        check(overlayCount == 0, "stopped app: no overlay left on screen")
    }

    private var overlayCount: Int {
        let me = ProcessInfo.processInfo.processIdentifier
        let list = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]] ?? []
        return list.filter { $0[kCGWindowOwnerPID as String] as? Int32 == me }.count
    }

    private func window(of name: String) async -> AXWindow? {
        for _ in 0..<20 {
            for app in NSWorkspace.shared.runningApplications where app.localizedName == name {
                let pid = app.processIdentifier
                if let found = await AXQueues.run(pid: pid, { AXWindow.windows(pid: pid, appName: name) }).first { return found }
            }
            try? await Task.sleep(for: .milliseconds(500))
        }
        return nil
    }
}
