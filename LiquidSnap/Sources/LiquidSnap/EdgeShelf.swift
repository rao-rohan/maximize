import AppKit
import QuickLookThumbnailing
import SnapCore
import Vision

/// Keeps screenshots, recordings and AirDrops in one folder, and shows them at the edge of the
/// screen. The files are the user's own and stay ordinary files.
@MainActor
final class EdgeShelf {
    static let folder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Pictures/LiquidSnap", isDirectory: true)

    var preferences = Preferences() { didSet { if preferences != oldValue { configure() } } }
    var frames: FrameStore?
    var openFrame: (SavedFrame) -> Void = { _ in }
    var workOn: ([URL]) -> Void = { _ in }

    private var watchers: [DirectoryWatcher] = []
    private var known: Set<String> = []
    private var words: [String: String] = [:]
    private var panel: MorphPanel?
    private var view: ShelfView?
    private var peek: MorphPanel?
    private var peekTimer: Task<Void, Never>?
    private var dwell = Dwell<Int>(delay: 0.25, grace: 0.4)
    private var timer: Task<Void, Never>?
    private var region = CGRect.null
    private var opened: (drop: Drop, screen: NSScreen, at: CGFloat)?
    private var active = false
    private let defaults = UserDefaults.standard
    private var space: ScreenSpace { ScreenSpace(primaryHeight: NSScreen.screens.first?.frame.height ?? 0) }
    private var wordsFile: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("LiquidSnap/words.json")
    }

    // MARK: What lands

    func start() {
        active = true
        words = (try? JSONDecoder().decode([String: String].self, from: Data(contentsOf: wordsFile))) ?? [:]
        configure()
        clearOld()
    }

    /// Puts the system's screenshot settings back. Called when paused, switched off or quitting.
    func stop() { active = false; watchers = []; close(); redirectScreenshots(false) }

    private func configure() {
        guard active else { return }
        dwell.delay = preferences.edgeDelay
        watchers = []
        let on = preferences.catchScreenshots || preferences.catchAirDrops || preferences.extraShelfFolder != nil
        if on { try? FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true) }
        redirectScreenshots(preferences.catchScreenshots)
        known = Set(items().map(\.name))
        if on { watch(Self.folder) { [weak self] in self?.folderChanged() } }
        if preferences.catchAirDrops {
            let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
            watch(downloads) { [weak self] in self?.collect(from: downloads) { Self.isAirDrop($0) } }
        }
        if let path = preferences.extraShelfFolder {
            let extra = URL(fileURLWithPath: path, isDirectory: true)
            let since = Date()
            watch(extra) { [weak self] in self?.collect(from: extra) { Self.date($0) > since && Self.isPicture($0) } }
        }
    }

    private func watch(_ folder: URL, _ changed: @escaping @MainActor () -> Void) {
        if let w = DirectoryWatcher(folder, changed) { watchers.append(w) }
    }

    private static let captureDomain = "com.apple.screencapture" as CFString

    /// macOS has a setting for where it saves screenshots. The old value is kept and put back.
    private func redirectScreenshots(_ on: Bool) {
        func get(_ key: String) -> CFPropertyList? { CFPreferencesCopyAppValue(key as CFString, Self.captureDomain) }
        func set(_ key: String, _ value: CFPropertyList?) { CFPreferencesSetAppValue(key as CFString, value, Self.captureDomain) }
        let redirected = defaults.bool(forKey: "screenshotsRedirected")
        if on {
            if !redirected {
                defaults.set(get("location") as? String, forKey: "previousLocation")
                defaults.set(get("show-thumbnail") as? Bool, forKey: "previousThumbnail")
                defaults.set(true, forKey: "screenshotsRedirected")
            }
            set("location", Self.folder.path as CFString)
            let previous = defaults.object(forKey: "previousThumbnail") as? Bool
            set("show-thumbnail", preferences.skipThumbnail ? kCFBooleanFalse : previous.map { $0 as CFBoolean })
        } else if redirected {
            set("location", defaults.string(forKey: "previousLocation") as CFString?)
            set("show-thumbnail", (defaults.object(forKey: "previousThumbnail") as? Bool).map { $0 as CFBoolean })
            defaults.set(false, forKey: "screenshotsRedirected")
        }
        CFPreferencesAppSynchronize(Self.captureDomain)
    }

    private static func attribute(_ name: String, of url: URL) -> Data? {
        let size = getxattr(url.path, name, nil, 0, 0, 0)
        guard size > 0 else { return nil }
        var data = Data(count: size)
        let read = data.withUnsafeMutableBytes { getxattr(url.path, name, $0.baseAddress, size, 0, 0) }
        return read > 0 ? data : nil
    }
    /// Files that arrived by AirDrop are marked as coming from the system's sharing service.
    static func isAirDrop(_ url: URL) -> Bool {
        attribute("com.apple.quarantine", of: url).map { String(decoding: $0, as: UTF8.self).contains("sharingd") } ?? false
    }
    static func isScreenshot(_ url: URL) -> Bool { attribute("com.apple.metadata:kMDItemIsScreenCapture", of: url) != nil }
    private static func isPicture(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.contentTypeKey]))?.contentType.map { $0.conforms(to: .image) || $0.conforms(to: .movie) } ?? false
    }
    private static func date(_ url: URL) -> Date {
        let v = try? url.resourceValues(forKeys: [.addedToDirectoryDateKey, .creationDateKey])
        return v?.addedToDirectoryDate ?? v?.creationDate ?? .distantPast
    }

    private func contents(_ folder: URL) -> [URL] {
        (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.addedToDirectoryDateKey, .contentTypeKey], options: .skipsHiddenFiles)) ?? []
    }
    private func items() -> [Shelf.Item] { contents(Self.folder).map { Shelf.Item(url: $0, date: Self.date($0)) } }

    private func collect(from folder: URL, where wanted: (URL) -> Bool) {
        for url in contents(folder) where url.pathExtension != "download" && wanted(url) { _ = move(url) }
    }

    @discardableResult
    private func move(_ url: URL) -> URL? {
        let fm = FileManager.default
        let to = Self.folder.appendingPathComponent(FileNames.free(url.lastPathComponent) { fm.fileExists(atPath: Self.folder.appendingPathComponent($0).path) })
        return (try? fm.moveItem(at: url, to: to)).map { to }
    }

    /// Moves in the screenshots already on the desktop and AirDrops already in Downloads.
    func bringIn() -> Int {
        try? FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)
        let fm = FileManager.default
        let desktop = contents(fm.urls(for: .desktopDirectory, in: .userDomainMask)[0]).filter(Self.isScreenshot)
        let downloads = preferences.catchAirDrops ? contents(fm.urls(for: .downloadsDirectory, in: .userDomainMask)[0]).filter(Self.isAirDrop) : []
        return (desktop + downloads).compactMap(move).count
    }

    private func folderChanged() {
        let now = items(), names = Set(now.map(\.name))
        let new = now.filter { !known.contains($0.name) }
        known = names
        for item in new { readWords(item.url) }
        if let newest = new.max(by: { $0.date < $1.date }), panel == nil, preferences.peek { showPeek(newest.url) }
        refresh()
    }

    /// Finds the words in a picture on this Mac, so it can be searched for later.
    private func readWords(_ url: URL) {
        guard Self.isPicture(url), words[url.lastPathComponent] == nil else { return }
        let name = url.lastPathComponent
        Task { @MainActor [weak self] in
            let parts = await Task.detached(priority: .utility) { (try? PhotoEdits.load(url)).map(PhotoEdits.parts) ?? [] }.value
            // A quick look first: reading carefully can take half a minute on an old Mac. Each part
            // can be searched as soon as it has been read.
            for (part, quickly) in parts.map({ ($0, true) }) + parts.map({ ($0, false) }) {
                let text = await Task.detached(priority: quickly ? .userInitiated : .utility) { PhotoEdits.words(in: part, quickly: quickly) }.value
                guard let self else { return }
                words[name, default: ""] += text + " "
                if view?.query.isEmpty == false { refresh() }
                if quickly, part === parts.last { Log.note("quick look: \(words[name]?.split(separator: " ").count ?? -1) words") }
            }
            guard let self else { return }
            Log.note("words read in a picture: \(words[name]?.split(separator: " ").count ?? -1)")
            words = words.filter { self.known.contains($0.key) }
            try? FileManager.default.createDirectory(at: wordsFile.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? JSONEncoder().encode(words).write(to: wordsFile, options: .completeFileProtection)
        }
    }

    private var kept: Set<String> {
        get { Set(defaults.stringArray(forKey: "kept") ?? []) }
        set { defaults.set(Array(newValue), forKey: "kept") }
    }

    private func clearOld() {
        for item in Shelf.expired(items(), kept: kept, days: preferences.trashAfterDays, now: Date()) {
            try? FileManager.default.trashItem(at: item.url, resultingItemURL: nil)
        }
    }

    // MARK: Edge

    private var isLeft: Bool {
        // The Dock's side is taken.
        switch DockIcons.edge { case .left: false; case .right: true; case .bottom: preferences.edgeIsLeft }
    }

    private func edgeScreen(_ p: CGPoint) -> NSScreen? {
        NSScreen.screens.first { s in
            let f = space.flip(s.frame)
            guard p.y > f.minY + 40, p.y < f.maxY - 40, f.insetBy(dx: -2, dy: 0).contains(p) else { return false }
            // On an inner edge the pointer just passes to the next display.
            let beyond = CGPoint(x: isLeft ? f.minX - 5 : f.maxX + 5, y: p.y)
            guard !NSScreen.screens.contains(where: { space.flip($0.frame).contains(beyond) }) else { return false }
            return isLeft ? p.x <= f.minX + 1.5 : p.x >= f.maxX - 2.5
        }
    }

    private var isOn: Bool { active && (preferences.catchScreenshots || preferences.catchAirDrops || preferences.extraShelfFolder != nil || !(frames?.frames.isEmpty ?? true)) }

    func pointerMoved(_ p: CGPoint) {
        panel?.pointer(at: p, space)
        peek?.pointer(at: p, space)
        guard isOn else { return }
        let at = edgeScreen(p) != nil && NSEvent.pressedMouseButtons == 0
        guard at || panel != nil || dwell.deadline != nil else { return }
        // A drag out of the shelf must not close it under the file.
        let inside = panel != nil && (region.contains(p) || NSEvent.pressedMouseButtons != 0 || view?.isBusy == true)
        switch dwell.update(on: at ? 1 : nil, inside: inside, at: ProcessInfo.processInfo.systemUptime) {
        case .open: if let screen = edgeScreen(p) { open(on: screen, at: p) }
        case .close: close()
        case nil: break
        }
        timer?.cancel()
        guard let deadline = dwell.deadline else { return }
        timer = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(max(0.005, deadline - ProcessInfo.processInfo.systemUptime)))
            if !Task.isCancelled { self?.pointerMoved(Pointer.location) }
        }
    }

    func pressed(_ p: CGPoint) { if panel != nil, !region.contains(p), view?.isBusy != true { close() } }

    /// The shortcut at the edge.
    func openNow(at p: CGPoint) -> Bool {
        guard isOn, let screen = edgeScreen(p) else { return false }
        open(on: screen, at: p)
        dwell.open(1)
        return true
    }

    /// The files under the pointer, for the shortcut that edits files.
    /// Nil away from the shelf.
    func files(at p: CGPoint) -> [URL]? {
        guard let panel, let view, region.contains(p) else { return nil }
        let q = panel.local(CGRect(origin: p, size: .zero), space).origin
        return view.files(at: view.convert(q, from: nil))
    }

    private func open(on screen: NSScreen, at p: CGPoint) {
        guard panel == nil else { return }
        closePeek()
        clearOld()
        let whole = space.flip(screen.frame), r = place(Shelf.sections(items(), kept: kept, now: Date()), on: screen, at: p.y)
        let start = CGRect(x: isLeft ? whole.minX - 12 : whole.maxX - 4, y: p.y - 60, width: 16, height: 120)
        let panel = MorphPanel(screen: screen)
        let drop = Drop(look: preferences.look, radius: 26, from: panel.local(start, space), to: panel.local(r, space))
        let view = ShelfView(frame: CGRect(origin: .zero, size: r.size), look: preferences.look)
        drop.body.addSubview(view)
        self.panel = panel; self.view = view; opened = (drop, screen, p.y)
        region = reach(of: r, on: screen)
        view.onQuery = { [weak self] _ in self?.refresh() }
        view.onOpen = { [weak self] in $0.forEach { NSWorkspace.shared.open($0) }; self?.close() }
        view.onTrash = { [weak self] urls in
            NSWorkspace.shared.recycle(urls) { _, _ in }
            self?.refresh()
        }
        view.onKeep = { [weak self] urls in
            guard let self else { return }
            let names = Set(urls.map(\.lastPathComponent))
            kept = names.isSubset(of: kept) ? kept.subtracting(names) : kept.union(names)
            refresh()
        }
        view.isKept = { [weak self] in self?.kept.contains($0.lastPathComponent) ?? false }
        view.onWork = { [weak self] in let urls = $0; self?.close(); self?.workOn(urls) }
        view.onFrame = { [weak self] in self?.close(); self?.openFrame($0) }
        view.onRenameFrame = { [weak self] f in
            guard let self else { return }
            close()
            Note.ask(String(localized: "Name this frame"), value: f.name, look: preferences.look) { self.frames?.rename(f.id, to: $0) }
        }
        view.onDeleteFrame = { [weak self] in self?.frames?.delete($0.id); self?.refresh() }
        view.onClose = { [weak self] in self?.close() }
        panel.onKey = { [weak view] in view?.key($0) ?? false }
        refresh()
        panel.add([drop])
        panel.pointer(at: Pointer.location, space)
        panel.makeFirstResponder(view.grid)
    }

    /// Tall enough for what is shown, near the pointer.
    private func place(_ shown: [(heading: Shelf.Heading, items: [Shelf.Item])], on screen: NSScreen, at y: CGFloat) -> CGRect {
        let area = space.flip(screen.visibleFrame), whole = space.flip(screen.frame)
        var needed: CGFloat = preferences.framesAtEdge && frames?.frames.isEmpty == false ? 134 : 62
        for section in shown { needed += 36 + CGFloat((section.items.count + 1) / 2) * 118 }
        let size = CGSize(width: 312, height: max(220, min(needed, 720, area.height - 40)))
        return CGRect(x: isLeft ? whole.minX + 10 : whole.maxX - 10 - size.width,
                      y: max(area.minY + 12, min(y - size.height / 2, area.maxY - size.height - 12)), width: size.width, height: size.height)
    }

    /// Where the pointer may be without closing it: the shelf, a margin, and the way to the edge.
    private func reach(of r: CGRect, on screen: NSScreen) -> CGRect {
        let whole = space.flip(screen.frame)
        return r.insetBy(dx: -14, dy: -14).union(CGRect(x: isLeft ? whole.minX : r.minX, y: r.minY, width: r.width + 10, height: r.height))
    }

    /// Makes room when something is kept or lands while the shelf is open. It never shrinks, which
    /// would pull it from under the pointer.
    private func grow(for shown: [(heading: Shelf.Heading, items: [Shelf.Item])]) {
        guard let panel, let view, let opened, view.query.isEmpty else { return }
        let r = place(shown, on: opened.screen, at: opened.at)
        guard r.height > view.frame.height + 1 else { return }
        view.setFrameSize(r.size)
        opened.drop.resize(to: panel.local(r, space))
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion { opened.drop.jump() }
        region = region.union(reach(of: r, on: opened.screen))
        panel.wake()
    }

    private func refresh() {
        guard let view else { return }
        let shown = Shelf.sections(items(), kept: kept, words: words, query: view.query, now: Date())
        grow(for: shown)
        view.show(shown,
                  frames: preferences.framesAtEdge ? (frames?.frames ?? []).filter { TextMatch.matches(view.query, $0.name) } : [])
    }

    func close() {
        timer?.cancel()
        dwell.reset()
        guard let panel else { return }
        QuickLook.shared.close()
        let left = isLeft
        panel.tuck { CGRect(x: left ? -14 : panel.frame.width - 2, y: $0.goal.midY - 60, width: 16, height: 120) }
        self.panel = nil; view = nil; opened = nil; region = .null
    }

    // MARK: Peek

    private func showPeek(_ url: URL) {
        closePeek()
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main else { return }
        let panel = MorphPanel(screen: screen)
        panel.takesKeyboard = false
        peek = panel
        let size = CGSize(width: 132, height: 96), h = screen.frame.height
        let x: CGFloat = isLeft ? 8 : screen.frame.width - size.width - 8
        let drop = Drop(look: preferences.look, radius: 16, from: CGRect(x: isLeft ? -20 : screen.frame.width, y: h * 0.5, width: 20, height: 60),
                        to: CGRect(x: x, y: h * 0.5 - size.height / 2, width: size.width, height: size.height))
        let picture = DragPicture(url: url)
        picture.frame = CGRect(origin: .zero, size: size).insetBy(dx: 7, dy: 7)
        picture.onDone = { [weak self] in self?.closePeek() }
        drop.body.addSubview(picture)
        panel.add([drop])
        peekTimer = Task { @MainActor [weak self] in
            repeat { try? await Task.sleep(for: .seconds(4)) } while NSEvent.pressedMouseButtons != 0 && !Task.isCancelled
            if !Task.isCancelled { self?.closePeek() }
        }
    }

    private func closePeek() {
        peekTimer?.cancel()
        guard let peek else { return }
        let left = isLeft
        peek.tuck { CGRect(x: left ? -24 : peek.frame.width + 4, y: $0.goal.midY - 30, width: 20, height: 60) }
        self.peek = nil
    }
}

/// Calls back on the main thread when a folder's contents change. Idle otherwise.
@MainActor
final class DirectoryWatcher {
    private let source: any DispatchSourceFileSystemObject
    private var pending = false

    init?(_ folder: URL, _ changed: @escaping @MainActor () -> Void) {
        let file = Darwin.open(folder.path, O_EVTONLY)
        guard file >= 0 else { return nil }
        source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: file, eventMask: .write, queue: .main)
        source.setCancelHandler { Darwin.close(file) }
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                guard let self, !self.pending else { return }
                self.pending = true // A file is often still being written when it appears.
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(250))
                    self.pending = false
                    changed()
                }
            }
        }
        source.resume()
    }
    deinit { source.cancel() }
}

@MainActor
enum Thumbnail {
    static func image(_ url: URL, _ size: CGSize, scale: CGFloat) async -> NSImage? {
        let request = QLThumbnailGenerator.Request(fileAt: url, size: size, scale: scale, representationTypes: .thumbnail)
        return try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request).nsImage
    }
}

/// A picture that can be dragged into any app as its file.
@MainActor
final class DragPicture: NSView, NSDraggingSource {
    private let url: URL
    private let image = NSImageView()
    var onDone: () -> Void = {}

    init(url: URL) {
        self.url = url
        super.init(frame: .zero)
        image.imageScaling = .scaleProportionallyUpOrDown
        image.autoresizingMask = [.width, .height]
        image.unregisterDraggedTypes()
        addSubview(image)
        setAccessibilityElement(true); setAccessibilityRole(.image); setAccessibilityLabel(url.lastPathComponent)
        Task { @MainActor in image.image = await Thumbnail.image(url, CGSize(width: 240, height: 180), scale: 2) ?? NSWorkspace.shared.icon(forFile: url.path) }
    }
    required init?(coder: NSCoder) { nil }
    override func hitTest(_ point: NSPoint) -> NSView? { frame.contains(point) ? self : nil }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {}
    override func mouseDragged(with event: NSEvent) {
        let item = NSDraggingItem(pasteboardWriter: url as NSURL)
        item.setDraggingFrame(bounds, contents: image.image)
        beginDraggingSession(with: [item], event: event, source: self)
    }
    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation { context == .outsideApplication ? [.copy, .move, .generic] : .copy }
    func draggingSession(_ session: NSDraggingSession, movedTo screenPoint: NSPoint) { (window as? MorphPanel)?.dragMoved(to: screenPoint) }
    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        Log.note("shelf drag ended, operation \(operation.rawValue), stepped aside \(window?.ignoresMouseEvents ?? true)")
        onDone()
    }
}
