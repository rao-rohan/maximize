import AppKit
import NaturalLanguage
import PDFKit
import SnapCore

enum PDFEdits {
    static func open(_ file: URL) throws -> PDFDocument {
        guard let d = PDFDocument(url: file), !d.isLocked else { throw EditError.unreadable }
        return d
    }

    private static func write(_ d: PDFDocument, _ to: URL, _ options: [PDFDocumentWriteOption: Any] = [:]) throws -> URL {
        guard d.write(to: to, withOptions: options) else { throw EditError.failed }
        return to
    }

    static func combine(_ files: [URL]) throws -> URL {
        let all = PDFDocument()
        for file in files {
            let d = try open(file)
            for i in 0..<d.pageCount { if let p = d.page(at: i)?.copy() as? PDFPage { all.insert(p, at: all.pageCount) } }
        }
        return try write(all, EditOutput.url(for: files[0], String(localized: "combined")))
    }

    static func smaller(_ file: URL) throws -> URL {
        let to = EditOutput.url(for: file, String(localized: "smaller"))
        _ = try write(open(file), to, [.saveImagesAsJPEGOption: true, .optimizeImagesForScreenOption: true])
        func size(_ u: URL) -> Int { (try? u.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0 }
        guard size(to) < size(file) else { try? FileManager.default.removeItem(at: to); throw EditError.nothingFound }
        return to
    }

    static func pages(_ file: URL, _ numbers: [Int], _ suffix: String) throws -> URL {
        let d = try open(file), result = PDFDocument()
        for n in numbers { if let p = d.page(at: n - 1)?.copy() as? PDFPage { result.insert(p, at: result.pageCount) } }
        return try write(result, EditOutput.url(for: file, suffix))
    }

    /// Every page on its own, or two halves.
    static func split(_ file: URL, inTwoAfter page: Int?) throws -> [URL] {
        let n = try open(file).pageCount
        guard n > 1 else { throw EditError.nothingFound }
        if let page { return [try pages(file, Array(1...page), "1"), try pages(file, Array((page + 1)...n), "2")] }
        return try (1...n).map { try pages(file, [$0], String(localized: "page \($0)")) }
    }

    static func text(_ file: URL) throws -> String {
        let d = try open(file)
        if let s = d.string, !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return s }
        // A scan has pictures of words.
        return try (0..<d.pageCount).compactMap { d.page(at: $0) }.map { try PhotoEdits.text(in: image($0, scale: 2)) }.joined(separator: "\n\n")
    }

    static func protected(_ file: URL, password: String) throws -> URL {
        try write(open(file), EditOutput.url(for: file, String(localized: "locked")), [.userPasswordOption: password, .ownerPasswordOption: password])
    }

    /// Adds the words of a scan as invisible text, right over the picture of them.
    static func searchable(_ file: URL) throws -> URL {
        let d = try open(file)
        var pages: [[(text: String, box: CGRect)]] = []
        for i in 0..<d.pageCount {
            guard let page = d.page(at: i) else { pages.append([]); continue }
            let has = !(page.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            pages.append(has ? [] : try TextReader.lines(in: image(page, scale: 2)).compactMap { line in line.box(line.text.startIndex..<line.text.endIndex).map { (line.text, $0) } })
        }
        guard pages.contains(where: { !$0.isEmpty }) else { throw EditError.nothingFound }
        return try redrawn(file, String(localized: "searchable")) { i, page, c in
            c.setTextDrawingMode(.invisible)
            for line in pages[i] {
                let r = CGRect(x: line.box.minX * page.width, y: line.box.minY * page.height, width: line.box.width * page.width, height: line.box.height * page.height)
                let font = CTFontCreateWithName("Helvetica" as CFString, max(1, r.height * 0.8), nil)
                let run = CTLineCreateWithAttributedString(NSAttributedString(string: line.text, attributes: [.font: font]))
                let width = CTLineGetTypographicBounds(run, nil, nil, nil)
                c.saveGState()
                c.translateBy(x: r.minX, y: r.minY + r.height * 0.2)
                c.scaleBy(x: r.width / max(1, width), y: 1) // As wide as the words it covers.
                c.textPosition = .zero
                CTLineDraw(run, c)
                c.restoreGState()
            }
        }
    }

    static func image(_ page: PDFPage, scale: CGFloat) throws -> CGImage {
        let box = page.bounds(for: .cropBox), turned = page.rotation % 180 != 0
        let size = CGSize(width: (turned ? box.height : box.width) * scale, height: (turned ? box.width : box.height) * scale)
        return try PhotoEdits.draw(size, opaque: true) { c in
            c.setFillColor(.white); c.fill(CGRect(origin: .zero, size: size))
            c.scaleBy(x: scale, y: scale)
            page.draw(with: .cropBox, to: c)
        }
    }

    static func images(_ file: URL) throws -> [URL] {
        let d = try open(file)
        return try (0..<d.pageCount).map { i in
            guard let page = d.page(at: i) else { throw EditError.failed }
            let to = EditOutput.url(for: file, String(localized: "page \(i + 1)"), ext: "png")
            try PhotoEdits.data(image(page, scale: 2), .png).write(to: to, options: .withoutOverwriting)
            return to
        }
    }

    /// Redraws every page into a new document with something added on top.
    private static func redrawn(_ file: URL, _ suffix: String, _ add: (Int, CGRect, CGContext) -> Void) throws -> URL {
        let d = try open(file), to = EditOutput.url(for: file, suffix)
        guard let c = CGContext(to as CFURL, mediaBox: nil, nil) else { throw EditError.failed }
        for i in 0..<d.pageCount {
            guard let page = d.page(at: i) else { continue }
            let box = page.bounds(for: .cropBox), turned = page.rotation % 180 != 0
            var media = CGRect(x: 0, y: 0, width: turned ? box.height : box.width, height: turned ? box.width : box.height)
            c.beginPage(mediaBox: &media)
            c.saveGState(); page.draw(with: .cropBox, to: c); c.restoreGState()
            add(i, media, c)
            c.endPage()
        }
        c.closePDF()
        return to
    }

    static func numbered(_ file: URL) throws -> URL {
        let font = CTFontCreateUIFontForLanguage(.system, 10, nil) ?? CTFontCreateWithName("Helvetica" as CFString, 10, nil)
        return try redrawn(file, String(localized: "numbered")) { i, page, c in
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: "\(i + 1)", attributes: [.font: font, .foregroundColor: NSColor.darkGray]))
            c.textPosition = CGPoint(x: page.midX - CTLineGetTypographicBounds(line, nil, nil, nil) / 2, y: 22)
            CTLineDraw(line, c)
        }
    }

    /// - Parameters:
    ///   - strokes: the signature in a unit square, top-left origin.
    ///   - rect: where it goes, in fractions of the page with a top-left origin.
    static func signed(_ file: URL, page: Int, strokes: [[CGPoint]], in rect: CGRect) throws -> URL {
        try redrawn(file, String(localized: "signed")) { i, box, c in
            guard i == page else { return }
            let r = CGRect(x: rect.minX * box.width, y: (1 - rect.maxY) * box.height, width: rect.width * box.width, height: rect.height * box.height)
            c.setStrokeColor(CGColor(srgbRed: 0.05, green: 0.08, blue: 0.3, alpha: 1))
            c.setLineWidth(max(1, r.width / 90)); c.setLineCap(.round); c.setLineJoin(.round)
            for s in strokes where !s.isEmpty {
                c.addLines(between: s.map { CGPoint(x: r.minX + $0.x * r.width, y: r.maxY - $0.y * r.height) })
                c.strokePath()
            }
        }
    }

    // MARK: Share safely

    /// Something to cover: page index, and a rectangle in fractions with a top-left origin.
    struct Cover: Equatable, Sendable { var page: Int; var rect: CGRect }

    static func covers(_ file: URL) throws -> [Cover] {
        let d = try open(file)
        var result: [Cover] = []
        for i in 0..<d.pageCount {
            guard let page = d.page(at: i) else { continue }
            let box = page.bounds(for: .cropBox)
            if let text = page.string, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                for range in sensitive(text) {
                    guard let selection = page.selection(for: NSRange(range, in: text)) else { continue }
                    for line in selection.selectionsByLine() {
                        let r = line.bounds(for: page).insetBy(dx: -2, dy: -1)
                        guard r.width > 2 else { continue }
                        result.append(Cover(page: i, rect: upright(r, box, page.rotation)))
                    }
                }
            } else {
                // A scan: read the picture.
                for line in try TextReader.lines(in: image(page, scale: 2)) {
                    for b in sensitive(line.text).compactMap(line.box) {
                        result.append(Cover(page: i, rect: CGRect(x: b.minX, y: 1 - b.maxY, width: b.width, height: b.height).insetBy(dx: -0.004, dy: -0.003)))
                    }
                }
            }
        }
        return result
    }

    /// A rectangle in page space, as fractions of the page as it is shown.
    private static func upright(_ r: CGRect, _ box: CGRect, _ rotation: Int) -> CGRect {
        let x = (r.minX - box.minX) / box.width, y = (r.minY - box.minY) / box.height, w = r.width / box.width, h = r.height / box.height
        switch ((rotation % 360) + 360) % 360 {
        case 90: return CGRect(x: y, y: x, width: h, height: w)
        case 180: return CGRect(x: 1 - x - w, y: y, width: w, height: h)
        case 270: return CGRect(x: 1 - y - h, y: 1 - x - w, width: h, height: w)
        default: return CGRect(x: x, y: 1 - y - h, width: w, height: h)
        }
    }

    static func sensitive(_ text: String) -> [Range<String.Index>] {
        var found = Sensitive.ranges(in: text)
        func add(_ r: Range<String.Index>) { if !found.contains(where: { $0.overlaps(r) }) { found.append(r) } }
        let types: NSTextCheckingResult.CheckingType = [.address, .phoneNumber]
        if let detector = try? NSDataDetector(types: types.rawValue) {
            for m in detector.matches(in: text, range: NSRange(text.startIndex..., in: text)) { if let r = Range(m.range, in: text) { add(r) } }
        }
        let tagger = NLTagger(tagSchemes: [.nameType])
        tagger.string = text
        tagger.enumerateTags(in: text.startIndex..<text.endIndex, unit: .word, scheme: .nameType, options: [.omitWhitespace, .omitPunctuation, .joinNames]) { tag, r in
            if tag == .personalName { add(r) }
            return true
        }
        return found
    }

    /// Pages with covers become pictures, so what is under a cover is gone rather than hidden.
    static func covered(_ file: URL, _ covers: [Cover]) throws -> URL {
        let d = try open(file), result = PDFDocument()
        for i in 0..<d.pageCount {
            guard let page = d.page(at: i) else { continue }
            let mine = covers.filter { $0.page == i }
            guard !mine.isEmpty else { if let p = page.copy() as? PDFPage { result.insert(p, at: result.pageCount) }; continue }
            let picture = try image(page, scale: 2.5), size = CGSize(width: picture.width, height: picture.height)
            let done = try PhotoEdits.draw(size, opaque: true) { c in
                c.draw(picture, in: CGRect(origin: .zero, size: size))
                c.setFillColor(.black)
                for m in mine { c.fill(CGRect(x: m.rect.minX * size.width, y: (1 - m.rect.maxY) * size.height, width: m.rect.width * size.width, height: m.rect.height * size.height)) }
            }
            guard let p = PDFPage(image: NSImage(cgImage: done, size: CGSize(width: size.width / 2.5, height: size.height / 2.5))) else { throw EditError.failed }
            result.insert(p, at: result.pageCount)
        }
        result.documentAttributes = [:] // The author's name is in there too.
        return try write(result, EditOutput.url(for: file, String(localized: "safe")))
    }
}
