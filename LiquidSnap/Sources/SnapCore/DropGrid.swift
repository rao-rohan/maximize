#if canImport(CoreGraphics)
import CoreGraphics
#endif
import Foundation

/// Places cards beside a Dock icon and steps through them with the arrow keys.
public struct DropGrid: Equatable, Sendable {
    public enum Side: Sendable { case bottom, left, right }
    public enum Step: Sendable { case left, right, up, down }
    public let frames: [CGRect]
    public let columns: Int

    /// Cards already placed.
    public init(frames: [CGRect]) { self.frames = frames; columns = max(1, frames.count) }

    /// Cards sit in rows centred on the icon, first row nearest to it, kept inside `area`.
    public init(count: Int, card: CGSize, gap: CGFloat = 12, icon: CGRect, side: Side, area: CGRect) {
        guard count > 0 else { frames = []; columns = 1; return }
        let room = max(1, Int((area.width - gap) / (card.width + gap)))
        let columns = side == .bottom ? min(count, room) : min(count, max(1, min(room, Int(Double(count).squareRoot().rounded(.up)))))
        let rows = (count + columns - 1) / columns
        let size = CGSize(width: CGFloat(columns) * (card.width + gap) - gap, height: CGFloat(rows) * (card.height + gap) - gap)
        var origin: CGPoint
        switch side {
        case .bottom: origin = CGPoint(x: icon.midX - size.width / 2, y: icon.minY - gap - 28 - size.height) // Clear of the Dock's own label.
        case .left: origin = CGPoint(x: icon.maxX + gap * 1.5, y: icon.midY - size.height / 2)
        case .right: origin = CGPoint(x: icon.minX - gap * 1.5 - size.width, y: icon.midY - size.height / 2)
        }
        origin.x = max(area.minX + gap, min(origin.x, area.maxX - gap - size.width))
        origin.y = max(area.minY + gap, min(origin.y, area.maxY - size.height))
        frames = (0..<count).map { i in
            let row = i / columns, inRow = row == rows - 1 ? count - row * columns : columns
            // The nearest row to a bottom Dock is the lowest one. A short row is centred.
            let y = side == .bottom ? CGFloat(rows - 1 - row) : CGFloat(row)
            let indent = CGFloat(columns - inRow) * (card.width + gap) / 2
            return CGRect(x: origin.x + indent + CGFloat(i % columns) * (card.width + gap), y: origin.y + y * (card.height + gap),
                          width: card.width, height: card.height)
        }
        self.columns = columns
    }

    /// The card reached from `index` in a direction, or the same one at an edge.
    public func index(from index: Int, _ step: Step) -> Int {
        guard frames.indices.contains(index) else { return 0 }
        let from = frames[index]
        let candidates = frames.indices.filter { i in
            let f = frames[i]
            switch step {
            case .left: return abs(f.midY - from.midY) < 1 && f.midX < from.midX
            case .right: return abs(f.midY - from.midY) < 1 && f.midX > from.midX
            case .up: return f.midY < from.midY - 1
            case .down: return f.midY > from.midY + 1
            }
        }
        return candidates.min {
            hypot(frames[$0].midX - from.midX, frames[$0].midY - from.midY) < hypot(frames[$1].midX - from.midX, frames[$1].midY - from.midY)
        } ?? index
    }
}

public enum TextMatch {
    /// True if every word typed appears in `text`, ignoring case and accents.
    public static func matches(_ query: String, _ text: String) -> Bool {
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
        return query.split(separator: " ").allSatisfy { text.range(of: String($0), options: options) != nil }
    }
}
