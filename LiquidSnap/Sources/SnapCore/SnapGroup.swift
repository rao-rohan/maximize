#if canImport(CoreGraphics)
import CoreGraphics
#endif
import Foundation

/// Joined windows, as columns that each hold a stack. Main + stack is `[[main], [top, bottom]]`.
public struct SnapGroup: Equatable, Sendable {
    public struct Cell: Equatable, Sendable {
        public let key: WindowKey
        public var weight: CGFloat
    }
    public struct Column: Equatable, Sendable {
        public var cells: [Cell]
        public var weight: CGFloat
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

    public var keys: [WindowKey] { columns.flatMap { $0.cells.map(\.key) } }
    public func contains(_ key: WindowKey) -> Bool { keys.contains(key) }

    private func position(of key: WindowKey) -> (column: Int, row: Int)? {
        for (c, column) in columns.enumerated() {
            if let r = column.cells.firstIndex(where: { $0.key == key }) { return (c, r) }
        }
        return nil
    }

    /// Side joins only happen at the group's outer edges; stacking is allowed under any column.
    public func openEdges(of key: WindowKey) -> [SnapEdge] {
        guard let p = position(of: key) else { return [] }
        var edges: [SnapEdge] = []
        if p.column == 0 { edges.append(.left) }
        if p.column == columns.count - 1 { edges.append(.right) }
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
        case .bottom:
            var heights = rowHeights(p.column)
            if columns.count == 1 {
                // Nothing to line up with, so the group grows downwards.
                let height = min(size.height, visible.maxY - rect.maxY - gap)
                if height >= min(size.height, Self.minimumSide) {
                    g.columns[0].cells.append(Cell(key: key, weight: height))
                    g.rect.size.height += height + gap
                    heights.append(height)
                    g.setRowHeights(heights, column: 0)
                    break
                }
            }
            // The column shares its height, so the stack stays level with its neighbours.
            let available = rect.height - gap * CGFloat(heights.count)
            guard available / CGFloat(heights.count + 1) >= Self.minimumSide / 2 else { return nil }
            let height = min(size.height, available / CGFloat(heights.count + 1))
            let scale = (available - height) / heights.reduce(0, +)
            g.columns[p.column].cells.append(Cell(key: key, weight: height))
            g.setRowHeights(heights.map { $0 * scale } + [height], column: p.column)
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
