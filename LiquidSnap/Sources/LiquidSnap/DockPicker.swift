import AppKit
import SnapCore

/// Rest on an app in the Dock and its windows come out as drops, to be found and chosen.
@MainActor
final class DockPicker {
    private struct Choice {
        enum Place { case here(AXWindow), elsewhere(AXUIElement) }
        let title: String
        let key: WindowKey?
        let place: Place
        let note: String?
    }

    private final class Card: Drop {
        let choice: Choice
        let view: CardView
        init(_ choice: Choice, look: Look, icon: NSImage?, from: CGRect, to: CGRect, delay: Double) {
            self.choice = choice
            view = CardView(title: choice.title, note: choice.note, icon: icon, look: look)
            super.init(look: look, radius: 18, from: from, to: to, delay: delay)
            view.frame = body.bounds
            body.addSubview(view)
        }
    }

    static let cardSize = CGSize(width: 208, height: 156)

    var preferences = Preferences() { didSet { dwell.delay = preferences.dockDelay } }
    private var dwell = Dwell<URL>(delay: Preferences().dockDelay)
    /// The app under the pointer in the Dock.
    private(set) var hovered: DockApp?
    private var asking = false, askAgain = false
    private var timer: Task<Void, Never>?
    private var generation = 0

    private var panel: MorphPanel?
    private var owner: DockApp?
    private var pid: pid_t = 0
    private var cards: [Card] = []
    private var visible: [Card] = []
    private var selected = 0
    private var query = ""
    private var searchLabel: Drop?
    private var region = CGRect.null // Where the pointer may be without closing.

    private var space: ScreenSpace { ScreenSpace(primaryHeight: NSScreen.screens.first?.frame.height ?? 0) }

    // MARK: Pointer

    func pointerMoved(_ p: CGPoint) {
        panel?.pointer(at: p, space)
        if panel != nil, let i = visible.firstIndex(where: { global($0.goal).contains(p) }), i != selected { select(i) }
        guard preferences.dockOnRest || panel != nil else { return }
        guard isNearDock(p) else {
            if hovered != nil || panel != nil || dwell.deadline != nil { hovered = nil; rest() }
            return
        }
        askDock()
    }

    func pressed(_ p: CGPoint) {
        // A click on the Dock or elsewhere is meant for what is there.
        if panel != nil, !visible.contains(where: { global($0.goal).contains(p) }) { close() }
        if isNearDock(p) { dwell.reset(); timer?.cancel(); hovered = nil }
    }

    /// The shortcut on a Dock icon. Returns false if the pointer isn't on one.
    func openNow(at p: CGPoint) async -> Bool {
        guard isNearDock(p), let dock = DockIcons.pid,
              let app = await AXQueues.run(pid: dock, { DockIcons.app(at: p, dock: dock) }) else { return false }
        hovered = app
        await open(app)
        return true
    }

    private func isNearDock(_ p: CGPoint) -> Bool {
        guard let screen = NSScreen.screens.map({ space.flip($0.frame) }).first(where: { $0.insetBy(dx: -1, dy: -1).contains(p) }) else { return false }
        switch DockIcons.edge {
        case .bottom: return screen.maxY - p.y < 150
        case .left: return p.x - screen.minX < 150
        case .right: return screen.maxX - p.x < 150
        }
    }

    /// One question at a time, always about the newest position.
    private func askDock() {
        guard !asking else { askAgain = true; return }
        guard let dock = DockIcons.pid else { return }
        asking = true
        let p = Pointer.location
        Task { @MainActor in
            let app = await AXQueues.run(pid: dock) { DockIcons.app(at: p, dock: dock) }
            asking = false
            hovered = app
            rest()
            if askAgain { askAgain = false; if isNearDock(Pointer.location) { askDock() } }
        }
    }

    private func rest() {
        let now = ProcessInfo.processInfo.systemUptime
        let event = dwell.update(on: hovered?.url, inside: panel != nil && region.contains(Pointer.location), at: now)
        switch event {
        case .open: if let app = hovered { Task { await open(app) } }
        case .close: close()
        case nil: break
        }
        timer?.cancel()
        guard let deadline = dwell.deadline else { return }
        timer = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(max(0.005, deadline - now)))
            if !Task.isCancelled { self?.rest() }
        }
    }

    // MARK: Opening

    private func open(_ app: DockApp) async {
        generation += 1
        let mine = generation
        tuck()
        guard let running = NSWorkspace.shared.runningApplications.first(where: { $0.bundleURL?.standardizedFileURL == app.url }),
              let screen = NSScreen.screens.first(where: { space.flip($0.frame).intersects(app.frame) }) else { return }
        let pid = running.processIdentifier
        let choices = await choices(pid: pid, name: app.name)
        guard mine == generation, !choices.isEmpty, hovered == app || region.contains(Pointer.location) else { return }
        let icon = NSWorkspace.shared.icon(forFile: app.url.path)

        let panel = MorphPanel(screen: screen)
        panel.onKey = { [weak self] in self?.key($0) ?? false }
        self.panel = panel
        owner = app; self.pid = pid; query = ""; selected = 0
        let grid = grid(choices.count, on: screen, app)
        cards = zip(choices, grid.frames).enumerated().map { i, pair in
            let (choice, frame) = pair
            let start = app.frame.insetBy(dx: app.frame.width * 0.25, dy: app.frame.height * 0.25)
            let card = Card(choice, look: preferences.look, icon: icon, from: panel.local(start, space), to: panel.local(frame, space), delay: Double(i) * 0.035)
            card.view.onPress = { [weak self, weak card] in if let card { self?.choose(card) } }
            card.view.onClose = { [weak self, weak card] in if let card { self?.closeWindow(card) } }
            return card
        }
        visible = cards
        updateRegion()
        panel.add(cards)
        panel.pointer(at: Pointer.location, space)
        cards.first?.view.isSelected = true

        guard CGPreflightScreenCaptureAccess(), let content = try? await WindowCapture.shareableContent() else { return }
        for card in cards {
            guard let key = card.choice.key else { continue }
            Task { @MainActor in
                if let image = try? await WindowCapture.thumbnail(key, fitting: Self.cardSize, scale: screen.backingScaleFactor, in: content) {
                    card.view.show(image)
                }
            }
        }
    }

    private func choices(pid: pid_t, name: String) async -> [Choice] {
        let minimizedToo = preferences.dockMinimized
        let here = await AXQueues.run(pid: pid) { AXWindow.windows(pid: pid, appName: name, minimizedToo: minimizedToo, fullScreenToo: true) }
        var result = here.map { w in
            Choice(title: w.title.isEmpty ? name : w.title, key: w.windowID, place: .here(w), note: w.isMinimized ? "Minimized" : nil)
        }
        let known = Set(here.compactMap(\.windowID))
        let others = ListedWindow.elsewhere(pid: pid).filter { !known.contains($0.key) && $0.frame.width >= 160 && $0.frame.height >= 100 }
        if !others.isEmpty {
            let menu = await AXQueues.run(pid: pid) { AXWindow.windowMenu(pid: pid) }
            let titles = Set(here.map(\.title))
            for w in others where !titles.contains(w.title) {
                // Apps keep hidden helper windows; the real ones are in the Window menu.
                if let item = menu[w.title] { result.append(Choice(title: w.title, key: w.key, place: .elsewhere(item), note: "Other desktop")) }
            }
        }
        return result
    }

    private func grid(_ count: Int, on screen: NSScreen, _ app: DockApp) -> DropGrid {
        let side: DropGrid.Side = switch DockIcons.edge { case .bottom: .bottom; case .left: .left; case .right: .right }
        return DropGrid(count: count, card: Self.cardSize, icon: app.frame, side: side, area: space.flip(screen.visibleFrame))
    }

    private func global(_ r: CGRect) -> CGRect {
        guard let panel else { return .null }
        return space.flip(r.offsetBy(dx: panel.frame.minX, dy: panel.frame.minY))
    }

    /// The drops, and the way to them from the icon, but not the neighbouring icons.
    private func updateRegion() {
        guard let icon = owner?.frame else { region = .null; return }
        var r = visible.map { global($0.goal) }.reduce(CGRect.null) { $0.union($1) }.insetBy(dx: -14, dy: -14)
        guard !r.isNull else { region = .null; return }
        switch DockIcons.edge {
        case .bottom: r = r.union(CGRect(x: icon.minX, y: icon.minY - 1, width: icon.width, height: 1))
        case .left: r = r.union(CGRect(x: icon.maxX, y: icon.minY, width: 1, height: icon.height))
        case .right: r = r.union(CGRect(x: icon.minX - 1, y: icon.minY, width: 1, height: icon.height))
        }
        region = r
    }

    // MARK: Keys and filtering

    private func select(_ i: Int) {
        guard visible.indices.contains(i) else { return }
        selected = i
        for (n, card) in visible.enumerated() { card.view.isSelected = n == i }
    }

    private func key(_ event: NSEvent) -> Bool {
        guard panel?.isClosing == false else { return false }
        func step(_ s: DropGrid.Step) {
            select(DropGrid(frames: visible.map { global($0.goal) }).index(from: selected, s))
        }
        if event.modifierFlags.contains(.command) {
            guard event.charactersIgnoringModifiers == "w", visible.indices.contains(selected) else { return false }
            closeWindow(visible[selected]); return true
        }
        switch event.keyCode {
        case 53: if query.isEmpty { close() } else { query = ""; filter() }
        case 36, 76: if visible.indices.contains(selected) { choose(visible[selected]) }
        case 123: step(.left)
        case 124: step(.right)
        case 125: step(.down)
        case 126: step(.up)
        case 51: query = String(query.dropLast()); filter()
        default:
            guard let text = event.characters, !text.isEmpty, text.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) && $0.value < 0xF700 }) else { return false }
            query += text; filter()
        }
        return true
    }

    private func filter() {
        guard let panel, let owner, let screen = panel.screen ?? NSScreen.main else { return }
        visible = cards.filter { TextMatch.matches(query, $0.choice.title) }
        let grid = grid(visible.count, on: screen, owner)
        let home = panel.local(owner.frame.insetBy(dx: owner.frame.width * 0.3, dy: owner.frame.height * 0.3), space)
        for card in cards {
            if let i = visible.firstIndex(where: { $0 === card }) { card.move(to: panel.local(grid.frames[i], space)) }
            else { card.move(to: home, showing: false) }
        }
        select(0)
        showQuery(panel, above: visible.isEmpty ? nil : grid.frames, owner, screen)
        updateRegion()
        panel.wake()
    }

    private func showQuery(_ panel: MorphPanel, above frames: [CGRect]?, _ owner: DockApp, _ screen: NSScreen) {
        if let old = searchLabel { panel.remove(old); searchLabel = nil }
        guard !query.isEmpty else { return }
        let label = NSTextField(labelWithString: visible.isEmpty ? "No window matches “\(query)”" : query)
        label.font = preferences.look.titleFont(14)
        label.sizeToFit()
        let size = CGSize(width: min(420, label.frame.width + 32), height: 34)
        let top = (frames ?? []).reduce(CGRect.null) { $0.union($1) }
        let area = space.flip(screen.visibleFrame)
        let x = (top.isNull ? owner.frame.midX : top.midX) - size.width / 2
        let y = top.isNull ? min(owner.frame.minY - 60, area.maxY - 40) : max(area.minY + 4, top.minY - 46)
        let r = panel.local(CGRect(x: max(area.minX + 8, min(x, area.maxX - size.width - 8)), y: y, width: size.width, height: size.height), space)
        let drop = Drop(look: preferences.look, radius: 17, from: r, to: r)
        label.frame = CGRect(x: 16, y: (34 - label.frame.height) / 2, width: size.width - 32, height: label.frame.height)
        drop.body.addSubview(label)
        panel.add([drop])
        searchLabel = drop
    }

    // MARK: Choosing and closing

    private func choose(_ card: Card) {
        guard let panel, !panel.isClosing else { return }
        let home = homeInPanel
        var end = home
        switch card.choice.place {
        case .here(let window):
            Task { @MainActor in
                let frame = await AXQueues.run(pid: window.pid) { () -> CGRect? in
                    if window.isMinimized { window.setMinimized(false) }
                    window.raise()
                    return try? window.readFrame()
                }
                if let frame { end = panel.local(frame, space) }
                panel.tuck { $0 === card ? end : home }
            }
        case .elsewhere(let item):
            let pid = pid
            Task {
                await AXQueues.run(pid: pid) {
                    AXWindow.activate(pid: pid)
                    AXUIElementPerformAction(item, kAXPressAction as CFString)
                }
            }
            panel.tuck { _ in home }
        }
        forget()
    }

    private func closeWindow(_ card: Card) {
        guard case .here(let window) = card.choice.place else { return }
        Task { await AXQueues.run(pid: window.pid) { window.close() } }
        card.move(to: homeInPanel, showing: false)
        cards.removeAll { $0 === card }
        if cards.isEmpty { close() } else { let keep = selected; filter(); select(min(keep, visible.count - 1)) }
    }

    private var homeInPanel: CGRect {
        guard let panel, let icon = owner?.frame else { return .zero }
        return panel.local(icon.insetBy(dx: icon.width * 0.3, dy: icon.height * 0.3), space)
    }

    func close() { generation += 1; tuck() }

    private func tuck() {
        guard let panel else { return }
        let home = homeInPanel
        panel.tuck { _ in home }
        forget()
    }

    private func forget() {
        panel = nil; owner = nil; cards = []; visible = []; searchLabel = nil; region = .null
        dwell.reset()
    }
}

/// A window's picture with its title, or the app's icon until or unless there is a picture.
@MainActor
private final class CardView: NSView {
    var onPress: () -> Void = {}
    var onClose: () -> Void = {}
    var isSelected = false { didSet { updateRing() } }
    private let picture = CALayer(), ring = CALayer()
    private let iconView = NSImageView()
    private let label: NSTextField
    private let closeButton: NSButton
    private let noteLabel: NSTextField

    init(title: String, note: String?, icon: NSImage?, look: Look) {
        label = NSTextField(labelWithString: title)
        noteLabel = NSTextField(labelWithString: note ?? "")
        closeButton = NSButton(image: NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: "Close window") ?? NSImage(), target: nil, action: nil)
        super.init(frame: .zero)
        wantsLayer = true
        picture.cornerRadius = 10
        picture.cornerCurve = .continuous
        picture.masksToBounds = true
        picture.contentsGravity = .resizeAspectFill
        picture.backgroundColor = NSColor(white: 0.5, alpha: 0.12).cgColor
        ring.cornerRadius = 12
        ring.cornerCurve = .continuous
        layer?.addSublayer(picture)
        layer?.addSublayer(ring)
        iconView.image = icon
        iconView.imageScaling = .scaleProportionallyUpOrDown
        label.font = look.titleFont(12)
        label.lineBreakMode = .byTruncatingMiddle
        label.alignment = .center
        noteLabel.font = .systemFont(ofSize: 10)
        noteLabel.textColor = .secondaryLabelColor
        noteLabel.alignment = .center
        closeButton.isBordered = false
        closeButton.target = self
        closeButton.action = #selector(closePressed)
        closeButton.isHidden = true
        [iconView, label, noteLabel, closeButton].forEach(addSubview)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(note.map { "\(title), \($0)" } ?? title)
    }

    required init?(coder: NSCoder) { nil }

    func show(_ image: CGImage) {
        picture.contents = image
        // The icon stays as a badge, so apps remain easy to tell apart.
        iconView.frame = CGRect(x: 12, y: noteLabel.stringValue.isEmpty ? 28 : 40, width: 24, height: 24)
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let foot: CGFloat = noteLabel.stringValue.isEmpty ? 30 : 42
        label.frame = CGRect(x: 10, y: foot - 24, width: bounds.width - 20, height: 17)
        noteLabel.frame = CGRect(x: 10, y: 5, width: bounds.width - 20, height: 13)
        let area = CGRect(x: 8, y: foot, width: bounds.width - 16, height: bounds.height - foot - 8)
        CATransaction.begin(); CATransaction.setDisableActions(true)
        picture.frame = area
        ring.frame = area.insetBy(dx: -2, dy: -2)
        CATransaction.commit()
        iconView.frame = picture.contents == nil ? CGRect(x: area.midX - 28, y: area.midY - 28, width: 56, height: 56)
            : CGRect(x: area.minX + 5, y: area.minY + 5, width: 24, height: 24)
        closeButton.frame = CGRect(x: area.maxX - 22, y: area.maxY - 22, width: 18, height: 18)
    }

    private func updateRing() {
        ring.borderWidth = isSelected ? 3 : 0
        ring.borderColor = NSColor.controlAccentColor.cgColor
        closeButton.isHidden = !isSelected
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) { if bounds.contains(convert(event.locationInWindow, from: nil)) { onPress() } }
    override func accessibilityPerformPress() -> Bool { onPress(); return true }
    @objc private func closePressed() { onClose() }
}
