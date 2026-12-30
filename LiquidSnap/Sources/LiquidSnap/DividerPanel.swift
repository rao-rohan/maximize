import AppKit
import SnapCore

/// An invisible strip over the gap between two windows that can be dragged.
@MainActor
final class DividerPanel: NSPanel {
    private final class Handle: NSView {
        var vertical = true
        var onDrag: (NSEvent.Phase, CGFloat) -> Void = { _, _ in }
        private var start = CGPoint.zero

        override func resetCursorRects() { addCursorRect(bounds, cursor: vertical ? .resizeLeftRight : .resizeUpDown) }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func mouseDown(with event: NSEvent) { start = NSEvent.mouseLocation; onDrag(.began, 0) }
        override func mouseDragged(with event: NSEvent) { onDrag(.changed, delta) }
        override func mouseUp(with event: NSEvent) { onDrag(.ended, delta) }
        // Positive is right or down, matching the layout's coordinates.
        private var delta: CGFloat {
            vertical ? NSEvent.mouseLocation.x - start.x : start.y - NSEvent.mouseLocation.y
        }
    }

    private let handle = Handle()
    override var canBecomeKey: Bool { false }

    init(vertical: Bool, onDrag: @escaping (NSEvent.Phase, CGFloat) -> Void) {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        level = .floating
        isOpaque = false
        // Fully clear pixels would let clicks fall through.
        backgroundColor = NSColor(white: 0.5, alpha: 0.01)
        hasShadow = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        collectionBehavior = [.fullScreenAuxiliary, .ignoresCycle]
        handle.vertical = vertical
        handle.onDrag = onDrag
        contentView = handle
    }
}
