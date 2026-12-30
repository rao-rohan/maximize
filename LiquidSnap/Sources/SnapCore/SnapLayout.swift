import Foundation

public enum SnapSide: String, Sendable { case left, right }

/// Where a window belongs beside its anchor. All rects are top-left-origin global points.
public struct SnapLayout: Equatable, Sendable {
    public let anchor: CGRect
    public let visible: CGRect
    public let gap: CGFloat
    public let side: SnapSide

    public init(anchor: CGRect, visible: CGRect, gap: CGFloat, side: SnapSide) {
        self.anchor = anchor; self.visible = visible; self.gap = gap; self.side = side
    }

    /// Chooses the side the window is already on, then the other side, then the roomier side
    /// with a narrower window. Returns nil when neither side has `minWidth` of space.
    public static func plan(
        moving: CGRect, anchor: CGRect, visible: CGRect, gap: CGFloat, minWidth: CGFloat = 200
    ) -> (layout: SnapLayout, target: CGRect)? {
        let preferred: SnapSide = moving.midX >= anchor.midX ? .right : .left
        let order: [SnapSide] = preferred == .right ? [.right, .left] : [.left, .right]
        let layouts = order.map { SnapLayout(anchor: anchor, visible: visible, gap: gap, side: $0) }
        guard let layout = layouts.first(where: { $0.room >= moving.width })
            ?? layouts.max(by: { $0.room < $1.room }) else { return nil }
        let width = min(moving.width, layout.room)
        guard width >= min(minWidth, moving.width) else { return nil }
        let size = CGSize(width: width, height: min(anchor.height, visible.height))
        return (layout, CGRect(origin: layout.origin(for: size), size: size))
    }

    var room: CGFloat {
        side == .right ? visible.maxX - anchor.maxX - gap : anchor.minX - gap - visible.minX
    }

    /// Position for the size the app really accepted. Staying on-screen wins over keeping the
    /// gap, so a window with a large minimum size may overlap its anchor.
    public func origin(for size: CGSize) -> CGPoint {
        let x = side == .right ? anchor.maxX + gap : anchor.minX - gap - size.width
        return CGPoint(
            x: max(visible.minX, min(x, visible.maxX - size.width)),
            y: max(visible.minY, min(anchor.minY, visible.maxY - size.height)))
    }
}
