import AppKit
import SnapCore

/// An invisible strip over a group's glass: between two windows, or around them all.
@MainActor
final class DividerPanel: NSPanel {
    struct Actions {
        /// The offset from where the drag began, positive right and down as in the layout.
        var drag: (NSEvent.Phase, CGPoint) -> Void = { _, _ in }
        var doubleClick: () -> Void = {}
        var menu: () -> NSMenu? = { nil }
    }

    private final class Handle: NSView {
        var cursor = NSCursor.arrow
        var actions = Actions()
        private var start = CGPoint.zero
        private var dragging = false

        override func resetCursorRects() { addCursorRect(bounds, cursor: cursor) }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func mouseDown(with event: NSEvent) {
            start = window?.convertPoint(toScreen: event.locationInWindow) ?? NSEvent.mouseLocation; dragging = false
            if event.clickCount == 2 { actions.doubleClick() }
        }
        override func mouseDragged(with event: NSEvent) {
            if !dragging { dragging = true; actions.drag(.began, .zero) }
            actions.drag(.changed, delta)
        }
        override func mouseUp(with event: NSEvent) { if dragging { dragging = false; actions.drag(.ended, delta) } }
        override func menu(for event: NSEvent) -> NSMenu? { actions.menu() }
        private var delta: CGPoint { CGPoint(x: NSEvent.mouseLocation.x - start.x, y: start.y - NSEvent.mouseLocation.y) }
    }

    override var canBecomeKey: Bool { false }

    init(cursor: NSCursor, actions: Actions) {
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
        let handle = Handle()
        handle.cursor = cursor
        handle.actions = actions
        contentView = handle
    }

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    /// Where the strips around a group go, thick enough to grab.
    static func outline(of r: CGRect) -> [(SnapGroup.Sides, CGRect)] {
        let t: CGFloat = 9, c: CGFloat = 16
        return [(.left, CGRect(x: r.minX - t, y: r.minY + c, width: t, height: r.height - 2 * c)),
                (.right, CGRect(x: r.maxX, y: r.minY + c, width: t, height: r.height - 2 * c)),
                (.top, CGRect(x: r.minX + c, y: r.minY - t, width: r.width - 2 * c, height: t)),
                (.bottom, CGRect(x: r.minX + c, y: r.maxY, width: r.width - 2 * c, height: t)),
                ([.left, .top], CGRect(x: r.minX - t, y: r.minY - t, width: c, height: c)),
                ([.right, .top], CGRect(x: r.maxX + t - c, y: r.minY - t, width: c, height: c)),
                ([.left, .bottom], CGRect(x: r.minX - t, y: r.maxY + t - c, width: c, height: c)),
                ([.right, .bottom], CGRect(x: r.maxX + t - c, y: r.maxY + t - c, width: c, height: c))]
    }

    static func cursor(for sides: SnapGroup.Sides) -> NSCursor {
        if #available(macOS 15, *) {
            let position: NSCursor.FrameResizePosition = switch sides {
            case .left: .left
            case .right: .right
            case .top: .top
            case .bottom: .bottom
            case [.left, .top]: .topLeft
            case [.right, .top]: .topRight
            case [.left, .bottom]: .bottomLeft
            default: .bottomRight
            }
            return .frameResize(position: position, directions: .all)
        }
        switch sides {
        case .left, .right: return .resizeLeftRight
        case .top, .bottom: return .resizeUpDown
        default: return .crosshair
        }
    }
}
