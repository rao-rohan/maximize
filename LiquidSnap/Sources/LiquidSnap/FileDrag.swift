import AppKit

/// Notices when another app starts dragging files, and which ones.
@MainActor
final class FileDrag {
    private let board = NSPasteboard(name: .drag)
    private var count = NSPasteboard(name: .drag).changeCount
    /// What is in the user's hand. Empty when it isn't files.
    private(set) var files: [URL] = []

    func press() {
        count = board.changeCount
        files = []
    }

    /// Returns true when a drag of files has just begun.
    func moved() -> Bool {
        guard files.isEmpty, board.changeCount != count else { return false }
        // The app empties the board first and fills it a moment later, more than once on a slow Mac.
        // Until what was announced can also be read, the next move asks again.
        let now = board.changeCount
        guard let types = board.types, !types.isEmpty else { return false }
        let read = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        guard board.changeCount == now, !read.isEmpty || !types.contains(.fileURL) else { return false }
        count = now
        files = read.map { (($0 as NSURL).filePathURL ?? $0).standardizedFileURL }
        Log.note("drag began, \(files.count) files, types \(types.prefix(4).map(\.rawValue))")
        return !files.isEmpty
    }

    func end() { files = [] }
}
