import Foundation

/// Turns pointer positions into "rested here long enough" and "left".
/// Feed it on every pointer move and once more when `deadline` passes.
public struct Dwell<ID: Equatable & Sendable>: Sendable {
    public enum Event: Equatable, Sendable { case open(ID), close }
    public var delay: TimeInterval
    /// How long the pointer may be away before what opened closes, so crossing a gap is forgiven.
    public var grace: TimeInterval
    public private(set) var opened: ID?
    private var candidate: (id: ID, since: TimeInterval)?
    private var leftAt: TimeInterval?

    public init(delay: TimeInterval, grace: TimeInterval = 0.25) { self.delay = delay; self.grace = grace }

    /// When to call `update` again even if the pointer doesn't move.
    public var deadline: TimeInterval? {
        [candidate.map { $0.since + delay }, leftAt.map { $0 + grace }].compactMap { $0 }.min()
    }

    /// - Parameters:
    ///   - id: what the pointer is on, if anything.
    ///   - inside: the pointer is on what opened, so it must stay.
    public mutating func update(on id: ID?, inside: Bool = false, at now: TimeInterval) -> Event? {
        if inside || (id != nil && id == opened) {
            candidate = nil; leftAt = nil
            return nil
        }
        if let id {
            if candidate?.id != id { candidate = (id, now) }
            if let c = candidate, now - c.since >= delay {
                candidate = nil; leftAt = nil; opened = id
                return .open(id)
            }
        } else { candidate = nil }
        guard opened != nil else { return nil }
        if leftAt == nil { leftAt = now }
        if let left = leftAt, now - left >= grace {
            opened = nil; leftAt = nil
            return .close
        }
        return nil
    }

    /// It was opened some other way, by the shortcut say, or anew. It closes as if it had been rested on.
    public mutating func open(_ id: ID) { opened = id; candidate = nil; leftAt = nil }

    public mutating func reset() { opened = nil; candidate = nil; leftAt = nil }
}
