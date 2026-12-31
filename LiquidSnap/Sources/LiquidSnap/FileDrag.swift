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
        // The app empties the board first and fills it a moment later.
        guard board.types?.isEmpty == false else { return false }
        count = board.changeCount
        let read = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        files = read.map { (($0 as NSURL).filePathURL ?? $0).standardizedFileURL }
        Log.note("drag began, \(files.count) files, types \((board.types ?? []).prefix(4).map(\.rawValue))")
        return !files.isEmpty
    }

    func end() { files = [] }
}
