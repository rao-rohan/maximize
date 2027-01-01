#if canImport(CoreGraphics)
import CoreGraphics
#endif
import Foundation

/// Joined windows, as columns that each hold a stack. Main + stack is `[[main], [top, bottom]]`.
public struct SnapGroup: Equatable, Sendable {
    public struct Cell: Equatable, Sendable {
        public let key: WindowKey
        public var weight: CGFloat
        public init(key: WindowKey, weight: CGFloat) { self.key = key; self.weight = weight }
    }
    public struct Column: Equatable, Sendable {
        public var cells: [Cell]
        public var weight: CGFloat
        public init(cells: [Cell], weight: CGFloat) { self.cells = cells; self.weight = weight }
    }
    public enum Divider: Hashable, Sendable {
        /// Between column `index` and the next.
        case column(Int)
        /// Between row `row` and the next, in column `column`.
        case row(column: Int, row: Int)
    }

    public private(set) var columns: [Column]
    public var rect: CGRect
    public let gap: CGFloat
    static let minimumSide: CGFloat = 160

    public init(key: WindowKey, frame: CGRect, gap: CGFloat) {
        columns = [Column(cells: [Cell(key: key, weight: 1)], weight: 1)]
        rect = frame
        self.gap = gap
    }

    /// Windows already placed, such as from a saved frame. Empty columns are dropped.
    public init?(columns: [Column], rect: CGRect, gap: CGFloat) {
        let filled = columns.filter { !$0.cells.isEmpty }
        guard !filled.isEmpty else { return nil }
        self.columns = filled; self.rect = rect; self.gap = gap
    }

    public var keys: [WindowKey] { columns.flatMap { $0.cells.map(\.key) } }
    public func contains(_ key: WindowKey) -> Bool { keys.contains(key) }

    private func position(of key: WindowKey) -> (column: Int, row: Int)? {
        for (c, column) in columns.enumerated() {
            if let r = column.cells.firstIndex(where: { $0.key == key }) { return (c, r) }
        }
        return nil
    }

    /// Side joins only happen at the group's outer edges; stacking is allowed above and below any column.
    public func openEdges(of key: WindowKey) -> [SnapEdge] {
        guard let p = position(of: key) else { return [] }
        var edges: [SnapEdge] = []
        if p.column == 0 { edges.append(.left) }
        if p.column == columns.count - 1 { edges.append(.right) }
        if p.row == 0 { edges.append(.top) }
        if p.row == columns[p.column].cells.count - 1 { edges.append(.bottom) }
        return edges
    }

    /// Adds a window. Returns nil if there is no room for it within `visible`.
    public func adding(_ key: WindowKey, size: CGSize, to target: WindowKey, edge: SnapEdge, visible: CGRect) -> SnapGroup? {
        guard !contains(key), let p = position(of: target) else { return nil }
        var g = self
        switch edge {
        case .left, .right:
            var widths = columnWidths
            var room = edge == .right ? visible.maxX - rect.maxX - gap : rect.minX - visible.minX - gap
            if room < min(size.width, Self.minimumSide) {
                // Slide the whole group over to make room instead of refusing.
                room = visible.width - rect.width - gap
            }
            let width = min(size.width, room)
            guard width >= min(size.width, Self.minimumSide) else { return nil }
            let column = Column(cells: [Cell(key: key, weight: 1)], weight: width)
            if edge == .right { g.columns.append(column); widths.append(width) }
            else { g.columns.insert(column, at: 0); widths.insert(width, at: 0); g.rect.origin.x -= width + gap }
            g.rect.size.width += width + gap
            g.setColumnWidths(widths)
        case .top, .bottom:
            var heights = rowHeights(p.column)
            let row = edge == .top ? 0 : heights.count
            if columns.count == 1 {
                // Nothing to line up with, so the group grows.
                let room = edge == .bottom ? visible.maxY - rect.maxY - gap : rect.minY - visible.minY - gap
                let height = min(size.height, room)
                if height >= min(size.height, Self.minimumSide) {
                    g.columns[0].cells.insert(Cell(key: key, weight: height), at: row)
                    g.rect.size.height += height + gap
                    if edge == .top { g.rect.origin.y -= height + gap }
                    heights.insert(height, at: row)
                    g.setRowHeights(heights, column: 0)
                    break
                }
            }
            // The column shares its height, so the stack stays level with its neighbours.
            let available = rect.height - gap * CGFloat(heights.count)
            guard available / CGFloat(heights.count + 1) >= Self.minimumSide / 2 else { return nil }
            let height = min(size.height, available / CGFloat(heights.count + 1))
            let scale = (available - height) / heights.reduce(0, +)
            g.columns[p.column].cells.insert(Cell(key: key, weight: height), at: row)
            heights = heights.map { $0 * scale }
            heights.insert(height, at: row)
            g.setRowHeights(heights, column: p.column)
        }
        g.rect.origin.x = max(visible.minX, min(g.rect.minX, visible.maxX - g.rect.width))
        g.rect.origin.y = max(visible.minY, min(g.rect.minY, visible.maxY - g.rect.height))
        return g
    }

    /// Removes a window. The rest keep their frames unless a stack closes up. Nil if fewer than two remain.
    public func removing(_ key: WindowKey) -> SnapGroup? {
        guard let p = position(of: key) else { return self }
        guard keys.count > 2 else { return nil }
        var g = self
        if columns[p.column].cells.count > 1 {
            g.columns[p.column].cells.remove(at: p.row)
        } else {
            var widths = columnWidths
            let removed = widths.remove(at: p.column)
            g.columns.remove(at: p.column)
            if p.column == 0 { g.rect.origin.x += removed + gap }
            g.rect.size.width -= removed + gap
            g.setColumnWidths(widths)
        }
        return g
    }

    public var frames: [WindowKey: CGRect] {
        var result: [WindowKey: CGRect] = [:]
        var x = rect.minX
        for (c, width) in columnWidths.enumerated() {
            var y = rect.minY
            for (cell, height) in zip(columns[c].cells, rowHeights(c)) {
                result[cell.key] = CGRect(x: x, y: y, width: width, height: height)
                y += height + gap
            }
            x += width + gap
        }
        return result
    }

    public var dividers: [Divider: CGRect] {
        var result: [Divider: CGRect] = [:]
        var x = rect.minX
        for (c, width) in columnWidths.enumerated() {
            var y = rect.minY
            let heights = rowHeights(c)
            for (r, height) in heights.enumerated() where r < heights.count - 1 {
                y += height
                result[.row(column: c, row: r)] = CGRect(x: x, y: y, width: width, height: gap)
                y += gap
            }
            x += width
            if c < columns.count - 1 {
                result[.column(c)] = CGRect(x: x, y: rect.minY, width: gap, height: rect.height)
                x += gap
            }
        }
        return result
    }

    /// Moves a divider by `delta` points, keeping both sides at a usable size.
    /// - Parameter minimums: smallest sizes the apps are known to accept.
    public func moving(_ divider: Divider, by delta: CGFloat, minimums: [WindowKey: CGSize] = [:]) -> SnapGroup {
        var g = self
        func shift(_ sizes: [CGFloat], at i: Int, low: CGFloat, high: CGFloat) -> [CGFloat] {
            var sizes = sizes
            let d = max(min(0, low - sizes[i]), min(max(0, sizes[i + 1] - high), delta))
            sizes[i] += d; sizes[i + 1] -= d
            return sizes
        }
        switch divider {
        case .column(let i):
            guard columns.indices.contains(i + 1) else { return self }
            func minimum(_ c: Int) -> CGFloat {
                columns[c].cells.map { max(Self.minimumSide, minimums[$0.key]?.width ?? 0) }.max() ?? Self.minimumSide
            }
            g.setColumnWidths(shift(columnWidths, at: i, low: minimum(i), high: minimum(i + 1)))
        case .row(let c, let r):
            guard columns.indices.contains(c), columns[c].cells.indices.contains(r + 1) else { return self }
            func minimum(_ r: Int) -> CGFloat { max(Self.minimumSide / 2, minimums[columns[c].cells[r].key]?.height ?? 0) }
            g.setRowHeights(shift(rowHeights(c), at: r, low: minimum(r), high: minimum(r + 1)), column: c)
        }
        return g
    }

    /// Refits the group around sizes the apps really accepted: one pass, no retry.
    public func fitting(minimums: [WindowKey: CGSize], visible: CGRect) -> SnapGroup {
        var g = self
        let widths = columns.enumerated().map { c, column in
            max(columnWidths[c], column.cells.map { minimums[$0.key]?.width ?? 0 }.max() ?? 0)
        }
        g.rect.size.width = widths.reduce(0, +) + gap * CGFloat(widths.count - 1)
        g.setColumnWidths(widths)
        var tallest = rect.height
        let heights = columns.indices.map { c -> [CGFloat] in
            let h = zip(columns[c].cells, rowHeights(c)).map { max($1, minimums[$0.key]?.height ?? 0) }
            tallest = max(tallest, h.reduce(0, +) + gap * CGFloat(h.count - 1))
            return h
        }
        g.rect.size.height = tallest
        for (c, h) in heights.enumerated() { g.setRowHeights(h, column: c) }
        g.rect.origin.x = max(visible.minX, min(g.rect.minX, visible.maxX - g.rect.width))
        g.rect.origin.y = max(visible.minY, min(g.rect.minY, visible.maxY - g.rect.height))
        return g
    }

    /// The whole group on one display, after it was let go across two or on a smaller one.
    public func brought(into visible: CGRect, minimums: [WindowKey: CGSize] = [:]) -> SnapGroup {
        var g = self
        g.rect.size = CGSize(width: min(rect.width, visible.width), height: min(rect.height, visible.height))
        return g.fitting(minimums: minimums, visible: visible)
    }

    /// Windows that share an edge, for drawing the liquid between them.
    public var neighbours: [(WindowKey, WindowKey)] {
        let frames = self.frames
        var pairs: [(WindowKey, WindowKey)] = []
        for (c, column) in columns.enumerated() {
            for (a, b) in zip(column.cells, column.cells.dropFirst()) { pairs.append((a.key, b.key)) }
            guard c + 1 < columns.count else { continue }
            for a in column.cells {
                for b in columns[c + 1].cells {
                    if let f = frames[a.key], let g = frames[b.key], min(f.maxY, g.maxY) - max(f.minY, g.minY) > 1 {
                        pairs.append((a.key, b.key))
                    }
                }
            }
        }
        return pairs
    }

    /// Follows a window the user resized directly: inner edges move dividers, outer ones the group.
    public func resized(_ key: WindowKey, to new: CGRect) -> SnapGroup {
        guard let p = position(of: key), let old = frames[key] else { return self }
        var g = self
        let left = new.minX - old.minX, right = new.maxX - old.maxX
        let top = new.minY - old.minY, bottom = new.maxY - old.maxY
        var widths = columnWidths
        if p.column == 0 { g.rect.origin.x += left; g.rect.size.width -= left; widths[0] -= left }
        if p.column == columns.count - 1 { g.rect.size.width += right; widths[p.column] += right }
        g.setColumnWidths(widths)
        if p.column > 0 { g = g.moving(.column(p.column - 1), by: left) }
        if p.column < columns.count - 1 { g = g.moving(.column(p.column), by: right) }
        if p.row == 0 { g.rect.origin.y += top; g.rect.size.height -= top }
        if p.row == columns[p.column].cells.count - 1 { g.rect.size.height += bottom }
        if p.row > 0 { g = g.moving(.row(column: p.column, row: p.row - 1), by: top) }
        if p.row < columns[p.column].cells.count - 1 { g = g.moving(.row(column: p.column, row: p.row), by: bottom) }
        return g
    }

    // MARK: Whole group

    /// Which outer sides are being dragged. A corner is two of them.
    public struct Sides: OptionSet, Hashable, Sendable {
        public let rawValue: Int
        public init(rawValue: Int) { self.rawValue = rawValue }
        public static let left = Sides(rawValue: 1), right = Sides(rawValue: 2), top = Sides(rawValue: 4), bottom = Sides(rawValue: 8)
    }

    /// The smallest size at which every window keeps a usable size, with today's proportions.
    func smallest(_ minimums: [WindowKey: CGSize]) -> CGSize {
        func floor(_ k: WindowKey) -> CGSize {
            CGSize(width: max(Self.minimumSide, minimums[k]?.width ?? 0), height: max(Self.minimumSide / 2, minimums[k]?.height ?? 0))
        }
        let widths = columnWidths, across = widths.reduce(0, +)
        var result = CGSize.zero
        for (c, column) in columns.enumerated() {
            let need = column.cells.map { floor($0.key).width }.max() ?? 0
            result.width = max(result.width, need * across / max(1, widths[c]) + gap * CGFloat(columns.count - 1))
            let heights = rowHeights(c), down = heights.reduce(0, +)
            for (cell, h) in zip(column.cells, heights) {
                result.height = max(result.height, floor(cell.key).height * down / max(1, h) + gap * CGFloat(heights.count - 1))
            }
        }
        return result
    }

    /// Resizes everything at once by dragging outer sides. Each window keeps its share.
    public func stretching(_ sides: Sides, by d: CGPoint, minimums: [WindowKey: CGSize] = [:], visible: CGRect) -> SnapGroup {
        var g = self
        let least = smallest(minimums)
        // Never forces a group that is already smaller to grow.
        let w = min(least.width, rect.width), h = min(least.height, rect.height)
        if sides.contains(.left) {
            let x = max(min(visible.minX, rect.minX), min(rect.minX + d.x, rect.maxX - w))
            g.rect.size.width = rect.maxX - x; g.rect.origin.x = x
        } else if sides.contains(.right) {
            g.rect.size.width = max(w, min(max(visible.maxX, rect.maxX), rect.maxX + d.x) - rect.minX)
        }
        if sides.contains(.top) {
            let y = max(min(visible.minY, rect.minY), min(rect.minY + d.y, rect.maxY - h))
            g.rect.size.height = rect.maxY - y; g.rect.origin.y = y
        } else if sides.contains(.bottom) {
            g.rect.size.height = max(h, min(max(visible.maxY, rect.maxY), rect.maxY + d.y) - rect.minY)
        }
        return g
    }

    public enum Layout: String, Codable, CaseIterable, Sendable { case columns, grid, mainStack, bento }

    /// The same windows in another layout, or nil if they don't fit or the layout needs more of them.
    /// - Parameter big: the window that gets the largest place, where there is one.
    public func arranged(_ layout: Layout, big: WindowKey, minimums: [WindowKey: CGSize] = [:]) -> SnapGroup? {
        let all = [big] + keys.filter { $0 != big }
        guard contains(big), all.count > 1 else { return nil }
        func column(_ keys: some Sequence<WindowKey>, _ weight: CGFloat, first: CGFloat = 1) -> Column {
            Column(cells: keys.enumerated().map { Cell(key: $1, weight: $0 == 0 ? first : 1) }, weight: weight)
        }
        var g = self
        switch layout {
        case .columns: g.columns = keys.map { column([$0], 1) }
        case .grid:
            let k = keys
            g.columns = stride(from: 0, to: k.count, by: 2).map { column(k[$0..<min($0 + 2, k.count)], 1) }
        case .mainStack:
            guard all.count > 2 else { return nil }
            g.columns = [column([big], 1.4), column(all.dropFirst(), 1)]
        case .bento:
            guard all.count > 2 else { return nil }
            // The big one takes most of the first column; later columns alternate which end is large.
            g.columns = [column(all[0...1], 1.5, first: 1.7)]
            for (n, i) in stride(from: 2, to: all.count, by: 2).enumerated() {
                g.columns.append(column(all[i..<min(i + 2, all.count)], 1, first: n % 2 == 0 ? 0.6 : 1.7))
            }
        }
        let least = g.smallest(minimums)
        return least.width <= rect.width + 1 && least.height <= rect.height + 1 ? g : nil
    }

    // MARK: Weights

    private var columnWidths: [CGFloat] {
        Self.split(rect.width - gap * CGFloat(columns.count - 1), columns.map(\.weight))
    }
    private func rowHeights(_ c: Int) -> [CGFloat] {
        Self.split(rect.height - gap * CGFloat(columns[c].cells.count - 1), columns[c].cells.map(\.weight))
    }
    private mutating func setColumnWidths(_ w: [CGFloat]) { for i in w.indices { columns[i].weight = w[i] } }
    private mutating func setRowHeights(_ h: [CGFloat], column c: Int) {
        for i in h.indices { columns[c].cells[i].weight = h[i] }
    }
    /// Whole points, with the last share taking the rounding, so edges always line up.
    private static func split(_ total: CGFloat, _ weights: [CGFloat]) -> [CGFloat] {
        let sum = max(1e-6, weights.reduce(0, +))
        var sizes = weights.map { (total * $0 / sum).rounded() }
        if let last = sizes.indices.last { sizes[last] = total - sizes.dropLast().reduce(0, +) }
        return sizes
    }
}
