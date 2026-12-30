import AppKit
import QuartzCore
import SnapCore

/// The transparent panel that stands in for a window while the real one is resized below it.
///
/// It draws an opaque capture of everything except that window, then the snapshot on top.
/// Without that background, the real window would show wherever the snapshot has yet to reach.
@MainActor
final class HandoffOverlay: NSObject {
    /// The panel is always gone this long after it appears, whatever else fails.
    static let maximumLifetime = 3.0

    private let space: ScreenSpace
    private let screenFrame: CGRect // AppKit coordinates
    private let panel: NSPanel
    private let view: NSView
    private let background = CALayer(), shadow = CALayer(), clip = CALayer()
    private let stretched = CALayer(), pinned = CALayer(), resized = CALayer()
    private let cornerRadius: CGFloat
    private var snapshotSize = CGSize.zero
    private var resizedSize = CGSize.zero

    private var link: CADisplayLink?
    private var lastTimestamp: CFTimeInterval?
    private var spring: RectSpring?
    private var fade: (elapsed: Double, duration: Double)?
    private var reveal: Double?
    private var ticksToWait = 0
    private var waiter: CheckedContinuation<Void, Never>?
    private(set) var frames = 0
    private(set) var lateFrames = 0
    private(set) var isTornDown = false

    init(screen: NSScreen, space: ScreenSpace, cornerRadius: CGFloat) {
        self.space = space
        self.cornerRadius = cornerRadius
        screenFrame = screen.frame
        panel = NSPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: false)
        view = NSView(frame: CGRect(origin: .zero, size: screen.frame.size))
        super.init()
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]

        let root = CALayer()
        view.layer = root // Set before wantsLayer, which makes this a layer-hosting view.
        view.wantsLayer = true
        panel.contentView = view
        clip.masksToBounds = true
        clip.cornerRadius = cornerRadius
        clip.cornerCurve = .continuous
        shadow.shadowOpacity = 0.35
        shadow.shadowRadius = 18
        shadow.shadowOffset = CGSize(width: 0, height: -10)
        resized.opacity = 0
        [background, shadow, clip].forEach(root.addSublayer)
        [stretched, pinned, resized].forEach(clip.addSublayer)
    }

    /// Shows the stand-in at the window's current frame and returns after two display ticks, by
    /// when the panel has very likely been composited. Frames are top-left global points.
    func present(background image: CGImage, in rect: CGRect, snapshot: CGImage, at frame: CGRect, reflow: Bool) async {
        snapshotSize = frame.size
        withoutActions {
            background.contents = image
            background.frame = local(rect)
            stretched.contents = snapshot
            pinned.contents = snapshot
            pinned.isHidden = !reflow
            layout(frame)
        }
        panel.orderFrontRegardless()
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(Self.maximumLifetime))
            self?.tearDown()
        }
        let link = view.displayLink(target: self, selector: #selector(tick(_:)))
        link.add(to: .main, forMode: .common)
        self.link = link
        ticksToWait = 2
        await wait()
    }

    func startSpring(from: CGRect, to: CGRect, response: Double, damping: Double) {
        spring = RectSpring(from: from, to: to, response: response, damping: damping)
    }

    func retarget(_ frame: CGRect) { spring?.retarget(frame) }

    /// Fades in a capture of the resized window, so its content reflows instead of stretching.
    func showResized(_ image: CGImage, size: CGSize) {
        guard !isTornDown else { return }
        resizedSize = size
        withoutActions { resized.contents = image; layout(spring?.rect ?? clipFrame) }
        reveal = 0
    }

    func waitUntilSettled() async {
        while let spring, !spring.isSettled, !isTornDown { await wait() }
    }

    func fadeOut(duration: Double) async {
        guard !isTornDown else { return }
        fade = (0, max(0.001, duration))
        while fade != nil, !isTornDown { await wait() }
        tearDown()
    }

    /// Safe to call repeatedly. Releases the images and any suspended caller.
    func tearDown() {
        guard !isTornDown else { return }
        isTornDown = true
        link?.invalidate(); link = nil
        panel.orderOut(nil)
        for layer in [background, stretched, pinned, resized] { layer.contents = nil }
        resume()
    }

    // MARK: Frame loop

    private func wait() async {
        guard !isTornDown else { return }
        await withCheckedContinuation { waiter = $0 }
    }

    private func resume() {
        let current = waiter
        waiter = nil
        current?.resume()
    }

    @objc private func tick(_ link: CADisplayLink) {
        let dt = lastTimestamp.map { link.timestamp - $0 } ?? link.duration
        lastTimestamp = link.timestamp
        if ticksToWait > 0 {
            ticksToWait -= 1
            if ticksToWait == 0 { resume() }
            return
        }
        frames += 1
        if dt > link.duration * 1.5 { lateFrames += 1 }

        withoutActions {
            // Cap the step so a stall slows the motion instead of jumping it.
            if var current = spring, !current.isSettled {
                current.advance(by: min(dt, 1.0 / 30))
                spring = current
                layout(current.isSettled ? current.target : current.rect)
            }
            if let elapsed = reveal {
                let next = elapsed + dt
                resized.opacity = Float(min(1, next / 0.08))
                reveal = next < 0.08 ? next : nil
            }
        }
        if let current = fade {
            let elapsed = current.elapsed + dt
            panel.alphaValue = max(0, 1 - elapsed / current.duration)
            fade = elapsed < current.duration ? (elapsed, current.duration) : nil
        }
        resume() // Waiters re-check their own condition.
    }

    private var clipFrame: CGRect {
        space.flip(clip.frame.offsetBy(dx: screenFrame.minX, dy: screenFrame.minY))
    }

    private func local(_ frame: CGRect) -> CGRect {
        space.flip(frame).offsetBy(dx: -screenFrame.minX, dy: -screenFrame.minY)
    }

    private func layout(_ frame: CGRect) {
        let r = local(frame)
        clip.frame = r
        stretched.frame = CGRect(origin: .zero, size: r.size)
        // Pinned to the top-left. Layers here have a bottom-left origin.
        pinned.frame = CGRect(x: 0, y: r.height - snapshotSize.height, width: snapshotSize.width, height: snapshotSize.height)
        resized.frame = CGRect(x: 0, y: r.height - resizedSize.height, width: resizedSize.width, height: resizedSize.height)
        shadow.frame = r
        let radius = min(cornerRadius, r.width / 2, r.height / 2)
        shadow.shadowPath = CGPath(roundedRect: CGRect(origin: .zero, size: r.size),
                                   cornerWidth: radius, cornerHeight: radius, transform: nil)
    }

    private func withoutActions(_ body: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        body()
        CATransaction.commit()
    }
}
