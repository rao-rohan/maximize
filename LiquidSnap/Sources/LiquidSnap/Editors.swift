import AppKit
import AVFoundation
import PDFKit
import SnapCore

/// The common frame of the small editors: a title, a canvas, and Cancel and Done below it.
@MainActor
class EditorView: NSView {
    var onDone: () -> Void = {}, onCancel: () -> Void = {}
    let canvas: CGRect
    let look: Look
    private let controlsY: CGFloat = 46

    init(title: String, canvas size: CGSize, controls: Bool, look: Look) {
        self.look = look
        let width = max(280, size.width + 32), foot: CGFloat = controls ? 82 : 46
        canvas = CGRect(x: (width - size.width) / 2, y: foot, width: size.width, height: size.height)
        super.init(frame: CGRect(x: 0, y: 0, width: width, height: size.height + foot + 40))
        let head = NSTextField(labelWithString: title)
        head.font = look.titleFont(13, .semibold)
        head.frame = CGRect(x: 18, y: frame.height - 30, width: width - 36, height: 18)
        addSubview(head)
        let done = PillButton(title: String(localized: "Done"), font: look.titleFont(13, .semibold), tint: .controlAccentColor) { [weak self] in self?.finish() }
        let cancel = PillButton(title: String(localized: "Cancel"), font: look.titleFont(13)) { [weak self] in self?.onCancel() }
        let w = done.fittingSize.width
        done.frame = CGRect(x: width - 18 - w, y: 8, width: w, height: 30)
        cancel.frame = CGRect(x: 18, y: 8, width: cancel.fittingSize.width, height: 30)
        [done, cancel].forEach(addSubview)
    }
    required init?(coder: NSCoder) { nil }

    func finish() { onDone() }
    func key(_ event: NSEvent) -> Bool { false }

    /// A row of buttons between the canvas and Done.
    func addControls(_ items: [(String, @MainActor () -> Void)]) {
        let buttons = items.map { PillButton(title: $0.0, font: .systemFont(ofSize: 12), action: $0.1) }
        let total = buttons.reduce(0) { $0 + $1.fittingSize.width }, gap = (bounds.width - 36 - total) / CGFloat(max(1, buttons.count - 1))
        var x: CGFloat = 18
        for b in buttons {
            b.frame = CGRect(x: x, y: controlsY, width: b.fittingSize.width, height: 28)
            x += b.frame.width + max(6, gap)
            addSubview(b)
        }
    }

    /// The largest size of that shape within a box.
    static func fit(_ size: CGSize, in box: CGSize) -> CGSize {
        let k = min(box.width / max(1, size.width), box.height / max(1, size.height))
        return CGSize(width: (size.width * k).rounded(), height: (size.height * k).rounded())
    }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Turns mouse positions into fractions of a canvas with a top-left origin.
@MainActor
class CanvasView: NSView {
    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    func fraction(_ event: NSEvent) -> CGPoint {
        let p = convert(event.locationInWindow, from: nil)
        return CGPoint(x: p.x / bounds.width, y: p.y / bounds.height)
    }
    func points(_ r: CGRect) -> CGRect { CGRect(x: r.minX * bounds.width, y: r.minY * bounds.height, width: r.width * bounds.width, height: r.height * bounds.height) }
    func drawPicture(_ image: CGImage) { NSImage(cgImage: image, size: bounds.size).draw(in: bounds, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: [.interpolation: NSImageInterpolation.high.rawValue]) }
}

// MARK: Crop

@MainActor
final class CropEditor: EditorView {
    var box: CropBox { area.box }
    private let area: Area

    init(image: CGImage, title: String, look: Look) {
        area = Area(image: image)
        super.init(title: title, canvas: Self.fit(CGSize(width: image.width, height: image.height), in: CGSize(width: 340, height: 300)), controls: true, look: look)
        area.frame = canvas
        addSubview(area)
        let shapes: [(String, CGFloat?)] = [(String(localized: "Free"), nil), (String(localized: "Square"), 1), ("4:5", 0.8), ("16:9", 16.0 / 9), ("9:16", 9.0 / 16)]
        addControls(shapes.map { name, ratio in (name, { [weak self] in self?.area.box.setRatio(ratio) }) })
    }
    required init?(coder: NSCoder) { nil }

    private final class Area: CanvasView {
        var box: CropBox { didSet { needsDisplay = true } }
        private let image: CGImage
        private var corner: (left: Bool, top: Bool)?, last = CGPoint.zero
        init(image: CGImage) {
            self.image = image
            box = CropBox(picture: CGSize(width: image.width, height: image.height))
            super.init(frame: .zero)
        }
        required init?(coder: NSCoder) { nil }
        override func draw(_ dirtyRect: NSRect) {
            drawPicture(image)
            let r = points(box.rect), shade = NSBezierPath(rect: bounds)
            shade.append(NSBezierPath(rect: r)); shade.windingRule = .evenOdd
            NSColor.black.withAlphaComponent(0.55).setFill(); shade.fill()
            NSColor.white.setStroke()
            let edge = NSBezierPath(rect: r.insetBy(dx: 0.75, dy: 0.75)); edge.lineWidth = 1.5; edge.stroke()
            NSColor.white.setFill()
            for x in [r.minX, r.maxX] { for y in [r.minY, r.maxY] {
                NSBezierPath(ovalIn: CGRect(x: min(max(x, 5), bounds.maxX - 5) - 5, y: min(max(y, 5), bounds.maxY - 5) - 5, width: 10, height: 10)).fill()
            } }
        }
        override func mouseDown(with event: NSEvent) {
            last = fraction(event)
            let r = box.rect, p = last, near = CGSize(width: 22 / bounds.width, height: 22 / bounds.height)
            let left = abs(p.x - r.minX) < near.width, right = abs(p.x - r.maxX) < near.width
            let top = abs(p.y - r.minY) < near.height, bottom = abs(p.y - r.maxY) < near.height
            corner = (left || right) && (top || bottom) ? (left, top) : nil
        }
        override func mouseDragged(with event: NSEvent) {
            let p = fraction(event)
            if let corner { box.drag(left: corner.left, top: corner.top, to: p) } else { box.move(by: CGPoint(x: p.x - last.x, y: p.y - last.y)) }
            last = p
        }
    }
}

// MARK: Time

/// What a recording looks or sounds like along its length.
struct MediaStrip: @unchecked Sendable {
    var seconds: Double
    var frames: [CGImage] = []
    var peaks: [Float] = []
    /// Average weight of one GIF frame, for the estimate.
    var gifFrame = 0.0
}

extension MediaEdits {
    static func strip(_ file: URL) async throws -> MediaStrip {
        var strip = MediaStrip(seconds: try await seconds(file))
        if let _ = try? await frame(file, at: 0, width: 40) {
            for i in 0..<8 { if let f = try? await frame(file, at: strip.seconds * (Double(i) + 0.5) / 8, width: 480) { strip.frames.append(f) } }
            let sizes = strip.frames.compactMap { try? PhotoEdits.data($0, .gif).count }
            if !sizes.isEmpty { strip.gifFrame = Double(sizes.reduce(0, +)) / Double(sizes.count) }
        } else {
            let input = try AVAudioFile(forReading: file), buckets = 120
            let step = AVAudioFrameCount(max(1, input.length / Int64(buckets)))
            guard let buffer = AVAudioPCMBuffer(pcmFormat: input.processingFormat, frameCapacity: step) else { throw EditError.failed }
            while input.framePosition < input.length, strip.peaks.count < buckets {
                try input.read(into: buffer, frameCount: step)
                guard let samples = buffer.floatChannelData?[0] else { break }
                var peak: Float = 0
                for i in stride(from: 0, to: Int(buffer.frameLength), by: 8) { peak = max(peak, abs(samples[i])) }
                strip.peaks.append(peak)
            }
        }
        return strip
    }
}

@MainActor
final class TimelineEditor: EditorView {
    enum Mode { case range, gif, point }
    var from: Double { track.from * strip.seconds }
    var to: Double { track.to * strip.seconds }
    private let track: Track, strip: MediaStrip, mode: Mode, file: URL
    private let preview = NSImageView(), label = NSTextField(labelWithString: "")
    private var asking = false, wanted: Double?

    init(file: URL, strip: MediaStrip, mode: Mode, title: String, look: Look) {
        self.file = file; self.strip = strip; self.mode = mode
        let video = !strip.frames.isEmpty
        track = Track(strip: strip, single: mode == .point)
        super.init(title: title, canvas: CGSize(width: 360, height: video ? 262 : 64), controls: true, look: look)
        track.frame = CGRect(x: canvas.minX, y: canvas.minY, width: canvas.width, height: 48)
        if mode == .gif { track.to = min(1, 5 / max(0.1, strip.seconds)) }
        if mode == .point { track.from = 0.5 }
        track.onChange = { [weak self] in self?.changed($0) }
        addSubview(track)
        if video {
            preview.frame = CGRect(x: canvas.minX, y: canvas.minY + 60, width: canvas.width, height: 200)
            preview.imageScaling = .scaleProportionallyUpOrDown
            preview.image = NSImage(cgImage: strip.frames[0], size: .zero)
            addSubview(preview)
        }
        label.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular); label.textColor = .secondaryLabelColor; label.alignment = .center
        label.frame = CGRect(x: 18, y: 52, width: bounds.width - 36, height: 17)
        addSubview(label)
        changed(track.from)
    }
    required init?(coder: NSCoder) { nil }

    private func changed(_ at: Double) {
        func time(_ s: Double) -> String { String(format: "%d:%04.1f", Int(s) / 60, s.truncatingRemainder(dividingBy: 60)) }
        switch mode {
        case .point: label.stringValue = time(from)
        case .range: label.stringValue = "\(time(from)) – \(time(to))  (\(time(to - from)))"
        case .gif:
            let bytes = Int(strip.gifFrame * max(1, (to - from) * 12))
            label.stringValue = "\(time(to - from))  ≈ \(bytes.formatted(.byteCount(style: .file)))"
        }
        guard !strip.frames.isEmpty else { return }
        wanted = at * strip.seconds
        load()
    }

    /// One frame at a time, always the newest asked for.
    private func load() {
        guard !asking, let time = wanted else { return }
        wanted = nil; asking = true
        let file = file
        Task { @MainActor [weak self] in
            let image = try? await MediaEdits.frame(file, at: time, width: 720)
            guard let self else { return }
            if let image { self.preview.image = NSImage(cgImage: image, size: .zero) }
            self.asking = false
            self.load()
        }
    }

    override func key(_ event: NSEvent) -> Bool {
        guard event.keyCode == 123 || event.keyCode == 124 else { return false }
        track.nudge((event.keyCode == 123 ? -0.1 : 0.1) / max(0.1, strip.seconds), end: event.modifierFlags.contains(.shift))
        return true
    }

    private final class Track: CanvasView {
        var from = 0.0 { didSet { needsDisplay = true } }
        var to = 1.0 { didSet { needsDisplay = true } }
        var onChange: (Double) -> Void = { _ in }
        private let strip: MediaStrip, single: Bool
        private var end = false
        init(strip: MediaStrip, single: Bool) { self.strip = strip; self.single = single; super.init(frame: .zero) }
        required init?(coder: NSCoder) { nil }
        private var least: Double { min(1, 0.1 / max(0.1, strip.seconds)) }

        func nudge(_ d: Double, end: Bool) { self.end = end && !single; set((self.end ? to : from) + d) }
        private func set(_ x: Double) {
            if single { from = max(least, min(1 - least, x)) }
            else if end { to = max(from + least, min(1, x)) } else { from = max(0, min(to - least, x)) }
            onChange(end ? to : from)
        }
        override func mouseDown(with event: NSEvent) {
            let x = Double(fraction(event).x)
            end = !single && abs(x - to) < abs(x - from)
            set(x)
        }
        override func mouseDragged(with event: NSEvent) { set(Double(fraction(event).x)) }

        override func draw(_ dirtyRect: NSRect) {
            NSBezierPath(roundedRect: bounds, xRadius: 8, yRadius: 8).addClip()
            NSColor.black.withAlphaComponent(0.25).setFill(); bounds.fill()
            let w = bounds.width / CGFloat(max(1, strip.frames.count))
            for (i, f) in strip.frames.enumerated() {
                let cell = CGRect(x: CGFloat(i) * w, y: 0, width: w, height: bounds.height)
                NSGraphicsContext.saveGraphicsState()
                NSBezierPath(rect: cell).addClip()
                let k = max(cell.width / CGFloat(f.width), cell.height / CGFloat(f.height)), s = CGSize(width: CGFloat(f.width) * k, height: CGFloat(f.height) * k)
                NSImage(cgImage: f, size: s).draw(in: CGRect(x: cell.midX - s.width / 2, y: cell.midY - s.height / 2, width: s.width, height: s.height), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
                NSGraphicsContext.restoreGraphicsState()
            }
            NSColor.controlAccentColor.setFill()
            for (i, p) in strip.peaks.enumerated() {
                let h = max(2, CGFloat(min(1, p)) * bounds.height * 0.9), step = bounds.width / CGFloat(strip.peaks.count)
                NSBezierPath(roundedRect: CGRect(x: CGFloat(i) * step, y: bounds.midY - h / 2, width: max(1, step - 1), height: h), xRadius: 1, yRadius: 1).fill()
            }
            let a = CGFloat(from) * bounds.width, b = CGFloat(to) * bounds.width
            if single {
                NSColor.systemYellow.setFill(); CGRect(x: a - 1.5, y: 0, width: 3, height: bounds.height).fill()
            } else {
                NSColor.black.withAlphaComponent(0.55).setFill()
                CGRect(x: 0, y: 0, width: a, height: bounds.height).fill(using: .sourceOver)
                CGRect(x: b, y: 0, width: bounds.width - b, height: bounds.height).fill(using: .sourceOver)
                NSColor.systemYellow.setFill()
                CGRect(x: a, y: 0, width: 5, height: bounds.height).fill(); CGRect(x: b - 5, y: 0, width: 5, height: bounds.height).fill()
                CGRect(x: a, y: 0, width: b - a, height: 2).fill(); CGRect(x: a, y: bounds.height - 2, width: b - a, height: 2).fill()
            }
        }
    }
}

// MARK: PDF pages

/// One page at a time, with buttons to turn them.
@MainActor
class PageEditor: EditorView {
    private(set) var page = 0
    let document: PDFDocument?
    fileprivate(set) var picture: CGImage?
    private let count = NSTextField(labelWithString: "")

    init(file: URL, title: String, hint: String, look: Look) {
        document = PDFDocument(url: file)
        var shape = document?.page(at: 0)?.bounds(for: .cropBox).size ?? CGSize(width: 612, height: 792)
        if (document?.page(at: 0)?.rotation ?? 0) % 180 != 0 { shape = CGSize(width: shape.height, height: shape.width) }
        super.init(title: title, canvas: Self.fit(shape, in: CGSize(width: 420, height: 460)), controls: true, look: look)
        let label = NSTextField(labelWithString: hint)
        label.font = .systemFont(ofSize: 11); label.textColor = .secondaryLabelColor; label.alignment = .center; label.lineBreakMode = .byTruncatingTail
        label.frame = CGRect(x: 18, y: 14, width: bounds.width - 36, height: 15)
        let side = CGFloat(76)
        label.frame = label.frame.insetBy(dx: side, dy: 0)
        addSubview(label)
        guard let n = document?.pageCount, n > 1 else { return }
        addControls([(String(localized: "Previous"), { [weak self] in self?.turn(-1) }), (String(localized: "Next"), { [weak self] in self?.turn(1) })])
        count.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular); count.alignment = .center
        count.frame = CGRect(x: 100, y: 52, width: bounds.width - 200, height: 16)
        addSubview(count)
    }
    required init?(coder: NSCoder) { nil }

    func turn(_ d: Int) {
        page = max(0, min((document?.pageCount ?? 1) - 1, page + d))
        picture = document?.page(at: page).flatMap { try? PDFEdits.image($0, scale: 1.5) }
        count.stringValue = "\(page + 1) / \(document?.pageCount ?? 1)"
        pageChanged()
    }
    func pageChanged() {}
    override func key(_ event: NSEvent) -> Bool {
        guard event.keyCode == 123 || event.keyCode == 124 else { return false }
        turn(event.keyCode == 123 ? -1 : 1)
        return true
    }
}

@MainActor
final class CoverEditor: PageEditor {
    private var covers: [(cover: PDFEdits.Cover, isOn: Bool)]
    var chosen: [PDFEdits.Cover] { covers.filter(\.isOn).map(\.cover) }
    private let area = Area()

    init(file: URL, covers: [PDFEdits.Cover], title: String, look: Look) {
        self.covers = covers.map { ($0, true) }
        super.init(file: file, title: title, hint: String(localized: "Click to uncover, drag to cover more"), look: look)
        area.owner = self
        area.frame = canvas
        addSubview(area)
        // Start where there is something to see.
        turn(covers.map(\.page).min() ?? 0)
    }
    required init?(coder: NSCoder) { nil }
    override func pageChanged() { area.needsDisplay = true }

    private final class Area: CanvasView {
        weak var owner: CoverEditor?
        private var start = CGPoint.zero, new: CGRect?
        override func draw(_ dirtyRect: NSRect) {
            guard let owner else { return }
            if let p = owner.picture { drawPicture(p) }
            for c in owner.covers where c.cover.page == owner.page {
                if c.isOn { NSColor.black.setFill(); points(c.cover.rect).fill() }
                else { NSColor.systemRed.setStroke(); NSBezierPath(rect: points(c.cover.rect)).stroke() }
            }
            if let new { NSColor.black.withAlphaComponent(0.7).setFill(); points(new).fill(using: .sourceOver) }
        }
        override func mouseDown(with event: NSEvent) { start = fraction(event); new = nil }
        override func mouseDragged(with event: NSEvent) {
            let p = fraction(event)
            new = CGRect(x: min(start.x, p.x), y: min(start.y, p.y), width: abs(p.x - start.x), height: abs(p.y - start.y)).intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
            needsDisplay = true
        }
        override func mouseUp(with event: NSEvent) {
            guard let owner else { return }
            if let new, new.width * bounds.width > 4, new.height * bounds.height > 4 {
                owner.covers.append((PDFEdits.Cover(page: owner.page, rect: new), true))
            } else if let i = owner.covers.lastIndex(where: { $0.cover.page == owner.page && $0.cover.rect.insetBy(dx: -0.005, dy: -0.005).contains(start) }) {
                owner.covers[i].isOn.toggle()
            }
            new = nil
            needsDisplay = true
        }
    }
}

/// The signature is kept on this Mac only.
enum Signature {
    static let shape: CGFloat = 320.0 / 130
    static var saved: [[CGPoint]]? {
        get { UserDefaults.standard.data(forKey: "signature").flatMap { try? JSONDecoder().decode([[CGPoint]].self, from: $0) } }
        set { UserDefaults.standard.set(newValue.flatMap { try? JSONEncoder().encode($0) }, forKey: "signature") }
    }
    static func draw(_ strokes: [[CGPoint]], in r: CGRect) {
        NSColor(srgbRed: 0.05, green: 0.08, blue: 0.3, alpha: 1).setStroke()
        for s in strokes {
            let path = NSBezierPath()
            path.lineWidth = max(1, r.width / 90); path.lineCapStyle = .round; path.lineJoinStyle = .round
            for (i, p) in s.enumerated() {
                let q = CGPoint(x: r.minX + p.x * r.width, y: r.minY + p.y * r.height)
                if i == 0 { path.move(to: q) } else { path.line(to: q) }
            }
            path.stroke()
        }
    }
}

@MainActor
final class SignaturePad: EditorView {
    var strokes: [[CGPoint]] { area.strokes }
    private let area = Area()
    init(title: String, look: Look) {
        super.init(title: title, canvas: CGSize(width: 320, height: 130), controls: true, look: look)
        area.frame = canvas
        addSubview(area)
        addControls([(String(localized: "Start Over"), { [weak self] in self?.area.strokes = [] })])
    }
    required init?(coder: NSCoder) { nil }

    private final class Area: CanvasView {
        var strokes: [[CGPoint]] = [] { didSet { needsDisplay = true } }
        override func draw(_ dirtyRect: NSRect) {
            NSColor.white.setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 10, yRadius: 10).fill()
            Signature.draw(strokes, in: bounds)
        }
        override func mouseDown(with event: NSEvent) { strokes.append([fraction(event)]) }
        override func mouseDragged(with event: NSEvent) {
            let p = fraction(event)
            strokes[strokes.count - 1].append(CGPoint(x: max(0, min(1, p.x)), y: max(0, min(1, p.y))))
        }
    }
}

@MainActor
final class SignEditor: PageEditor {
    /// Where the signature goes, in fractions of the page.
    private(set) var rect: CGRect
    private let area = Area()
    fileprivate let strokes: [[CGPoint]]

    init(file: URL, strokes: [[CGPoint]], title: String, look: Look) {
        self.strokes = strokes
        rect = CGRect(x: 0.55, y: 0.78, width: 0.32, height: 0.1)
        super.init(file: file, title: title, hint: String(localized: "Drag it into place"), look: look)
        area.owner = self
        area.frame = canvas
        rect.size.height = rect.width * canvas.width / Signature.shape / canvas.height
        addSubview(area)
        turn((document?.pageCount ?? 1) - 1) // Usually the last page.
    }
    required init?(coder: NSCoder) { nil }
    override func pageChanged() { area.needsDisplay = true }

    private final class Area: CanvasView {
        weak var owner: SignEditor?
        private var last = CGPoint.zero, sizing = false
        override func draw(_ dirtyRect: NSRect) {
            guard let owner else { return }
            if let p = owner.picture { drawPicture(p) }
            let r = points(owner.rect)
            Signature.draw(owner.strokes, in: r)
            NSColor.controlAccentColor.setStroke(); NSColor.controlAccentColor.setFill()
            NSBezierPath(rect: r).stroke()
            NSBezierPath(ovalIn: CGRect(x: r.maxX - 5, y: r.maxY - 5, width: 10, height: 10)).fill()
        }
        override func mouseDown(with event: NSEvent) {
            guard let owner else { return }
            last = fraction(event)
            sizing = abs(last.x - owner.rect.maxX) * bounds.width < 14 && abs(last.y - owner.rect.maxY) * bounds.height < 14
        }
        override func mouseDragged(with event: NSEvent) {
            guard let owner else { return }
            let p = fraction(event)
            if sizing {
                owner.rect.size.width = max(0.08, min(1 - owner.rect.minX, p.x - owner.rect.minX))
                owner.rect.size.height = owner.rect.width * bounds.width / Signature.shape / bounds.height
            } else {
                owner.rect.origin.x = max(0, min(1 - owner.rect.width, owner.rect.minX + p.x - last.x))
                owner.rect.origin.y = max(0, min(1 - owner.rect.height, owner.rect.minY + p.y - last.y))
            }
            last = p
            needsDisplay = true
        }
    }
}

@MainActor
final class ColorEditor: EditorView {
    var color: NSColor { well.color }
    private let well = NSColorWell(style: .expanded)
    init(title: String, look: Look) {
        super.init(title: title, canvas: CGSize(width: 220, height: 40), controls: false, look: look)
        well.frame = canvas.insetBy(dx: 0, dy: 6)
        well.color = .systemTeal
        addSubview(well)
        NSColorPanel.shared.hidesOnDeactivate = false
        NSColorPanel.shared.level = .popUpMenu
    }
    required init?(coder: NSCoder) { nil }
}
