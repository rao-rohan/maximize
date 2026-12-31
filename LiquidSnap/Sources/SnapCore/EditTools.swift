#if canImport(CoreGraphics)
import CoreGraphics
#endif
import Foundation

public enum FileKind: String, Codable, Sendable { case photo, video, pdf, audio, zip, document, other }

/// What can be done to a file. The order is the order they are offered in.
public enum EditTool: String, Codable, CaseIterable, Sendable {
    // Photos
    case smaller, convert, removeBackground, addBackground, shareSafely, resize, crop, collage, makePDF, copyText
    // Videos and sound
    case trim, gif, soundOnly, removeSound, speed, split, saveFrames, join, toSize
    // PDFs
    case combine, pickPages, copyAllText, sign, password, pageNumbers, pagesToImages, searchable
    // Any file
    case rename, duplicate, zip, expand, copyPath, share

    /// Tools for files that are all of one kind.
    public static func available(for kind: FileKind, count: Int) -> [EditTool] {
        let own: [EditTool] = switch kind {
        case .photo: [.smaller, .convert, .removeBackground, .addBackground, .shareSafely, .resize, .crop] + (count > 1 ? [.collage] : []) + [.makePDF, .copyText]
        case .video: [.trim, .smaller, .gif, .soundOnly, .removeSound, .convert, .speed, .crop, .split, .saveFrames, .toSize] + (count > 1 ? [.join] : [])
        case .pdf: (count > 1 ? [.combine] : []) + [.smaller, .pickPages, .copyAllText, .shareSafely, .sign, .password, .split, .pageNumbers, .pagesToImages, .searchable]
        case .audio: [.trim, .convert, .toSize, .speed, .split] + (count > 1 ? [.join] : [])
        case .zip: [.expand]
        case .document: [.makePDF]
        case .other: []
        }
        // These need one file to look at.
        let single: Set<EditTool> = [.crop, .trim, .gif, .split, .pickPages, .sign, .rename]
        let joined = own + [.share, .rename, .duplicate] + (kind == .zip ? [] : [.zip]) + [.copyPath]
        return joined.filter { count == 1 || !single.contains($0) }
    }

    /// The last used one first, the rest as they were.
    public static func order(_ tools: [EditTool], lastUsed: EditTool?) -> [EditTool] {
        guard let lastUsed, tools.contains(lastUsed) else { return tools }
        return [lastUsed] + tools.filter { $0 != lastUsed }
    }
}

public enum PageRanges {
    /// Reads "1-3, 5, 8-" as page numbers from 1 to `count`. Nil if it makes no sense.
    public static func parse(_ text: String, count: Int) -> [Int]? {
        var pages: [Int] = []
        for part in text.split(whereSeparator: { $0 == "," || $0 == ";" || $0 == " " }) {
            let ends = part.split(separator: "-", omittingEmptySubsequences: false).map(String.init)
            switch ends.count {
            case 1: guard let n = Int(ends[0]) else { return nil }; pages.append(n)
            case 2:
                guard let from = ends[0].isEmpty ? 1 : Int(ends[0]), let to = ends[1].isEmpty ? count : Int(ends[1]), from <= to, to - from < 100_000 else { return nil }
                pages += from...to
            default: return nil
            }
        }
        guard !pages.isEmpty, pages.allSatisfy({ (1...max(1, count)).contains($0) }) else { return nil }
        return pages
    }
}

/// A crop inside a picture, in fractions of its size with a top-left origin.
public struct CropBox: Equatable, Sendable {
    public var rect: CGRect
    /// Width over height in pixels, or nil for free.
    public private(set) var ratio: CGFloat?
    public let picture: CGSize
    static let least: CGFloat = 0.05

    public init(picture: CGSize) { self.picture = picture; rect = CGRect(x: 0, y: 0, width: 1, height: 1) }

    /// The largest centred box of that shape.
    public mutating func setRatio(_ r: CGFloat?) {
        ratio = r
        guard let r else { return }
        let shape = picture.width / picture.height
        let size = r > shape ? CGSize(width: 1, height: shape / r) : CGSize(width: r / shape, height: 1)
        rect = CGRect(x: (1 - size.width) / 2, y: (1 - size.height) / 2, width: size.width, height: size.height)
    }

    public mutating func move(by d: CGPoint) {
        rect.origin.x = max(0, min(1 - rect.width, rect.minX + d.x))
        rect.origin.y = max(0, min(1 - rect.height, rect.minY + d.y))
    }

    /// Drags one corner to `p`; the opposite one stays.
    public mutating func drag(left: Bool, top: Bool, to p: CGPoint) {
        let anchor = CGPoint(x: left ? rect.maxX : rect.minX, y: top ? rect.maxY : rect.minY)
        let roomX = left ? anchor.x : 1 - anchor.x, roomY = top ? anchor.y : 1 - anchor.y
        var w = max(Self.least, min(roomX, left ? anchor.x - p.x : p.x - anchor.x))
        var h = max(Self.least, min(roomY, top ? anchor.y - p.y : p.y - anchor.y))
        if let ratio {
            let k = ratio * picture.height / picture.width // Width per unit of height, in fractions.
            w = min(max(w, h * k), roomX, roomY * k)
            h = w / k
        }
        rect = CGRect(x: left ? anchor.x - w : anchor.x, y: top ? anchor.y - h : anchor.y, width: w, height: h)
    }

    /// Whole pixels, even numbers if asked, as video needs.
    public func pixels(even: Bool = false) -> CGRect {
        func whole(_ v: CGFloat) -> CGFloat { even ? (v / 2).rounded(.down) * 2 : v.rounded() }
        let x = whole(rect.minX * picture.width), y = whole(rect.minY * picture.height)
        return CGRect(x: x, y: y, width: max(2, min(picture.width - x, whole(rect.width * picture.width))),
                      height: max(2, min(picture.height - y, whole(rect.height * picture.height))))
    }
}

public enum Sensitive {
    /// Emails, phone numbers and long numbers such as accounts and cards. Names and addresses
    /// need the system's language tools and are found by the app.
    public static func ranges(in text: String) -> [Range<String.Index>] {
        let patterns = [
            #"[A-Za-z0-9._%+\-]+@[A-Za-z0-9.\-]+\.[A-Za-z]{2,}"#,
            #"\b[A-Z]{2}\d{2}(?: ?[A-Z0-9]{4}){2,7}(?: ?[A-Z0-9]{1,4})?\b"#,          // IBAN
            #"(?<![\d.,])(?:\+|\(?0)[\d()\-./ ]{7,}\d(?![\d,])"#,                       // Phone numbers
            #"(?<![\d.,])\(?\d{3}\)?[ .\-]\d{3}[ .\-]\d{4}(?!\d)"#,                   // North American ones
            #"(?<![\d.,])\d(?:[ \-]?\d){7,18}(?![\d,]|\.\d)"#,                          // Accounts and cards
        ]
        var found: [Range<String.Index>] = []
        for p in patterns {
            guard let regex = try? NSRegularExpression(pattern: p) else { continue }
            for m in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                if let r = Range(m.range, in: text), !found.contains(where: { $0.overlaps(r) }), !isDate(text[r]) { found.append(r) }
            }
        }
        return found.sorted { $0.lowerBound < $1.lowerBound }
    }

    private static func isDate(_ s: Substring) -> Bool {
        s.range(of: #"^(\d{4}[-./ ]\d{1,2}[-./ ]\d{1,2}|\d{1,2}[-./ ]\d{1,2}[-./ ]\d{4})$"#, options: .regularExpression) != nil
    }
}

public enum Bitrate {
    /// Bits per second that make `seconds` of media fit in `bytes`, leaving room for the container.
    public static func fitting(bytes: Double, seconds: Double) -> Double { bytes * 8 * 0.94 / max(0.1, seconds) }
}

public enum Collage {
    /// Cells for `count` pictures in a near-square grid or one row. The last row is stretched to fill.
    public static func cells(count: Int, row: Bool, size: CGSize, gap: CGFloat) -> [CGRect] {
        guard count > 0 else { return [] }
        let columns = row ? count : Int(Double(count).squareRoot().rounded(.up)), rows = (count + columns - 1) / columns
        let h = (size.height - gap * CGFloat(rows + 1)) / CGFloat(rows)
        return (0..<count).map { i in
            let r = i / columns, inRow = r == rows - 1 ? count - r * columns : columns
            let w = (size.width - gap * CGFloat(inRow + 1)) / CGFloat(inRow)
            return CGRect(x: gap + CGFloat(i - r * columns) * (w + gap), y: gap + CGFloat(r) * (h + gap), width: w, height: h)
        }
    }
}
