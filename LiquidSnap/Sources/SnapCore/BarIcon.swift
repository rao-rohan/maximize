#if canImport(CoreGraphics)
import CoreGraphics
#endif
import Foundation

/// macOS's own menu bar icons that there is something to say about.
public enum BarIcon: String, CaseIterable, Sendable {
    case battery, clock, sound, wifi, nowPlaying

    /// - Parameter identifier: what Accessibility gives, such as "com.apple.menuextra.clock".
    public init?(identifier: String) {
        guard identifier.hasPrefix("com.apple.") else { return nil }
        let name = identifier.lowercased().replacingOccurrences(of: "-", with: "")
        if name.contains("nowplaying") { self = .nowPlaying }
        else if name.contains("battery") { self = .battery }
        else if name.contains("clock") { self = .clock }
        else if name.contains("wifi") || name.contains("airport") { self = .wifi }
        else if name.contains("sound") || name.contains("volume") { self = .sound }
        else { return nil }
    }
}

public enum Signal: Sendable, Equatable {
    case strong, good, weak
    /// From a received strength in dBm, which is negative; closer to zero is stronger.
    public init(dBm: Int) { self = dBm >= -60 ? .strong : dBm >= -72 ? .good : .weak }
}

/// One app's icon in the menu bar.
public struct BarItem: Equatable, Sendable {
    public var pid: Int32
    public var frame: CGRect
    public var isSystem: Bool
    public init(pid: Int32, frame: CGRect, isSystem: Bool) { self.pid = pid; self.frame = frame; self.isSystem = isSystem }
}

public enum BarOrder {
    /// How far from the right end of the bar the divider belongs, so that every app's icon is on
    /// its left and as few as possible of macOS's own are.
    public static func divider(_ items: [BarItem], barEnd: CGFloat) -> CGFloat {
        // From the right, macOS's icons come first. The first app's icon ends them.
        let sorted = items.sorted { $0.frame.maxX > $1.frame.maxX }
        var x = barEnd
        for item in sorted {
            guard item.isSystem else { break }
            x = item.frame.minX
        }
        return barEnd - x
    }

    /// Icons the divider pushes out of the bar.
    public static func hidden(_ items: [BarItem], dividerX: CGFloat) -> [BarItem] { items.filter { !$0.isSystem && $0.frame.midX < dividerX } }
}
