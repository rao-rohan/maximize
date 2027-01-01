#if canImport(CoreGraphics)
import CoreGraphics
#endif
import Foundation

/// What a change of a window's frame says about the hand that made it.
public enum HandMotion: Equatable, Sendable {
    case moving, resizing

    /// Nil until the frame has changed enough to tell.
    ///
    /// A window dragged off the edge of the screen it was tiled to gets its old size back on the way.
    /// That is still a move: pulling on an edge or a corner leaves the opposite side where it was.
    public init?(from a: CGRect, to b: CGRect) {
        enum Axis { case still, stretched, shifted }
        func axis(_ low: CGFloat, _ high: CGFloat) -> Axis {
            if abs(low) <= 1, abs(high) <= 1 { return .still }
            // With Option held both sides go out or in by the same amount.
            return abs(low) <= 1 || abs(high) <= 1 || abs(low + high) <= 2 ? .stretched : .shifted
        }
        let axes = [axis(b.minX - a.minX, b.maxX - a.maxX), axis(b.minY - a.minY, b.maxY - a.maxY)]
        if abs(b.width - a.width) > 1 || abs(b.height - a.height) > 1 { self = axes.contains(.shifted) ? .moving : .resizing }
        else if hypot(b.minX - a.minX, b.minY - a.minY) > 3 { self = .moving }
        else { return nil }
    }
}

/// What happened to a group's windows when something other than this app moved them: a window
/// manager's shortcut, the system's own tiling, or a display that went away.
public enum GroupDrift: Equatable, Sendable {
    case none
    /// All of them went the same way, so they are still together.
    case together(dx: CGFloat, dy: CGFloat)
    /// These went their own way.
    case apart([WindowKey])

    /// - Parameter tolerance: how far apps may be from where they were put, as when they round
    ///   their size to whole characters.
    public init(placed: [WindowKey: CGRect], now: [WindowKey: CGRect], tolerance: CGFloat = 40) {
        func differs(_ a: CGRect, _ b: CGRect) -> Bool {
            max(abs(a.minX - b.minX), abs(a.minY - b.minY), abs(a.width - b.width), abs(a.height - b.height)) > tolerance
        }
        let both = placed.keys.filter { now[$0] != nil }.sorted()
        let strays = both.filter { key in placed[key].flatMap { p in now[key].map { differs(p, $0) } } ?? false }
        guard let first = strays.first, let a = placed[first], let b = now[first] else { self = .none; return }
        let dx = b.minX - a.minX, dy = b.minY - a.minY
        let same = strays.count == placed.count && strays.allSatisfy { key in
            guard let p = placed[key], let n = now[key] else { return false }
            return max(abs(n.minX - p.minX - dx), abs(n.minY - p.minY - dy), abs(n.width - p.width), abs(n.height - p.height)) <= 4
        }
        self = same ? .together(dx: dx, dy: dy) : .apart(strays)
    }
}

/// Taking a window out of its group by hand.
public enum TakingOut {
    /// Let go closer than this, it goes back to the others.
    public static let distance: CGFloat = 60
    public static func isOut(from a: CGRect, to b: CGRect) -> Bool { hypot(b.minX - a.minX, b.minY - a.minY) >= distance }
}
