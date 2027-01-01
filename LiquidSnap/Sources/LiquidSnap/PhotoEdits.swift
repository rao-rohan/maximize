import AppKit
import CoreImage.CIFilterBuiltins
import ImageIO
import PDFKit
import SnapCore
import UniformTypeIdentifiers
import Vision

enum EditError: Error { case unreadable, unsupported, nothingFound, failed, cancelled }

/// Names results next to the original and never writes over anything.
enum EditOutput {
    /// Keeps names given out during one run apart, before the files exist.
    static func url(for file: URL, _ suffix: String, ext: String? = nil) -> URL {
        let stem = file.deletingPathExtension().lastPathComponent, ext = ext ?? file.pathExtension
        let name = (suffix.isEmpty ? stem : "\(stem) \(suffix)") + (ext.isEmpty ? "" : ".\(ext)")
        return FileWork.free(name, in: file.deletingLastPathComponent())
    }
}

enum PhotoEdits {
    static let context = CIContext(options: [.useSoftwareRenderer: false])

    /// The picture upright, as it is meant to be seen.
    static func load(_ url: URL) throws -> CGImage {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = properties[kCGImagePropertyPixelWidth] as? Int, let h = properties[kCGImagePropertyPixelHeight] as? Int else { throw EditError.unreadable }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: max(w, h)]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { throw EditError.unreadable }
        return image
    }

    static func hasAlpha(_ image: CGImage) -> Bool { ![.none, .noneSkipFirst, .noneSkipLast].contains(image.alphaInfo) }

    static func canWrite(_ type: UTType) -> Bool { (CGImageDestinationCopyTypeIdentifiers() as? [String] ?? []).contains(type.identifier) }

    static func data(_ image: CGImage, _ type: UTType, quality: Double = 0.9) throws -> Data {
        let data = NSMutableData()
        guard let to = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil) else { throw EditError.unsupported }
        // JPEG has no transparency, so it goes on white.
        let source = type == .jpeg && hasAlpha(image) ? try flat(image) : image
        CGImageDestinationAddImage(to, source, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(to) else { throw EditError.failed }
        return data as Data
    }

    static func save(_ image: CGImage, like file: URL, _ suffix: String, type: UTType? = nil, quality: Double = 0.92) throws -> URL {
        let own = UTType(filenameExtension: file.pathExtension) ?? .png
        let type = type ?? (canWrite(own) ? own : .png)
        let ext = type == own ? file.pathExtension : type == .jpeg ? "jpg" : type.preferredFilenameExtension ?? "png"
        let to = EditOutput.url(for: file, suffix, ext: ext)
        try data(image, type, quality: quality).write(to: to, options: .withoutOverwriting)
        return to
    }

    static func draw(_ size: CGSize, opaque: Bool = false, _ body: (CGContext) -> Void) throws -> CGImage {
        guard let c = CGContext(data: nil, width: max(1, Int(size.width)), height: max(1, Int(size.height)), bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: (opaque ? CGImageAlphaInfo.noneSkipLast : .premultipliedLast).rawValue) else { throw EditError.failed }
        c.interpolationQuality = .high
        body(c)
        guard let image = c.makeImage() else { throw EditError.failed }
        return image
    }
    private static func flat(_ image: CGImage) throws -> CGImage {
        let r = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        return try draw(r.size, opaque: true) { $0.setFillColor(.white); $0.fill(r); $0.draw(image, in: r) }
    }

    /// The lightest version that looks the same, in a format that suits the picture.
    static func smaller(_ file: URL) throws -> (data: Data, type: UTType) {
        let image = try load(file)
        let own = UTType(filenameExtension: file.pathExtension) ?? .jpeg
        let type: UTType = hasAlpha(image) || own == .heic ? .heic : .jpeg
        let before = (try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? .max
        var best = try data(image, type, quality: 0.72)
        if best.count >= before { best = try data(image, type, quality: 0.5) }
        guard best.count < before else { throw EditError.nothingFound } // Already as light as it gets.
        return (best, type)
    }

    static func resize(_ file: URL, longSide: Int?) throws -> URL {
        let image = try load(file)
        let long = max(image.width, image.height), target = longSide ?? long / 2
        guard target < long else { throw EditError.nothingFound }
        let k = CGFloat(target) / CGFloat(long)
        let size = CGSize(width: (CGFloat(image.width) * k).rounded(), height: (CGFloat(image.height) * k).rounded())
        return try save(draw(size) { $0.draw(image, in: CGRect(origin: .zero, size: size)) }, like: file, "\(Int(max(size.width, size.height)))")
    }

    static func crop(_ file: URL, _ box: CGRect) throws -> URL {
        guard let part = try load(file).cropping(to: box) else { throw EditError.failed }
        return try save(part, like: file, String(localized: "cropped"))
    }

    // MARK: Subject and faces

    /// The subject alone on a clear background.
    static func subject(_ image: CGImage) throws -> CGImage {
        let request = VNGenerateForegroundInstanceMaskRequest(), handler = VNImageRequestHandler(cgImage: image)
        try handler.perform([request])
        guard let found = request.results?.first, !found.allInstances.isEmpty else { throw EditError.nothingFound }
        let buffer = try found.generateMaskedImage(ofInstances: found.allInstances, from: handler, croppedToInstancesExtent: false)
        let cut = CIImage(cvPixelBuffer: buffer)
        guard let result = context.createCGImage(cut, from: cut.extent) else { throw EditError.failed }
        return result
    }

    enum Backdrop { case color(CGColor), blur }

    static func withBackground(_ file: URL, _ backdrop: Backdrop) throws -> URL {
        let image = try load(file), front = try subject(image)
        let r = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        var behind: CGImage?
        if case .blur = backdrop {
            let source = CIImage(cgImage: image)
            behind = context.createCGImage(source.clampedToExtent().applyingGaussianBlur(sigma: Double(max(image.width, image.height)) / 55), from: source.extent)
        }
        let result = try draw(r.size, opaque: true) { c in
            if case .color(let color) = backdrop { c.setFillColor(color); c.fill(r) } else if let behind { c.draw(behind, in: r) }
            c.draw(front, in: r)
        }
        return try save(result, like: file, String(localized: "background"), type: .jpeg)
    }

    /// Blurs every face and writes no location, date or camera details.
    static func shareSafely(_ file: URL) throws -> (url: URL, faces: Int) {
        let image = try load(file), request = VNDetectFaceRectanglesRequest()
        try VNImageRequestHandler(cgImage: image).perform([request])
        let faces = (request.results ?? []).map(\.boundingBox)
        return (try save(hide(faces, in: image), like: file, String(localized: "safe")), faces.count)
    }

    /// - Parameter places: in fractions of the picture, from its bottom-left corner.
    static func hide(_ places: [CGRect], in image: CGImage) throws -> CGImage {
        let whole = CIImage(cgImage: image)
        var result = whole
        for place in places {
            // Hair and chin too.
            let r = VNImageRectForNormalizedRect(place, image.width, image.height)
                .insetBy(dx: -CGFloat(image.width) * place.width * 0.12, dy: -CGFloat(image.height) * place.height * 0.18)
            // Large blocks first: a blur alone can be partly reversed.
            let blocks = whole.clampedToExtent().applyingFilter("CIPixellate", parameters: [kCIInputScaleKey: max(8, r.width / 7), kCIInputCenterKey: CIVector(x: r.midX, y: r.midY)])
                .applyingGaussianBlur(sigma: Double(r.width / 18)).cropped(to: r)
            result = blocks.composited(over: result)
        }
        guard let out = context.createCGImage(result, from: whole.extent) else { throw EditError.failed }
        return out
    }

    /// A picture, then for a large one overlapping parts of it. A screenshot's small text is lost
    /// when the whole screen is read at once.
    static func parts(of image: CGImage) -> [CGImage] {
        let w = CGFloat(image.width), h = CGFloat(image.height)
        guard w > 1200 || h > 1200 else { return [image] }
        return [image] + [0, 0.45].flatMap { y in
            [0, 0.45].compactMap { x in image.cropping(to: CGRect(x: x * w, y: y * h, width: w * 0.55, height: h * 0.55).integral) }
        }
    }

    static func words(in image: CGImage, quickly: Bool = false) -> String {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = quickly ? .fast : .accurate
        request.minimumTextHeight = 0.006
        try? VNImageRequestHandler(cgImage: image).perform([request])
        return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ")
    }

    static func text(in image: CGImage) throws -> String {
        func read(_ level: VNRequestTextRecognitionLevel, anyLanguage: Bool) throws -> String {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = level
            request.automaticallyDetectsLanguage = anyLanguage
            request.minimumTextHeight = 0.006
            try VNImageRequestHandler(cgImage: image).perform([request])
            return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
        }
        // Not every Mac can tell languages apart, or has the slower reader: macOS 27 in a virtual
        // machine fails at it. A plainer reading beats none.
        do { return try read(.accurate, anyLanguage: true) } catch { Log.note("reading text again, without the language: \(error)") }
        do { return try read(.accurate, anyLanguage: false) } catch { Log.note("reading text again, quickly: \(error)") }
        return try read(.fast, anyLanguage: false)
    }

    // MARK: Several

    static func collage(_ files: [URL], row: Bool) throws -> URL {
        let images = try files.map(load), size = row ? CGSize(width: 900 * min(files.count, 6), height: 1200) : CGSize(width: 2400, height: 2400)
        let result = try draw(size, opaque: true) { c in
            c.setFillColor(.white); c.fill(CGRect(origin: .zero, size: size))
            for (image, cell) in zip(images, Collage.cells(count: images.count, row: row, size: size, gap: 24)) {
                let r = CGRect(x: cell.minX, y: size.height - cell.maxY, width: cell.width, height: cell.height)
                let k = max(r.width / CGFloat(image.width), r.height / CGFloat(image.height))
                let s = CGSize(width: CGFloat(image.width) * k, height: CGFloat(image.height) * k)
                c.saveGState(); c.clip(to: r)
                c.draw(image, in: CGRect(x: r.midX - s.width / 2, y: r.midY - s.height / 2, width: s.width, height: s.height))
                c.restoreGState()
            }
        }
        return try save(result, like: files[0], String(localized: "collage"), type: .jpeg)
    }

    static func pdf(_ files: [URL]) throws -> URL {
        let document = PDFDocument()
        for file in files {
            let image = try load(file)
            guard let page = PDFPage(image: NSImage(cgImage: image, size: CGSize(width: image.width, height: image.height))) else { throw EditError.failed }
            document.insert(page, at: document.pageCount)
        }
        let to = EditOutput.url(for: files[0], "", ext: "pdf")
        guard document.write(to: to) else { throw EditError.failed }
        return to
    }
}
