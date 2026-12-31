import Foundation

public enum CornerRadius {
    /// The radius of a rounded corner, from how much of a square around it is transparent.
    /// A circular corner of radius r leaves r²(1 − π/4) uncovered. Using the area rather than an
    /// edge position gives a fraction of a pixel even at 1x.
    /// - Parameters:
    ///   - alpha: opacity of each pixel in the square, 0...255.
    ///   - scale: pixels per point.
    /// - Returns: the radius in points.
    public static func measured(alpha: [UInt8], scale: Double) -> Double {
        let clear = alpha.reduce(0.0) { $0 + Double(255 - $1) / 255 }
        return (clear / (1 - Double.pi / 4)).squareRoot() / max(scale, 0.01)
    }
}
