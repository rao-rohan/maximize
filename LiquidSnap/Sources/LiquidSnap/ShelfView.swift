import AppKit
import Quartz
import SnapCore

/// The contents of the shelf: saved frames, then pictures by day.
@MainActor
final class ShelfView: NSView, NSCollectionViewDataSource, NSCollectionViewDelegateFlowLayout, @preconcurrency QLPreviewPanelDataSource {
    var onQuery: (String) -> Void = { _ in }
    var onOpen: ([URL]) -> Void = { _ in }
    var onTrash: ([URL]) -> Void = { _ in }
    var onKeep: ([URL]) -> Void = { _ in }
    var onWork: ([URL]) -> Void = { _ in }
    var onFrame: (SavedFrame) -> Void = { _ in }
    var onRenameFrame: (SavedFrame) -> Void = { _ in }
    var onDeleteFrame: (SavedFrame) -> Void = { _ in }
    var onClose: () -> Void = {}
    var isKept: (URL) -> Bool = { _ in false }
    private(set) var query = ""
    let grid = Grid()
    private let look: Look
    private let scroll = NSScrollView(), title: NSTextField, empty = NSTextField(wrappingLabelWithString: "")
    private var frameButtons: [NSView] = []
    private var sections: [(heading: Shelf.Heading, items: [Shelf.Item])] = []
    private var savedFrames: [SavedFrame] = []
    private var menuOpen = false
    /// Something is open on top that needs the shelf to stay.
    var isBusy: Bool { menuOpen || (QLPreviewPanel.sharedPreviewPanelExists() && QLPreviewPanel.shared().isVisible) }

    init(frame: CGRect, look: Look) {
        self.look = look
        title = NSTextField(labelWithString: "")
        super.init(frame: frame)
        title.font = look.titleFont(15, .semibold)
        empty.textColor = .secondaryLabelColor; empty.alignment = .center; empty.font = .systemFont(ofSize: 13)
        let layout = NSCollectionViewFlowLayout()
        layout.itemSize = CGSize(width: 136, height: 112)
        layout.minimumInteritemSpacing = 6; layout.minimumLineSpacing = 6
        layout.sectionInset = NSEdgeInsets(top: 2, left: 12, bottom: 10, right: 12)
        layout.headerReferenceSize = CGSize(width: 100, height: 24)
        grid.collectionViewLayout = layout
        grid.isSelectable = true; grid.allowsMultipleSelection = true; grid.allowsEmptySelection = true
        grid.backgroundColors = [.clear]
        grid.register(ShelfItem.self, forItemWithIdentifier: ShelfItem.id)
        grid.register(ShelfHeader.self, forSupplementaryViewOfKind: NSCollectionView.elementKindSectionHeader, withIdentifier: ShelfHeader.id)
        grid.setDraggingSourceOperationMask([.copy, .move, .generic], forLocal: false)
        grid.dataSource = self; grid.delegate = self
        grid.owner = self
        scroll.documentView = grid
        scroll.drawsBackground = false; scroll.hasVerticalScroller = true; scroll.scrollerStyle = .overlay
        [title, empty, scroll].forEach(addSubview)
    }
    required init?(coder: NSCoder) { nil }

    func show(_ sections: [(heading: Shelf.Heading, items: [Shelf.Item])], frames: [SavedFrame]) {
        let selected = Set(selectedURLs)
        self.sections = sections; savedFrames = frames
        title.stringValue = query.isEmpty ? String(localized: "Landed") : query
        empty.stringValue = query.isEmpty ? String(localized: "Your next screenshot lands here") : String(localized: "Nothing matches")
        empty.isHidden = !sections.isEmpty || !frames.isEmpty
        frameButtons.forEach { $0.removeFromSuperview() }
        frameButtons = frames.prefix(4).map { f in
            let shapes = (f.group(windows: (1...max(1, f.slots.count)).map { WindowKey($0) }, visible: CGRect(x: 0, y: 0, width: 160, height: 90), gap: 4)?.frames).map { Array($0.values) } ?? []
            let b = FrameButton(frame: f, shapes: shapes, look: look) { [weak self] in self?.onFrame(f) }
            b.menuItems = { [weak self] in
                [ActionItem(String(localized: "Rename…")) { self?.onRenameFrame(f) }, ActionItem(String(localized: "Delete")) { self?.onDeleteFrame(f) }]
            }
            addSubview(b)
            return b
        }
        arrange()
        grid.reloadData()
        let paths = sections.enumerated().flatMap { s, section in
            section.items.enumerated().compactMap { i, item in selected.contains(item.url) ? IndexPath(item: i, section: s) : nil }
        }
        grid.selectionIndexPaths = Set(paths)
    }

    private func arrange() {
        title.frame = CGRect(x: 18, y: bounds.height - 36, width: bounds.width - 36, height: 20)
        var top = bounds.height - 44
        if !frameButtons.isEmpty {
            for (i, b) in frameButtons.enumerated() { b.frame = CGRect(x: 14 + CGFloat(i) * 72, y: top - 66, width: 66, height: 62) }
            top -= 72
        }
        scroll.frame = CGRect(x: 0, y: 10, width: bounds.width, height: top - 10)
        empty.frame = CGRect(x: 30, y: bounds.midY - 20, width: bounds.width - 60, height: 40)
    }

    // MARK: Data

    private func item(_ p: IndexPath) -> Shelf.Item? {
        sections.indices.contains(p.section) && sections[p.section].items.indices.contains(p.item) ? sections[p.section].items[p.item] : nil
    }
    var selectedURLs: [URL] { grid.selectionIndexPaths.sorted().compactMap { item($0)?.url } }

    func numberOfSections(in collectionView: NSCollectionView) -> Int { sections.count }
    func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int { sections[section].items.count }
    func collectionView(_ collectionView: NSCollectionView, itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
        let cell = collectionView.makeItem(withIdentifier: ShelfItem.id, for: indexPath)
        if let cell = cell as? ShelfItem, let item = item(indexPath) { cell.show(item.url, kept: isKept(item.url)) }
        return cell
    }
    func collectionView(_ collectionView: NSCollectionView, viewForSupplementaryElementOfKind kind: String, at indexPath: IndexPath) -> NSView {
        let view = collectionView.makeSupplementaryView(ofKind: kind, withIdentifier: ShelfHeader.id, for: indexPath)
        if let header = view as? ShelfHeader {
            header.label.font = look.titleFont(12, .semibold)
            switch sections[indexPath.section].heading {
            case .kept: header.label.stringValue = String(localized: "Kept")
            case .today: header.label.stringValue = String(localized: "Today")
            case .yesterday: header.label.stringValue = String(localized: "Yesterday")
            case .day(let d): header.label.stringValue = d.formatted(.dateTime.weekday(.wide).day().month())
            }
        }
        return view
    }
    func collectionView(_ collectionView: NSCollectionView, pasteboardWriterForItemAt indexPath: IndexPath) -> (any NSPasteboardWriting)? { item(indexPath)?.url as NSURL? }

    // MARK: Keys and menu

    func key(_ event: NSEvent) -> Bool {
        let command = event.modifierFlags.contains(.command), urls = selectedURLs
        switch event.keyCode {
        case 53: if query.isEmpty { onClose() } else { query = ""; onQuery(query) }
        case 51 where command: if !urls.isEmpty { onTrash(urls) }
        case 51: query = String(query.dropLast()); onQuery(query)
        case 8 where command: copy(urls)
        case 36, 76:
            if let f = savedFrames.first, urls.isEmpty { onFrame(f) } else if urls.isEmpty, let first = sections.first?.items.first { onOpen([first.url]) } else { onOpen(urls) }
        case 49 where query.isEmpty: preview()
        case 123...126:
            if urls.isEmpty, !sections.isEmpty { grid.selectionIndexPaths = [IndexPath(item: 0, section: 0)]; return true }
            return false // The grid moves the selection itself.
        default:
            guard !command, let text = event.characters, !text.isEmpty, text.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) && $0.value < 0xF700 }) else { return false }
            query += text; onQuery(query)
        }
        return true
    }

    private func copy(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        let board = NSPasteboard.general
        board.clearContents()
        var objects: [any NSPasteboardWriting] = urls.map { $0 as NSURL }
        if urls.count == 1, let image = NSImage(contentsOf: urls[0]) { objects.append(image) }
        board.writeObjects(objects)
    }

    fileprivate func menu(at p: IndexPath?) -> NSMenu? {
        guard let p, item(p) != nil else { return nil }
        if !grid.selectionIndexPaths.contains(p) { grid.selectionIndexPaths = [p] }
        let urls = selectedURLs, menu = NSMenu()
        menu.addItem(ActionItem(String(localized: "Open")) { [weak self] in self?.onOpen(urls) })
        menu.addItem(ActionItem(String(localized: "Quick Look")) { [weak self] in self?.preview() })
        menu.addItem(ActionItem(String(localized: "Work on It…")) { [weak self] in self?.onWork(urls) })
        menu.addItem(ActionItem(String(localized: "Copy")) { [weak self] in self?.copy(urls) })
        menu.addItem(ActionItem(String(localized: "Share…")) { [weak self] in
            guard let self, let cell = grid.item(at: p)?.view else { return }
            NSSharingServicePicker(items: urls).show(relativeTo: cell.bounds, of: cell, preferredEdge: .maxX)
        })
        menu.addItem(.separator())
        menu.addItem(ActionItem(String(localized: "Keep"), on: urls.allSatisfy(isKept)) { [weak self] in self?.onKeep(urls) })
        menu.addItem(ActionItem(String(localized: "Show in Finder")) { NSWorkspace.shared.activateFileViewerSelecting(urls) })
        menu.addItem(ActionItem(String(localized: "Move to Trash")) { [weak self] in self?.onTrash(urls) })
        return menu
    }

    // MARK: Quick Look

    private func preview() {
        guard let panel = QLPreviewPanel.shared(), !selectedURLs.isEmpty else { return }
        if panel.isVisible { panel.orderOut(nil); return }
        panel.dataSource = self
        panel.level = .statusBar
        panel.orderFront(nil)
        panel.reloadData()
    }
    func endPreview() { if QLPreviewPanel.sharedPreviewPanelExists() { QLPreviewPanel.shared().orderOut(nil) } }
    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { selectedURLs.count }
    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! { selectedURLs[index] as NSURL }

    @MainActor
    final class Grid: NSCollectionView {
        weak var owner: ShelfView?
        override func menu(for event: NSEvent) -> NSMenu? { owner?.menu(at: indexPathForItem(at: convert(event.locationInWindow, from: nil))) }
        override func draggingSession(_ session: NSDraggingSession, movedTo screenPoint: NSPoint) { (window as? MorphPanel)?.dragMoved(to: screenPoint) }
        override func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
            super.draggingSession(session, endedAt: screenPoint, operation: operation)
            Log.note("shelf drag ended, operation \(operation.rawValue), stepped aside \(window?.ignoresMouseEvents ?? true)")
        }
        override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) { owner?.menuOpen = true }
        override func didCloseMenu(_ menu: NSMenu, with event: NSEvent?) { owner?.menuOpen = false }
        override func mouseDown(with event: NSEvent) {
            if event.clickCount == 2, let owner, !owner.selectedURLs.isEmpty { owner.onOpen(owner.selectedURLs); return }
            // Shift selects from the last picked one to this one.
            if event.modifierFlags.contains(.shift), let to = indexPathForItem(at: convert(event.locationInWindow, from: nil)), let owner, let from = selectionIndexPaths.sorted().last {
                let all = owner.sections.enumerated().flatMap { s, x in x.items.indices.map { IndexPath(item: $0, section: s) } }
                if let a = all.firstIndex(of: from), let b = all.firstIndex(of: to) { selectionIndexPaths.formUnion(all[min(a, b)...max(a, b)]); return }
            }
            super.mouseDown(with: event)
        }
    }
}

@MainActor
private final class ShelfHeader: NSView {
    static let id = NSUserInterfaceItemIdentifier("header")
    let label = NSTextField(labelWithString: "")
    override init(frame: NSRect) { super.init(frame: frame); label.textColor = .secondaryLabelColor; addSubview(label) }
    required init?(coder: NSCoder) { nil }
    override func layout() { super.layout(); label.frame = CGRect(x: 18, y: 4, width: bounds.width - 36, height: 16) }
}

@MainActor
private final class ShelfItem: NSCollectionViewItem {
    static let id = NSUserInterfaceItemIdentifier("item")
    private let picture = NSImageView(), name = NSTextField(labelWithString: ""), pin = NSImageView()
    private var loading: Task<Void, Never>?

    override func loadView() {
        view = NSView(frame: CGRect(x: 0, y: 0, width: 136, height: 112))
        view.wantsLayer = true
        view.layer?.cornerRadius = 10
        picture.frame = CGRect(x: 6, y: 22, width: 124, height: 84)
        picture.imageScaling = .scaleProportionallyDown
        picture.unregisterDraggedTypes()
        name.frame = CGRect(x: 6, y: 4, width: 124, height: 14)
        name.font = .systemFont(ofSize: 10); name.alignment = .center; name.lineBreakMode = .byTruncatingMiddle
        pin.image = NSImage(systemSymbolName: "pin.fill", accessibilityDescription: String(localized: "Kept"))
        pin.frame = CGRect(x: 114, y: 90, width: 14, height: 14)
        [picture, name, pin].forEach(view.addSubview)
        view.setAccessibilityElement(true); view.setAccessibilityRole(.image)
    }
    override var isSelected: Bool { didSet { view.layer?.backgroundColor = isSelected ? NSColor.controlAccentColor.withAlphaComponent(0.35).cgColor : nil } }

    func show(_ url: URL, kept: Bool) {
        name.stringValue = url.deletingPathExtension().lastPathComponent
        view.setAccessibilityLabel(url.lastPathComponent)
        pin.isHidden = !kept
        picture.image = nil
        loading?.cancel()
        loading = Task { @MainActor [weak self] in
            let image = await Thumbnail.image(url, CGSize(width: 124, height: 84), scale: 2) ?? NSWorkspace.shared.icon(forFile: url.path)
            if !Task.isCancelled { self?.picture.image = image }
        }
    }
}

/// A saved frame's drawing and name.
@MainActor
private final class FrameButton: NSView {
    var menuItems: () -> [NSMenuItem] = { [] }
    init(frame saved: SavedFrame, shapes: [CGRect], look: Look, action: @escaping () -> Void) {
        super.init(frame: .zero)
        let picture = LayoutPicture(frames: shapes.isEmpty ? [CGRect(x: 0, y: 0, width: 1, height: 1)] : shapes, action: action)
        picture.frame = CGRect(x: 3, y: 20, width: 60, height: 38)
        picture.setAccessibilityLabel(saved.name)
        let label = NSTextField(labelWithString: saved.name)
        label.font = look.titleFont(10); label.alignment = .center; label.lineBreakMode = .byTruncatingTail
        label.frame = CGRect(x: 0, y: 2, width: 66, height: 14)
        addSubview(picture); addSubview(label)
    }
    required init?(coder: NSCoder) { nil }
    override func menu(for event: NSEvent) -> NSMenu? { let m = NSMenu(); menuItems().forEach(m.addItem); return m }
}
