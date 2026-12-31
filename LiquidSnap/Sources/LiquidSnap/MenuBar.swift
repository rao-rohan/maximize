import AppKit
import SnapCore

/// Reads and presses menu bar icons through Accessibility. Every call can block on an app, so
/// make them on an AX queue.
enum BarItems {
    struct Found: @unchecked Sendable { let item: BarItem; let name: String; let element: AXUIElement }

    /// The system icon at a point, and its frame.
    static func icon(at p: CGPoint) -> (icon: BarIcon, frame: CGRect)? {
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, AXWindow.messagingTimeout)
        var found: AXUIElement?
        guard AXUIElementCopyElementAtPosition(system, Float(p.x), Float(p.y), &found) == .success, var e = found else { return nil }
        for _ in 0..<4 {
            AXUIElementSetMessagingTimeout(e, AXWindow.messagingTimeout)
            if let id = (try? AXWindow.copy(e, kAXIdentifierAttribute)) as? String, let icon = BarIcon(identifier: id), let frame = try? AXWindow.frame(of: e) { return (icon, frame) }
            guard let up = try? AXWindow.copy(e, kAXParentAttribute), CFGetTypeID(up) == AXUIElementGetTypeID() else { return nil }
            e = up as! AXUIElement
        }
        return nil
    }

    /// Every icon in the bar, by the app that owns it.
    static func all(_ apps: [(pid: pid_t, name: String, id: String?)]) -> [Found] {
        apps.flatMap { app -> [Found] in
            let e = AXUIElementCreateApplication(app.pid)
            AXUIElementSetMessagingTimeout(e, 0.1)
            guard let bar = try? AXWindow.copy(e, "AXExtrasMenuBar"), CFGetTypeID(bar) == AXUIElementGetTypeID() else { return [] }
            return ((try? AXWindow.copy(bar as! AXUIElement, kAXChildrenAttribute)) as? [AXUIElement] ?? []).compactMap { child in
                guard let f = try? AXWindow.frame(of: child), f.width > 1 else { return nil }
                return Found(item: BarItem(pid: app.pid, frame: f, isSystem: app.id?.hasPrefix("com.apple.") == true), name: app.name, element: child)
            }
        }
    }
    @MainActor static var apps: [(pid: pid_t, name: String, id: String?)] {
        let me = ProcessInfo.processInfo.processIdentifier
        return NSWorkspace.shared.runningApplications.filter { $0.processIdentifier != me && !$0.isTerminated }.map { ($0.processIdentifier, $0.localizedName ?? "", $0.bundleIdentifier) }
    }
}

/// A line about any system icon the pointer rests on, and the menu bar's apps under one arrow.
@MainActor
final class MenuBar: NSObject, NSMenuDelegate {
    var preferences = Preferences() {
        didSet {
            dwell.delay = preferences.barDelay
            info.secondZone = preferences.secondZone
            if preferences.barApps != oldValue.barApps { arrange() }
            if preferences.barIconsOwn != oldValue.barIconsOwn, !preferences.barIconsOwn { Task { await photograph() } }
        }
    }
    var onSetEdge: (String) -> Void = { _ in }
    private enum Spot: Equatable { case icon(BarIcon), arrow, side }

    private let info = SystemInfo()
    private var dwell = Dwell<Spot>(delay: 0.4)
    private var spot: (what: Spot, frame: CGRect)?
    private var asking = false, askedAt = CGPoint.zero
    private var timer: Task<Void, Never>?
    private var panel: MorphPanel?
    private var region = CGRect.null, base = CGRect.zero, area = CGRect.zero
    private var generation = 0
    private var isPinned = false, query = ""

    private var space: ScreenSpace { ScreenSpace(primaryHeight: NSScreen.screens.first?.frame.height ?? 0) }

    override init() { super.init(); info.onChange = { [weak self] in self?.refresh() } }

    // MARK: Pointer

    func pointerMoved(_ p: CGPoint) {
        panel?.pointer(at: p, space)
        guard let screen = NSScreen.screens.first(where: { space.flip($0.frame).insetBy(dx: -1, dy: -1).contains(p) }) else { return }
        let full = space.flip(screen.frame), bar = max(24, screen.frame.maxY - screen.visibleFrame.maxY)
        if let arrow = arrowFrame, arrow.insetBy(dx: -1, dy: -1).contains(p) { spot = (.arrow, arrow); rest(); return }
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
        if panel != nil, base.contains(p), case .icon? = spot?.what { close() }
        dwell.reset(); timer?.cancel()
    }

    /// The shortcut. Returns false if there is no icon here.
    func openNow(at p: CGPoint) async -> Bool {
        if let arrow = arrowFrame, arrow.contains(p) { spot = (.arrow, arrow); await open(.arrow, arrow); return true }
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
        guard !isPinned else { return }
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

    private func refresh() { if let spot, panel != nil { Task { await open(spot.what, spot.frame) } } }

    private func open(_ what: Spot, _ frame: CGRect) async {
        generation += 1
        let mine = generation
        let lines: [InfoLine]
        switch what {
        case .icon(let icon): lines = await info.lines(for: icon)
        case .arrow, .side: lines = await info.summary()
        }
        let apps = what == .arrow || what == .side ? await hiddenApps() : []
        guard mine == generation, spot?.what == what || isPinned, !(lines.isEmpty && apps.isEmpty && what != .arrow) else { return }
        show(what, frame, lines, apps)
    }

    private func show(_ what: Spot, _ frame: CGRect, _ lines: [InfoLine], _ apps: [BarItems.Found]) {
        let keep = query
        close(); query = keep
        guard let screen = NSScreen.screens.first(where: { space.flip($0.frame).insetBy(dx: -1, dy: -1).contains(CGPoint(x: frame.midX, y: frame.midY)) }) else { return }
        area = space.flip(screen.visibleFrame); base = frame
        let shown = query.isEmpty ? apps : apps.filter { TextMatch.matches(query, $0.name) }
        let panel = MorphPanel(screen: screen)
        panel.takesKeyboard = isPinned
        panel.onKey = { [weak self] in self?.key($0) ?? false }
        self.panel = panel
        let content = DripView(lines: lines, apps: shown.map { app in
            DripView.App(name: app.name, icon: icon(for: app), press: { [weak self] in self?.press(app) }, menu: { [weak self] in self?.menu(for: app) },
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
    }

    func close() {
        generation += 1; query = ""
        guard let panel else { return }
        let end = panel.local(CGRect(x: base.midX - 6, y: base.midY - 3, width: 12, height: 6), space)
        panel.tuck { _ in end }
        self.panel = nil; region = .null
        dwell.reset()
    }

    private func key(_ event: NSEvent) -> Bool {
        guard !event.modifierFlags.contains(.command) else { return false }
        switch event.keyCode {
        case 53: if query.isEmpty { isPinned = false; close() } else { query = ""; refresh() }
        case 51: query = String(query.dropLast()); refresh()
        case 36, 76: Task { if let first = await hiddenApps().first(where: { TextMatch.matches(query, $0.name) }) { press(first) } }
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

    /// macOS 26 keeps every icon in one window of its own, where a wide neighbour moves nothing.
    static var canPutAway: Bool { if #available(macOS 26, *) { false } else { true } }

    /// Off while paused, so the icons come back.
    var isRunning = false { didSet { if isRunning != oldValue { if !isRunning { isPinned = false; close() }; arrange() } } }
    private var arrow: NSStatusItem?, divider: NSStatusItem?
    private var pictures: [pid_t: NSImage] = [:]
    private var isArranging = false
    private static let hiding: CGFloat = 10_000

    private var arrowFrame: CGRect? {
        guard let w = arrow?.button?.window else { return nil }
        return space.flip(w.frame)
    }

    /// Puts the arrow and the divider in place, or takes them away so every icon is back.
    func arrange() {
        guard Self.canPutAway else { return }
        guard preferences.barApps, isRunning else {
            for item in [divider, arrow] { if let item { NSStatusBar.system.removeStatusItem(item) } }
            divider = nil; arrow = nil
            return
        }
        guard arrow == nil, !isArranging else { return }
        isArranging = true
        Task { @MainActor in
            defer { isArranging = false }
            let found = await everything(), end = NSScreen.screens.first?.frame.maxX ?? 0
            guard preferences.barApps, isRunning else { return }
            await photograph(found)
            let place = BarOrder.divider(found.map(\.item).filter { $0.frame.minX > 0 }, barEnd: end)
            // Where macOS remembers a status item's place, counted from the right end of the bar.
            UserDefaults.standard.set(place + 1, forKey: "NSStatusItem Preferred Position LiquidSnapArrow")
            UserDefaults.standard.set(place + 2, forKey: "NSStatusItem Preferred Position LiquidSnapDivider")
            let arrow = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
            arrow.autosaveName = "LiquidSnapArrow"
            arrow.button?.image = NSImage(systemSymbolName: "chevron.down", accessibilityDescription: String(localized: "Menu bar apps"))
            arrow.button?.target = self; arrow.button?.action = #selector(arrowPressed)
            self.arrow = arrow
            let divider = NSStatusBar.system.statusItem(withLength: 1)
            divider.autosaveName = "LiquidSnapDivider"
            divider.button?.setAccessibilityElement(false)
            self.divider = divider
            try? await Task.sleep(for: .milliseconds(400))
            hide(true)
            Log.note("menu bar arranged, \(found.filter { !$0.item.isSystem }.count) apps")
        }
    }

    /// Puts every app away again, also the ones moved up into the bar.
    func putAllAway() {
        for item in [divider, arrow] { if let item { NSStatusBar.system.removeStatusItem(item) } }
        divider = nil; arrow = nil
        arrange()
    }

    private func hide(_ on: Bool) { divider?.length = on ? Self.hiding : 1 }

    @objc private func arrowPressed() {
        isPinned.toggle()
        guard isPinned, let f = arrowFrame else { close(); return }
        spot = (.arrow, f)
        Task { await open(.arrow, f) }
    }

    private func everything() async -> [BarItems.Found] {
        let apps = BarItems.apps
        return await AXQueues.run(pid: -2) { BarItems.all(apps) }
    }

    private func hiddenApps() async -> [BarItems.Found] {
        guard let arrowFrame, divider != nil else { return [] }
        return await everything().filter { !$0.item.isSystem && $0.item.frame.midX < arrowFrame.minX }.sorted { $0.item.frame.minX > $1.item.frame.minX }
    }

    private func icon(for app: BarItems.Found) -> NSImage? {
        if !preferences.barIconsOwn, let picture = pictures[app.item.pid] { return picture }
        return NSRunningApplication(processIdentifier: app.item.pid)?.icon
    }

    /// Pictures of the icons as they look in the bar. Kept in memory only.
    func photograph(_ known: [BarItems.Found]? = nil) async {
        guard Self.canPutAway, !preferences.barIconsOwn, CGPreflightScreenCaptureAccess() else { return }
        let wasHiding = divider?.length == Self.hiding
        if wasHiding { hide(false); try? await Task.sleep(for: .milliseconds(500)) }
        defer { if wasHiding { hide(true) } }
        var found = known ?? []
        if known == nil { found = await everything() }
        guard let content = try? await WindowCapture.shareableContent() else { return }
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        for app in found where !app.item.isSystem {
            guard let id = list.first(where: { info in
                guard info[kCGWindowLayer as String] as? Int == Int(CGWindowLevelForKey(.statusWindow)), let b = info[kCGWindowBounds as String] as? [String: Any],
                      let r = CGRect(dictionaryRepresentation: b as CFDictionary) else { return false }
                return abs(r.midX - app.item.frame.midX) < 4
            })?[kCGWindowNumber as String] as? UInt32,
                let image = try? await WindowCapture.thumbnail(id, fitting: CGSize(width: 60, height: 40), scale: 2, in: content) else { continue }
            pictures[app.item.pid] = NSImage(cgImage: image, size: CGSize(width: image.width / 2, height: image.height / 2))
        }
    }

    /// Opens an app's own menu. macOS opens it under the icon, so the icons come back meanwhile.
    private func press(_ app: BarItems.Found) {
        isPinned = false
        close()
        Task { @MainActor in
            hide(false)
            try? await Task.sleep(for: .milliseconds(350))
            await AXQueues.run(pid: app.item.pid) { _ = AXUIElementPerformAction(app.element, kAXPressAction as CFString) }
            // Put them away once the app's menu or window is closed again.
            try? await Task.sleep(for: .milliseconds(700))
            for _ in 0..<1200 {
                let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
                let open = list.contains { ($0[kCGWindowOwnerPID as String] as? Int32) == app.item.pid && ($0[kCGWindowLayer as String] as? Int ?? 0) > Int(CGWindowLevelForKey(.statusWindow)) }
                if !open { break }
                try? await Task.sleep(for: .milliseconds(250))
            }
            if divider != nil { hide(true) }
        }
    }

    private func menu(for app: BarItems.Found) -> NSMenu {
        let menu = NSMenu()
        menu.addItem(ActionItem(String(localized: "Open Its Menu")) { [weak self] in self?.press(app) })
        menu.addItem(ActionItem(String(localized: "Show in the Menu Bar")) { [weak self] in self?.bringUp(app) })
        return menu
    }

    private func dropped(_ app: BarItems.Found, at p: CGPoint) { if p.y < area.minY { bringUp(app) } }

    /// Moves an icon to the visible side of the arrow, the way a person would: with a Command-drag.
    private func bringUp(_ app: BarItems.Found) {
        isPinned = false
        close()
        Task { @MainActor in
            hide(false)
            try? await Task.sleep(for: .milliseconds(500))
            let back = Pointer.location
            if let from = await everything().first(where: { $0.item.pid == app.item.pid })?.item.frame, let to = arrowFrame {
                func post(_ type: CGEventType, _ p: CGPoint) async {
                    let e = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: p, mouseButton: .left)
                    e?.flags = type == .mouseMoved ? [] : .maskCommand
                    e?.post(tap: .cghidEventTap)
                    try? await Task.sleep(for: .milliseconds(12))
                }
                let a = CGPoint(x: from.midX, y: from.midY), b = CGPoint(x: to.maxX + 4, y: from.midY)
                await post(.leftMouseDown, a)
                for i in 1...20 { await post(.leftMouseDragged, CGPoint(x: a.x + (b.x - a.x) * CGFloat(i) / 20, y: a.y)) }
                await post(.leftMouseUp, b)
                await post(.mouseMoved, back)
            }
            try? await Task.sleep(for: .milliseconds(400))
            if divider != nil { hide(true) }
        }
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
