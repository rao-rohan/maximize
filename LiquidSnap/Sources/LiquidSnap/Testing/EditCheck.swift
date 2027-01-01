import AppKit
import AVFoundation
import PDFKit
import SnapCore

/// Runs every file edit on files it makes itself and looks at what came out.
@MainActor
enum EditCheck {
    private static var failures = 0
    private static func check(_ ok: Bool, _ text: String) { print((ok ? "ok    " : "FAIL  ") + text); fflush(stdout); if !ok { failures += 1 } }

    private static func attempt(_ name: String, _ work: () async throws -> Void) async {
        do { try await work() } catch { check(false, "\(name) threw \(error)") }
    }
    private static func size(_ u: URL) -> Int { (try? FileManager.default.attributesOfItem(atPath: u.path)[.size] as? Int) ?? 0 }

    static func run() async -> Int {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("edits-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        await attempt("photos") { try await photos(dir) }
        await attempt("subject") { try subject(dir) }
        await attempt("faces") { try faces(dir) }
        await attempt("pdf") { try pdfs(dir) }
        await attempt("video") { try await video(dir) }
        await attempt("sound") { try await sound(dir) }
        await attempt("archives") { try await archives(dir) }
        await attempt("bring in") { try await bringIn() }
        print(failures == 0 ? "EDITS PASSED" : "EDITS FAILED: \(failures)")
        return failures
    }

    private static func write(_ text: String, _ size: CGFloat, at p: CGPoint, _ c: CGContext) {
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: size), .foregroundColor: NSColor.black]))
        c.textPosition = p
        CTLineDraw(line, c)
    }

    private static func photos(_ dir: URL) async throws {
        let image = try PhotoEdits.draw(CGSize(width: 3000, height: 2000), opaque: true) { c in
            for i in 0..<60 { c.setFillColor(CGColor(srgbRed: CGFloat(i) / 60, green: 0.8, blue: 1 - CGFloat(i) / 60, alpha: 1)); c.fill(CGRect(x: i * 50, y: 0, width: 50, height: 2000)) }
            write("Harbour invoice 4711", 180, at: CGPoint(x: 200, y: 900), c)
        }
        let file = dir.appendingPathComponent("photo.jpg")
        try PhotoEdits.data(image, .jpeg, quality: 1).write(to: file)
        let before = try Data(contentsOf: file)
        let light = try PhotoEdits.smaller(file)
        check(light.data.count < before.count, "photo smaller: \(before.count) to \(light.data.count) bytes")
        for (type, ext) in [(UTType.png, "png"), (.heic, "heic"), (UTType("public.avif") ?? .png, "avif")] where PhotoEdits.canWrite(type) {
            let made = try PhotoEdits.save(PhotoEdits.load(file), like: file, "", type: type)
            let width = try PhotoEdits.load(made).width
            check(made.pathExtension == ext && width == 3000, "photo to \(ext)")
        }
        if !PhotoEdits.canWrite(UTType("public.avif") ?? .jpeg) { print("note  this Mac can't write AVIF") }
        let half = try PhotoEdits.load(PhotoEdits.resize(file, longSide: nil)), small = try PhotoEdits.load(PhotoEdits.resize(file, longSide: 512))
        check(half.width == 1500 && half.height == 1000 && small.width == 512, "photo resize: \(half.width)×\(half.height), \(small.width)×\(small.height)")
        let cut = try PhotoEdits.load(PhotoEdits.crop(file, CGRect(x: 100, y: 50, width: 800, height: 600)))
        check(cut.width == 800 && cut.height == 600, "photo crop")
        let text = try PhotoEdits.text(in: PhotoEdits.load(file))
        check(text.contains("4711"), "photo text: \(text)")
        let png = dir.appendingPathComponent("photo.png")
        let collage = try PhotoEdits.load(PhotoEdits.collage([file, png, file], row: false)), row = try PhotoEdits.load(PhotoEdits.collage([file, png], row: true))
        check(collage.width == 2400 && row.width == 1800, "photo collage")
        check(PDFDocument(url: try PhotoEdits.pdf([file, png]))?.pageCount == 2, "photos to a PDF, a page each")
        let safe = try PhotoEdits.shareSafely(file)
        let covered = try PhotoEdits.hide([CGRect(x: 0.05, y: 0.42, width: 0.3, height: 0.16)], in: PhotoEdits.load(file)), left = try PhotoEdits.text(in: covered)
        check(covered.width == 3000 && !left.contains("Harbour") && left.contains("4711"), "what is hidden can't be read, and the rest can: \(left)")
        check((try PhotoEdits.load(safe.url)).width == 3000, "photo safe copy (no face in this one: \(safe.faces))")
        check(try Data(contentsOf: file) == before, "the photo itself is untouched")
    }

    /// The Mac's own drawn faces. There is no picture of a real person here, and none is needed.
    private static func faces(_ dir: URL) throws {
        for face in ["👩", "👨", "🧑", "👴", "👵", "👧", "🧔", "😀"] {
            let image = try PhotoEdits.draw(CGSize(width: 900, height: 900), opaque: true) { c in
                c.setFillColor(CGColor(srgbRed: 0.75, green: 0.82, blue: 0.9, alpha: 1)); c.fill(CGRect(x: 0, y: 0, width: 900, height: 900))
                let line = CTLineCreateWithAttributedString(NSAttributedString(string: face, attributes: [.font: NSFont(name: "Apple Color Emoji", size: 480) ?? .systemFont(ofSize: 480)]))
                c.textPosition = CGPoint(x: 160, y: 240)
                CTLineDraw(line, c)
            }
            let file = dir.appendingPathComponent("face.png")
            try PhotoEdits.data(image, .png, quality: 1).write(to: file)
            let safe = try PhotoEdits.shareSafely(file)
            guard safe.faces > 0 else { continue }
            check(try PhotoEdits.shareSafely(safe.url).faces == 0, "a face is found, and not in the safe copy")
            return
        }
        print("note  macOS sees no face in any of the drawn ones")
    }

    private static func subject(_ dir: URL) throws {
        // A picture with a clear subject that every Mac has.
        let found = FileManager.default.enumerator(at: URL(fileURLWithPath: "/Library/User Pictures"), includingPropertiesForKeys: nil)?.compactMap { $0 as? URL }.filter { ["heic", "tif", "png", "jpg"].contains($0.pathExtension) } ?? []
        for source in found.prefix(12) {
            guard let image = try? PhotoEdits.load(source) else { continue }
            let file = dir.appendingPathComponent("subject.png")
            try? FileManager.default.removeItem(at: file)
            try PhotoEdits.data(image, .png).write(to: file)
            do {
                let front = try PhotoEdits.subject(PhotoEdits.load(file))
                check(PhotoEdits.hasAlpha(front) && front.width == image.width, "subject cut out of \(source.lastPathComponent)")
                let white = try PhotoEdits.withBackground(file, .color(CGColor(gray: 1, alpha: 1))), blur = try PhotoEdits.withBackground(file, .blur)
                check(size(white) > 0 && size(blur) > 0, "new background")
                return
            } catch EditError.nothingFound { continue } catch { print("note  this machine can't find subjects: \(error)"); return }
        }
        print("note  no picture with a subject to try, of \(found.count)")
    }

    /// One page with an address on it.
    static func letter(_ url: URL) throws {
        var page = CGRect(x: 0, y: 0, width: 612, height: 792)
        guard let c = CGContext(url as CFURL, mediaBox: &page, nil) else { throw EditError.failed }
        c.beginPDFPage(nil)
        write("Agreement", 24, at: CGPoint(x: 72, y: 700), c)
        write("Prepared for Emma Thompson, emma@example.com", 14, at: CGPoint(x: 72, y: 640), c)
        c.endPDFPage()
        c.closePDF()
    }

    private static func pdfs(_ dir: URL) throws {
        let file = dir.appendingPathComponent("quote.pdf")
        var page = CGRect(x: 0, y: 0, width: 612, height: 792)
        guard let c = CGContext(file as CFURL, mediaBox: &page, nil) else { throw EditError.failed }
        for i in 1...3 {
            c.beginPDFPage(nil)
            write("Quote page \(i)", 24, at: CGPoint(x: 72, y: 700), c)
            if i == 1 { write("Prepared for Emma Thompson, emma@example.com", 14, at: CGPoint(x: 72, y: 640), c); write("Call (555) 010-7788. Total 1,250.00", 14, at: CGPoint(x: 72, y: 610), c) }
            c.endPDFPage()
        }
        c.closePDF()
        func pages(_ u: URL) -> Int { PDFDocument(url: u)?.pageCount ?? 0 }
        func text(_ u: URL) -> String { PDFDocument(url: u)?.string ?? "" }
        check(pages(try PDFEdits.combine([file, file])) == 6, "PDFs combined")
        let some = try PDFEdits.pages(file, [1, 3], "pages")
        check(pages(some) == 2 && text(some).contains("page 3") && !text(some).contains("page 2"), "PDF pages picked")
        check(try PDFEdits.split(file, inTwoAfter: nil).count == 3, "PDF split into pages")
        let two = try PDFEdits.split(file, inTwoAfter: 1)
        check(two.map(pages) == [1, 2], "PDF split in two")
        check(try PDFEdits.text(file).contains("Emma"), "PDF text")
        let locked = PDFDocument(url: try PDFEdits.protected(file, password: "s3cret"))
        check(locked?.isLocked == true && locked?.unlock(withPassword: "wrong") == false && locked?.unlock(withPassword: "s3cret") == true, "PDF password")
        let numbered = try PDFEdits.numbered(file)
        check(pages(numbered) == 3 && text(numbered).contains("Emma"), "PDF numbered, text kept")
        let pictures = try PDFEdits.images(file)
        let width = try PhotoEdits.load(pictures[0]).width
        check(pictures.count == 3 && width == 1224, "PDF pages to images")
        let signed = try PDFEdits.signed(file, page: 1, strokes: [[CGPoint(x: 0, y: 0), CGPoint(x: 1, y: 1)]], in: CGRect(x: 0.5, y: 0.8, width: 0.3, height: 0.1))
        check(pages(signed) == 3 && text(signed).contains("page 2"), "PDF signed")
        let covers = try PDFEdits.covers(file)
        check(covers.count >= 3 && covers.allSatisfy { $0.page == 0 }, "PDF finds \(covers.count) private details")
        let safe = try PDFEdits.covered(file, covers)
        // Read the copy the hard way: anything left would be found by looking at it.
        let seen = try PhotoEdits.text(in: PDFEdits.image(PDFDocument(url: safe)!.page(at: 0)!, scale: 2))
        check(!text(safe).contains("emma@") && !seen.contains("emma@") && !seen.contains("7788") && !seen.contains("Thompson") && text(safe).contains("page 2"), "they are gone from the copy: \(seen)")
        // A scan: pictures only.
        let scan = try PhotoEdits.pdf([pictures[0]])
        check(text(scan).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "test setup: a scan has no text")
        check(try PDFEdits.text(scan).contains("Emma"), "text read from a scan")
        check(try !PDFEdits.covers(scan).isEmpty, "private details found in a scan")
        let found = text(try PDFEdits.searchable(scan))
        check(found.contains("Quote"), "scan made searchable: \(found.prefix(60))")
        do { let light = try PDFEdits.smaller(scan); check(size(light) < size(scan), "PDF smaller: \(size(scan)) to \(size(light))") }
        catch EditError.nothingFound { print("note  PDF was already small") }
    }

    private static func tone(_ url: URL, seconds: Double) throws {
        guard let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2), let b = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(44_100 * seconds)) else { throw EditError.failed }
        b.frameLength = b.frameCapacity
        for ch in 0..<2 { for i in 0..<Int(b.frameLength) { b.floatChannelData![ch][i] = 0.4 * sinf(Float(i) * 2 * .pi * 440 / 44_100) } }
        let file = try AVAudioFile(forWriting: url, settings: [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 2, AVLinearPCMBitDepthKey: 16])
        try file.write(from: b)
    }

    static func movie(_ url: URL, size: CGSize, seconds: Int, sound: URL?) async throws {
        let raw = url.deletingLastPathComponent().appendingPathComponent("raw-\(UUID().uuidString).mov")
        let writer = try AVAssetWriter(outputURL: raw, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: size.width, AVVideoHeightKey: size.height,
                                                                         AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 6_000_000]])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: size.width, kCVPixelBufferHeightKey as String: size.height])
        writer.add(input)
        writer.startWriting(); writer.startSession(atSourceTime: .zero)
        for i in 0..<(seconds * 30) {
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(5)) }
            guard let pool = adaptor.pixelBufferPool else { throw EditError.failed }
            var buffer: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
            guard let buffer else { throw EditError.failed }
            CVPixelBufferLockBaseAddress(buffer, [])
            // Noise, so there is something to squeeze.
            if let base = CVPixelBufferGetBaseAddress(buffer) { memset(base, Int32(i * 2), CVPixelBufferGetDataSize(buffer)); arc4random_buf(base, CVPixelBufferGetDataSize(buffer) / 4) }
            CVPixelBufferUnlockBaseAddress(buffer, [])
            adaptor.append(buffer, withPresentationTime: CMTime(value: Int64(i), timescale: 30))
        }
        input.markAsFinished()
        writer.endSession(atSourceTime: CMTime(value: Int64(seconds), timescale: 1))
        await writer.finishWriting()
        guard writer.status == .completed else { print("note  the test video could not be written"); throw writer.error ?? EditError.failed }
        let mix = AVMutableComposition()
        for (source, type) in [(raw, AVMediaType.video), (sound, .audio)] {
            guard let source else { continue }
            let asset = AVURLAsset(url: source) // A track is no use once its asset is gone.
            guard let track = try await asset.loadTracks(withMediaType: type).first else { continue }
            try mix.addMutableTrack(withMediaType: type, preferredTrackID: kCMPersistentTrackID_Invalid)?.insertTimeRange(CMTimeRange(start: .zero, duration: CMTime(value: Int64(seconds), timescale: 1)).intersection(try await track.load(.timeRange)), of: track, at: .zero)
            withExtendedLifetime(asset) {}
        }
        guard let session = AVAssetExportSession(asset: mix, presetName: AVAssetExportPresetPassthrough) else { throw EditError.failed }
        session.outputURL = url; session.outputFileType = .mov
        await session.export()
        if session.status != .completed { print("note  the test video could not be put together") }
        try? FileManager.default.removeItem(at: raw)
        if session.status != .completed { throw session.error ?? EditError.failed }
    }

    private static func video(_ dir: URL) async throws {
        let wav = dir.appendingPathComponent("bed.wav"), a = dir.appendingPathComponent("clip.mov"), b = dir.appendingPathComponent("tall.mov")
        try tone(wav, seconds: 5)
        try await movie(a, size: CGSize(width: 640, height: 360), seconds: 4, sound: wav)
        try await movie(b, size: CGSize(width: 360, height: 640), seconds: 2, sound: wav)
        func about(_ u: URL, _ s: Double) async throws -> Bool { abs(try await MediaEdits.seconds(u) - s) < 0.25 }
        func tracks(_ u: URL, _ t: AVMediaType) async throws -> Int { try await AVURLAsset(url: u).loadTracks(withMediaType: t).count }
        func shape(_ u: URL) async throws -> CGSize { try await AVURLAsset(url: u).loadTracks(withMediaType: .video).first?.load(.naturalSize) ?? .zero }
        check(try await about(a, 4), "test setup: a four second video")
        let trimmed = try await MediaEdits.trim(a, from: 1, to: 2.5)
        check(try await about(trimmed, 1.5), "video trimmed to 1.5 s")
        let parts = try await MediaEdits.split(a, at: 1)
        let first = try await about(parts[0], 1), second = try await about(parts[1], 3)
        check(first && second, "video split at 1 s")
        do { let light = try await MediaEdits.smaller(a); check(size(light) < size(a), "video smaller: \(size(a)) to \(size(light))") }
        catch EditError.nothingFound { check(false, "video could not be made smaller") }
        let gif = try await MediaEdits.gif(a, from: 0, to: 1)
        let frames = CGImageSourceCreateWithURL(gif as CFURL, nil).map(CGImageSourceGetCount)
        check(frames == 12, "GIF with 12 frames: \(frames ?? 0), \(size(gif)) bytes")
        let strip = try await MediaEdits.strip(a)
        check(strip.frames.count == 8 && strip.gifFrame > 0, "GIF estimate \(Int(strip.gifFrame * 12)) bytes")
        let sound = try await MediaEdits.soundOnly(a)
        let soundPictures = try await tracks(sound, .video)
        check(try await about(sound, 4) && soundPictures == 0, "sound taken out of a video")
        let silent = try await MediaEdits.silent(a), voices = try await tracks(silent, .audio)
        check(try await about(silent, 4) && voices == 0, "video without sound")
        check(try await MediaEdits.convert(a, mov: true).pathExtension == "mov", "video to MOV")
        let fast = try await MediaEdits.speed(a, 2), slow = try await MediaEdits.speed(a, 0.5)
        let f = try await about(fast, 2), s = try await about(slow, 8)
        check(f && s, "video at double and half speed")
        let cropped = try await shape(MediaEdits.crop(a, CGRect(x: 100, y: 20, width: 300, height: 300)))
        check(cropped == CGSize(width: 300, height: 300), "video cropped: \(cropped)")
        let stills = try await MediaEdits.frames(a, everySecond: true), ten = try await MediaEdits.frames(a, everySecond: false)
        func count(_ u: URL) -> Int { (try? FileManager.default.contentsOfDirectory(atPath: u.path).count) ?? 0 }
        check(count(stills[0]) == 4 && count(ten[0]) == 10, "stills: \(count(stills[0])) and \(count(ten[0]))")
        let joined = try await MediaEdits.join([a, b]), whole = try await shape(joined)
        check(try await about(joined, 6) && whole == CGSize(width: 640, height: 360), "two videos joined: \(whole)")
        let fit = try await MediaEdits.toSize(a, bytes: 1_000_000)
        check(size(fit) <= 1_000_000, "video in 1 MB: \(size(fit))")
    }

    private static func sound(_ dir: URL) async throws {
        let wav = dir.appendingPathComponent("memo.wav")
        try tone(wav, seconds: 20)
        func about(_ u: URL, _ s: Double) async throws -> Bool { abs(try await MediaEdits.seconds(u) - s) < 0.25 }
        let m4a = try await MediaEdits.m4a(wav)
        check(try await about(m4a, 20), "sound to M4A")
        let back = try MediaEdits.wav(m4a)
        check(try await about(back, 20), "sound to WAV")
        check(try await about(MediaEdits.trim(wav, from: 2, to: 5), 3), "sound trimmed")
        check(try await about(MediaEdits.speed(wav, 2), 10), "sound at double speed")
        check(try await about(MediaEdits.join([wav, m4a]), 40), "sound joined")
        check(try await MediaEdits.split(wav, at: 5).count == 2, "sound split")
        let light = try await MediaEdits.toSize(wav, bytes: 200_000)
        check(size(light) <= 200_000, "sound in 200 KB: \(size(light))")
        check(try await about(light, 20), "and still whole")
        check(try await MediaEdits.strip(wav).peaks.count >= 100, "sound's shape")
    }

    /// A real screenshot and an ordinary picture on the desktop: only the screenshot is brought in.
    private static func bringIn() async throws {
        let fm = FileManager.default, desktop = fm.urls(for: .desktopDirectory, in: .userDomainMask)[0]
        let taken = desktop.appendingPathComponent("Taken before.png"), plain = desktop.appendingPathComponent("Plain picture.png")
        let landed = EdgeShelf.folder.appendingPathComponent(taken.lastPathComponent)
        defer { for u in [taken, plain, landed] { try? fm.removeItem(at: u) } }
        let tool = Process()
        tool.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        tool.arguments = ["-x", taken.path]
        try tool.run()
        for _ in 0..<100 where tool.isRunning { try await Task.sleep(for: .milliseconds(100)) }
        if tool.isRunning { tool.terminate() }
        try PhotoEdits.data(PhotoEdits.draw(CGSize(width: 90, height: 60), opaque: true) { c in c.fill(CGRect(x: 0, y: 0, width: 90, height: 60)) }, .png, quality: 1).write(to: plain)
        guard EdgeShelf.isScreenshot(taken) else { check(false, "test setup: macOS marks the screenshot, file there \(fm.fileExists(atPath: taken.path))"); return }
        let n = EdgeShelf().bringIn()
        check(n >= 1 && fm.fileExists(atPath: landed.path) && !fm.fileExists(atPath: taken.path), "Bring In moves a screenshot from the desktop to the edge: \(n)")
        check(fm.fileExists(atPath: plain.path), "and leaves other pictures")
    }

    private static func archives(_ dir: URL) async throws {
        let a = dir.appendingPathComponent("a.txt"), b = dir.appendingPathComponent("-b.txt")
        try Data("one".utf8).write(to: a); try Data("two".utf8).write(to: b)
        let one = try await Archives.zip([a]), both = try await Archives.zip([a, b])
        let single = try await Archives.expand(one), folder = try await Archives.expand(both)
        check(single.lastPathComponent == "a 2.txt" && (try? String(contentsOf: single, encoding: .utf8)) == "one", "zip and expand one file: \(single.lastPathComponent)")
        check((try? FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()) == ["-b.txt", "a.txt"], "zip and expand two")
    }
}
