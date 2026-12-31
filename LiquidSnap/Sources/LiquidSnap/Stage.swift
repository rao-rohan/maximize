import AppKit
import os
import QuartzCore
import SnapCore

/// A window's stand-in while the real one is resized out of sight.
@MainActor
final class Actor {
    let key: WindowKey
    let host = CALayer(), shadow = CALayer()
    private let pinned = CALayer(), resized = CALayer()
    private let originalSize: CGSize
    private var resizedSize = CGSize.zero
    private var reveal: Double?
    private var revealTime = 0.08
    var spring: RectSpring
    var radius: Spring
    /// Crop and scale to fill, for the pill shapes, instead of pinning to the top-left.
    var fills: Bool
    var delay: Double

    init(key: WindowKey, image: CGImage, imageSize: CGSize, from: CGRect, to: CGRect,
         radius: (Double, Double), tuning: Tuning, fills: Bool = false, delay: Double = 0) {
        self.key = key; self.fills = fills; self.delay = delay
        originalSize = imageSize
        spring = RectSpring(from: from, to: to, response: tuning.springResponse, damping: tuning.springDamping)
        self.radius = Spring(value: radius.0, target: radius.1, response: tuning.springResponse, damping: 1)
        host.masksToBounds = true
        host.cornerCurve = .continuous
        // Fills the part a growing window adds until its new content is captured.
        host.backgroundColor = Self.commonColor(in: image)
        pinned.contents = image
        resized.opacity = 0
        shadow.shadowOpacity = 0.35
        shadow.shadowRadius = 18
        shadow.shadowOffset = CGSize(width: 0, height: -10)
        [pinned, resized].forEach(host.addSublayer)
    }

    /// The most common colour in the lower half of a window: its page or background.
    private static func commonColor(in image: CGImage) -> CGColor? {
        let n = 24
        var pixels = [UInt32](repeating: 0, count: n * n)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4,
                                          space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.interpolationQuality = .none
            context.draw(image, in: CGRect(x: 0, y: 0, width: n, height: n * 2)) // The top half falls outside.
            return true
        }
        guard drawn, let pixel = Dictionary(grouping: pixels, by: { $0 }).max(by: { $0.value.count < $1.value.count })?.key else { return nil }
        func part(_ shift: UInt32) -> CGFloat { CGFloat((pixel >> shift) & 0xFF) / 255 }
        return CGColor(srgbRed: part(0), green: part(8), blue: part(16), alpha: part(24))
    }

    var isSettled: Bool { delay <= 0 && spring.isSettled && reveal == nil }

    func showResized(_ image: CGImage, size: CGSize, over duration: Double = 0.08) {
        resized.contents = image; resizedSize = size; reveal = 0; revealTime = max(0.001, duration)
    }

    func advance(_ dt: Double) {
        if delay > 0 { delay -= dt; return }
        if !spring.isSettled { spring.advance(by: dt) }
        radius.advance(by: dt)
        if let elapsed = reveal {
            resized.opacity = Float(min(1, (elapsed + dt) / revealTime))
            reveal = elapsed + dt < revealTime ? elapsed + dt : nil
        }
    }

    var frame: CGRect { spring.isSettled ? spring.target : spring.rect }

    /// `r` is the frame in the stage's bottom-left-origin layer space.
    func layout(_ r: CGRect) {
        let corner = min(CGFloat(radius.value), r.width / 2, r.height / 2)
        host.frame = r
        host.cornerRadius = corner
        shadow.frame = r
        shadow.shadowPath = CGPath(roundedRect: CGRect(origin: .zero, size: r.size), cornerWidth: corner, cornerHeight: corner, transform: nil)
        func pin(_ layer: CALayer, _ s: CGSize) {
            layer.frame = CGRect(x: 0, y: r.height - s.height, width: s.width, height: s.height)
        }
        if fills {
            let k = max(r.width / originalSize.width, r.height / originalSize.height)
            let s = CGSize(width: originalSize.width * k, height: originalSize.height * k)
            pinned.frame = CGRect(x: (r.width - s.width) / 2, y: (r.height - s.height) / 2, width: s.width, height: s.height)
        } else {
            pin(pinned, originalSize)
        }
        pin(resized, resizedSize)
    }
}

/// One transparent, click-through panel covering a display. It runs a display link only while
/// something moves, and leaves the screen when there is nothing to draw.
@MainActor
final class Stage: NSObject {
    static let maximumTransition = 7.0
    private static let signposter = OSSignposter(subsystem: "dev.liquidsnap.app", category: "Stage")

    let displayID: CGDirectDisplayID
    let displayFrame: CGRect // Top-left global points.
    let rim: RimRenderer?
    private let scale: CGFloat
    private let panel: NSPanel
    private let view: NSView
    /// Holds the rest so that they fade as one picture. Fading them separately lets the
    /// background show through the windows.
    private let cover = CALayer()
    private let plate = CALayer(), shadows = CALayer(), actorsHost = CALayer()
    private(set) var actors: [Actor] = []
    private var link: CADisplayLink?
    private var last: CFTimeInterval?
    private var fade: (elapsed: Double, duration: Double)?
    private var warmup = 0
    private var generation = 0
    private var waiter: CheckedContinuation<Void, Never>?
    private(set) var ticks = 0, lateTicks = 0
    var tuning: Tuning

    /// Builds the rim for this instant, and says whether another frame is needed.
    /// Frames of windows in transition are passed in. Set by the coordinator.
    var scene: (_ dt: Double, _ acting: [WindowKey: Actor]) -> (RimScene, animating: Bool) = { _, _ in (RimScene(), false) }

    init(screen: NSScreen, displayID: CGDirectDisplayID, space: ScreenSpace, tuning: Tuning) {
        self.displayID = displayID
        self.tuning = tuning
        displayFrame = space.flip(screen.frame)
        scale = screen.backingScaleFactor
        rim = RimRenderer()
        panel = NSPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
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
        view.layer = root // Before wantsLayer, which makes this a layer-hosting view.
        view.wantsLayer = true
        panel.contentView = view
        cover.frame = CGRect(origin: .zero, size: screen.frame.size)
        cover.allowsGroupOpacity = true
        [plate, shadows, actorsHost].forEach(cover.addSublayer)
        root.addSublayer(cover)
        if let rimLayer = rim?.layer {
            rimLayer.frame = CGRect(origin: .zero, size: screen.frame.size)
            root.addSublayer(rimLayer)
        }
    }

    /// Draws until `scene` reports that nothing is moving.
    func wake() {
        guard link == nil else { return }
        panel.setFrame(panel.frame, display: false)
        panel.orderFrontRegardless()
        last = nil
        let link = view.displayLink(target: self, selector: #selector(tick(_:)))
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    /// Covers `region` with `background`, puts the actors on top, and returns once shown.
    func begin(background: CGImage, region: CGRect, actors new: [Actor]) async {
        endTransition()
        generation += 1
        let mine = generation
        ticks = 0; lateTicks = 0
        withoutActions {
            plate.contents = background
            plate.frame = local(region)
            actors = new
            for a in new {
                shadows.addSublayer(a.shadow)
                actorsHost.addSublayer(a.host)
                a.layout(local(a.frame))
            }
        }
        warmup = 2
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(Self.maximumTransition))
            if let self, self.generation == mine { self.endTransition() }
        }
        wake()
        while warmup > 0, !actors.isEmpty { await wait() }
    }

    func settle() async { while actors.contains(where: { !$0.isSettled }) { await wait() } }

    /// Fades the stand-ins out over the real windows. The rim stays.
    func finish(duration: Double) async {
        guard !actors.isEmpty else { return }
        fade = (0, max(0.001, duration))
        wake()
        while fade != nil, !actors.isEmpty { await wait() }
        endTransition()
    }

    /// Safe to call at any time; no stand-in survives it.
    func endTransition() {
        withoutActions {
            for a in actors { a.host.removeFromSuperlayer(); a.shadow.removeFromSuperlayer() }
            plate.contents = nil
            cover.opacity = 1
        }
        actors = []
        fade = nil
        warmup = 0
        resume()
        wake() // One more frame, so the rim switches to the real windows.
    }

    func close() { endTransition(); link?.invalidate(); link = nil; panel.orderOut(nil) }

    private func wait() async { await withCheckedContinuation { waiter = $0 } }
    private func resume() { let w = waiter; waiter = nil; w?.resume() }

    @objc private func tick(_ link: CADisplayLink) {
        let dt = last.map { link.timestamp - $0 } ?? link.duration
        last = link.timestamp
        if dt > link.duration * 1.5 { lateTicks += 1 }
        ticks += 1
        let state = Self.signposter.beginInterval("Frame")
        defer { Self.signposter.endInterval("Frame", state) }

        let step = min(dt, 1.0 / 30) // A stall slows the motion instead of jumping it.
        var animating = false
        withoutActions {
            if warmup > 0 { warmup -= 1 } else {
                for a in actors { a.advance(step); a.layout(local(a.frame)) }
            }
            if let f = fade {
                let e = f.elapsed + dt
                cover.opacity = Float(max(0, 1 - e / f.duration))
                fade = e < f.duration ? (e, f.duration) : nil
            }
            var (scene, moving) = scene(step, Dictionary(actors.map { ($0.key, $0) }, uniquingKeysWith: { a, _ in a }))
            animating = moving
            for i in scene.windows.indices { scene.windows[i].frame = toDisplay(scene.windows[i].frame) }
            scene.liquid = scene.liquid.map(toDisplay)
            rim?.render(scene, tuning: tuning, scale: scale)
            if !animating, actors.isEmpty {
                link.invalidate()
                self.link = nil
                if scene.isEmpty { panel.orderOut(nil) }
            }
        }
        resume()
    }

    private func toDisplay(_ r: CGRect) -> CGRect { r.offsetBy(dx: -displayFrame.minX, dy: -displayFrame.minY) }
    /// Global top-left points to this panel's bottom-left layer space.
    private func local(_ r: CGRect) -> CGRect { ScreenSpace(primaryHeight: displayFrame.height).flip(toDisplay(r)) }

    private func withoutActions(_ body: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        body()
        CATransaction.commit()
    }
}
