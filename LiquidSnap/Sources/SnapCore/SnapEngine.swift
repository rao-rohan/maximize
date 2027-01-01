#if canImport(CoreGraphics)
import CoreGraphics
#endif
import Foundation

public typealias WindowKey = UInt32

/// The edge of the target window that the dragged window approaches.
public enum SnapEdge: String, Sendable { case left, right, top, bottom }

public struct SnapCandidate: Equatable, Sendable {
    public let target: WindowKey
    public let edge: SnapEdge
    /// Points between the facing edges. Negative when the windows overlap.
    public let distance: CGFloat
}

/// Decides which window a dragged window would join. Pure, with no memory except `current`.
public struct SnapEngine: Sendable {
    public var bridgeDistance: CGFloat
    /// A bridge breaks at this multiple of the distance at which it forms, so it can't flicker.
    public var releaseFactor: CGFloat = 1.3
    /// Another window takes a bridge over once it is this much nearer, in points, and no more than
    /// half as far away. Less than that, and the bridge would jump back and forth.
    public var takeoverMargin: CGFloat = 24
    public var maximumOverlap: CGFloat = 40
    /// How far over a stackable target a window may be dropped to go below or above it, as a fraction of the
    /// target's height. The system stops windows short of the screen's bottom, so there is often
    /// no way to bring one fully below a tall target.
    public var stackOverlap: CGFloat = 0.5
    public private(set) var current: SnapCandidate?

    public init(bridgeDistance: CGFloat) { self.bridgeDistance = bridgeDistance }

    public mutating func reset() { current = nil }

    /// - Parameters:
    ///   - targets: windows that can be joined, keyed by ID; leave out covered ones.
    ///   - edges: which edges of a target are free. A window beside another has fewer.
    ///   - stackable: targets that accept a window dropped over their lower part.
    @discardableResult
    public mutating func update(
        dragged: CGRect, targets: [WindowKey: CGRect], edges: (WindowKey) -> [SnapEdge] = { _ in [.left, .right, .top, .bottom] },
        stackable: Set<WindowKey> = []
    ) -> SnapCandidate? {
        func allowedOverlap(_ key: WindowKey, _ frame: CGRect, _ edge: SnapEdge) -> CGFloat {
            (edge == .bottom || edge == .top) && stackable.contains(key) ? max(maximumOverlap, frame.height * stackOverlap) : maximumOverlap
        }
        let found = targets.flatMap { key, frame in
            edges(key).compactMap { edge -> SnapCandidate? in
                guard let d = Self.distance(dragged, frame, edge, overlap: 0.3),
                      d <= bridgeDistance, d >= -allowedOverlap(key, frame, edge) else { return nil }
                return SnapCandidate(target: key, edge: edge, distance: d)
            }
        }
        // The key breaks ties, because dictionary order varies between calls.
        let nearest = found.min { (abs($0.distance), $0.target) < (abs($1.distance), $1.target) }
        if let held = current, let frame = targets[held.target], edges(held.target).contains(held.edge),
           let d = Self.distance(dragged, frame, held.edge, overlap: 0.15),
           d <= bridgeDistance * releaseFactor, d >= -allowedOverlap(held.target, frame, held.edge) * releaseFactor {
            let taken = nearest.map { d > 0 && $0.target != held.target && abs($0.distance) + takeoverMargin <= d && abs($0.distance) * 2 <= d } ?? false
            current = taken ? nearest : SnapCandidate(target: held.target, edge: held.edge, distance: d)
            return current
        }
        current = nearest
        return current
    }

    /// 0 at the distance where a bridge breaks, 1 when the edges meet.
    public func strength(at distance: CGFloat) -> Double {
        let limit = bridgeDistance * releaseFactor
        let t = Double(max(0, min(1, 1 - distance / limit)))
        return t * t * (3 - 2 * t)
    }

    /// Distance between facing edges, or nil if too little of the edges face each other.
    static func distance(_ a: CGRect, _ target: CGRect, _ edge: SnapEdge, overlap minimum: CGFloat) -> CGFloat? {
        switch edge {
        case .left, .right:
            let shared = min(a.maxY, target.maxY) - max(a.minY, target.minY)
            guard shared >= minimum * min(a.height, target.height) else { return nil }
            return edge == .right ? a.minX - target.maxX : target.minX - a.maxX
        case .top, .bottom:
            let shared = min(a.maxX, target.maxX) - max(a.minX, target.minX)
            guard shared >= minimum * min(a.width, target.width) else { return nil }
            return edge == .bottom ? a.minY - target.maxY : target.minY - a.maxY
        }
    }

    /// Fraction of `frame` hidden by the windows in front of it, sampled on a grid.
    public static func coveredFraction(of frame: CGRect, by front: [CGRect]) -> Double {
        let n = 12
        var covered = 0
        for i in 0..<n {
            for j in 0..<n {
                let p = CGPoint(x: frame.minX + (CGFloat(i) + 0.5) * frame.width / CGFloat(n),
                                y: frame.minY + (CGFloat(j) + 0.5) * frame.height / CGFloat(n))
                if front.contains(where: { $0.contains(p) }) { covered += 1 }
            }
        }
        return Double(covered) / Double(n * n)
    }
}
