import AppKit
import SnapCore

/// What a group can be asked from its name and the menu: names, layouts and saved frames.
extension Coordinator {
    // MARK: Names, layouts and saved frames

    func restOnGlass(_ p: CGPoint) {
        guard preferences.frameName != .never || pill.isOpen else { return }
        // Open to try one after another, until a click elsewhere or Escape.
        if pill.showsLayouts { return }
        let on = boxes.first { b in
            b.isVisible && (DividerPanel.outline(of: b.group.rect).map(\.1) + b.group.dividers.values).contains { $0.contains(p) }
        }
        guard on != nil || pill.isOpen || pillDwell.deadline != nil else { return }
        let inside = pill.isOpen && pill.region.contains(p)
        switch pillDwell.update(on: on?.group.keys.first, inside: inside, at: ProcessInfo.processInfo.systemUptime) {
        case .open: if let on, !(pill.isPersistent && pillBox === on) { showPill(on, at: p) }
        case .close: if !pill.isPersistent { closePill(); updatePersistentPill() }
        case nil: break
        }
        pillTimer?.cancel()
        guard let deadline = pillDwell.deadline else { return }
        pillTimer = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(max(0.005, deadline - ProcessInfo.processInfo.systemUptime)))
            if !Task.isCancelled { self?.restOnGlass(Pointer.location) }
        }
    }


    func closePill() { pill.close(); pill.isPersistent = false; pillBox = nil; pillDwell.reset(); pillTimer?.cancel() }

    func updatePersistentPill() {
        // Layouts stay open to try another, even when one leaves the group partly covered.
        if let pillBox, !pillBox.isVisible {
            let isStillThere = !pillBox.isCollapsed && boxes.contains { $0 === pillBox }
            if !(pill.showsLayouts && isStillThere) { closePill() }
        }
        guard preferences.frameName == .always, !pill.isOpen, let box = boxes.first(where: { $0.isVisible && frames[$0.frameID] != nil }) else { return }
        showPill(box, at: CGPoint(x: box.group.rect.midX, y: box.group.rect.minY))
        pill.isPersistent = true
    }

    static func name(_ layout: SnapGroup.Layout, count: Int) -> String {
        switch layout {
        case .columns: String(localized: "Columns")
        case .grid: count == 2 ? String(localized: "Rows") : String(localized: "Grid")
        case .mainStack: String(localized: "Main + stack")
        case .bento: String(localized: "Bento")
        }
    }

    /// Layouts the windows fit, with the last used one in the big place.
    private func layouts(_ box: Box) -> [GroupPill.Option] {
        let keys = box.group.keys
        let big = ListedWindow.current().first { keys.contains($0.key) }?.key ?? keys[0]
        return SnapGroup.Layout.allCases.compactMap { layout in
            box.group.arranged(layout, big: big, minimums: box.minimums).map {
                GroupPill.Option(layout: layout, name: Self.name(layout, count: keys.count), frames: Array($0.frames.values))
            }
        }
    }

    private func showPill(_ box: Box, at p: CGPoint) {
        guard let stage = stages[box.displayID], let screen = NSScreen.screens.first(where: { space.flip($0.frame) == stage.displayFrame }) else { return }
        pillBox = box
        pill.isPersistent = false
        pill.onLayout = { [weak self, weak box] layout in if let self, let box { self.relayout(box, layout) } }
        pill.onName = { [weak self, weak box] in
            guard let self, let box else { return }
            self.menu(for: box).popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
        }
        pill.show(name: frames[box.frameID]?.name ?? String(localized: "Joined windows"), options: layouts(box), at: p, visible: visibleArea(stage), screen: screen)
    }

    func leaveLayouts() {
        guard pill.showsLayouts else { return }
        closePill()
        updatePersistentPill()
    }

    private func relayout(_ box: Box, _ layout: SnapGroup.Layout) {
        whenFree { [weak self] in self?.relayoutNow(box, layout) }
    }
    private func relayoutNow(_ box: Box, _ layout: SnapGroup.Layout) {
        guard boxes.contains(where: { $0 === box }) else { return }
        let keys = box.group.keys
        let big = ListedWindow.current().first { keys.contains($0.key) }?.key ?? keys[0]
        guard let next = box.group.arranged(layout, big: big, minimums: box.minimums), let stage = stages[box.displayID] else { return }
        perform { [self] in
            log("layout \(layout.rawValue)")
            remember(UndoStep(frames: box.actual, box: box, previous: box.group))
            clearDividers()
            let shots = await capture(keys, region: stage.displayFrame, stage: stage)
            box.group = next
            await arrange(box, stage: stage, shots: shots)
        }
    }

    func part(_ box: Box) { whenFree { [weak self] in self?.partNow(box) } }
    private func partNow(_ box: Box) {
        guard boxes.contains(where: { $0 === box }) else { return }
        log("parted")
        remember(UndoStep(frames: box.actual, box: box, previous: box.group))
        closePill()
        boxes.removeAll { $0 === box }
        box.group.keys.forEach { oldSizes[$0] = nil }
        refreshVisibility()
    }

    func menu(for box: Box) -> NSMenu {
        log("menu on the glass")
        let menu = NSMenu()
        if let saved = frames[box.frameID] {
            menu.addItem(ActionItem(String(localized: "Update “\(saved.name)”")) { [weak self] in self?.save(box, id: saved.id, name: saved.name) })
            menu.addItem(ActionItem(String(localized: "Rename…")) { [weak self] in
                guard let self else { return }
                Note.ask(String(localized: "Name this frame"), value: saved.name, look: self.preferences.look) { self.frames.rename(saved.id, to: $0); self.closePill() }
            })
            menu.addItem(ActionItem(String(localized: "Save as New…")) { [weak self] in self?.askToSave(box) })
        } else {
            menu.addItem(ActionItem(String(localized: "Save This Frame…")) { [weak self] in self?.askToSave(box) })
        }
        let others = frames.frames.filter { $0.id != box.frameID }
        if !others.isEmpty {
            menu.addItem(.separator())
            for f in others { menu.addItem(ActionItem(f.name) { [weak self] in self?.open(f) }) }
        }
        menu.addItem(.separator())
        let layoutMenu = NSMenu()
        for option in layouts(box) { layoutMenu.addItem(ActionItem(option.name) { [weak self] in self?.relayout(box, option.layout) }) }
        let item = NSMenuItem(title: String(localized: "Layout"), action: nil, keyEquivalent: "")
        item.submenu = layoutMenu
        menu.addItem(item)
        if frames[box.frameID] != nil {
            menu.addItem(ActionItem(String(localized: "Always Show the Name"), on: preferences.frameName == .always) { [weak self] in
                guard let self else { return }
                self.closePill() // Or the one opened by pointing would stand in for it.
                self.onNameDisplay(self.preferences.frameName == .always ? .hover : .always)
            })
        }
        menu.addItem(ActionItem(String(localized: "Part Windows")) { [weak self] in self?.part(box) })
        return menu
    }

    private func askToSave(_ box: Box) {
        Note.ask(String(localized: "Name this frame"), look: preferences.look) { [weak self] in self?.save(box, id: UUID(), name: $0) }
    }

    private func save(_ box: Box, id: UUID, name: String) {
        guard let stage = stages[box.displayID] else { return }
        var apps: [WindowKey: (bundleID: String, name: String)] = [:]
        for key in box.group.keys {
            guard let w = windows[key] else { continue }
            apps[key] = (NSRunningApplication(processIdentifier: w.pid)?.bundleIdentifier ?? "", w.appName)
        }
        frames.save(SavedFrame(id: id, name: name, group: box.group, visible: visibleArea(stage), apps: apps))
        box.frameID = id
        closePill()
        Note.show(String(localized: "Saved “\(name)”"), look: preferences.look, seconds: 2.5)
    }

    /// Brings a saved frame's apps back to their places, opening the ones that aren't running.
    func open(_ saved: SavedFrame) {
        closePill()
        guard let stage = stage(for: CGRect(origin: Pointer.location, size: CGSize(width: 1, height: 1))) ?? stages.values.first else { return }
        perform { [self] in
            log("open frame with \(saved.slots.count) windows")
            var found: [AXWindow?] = Array(repeating: nil, count: saved.slots.count)
            func used(_ w: AXWindow) -> Bool { found.contains { $0?.windowID == w.windowID } }
            func look() async {
                for (i, slot) in saved.slots.enumerated() where found[i] == nil {
                    guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: slot.bundleID).first else { continue }
                    let pid = app.processIdentifier, name = app.localizedName ?? slot.appName
                    let all = await AXQueues.run(pid: pid) { AXWindow.windows(pid: pid, appName: name, minimizedToo: true) }
                    found[i] = all.first { $0.windowID != nil && !$0.isMinimized && !used($0) } ?? all.first { $0.windowID != nil && !used($0) }
                }
            }
            await look()
            let asked = ContinuousClock.now
            for (i, slot) in saved.slots.enumerated() where found[i] == nil {
                guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: slot.bundleID) else { continue }
                let options = NSWorkspace.OpenConfiguration()
                options.activates = false
                NSWorkspace.shared.openApplication(at: url, configuration: options, completionHandler: nil)
            }
            while found.contains(where: { $0 == nil }), ContinuousClock.now - asked < .seconds(10) {
                await wait(until: .now.advanced(by: .milliseconds(250)))
                await look()
            }
            // They leave whatever group they were in.
            let keys = found.map { $0?.windowID }
            for key in keys.compactMap({ $0 }) {
                guard let old = box(with: key) else { continue }
                if let rest = old.group.removing(key) { old.group = rest; old.actual[key] = nil } else { boxes.removeAll { $0 === old } }
            }
            for w in found.compactMap({ $0 }) {
                await AXQueues.run(pid: w.pid) { if w.isMinimized { w.setMinimized(false) }; w.raise() }
            }
            guard let group = saved.group(windows: keys, visible: visibleArea(stage), gap: tuning.gap) else {
                Note.show(String(localized: "None of its apps opened"), look: preferences.look); return
            }
            let box = Box(group, displayID: stage.displayID)
            let waiting = ContinuousClock.now
            while ContinuousClock.now - waiting < .seconds(3) {
                let list = ListedWindow.current()
                for w in list where group.contains(w.key) { box.actual[w.key] = w.frame }
                if Set(list.map(\.key)).isSuperset(of: group.keys) { break }
                await wait(until: .now.advanced(by: .milliseconds(100)))
            }
            for w in found { if let w, let key = w.windowID { windows[key] = w; events.watch(w, key: key) } }
            box.frameID = saved.id
            for (key, f) in box.actual where oldSizes[key] == nil { oldSizes[key] = f.size }
            boxes.append(box)
            await arrange(box, stage: stage, shots: await capture(group.keys, region: stage.displayFrame, stage: stage))
            for key in group.keys {
                guard let w = windows[key], let origin = box.actual[key]?.origin else { continue }
                if let b = await AXQueues.run(pid: w.pid, { w.minimizeButtonFrame() }) { box.minimizeButtons[key] = b.offsetBy(dx: -origin.x, dy: -origin.y) }
            }
            let missing = zip(saved.slots, found).filter { $0.1 == nil }.map(\.0.appName)
            if !missing.isEmpty { Note.show(String(localized: "Didn’t open: \(missing.joined(separator: ", "))"), look: preferences.look) }
        }
    }
}
