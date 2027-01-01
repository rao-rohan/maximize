import Foundation

/// A short log at ~/Library/Logs/LiquidSnap.log, for finding out what went wrong.
enum Log {
    private static let prints = ProcessInfo.processInfo.environment["LIQUIDSNAP_LOG"] != nil
    private static let started = ProcessInfo.processInfo.systemUptime
    private static let queue = DispatchQueue(label: "log", qos: .utility)
    /// The test driver isn't the app.
    private static let file: FileHandle? = {
        guard !CommandLine.arguments.contains(where: { $0.hasPrefix("--drive") }) else { return nil }
        let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/LiquidSnap.log")
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int
        if (size ?? .max) > 200_000 { FileManager.default.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600]) }
        let handle = try? FileHandle(forWritingTo: url)
        _ = try? handle?.seekToEnd()
        return handle
    }()

    /// Timings and state only. Never window titles, file names or content.
    static func note(_ message: @autoclosure () -> String) {
        let line = message(), now = Date()
        if prints { print(String(format: "[LiquidSnap] %7.2f  %@", ProcessInfo.processInfo.systemUptime - started, line)); fflush(stdout) }
        queue.async { try? file?.write(contentsOf: Data("\(now.ISO8601Format()) \(line)\n".utf8)) }
    }
}
