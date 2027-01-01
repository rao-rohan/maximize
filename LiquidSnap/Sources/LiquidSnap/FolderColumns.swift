import AppKit
import SnapCore

/// Folders as columns at the pointer: to put a dragged file away as deep as needed, or to take
/// one out.
@MainActor
final class FolderColumns {
    struct Row: Equatable { let url: URL; let name: String; let isFolder: Bool; var lit = false; var path: String? }
    private enum Target: Equatable { case row(Int, URL), newFolder(Int) }

    var preferences = Preferences() { didSet { hover.delay = min(preferences.folderDelay, Self.finderDelay * 0.8) } }
    private var hover = Dwell<URL>(delay: 0.35)
    /// Finder opens a folder under a held file after this long. The columns have to be first.
    private static var finderDelay: Double { (CFPreferencesCopyAppValue("com.apple.springing.delay" as CFString, kCFPreferencesAnyApplication) as? Double).map { max(0.25, $0) } ?? 0.5 }
    private var steer = Dwell<Target>(delay: 0.3, grace: 60)
    private var files: [URL] = [] // In hand. Empty when browsing.
    private var under: (url: URL, frame: CGRect)?
    private var asking = false
    private var timer: Task<Void, Never>?

    private var panel: MorphPanel?
    private var columns: [Column] = []
    private var origin = CGRect.zero
    private var query = ""
    private var naming: Int?
    private var search: Task<Void, Never>?
    private var destinations = UserDefaults.standard.data(forKey: "destinations").flatMap { try? JSONDecoder().decode(Destinations.self, from: $0) } ?? Destinations()
    private var space: ScreenSpace { ScreenSpace(primaryHeight: NSScreen.screens.first?.frame.height ?? 0) }
    var isOpen: Bool { panel != nil }
    private var isDropping: Bool { !files.isEmpty }
    /// While a file in the columns is edited beside them, and as long as the note after it offers
    /// Undo, they stay though the pointer is elsewhere.
    private var staysUntil = 0.0

    private final class Column {
        let folder: URL
        let drop: Drop
        let view: ColumnView
        var rows: [Row] = []
        var isSearch = false
        /// The folder just made here, and where the file was held then. Until the file goes to
        /// another row, letting go puts it in this one.
        var made: (url: URL, at: CGPoint)?
        init(folder: URL, drop: Drop, view: ColumnView) { self.folder = folder; self.drop = drop; self.view = view }
    }

    // MARK: Following a drag

    func pressed(_ p: CGPoint) {
        hover.reset(); under = nil
        if panel != nil {
            if region.contains(p) { nearby = nil; return }
            close()
        }
        look(around: p)
    }

    /// Where the folders are, asked before a drag begins. During one Finder can take seconds to
    /// answer and then open the folder itself first.
    /// Never shown. It makes this app known to macOS as one that takes files before the first drag,
    /// and not in the middle of it: once, in a test on macOS 27, dragging stopped working in every
    /// app just then.
    private let introduction: NSWindow = {
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1, height: 1), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = DropZone(frame: CGRect(x: 0, y: 0, width: 1, height: 1))
        return window
    }()

    private var nearby: FinderItem.Nearby?
    private var isGuess = false
    private var press = 0
    private func look(around p: CGPoint) {
        press += 1; nearby = nil; isGuess = false
        guard preferences.dropIntoFolders else { return }
        let mine = press
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(50)) // Most clicks are over by then.
            guard mine == press, NSEvent.pressedMouseButtons & 1 != 0 else { return }
            let found = await AXQueues.run(pid: -3) { FinderItem.nearby(p) }
            if mine == press { nearby = found }
        }
    }

    /// - Parameter held: the files being dragged, empty if it's something else.
    func dragged(_ p: CGPoint, holding held: [URL]) {
        panel?.pointer(at: p, space)
        cover?.panel.pointer(at: p, space)
        guard preferences.dropIntoFolders, !held.isEmpty else { return }
        if files.isEmpty {
            guard panel == nil else { return } // One of ours, on its way out.
            files = held
            readyCover(at: p)
        }
        ask(p)
    }

    func released() {
        timer?.cancel()
        hover.reset(); under = nil
        // The drop itself arrives through the column. This is for a drag that ended elsewhere.
        // On a slow Mac it can take a while to arrive.
        let over = region.contains(Pointer.location) || cover?.folder != nil
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(over ? 900 : 150))
            if isDropping, NSEvent.pressedMouseButtons == 0 { close(); files = [] }
            if NSEvent.pressedMouseButtons == 0 { uncover() }
        }
    }

    func pointerMoved(_ p: CGPoint) {
        panel?.pointer(at: p, space)
        if panel != nil, !isDropping, ProcessInfo.processInfo.systemUptime > staysUntil, NSEvent.pressedMouseButtons == 0, !region.insetBy(dx: -40, dy: -40).contains(p), !QuickLook.shared.isShown { close() }
    }

    private func ask(_ p: CGPoint) {
        guard !columns.contains(where: { global($0.drop.goal).contains(p) }) else { rest(); return }
        let guess = nearby?.folder(at: p)
        if guess != nil || isGuess { isGuess = guess != nil; found(guess) }
        guard !asking else { rest(); return }
        asking = true
        let began = ProcessInfo.processInfo.systemUptime
        Task { @MainActor in
            let hit = await AXQueues.run(pid: -1) { () -> (url: URL, frame: CGRect)? in
                FinderItem.url(at: p).flatMap { FinderItem.isFolder($0.url) ? $0 : nil }
            }
            asking = false
            guard isDropping else { return }
            // Finder can be too busy to answer, and a file held still would wait for ever.
            let gaveUp = hit == nil && ProcessInfo.processInfo.systemUptime - began > 0.45
            // The pointer went on while that was being answered, and may have stopped since.
            let now = Pointer.location
            if !gaveUp {
                if let old = nearby?.folder(at: p), old.url != hit?.url { nearby = nil } // The window shows something else now.
                if now == p || nearby?.folder(at: now) == nil { isGuess = false; found(hit) }
            }
            if now != p || gaveUp { ask(now) }
        }
    }

    private func found(_ folder: (url: URL, frame: CGRect)?) {
        if folder?.url != under?.url { Log.note("holding a file over a folder: \(folder != nil)\(isGuess ? ", as seen before the drag" : "")") }
        under = folder.flatMap { files.contains($0.url) ? nil : $0 }
        coverUnder()
        rest()
    }

    /// Lies over the folder under the file from the first moment, or on a slow Mac Finder opens
    /// that folder before the columns are out. Letting go on it drops the file in, as in Finder.
    /// A new window refuses a held file for a moment, so this one is there from the start of the
    /// drag, and stays below the columns until they are gone.
    private var cover: (panel: MorphPanel, folder: URL?)?
    private func readyCover(at p: CGPoint) {
        guard let screen = NSScreen.screens.first(where: { space.flip($0.frame).contains(p) }), cover?.panel.frame != screen.frame else { return }
        uncover()
        let new = MorphPanel(screen: screen)
        new.takesKeyboard = false
        new.orderFrontRegardless()
        cover = (new, nil)
    }
    private func coverUnder() {
        guard panel == nil else { return }
        guard let under else { cover?.panel.setZone(nil); cover?.folder = nil; return }
        guard cover?.folder != under.url else { return }
        readyCover(at: CGPoint(x: under.frame.midX, y: under.frame.midY))
        guard let panel = cover?.panel else { return }
        let folder = under.url, zone = DropZone(frame: panel.local(under.frame, space))
        zone.accepts = { [weak self] in self?.operation($0) ?? [] }
        zone.onDrop = { [weak self] copy in self?.place(in: folder, copy: copy) }
        panel.setZone(zone)
        panel.pointer(at: Pointer.location, space)
        cover?.folder = folder
    }
    private func uncover() { cover?.panel.orderOut(nil); cover = nil }

    private func rest() {
        let now = ProcessInfo.processInfo.systemUptime, p = Pointer.location
        switch hover.update(on: under?.url, inside: panel != nil && region.contains(p), at: now) {
        case .open(let url): if let under { open(url, at: p, over: under.frame) }
        case .close: close(); coverUnder()
        case nil: break
        }
        timer?.cancel()
        guard let deadline = hover.deadline else { return }
        timer = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(max(0.005, deadline - now)))
            if !Task.isCancelled { self?.rest() }
        }
    }

    /// The shortcut on a folder: take files out.
    func browse(_ url: URL, at p: CGPoint, over frame: CGRect) {
        files = []
        open(url, at: p, over: frame)
    }

    // MARK: Editing what is in them

    /// Whether the shortcut at this point is for the open columns, and the file it means: the one
    /// under the pointer, or else the one chosen with the keys.
    func file(at p: CGPoint) -> (isHere: Bool, url: URL?, frame: CGRect) {
        guard panel != nil, !isDropping, region.contains(p) else { return (false, nil, .null) }
        for column in columns where global(column.drop.goal).contains(p) {
            guard let row = column.rows.first(where: { rowFrame(column, $0.url).contains(p) }) else { continue }
            return (true, row.isFolder ? nil : row.url, rowFrame(column, row.url))
        }
        guard let url = selectedURL, !FinderItem.isFolder(url), let column = columns.last(where: { $0.view.isActive }) else { return (true, nil, .null) }
        return (true, url, rowFrame(column, url))
    }

    func startEditing() { staysUntil = .infinity; QuickLook.shared.close() }
    /// The edits are gone, and the keys are for the columns again.
    func endEditing() { stayAWhile(); panel?.makeKey() }
    private func stayAWhile() { staysUntil = ProcessInfo.processInfo.systemUptime + 7 }

    /// Shows what an edit left in an open column, lit.
    func show(changed urls: [URL]) {
        guard panel != nil, !isDropping else { return }
        stayAWhile()
        let changed = Set(urls.map(\.standardizedFileURL)), folders = Set(changed.map { $0.deletingLastPathComponent().path })
        for (level, column) in columns.enumerated() where !column.isSearch && folders.contains(column.folder.standardizedFileURL.path) {
            column.rows = contents(column.folder).map { var row = $0; row.lit = changed.contains(row.url); return row }
            grow(column)
            column.view.show(column.rows, empty: String(localized: "Empty"))
            column.view.selected = column.rows.firstIndex(where: \.lit)
            if column.view.selected != nil { activate(level) }
        }
    }

    // MARK: Columns

    private static let width: CGFloat = 224, rowHeight: CGFloat = 26

    private func open(_ folder: URL, at p: CGPoint, over frame: CGRect) {
        close()
        guard let screen = NSScreen.screens.first(where: { space.flip($0.frame).contains(p) }) else { return }
        let panel = MorphPanel(screen: screen)
        panel.onKey = { [weak self] in self?.key($0) ?? false }
        self.panel = panel
        origin = CGRect(x: p.x - 6, y: p.y - 6, width: 12, height: 12)
        base = frame
        query = ""; naming = nil
        if isDropping {
            // Holds the file over the folder itself, or Finder would open it underneath.
            let zone = DropZone(frame: panel.local(frame, space))
            zone.accepts = { [weak self] in self?.operation($0) ?? [] }
            zone.onDrop = { [weak self] copy in if let self, let first = self.columns.first { self.put(.none, first, copy: copy) } }
            panel.setZone(zone)
        }
        add(folder, after: nil, from: origin)
    }
    private var base = CGRect.null

    private var leftward = false
    private func add(_ folder: URL, after parent: Int?, from start: CGRect, rows given: [Row]? = nil) {
        guard let panel, let screen = panel.screen ?? NSScreen.main else { return }
        cut(to: (parent ?? -1) + 1)
        let rows = given ?? contents(folder)
        let area = space.flip(screen.visibleFrame)
        let foot: CGFloat = given == nil && isDropping && preferences.newFolders ? 34 : 0
        let height = min(area.height - 20, max(70, CGFloat(rows.count) * Self.rowHeight + 46 + foot), 440)
        let level = CGFloat(columns.count), step = Self.width + 8
        if columns.isEmpty { leftward = false }
        // Without room on the right the second column opens on the left, as menus do, so that the
        // first stays under the pointer.
        if columns.count == 1, origin.maxX + 14 + step + Self.width > area.maxX - 6 {
            leftward = global(columns[0].drop.goal).minX - step >= area.minX + 6
        } else if columns.count == 1 { leftward = false }
        var x = origin.maxX + 14 + level * step
        if leftward, let last = columns.last {
            x = global(last.drop.goal).minX - step
            if x < area.minX + 6 {
                let shift = area.minX + 6 - x
                for c in columns { c.drop.move(to: c.drop.goal.offsetBy(dx: shift, dy: 0)) }
                x += shift
            }
        } else if x + Self.width > area.maxX - 6 {
            // No room on the right: the earlier columns make way.
            let shift = x + Self.width - (area.maxX - 6)
            for c in columns { c.drop.move(to: c.drop.goal.offsetBy(dx: -shift, dy: 0)) }
            origin.origin.x -= shift
            x -= shift
        }
        let y = max(area.minY + 8, min(start.midY - 40, area.maxY - 8 - height))
        let r = CGRect(x: x, y: y, width: Self.width, height: height)
        let drop = Drop(look: preferences.look, radius: 20, from: panel.local(start, space), to: panel.local(r, space))
        let view = ColumnView(size: r.size, title: given == nil ? FileManager.default.displayName(atPath: folder.path) : query, look: preferences.look, footer: foot > 0)
        drop.body.addSubview(view)
        let column = Column(folder: folder, drop: drop, view: view)
        column.rows = rows; column.isSearch = given != nil
        columns.append(column)
        view.show(rows, empty: isDropping ? String(localized: "No folders inside") : String(localized: "Empty"))
        view.accepts = { [weak self] in self?.operation($0) ?? [] }
        view.onDragOver = { [weak self, weak column] spot in if let self, let column { self.over(spot, column) } }
        view.onDrop = { [weak self, weak column] spot, copy in if let self, let column { self.put(spot, column, copy: copy) } }
        view.onPress = { [weak self, weak column] i in if let self, let column { self.pressRow(i, column) } }
        view.onOpenFile = { NSWorkspace.shared.open($0) }
        panel.add([drop], under: columns.dropLast().last?.drop)
        panel.pointer(at: Pointer.location, space)
    }

    /// Makes room for one more row, downwards if it can.
    private func grow(_ column: Column) {
        guard let panel, let screen = panel.screen ?? NSScreen.main else { return }
        let area = space.flip(screen.visibleFrame)
        var r = global(column.drop.goal)
        r.size.height = max(r.height, min(area.height - 20, CGFloat(column.rows.count) * Self.rowHeight + 80, 440))
        r.origin.y = max(area.minY + 8, min(r.minY, area.maxY - 8 - r.height))
        column.drop.resize(to: panel.local(r, space))
        panel.wake()
    }

    private func cut(to count: Int) {
        guard let panel, columns.count > count else { return }
        for c in columns[count...] {
            c.drop.move(to: c.drop.goal.insetBy(dx: c.drop.goal.width * 0.35, dy: c.drop.goal.height * 0.35), showing: false)
            let drop = c.drop
            panel.whenSettled { [weak panel] in panel?.remove(drop) }
        }
        columns.removeSubrange(count...)
    }

    private var region: CGRect {
        columns.reduce(base.isNull ? CGRect.null : base) { $0.union(global($1.drop.goal).insetBy(dx: -12, dy: -12)) }
    }
    private func global(_ r: CGRect) -> CGRect {
        guard let panel else { return .null }
        return space.flip(r.offsetBy(dx: panel.frame.minX, dy: panel.frame.minY))
    }

    private func contents(_ folder: URL) -> [Row] {
        let keys: [URLResourceKey] = [.isDirectoryKey, .isPackageKey, .contentModificationDateKey]
        let all = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys, options: .skipsHiddenFiles)) ?? []
        var rows = all.map { Row(url: $0.standardizedFileURL, name: FileManager.default.displayName(atPath: $0.path), isFolder: FinderItem.isFolder($0)) }
            .filter { ($0.isFolder || !isDropping) && !files.contains($0.url) }
            .sorted { ($0.isFolder ? 0 : 1, $0.name.lowercased()) < ($1.isFolder ? 0 : 1, $1.name.lowercased()) }
        guard isDropping, let file = files.first else { return rows }
        if preferences.sameKindFirst, rows.count <= 60 {
            // Folders that already hold files like this one.
            let ext = file.pathExtension.lowercased()
            let holding = Set(rows.filter { row in
                ((try? FileManager.default.contentsOfDirectory(atPath: row.url.path)) ?? []).prefix(300).contains { ($0 as NSString).pathExtension.lowercased() == ext }
            }.map(\.url))
            rows = rows.filter { holding.contains($0.url) } + rows.filter { !holding.contains($0.url) }
        }
        if preferences.rememberPlaces {
            let recent = destinations.recent(inside: folder.path, limit: 3).compactMap { Destinations.step(from: folder.path, towards: $0) }
            for path in recent.reversed() { if let i = rows.firstIndex(where: { $0.url.path == path }) { rows.insert(rows.remove(at: i), at: 0) } }
            if let best = destinations.best(for: file.lastPathComponent, inside: folder.path), let next = Destinations.step(from: folder.path, towards: best),
               let i = rows.firstIndex(where: { $0.url.path == next }) {
                var row = rows.remove(at: i); row.lit = true
                rows.insert(row, at: 0)
            }
        }
        return rows
    }

    // MARK: Steering

    private func operation(_ info: any NSDraggingInfo) -> NSDragOperation {
        let mask = info.draggingSourceOperationMask
        if NSEvent.modifierFlags.contains(.option), mask.contains(.copy) { return .copy }
        // Some apps only offer a copy. The file is still moved, unless Option is held.
        return mask.contains(.move) ? .move : mask.contains(.generic) ? .generic : mask.contains(.copy) ? .copy : []
    }

    private func over(_ spot: ColumnView.Spot, _ column: Column) {
        guard let level = columns.firstIndex(where: { $0 === column }) else { return }
        let target: Target?
        switch spot {
        case .row(let i): target = .row(level, column.rows[i].url)
        case .footer: target = column.made == nil ? .newFolder(level) : nil
        case .none: target = nil
        }
        // The rows also move under a file held still, as the column grows for the new one.
        if case .row(let i) = spot, let made = column.made, column.rows[i].url != made.url, hypot(Pointer.location.x - made.at.x, Pointer.location.y - made.at.y) > 8 { column.made = nil }
        guard naming == nil || target != .newFolder(level) else { return }
        // Called again and again while the pointer is over the column, even when it is still.
        guard case .open(let t)? = steer.update(on: target, at: ProcessInfo.processInfo.systemUptime) else { return }
        steer.reset()
        switch t {
        case .row(let l, let url):
            if columns.indices.contains(l + 1), columns[l + 1].folder == url, !columns[l + 1].isSearch { return }
            add(url, after: l, from: rowFrame(column, url))
        case .newFolder(let l):
            naming = l
            columns[l].view.startNaming()
            if let panel, let field = columns[l].view.nameField { panel.makeKey(); panel.makeFirstResponder(field) }
        }
    }

    private func rowFrame(_ column: Column, _ url: URL) -> CGRect {
        let f = global(column.drop.goal)
        guard let i = column.rows.firstIndex(where: { $0.url == url }), let panel else { return f }
        let r = column.view.rowRect(i) // In the column's own coordinates, which match the drop's.
        return space.flip(CGRect(x: column.drop.goal.minX + r.minX, y: column.drop.goal.minY + r.minY, width: r.width, height: r.height).offsetBy(dx: panel.frame.minX, dy: panel.frame.minY))
    }

    private func put(_ spot: ColumnView.Spot, _ column: Column, copy: Bool) {
        var folder = column.folder
        if case .row(let i) = spot { folder = column.rows[i].url }
        else if let made = column.made { folder = made.url } // On New Folder, or in the gap above it.
        else if column.isSearch { return }
        place(in: folder, copy: copy)
    }

    private func place(in folder: URL, copy: Bool) {
        let moving = files
        files = []
        for f in moving { destinations.record(f.lastPathComponent, to: folder.path, at: Date()) }
        if preferences.rememberPlaces { UserDefaults.standard.set(try? JSONEncoder().encode(destinations), forKey: "destinations") }
        close()
        let look = preferences.look
        Task { await FileWork.placeAndTell(moving, in: folder, copy: copy, look: look) }
    }

    private func pressRow(_ i: Int, _ column: Column) {
        guard let level = columns.firstIndex(where: { $0 === column }), column.rows.indices.contains(i) else { return }
        columns.forEach { if $0 !== column { $0.view.isActive = false } }
        column.view.selected = i; column.view.isActive = true
        if column.rows[i].isFolder { add(column.rows[i].url, after: level, from: rowFrame(column, column.rows[i].url)) } else { cut(to: level + 1) }
        refreshPreview()
    }

    // MARK: Keys

    private func key(_ event: NSEvent) -> Bool {
        if let level = naming, columns.indices.contains(level) {
            switch event.keyCode {
            case 53: naming = nil; columns[level].view.endNaming(); return true
            case 36, 76:
                let name = columns[level].view.nameField?.stringValue.trimmingCharacters(in: .whitespaces) ?? ""
                naming = nil
                columns[level].view.endNaming()
                guard !name.isEmpty, !name.contains("/") else { return true }
                let url = FileWork.free(name, in: columns[level].folder)
                guard (try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)) != nil else { NSSound.beep(); return true }
                // At the end, so that it comes up under the held file, ready for it.
                let column = columns[level]
                column.rows.append(Row(url: url.standardizedFileURL, name: name, isFolder: true, lit: true))
                column.made = (url.standardizedFileURL, Pointer.location)
                grow(column)
                column.view.show(column.rows, empty: "", toEnd: true)
                add(url.standardizedFileURL, after: level, from: rowFrame(column, url.standardizedFileURL))
                return true
            default: return false // The text field takes it.
            }
        }
        guard !event.modifierFlags.contains(.command) else { return false }
        let active = columns.lastIndex { $0.view.isActive } ?? 0
        switch event.keyCode {
        case 53: if query.isEmpty { close(); files = [] } else { query = ""; find() }
        case 51: query = String(query.dropLast()); find()
        case 125: moveSelection(active, 1)
        case 126: moveSelection(active, -1)
        case 123: if active > 0 { activate(active - 1) }
        case 124, 36, 76:
            guard columns.indices.contains(active), let i = columns[active].view.selected, columns[active].rows.indices.contains(i) else { moveSelection(active, 1); return true }
            let row = columns[active].rows[i]
            if row.isFolder {
                add(row.url, after: active, from: rowFrame(columns[active], row.url))
                activate(columns.count - 1)
            } else if event.keyCode != 124 { NSWorkspace.shared.open(row.url); close() }
        case 49 where query.isEmpty: QuickLook.shared.toggle(selectedURL.map { [$0] } ?? [], over: panel)
        default:
            guard let text = event.characters, !text.isEmpty, text.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) && $0.value < 0xF700 }) else { return false }
            query += text; find()
        }
        return true
    }

    private func activate(_ level: Int) {
        guard columns.indices.contains(level) else { return }
        for (i, c) in columns.enumerated() { c.view.isActive = i == level }
        if columns[level].view.selected == nil, !columns[level].rows.isEmpty { columns[level].view.selected = 0 }
        refreshPreview()
    }
    private func moveSelection(_ level: Int, _ d: Int) {
        guard columns.indices.contains(level), !columns[level].rows.isEmpty else { return }
        let now = columns[level].view.selected
        columns[level].view.selected = now.map { max(0, min(columns[level].rows.count - 1, $0 + d)) } ?? 0
        activate(level)
    }

    /// Finds folders by name at any depth under the first column.
    private func find() {
        search?.cancel()
        guard let root = root, let panel else { return }
        guard !query.isEmpty else { add(root, after: nil, from: origin); return }
        let query = query, look = isDropping
        search = Task { @MainActor [weak self] in
            let found = await Task.detached(priority: .userInitiated) { Self.folders(under: root, matching: query) }.value
            guard !Task.isCancelled, let self, self.panel === panel, self.query == query else { return }
            let rows = found.map { path -> Row in
                let url = URL(fileURLWithPath: path, isDirectory: true)
                let above = String(url.deletingLastPathComponent().path.dropFirst(root.path.count).drop { $0 == "/" })
                return Row(url: url, name: url.lastPathComponent, isFolder: true, path: above.isEmpty ? nil : above.replacingOccurrences(of: "/", with: " › "))
            }
            _ = look
            self.add(root, after: nil, from: self.origin, rows: rows)
        }
    }
    private var root: URL? { columns.first?.folder }

    nonisolated private static func folders(under root: URL, matching query: String) -> [String] {
        let started = Date()
        guard let all = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey, .isPackageKey], options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return [] }
        var paths: [String] = []
        for case let url as URL in all {
            guard let v = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey]), v.isDirectory == true, v.isPackage != true else { continue }
            paths.append(url.path)
            if Date().timeIntervalSince(started) > 1.2 || Task.isCancelled { break } // A huge tree gives what was found so far.
        }
        return Array(FolderRank.order(paths, query: query).prefix(40))
    }

    // MARK: Quick Look

    private var selectedURL: URL? {
        guard let c = columns.last(where: { $0.view.isActive }), let i = c.view.selected, c.rows.indices.contains(i) else { return nil }
        return c.rows[i].url
    }
    private func refreshPreview() { QuickLook.shared.follow(selectedURL.map { [$0] } ?? []) }

    func close() {
        search?.cancel(); timer?.cancel()
        hover.reset(); steer.reset()
        QuickLook.shared.close()
        guard let panel else { return }
        let end = panel.local(origin, space)
        panel.tuck { _ in end }
        self.panel = nil; columns = []; naming = nil; base = .null; staysUntil = 0
    }
}

/// Takes a drag without showing anything.
@MainActor
final class DropZone: NSView {
    var accepts: (any NSDraggingInfo) -> NSDragOperation = { _ in [] }
    var onDrop: (Bool) -> Void = { _ in }
    var onDropURLs: ([URL]) -> Void = { _ in }
    override init(frame: NSRect) { super.init(frame: frame); registerForDraggedTypes([.fileURL]) }
    required init?(coder: NSCoder) { nil }
    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation { Log.note("a held file has reached a drop zone"); return accepts(sender) }
    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation { accepts(sender) }
    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        onDrop(NSEvent.modifierFlags.contains(.option))
        onDropURLs(sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? [])
        return true
    }
}

/// One folder's rows. A drop target while a file is in hand, a drag source otherwise.
@MainActor
final class ColumnView: NSView, NSDraggingSource {
    enum Spot: Equatable { case row(Int), footer, none }
    var accepts: (any NSDraggingInfo) -> NSDragOperation = { _ in [] }
    var onDragOver: (Spot) -> Void = { _ in }
    var onDrop: (Spot, Bool) -> Void = { _, _ in }
    var onPress: (Int) -> Void = { _ in }
    var onOpenFile: (URL) -> Void = { _ in }
    var selected: Int? { didSet { paint(); if let selected, rows.indices.contains(selected) { rows[selected].scrollToVisible(rows[selected].bounds) } } }
    var isActive = false { didSet { paint() } }
    private(set) var nameField: NSTextField?
    private let scroll = NSScrollView(), list = Flipped(), empty = NSTextField(labelWithString: "")
    private let footer: NSTextField?
    private var rows: [RowView] = []
    private var hot: Spot = .none { didSet { if hot != oldValue { paint() } } }
    private let look: Look
    private static let rowHeight: CGFloat = 26

    init(size: CGSize, title: String, look: Look, footer hasFooter: Bool) {
        self.look = look
        footer = hasFooter ? NSTextField(labelWithString: "＋ " + String(localized: "New Folder")) : nil
        super.init(frame: CGRect(origin: .zero, size: size))
        let head = NSTextField(labelWithString: title)
        head.font = look.titleFont(12, .semibold); head.textColor = .secondaryLabelColor; head.lineBreakMode = .byTruncatingMiddle
        head.frame = CGRect(x: 16, y: size.height - 27, width: size.width - 32, height: 17)
        let foot: CGFloat = hasFooter ? 34 : 8
        scroll.frame = CGRect(x: 0, y: foot, width: size.width, height: size.height - 34 - foot)
        scroll.drawsBackground = false; scroll.hasVerticalScroller = true; scroll.scrollerStyle = .overlay
        scroll.documentView = list
        empty.frame = CGRect(x: 16, y: size.height - 56, width: size.width - 32, height: 17)
        empty.font = .systemFont(ofSize: 12); empty.textColor = .tertiaryLabelColor
        [head, scroll, empty].forEach(addSubview)
        // The column can grow by a row.
        autoresizingMask = [.width, .height]; head.autoresizingMask = .minYMargin; empty.autoresizingMask = .minYMargin; scroll.autoresizingMask = .height
        if let footer {
            footer.font = .systemFont(ofSize: 12); footer.textColor = .secondaryLabelColor
            footer.frame = CGRect(x: 16, y: 10, width: size.width - 32, height: 17)
            addSubview(footer)
        }
        registerForDraggedTypes([.fileURL])
    }
    required init?(coder: NSCoder) { nil }

    func show(_ new: [FolderColumns.Row], empty text: String, toEnd: Bool = false) {
        rows.forEach { $0.removeFromSuperview() }
        rows = new.map { RowView($0, look: look) }
        list.frame = CGRect(x: 0, y: 0, width: bounds.width, height: max(scroll.bounds.height, CGFloat(rows.count) * Self.rowHeight))
        for (i, r) in rows.enumerated() {
            r.frame = CGRect(x: 8, y: CGFloat(i) * Self.rowHeight, width: bounds.width - 16, height: Self.rowHeight)
            r.press = { [weak self] in self?.onPress(i) }
            list.addSubview(r)
        }
        empty.stringValue = text; empty.isHidden = !rows.isEmpty
        list.scroll(CGPoint(x: 0, y: toEnd ? max(0, list.frame.height - scroll.bounds.height) : 0))
        paint()
    }

    func rowRect(_ i: Int) -> CGRect { convert(rows[i].bounds, from: rows[i]) }

    func startNaming() {
        guard nameField == nil, let footer else { return }
        let field = NSTextField(string: "")
        field.placeholderString = String(localized: "Folder name")
        field.frame = CGRect(x: 12, y: 6, width: bounds.width - 24, height: 24)
        field.bezelStyle = .roundedBezel
        field.unregisterDraggedTypes()
        footer.isHidden = true
        addSubview(field)
        nameField = field
    }
    func endNaming() { nameField?.removeFromSuperview(); nameField = nil; footer?.isHidden = false }

    private func paint() {
        for (i, r) in rows.enumerated() { r.tone = hot == .row(i) ? 0.9 : (i == selected ? (isActive ? 0.9 : 0.35) : 0) }
        footer?.textColor = hot == .footer ? .controlAccentColor : .secondaryLabelColor
    }

    private func spot(_ info: any NSDraggingInfo) -> Spot {
        let p = convert(info.draggingLocation, from: nil)
        if footer != nil, p.y < 34 { return .footer }
        guard scroll.frame.contains(p) else { return .none }
        // Near an end, more rows come into view.
        let clip = scroll.contentView, y = clip.bounds.minY
        if p.y > scroll.frame.maxY - 14 { clip.scroll(to: CGPoint(x: 0, y: max(0, y - 6))) }
        else if p.y < scroll.frame.minY + 14 { clip.scroll(to: CGPoint(x: 0, y: min(max(0, list.frame.height - clip.bounds.height), y + 6))) }
        let i = Int(list.convert(p, from: self).y / Self.rowHeight)
        return rows.indices.contains(i) ? .row(i) : .none
    }
    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation { Log.note("a held file has reached a column"); return draggingUpdated(sender) }
    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        hot = spot(sender)
        onDragOver(hot)
        return accepts(sender)
    }
    override func draggingExited(_ sender: (any NSDraggingInfo)?) { hot = .none }
    /// A small icon beside the pointer. A large one, as from a desktop, would cover the names.
    override func updateDraggingItemsForDrag(_ sender: (any NSDraggingInfo)?) {
        guard let sender else { return }
        let p = convert(sender.draggingLocation, from: nil)
        sender.enumerateDraggingItems(options: [], for: self, classes: [NSURL.self], searchOptions: [.urlReadingFileURLsOnly: true]) { item, i, _ in
            guard let url = item.item as? URL else { return }
            item.setDraggingFrame(CGRect(x: p.x + 8, y: p.y - 24 - CGFloat(min(i, 3)) * 4, width: 16, height: 16), contents: NSWorkspace.shared.icon(forFile: url.path))
        }
    }
    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        let where_ = spot(sender), copy = NSEvent.modifierFlags.contains(.option)
        sender.animatesToDestination = false
        onDrop(where_, copy)
        return true
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation { [.copy, .move, .generic, .link] }
    func draggingSession(_ session: NSDraggingSession, movedTo screenPoint: NSPoint) { (window as? MorphPanel)?.dragMoved(to: screenPoint) }

    private final class Flipped: NSView { override var isFlipped: Bool { true } }

    @MainActor
    private final class RowView: NSView {
        var press: () -> Void = {}
        var tone: CGFloat = 0 { didSet { if tone != oldValue { update() } } }
        private let row: FolderColumns.Row
        private let icon = NSImageView(), label = NSTextField(labelWithString: "")
        private var start: NSEvent?

        init(_ row: FolderColumns.Row, look: Look) {
            self.row = row
            super.init(frame: .zero)
            wantsLayer = true
            layer?.cornerRadius = 7; layer?.cornerCurve = .continuous
            icon.image = NSWorkspace.shared.icon(forFile: row.url.path)
            icon.frame = CGRect(x: 7, y: 5, width: 16, height: 16)
            icon.unregisterDraggedTypes()
            let text = NSMutableAttributedString(string: row.name, attributes: [.font: NSFont.systemFont(ofSize: 13, weight: row.lit ? .semibold : .regular), .foregroundColor: NSColor.labelColor])
            if let path = row.path { text.append(NSAttributedString(string: "  " + path, attributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor])) }
            label.attributedStringValue = text
            label.lineBreakMode = .byTruncatingTail
            [icon, label].forEach(addSubview)
            setAccessibilityElement(true)
            setAccessibilityRole(.button)
            setAccessibilityLabel(row.name)
            update()
        }
        required init?(coder: NSCoder) { nil }
        override func layout() { super.layout(); label.frame = CGRect(x: 30, y: 5, width: bounds.width - 38, height: 17) }
        private func update() {
            let color = tone > 0 ? NSColor.controlAccentColor.withAlphaComponent(0.55 * tone) : row.lit ? NSColor.controlAccentColor.withAlphaComponent(0.18) : .clear
            layer?.backgroundColor = color.cgColor
        }
        override func hitTest(_ point: NSPoint) -> NSView? { frame.contains(point) ? self : nil }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func mouseDown(with event: NSEvent) { start = event }
        override func mouseUp(with event: NSEvent) {
            if event.clickCount == 2, !row.isFolder { (superview?.superview?.superview?.superview as? ColumnView)?.onOpenFile(row.url); return }
            if start != nil { press() }
            start = nil
        }
        override func mouseDragged(with event: NSEvent) {
            guard let from = start, hypot(event.locationInWindow.x - from.locationInWindow.x, event.locationInWindow.y - from.locationInWindow.y) > 4 else { return }
            start = nil
            var view: NSView? = superview
            while view != nil, !(view is ColumnView) { view = view?.superview }
            guard let source = view as? ColumnView else { return }
            let item = NSDraggingItem(pasteboardWriter: row.url as NSURL)
            item.setDraggingFrame(CGRect(x: 0, y: 0, width: 32, height: 32), contents: NSWorkspace.shared.icon(forFile: row.url.path))
            beginDraggingSession(with: [item], event: event, source: source)
        }
        override func accessibilityPerformPress() -> Bool { press(); return true }
    }
}
