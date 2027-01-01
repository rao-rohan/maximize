import AppKit
import SnapCore

/// When a group's glass shows, and the strips of glass that resize it.
extension Coordinator {
    // MARK: Visibility and dividers

    func refreshSoon() {
        Task { @MainActor [weak self] in
            // Window order can take a moment to change after a click, and longer after minimizing.
            for delay in [80, 300, 900] {
                try? await Task.sleep(for: .milliseconds(delay))
                self?.refreshVisibility()
            }
        }
    }

    /// A rim is drawn only when nothing covers its group, because the panel is above every app.
    func refreshVisibility() {
        guard !busy, drag?.mode != .moving, dividerDrag == nil else { return }
        let list = ListedWindow.current()
        for box in boxes {
            let keys = box.group.keys
            var front: [CGRect] = [], found = 0, covered = false
            for w in list {
                if keys.contains(w.key) {
                    found += 1
                    box.actual[w.key] = w.frame
                    if front.contains(where: { $0.intersects(w.frame.insetBy(dx: 2, dy: 2)) }) { covered = true }
                } else { front.append(w.frame) }
            }
            let visible = found == keys.count && keys.count > 1 && !covered && !box.isCollapsed
            if visible != box.isVisible { log(visible ? "glass shown" : "glass hidden, \(found) of \(keys.count) windows there, covered \(covered)") }
            box.isVisible = visible
        }
        updateClicks()
        updateDividers()
        updatePersistentPill()
        wakeAll()
    }

    func wakeAll() { stages.values.forEach { $0.wake() } }
    func clearDividers() { dividers.forEach { $0.orderOut(nil) }; dividers = []; dividersFor = [] }

    /// What the strips over the glass were made for. Replacing one that is being clicked would close
    /// its menu, or lose half of a double-click.
    struct DividerPlace: Equatable { let box: ObjectIdentifier; let display: CGDirectDisplayID; let frames: [WindowKey: CGRect] }

    func updateDividers(including arranged: Box? = nil) {
        guard dividerDrag == nil else { return }
        let shown = boxes.filter { $0.isVisible && $0 !== arranged } + (arranged.map { [$0] } ?? [])
        let places = isEnabled ? shown.map { DividerPlace(box: ObjectIdentifier($0), display: $0.displayID, frames: $0.group.frames) } : []
        guard places != dividersFor || dividers.isEmpty else { return }
        clearDividers()
        guard isEnabled else { return }
        dividersFor = places
        for box in shown {
            for (divider, rect) in box.group.dividers {
                var vertical = false
                if case .column = divider { vertical = true }
                addHandle(rect, vertical ? .resizeLeftRight : .resizeUpDown, box) { [weak self, weak box] phase, d in
                    if let self, let box { self.dragDivider(box, phase) { $0.moving(divider, by: vertical ? d.x : d.y, minimums: box.minimums) } }
                }
            }
            guard let stage = stages[box.displayID] else { continue }
            let visible = visibleArea(stage)
            for (sides, rect) in DividerPanel.outline(of: box.group.rect) {
                addHandle(rect, DividerPanel.cursor(for: sides), box) { [weak self, weak box] phase, d in
                    if let self, let box { self.dragDivider(box, phase) { $0.stretching(sides, by: d, minimums: box.minimums, visible: visible) } }
                }
            }
        }
    }

    private func addHandle(_ rect: CGRect, _ cursor: NSCursor, _ box: Box, drag: @escaping (NSEvent.Phase, CGPoint) -> Void) {
        let panel = DividerPanel(cursor: cursor, actions: .init(
            drag: drag,
            doubleClick: { [weak self, weak box] in if let box { self?.part(box) } },
            menu: { [weak self, weak box] in box.flatMap { self?.menu(for: $0) } }))
        panel.setFrame(space.flip(rect), display: true)
        panel.orderFrontRegardless()
        dividers.append(panel)
    }

    private func dragDivider(_ box: Box, _ phase: NSEvent.Phase, _ change: (SnapGroup) -> SnapGroup) {
        if phase == .began {
            guard !busy else { return }
            closePill()
            remember(UndoStep(frames: box.actual, box: box, previous: box.group))
            dividerDrag = (box, box.group)
        }
        guard let start = dividerDrag?.start, dividerDrag?.box === box else { return }
        box.group = change(start)
        stages[box.displayID]?.wake()
        for (key, frame) in box.group.frames { moveLive(key, to: frame) }
        if phase == .ended {
            perform { [self] in
                while !movingLive.isEmpty { try? await Task.sleep(for: .milliseconds(10)) }
                if let stage = stages[box.displayID] { await arrange(box, stage: stage, shots: nil) }
                dividerDrag = nil
            }
        }
    }

    /// Sends only the newest frame, so a slow app skips steps instead of falling behind.
    func moveLive(_ key: WindowKey, to frame: CGRect, sizeToo: Bool = true) {
        pendingFrames[key] = (frame, sizeToo)
        guard let window = windows[key], movingLive.insert(key).inserted else { return }
        Task { @MainActor [self] in
            while let next = pendingFrames.removeValue(forKey: key) {
                await AXQueues.run(pid: window.pid) {
                    try? window.setPosition(next.frame.origin)
                    if next.sizeToo { try? window.setSize(next.frame.size) }
                }
            }
            movingLive.remove(key)
        }
    }

    func trackActualFrames(_ box: Box) {
        for w in ListedWindow.current() where box.group.contains(w.key) { box.actual[w.key] = w.frame }
    }
}
