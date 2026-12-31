#if canImport(CoreGraphics)
import CoreGraphics
#endif
import Foundation

/// A damped spring solved exactly, so its motion doesn't depend on the frame rate.
public struct Spring: Sendable {
    public var value: Double
    public var velocity: Double = 0
    public var target: Double
    public let response: Double
    public let damping: Double

    /// - Parameters:
    ///   - response: period in seconds of the undamped oscillation.
    ///   - damping: damping ratio; below 1 overshoots. Values above 1 are treated as 1.
    public init(value: Double, target: Double, response: Double, damping: Double) {
        self.value = value; self.target = target
        self.response = max(0.01, response); self.damping = min(1, max(0.05, damping))
    }

    public mutating func advance(by dt: Double) {
        guard dt > 0 else { return }
        let w = 2 * Double.pi / response
        let x0 = value - target, v0 = velocity
        let decay = exp(-damping * w * dt)
        if damping < 1 {
            let wd = w * (1 - damping * damping).squareRoot()
            let b = (v0 + damping * w * x0) / wd
            let c = cos(wd * dt), s = sin(wd * dt)
            value = target + decay * (x0 * c + b * s)
            velocity = decay * ((b * wd - damping * w * x0) * c - (x0 * wd + damping * w * b) * s)
        } else {
            let b = v0 + w * x0
            value = target + decay * (x0 + b * dt)
            velocity = decay * (b - w * (x0 + b * dt))
        }
    }

    public var isSettled: Bool { abs(value - target) < 0.25 && abs(velocity) < 5 }
}

/// Four springs that move a rectangle. Retargeting keeps the current velocity.
public struct RectSpring: Sendable {
    private var x, y, w, h: Spring

    public init(from a: CGRect, to b: CGRect, response: Double, damping: Double) {
        func spring(_ from: CGFloat, _ to: CGFloat) -> Spring {
            Spring(value: Double(from), target: Double(to), response: response, damping: damping)
        }
        x = spring(a.minX, b.minX); y = spring(a.minY, b.minY)
        w = spring(a.width, b.width); h = spring(a.height, b.height)
    }

    public mutating func retarget(_ r: CGRect) {
        x.target = Double(r.minX); y.target = Double(r.minY)
        w.target = Double(r.width); h.target = Double(r.height)
    }

    public mutating func advance(by dt: Double) {
        x.advance(by: dt); y.advance(by: dt); w.advance(by: dt); h.advance(by: dt)
    }

    public var rect: CGRect {
        CGRect(x: x.value, y: y.value, width: max(1, w.value), height: max(1, h.value))
    }
    public var target: CGRect {
        CGRect(x: x.target, y: y.target, width: w.target, height: h.target)
    }
    public var isSettled: Bool { x.isSettled && y.isSettled && w.isSettled && h.isSettled }
}
