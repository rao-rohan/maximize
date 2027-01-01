#if canImport(CoreGraphics)
import CoreGraphics
#endif
import Foundation

/// The only place that converts between the two global coordinate systems.
///
/// AX, Core Graphics and ScreenCaptureKit put the origin at the top-left of the primary
/// display with y pointing down. AppKit puts it at the primary's bottom-left with y pointing up.
/// Both are in points across every display, so scale factors matter only for pixel sizes.
public struct ScreenSpace: Equatable, Sendable {
    /// Height in points of the primary display (`NSScreen.screens[0]`, not `NSScreen.main`).
    public let primaryHeight: CGFloat

    public init(primaryHeight: CGFloat) { self.primaryHeight = primaryHeight }

    /// The conversion is its own inverse, so one function serves both directions.
    public func flip(_ r: CGRect) -> CGRect {
        CGRect(x: r.minX, y: primaryHeight - r.maxY, width: r.width, height: r.height)
    }

    public static func pixelSize(_ size: CGSize, scale: CGFloat) -> (width: Int, height: Int) {
        (max(1, Int((size.width * scale).rounded())), max(1, Int((size.height * scale).rounded())))
    }

    /// Index of the display showing most of `rect`, or nil if it is on none of them.
    public static func displayIndex(for rect: CGRect, displays: [CGRect]) -> Int? {
        let areas = displays.map { d -> CGFloat in
            let i = d.intersection(rect)
            return i.isNull ? 0 : i.width * i.height
        }
        guard let best = areas.max(), best > 0 else { return nil }
        return areas.firstIndex(of: best)
    }

    /// Whether the pointer is pushed against an edge of its display. A window let go there belongs to
    /// the system's tiling, or to another window manager.
    public static func isAtEdge(_ p: CGPoint, of display: CGRect) -> Bool {
        p.x <= display.minX + 1 || p.y <= display.minY + 1 || p.x >= display.maxX - 2 || p.y >= display.maxY - 2
    }
}
