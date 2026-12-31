import Foundation

/// Remembers where files went, so the next one of the same kind is offered that place first.
public struct Destinations: Codable, Equatable, Sendable {
    public struct Entry: Codable, Equatable, Sendable {
        public var words: Set<String>
        public var ext: String
        public var folder: String
        public var date: Date
    }
    public private(set) var entries: [Entry] = []
    public init() {}

    /// Words that say what a file is: letters only, so dates and counters don't matter.
    static func words(_ name: String) -> Set<String> {
        let stem = (name as NSString).deletingPathExtension.lowercased()
        return Set(stem.split { !$0.isLetter }.map(String.init).filter { $0.count >= 4 })
    }

    public mutating func record(_ name: String, to folder: String, at date: Date) {
        let e = Entry(words: Self.words(name), ext: (name as NSString).pathExtension.lowercased(), folder: folder, date: date)
        entries.removeAll { $0.folder == folder && $0.ext == e.ext && $0.words == e.words }
        entries.insert(e, at: 0)
        entries = Array(entries.prefix(300))
    }

    /// The best place for a file somewhere inside `root`: one with a word in common, then the same type.
    public func best(for name: String, inside root: String) -> String? {
        let words = Self.words(name), ext = (name as NSString).pathExtension.lowercased()
        let prefix = root.hasSuffix("/") ? root : root + "/"
        func score(_ e: Entry) -> Int { (words.isDisjoint(with: e.words) ? 0 : 2) + (e.ext == ext ? 1 : 0) }
        return entries.filter { $0.folder.hasPrefix(prefix) && score($0) > 0 }.max { (score($0), $0.date) < (score($1), $1.date) }?.folder
    }

    /// The folder directly inside `root` that leads to `path`.
    public static func step(from root: String, towards path: String) -> String? {
        let prefix = root.hasSuffix("/") ? root : root + "/"
        guard path.hasPrefix(prefix), let first = path.dropFirst(prefix.count).split(separator: "/").first else { return nil }
        return prefix + first
    }

    /// Folders used lately, newest first.
    public func recent(inside root: String, limit: Int) -> [String] {
        let prefix = root.hasSuffix("/") ? root : root + "/"
        var seen: [String] = []
        for e in entries.sorted(by: { $0.date > $1.date }) where e.folder.hasPrefix(prefix) && !seen.contains(e.folder) { seen.append(e.folder) }
        return Array(seen.prefix(limit))
    }
}

public enum FolderRank {
    /// Orders names for a query: starts with it, then a word starts with it, then contains it.
    /// Shallower paths win ties. Names that don't match are dropped.
    public static func order(_ paths: [String], query: String) -> [String] {
        func fold(_ s: String) -> String { s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil) }
        let q = fold(query)
        let scored = paths.compactMap { path -> (path: String, score: Int, depth: Int)? in
            let name = fold((path as NSString).lastPathComponent)
            let score: Int
            if name.hasPrefix(q) { score = 0 }
            else if name.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).contains(where: { $0.hasPrefix(q) }) { score = 1 }
            else if TextMatch.matches(query, name) { score = 2 }
            else { return nil }
            return (path, score, path.split(separator: "/").count)
        }
        return scored.sorted { ($0.score, $0.depth, $0.path) < ($1.score, $1.depth, $1.path) }.map(\.path)
    }
}
