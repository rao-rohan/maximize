#if canImport(CoreGraphics)
import CoreGraphics
#endif
import Foundation

/// The liquid between two windows: a bulge on each facing edge. The renderer blends the bulges
/// with the windows' rims, so they read as one surface.
public struct Bridge: Equatable, Sendable {
    public let first: CGRect
    public let second: CGRect

    /// - Parameters:
    ///   - strength: 0...1. The bulges grow until they meet at 0.5, then the neck widens.
    ///   - join: 0...1. How far the snap has progressed; at 1 the neck fills the shared edge.
    public init?(from a: CGRect, to b: CGRect, strength: Double, join: Double = 0) {
        guard strength > 0 || join > 0 else { return nil }
        let horizontalGap = max(b.minX - a.maxX, a.minX - b.maxX)
        let verticalGap = max(b.minY - a.maxY, a.minY - b.maxY)
        let reach = CGFloat(min(1, max(strength / 0.5, join)))
        let widen = CGFloat(max(0, min(1, (strength - 0.5) / 0.5)))
        let base = 0.12 + 0.10 * CGFloat(min(1, strength / 0.5)) + 0.08 * widen
        let half = base + (0.5 - base) * CGFloat(max(0, min(1, join)))

        if horizontalGap >= verticalGap {
            let left = a.midX <= b.midX ? a : b, right = a.midX <= b.midX ? b : a
            let lo = max(a.minY, b.minY), hi = min(a.maxY, b.maxY)
            guard hi > lo else { return nil }
            let middle = (lo + hi) / 2, h = (hi - lo) * half
            let push = max(0, right.minX - left.maxX) / 2 * reach
            // Each bulge starts inside its window, so the blend has no seam at the edge.
            first = CGRect(x: left.maxX - 12, y: middle - h, width: 12 + push, height: 2 * h)
            second = CGRect(x: right.minX - push, y: middle - h, width: 12 + push, height: 2 * h)
        } else {
            let top = a.midY <= b.midY ? a : b, bottom = a.midY <= b.midY ? b : a
            let lo = max(a.minX, b.minX), hi = min(a.maxX, b.maxX)
            guard hi > lo else { return nil }
            let middle = (lo + hi) / 2, w = (hi - lo) * half
            let push = max(0, bottom.minY - top.maxY) / 2 * reach
            first = CGRect(x: middle - w, y: top.maxY - 12, width: 2 * w, height: 12 + push)
            second = CGRect(x: middle - w, y: bottom.minY - push, width: 2 * w, height: 12 + push)
        }
    }
}
