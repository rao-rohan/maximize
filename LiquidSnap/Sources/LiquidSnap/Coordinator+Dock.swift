import AppKit
import SnapCore

/// Groups and single windows that melt into the Dock and pour back out.
extension Coordinator {
    // MARK: Collapsing into the Dock

    func updateClicks() {
        clicks.isEnabled = isEnabled && ((busy && !boxes.isEmpty) || boxes.contains { $0.isVisible } || overSingleButton || (dockApp() != nil && boxes.contains { $0.isCollapsed }))
    }

    func interceptMinimize(_ point: CGPoint) -> Bool {
        guard isEnabled, let top = ListedWindow.current().first(where: { $0.frame.contains(point) }) else { return false }
        func hit(_ button: CGRect?) -> Bool { button?.offsetBy(dx: top.frame.minX, dy: top.frame.minY).contains(point) ?? false }
        if let box = box(with: top.key) {
            guard box.isVisible || busy, hit(box.minimizeButtons[top.key] ?? self.singleButtons[top.key]) else { return false }
            // In the middle of an animation this waits for its end. Let through, the click would
            // minimize one window and leave the others.
            whenFree { [weak self] in
                guard let self, !box.isCollapsed, self.boxes.contains(where: { $0 === box }) else { return }
                perform { [self] in await collapse(box) }
            }
            return true
        }
        guard !busy else { return false }
        guard preferences.melt, hit(singleButtons[top.key]), windows[top.key] != nil, let stage = stage(for: top.frame) else { return false }
        let box = Box(SnapGroup(key: top.key, frame: top.frame, gap: tuning.gap), displayID: stage.displayID)
        boxes.append(box)
        if let w = windows[top.key] { events.watch(w, key: top.key) }
        perform { [self] in await collapse(box) }
        return true
    }

    /// A click on the Dock icon of an app whose windows melted pours them back out.
    func interceptDock(_ point: CGPoint) -> Bool {
        guard isEnabled, !busy, let app = dockApp(), app.frame.contains(point),
              let box = boxes.last(where: { b in b.isCollapsed && b.group.keys.contains { windows[$0]?.appName == app.name } }),
              !ListedWindow.current().contains(where: { $0.appName == app.name }) else { return false }
        perform { [self] in await expand(box) }
        return true
    }

    /// Follows the pointer for the group's name and for the yellow button of a single window.
    func pointerMoved(_ p: CGPoint) {
        pill.pointerMoved(p)
        guard isEnabled, drag == nil, dividerDrag == nil, !busy else { return }
        restOnGlass(p)
        let now = ProcessInfo.processInfo.systemUptime
        guard preferences.melt, now - lastButtonCheck > 0.05 else { return }
        lastButtonCheck = now
        let top = ListedWindow.current().first { $0.frame.contains(p) }
        let near = top.map { p.x - $0.frame.minX < 110 && p.y - $0.frame.minY < 60 } ?? false
        overSingleButton = near && top.map { singleButtons[$0.key] != nil } ?? false
        updateClicks()
        guard near, let top, singleButtons[top.key] == nil, box(with: top.key) == nil else { return }
        singleButtons[top.key] = .null // Asked once per window.
        Task { @MainActor in
            let found = await AXQueues.run(pid: top.pid) { () -> (AXWindow, CGRect)? in
                guard let w = AXWindow.find(top.key, pid: top.pid, appName: top.appName), let b = w.minimizeButtonFrame(), let f = try? w.readFrame() else { return nil }
                return (w, b.offsetBy(dx: -f.minX, dy: -f.minY))
            }
            guard let (window, button) = found else { return }
            windows[top.key] = windows[top.key] ?? window
            singleButtons[top.key] = button
            overSingleButton = true
            updateClicks()
        }
    }

    // MARK: Collapsing and restoring

    /// A window that melted alone isn't a group once it is back.
    func forgetSingle(_ box: Box) { if box.group.keys.count == 1 { boxes.removeAll { $0 === box } } }

    func collapseFront() { whenFree { [weak self] in self?.collapseNow() } }
    private func collapseNow() {
        guard let box = boxes.first(where: { $0.isVisible }) else { return }
        perform { [self] in await collapse(box) }
    }

    func restoreCollapsed() { whenFree { [weak self] in self?.restoreNow() } }
    private func restoreNow() {
        guard let box = boxes.last(where: { $0.isCollapsed }) else { return }
        perform { [self] in await expand(box) }
    }

    func setMinimized(_ on: Bool, _ box: Box) async {
        let tasks = box.group.keys.compactMap { windows[$0] }.map { w in
            Task { await AXQueues.run(pid: w.pid) { w.setMinimized(on) } }
        }
        for task in tasks { await task.value }
    }

    private func pills(for box: Box, stage: Stage) async -> (icons: [WindowKey: CGRect], pills: [WindowKey: CGRect]) {
        var icons: [WindowKey: CGRect] = [:], pills: [WindowKey: CGRect] = [:]
        let dock = DockIcons.pid
        for (i, key) in box.group.keys.enumerated() {
            guard let window = windows[key] else { continue }
            var icon: CGRect?
            if let dock { icon = await AXQueues.run(pid: dock) { DockIcons.frame(appName: window.appName, dock: dock) } }
            if let icon, stage.displayFrame.intersects(icon) { icons[key] = icon }
            // With no icon to aim for (a hidden Dock, say), use the bottom of the display.
            let aim = icons[key] ?? CGRect(x: stage.displayFrame.midX - 32 + CGFloat(i) * 70, y: stage.displayFrame.maxY - 20, width: 48, height: 48)
            let size = CGSize(width: aim.width * 0.62, height: aim.height * 1.5)
            pills[key] = CGRect(x: aim.midX - size.width / 2, y: aim.minY - size.height * 0.75, width: size.width, height: size.height)
        }
        return (icons, pills)
    }

    /// Minimizes every window behind a frozen background, so Apple's own animation stays hidden
    /// while the stand-ins squeeze into the Dock.
    func collapse(_ box: Box) async {
        guard let stage = stages[box.displayID] else { return }
        clearDividers()
        log("collapse")
        defer { box.isCollapsed = true }
        async let places = pills(for: box, stage: stage)
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
              let shots = await capture(box.group.keys, region: stage.displayFrame, stage: stage) else {
            _ = await places
            box.isCollapsed = true
            await setMinimized(true, box); return
        }
        box.saved = shots.windows
        let (icons, pills) = await places
        var motion = tuning
        motion.springResponse = 0.5; motion.springDamping = 0.95
        let actors = box.group.keys.enumerated().compactMap { i, key -> Actor? in
            guard let image = shots.windows[key], let from = box.actual[key], let pill = pills[key] else { return nil }
            return Actor(key: key, image: image, fill: shots.fills[key], imageSize: from.size, from: from, to: pill,
                         radius: (Double(radius(key)), Double(pill.width)), tuning: motion, fills: true, delay: Double(i) * 0.04)
        }
        collapse = Collapse(icons: icons)
        await stage.begin(background: shots.background, region: shots.region, actors: actors)
        box.isCollapsed = true
        let started = ContinuousClock.now
        await setMinimized(true, box)
        await stage.settle()
        await wait(until: started.advanced(by: .milliseconds(900)))
        await stage.finish(duration: 0.2)
        collapse = nil
        box.presence = 0 // Its windows are gone, so there is nothing to ease out around.
    }

    private func expand(_ box: Box) async {
        guard let stage = stages[box.displayID] else { return }
        log("expand")
        defer { box.isCollapsed = false; box.saved = [:]; forgetSingle(box) }
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, box.group.keys.allSatisfy({ box.saved[$0] != nil }),
              let shots = await capture([], region: stage.displayFrame, stage: stage) else {
            await setMinimized(false, box); return
        }
        let (icons, pills) = await pills(for: box, stage: stage)
        var motion = tuning
        motion.springResponse = 0.5; motion.springDamping = 0.85
        let actors = box.group.keys.enumerated().compactMap { i, key -> Actor? in
            guard let image = box.saved[key], let to = box.actual[key], let pill = pills[key] else { return nil }
            return Actor(key: key, image: image, fill: nil, imageSize: to.size, from: pill, to: to,
                         radius: (Double(pill.width), Double(radius(key))), tuning: motion, fills: true, delay: Double(i) * 0.04)
        }
        collapse = Collapse(icons: icons)
        await stage.begin(background: shots.background, region: shots.region, actors: actors)
        let started = ContinuousClock.now
        await setMinimized(false, box)
        await stage.settle()
        await wait(until: started.advanced(by: .milliseconds(1000)))
        await waitUntilOnScreen(box, deadline: started.advanced(by: .seconds(5)))
        log("restored after \(ContinuousClock.now - started)")
        collapse = nil
        await stage.finish(duration: tuning.crossfade)
    }

    static let largestStep: CGFloat = 40

    /// Waits for the system to finish bringing every window of a box back. The Dock restores
    /// windows one after another, so the last can take seconds on a slow Mac.
    private func waitUntilOnScreen(_ box: Box, deadline: ContinuousClock.Instant) async {
        while ContinuousClock.now < deadline {
            let shown = ListedWindow.current().filter { box.actual[$0.key]?.size == $0.frame.size }.map(\.key)
            if Set(shown).isSuperset(of: box.group.keys) { return }
            await wait(until: .now.advanced(by: .milliseconds(50)))
        }
    }
}
