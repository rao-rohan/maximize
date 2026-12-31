#if canImport(CoreGraphics)
import CoreGraphics
#endif
import Foundation

public struct WindowListEntry: Equatable, Sendable {
    public let id: UInt32
    public let pid: Int32
    public let frame: CGRect
    public init(id: UInt32, pid: Int32, frame: CGRect) { self.id = id; self.pid = pid; self.frame = frame }
}

public enum WindowMatcher {
    /// Finds a window ID from PID and frame, for when the private AX call is unavailable.
    /// Returns nil if two windows fit: capturing the wrong window is worse than not animating.
    public static func match(
        pid: Int32, frame: CGRect, in entries: [WindowListEntry], tolerance: CGFloat = 2
    ) -> UInt32? {
        let hits = entries.filter { e in
            e.pid == pid
                && abs(e.frame.minX - frame.minX) <= tolerance && abs(e.frame.minY - frame.minY) <= tolerance
                && abs(e.frame.width - frame.width) <= tolerance && abs(e.frame.height - frame.height) <= tolerance
        }
        return hits.count == 1 ? hits[0].id : nil
    }
}
