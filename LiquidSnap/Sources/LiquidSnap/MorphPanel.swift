import AppKit
import SnapCore

/// One drop of glass that springs between frames. Its content keeps its final size, so nothing
/// stretches on the way.
@MainActor
class Drop {
    let glass: GlassView
    let body = NSView()
    private(set) var spring: RectSpring
    private var alpha: Spring
    private let radius: CGFloat
    var delay: Double
    var frame: CGRect { spring.isSettled ? spring.target : spring.rect }
    var goal: CGRect { spring.target }
    var isSettled: Bool { delay <= 0 && spring.isSettled && abs(alpha.value - alpha.target) < 0.01 }

    /// Frames are in the panel's coordinates.
    init(look: Look, radius: CGFloat, from: CGRect, to: CGRect, delay: Double = 0) {
        self.radius = radius; self.delay = delay
        glass = GlassView(look: look, radius: radius)
        spring = RectSpring(from: from, to: to, response: 0.38, damping: 0.78)
        alpha = Spring(value: 0, target: 1, response: 0.3, damping: 1)
        body.frame = CGRect(origin: .zero, size: to.size)
        body.wantsLayer = true
        glass.content.addSubview(body)
        layout()
    }

    func move(to r: CGRect, showing: Bool = true, delay: Double = 0) {
        spring.retarget(r); alpha.target = showing ? 1 : 0; self.delay = delay
    }

    /// For new content of another size.
    func resize(to r: CGRect) { body.setFrameSize(r.size); spring.retarget(r) }

    func jump() {
        spring = RectSpring(from: goal, to: goal, response: 0.38, damping: 0.78)
        delay = 0
        layout()
    }

    func advance(_ dt: Double) {
        if delay > 0 { delay -= dt; return }
        if !spring.isSettled { spring.advance(by: dt) }
        alpha.advance(by: dt)
        layout()
    }

    func layout() {
        let f = frame
        glass.frame = f
        glass.radius = min(radius, f.width / 2, f.height / 2)
        let k = max(f.width / max(1, body.bounds.width), f.height / max(1, body.bounds.height))
        body.frame = CGRect(x: (f.width - body.bounds.width) / 2, y: (f.height - body.bounds.height) / 2,
                            width: body.bounds.width, height: body.bounds.height)
        // The content arrives once there is room for it.
        body.alphaValue = CGFloat(alpha.value) * max(0, min(1, (k - 0.35) / 0.5))
        glass.alphaValue = max(0, min(1, CGFloat(alpha.value) * 1.6))
        glass.isHidden = alpha.target == 0 && alpha.value < 0.02 // Also hides it from VoiceOver.
    }
}

/// A clear panel over one display that holds drops. Clicks between drops reach what is below.
/// It takes the keyboard without activating this app.
@MainActor
final class MorphPanel: NSPanel {
    private(set) var drops: [Drop] = []
    var onKey: (NSEvent) -> Bool = { _ in false }
    var takesKeyboard = true
    private let host = NSView()
    private var root = NSView()
    private var link: CADisplayLink?
    private var last: CFTimeInterval?
    private var settled: [() -> Void] = []
    private(set) var isClosing = false
    /// An invisible part of the panel that also takes the mouse.
    private var zone: NSView?

    init(screen: NSScreen) {
        super.init(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        level = .statusBar
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        ignoresMouseEvents = true
        acceptsMouseMovedEvents = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        root.wantsLayer = true
        host.frame = CGRect(origin: .zero, size: screen.frame.size)
        host.autoresizingMask = [.width, .height]
        #if compiler(>=6.2)
        if #available(macOS 26, *) {
            // Glass shapes closer than this flow together.
            let container = NSGlassEffectContainerView()
            container.spacing = 14
            container.contentView = host
            root = container
        } else { root.addSubview(host) }
        #else
        root.addSubview(host)
        #endif
        contentView = root
    }

    override var canBecomeKey: Bool { takesKeyboard }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, onKey(event) { return }
        super.sendEvent(event)
    }
    override func performKeyEquivalent(with event: NSEvent) -> Bool { onKey(event) || super.performKeyEquivalent(with: event) }

    /// Text fields here are typed into while a file is held over them. An ordinary editor takes the
    /// file and writes its path into the name.
    private lazy var editor = Editor()
    override func fieldEditor(_ createFlag: Bool, for object: Any?) -> NSText? { editor }
    private final class Editor: NSTextView {
        convenience init() { self.init(frame: .zero); isFieldEditor = true }
        override var acceptableDragTypes: [NSPasteboard.PasteboardType] { [] }
        override func updateDragTypeRegistration() { unregisterDraggedTypes() }
    }

    func local(_ global: CGRect, _ space: ScreenSpace) -> CGRect { space.flip(global).offsetBy(dx: -frame.minX, dy: -frame.minY) }

    /// - Parameter parent: a drop the new ones flow out from under. On top, they would cover the
    ///   place they come from, and take a held file from it.
    func add(_ new: [Drop], under parent: Drop? = nil) {
        for d in new {
            if let parent { host.addSubview(d.glass, positioned: .below, relativeTo: parent.glass) } else { host.addSubview(d.glass) }
        }
        drops += new
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion { new.forEach { $0.jump() } }
        // Only once: a window that is ordered again under a held file refuses it for a moment.
        if !isVisible { orderFrontRegardless() }
        if takesKeyboard, !isKeyWindow { makeKey() }
        wake()
    }

    func setZone(_ view: NSView?) {
        zone?.removeFromSuperview()
        zone = view
        if let view { host.addSubview(view, positioned: .below, relativeTo: nil) }
    }

    func remove(_ drop: Drop) { drop.glass.removeFromSuperview(); drops.removeAll { $0 === drop } }

    /// The panel covers the display, so it may take the mouse only while the pointer is on a drop.
    func pointer(at global: CGPoint, _ space: ScreenSpace) {
        let p = local(CGRect(origin: global, size: .zero), space).origin
        ignoresMouseEvents = isClosing || !(drops.contains { $0.goal.contains(p) || $0.frame.contains(p) } || zone?.frame.contains(p) == true)
    }

    /// A drag that began in this panel. Mouse-moved events stop during one, so the panel has to
    /// step aside here or it would swallow the drop.
    func dragMoved(to p: CGPoint) {
        let q = CGPoint(x: p.x - frame.minX, y: p.y - frame.minY)
        ignoresMouseEvents = isClosing || !drops.contains { $0.goal.contains(q) }
    }

    func wake() {
        guard link == nil else { return }
        last = nil
        let new = host.displayLink(target: self, selector: #selector(tick(_:)))
        let rate = Float(max(60, screen?.maximumFramesPerSecond ?? 60))
        new.preferredFrameRateRange = CAFrameRateRange(minimum: min(60, rate), maximum: rate, preferred: rate)
        new.add(to: .main, forMode: .common)
        link = new
    }

    /// Springs every drop to where `target` says, then leaves the screen.
    func tuck(_ target: (Drop) -> CGRect, then done: @escaping () -> Void = {}) {
        guard !isClosing else { return }
        isClosing = true
        ignoresMouseEvents = true
        if isKeyWindow { resignKey() }
        for d in drops { d.move(to: target(d), showing: false) }
        settled.append { [weak self] in self?.dismiss(); done() }
        wake()
    }

    func whenSettled(_ work: @escaping () -> Void) { settled.append(work); wake() }

    func dismiss() {
        isClosing = true
        link?.invalidate(); link = nil
        orderOut(nil)
        drops.forEach { $0.glass.removeFromSuperview() }
        drops = []
        settled = []
    }

    @objc private func tick(_ link: CADisplayLink) {
        let dt = min(last.map { link.timestamp - $0 } ?? link.duration, 1.0 / 30)
        last = link.timestamp
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        drops.forEach { $0.advance(dt) }
        CATransaction.commit()
        guard drops.allSatisfy(\.isSettled) else { return }
        link.invalidate()
        self.link = nil
        let work = settled
        settled = []
        work.forEach { $0() }
    }
}
