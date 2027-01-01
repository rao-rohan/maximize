import AppKit
import SnapCore

/// What comes up when pointing at a group's glass: its name, and the layouts it can take.
@MainActor
final class GroupPill {
    struct Option { let layout: SnapGroup.Layout; let name: String; let frames: [CGRect] }

    var look = Look.liquid
    var onName: () -> Void = {}
    var onLayout: (SnapGroup.Layout) -> Void = { _ in }
    private var panel: MorphPanel?
    private var options: [Option] = []
    private var tiles: [Drop] = []
    private(set) var region = CGRect.null
    var isOpen: Bool { panel != nil }
    var isPersistent = false
    var showsLayouts: Bool { !tiles.isEmpty }
    private var space: ScreenSpace { ScreenSpace(primaryHeight: NSScreen.screens.first?.frame.height ?? 0) }

    /// - Parameter p: the point on the glass, in global points.
    func show(name: String, options: [Option], at p: CGPoint, visible: CGRect, screen: NSScreen) {
        close()
        self.options = options
        let panel = MorphPanel(screen: screen)
        panel.takesKeyboard = false
        self.panel = panel
        let title = PillButton(title: name, font: look.titleFont(13)) { [weak self] in self?.onName() }
        let pictures = options.isEmpty ? nil : LayoutPicture(frames: options[0].frames) { [weak self] in self?.showLayouts() }
        pictures?.setAccessibilityLabel(String(localized: "Layout"))
        let width = min(260, title.fittingSize.width + 24) + (pictures == nil ? 0 : 40)
        var r = CGRect(x: p.x - width / 2, y: p.y - 48, width: width, height: 34)
        if r.minY < visible.minY + 4 { r.origin.y = p.y + 16 }
        r.origin.x = max(visible.minX + 6, min(r.minX, visible.maxX - 6 - width))
        // Beside the pointer, not under it, or a drop on its way out takes the click meant for the glass.
        let start = CGRect(x: p.x - 8, y: r.minY < p.y ? p.y - 14 : p.y + 4, width: 16, height: 10)
        let drop = Drop(look: look, radius: 17, from: panel.local(start, space), to: panel.local(r, space))
        title.frame = CGRect(x: 12, y: 0, width: width - 24 - (pictures == nil ? 0 : 40), height: 34)
        drop.body.addSubview(title)
        if let pictures { pictures.frame = CGRect(x: width - 42, y: 7, width: 30, height: 20); drop.body.addSubview(pictures) }
        panel.add([drop])
        region = r.union(CGRect(x: p.x - 6, y: p.y - 6, width: 12, height: 12)).insetBy(dx: -8, dy: -8)
        base = r; area = visible
        panel.pointer(at: Pointer.location, space)
    }

    private var base = CGRect.zero, area = CGRect.zero

    private func showLayouts() {
        guard let panel, tiles.isEmpty else { return }
        let size = CGSize(width: 104, height: 84), gap: CGFloat = 10
        let total = CGFloat(options.count) * (size.width + gap) - gap
        let x = max(area.minX + 6, min(base.midX - total / 2, area.maxX - 6 - total))
        let up = base.minY - size.height - gap > area.minY
        let y = up ? base.minY - size.height - gap : base.maxY + gap
        tiles = options.enumerated().map { i, option in
            let r = CGRect(x: x + CGFloat(i) * (size.width + gap), y: y, width: size.width, height: size.height)
            let drop = Drop(look: look, radius: 16, from: panel.local(base, space), to: panel.local(r, space), delay: Double(i) * 0.03)
            let picture = LayoutPicture(frames: option.frames) { [weak self] in self?.onLayout(option.layout) }
            picture.setAccessibilityLabel(option.name)
            picture.frame = CGRect(x: 16, y: 28, width: 72, height: 44)
            let label = NSTextField(labelWithString: option.name)
            label.font = look.titleFont(11); label.alignment = .center
            label.frame = CGRect(x: 4, y: 7, width: size.width - 8, height: 15)
            drop.body.addSubview(picture); drop.body.addSubview(label)
            region = region.union(r.insetBy(dx: -10, dy: -10))
            return drop
        }
        panel.add(tiles)
    }

    func pointerMoved(_ p: CGPoint) { panel?.pointer(at: p, space) }

    func close() {
        guard let panel else { return }
        let end = panel.local(CGRect(x: base.midX - 8, y: base.midY - 4, width: 16, height: 8), space)
        panel.tuck { _ in end }
        self.panel = nil; tiles = []; region = .null
    }
}

/// A short message, or a question with a text field, on a drop near the middle of a display.
@MainActor
enum Note {
    private static var current: MorphPanel?
    private static var timer: Task<Void, Never>?
    private static var clicks: ClickCatcher?

    /// - Parameter action: a button beside the message, such as Undo.
    static func show(_ text: String, look: Look, actions: [(String, @MainActor () -> Void)] = [], seconds: Double = 5, widest: CGFloat = 420) {
        let label = NSTextField(labelWithString: text)
        label.font = look.titleFont(13)
        label.lineBreakMode = .byTruncatingMiddle
        let buttons = actions.map { title, work in PillButton(title: title, font: look.titleFont(13, .semibold), tint: .controlAccentColor) { close(); work() } }
        let textWidth = min(widest, label.fittingSize.width + 4)
        let width = 36 + textWidth + buttons.reduce(0) { $0 + $1.fittingSize.width + 14 }
        guard let drop = present(size: CGSize(width: width, height: 42), look: look, keyboard: false) else { return }
        label.frame = CGRect(x: 18, y: 12, width: textWidth, height: 18)
        drop.body.addSubview(label)
        var x = 18 + textWidth + 14
        for b in buttons { b.frame = CGRect(x: x, y: 0, width: b.fittingSize.width, height: 42); x += b.frame.width + 14; drop.body.addSubview(b) }
        if let panel = current, !buttons.isEmpty { clicks = ClickCatcher(over: drop.goal.offsetBy(dx: panel.frame.minX, dy: panel.frame.minY), above: panel, buttons: buttons) }
        timer = Task { @MainActor in
            try? await Task.sleep(for: .seconds(seconds))
            if !Task.isCancelled { close() }
        }
    }

    static func ask(_ question: String, value: String = "", secure: Bool = false, look: Look, then done: @escaping @MainActor (String) -> Void) {
        guard let drop = present(size: CGSize(width: 340, height: 84), look: look, keyboard: true), let panel = current else { return }
        let label = NSTextField(labelWithString: question)
        label.font = look.titleFont(13)
        label.frame = CGRect(x: 18, y: 54, width: 304, height: 18)
        let field = secure ? NSSecureTextField(string: value) : NSTextField(string: value)
        field.frame = CGRect(x: 18, y: 18, width: 304, height: 26)
        field.font = .systemFont(ofSize: 14)
        field.bezelStyle = .roundedBezel
        field.setAccessibilityLabel(question)
        [label, field].forEach(drop.body.addSubview)
        panel.onKey = { event in
            switch event.keyCode {
            case 53: close(); return true
            case 36, 76:
                let text = field.stringValue.trimmingCharacters(in: .whitespaces)
                close()
                if !text.isEmpty { done(text) }
                return true
            default: return false
            }
        }
        panel.makeFirstResponder(field)
        field.selectText(nil)
    }

    static func pointerMoved(_ p: CGPoint) {
        current?.pointer(at: p, ScreenSpace(primaryHeight: NSScreen.screens.first?.frame.height ?? 0))
    }

    /// Whether a click there is for the note's buttons.
    static func claims(_ p: CGPoint) -> Bool { clicks.map { ScreenSpace(primaryHeight: NSScreen.screens.first?.frame.height ?? 0).flip($0.frame).contains(p) } ?? false }

    private static func present(size: CGSize, look: Look, keyboard: Bool) -> Drop? {
        close()
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main else { return nil }
        let panel = MorphPanel(screen: screen)
        panel.takesKeyboard = keyboard
        current = panel
        let v = screen.visibleFrame.offsetBy(dx: -screen.frame.minX, dy: -screen.frame.minY)
        let end = CGRect(x: v.midX - size.width / 2, y: v.minY + 40, width: size.width, height: size.height)
        let drop = Drop(look: look, radius: 21, from: CGRect(x: v.midX - 20, y: v.minY, width: 40, height: 12), to: end)
        panel.add([drop])
        pointerMoved(Pointer.location)
        return drop
    }

    static func close() {
        timer?.cancel()
        if let old = clicks {
            old.orderOut(nil)
            clicks = nil
            // This may be running inside its own click.
            Task { @MainActor in withExtendedLifetime(old) {} }
        }
        guard let panel = current else { return }
        current = nil
        panel.tuck { CGRect(x: $0.goal.midX - 20, y: $0.goal.minY - 30, width: 40, height: 12) }
    }
}

/// Takes the clicks on a note. The note's own panel covers the display, so it only takes the mouse
/// once the app has seen the pointer arrive. On a busy Mac a quick click on Undo got there first,
/// and landed on the desktop behind it.
@MainActor
private final class ClickCatcher: NSPanel {
    init(over frame: CGRect, above panel: NSPanel, buttons: [PillButton]) {
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        level = panel.level
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        ignoresMouseEvents = false
        collectionBehavior = panel.collectionBehavior
        let content = Content()
        content.buttons = buttons
        content.setAccessibilityElement(false)
        contentView = content
        order(.above, relativeTo: panel.windowNumber)
    }
    override var canBecomeKey: Bool { false }

    private final class Content: NSView {
        var buttons: [PillButton] = []
        private var pressed: PillButton?
        /// The buttons lie in the note as they do here.
        private func button(at event: NSEvent) -> PillButton? { buttons.first { $0.frame.contains(event.locationInWindow) } }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func mouseDown(with event: NSEvent) { pressed = button(at: event); pressed?.isPressed = true }
        override func mouseUp(with event: NSEvent) {
            guard let button = pressed else { return }
            pressed = nil
            button.isPressed = false
            if self.button(at: event) === button { _ = button.accessibilityPerformPress() }
        }
    }
}

@MainActor
final class PillButton: NSView {
    private let label: NSTextField
    private let action: () -> Void

    init(title: String, font: NSFont, tint: NSColor = .labelColor, action: @escaping () -> Void) {
        label = NSTextField(labelWithString: title)
        self.action = action
        super.init(frame: .zero)
        label.font = font; label.textColor = tint; label.lineBreakMode = .byTruncatingTail
        addSubview(label)
        setAccessibilityElement(true); setAccessibilityRole(.button); setAccessibilityLabel(title)
    }
    required init?(coder: NSCoder) { nil }
    override var fittingSize: NSSize { label.fittingSize }
    override func layout() {
        super.layout()
        let h = label.fittingSize.height
        label.frame = CGRect(x: 0, y: (bounds.height - h) / 2, width: bounds.width, height: h)
    }
    override func hitTest(_ point: NSPoint) -> NSView? { frame.contains(point) ? self : nil }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    var isPressed = false { didSet { label.alphaValue = isPressed ? 0.5 : 1 } }
    override func mouseDown(with event: NSEvent) { isPressed = true }
    override func mouseUp(with event: NSEvent) {
        isPressed = false
        if bounds.contains(convert(event.locationInWindow, from: nil)) { action() }
    }
    override func accessibilityPerformPress() -> Bool { action(); return true }
}

/// A small drawing of where windows go.
@MainActor
final class LayoutPicture: NSView {
    private let shapes: [CGRect] // Fractions, top-left origin.
    private let action: () -> Void

    init(frames: [CGRect], action: @escaping () -> Void) {
        let all = frames.reduce(CGRect.null) { $0.union($1) }
        shapes = frames.map { CGRect(x: ($0.minX - all.minX) / all.width, y: ($0.minY - all.minY) / all.height, width: $0.width / all.width, height: $0.height / all.height) }
        self.action = action
        super.init(frame: .zero)
        setAccessibilityElement(true); setAccessibilityRole(.button)
    }
    required init?(coder: NSCoder) { nil }
    override var isFlipped: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        NSColor.labelColor.withAlphaComponent(0.75).setFill()
        for s in shapes {
            let r = CGRect(x: s.minX * bounds.width, y: s.minY * bounds.height, width: s.width * bounds.width, height: s.height * bounds.height)
            NSBezierPath(roundedRect: r.insetBy(dx: 1, dy: 1), xRadius: 2.5, yRadius: 2.5).fill()
        }
    }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { alphaValue = 0.5 }
    override func mouseUp(with event: NSEvent) {
        alphaValue = 1
        if bounds.contains(convert(event.locationInWindow, from: nil)) { action() }
    }
    override func accessibilityPerformPress() -> Bool { action(); return true }
}
