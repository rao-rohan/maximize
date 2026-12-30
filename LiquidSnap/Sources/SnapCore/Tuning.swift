import Foundation

/// Every number the tuning panel can change.
public struct Tuning: Equatable, Sendable {
    public var bridgeDistance = 110.0
    public var blendStrength = 22.0
    public var rimWidth = 6.0
    public var glow = 0.5
    public var cornerRadius = 12.0
    public var gap = 10.0
    public var springResponse = 0.30
    public var springDamping = 0.80
    public var crossfade = 0.12

    public init() {}

    public var swiftDefaults: String {
        func f(_ v: Double) -> String { String(format: "%.2f", v) }
        return """
        public var bridgeDistance = \(f(bridgeDistance))
        public var blendStrength = \(f(blendStrength))
        public var rimWidth = \(f(rimWidth))
        public var glow = \(f(glow))
        public var cornerRadius = \(f(cornerRadius))
        public var gap = \(f(gap))
        public var springResponse = \(f(springResponse))
        public var springDamping = \(f(springDamping))
        public var crossfade = \(f(crossfade))
        """
    }
}
