import Foundation

/// Recognises a modifier key pressed and released twice quickly, with nothing else touched.
public struct DoubleTap: Sendable {
    public var window: TimeInterval
    private var pressedAt: TimeInterval?
    private var firstTapAt: TimeInterval?

    public init(window: TimeInterval = 0.35) { self.window = window }

    /// - Parameters:
    ///   - down: the watched key is now down.
    ///   - alone: no other modifier is down.
    /// - Returns: true at the end of the second tap.
    public mutating func modifiers(down: Bool, alone: Bool, at now: TimeInterval) -> Bool {
        guard alone else { cancel(); return false }
        if down {
            if let first = firstTapAt, now - first > window { firstTapAt = nil }
            pressedAt = now
            return false
        }
        guard let pressed = pressedAt else { return false }
        pressedAt = nil
        guard now - pressed <= window else { firstTapAt = nil; return false } // Held, not tapped.
        if firstTapAt != nil { firstTapAt = nil; return true }
        firstTapAt = now
        return false
    }

    /// Any other key or a click in between.
    public mutating func cancel() { pressedAt = nil; firstTapAt = nil }
}
