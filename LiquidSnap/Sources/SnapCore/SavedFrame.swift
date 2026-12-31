#if canImport(CoreGraphics)
import CoreGraphics
#endif
import Foundation

/// A named arrangement of apps. It keeps which apps, where and how big, never their documents.
public struct SavedFrame: Codable, Equatable, Identifiable, Sendable {
    public struct Slot: Codable, Equatable, Sendable {
        public var bundleID: String
        public var appName: String
        public var weight: Double
    }
    public struct Column: Codable, Equatable, Sendable {
        public var slots: [Slot]
        public var weight: Double
    }
    public var id: UUID
    public var name: String
    public var columns: [Column]
    /// Fractions of the display's usable area, so a frame fits another display too.
    public var x, y, width, height: Double

    public init(id: UUID = UUID(), name: String, group: SnapGroup, visible: CGRect, apps: [WindowKey: (bundleID: String, name: String)]) {
        self.id = id; self.name = name
        columns = group.columns.map { c in
            Column(slots: c.cells.map { Slot(bundleID: apps[$0.key]?.bundleID ?? "", appName: apps[$0.key]?.name ?? "", weight: Double($0.weight)) },
                   weight: Double(c.weight))
        }
        x = Double((group.rect.minX - visible.minX) / visible.width)
        y = Double((group.rect.minY - visible.minY) / visible.height)
        width = Double(group.rect.width / visible.width)
        height = Double(group.rect.height / visible.height)
    }

    public var slots: [Slot] { columns.flatMap(\.slots) }

    /// - Parameter windows: the window found for each slot, in the order of `slots`. Others close
    ///   up over a missing one.
    public func group(windows: [WindowKey?], visible: CGRect, gap: CGFloat) -> SnapGroup? {
        var rest = windows[...]
        let filled = columns.map { c in
            SnapGroup.Column(cells: c.slots.compactMap { slot in
                rest.popFirst().flatMap { $0 }.map { SnapGroup.Cell(key: $0, weight: CGFloat(slot.weight)) }
            }, weight: CGFloat(c.weight))
        }
        let size = CGSize(width: min(1, CGFloat(width)) * visible.width, height: min(1, CGFloat(height)) * visible.height)
        let rect = CGRect(x: min(max(visible.minX, visible.minX + CGFloat(x) * visible.width), visible.maxX - size.width).rounded(),
                          y: min(max(visible.minY, visible.minY + CGFloat(y) * visible.height), visible.maxY - size.height).rounded(),
                          width: size.width.rounded(), height: size.height.rounded())
        return SnapGroup(columns: filled, rect: rect, gap: gap)
    }
}

public enum JoinLimit {
    /// How many windows fit side by side: about four on a laptop, more on a large display.
    public static func automatic(width: CGFloat) -> Int { max(2, Int(width / 360)) }
}

/// Tells a quick pull, which frees a window, from an ordinary move, which brings the group along.
public struct PullDetector: Sendable {
    public static let speed: CGFloat = 1500 // Points per second.
    public static let time: TimeInterval = 0.16
    private var began: TimeInterval?
    public init() {}
    /// - Parameter distance: how far the window is from where it was picked up.
    /// - Returns: true, false once it is known to be an ordinary move, or nil while undecided.
    public mutating func update(distance: CGFloat, at now: TimeInterval) -> Bool? {
        guard let began else { if distance > 0 { self.began = now }; return nil }
        let elapsed = now - began
        if distance >= Self.speed * Self.time * 0.6, distance / CGFloat(max(elapsed, 0.001)) >= Self.speed { return true }
        return elapsed > Self.time ? false : nil
    }
}
