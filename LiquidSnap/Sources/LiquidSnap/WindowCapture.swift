import CoreGraphics
import Foundation
import os
import ScreenCaptureKit
import SnapCore

enum CaptureError: Error { case timedOut, windowNotFound, displayNotFound, noResult }

/// Captures stay in memory only. Nothing here writes to disk.
enum WindowCapture {
    static let timeout = 1.0
    /// When the oldest request without an answer was made.
    private static let unanswered = OSAllocatedUnfairLock<TimeInterval?>(initialState: nil)

    /// Includes windows that are off screen, because this app's overlay may be about to appear and
    /// has to be excluded from backgrounds.
    static func shareableContent() async throws -> SCShareableContent {
        // An answer that takes long is the person's: macOS 15 and later ask again now and then.
        // Another request would put a second question on top of the first.
        let now = ProcessInfo.processInfo.systemUptime
        let isWaiting = unanswered.withLock { since in
            if let old = since, now - old < 60 { return now - old > timeout }
            since = now
            return false
        }
        guard !isWaiting else { throw CaptureError.timedOut }
        return try await withDeadline { finish in
            SCShareableContent.getExcludingDesktopWindows(false, onScreenWindowsOnly: false) { content, error in
                unanswered.withLock { $0 = nil }
                finish(result(content, error))
            }
        }
    }

    /// The window alone, even if covered, with transparent corners and no shadow.
    static func window(_ id: CGWindowID, in content: SCShareableContent) async throws -> CGImage {
        guard let window = content.windows.first(where: { $0.windowID == id }) else { throw CaptureError.windowNotFound }
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let config = configuration(size: filter.contentRect.size, scale: CGFloat(filter.pointPixelScale))
        config.ignoreShadowsSingleWindow = true
        return try await image(filter, config)
    }

    /// A small picture of a window, for a card.
    static func thumbnail(_ id: CGWindowID, fitting size: CGSize, scale: CGFloat, in content: SCShareableContent) async throws -> CGImage {
        guard let window = content.windows.first(where: { $0.windowID == id }) else { throw CaptureError.windowNotFound }
        let filter = SCContentFilter(desktopIndependentWindow: window), whole = filter.contentRect.size
        guard whole.width > 1, whole.height > 1 else { throw CaptureError.noResult }
        let k = min(1, max(size.width / whole.width, size.height / whole.height))
        let config = configuration(size: CGSize(width: whole.width * k, height: whole.height * k), scale: scale)
        config.ignoreShadowsSingleWindow = true
        // Nothing waits for these, and macOS 15 is slow with minimized windows.
        return try await image(filter, config, within: 8)
    }

    /// The most common colour in the lower half of a window: its page or background.
    static func commonColor(in image: CGImage) -> CGColor? {
        let n = 24
        var pixels = [UInt32](repeating: 0, count: n * n)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4,
                                          space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.interpolationQuality = .none
            context.draw(image, in: CGRect(x: 0, y: 0, width: n, height: n * 2)) // The top half falls outside.
            return true
        }
        guard drawn, let pixel = Dictionary(grouping: pixels, by: { $0 }).max(by: { $0.value.count < $1.value.count })?.key else { return nil }
        func part(_ shift: UInt32) -> CGFloat { CGFloat((pixel >> shift) & 0xFF) / 255 }
        return CGColor(srgbRed: part(0), green: part(8), blue: part(16), alpha: part(24))
    }

    /// The corner radius in points, read from the transparent corner of a window's capture.
    /// There is no public API for it, and it differs between windows on macOS 26.
    static func cornerRadius(of image: CGImage, width: CGFloat) -> CGFloat? {
        let scale = CGFloat(image.width) / max(1, width), side = Int(40 * scale)
        guard side > 0, let corner = image.cropping(to: CGRect(x: 0, y: 0, width: side, height: side)) else { return nil }
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                                          space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(corner, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        guard drawn else { return nil }
        let alpha = stride(from: 3, to: pixels.count, by: 4).map { pixels[$0] }
        let radius = CGFloat(CornerRadius.measured(alpha: alpha, scale: Double(scale)))
        return radius <= 36 ? radius : nil // More than that isn't a corner.
    }

    /// Everything in `rect` (top-left global points, within the display) except some windows and
    /// this app's own overlay, whose rim would otherwise be frozen into the picture.
    static func background(
        _ rect: CGRect, without ids: Set<CGWindowID>, display displayID: CGDirectDisplayID, in content: SCShareableContent
    ) async throws -> CGImage {
        guard let display = content.displays.first(where: { $0.displayID == displayID }) else { throw CaptureError.displayNotFound }
        let me = ProcessInfo.processInfo.processIdentifier
        let filter = SCContentFilter(display: display, excludingWindows: content.windows.filter {
            ids.contains($0.windowID) || $0.owningApplication?.processID == me
        })
        let config = configuration(size: rect.size, scale: CGFloat(filter.pointPixelScale))
        let origin = CGDisplayBounds(displayID).origin
        config.sourceRect = rect.offsetBy(dx: -origin.x, dy: -origin.y)
        return try await image(filter, config)
    }

    /// The desktop picture alone, small on purpose: scaling it up gives the rim its soft look.
    static func wallpaper(display displayID: CGDirectDisplayID) async throws -> CGImage {
        let content = try await shareableContent()
        guard let display = content.displays.first(where: { $0.displayID == displayID }) else { throw CaptureError.displayNotFound }
        let filter = SCContentFilter(display: display, excludingWindows: content.windows.filter { $0.windowLayer >= 0 })
        return try await image(filter, configuration(size: CGDisplayBounds(displayID).size, scale: 0.125))
    }

    private static func configuration(size: CGSize, scale: CGFloat) -> SCStreamConfiguration {
        let config = SCStreamConfiguration()
        let pixels = ScreenSpace.pixelSize(size, scale: scale)
        config.width = pixels.width
        config.height = pixels.height
        config.showsCursor = false // The real cursor is drawn above the overlay.
        config.captureResolution = .best
        return config
    }

    private static func image(_ filter: SCContentFilter, _ config: SCStreamConfiguration, within limit: TimeInterval = timeout) async throws -> CGImage {
        try await withDeadline(limit) { finish in
            SCScreenshotManager.captureImage(contentFilter: filter, configuration: config) { image, error in
                finish(result(image, error))
            }
        }
    }

    private static func result<T>(_ value: T?, _ error: (any Error)?) -> Result<T, any Error> {
        if let value { return .success(value) }
        return .failure(error ?? CaptureError.noResult)
    }

    /// Returns at the deadline even if the system never calls back; a late result is dropped.
    private static func withDeadline<T>(
        _ limit: TimeInterval = timeout,
        _ start: (@escaping (Result<T, any Error>) -> Void) -> Void
    ) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            let once = Once()
            let finish: (Result<T, any Error>) -> Void = { result in
                if once.claim() { continuation.resume(with: result) }
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + limit) { finish(.failure(CaptureError.timedOut)) }
            start(finish)
        }
    }
}

private final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var claimed = false
    func claim() -> Bool {
        lock.lock(); defer { lock.unlock() }
        if claimed { return false }
        claimed = true
        return true
    }
}
