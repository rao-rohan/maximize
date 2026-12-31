import Foundation

enum Log {
    private static let isOn = ProcessInfo.processInfo.environment["LIQUIDSNAP_LOG"] != nil
    /// Timings and state only. Never window titles, file names or content.
    static func note(_ message: @autoclosure () -> String) {
        guard isOn else { return }
        print("[LiquidSnap] \(message())"); fflush(stdout)
    }
}
