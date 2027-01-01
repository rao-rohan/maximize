import AppKit
import PDFKit
import SnapCore
import UniformTypeIdentifiers

extension FileKind {
    init(_ url: URL) {
        let type = UTType(filenameExtension: url.pathExtension) ?? .data
        if FinderItem.isFolder(url) { self = .other }
        else if type.conforms(to: .pdf) { self = .pdf }
        else if type.conforms(to: .image), !type.conforms(to: .svg) { self = .photo }
        else if type.conforms(to: .movie) { self = .video }
        else if type.conforms(to: .audio) { self = .audio }
        else if type.conforms(to: .zip) { self = .zip }
        else if Scripts.writer(for: url) != nil { self = .document }
        else { self = .other }
    }
}

extension EditTool {
    var title: String {
        switch self {
        case .smaller: String(localized: "Make Smaller")
        case .convert: String(localized: "Convert…")
        case .removeBackground: String(localized: "Cut Out Subject")
        case .addBackground: String(localized: "New Background…")
        case .shareSafely: String(localized: "Hide Private Details")
        case .resize: String(localized: "Resize…")
        case .crop: String(localized: "Crop…")
        case .collage: String(localized: "Collage…")
        case .makePDF: String(localized: "Save as PDF")
        case .copyText: String(localized: "Copy Text")
        case .trim: String(localized: "Trim…")
        case .gif: String(localized: "Animated GIF…")
        case .soundOnly: String(localized: "Extract Audio")
        case .removeSound: String(localized: "Mute")
        case .speed: String(localized: "Change Speed…")
        case .split: String(localized: "Split…")
        case .saveFrames: String(localized: "Export Stills…")
        case .join: String(localized: "Join Together")
        case .toSize: String(localized: "Fit to a Size…")
        case .combine: String(localized: "Merge into One")
        case .pickPages: String(localized: "Extract Pages…")
        case .copyAllText: String(localized: "Copy All Text")
        case .sign: String(localized: "Sign…")
        case .password: String(localized: "Lock with Password…")
        case .pageNumbers: String(localized: "Number Pages")
        case .pagesToImages: String(localized: "Pages as Images")
        case .searchable: String(localized: "Recognize Text")
        case .rename: String(localized: "Rename…")
        case .duplicate: String(localized: "Duplicate")
        case .zip: String(localized: "Compress to Zip")
        case .expand: String(localized: "Expand")
        case .copyPath: String(localized: "Copy Path")
        case .share: String(localized: "Share…")
        }
    }
    var symbol: String {
        switch self {
        case .smaller, .toSize: "arrow.down.right.and.arrow.up.left"
        case .convert: "arrow.triangle.2.circlepath"
        case .removeBackground: "person.crop.rectangle"
        case .addBackground: "photo.artframe"
        case .shareSafely: "eye.slash"
        case .resize: "arrow.up.left.and.arrow.down.right"
        case .crop: "crop"
        case .collage: "square.grid.2x2"
        case .makePDF: "doc.richtext"
        case .copyText, .copyAllText: "text.quote"
        case .trim: "scissors"
        case .gif: "photo.stack"
        case .soundOnly: "waveform"
        case .removeSound: "speaker.slash"
        case .speed: "speedometer"
        case .split: "square.split.2x1"
        case .saveFrames: "film"
        case .join, .combine: "plus.square.on.square"
        case .pickPages: "doc.on.doc"
        case .sign: "signature"
        case .password: "lock"
        case .pageNumbers: "number"
        case .pagesToImages: "photo.on.rectangle"
        case .searchable: "text.viewfinder"
        case .rename: "pencil"
        case .duplicate: "plus.rectangle.on.rectangle"
        case .zip, .expand: "doc.zipper"
        case .copyPath: "link"
        case .share: "square.and.arrow.up"
        }
    }
}

/// What an edit left behind.
enum EditResult: Sendable { case files([URL]), text(String), renamed(from: URL, to: URL) }

/// What can be done to a file, beside the file.
@MainActor
final class EditPanel: NSObject, NSSharingServicePickerDelegate {
    var preferences = Preferences()
    private var panel: MorphPanel?
    private var drop: Drop?
    private var page: NSView?
    private var files: [URL] = []
    private var kind = FileKind.other
    private var anchor = CGRect.zero, area = CGRect.zero
    private var lighter: Task<(data: Data, type: UTType)?, Never>?
    private var rings: [ProgressRing] = []
    private var sharing: NSSharingServicePicker?
    private var onChange: ([URL]) -> Void = { _ in }
    private var onClose: () -> Void = {}
    private var space: ScreenSpace { ScreenSpace(primaryHeight: NSScreen.screens.first?.frame.height ?? 0) }
    private var look: Look { preferences.look }
    private var file: URL { files[0] }
    var isOpen: Bool { panel != nil }

    // MARK: Opening

    /// - Parameters:
    ///   - onChange: told which files an edit made, renamed or took away again.
    ///   - onClose: called once the panel is gone, before the edit itself is done.
    func open(_ urls: [URL], beside frame: CGRect, onChange: @escaping ([URL]) -> Void = { _ in }, onClose: @escaping () -> Void = {}) {
        close()
        guard let first = urls.first, let screen = NSScreen.screens.first(where: { space.flip($0.frame).contains(CGPoint(x: frame.midX, y: frame.midY)) }) ?? NSScreen.main else { return }
        files = urls
        self.onChange = onChange; self.onClose = onClose
        let kinds = Set(urls.map { FileKind($0) })
        kind = kinds.count == 1 ? FileKind(first) : .other
        anchor = frame; area = space.flip(screen.visibleFrame).insetBy(dx: 8, dy: 8)
        let panel = MorphPanel(screen: screen)
        self.panel = panel
        if kind == .photo, urls.count == 1 {
            lighter = Task.detached(priority: .userInitiated) { try? PhotoEdits.smaller(first) }
        }
        tools()
    }

    func close() {
        lighter = nil; sharing = nil
        NSColorPanel.sharedColorPanelExists ? NSColorPanel.shared.orderOut(nil) : ()
        guard let panel else { return }
        let end = panel.local(CGRect(x: anchor.midX - 10, y: anchor.midY - 10, width: 20, height: 20), space)
        panel.tuck { _ in end }
        self.panel = nil; drop = nil; page = nil
        onClose()
    }

    func pointerMoved(_ p: CGPoint) {
        panel?.pointer(at: p, space)
        rings.forEach { $0.pointerMoved(p, space) }
    }
    func pressed(_ p: CGPoint) {
        if isOpen, !claims(p) { close() }
    }
    /// Whether a click there is for this panel, or for something it has opened.
    func claims(_ p: CGPoint) -> Bool {
        guard let panel, let drop else { return false }
        if sharing != nil || (NSColorPanel.sharedColorPanelExists && NSColorPanel.shared.isVisible) { return true }
        return space.flip(drop.goal.offsetBy(dx: panel.frame.minX, dy: panel.frame.minY)).contains(p)
    }

    /// Swaps what the drop holds and lets it spring to the new size.
    private func show(_ view: NSView, keys: @escaping (NSEvent) -> Bool, focus: NSView? = nil) {
        guard let panel else { return }
        let size = view.frame.size
        var r = CGRect(x: anchor.maxX + 10, y: anchor.midY - 60, width: size.width, height: size.height)
        if r.maxX > area.maxX { r.origin.x = anchor.minX - 10 - size.width }
        r.origin.x = max(area.minX, min(r.minX, area.maxX - size.width))
        r.origin.y = max(area.minY, min(r.minY, area.maxY - size.height))
        let to = panel.local(r, space)
        page?.removeFromSuperview()
        page = view
        if let drop { drop.resize(to: to); panel.wake() } else {
            let start = CGRect(x: anchor.midX - 12, y: anchor.midY - 12, width: 24, height: 24)
            let new = Drop(look: look, radius: 20, from: panel.local(start, space), to: to)
            drop = new
            panel.add([new])
        }
        drop?.body.addSubview(view)
        panel.onKey = { [weak self] event in
            // Without a menu bar, the usual text shortcuts need a hand.
            if event.modifierFlags.contains(.command) { return Self.editingShortcut(event) }
            if keys(event) { return true }
            if event.keyCode == 53 { self?.tools(); return true }
            return false
        }
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion { drop?.jump() }
        panel.makeFirstResponder(focus)
        panel.pointer(at: Pointer.location, space)
    }

    static func editingShortcut(_ event: NSEvent) -> Bool {
        let action: Selector? = switch event.charactersIgnoringModifiers {
        case "v": #selector(NSText.paste(_:))
        case "c": #selector(NSText.copy(_:))
        case "x": #selector(NSText.cut(_:))
        case "a": #selector(NSText.selectAll(_:))
        default: nil
        }
        return action.map { NSApp.sendAction($0, to: nil, from: nil) } ?? false
    }

    // MARK: Pages

    private struct Entry { let title: String; var symbol = "circle"; var detail: String?; let run: @MainActor () -> Void }

    private var name: String { files.count == 1 ? file.lastPathComponent : String(localized: "\(files.count) items") }

    private func tools(all: Bool = false) {
        let last = (UserDefaults.standard.dictionary(forKey: "lastTools")?[kind.rawValue] as? String).flatMap(EditTool.init)
        let tools = EditTool.order(EditTool.available(for: kind, count: files.count), lastUsed: last)
        let entries = tools.map { tool in Entry(title: tool.title, symbol: tool.symbol) { [weak self] in self?.choose(tool) } }
        let view = list(name, entries, first: all || tools.count <= 7 ? entries.count : 6) { [weak self] in self?.close() }
        guard let lighter, let i = tools.firstIndex(of: .smaller) else { return }
        let before = size(file)
        Task { @MainActor [weak view] in
            guard let result = await lighter.value else { view?.setDetail(i, String(localized: "Already small")); return }
            view?.setDetail(i, "\(before.formatted(.byteCount(style: .file))) → \(result.data.count.formatted(.byteCount(style: .file)))")
        }
    }

    @discardableResult
    private func list(_ title: String, _ entries: [Entry], first: Int? = nil, back: (() -> Void)? = nil) -> EditList {
        let view = EditList(title: title, rows: entries.map { ($0.title, $0.symbol, $0.detail) }, first: first ?? entries.count, look: look)
        view.onChoose = { entries[$0].run() }
        view.onResize = { [weak self, weak view] in
            guard let self, let view, let drop = self.drop, let panel = self.panel else { return }
            var r = drop.goal
            let top = r.maxY
            r.size = view.frame.size
            r.origin.y = max(panel.local(self.area, self.space).minY, top - r.height)
            drop.resize(to: r); panel.wake()
        }
        show(view, keys: { event in
            if event.keyCode == 53, view.query.isEmpty, let back { back(); return true }
            return view.key(event)
        })
        return view
    }

    /// One line to fill in.
    private func ask(_ question: String, value: String = "", secure: Bool = false, _ done: @escaping @MainActor (String) -> Bool) {
        let view = NSView(frame: CGRect(x: 0, y: 0, width: 280, height: 84))
        let label = NSTextField(labelWithString: question)
        label.font = look.titleFont(13); label.lineBreakMode = .byTruncatingMiddle
        label.frame = CGRect(x: 18, y: 54, width: 244, height: 18)
        let field = secure ? NSSecureTextField(string: value) : NSTextField(string: value)
        field.frame = CGRect(x: 16, y: 18, width: 248, height: 26)
        field.font = .systemFont(ofSize: 14); field.bezelStyle = .roundedBezel
        field.setAccessibilityLabel(question)
        [label, field].forEach(view.addSubview)
        show(view, keys: { event in
            guard event.keyCode == 36 || event.keyCode == 76 else { return false }
            let text = field.stringValue.trimmingCharacters(in: .whitespaces)
            if text.isEmpty || !done(text) { NSSound.beep() }
            return true
        }, focus: field)
        field.selectText(nil)
    }

    private func editor(_ view: EditorView) {
        view.onCancel = { [weak self] in self?.tools() }
        show(view, keys: { [weak view] event in
            switch event.keyCode {
            case 36, 76: view?.finish(); return true
            default: return view?.key(event) ?? false
            }
        })
    }

    private func size(_ url: URL) -> Int { (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0 }

    // MARK: Tools

    private func choose(_ tool: EditTool) {
        var last = UserDefaults.standard.dictionary(forKey: "lastTools") ?? [:]
        last[kind.rawValue] = tool.rawValue
        UserDefaults.standard.set(last, forKey: "lastTools")
        let files = files, file = file

        func each(_ work: @escaping @Sendable (URL) async throws -> URL) {
            run(tool) {
                var made: [URL] = []
                for f in files {
                    try Task.checkCancellation()
                    do { made.append(try await work(f)) } catch EditError.nothingFound where files.count > 1 { continue }
                }
                guard !made.isEmpty else { throw EditError.nothingFound }
                return .files(made)
            }
        }
        func options(_ entries: [(String, @Sendable (URL) async throws -> URL)]) {
            list(tool.title.trimmingCharacters(in: ["…"]), entries.map { title, work in Entry(title: title, symbol: tool.symbol) { each(work) } })
        }

        switch (tool, kind) {
        case (.smaller, .photo):
            if files.count == 1, let lighter {
                run(tool) {
                    guard let r = await lighter.value else { throw EditError.nothingFound }
                    let own = UTType(filenameExtension: file.pathExtension)
                    let to = EditOutput.url(for: file, String(localized: "smaller"), ext: r.type == own ? file.pathExtension : r.type == .jpeg ? "jpg" : "heic")
                    try r.data.write(to: to, options: .withoutOverwriting)
                    return .files([to])
                }
            } else {
                each { f in
                    let r = try PhotoEdits.smaller(f)
                    let to = EditOutput.url(for: f, String(localized: "smaller"), ext: r.type == .jpeg ? "jpg" : "heic")
                    try r.data.write(to: to, options: .withoutOverwriting)
                    return to
                }
            }
        case (.smaller, .pdf): each { try PDFEdits.smaller($0) }
        case (.smaller, _): each { try await MediaEdits.smaller($0) }
        case (.convert, .photo):
            let types: [(String, UTType?)] = [("JPG", .jpeg), ("PNG", .png), ("HEIC", .heic), ("AVIF", UTType("public.avif"))]
            options(types.compactMap { name, type in
                guard let type, PhotoEdits.canWrite(type) else { return nil }
                return (name, { try PhotoEdits.save(PhotoEdits.load($0), like: $0, "", type: type) })
            })
        case (.convert, .audio): options([("M4A", { try await MediaEdits.m4a($0) }), ("WAV", { try MediaEdits.wav($0) })])
        case (.convert, _): options([("MP4", { try await MediaEdits.convert($0, mov: false) }), ("MOV", { try await MediaEdits.convert($0, mov: true) })])
        case (.removeBackground, _): each { try PhotoEdits.save(PhotoEdits.subject(PhotoEdits.load($0)), like: $0, String(localized: "cut out"), type: .png) }
        case (.addBackground, _): backgrounds(each)
        case (.shareSafely, .photo): each { try PhotoEdits.shareSafely($0).url }
        case (.shareSafely, _):
            if files.count > 1 { each { try PDFEdits.covered($0, PDFEdits.covers($0)) } } else { covers() }
        case (.resize, _):
            var sizes: [(String, @Sendable (URL) async throws -> URL)] = [(String(localized: "Half the size"), { try PhotoEdits.resize($0, longSide: nil) })]
            for side in [2048, 1080, 512] { sizes.append((String(localized: "\(side) pixels"), { try PhotoEdits.resize($0, longSide: side) })) }
            options(sizes)
        case (.crop, _): crop()
        case (.collage, _):
            list(String(localized: "Collage"), [
                Entry(title: String(localized: "Grid"), symbol: "square.grid.2x2") { [weak self] in self?.run(tool) { .files([try PhotoEdits.collage(files, row: false)]) } },
                Entry(title: String(localized: "Row"), symbol: "rectangle.split.3x1") { [weak self] in self?.run(tool) { .files([try PhotoEdits.collage(files, row: true)]) } },
            ])
        case (.makePDF, .document): each { try await Scripts.pdf(of: $0) }
        case (.makePDF, _): run(tool) { .files([try PhotoEdits.pdf(files)]) }
        case (.copyText, _): run(tool) { .text(try files.map { try PhotoEdits.text(in: PhotoEdits.load($0)) }.joined(separator: "\n\n")) }
        case (.copyAllText, _): run(tool) { .text(try files.map(PDFEdits.text).joined(separator: "\n\n")) }
        case (.trim, _): timeline(.range, String(localized: "Trim")) { a, b in .files([try await MediaEdits.trim(file, from: a, to: b)]) }
        case (.gif, _): timeline(.gif, "GIF") { a, b in .files([try await MediaEdits.gif(file, from: a, to: b)]) }
        case (.soundOnly, _): each { try await MediaEdits.soundOnly($0) }
        case (.removeSound, _): each { try await MediaEdits.silent($0) }
        case (.speed, _): options([0.5, 1.5, 2].map { rate in ("\(rate.formatted())×", { try await MediaEdits.speed($0, rate) }) })
        case (.split, .pdf):
            let count = PDFDocument(url: file)?.pageCount ?? 0
            list(String(localized: "Split"), [
                Entry(title: String(localized: "Every page on its own"), symbol: "doc.on.doc") { [weak self] in self?.run(tool) { .files(try PDFEdits.split(file, inTwoAfter: nil)) } },
                Entry(title: String(localized: "In two…"), symbol: "square.split.2x1") { [weak self] in
                    self?.ask(String(localized: "Last page of the first part (1–\(max(1, count - 1)))"), value: "\(max(1, count / 2))") { text in
                        guard let n = Int(text), n >= 1, n < count else { return false }
                        self?.run(tool) { .files(try PDFEdits.split(file, inTwoAfter: n)) }
                        return true
                    }
                },
            ])
        case (.split, _): timeline(.point, String(localized: "Split")) { a, _ in .files(try await MediaEdits.split(file, at: a)) }
        case (.saveFrames, _):
            list(String(localized: "Stills"), [
                Entry(title: String(localized: "One every second"), symbol: tool.symbol) { [weak self] in self?.run(tool) { .files(try await Self.flat(files) { try await MediaEdits.frames($0, everySecond: true) }) } },
                Entry(title: String(localized: "Ten in all"), symbol: tool.symbol) { [weak self] in self?.run(tool) { .files(try await Self.flat(files) { try await MediaEdits.frames($0, everySecond: false) }) } },
            ])
        case (.join, _): run(tool) { .files([try await MediaEdits.join(files)]) }
        case (.toSize, _):
            list(String(localized: "Fit to a Size"), [25, 10, 5, 1].map { mb in
                Entry(title: "\(mb) MB", symbol: tool.symbol) { each { try await MediaEdits.toSize($0, bytes: Double(mb) * 1_000_000) } }
            } + [Entry(title: String(localized: "Other…"), symbol: "ellipsis") { [weak self] in
                self?.ask(String(localized: "Largest size in MB")) { text in
                    guard let mb = Double(text.replacingOccurrences(of: ",", with: ".")), mb > 0 else { return false }
                    each { try await MediaEdits.toSize($0, bytes: mb * 1_000_000) }
                    return true
                }
            }])
        case (.combine, _): run(tool) { .files([try PDFEdits.combine(files)]) }
        case (.pickPages, _):
            let count = PDFDocument(url: file)?.pageCount ?? 0
            ask(String(localized: "Pages to keep, such as 1-3, 5 (of \(count))")) { [weak self] text in
                guard let pages = PageRanges.parse(text, count: count) else { return false }
                self?.run(tool) { .files([try PDFEdits.pages(file, pages, String(localized: "pages"))]) }
                return true
            }
        case (.sign, _): sign()
        case (.password, _):
            ask(String(localized: "Password for the copy"), secure: true) { word in
                each { try PDFEdits.protected($0, password: word) }
                return true
            }
        case (.pageNumbers, _): each { try PDFEdits.numbered($0) }
        case (.pagesToImages, _): run(tool) { .files(try files.flatMap(PDFEdits.images)) }
        case (.searchable, _): each { try PDFEdits.searchable($0) }
        case (.rename, _):
            let ext = file.pathExtension
            ask(String(localized: "New name"), value: FinderItem.isFolder(file) ? file.lastPathComponent : file.deletingPathExtension().lastPathComponent) { [weak self] text in
                guard !text.contains("/"), !text.hasPrefix(".") else { return false }
                let full = ext.isEmpty || FinderItem.isFolder(file) ? text : "\(text).\(ext)"
                let to = file.deletingLastPathComponent().appendingPathComponent(full)
                // Changing only upper and lower case is the same file on most disks.
                let same = to.path.lowercased() == file.path.lowercased()
                guard to != file, same || !FileManager.default.fileExists(atPath: to.path) else { return false }
                self?.run(tool) { try FileManager.default.moveItem(at: file, to: to); return .renamed(from: file, to: to) }
                return true
            }
        case (.duplicate, _):
            each { f in
                let to = EditOutput.url(for: f, String(localized: "copy"))
                try FileManager.default.copyItem(at: f, to: to)
                return to
            }
        case (.zip, _): run(tool) { .files([try await Archives.zip(files)]) }
        case (.expand, _): each { try await Archives.expand($0) }
        case (.copyPath, _): run(tool) { .text(files.map(\.path).joined(separator: "\n")) }
        case (.share, _): share()
        }
    }

    nonisolated private static func flat(_ files: [URL], _ work: (URL) async throws -> [URL]) async throws -> [URL] {
        var all: [URL] = []
        for f in files { all += try await work(f) }
        return all
    }

    private func backgrounds(_ each: @escaping (@escaping @Sendable (URL) async throws -> URL) -> Void) {
        func fill(_ title: String, _ white: CGFloat) -> Entry {
            Entry(title: title, symbol: "circle.fill") { each { try PhotoEdits.withBackground($0, .color(CGColor(gray: white, alpha: 1))) } }
        }
        list(String(localized: "Background"), [
            fill(String(localized: "White"), 1), fill(String(localized: "Gray"), 0.55), fill(String(localized: "Black"), 0),
            Entry(title: String(localized: "Its own, blurred"), symbol: "drop") { each { try PhotoEdits.withBackground($0, .blur) } },
            Entry(title: String(localized: "Color…"), symbol: "paintpalette") { [weak self] in
                let view = ColorEditor(title: String(localized: "Color"), look: self?.look ?? .solid)
                view.onDone = { [weak view] in
                    let c = (view?.color.usingColorSpace(.sRGB) ?? .white)
                    let parts = (c.redComponent, c.greenComponent, c.blueComponent)
                    each { try PhotoEdits.withBackground($0, .color(CGColor(srgbRed: parts.0, green: parts.1, blue: parts.2, alpha: 1))) }
                }
                self?.editor(view)
            },
        ])
    }

    /// Reads something in the background, then shows an editor for it, unless the panel moved on.
    private func prepare<T: Sendable>(_ load: @escaping @Sendable () async throws -> T, _ make: @escaping @MainActor (T) -> EditorView) {
        let mine = panel, before = page
        Task { @MainActor in
            guard let value = try? await Task.detached(priority: .userInitiated, operation: load).value else {
                if panel === mine { fail(.crop, EditError.unreadable); close() }
                return
            }
            guard panel === mine, panel != nil, page === before else { return }
            editor(make(value))
        }
    }

    private func crop() {
        let file = file, video = kind == .video, look = look
        prepare({ video ? try await MediaEdits.frame(file, at: MediaEdits.seconds(file) / 2) : try PhotoEdits.load(file) }) { [weak self] image in
            let view = CropEditor(image: image, title: String(localized: "Crop"), look: look)
            view.onDone = { [weak view] in
                guard let box = view?.box.pixels(even: video) else { return }
                self?.run(.crop) { .files([video ? try await MediaEdits.crop(file, box) : try PhotoEdits.crop(file, box)]) }
            }
            return view
        }
    }

    private func timeline(_ mode: TimelineEditor.Mode, _ title: String, _ work: @escaping @Sendable (Double, Double) async throws -> EditResult) {
        let file = file, look = look, tool: EditTool = mode == .gif ? .gif : mode == .point ? .split : .trim
        prepare({ try await MediaEdits.strip(file) }) { [weak self] strip in
            let view = TimelineEditor(file: file, strip: strip, mode: mode, title: title, look: look)
            view.onDone = { [weak view] in
                guard let view else { return }
                let a = view.from, b = view.to
                self?.run(tool) { try await work(a, b) }
            }
            return view
        }
    }

    private func covers() {
        let file = file, look = look
        prepare({ try PDFEdits.covers(file) }) { [weak self] found in
            let view = CoverEditor(file: file, covers: found, title: String(localized: "Hide Private Details"), look: look)
            view.onDone = { [weak view] in
                let chosen = view?.chosen ?? []
                self?.run(.shareSafely) { .files([try PDFEdits.covered(file, chosen)]) }
            }
            return view
        }
    }

    private func sign() {
        guard let signature = Signature.saved else {
            let pad = SignaturePad(title: String(localized: "Draw your signature"), look: look)
            pad.onDone = { [weak self, weak pad] in
                guard let strokes = pad?.strokes, !strokes.isEmpty else { NSSound.beep(); return }
                Signature.saved = strokes
                self?.sign()
            }
            editor(pad)
            return
        }
        let file = file
        let view = SignEditor(file: file, strokes: signature, title: String(localized: "Sign"), look: look)
        view.onDone = { [weak self, weak view] in
            guard let view else { return }
            let page = view.page, rect = view.rect
            self?.run(.sign) { .files([try PDFEdits.signed(file, page: page, strokes: signature, in: rect)]) }
        }
        editor(view)
    }

    private func share() {
        guard let page else { return }
        let picker = NSSharingServicePicker(items: files)
        picker.delegate = self
        sharing = picker
        picker.show(relativeTo: page.bounds, of: page, preferredEdge: .maxX)
    }
    nonisolated func sharingServicePicker(_ picker: NSSharingServicePicker, didChoose service: NSSharingService?) {
        let chose = service != nil
        MainActor.assumeIsolated { sharing = nil; if chose { close() } }
    }

    // MARK: Doing it

    private func run(_ tool: EditTool, _ work: @escaping @Sendable () async throws -> EditResult) {
        let ring = ProgressRing(at: anchor, look: look), name = name, changed = onChange
        close()
        rings.append(ring)
        let job = Task.detached(priority: .userInitiated) {
            try await MediaEdits.$report.withValue({ p in Task { @MainActor in ring.value = p } }) { try await work() }
        }
        ring.onStop = { job.cancel() }
        Task { @MainActor in
            let result = await job.result
            ring.finish()
            rings.removeAll { $0 === ring }
            switch result {
            case .success(let r): tell(r, changed)
            case .failure(let error):
                if job.isCancelled { Note.show(String(localized: "Stopped"), look: look, seconds: 2) } else { fail(tool, error, name) }
            }
        }
    }

    private func tell(_ result: EditResult, _ changed: @escaping ([URL]) -> Void) {
        switch result {
        case .files(let made):
            guard let first = made.first else { return }
            changed(made)
            let text = made.count == 1 ? String(localized: "Made “\(first.lastPathComponent)”") : String(localized: "Made \(made.count) files")
            Note.show(text, look: look, actions: [
                (String(localized: "Undo"), { made.forEach { try? FileManager.default.trashItem(at: $0, resultingItemURL: nil) }; changed(made) }),
                (String(localized: "Show in Finder"), { NSWorkspace.shared.activateFileViewerSelecting(made) }),
            ], seconds: 7)
        case .text(let text):
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { Note.show(String(localized: "No text found"), look: look, seconds: 3); return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            Note.show(String(localized: "Copied"), look: look, seconds: 3)
        case .renamed(let from, let to):
            changed([from, to])
            Note.show(String(localized: "Renamed to “\(to.lastPathComponent)”"), look: look, actions: [(String(localized: "Undo"), {
                if !FileManager.default.fileExists(atPath: from.path) { try? FileManager.default.moveItem(at: to, to: from) }
                changed([from, to])
            })], seconds: 7)
        }
    }

    private func fail(_ tool: EditTool, _ error: any Error, _ name: String = "") {
        let text: String
        if case EditError.nothingFound = error {
            text = switch tool {
            case .smaller: String(localized: "It’s already about as small as it gets")
            case .removeBackground, .addBackground: String(localized: "No clear subject in this picture")
            case .soundOnly: String(localized: "There’s no sound in it")
            case .toSize: String(localized: "It can’t be made that small")
            case .resize: String(localized: "It’s already that size or smaller")
            default: String(localized: "There was nothing to do")
            }
        } else { text = String(localized: "That didn’t work with “\(name)”") }
        Log.note("edit \(tool.rawValue) failed: \((error as NSError).domain) \((error as NSError).code)")
        Note.show(text, look: look, seconds: 4)
    }
}

/// A ring over a file while its new version is being made. Click it to stop.
@MainActor
final class ProgressRing {
    var onStop: () -> Void = {}
    var value = 0.0 { didSet { view.value = value } }
    private var panel: MorphPanel?
    private let view = RingView(frame: CGRect(x: 0, y: 0, width: 44, height: 44))
    private var wait: Task<Void, Never>?
    private var end = CGRect.zero

    init(at frame: CGRect, look: Look) {
        // Quick edits never show it.
        wait = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(450))
            guard let self, !Task.isCancelled else { return }
            let space = ScreenSpace(primaryHeight: NSScreen.screens.first?.frame.height ?? 0)
            guard let screen = NSScreen.screens.first(where: { space.flip($0.frame).contains(CGPoint(x: frame.midX, y: frame.midY)) }) ?? NSScreen.main else { return }
            let panel = MorphPanel(screen: screen)
            panel.takesKeyboard = false
            self.panel = panel
            let r = CGRect(x: frame.midX - 22, y: frame.midY - 22, width: 44, height: 44)
            self.end = panel.local(r.insetBy(dx: 14, dy: 14), space)
            let drop = Drop(look: look, radius: 22, from: self.end, to: panel.local(r, space))
            self.view.onPress = { [weak self] in self?.onStop() }
            drop.body.addSubview(self.view)
            panel.add([drop])
            panel.pointer(at: Pointer.location, space)
        }
    }
    func pointerMoved(_ p: CGPoint, _ space: ScreenSpace) { panel?.pointer(at: p, space) }
    func finish() {
        wait?.cancel()
        let end = end
        panel?.tuck { _ in end }
        panel = nil
    }

    private final class RingView: NSView {
        var onPress: () -> Void = {}
        var value = 0.0 { didSet { needsDisplay = true } }
        override init(frame: NSRect) {
            super.init(frame: frame)
            setAccessibilityElement(true); setAccessibilityRole(.button); setAccessibilityLabel(String(localized: "Stop"))
        }
        required init?(coder: NSCoder) { nil }
        override func draw(_ dirtyRect: NSRect) {
            let c = CGPoint(x: bounds.midX, y: bounds.midY)
            let track = NSBezierPath(ovalIn: CGRect(x: c.x - 12, y: c.y - 12, width: 24, height: 24))
            track.lineWidth = 3.5
            NSColor.labelColor.withAlphaComponent(0.18).setStroke(); track.stroke()
            let arc = NSBezierPath()
            // Some work can't say how far it is, so a little always shows.
            arc.appendArc(withCenter: c, radius: 12, startAngle: 90, endAngle: 90 - 360 * max(0.08, min(1, value)), clockwise: true)
            arc.lineWidth = 3.5; arc.lineCapStyle = .round
            NSColor.controlAccentColor.setStroke(); arc.stroke()
            NSColor.labelColor.withAlphaComponent(0.7).setFill()
            NSBezierPath(roundedRect: CGRect(x: c.x - 3.5, y: c.y - 3.5, width: 7, height: 7), xRadius: 1.5, yRadius: 1.5).fill()
        }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func mouseUp(with event: NSEvent) { onPress() }
        override func accessibilityPerformPress() -> Bool { onPress(); return true }
    }
}

/// Rows to choose from, by pointer, arrows or typing.
@MainActor
final class EditList: NSView {
    var onChoose: (Int) -> Void = { _ in }
    var onResize: () -> Void = {}
    private(set) var query = "" { didSet { rebuild(); onResize() } }
    private let title: String, look: Look
    private var rows: [(title: String, symbol: String, detail: String?)]
    private var first: Int
    private var shown: [Int] = [] // Row numbers; -1 is More.
    private var views: [RowView] = []
    private var selected = 0 { didSet { for (i, v) in views.enumerated() { v.isLit = i == selected } } }
    private let head = NSTextField(labelWithString: "")
    private static let width: CGFloat = 268, rowHeight: CGFloat = 30

    init(title: String, rows: [(String, String, String?)], first: Int, look: Look) {
        self.title = title; self.rows = rows.map { ($0.0, $0.1, $0.2) }; self.first = first; self.look = look
        super.init(frame: .zero)
        head.font = look.titleFont(12, .semibold); head.textColor = .secondaryLabelColor; head.lineBreakMode = .byTruncatingMiddle
        addSubview(head)
        rebuild()
    }
    required init?(coder: NSCoder) { nil }

    func setDetail(_ row: Int, _ text: String) {
        rows[row].detail = text
        if let i = shown.firstIndex(of: row) { views[i].detail = text }
    }

    private func rebuild() {
        views.forEach { $0.removeFromSuperview() }
        if query.isEmpty { shown = Array(0..<min(first, rows.count)) + (first < rows.count ? [-1] : []) }
        else { shown = rows.indices.filter { TextMatch.matches(query, rows[$0].title) } }
        let height = 40 + CGFloat(max(1, shown.count)) * Self.rowHeight + 8
        frame.size = CGSize(width: Self.width, height: height)
        head.stringValue = query.isEmpty ? title : shown.isEmpty ? String(localized: "\(query): nothing matches") : query
        head.frame = CGRect(x: 18, y: height - 29, width: Self.width - 36, height: 17)
        views = shown.enumerated().map { i, n in
            let row = n < 0 ? (title: String(localized: "More"), symbol: "ellipsis", detail: nil) : rows[n]
            let v = RowView(title: row.title, symbol: row.symbol, detail: row.detail)
            v.frame = CGRect(x: 8, y: height - 40 - CGFloat(i + 1) * Self.rowHeight, width: Self.width - 16, height: Self.rowHeight)
            v.onEnter = { [weak self] in self?.selected = i }
            v.onPress = { [weak self] in self?.choose(i) }
            addSubview(v)
            return v
        }
        selected = 0
    }

    private func choose(_ i: Int) {
        guard shown.indices.contains(i) else { return }
        if shown[i] >= 0 { onChoose(shown[i]); return }
        first = rows.count
        rebuild()
        selected = min(i, views.count - 1)
        onResize()
    }

    func key(_ event: NSEvent) -> Bool {
        switch event.keyCode {
        case 125: selected = min(views.count - 1, selected + 1)
        case 126: selected = max(0, selected - 1)
        case 36, 76: choose(selected)
        case 53: if query.isEmpty { return false }; query = ""
        case 51: if !query.isEmpty { query.removeLast() }
        default:
            guard let text = event.characters, !text.isEmpty, text.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) && $0.value < 0xF700 }) else { return false }
            query += text
        }
        return true
    }

    private final class RowView: NSView {
        var onEnter: () -> Void = {}, onPress: () -> Void = {}
        var isLit = false { didSet { layer?.backgroundColor = isLit ? NSColor.controlAccentColor.withAlphaComponent(0.5).cgColor : nil } }
        var detail: String? { didSet { small.stringValue = detail ?? ""; setAccessibilityValue(detail); needsLayout = true } }
        private let small = NSTextField(labelWithString: ""), label: NSTextField, icon = NSImageView()
        init(title: String, symbol: String, detail: String?) {
            label = NSTextField(labelWithString: title)
            self.detail = detail
            super.init(frame: .zero)
            wantsLayer = true
            layer?.cornerRadius = 8; layer?.cornerCurve = .continuous
            icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            icon.contentTintColor = .labelColor
            label.font = .systemFont(ofSize: 13); label.lineBreakMode = .byTruncatingTail
            small.font = .systemFont(ofSize: 11); small.textColor = .secondaryLabelColor; small.stringValue = detail ?? ""
            [icon, label, small].forEach(addSubview)
            setAccessibilityElement(true); setAccessibilityRole(.button); setAccessibilityLabel(title)
        }
        required init?(coder: NSCoder) { nil }
        override func layout() {
            super.layout()
            let w = min(150, small.stringValue.isEmpty ? 0 : small.fittingSize.width)
            icon.frame = CGRect(x: 9, y: 6, width: 20, height: 18)
            small.frame = CGRect(x: bounds.width - w - 9, y: 8, width: w, height: 14)
            label.frame = CGRect(x: 36, y: 6, width: bounds.width - 48 - w, height: 17)
        }
        override func updateTrackingAreas() {
            trackingAreas.forEach(removeTrackingArea)
            addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways], owner: self))
        }
        override func mouseEntered(with event: NSEvent) { onEnter() }
        override func hitTest(_ point: NSPoint) -> NSView? { frame.contains(point) ? self : nil }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func mouseUp(with event: NSEvent) { if bounds.contains(convert(event.locationInWindow, from: nil)) { onPress() } }
        override func accessibilityPerformPress() -> Bool { onPress(); return true }
    }
}
