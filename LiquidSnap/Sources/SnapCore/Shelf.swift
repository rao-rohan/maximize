import Foundation

/// Order, grouping and tidying for what landed at the edge of the screen.
public enum Shelf {
    public struct Item: Equatable, Sendable {
        public let url: URL
        public let date: Date
        public init(url: URL, date: Date) { self.url = url; self.date = date }
        public var name: String { url.lastPathComponent }
    }
    public enum Heading: Hashable, Sendable { case kept, today, yesterday, day(Date) }

    /// Newest first, by day, with kept items on top.
    /// - Parameter words: text found in each picture, by file name.
    public static func sections(_ items: [Item], kept: Set<String>, words: [String: String] = [:], query: String = "",
                                now: Date, calendar: Calendar = .current) -> [(heading: Heading, items: [Item])] {
        let found = items.filter { query.isEmpty || TextMatch.matches(query, $0.name + " " + (words[$0.name] ?? "")) }
            .sorted { ($0.date, $0.name) > ($1.date, $1.name) }
        var result: [(heading: Heading, items: [Item])] = []
        for item in found {
            let heading: Heading
            if kept.contains(item.name) { heading = .kept }
            else {
                let day = calendar.startOfDay(for: item.date), today = calendar.startOfDay(for: now)
                switch calendar.dateComponents([.day], from: day, to: today).day ?? 0 {
                case ...0: heading = .today
                case 1: heading = .yesterday
                default: heading = .day(day)
                }
            }
            if let i = result.firstIndex(where: { $0.heading == heading }) { result[i].items.append(item) } else { result.append((heading, [item])) }
        }
        if let i = result.firstIndex(where: { $0.heading == .kept }) { result.insert(result.remove(at: i), at: 0) }
        return result
    }

    /// What is old enough to go to the Trash. Never something kept, and nothing when `days` is 0.
    public static func expired(_ items: [Item], kept: Set<String>, days: Int, now: Date) -> [Item] {
        guard days > 0 else { return [] }
        return items.filter { !kept.contains($0.name) && now.timeIntervalSince($0.date) > Double(days) * 86400 }
    }
}

public enum FileNames {
    /// `name`, or "name 2", "name 3"… if that is taken. The extension stays.
    public static func free(_ name: String, taken: (String) -> Bool) -> String {
        guard taken(name) else { return name }
        let ns = name as NSString, ext = ns.pathExtension, stem = ns.deletingPathExtension
        for n in 2... {
            let next = ext.isEmpty ? "\(stem) \(n)" : "\(stem) \(n).\(ext)"
            if !taken(next) { return next }
        }
        return name
    }
}
