import AppKit
import SnapCore

/// Reads and presses menu bar icons through Accessibility. Every call can block on an app, so
/// make them on an AX queue.
enum BarItems {
    struct Found: @unchecked Sendable {
        let item: BarItem
        let name: String
        let element: AXUIElement
        /// What macOS's own list of menu bar apps calls it.
        var owner: String? { NSRunningApplication(processIdentifier: item.pid).flatMap { BarSwitches.owner(id: $0.bundleIdentifier, file: $0.executableURL) } }
    }

    /// The system icon at a point, and its frame.
    static func icon(at p: CGPoint) -> (icon: BarIcon, frame: CGRect)? {
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, AXWindow.messagingTimeout)
        var found: AXUIElement?
        guard AXUIElementCopyElementAtPosition(system, Float(p.x), Float(p.y), &found) == .success, var e = found else { return nil }
        for _ in 0..<4 {
            AXUIElementSetMessagingTimeout(e, AXWindow.messagingTimeout)
            if let id = (try? AXWindow.copy(e, kAXIdentifierAttribute)) as? String, let icon = BarIcon(identifier: id), let frame = try? AXWindow.frame(of: e) { return (icon, frame) }
            guard let up = AXWindow.related(e, kAXParentAttribute) else { return nil }
            e = up
        }
        return nil
    }

    /// Every icon in the bar, by the app that owns it.
    static func all(_ apps: [(pid: pid_t, name: String, id: String?)]) -> [Found] {
        apps.flatMap { app -> [Found] in
            let e = AXUIElementCreateApplication(app.pid)
            AXUIElementSetMessagingTimeout(e, 0.1)
            guard let bar = AXWindow.related(e, "AXExtrasMenuBar") else { return [] }
            return ((try? AXWindow.copy(bar, kAXChildrenAttribute)) as? [AXUIElement] ?? []).compactMap { child in
                guard let f = try? AXWindow.frame(of: child), f.width > 1 else { return nil }
                return Found(item: BarItem(pid: app.pid, frame: f, isSystem: app.id?.hasPrefix("com.apple.") == true), name: app.name, element: child)
            }
        }
    }
    /// Where the last menu of an app's own menu bar ends.
    static func menusEnd(_ pid: pid_t) -> CGFloat? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, AXWindow.messagingTimeout)
        guard let bar = AXWindow.related(app, kAXMenuBarAttribute) else { return nil }
        return ((try? AXWindow.copy(bar, kAXChildrenAttribute)) as? [AXUIElement])?.compactMap { try? AXWindow.frame(of: $0).maxX }.max()
    }
    @MainActor static var apps: [(pid: pid_t, name: String, id: String?)] {
        let me = ProcessInfo.processInfo.processIdentifier
        return NSWorkspace.shared.runningApplications.filter { $0.processIdentifier != me && !$0.isTerminated }.map { ($0.processIdentifier, $0.localizedName ?? "", $0.bundleIdentifier) }
    }
}

/// A line about any system icon the pointer rests on, and the menu bar's apps under one arrow.
@MainActor
final class MenuBar: NSObject {
    var preferences = Preferences() {
        didSet {
            dwell.delay = preferences.barDelay
            info.secondZone = preferences.secondZone
            apps.preferences = preferences
        }
    }
    var onSetEdge: (String) -> Void = { _ in }
    private enum Spot: Equatable { case icon(BarIcon), arrow, side }

    let apps = BarApps()
    /// Off while paused.
    var isRunning = false { didSet { if !isRunning { isPinned = false; close() }; apps.isRunning = isRunning } }

    private let info = SystemInfo()
    private var dwell = Dwell<Spot>(delay: 0.4)
    /// What the pointer is on.
    private var spot: (what: Spot, frame: CGRect)?
    /// What the drip is about. The pointer can have gone on into the drip itself.
    private var shown: (what: Spot, frame: CGRect)?
    private var asking = false, askedAt = CGPoint.zero
    private var timer: Task<Void, Never>?
    private var panel: MorphPanel?
    private var region = CGRect.null, base = CGRect.zero, area = CGRect.zero
    private var generation = 0
    private var isPinned = false, isPresenting = false, query = ""

    private var space: ScreenSpace { ScreenSpace(primaryHeight: NSScreen.screens.first?.frame.height ?? 0) }

    override init() {
        super.init()
        info.onChange = { [weak self] in self?.refresh() }
        apps.onArrow = { [weak self] in self?.arrowPressed() }
        apps.onFirstTime = { [weak self] in self?.present() }
    }

    // MARK: Pointer

    func pointerMoved(_ p: CGPoint) {
        panel?.pointer(at: p, space)
        guard let screen = NSScreen.screens.first(where: { space.flip($0.frame).insetBy(dx: -1, dy: -1).contains(p) }) else { return }
        let full = space.flip(screen.frame), bar = max(24, screen.frame.maxY - screen.visibleFrame.maxY)
        if let arrow = apps.arrowFrame, arrow.insetBy(dx: -1, dy: -1).contains(p) { spot = (.arrow, arrow); rest(); return }
        if claims(p) { spot = (.side, CGRect(x: p.x < full.midX ? full.minX : full.maxX, y: p.y, width: 0, height: 1)); rest(); return }
        guard preferences.barOnRest, p.y - full.minY <= bar else {
            if spot != nil || panel != nil || dwell.deadline != nil { spot = nil; rest() }
            return
        }
        ask(p)
    }

    /// The chosen edge brings the drip out at the side. Shared with the shelf, it has the lower half.
    func claims(_ p: CGPoint) -> Bool {
        guard preferences.barEdge != "off", let screen = NSScreen.screens.first(where: { space.flip($0.frame).insetBy(dx: -1, dy: -1).contains(p) }) else { return false }
        let f = space.flip(screen.frame), left = preferences.barEdge == "left"
        let shared = left == preferences.edgeIsLeft && (preferences.catchScreenshots || preferences.catchAirDrops || preferences.extraShelfFolder != nil)
        guard p.y > (shared ? f.midY : f.minY + 40), p.y < f.maxY - 40 else { return false }
        return left ? p.x <= f.minX + 1 : p.x >= f.maxX - 2
    }

    func pressed(_ p: CGPoint) {
        if panel != nil, !region.contains(p) { close() }
        // A click opens the icon's own menu; the line would be in its way.
        if panel != nil, base.contains(p), case .icon? = shown?.what { close() }
        if panel == nil { dwell.reset(); timer?.cancel() }
        held = NSEvent.modifierFlags.contains(.command) && preferences.barApps && isRunning ? Task { await apps.draggable(at: p) } : nil
    }

    /// The shortcut. Returns false if there is no icon here.
    func openNow(at p: CGPoint) async -> Bool {
        if let arrow = apps.arrowFrame, arrow.contains(p) { spot = (.arrow, arrow); await open(.arrow, arrow); return true }
        guard let screen = NSScreen.screens.first(where: { space.flip($0.frame).contains(p) }), p.y - space.flip(screen.frame).minY <= max(24, screen.frame.maxY - screen.visibleFrame.maxY),
              let hit = await AXQueues.run(pid: -2, { BarItems.icon(at: p) }) else { return false }
        spot = (.icon(hit.icon), hit.frame)
        await open(.icon(hit.icon), hit.frame)
        return true
    }

    private func ask(_ p: CGPoint) {
        guard !asking else { return }
        asking = true; askedAt = p
        Task { @MainActor in
            let hit = await AXQueues.run(pid: -2) { BarItems.icon(at: p) }
            asking = false
            spot = hit.map { (.icon($0.icon), $0.frame) }
            rest()
            let now = Pointer.location
            if now != askedAt { pointerMoved(now) }
        }
    }

    private func rest() {
        guard !isPinned, !isPresenting else { return }
        let now = ProcessInfo.processInfo.systemUptime
        switch dwell.update(on: spot?.what, inside: panel != nil && region.contains(Pointer.location), at: now) {
        case .open(let what): if let f = spot?.frame { Task { await open(what, f) } }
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

    // MARK: The drip

    private func refresh() { if let shown { Task { await open(shown.what, shown.frame) } } }

    private func open(_ what: Spot, _ frame: CGRect, tries: Int = 3) async {
        generation += 1
        let mine = generation
        let lines: [InfoLine]
        switch what {
        case .icon(let icon): lines = await info.lines(for: icon)
        case .arrow, .side: lines = await info.summary() + folderLine
        }
        let apps = what == .arrow || what == .side ? await self.apps.hidden() : []
        guard mine == generation, spot?.what == what || shown?.what == what || isPinned else { return }
        if lines.isEmpty, apps.isEmpty, what != .arrow {
            // While the icons are on their way out of the bar there is nothing to show yet.
            guard what == .side, tries > 0 else { return }
            try? await Task.sleep(for: .milliseconds(800))
            if mine == generation, spot?.what == what { await open(what, frame, tries: tries - 1) }
            return
        }
        show(what, frame, lines, apps)
    }

    private var folderLine: [InfoLine] {
        guard preferences.barApps, apps.needsFolder else { return [] }
        return [InfoLine(text: String(localized: "Your icons are still in the menu bar"), button: String(localized: "Allow…")) { [weak self] in
            self?.isPinned = false
            self?.close()
            self?.apps.allowFolder()
        }]
    }

    private func show(_ what: Spot, _ frame: CGRect, _ lines: [InfoLine], _ apps: [BarApps.App]) {
        let keep = query
        close(); query = keep
        guard let screen = NSScreen.screens.first(where: { space.flip($0.frame).insetBy(dx: -1, dy: -1).contains(CGPoint(x: frame.midX, y: frame.midY)) }) else { return }
        area = space.flip(screen.visibleFrame); base = frame
        let matching = query.isEmpty ? apps : apps.filter { TextMatch.matches(query, $0.name) }
        let panel = MorphPanel(screen: screen)
        panel.takesKeyboard = isPinned
        panel.onKey = { [weak self] in self?.key($0) ?? false }
        self.panel = panel
        let content = DripView(lines: lines, apps: matching.map { app in
            DripView.App(name: app.name, icon: app.icon, press: { [weak self] in self?.press(app) }, menu: { [weak self] in self?.menu(for: app) },
                         dropped: { [weak self] p in self?.dropped(app, at: p) })
        }, title: query, empty: what != .arrow ? nil : query.isEmpty ? String(localized: "No apps are put away") : String(localized: "Nothing matches"),
        names: preferences.barNames, handle: what == .arrow, look: preferences.look)
        content.onHandle = { [weak self] p in self?.pulled(to: p) }
        let size = content.frame.size
        var r = what == .side
            ? CGRect(x: frame.minX <= area.midX ? area.minX + 6 : area.maxX - 6 - size.width, y: frame.minY - 30, width: size.width, height: size.height)
            : CGRect(x: frame.midX - size.width / 2, y: max(frame.maxY, area.minY) + 6, width: size.width, height: size.height)
        r.origin.x = max(area.minX + 6, min(r.minX, area.maxX - 6 - size.width))
        r.origin.y = max(area.minY + 4, min(r.minY, area.maxY - size.height - 6))
        let start = what == .side ? CGRect(x: frame.minX - 4, y: frame.minY - 20, width: 8, height: 40) : frame.insetBy(dx: frame.width * 0.2, dy: 4)
        let drop = Drop(look: preferences.look, radius: 18, from: panel.local(start, space), to: panel.local(r, space))
        drop.body.addSubview(content)
        panel.add([drop])
        region = r.insetBy(dx: -12, dy: -12).union(frame)
        panel.pointer(at: Pointer.location, space)
        shown = (what, frame)
        dwell.open(what)
        rest() // The pointer may have left by now.
    }

    func close() {
        generation += 1; query = ""
        guard let panel else { return }
        let end = panel.local(CGRect(x: base.midX - 6, y: base.midY - 3, width: 12, height: 6), space)
        panel.tuck { _ in end }
        self.panel = nil; region = .null; shown = nil
        dwell.reset()
    }

    private func key(_ event: NSEvent) -> Bool {
        guard !event.modifierFlags.contains(.command) else { return false }
        switch event.keyCode {
        case 53: if query.isEmpty { isPinned = false; close() } else { query = ""; refresh() }
        case 51: query = String(query.dropLast()); refresh()
        case 36, 76: Task { if let first = await apps.hidden().first(where: { TextMatch.matches(query, $0.name) }) { press(first) } }
        default:
            guard let text = event.characters, !text.isEmpty, text.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) && $0.value < 0xF700 }) else { return false }
            query += text; refresh()
        }
        return true
    }

    /// The drip's handle was let go at a point.
    private func pulled(to p: CGPoint) {
        guard let screen = NSScreen.screens.first(where: { space.flip($0.frame).insetBy(dx: -1, dy: -1).contains(p) }) else { return }
        let f = space.flip(screen.frame)
        let edge = p.x < f.minX + 60 ? "left" : p.x > f.maxX - 60 ? "right" : nil
        // The Dock keeps its own side.
        guard let edge, edge != DockIcons.edge.rawValue else { return }
        close(); isPinned = false
        onSetEdge(edge)
        Note.show(String(localized: "It now also comes out when you touch that edge"), look: preferences.look, seconds: 4)
    }

    // MARK: Apps under the arrow

    private func arrowPressed() {
        isPinned.toggle()
        guard isPinned, let f = apps.arrowFrame else { close(); return }
        spot = (.arrow, f)
        Task { await open(.arrow, f) }
    }

    /// Opens the drip for a few seconds by itself.
    private func present() {
        guard panel == nil, let f = apps.arrowFrame else { return }
        isPresenting = true
        spot = (.arrow, f)
        Task { @MainActor in
            await open(.arrow, f)
            try? await Task.sleep(for: .seconds(4))
            isPresenting = false
            if !isPinned, !region.contains(Pointer.location) { close() }
        }
    }

    private func press(_ app: BarApps.App) { isPinned = false; close(); apps.press(app) }
    private func bringUp(_ app: BarApps.App) { isPinned = false; close(); apps.bringUp(app) }

    private func menu(for app: BarApps.App) -> NSMenu {
        let menu = NSMenu()
        menu.addItem(ActionItem(String(localized: "Open Its Menu")) { [weak self] in self?.press(app) })
        menu.addItem(ActionItem(String(localized: "Show in the Menu Bar")) { [weak self] in self?.bringUp(app) })
        return menu
    }

    private func dropped(_ app: BarApps.App, at p: CGPoint) { if p.y < area.minY { bringUp(app) } }

    /// An icon held with Command, which goes under the arrow if it is let go below the bar.
    private var held: Task<String?, Never>?

    func released() {
        guard let held else { return }
        self.held = nil
        let p = Pointer.location
        guard let screen = NSScreen.screens.first(where: { space.flip($0.frame).contains(p) }), p.y > space.flip(screen.visibleFrame).minY + 10 else { return }
        Task { if let owner = await held.value { apps.takeDown(owner) } }
    }
}

/// What a drip holds: lines, then the apps.
@MainActor
private final class DripView: NSView {
    struct App { let name: String; let icon: NSImage?; let press: () -> Void; let menu: () -> NSMenu?; let dropped: (CGPoint) -> Void }
    var onHandle: (CGPoint) -> Void = { _ in }
    private let caption = NSTextField(labelWithString: "")

    init(lines: [InfoLine], apps: [App], title: String, empty: String?, names: Bool, handle: Bool, look: Look) {
        super.init(frame: .zero)
        let perRow = min(6, max(1, apps.count)), cell = CGSize(width: names ? 68 : 40, height: names ? 58 : 40)
        var width: CGFloat = max(apps.isEmpty ? 0 : CGFloat(perRow) * cell.width + 24, 120)
        let rows: [(NSTextField, NSTextField, PillButton?)] = lines.map { line in
            let a = NSTextField(labelWithString: line.text), b = NSTextField(labelWithString: line.detail ?? "")
            a.font = look.titleFont(13); a.lineBreakMode = .byTruncatingTail
            b.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular); b.textColor = .secondaryLabelColor; b.lineBreakMode = .byTruncatingTail
            let button = line.button.map { PillButton(title: $0, font: look.titleFont(12, .semibold), tint: .controlAccentColor, action: line.action) }
            width = max(width, min(340, max(a.fittingSize.width, b.fittingSize.width) + 32 + (button.map { $0.fittingSize.width + 14 } ?? 0)))
            return (a, b, button)
        }
        let appRows = (apps.count + perRow - 1) / perRow
        let note = apps.isEmpty ? empty : nil
        if let note { let l = NSTextField(labelWithString: note); l.font = look.titleFont(12); width = max(width, l.fittingSize.width + 36) }
        let heights = lines.map { $0.detail == nil ? CGFloat(28) : 42 }
        let top: CGFloat = title.isEmpty ? 6 : 28
        let captionHeight: CGFloat = apps.isEmpty || names ? 0 : 16
        let height = top + heights.reduce(0, +) + CGFloat(appRows) * cell.height + (note == nil ? 0 : 28) + captionHeight + (handle ? 14 : 6)
        frame = CGRect(x: 0, y: 0, width: width, height: height)
        var y = height - top
        if !title.isEmpty {
            let l = NSTextField(labelWithString: title); l.font = look.titleFont(12, .semibold); l.textColor = .secondaryLabelColor
            l.frame = CGRect(x: 16, y: height - 25, width: width - 32, height: 17); addSubview(l)
        }
        for ((a, b, button), h) in zip(rows, heights) {
            let side = button.map { $0.fittingSize.width + 14 } ?? 0
            a.frame = CGRect(x: 16, y: y - 22, width: width - 32 - side, height: 18)
            b.frame = CGRect(x: 16, y: y - 38, width: width - 32 - side, height: 16)
            addSubview(a); if h > 30 { addSubview(b) }
            if let button { button.frame = CGRect(x: width - 16 - side + 14, y: y - h, width: side - 14, height: h); addSubview(button) }
            y -= h
        }
        if let note {
            let l = NSTextField(labelWithString: note); l.font = look.titleFont(12); l.textColor = .secondaryLabelColor; l.alignment = .center
            l.frame = CGRect(x: 8, y: y - 23, width: width - 16, height: 17); addSubview(l); y -= 28
        }
        if captionHeight > 0 {
            caption.font = .systemFont(ofSize: 11); caption.textColor = .secondaryLabelColor; caption.alignment = .center; caption.lineBreakMode = .byTruncatingMiddle
            caption.frame = CGRect(x: 8, y: y - 15, width: width - 16, height: 14); addSubview(caption); y -= captionHeight
        }
        let left = (width - CGFloat(perRow) * cell.width) / 2
        for (i, app) in apps.enumerated() {
            let v = AppView(app, names: names)
            v.frame = CGRect(x: left + CGFloat(i % perRow) * cell.width, y: y - CGFloat(i / perRow + 1) * cell.height, width: cell.width, height: cell.height)
            v.onHover = { [weak self] in self?.caption.stringValue = $0 ? app.name : "" }
            addSubview(v)
        }
        if handle {
            let h = Handle(frame: CGRect(x: width / 2 - 24, y: 0, width: 48, height: 14))
            h.onDrop = { [weak self] in self?.onHandle($0) }
            addSubview(h)
        }
    }
    required init?(coder: NSCoder) { nil }

    private final class Handle: NSView {
        var onDrop: (CGPoint) -> Void = { _ in }
        override func draw(_ dirtyRect: NSRect) {
            NSColor.labelColor.withAlphaComponent(0.3).setFill()
            NSBezierPath(roundedRect: CGRect(x: bounds.midX - 14, y: 5, width: 28, height: 4), xRadius: 2, yRadius: 2).fill()
        }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            trackingAreas.forEach(removeTrackingArea)
            addTrackingArea(NSTrackingArea(rect: bounds, options: [.activeAlways, .cursorUpdate, .mouseEnteredAndExited], owner: self))
        }
        override func cursorUpdate(with event: NSEvent) { NSCursor.openHand.set() }
        override func mouseEntered(with event: NSEvent) { NSCursor.openHand.set() }
        override func mouseExited(with event: NSEvent) { NSCursor.arrow.set() }
        override func mouseDown(with event: NSEvent) { NSCursor.closedHand.set() }
        override func mouseDragged(with event: NSEvent) {
            // The whole drip follows the hand.
            guard let glass = window?.contentView else { return }
            glass.layer?.setAffineTransform(CGAffineTransform(translationX: glass.layer!.affineTransform().tx + event.deltaX, y: glass.layer!.affineTransform().ty - event.deltaY))
        }
        override func mouseUp(with event: NSEvent) {
            window?.contentView?.layer?.setAffineTransform(.identity)
            onDrop(Pointer.location)
        }
    }

    private final class AppView: NSView {
        var onHover: (Bool) -> Void = { _ in }
        private let app: App
        private var start: CGPoint?
        private let icon = NSImageView()
        init(_ app: App, names: Bool) {
            self.app = app
            super.init(frame: .zero)
            wantsLayer = true
            layer?.cornerRadius = 9; layer?.cornerCurve = .continuous
            icon.image = app.icon; icon.imageScaling = .scaleProportionallyDown
            addSubview(icon)
            if names {
                let l = NSTextField(labelWithString: app.name); l.font = .systemFont(ofSize: 10); l.alignment = .center; l.lineBreakMode = .byTruncatingTail
                l.frame = CGRect(x: 2, y: 3, width: 64, height: 13); addSubview(l)
            }
            setAccessibilityElement(true); setAccessibilityRole(.button); setAccessibilityLabel(app.name)
        }
        required init?(coder: NSCoder) { nil }
        override func layout() { super.layout(); icon.frame = CGRect(x: bounds.midX - 12, y: bounds.maxY - 32, width: 24, height: 24) }
        override func updateTrackingAreas() {
            trackingAreas.forEach(removeTrackingArea)
            addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways], owner: self))
        }
        override func mouseEntered(with event: NSEvent) { layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.12).cgColor; onHover(true) }
        override func mouseExited(with event: NSEvent) { layer?.backgroundColor = nil; onHover(false) }
        override func hitTest(_ point: NSPoint) -> NSView? { frame.contains(point) ? self : nil }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func menu(for event: NSEvent) -> NSMenu? { app.menu() }
        override func mouseDown(with event: NSEvent) { start = event.locationInWindow }
        override func mouseDragged(with event: NSEvent) {
            icon.layer?.setAffineTransform(CGAffineTransform(translationX: event.locationInWindow.x - (start?.x ?? 0), y: event.locationInWindow.y - (start?.y ?? 0)))
        }
        override func mouseUp(with event: NSEvent) {
            icon.layer?.setAffineTransform(.identity)
            guard let start else { return }
            if hypot(event.locationInWindow.x - start.x, event.locationInWindow.y - start.y) < 5 { app.press() } else { app.dropped(Pointer.location) }
        }
        override func accessibilityPerformPress() -> Bool { app.press(); return true }
    }
}
