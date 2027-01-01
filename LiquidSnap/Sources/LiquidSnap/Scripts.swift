import AppKit
import SnapCore

/// Runs Apple's own command-line tools, without a shell.
enum Tool {
    static func run(_ path: String, _ arguments: [String], in folder: URL? = nil) async throws -> String {
        let process = Process(), out = Pipe()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.currentDirectoryURL = folder
        process.standardOutput = out
        process.standardError = FileHandle.nullDevice
        let running = process
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<String, any Error>) in
                DispatchQueue.global(qos: .userInitiated).async {
                    do { try running.run() } catch { c.resume(throwing: error); return }
                    let data = out.fileHandleForReading.readDataToEndOfFile()
                    running.waitUntilExit()
                    if running.terminationStatus == 0 { c.resume(returning: String(decoding: data, as: UTF8.self)) } else { c.resume(throwing: EditError.failed) }
                }
            }
        } onCancel: { if running.isRunning { running.terminate() } }
    }
}

enum Archives {
    static func zip(_ files: [URL]) async throws -> URL {
        let folder = files[0].deletingLastPathComponent()
        let to = files.count == 1 ? EditOutput.url(for: files[0], "", ext: "zip") : FileWork.free(String(localized: "Archive") + ".zip", in: folder)
        do {
            if files.count == 1 { _ = try await Tool.run("/usr/bin/ditto", ["-c", "-k", "--sequesterRsrc"] + (files[0].hasDirectoryPath || FinderItem.isFolder(files[0]) || (try? files[0].resourceValues(forKeys: [.isPackageKey]))?.isPackage == true ? ["--keepParent"] : []) + [files[0].path, to.path]) }
            else { _ = try await Tool.run("/usr/bin/zip", ["-qry", to.path] + files.map { "./" + $0.lastPathComponent }, in: folder) }
        } catch { try? FileManager.default.removeItem(at: to); throw error }
        return to
    }

    static func expand(_ file: URL) async throws -> URL {
        let fm = FileManager.default, parent = file.deletingLastPathComponent()
        let folder = FileWork.free(file.deletingPathExtension().lastPathComponent, in: parent)
        do { _ = try await Tool.run("/usr/bin/ditto", ["-x", "-k", file.path, folder.path]) }
        catch { try? fm.removeItem(at: folder); throw error }
        // A folder that holds one thing is only in the way.
        let inside = ((try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []).filter { $0.lastPathComponent != "__MACOSX" }
        guard inside.count == 1 else { return folder }
        // The two can have the same name, so the thing waits beside its folder for a moment.
        let aside = FileWork.free(UUID().uuidString, in: parent)
        try fm.moveItem(at: inside[0], to: aside)
        try fm.removeItem(at: folder)
        let to = FileWork.free(inside[0].lastPathComponent, in: parent)
        try fm.moveItem(at: aside, to: to)
        return to
    }
}

/// Asks other apps, through the scripting they offer. macOS asks the user the first time.
enum Scripts {
    private static let writers = ["pages": ("Pages", "com.apple.iWork.Pages"), "numbers": ("Numbers", "com.apple.iWork.Numbers"), "key": ("Keynote", "com.apple.iWork.Keynote")]

    static func writer(for file: URL) -> String? {
        guard let (name, id) = writers[file.pathExtension.lowercased()], NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) != nil else { return nil }
        return name
    }

    static func pdf(of file: URL) async throws -> URL {
        guard let app = writer(for: file) else { throw EditError.unsupported }
        let to = EditOutput.url(for: file, "", ext: "pdf")
        let script = """
        on run argv
          set wasOpen to application "\(app)" is running
          tell application "\(app)"
            set d to open (POSIX file (item 1 of argv) as alias)
            export d to (POSIX file (item 2 of argv)) as PDF
            close d saving no
            if not wasOpen then quit
          end tell
        end run
        """
        _ = try await Tool.run("/usr/bin/osascript", ["-e", script, file.path, to.path])
        guard FileManager.default.fileExists(atPath: to.path) else { throw EditError.failed }
        return to
    }

    struct Song: Equatable, Sendable { var app: String; var title: String; var artist: String; var left: Double; var isPlaying: Bool }

    /// The song in Music or Spotify, only if one of them is already open.
    static func song() async -> Song? {
        for (app, id) in [("Music", "com.apple.Music"), ("Spotify", "com.spotify.client")] {
            guard !NSRunningApplication.runningApplications(withBundleIdentifier: id).isEmpty else { continue }
            let script = """
            tell application id "\(id)"
              if player state is stopped then return ""
              set t to current track
              return (name of t) & linefeed & (artist of t) & linefeed & (duration of t) & linefeed & player position & linefeed & (player state is playing)
            end tell
            """
            guard let out = try? await Tool.run("/usr/bin/osascript", ["-e", script]) else { Log.note("\(app) didn't say what is playing"); continue }
            let lines = out.components(separatedBy: "\n")
            guard lines.count >= 5 else { Log.note("\(app) has stopped"); continue }
            func number(_ s: String) -> Double { Double(s.replacingOccurrences(of: ",", with: ".")) ?? 0 }
            let length = number(lines[2]) / (app == "Spotify" ? 1000 : 1) // Spotify counts in milliseconds.
            return Song(app: id, title: lines[0], artist: lines[1], left: max(0, length - number(lines[3])), isPlaying: lines[4] == "true")
        }
        return nil
    }
    /// Returns once the player says it has changed, or after a moment if it doesn't.
    static func set(_ song: Song, playing: Bool) async {
        guard (try? await Tool.run("/usr/bin/osascript", ["-e", "tell application id \"\(song.app)\" to \(playing ? "play" : "pause")"])) != nil else { return }
        for _ in 0..<12 {
            guard let now = await Self.song(), now.app == song.app, now.isPlaying != playing else { return }
            try? await Task.sleep(for: .milliseconds(200))
        }
    }
}
