import Foundation

/// Finds windows again by title in an app's Window menu. The two can differ for a while: Terminal
/// puts a window's size in its title, and its menu still has the one from before full screen.
public enum WindowTitles {
    /// For each window, its place in the menu. Nil for a helper window, which no menu lists.
    public static func places(of windows: [String], in menu: [String]) -> [Int?] {
        var result = [Int?](repeating: nil, count: windows.count), free = Set(menu.indices)
        func take(_ window: Int, _ item: Int) { result[window] = item; free.remove(item) }
        for (i, title) in windows.enumerated() { if let j = free.sorted().first(where: { menu[$0] == title }) { take(i, j) } }
        // Then the closest, as long as most of the title is the same from the start.
        for (i, title) in windows.enumerated() where result[i] == nil {
            var best: (item: Int, same: Int)?
            for item in free.sorted() {
                let same = title.commonPrefix(with: menu[item]).count, longer = max(title.count, menu[item].count)
                if same >= 4, same * 2 > longer, same > best?.same ?? 0 { best = (item, same) }
            }
            if let best { take(i, best.item) }
        }
        return result
    }
}
