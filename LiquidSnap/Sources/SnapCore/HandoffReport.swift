import Foundation

/// One spike run. Holds app names and numbers only: no window titles, no images.
public struct HandoffReport: Sendable {
    public var app: String
    public var mode: String
    public var original: CGRect
    public var requested: CGRect
    public var actual: CGRect?
    /// Read again after the run; differs from `actual` when an app resizes asynchronously.
    public var settled: CGRect?
    public var enumerateMS: Double?
    public var windowCaptureMS: Double?
    public var backgroundCaptureMS: Double?
    public var resizeMS: Double?
    public var recaptureMS: Double?
    public var frames = 0
    public var lateFrames = 0
    public var notes: [String] = []

    public init(app: String, mode: String, original: CGRect, requested: CGRect) {
        self.app = app; self.mode = mode; self.original = original; self.requested = requested
    }

    public static let header = """
    | App | Mode | List ms | Window capture ms | Background capture ms | AX resize ms | Recapture ms | Original | Requested | Read back | Settled | Late/total ticks | Notes |
    |---|---|---|---|---|---|---|---|---|---|---|---|---|
    """

    public var row: String {
        let cells = [
            app, mode, Self.ms(enumerateMS), Self.ms(windowCaptureMS), Self.ms(backgroundCaptureMS),
            Self.ms(resizeMS), Self.ms(recaptureMS), Self.rect(original), Self.rect(requested),
            Self.rect(actual), Self.rect(settled), "\(lateFrames)/\(frames)",
            notes.isEmpty ? "-" : notes.joined(separator: "; "),
        ].map { $0.replacingOccurrences(of: "|", with: "/").replacingOccurrences(of: "\n", with: " ") }
        return "| " + cells.joined(separator: " | ") + " |"
    }

    static func ms(_ v: Double?) -> String { v.map { String(format: "%.1f", $0) } ?? "-" }
    static func rect(_ r: CGRect?) -> String {
        r.map { String(format: "%.0f,%.0f %.0fx%.0f",
                       Double($0.minX), Double($0.minY), Double($0.width), Double($0.height)) } ?? "-"
    }
}
