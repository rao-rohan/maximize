// Draws the app's icon, in every size macOS wants: two drops about to become one.
// Usage: swift make-icon.swift <folder.iconset>
import AppKit

let folder = URL(fileURLWithPath: CommandLine.arguments[1])
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

/// Drawn on a 1024 point canvas, on the 824 point tile macOS icons use.
func draw() {
    let tile = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 185, yRadius: 185)
    NSGradient(starting: NSColor(srgbRed: 0.10, green: 0.16, blue: 0.42, alpha: 1), ending: NSColor(srgbRed: 0.22, green: 0.62, blue: 0.86, alpha: 1))!.draw(in: tile, angle: 60)

    // Two circles and the neck between them, as one shape.
    let left = NSPoint(x: 385, y: 512), right = NSPoint(x: 665, y: 512), radius: CGFloat = 138
    let shape = NSBezierPath()
    shape.appendArc(withCenter: left, radius: radius, startAngle: 50, endAngle: 310)
    let low = shape.currentPoint
    shape.curve(to: NSPoint(x: right.x - (low.x - left.x), y: low.y), controlPoint1: NSPoint(x: 505, y: 447), controlPoint2: NSPoint(x: 545, y: 447))
    shape.appendArc(withCenter: right, radius: radius, startAngle: 230, endAngle: 130)
    let high = shape.currentPoint
    shape.curve(to: NSPoint(x: left.x + (right.x - high.x), y: high.y), controlPoint1: NSPoint(x: 545, y: 577), controlPoint2: NSPoint(x: 505, y: 577))
    shape.close()
    NSGradient(starting: NSColor(white: 1, alpha: 0.62), ending: NSColor(white: 1, alpha: 0.95))!.draw(in: shape, angle: 90)
}

for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let side = points * scale
        let image = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8, samplesPerPixel: 4,
                                     hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: image)
        NSGraphicsContext.current!.cgContext.scaleBy(x: CGFloat(side) / 1024, y: CGFloat(side) / 1024)
        draw()
        let name = "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"
        try image.representation(using: .png, properties: [:])!.write(to: folder.appendingPathComponent(name))
    }
}
