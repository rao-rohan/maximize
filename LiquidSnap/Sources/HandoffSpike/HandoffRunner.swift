import AppKit
import os
import ScreenCaptureKit
import SnapCore

struct HandoffOptions {
    var reflow = true
    var gap: CGFloat = 8
    var response = 0.28
    var damping = 0.8
    var crossfade = 0.12
    var cornerRadius: CGFloat = 12
}

struct HandoffFailure: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

@MainActor
enum HandoffRunner {
    private static let signposter = OSSignposter(subsystem: "dev.liquidsnap.spike", category: "Handoff")

    static func run(moving: AXWindow, anchor: AXWindow, options: HandoffOptions) async throws -> HandoffReport {
        await AXQueues.run(pid: anchor.pid) { anchor.raise() }
        await AXQueues.run(pid: moving.pid) { moving.raise() }
        try? await Task.sleep(for: .milliseconds(250)) // Let the window order change on screen.

        guard let original = await AXQueues.run(pid: moving.pid, { try? moving.readFrame() }),
              let anchorFrame = await AXQueues.run(pid: anchor.pid, { try? anchor.readFrame() }) else {
            throw HandoffFailure("Couldn't read a window's frame. It may have closed, or its app isn't responding.")
        }

        let screens = NSScreen.screens
        guard let primary = screens.first else { throw HandoffFailure("No display found.") }
        let space = ScreenSpace(primaryHeight: primary.frame.height)
        let displays = screens.map { space.flip($0.frame) }
        guard let index = ScreenSpace.displayIndex(for: anchorFrame, displays: displays),
              index == ScreenSpace.displayIndex(for: original, displays: displays) else {
            throw HandoffFailure("Put both windows on the same display for this spike.")
        }
        guard let plan = SnapLayout.plan(moving: original, anchor: anchorFrame,
                                         visible: space.flip(screens[index].visibleFrame), gap: options.gap) else {
            throw HandoffFailure("There isn't room beside the anchor window. Make it narrower.")
        }

        var report = HandoffReport(app: moving.appName, mode: options.reflow ? "Reflow" : "Stretch",
                                   original: original, requested: plan.target)
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if reduceMotion { report.notes.append("Reduce Motion: fade only") }

        var overlay: HandoffOverlay?
        if let shots = await capture(moving, original: original, target: plan.target,
                                     display: displays[index], screen: screens[index], report: &report) {
            let panel = HandoffOverlay(screen: screens[index], space: space, cornerRadius: options.cornerRadius)
            overlay = panel
            await panel.present(background: shots.background, in: shots.region, snapshot: shots.window,
                                at: original, reflow: options.reflow)
            if !reduceMotion {
                panel.startSpring(from: original, to: plan.target, response: options.response, damping: options.damping)
            }
        }
        defer { overlay?.tearDown() }

        let interval = signposter.beginInterval("AX resize")
        let (result, resizeMS) = await AXQueues.run(pid: moving.pid) {
            let start = ContinuousClock.now
            let result = FrameApplier.apply(target: plan.target, original: original, layout: plan.layout, to: moving)
            return (result, start.millisecondsSince)
        }
        signposter.endInterval("AX resize", interval)
        report.resizeMS = resizeMS
        report.actual = result.actual
        note(result, in: &report)

        // If nothing could be read back, the original frame is the best guess of where it is.
        let landing = result.actual ?? original
        overlay?.retarget(landing)

        if options.reflow, !reduceMotion, let overlay, let id = moving.windowID, result.actual != nil {
            let start = ContinuousClock.now
            do {
                // Fetched again because the earlier list holds the window's old size.
                let content = try await WindowCapture.shareableContent()
                let image = try await WindowCapture.window(id, in: content)
                report.recaptureMS = start.millisecondsSince
                overlay.showResized(image, size: landing.size)
            } catch { report.notes.append("recapture failed: \(error)") }
        }

        await overlay?.waitUntilSettled()
        if overlay?.isTornDown == true { report.notes.append("overlay hit its lifetime limit") }
        await overlay?.fadeOut(duration: options.crossfade)
        report.frames = overlay?.frames ?? 0
        report.lateFrames = overlay?.lateFrames ?? 0

        try? await Task.sleep(for: .milliseconds(300))
        report.settled = await AXQueues.run(pid: moving.pid) { try? moving.readFrame() }
        if let settled = report.settled, let actual = report.actual, settled != actual {
            report.notes.append("frame changed after read-back")
        }
        return report
    }

    static func restore(_ window: AXWindow, to frame: CGRect) async -> ApplyResult {
        await AXQueues.run(pid: window.pid) {
            FrameApplier.apply(target: frame, original: frame, layout: nil, to: window)
        }
    }

    private struct Shots { let window: CGImage, background: CGImage, region: CGRect }

    /// Returns nil, with the reason in the report, when the resize should go ahead unanimated.
    private static func capture(_ window: AXWindow, original: CGRect, target: CGRect, display: CGRect,
                                screen: NSScreen, report: inout HandoffReport) async -> Shots? {
        guard CGPreflightScreenCaptureAccess() else {
            report.notes.append("no Screen Recording permission: not animated"); return nil
        }
        guard let id = window.windowID,
              let displayID = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID else {
            report.notes.append("no window ID: not animated"); return nil
        }
        // Padded for the shadow and the spring's overshoot; integral so it maps to whole pixels.
        let region = original.union(target).insetBy(dx: -60, dy: -60).intersection(display).integral
        let interval = signposter.beginInterval("Capture")
        defer { signposter.endInterval("Capture", interval) }
        do {
            let start = ContinuousClock.now
            let content = try await WindowCapture.shareableContent()
            report.enumerateMS = start.millisecondsSince
            // Timed one after the other so the two numbers don't affect each other.
            let windowStart = ContinuousClock.now
            let shot = try await WindowCapture.window(id, in: content)
            report.windowCaptureMS = windowStart.millisecondsSince
            let backgroundStart = ContinuousClock.now
            let background = try await WindowCapture.background(region, without: id, display: displayID, in: content)
            report.backgroundCaptureMS = backgroundStart.millisecondsSince
            return Shots(window: shot, background: background, region: region)
        } catch {
            report.notes.append("capture failed, not animated: \(error)")
            return nil
        }
    }

    private static func note(_ result: ApplyResult, in report: inout HandoffReport) {
        if let error = result.error { report.notes.append("AX error: \(error)") }
        if result.positionCorrected { report.notes.append("position corrected for accepted size") }
        if result.revertedToOriginal { report.notes.append("landed off-screen, reverted") }
        if result.enhancedUIWasOn { report.notes.append("AXEnhancedUserInterface was on") }
        if result.enhancedUIRestoreFailed { report.notes.append("COULD NOT RESTORE AXEnhancedUserInterface") }
    }
}

private extension ContinuousClock.Instant {
    var millisecondsSince: Double { duration(to: .now) / .milliseconds(1) }
}
