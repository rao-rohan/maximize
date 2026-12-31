import AppKit
import ScreenCaptureKit
import SnapCore

/// Owns every group and drag, and turns user input into bridges, snaps, resizes and collapses.
@MainActor
final class Coordinator {
    /// A snapped group plus what is known about its real windows.
    final class Box {
        var group: SnapGroup
        let displayID: CGDirectDisplayID
        /// Frames the apps really have, which can differ from the layout.
        var actual: [WindowKey: CGRect]
        var minimums: [WindowKey: CGSize] = [:]
        var minimizeButtons: [WindowKey: CGRect] = [:] // Relative to the window's origin.
        var saved: [WindowKey: CGImage] = [:]
        var isVisible = false, isCollapsed = false
        var presence = 0.0
        init(_ group: SnapGroup, displayID: CGDirectDisplayID) {
            self.group = group; self.displayID = displayID; actual = group.frames
        }
    }

    private struct Shots { var windows: [WindowKey: CGImage]; var fills: [WindowKey: CGColor]; var background: CGImage; var region: CGRect }

    private final class Drag {
        enum Mode { case undecided, moving, resizing }
        let window: ListedWindow
        let displays: [CGDirectDisplayID: Stage]
        var frame: CGRect
        var mode = Mode.undecided
        var option: Bool
        var engine: SnapEngine
        var stage: Stage?
        var ineligible: Set<WindowKey> = []
        /// The bridge on screen. It eases towards the engine's answer, so it can't pop.
        var shown: (target: WindowKey, frame: CGRect, strength: Double)?
        var preparing: (target: WindowKey, task: Task<Shots?, Never>)?
        init(_ window: ListedWindow, stages: [CGDirectDisplayID: Stage], option: Bool, tuning: Tuning) {
            self.window = window; displays = stages; frame = window.frame; self.option = option
            engine = SnapEngine(bridgeDistance: tuning.bridgeDistance)
        }
    }

    private struct Collapse { var icons: [WindowKey: CGRect]; var presence = 0.0 }
    private struct UndoStep { let frames: [WindowKey: CGRect]; let box: Box; let previous: SnapGroup? }

    var tuning = Tuning() {
        didSet { for s in stages.values { s.tuning = tuning; s.wake() } }
    }
    var isEnabled = true { didSet { if !isEnabled { drag = nil }; updateDividers() } }

    private var stages: [CGDirectDisplayID: Stage] = [:]
    private var boxes: [Box] = []
    private var windows: [WindowKey: AXWindow] = [:]
    private var radii: [WindowKey: CGFloat] = [:] // Measured from captures.
    private var drag: Drag?
    private var dividerDrag: (box: Box, start: SnapGroup)?
    private var dividers: [DividerPanel] = []
    private var collapse: Collapse?
    private var undoSteps: [UndoStep] = []
    private var busy = false
    private let events = WindowEvents()
    private let clicks = ClickTap()
    private var monitors: [Any] = []
    private var pendingFrames: [WindowKey: CGRect] = [:]
    private var movingLive: Set<WindowKey> = []
    private var wallpaperDate = Date.distantPast
    private var space: ScreenSpace { ScreenSpace(primaryHeight: NSScreen.screens.first?.frame.height ?? 0) }

    // MARK: Lifecycle

    func start() {
        rebuildStages()
        refreshWallpaper()
        log("reduce motion \(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion), rim \(stages.values.allSatisfy { $0.rim != nil })")
        monitors.append(NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp]) { [weak self] event in
            let type = event.type, option = event.modifierFlags.contains(.option)
            MainActor.assumeIsolated { self?.mouse(type, option: option) }
        } as Any)
        monitors.append(NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask), code = event.keyCode
            guard flags.contains([.control, .option]), !flags.contains(.command) else { return }
            MainActor.assumeIsolated {
                switch code {
                case 6: self?.undo()             // Z
                case 46: self?.collapseFront()   // M
                case 15: self?.restoreCollapsed() // R
                default: break
                }
            }
        } as Any)
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didActivateApplicationNotification, NSWorkspace.activeSpaceDidChangeNotification] {
            workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refreshSoon() }
            }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.rebuildStages() }
        }
        events.handler = { [weak self] in self?.windowEvent($0, $1) }
        clicks.intercept = { [weak self] in self?.interceptMinimize($0) ?? false }
    }

    private func rebuildStages() {
        stages.values.forEach { $0.close() }
        stages = [:]
        for screen in NSScreen.screens {
            guard let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID else { continue }
            let stage = Stage(screen: screen, displayID: id, space: space, tuning: tuning)
            stage.scene = { [weak self, weak stage] dt, acting in
                guard let self, let stage else { return (RimScene(), false) }
                return self.scene(on: stage, dt: dt, acting: acting)
            }
            stages[id] = stage
        }
    }

    private func stage(for frame: CGRect) -> Stage? {
        let all = Array(stages.values)
        return ScreenSpace.displayIndex(for: frame, displays: all.map(\.displayFrame)).map { all[$0] }
    }

    private func visibleArea(_ stage: Stage) -> CGRect {
        let screen = NSScreen.screens.first { space.flip($0.frame) == stage.displayFrame }
        return screen.map { space.flip($0.visibleFrame) } ?? stage.displayFrame
    }

    /// The measured radius, shifted by how far the slider is from its default.
    private func radius(_ key: WindowKey) -> CGFloat {
        guard let measured = radii[key] else { return CGFloat(tuning.cornerRadius) }
        return max(0, measured + CGFloat(tuning.cornerRadius - Tuning().cornerRadius))
    }

    private func box(with key: WindowKey) -> Box? { boxes.first { $0.group.contains(key) } }

    // MARK: Rim

    private func scene(on stage: Stage, dt: Double, acting: [WindowKey: Actor]) -> (RimScene, Bool) {
        var scene = RimScene(), animating = false
        if drag?.stage === stage { updateDrag() }

        func frame(_ key: WindowKey, _ box: Box) -> CGRect? { acting[key]?.frame ?? box.actual[key] }

        for box in boxes where box.displayID == stage.displayID {
            let isActing = box.group.keys.contains { acting[$0] != nil }
            let goal = (box.isVisible || isActing) && !(box.isCollapsed && !isActing) ? 1.0 : 0.0
            box.presence = Self.ease(box.presence, goal, dt, 0.06)
            if box.presence != goal { animating = true }
            guard box.presence > 0 else { continue }
            if dividerDrag?.box === box { trackActualFrames(box); animating = true }
            for key in box.group.keys {
                guard let f = frame(key, box) else { continue }
                scene.windows.append(.init(frame: f, radius: acting[key].map { CGFloat($0.radius.value) } ?? radius(key), presence: box.presence))
            }
            for (a, b) in box.group.neighbours {
                guard let fa = frame(a, box), let fb = frame(b, box) else { continue }
                let distance = max(fb.minX - fa.maxX, fa.minX - fb.maxX, fb.minY - fa.maxY, fa.minY - fb.maxY)
                let join = max(0, min(1, 1 - Double(distance - box.group.gap) / 60)) * box.presence
                let strength = SnapEngine(bridgeDistance: tuning.bridgeDistance).strength(at: distance) * box.presence
                if let bridge = Bridge(from: fa, to: fb, strength: strength, join: join) { scene.liquid += [bridge.first, bridge.second] }
            }
        }

        if var c = collapse, !acting.isEmpty {
            c.presence = Self.ease(c.presence, 1, dt, 0.10)
            collapse = c
            for (key, icon) in c.icons {
                scene.windows.append(.init(frame: icon.insetBy(dx: 4, dy: 4), radius: icon.width * 0.22, presence: c.presence))
                if let actor = acting[key] {
                    let strength = SnapEngine(bridgeDistance: tuning.bridgeDistance).strength(at: max(0, icon.minY - actor.frame.maxY))
                    if let bridge = Bridge(from: actor.frame, to: icon.insetBy(dx: 4, dy: 4), strength: strength * c.presence) {
                        scene.liquid += [bridge.first, bridge.second]
                    }
                }
            }
        }

        if let drag, drag.stage === stage, drag.mode == .moving {
            let candidate = drag.engine.current
            if let candidate, let target = drag.shown, target.target == candidate.target {
                let goal = drag.engine.strength(at: candidate.distance)
                drag.shown?.strength = Self.ease(target.strength, goal, dt, 0.045)
                animating = true
            } else if let old = drag.shown {
                let strength = Self.ease(old.strength, 0, dt, 0.045)
                drag.shown = strength > 0 ? (old.target, old.frame, strength) : nil
                animating = true
            }
            if let shown = drag.shown {
                let presence = min(1, shown.strength * 4)
                scene.windows.append(.init(frame: drag.frame, radius: radius(drag.window.key), presence: presence))
                if box(with: shown.target)?.isVisible != true {
                    scene.windows.append(.init(frame: shown.frame, radius: radius(shown.target), presence: presence))
                }
                if let bridge = Bridge(from: shown.frame, to: drag.frame, strength: shown.strength) {
                    scene.liquid += [bridge.first, bridge.second]
                }
            }
        }
        return (scene, animating)
    }

    private static func ease(_ value: Double, _ goal: Double, _ dt: Double, _ time: Double) -> Double {
        let next = goal + (value - goal) * exp(-dt / time)
        return abs(next - goal) < 0.004 ? goal : next
    }

    // MARK: Dragging

    private func mouse(_ type: NSEvent.EventType, option: Bool) {
        guard isEnabled, !busy else { drag = nil; return }
        switch type {
        case .leftMouseDown:
            let point = space.flip(CGRect(origin: NSEvent.mouseLocation, size: .zero)).origin
            drag = ListedWindow.current().first { $0.frame.contains(point) }
                .map { Drag($0, stages: stages, option: option, tuning: tuning) }
        case .leftMouseDragged:
            drag?.option = option
            // While a bridge shows, every frame already reads the window list. Reading it is the
            // costliest part of a drag, so don't do it again for the event.
            if drag?.stage?.isRunning != true { updateDrag() }
        case .leftMouseUp:
            drag?.option = option
            updateDrag()
            endDrag()
        default: break
        }
    }

    private func updateDrag() {
        guard let drag else { return }
        let list = ListedWindow.current()
        guard let now = list.first(where: { $0.key == drag.window.key }) else { return }
        drag.frame = now.frame
        if drag.mode == .undecided {
            let start = drag.window.frame
            if abs(now.frame.width - start.width) > 1 || abs(now.frame.height - start.height) > 1 { drag.mode = .resizing }
            else if hypot(now.frame.minX - start.minX, now.frame.minY - start.minY) > 3 { drag.mode = .moving }
        }
        guard drag.mode != .undecided else { return }
        if let own = box(with: now.key) { own.isVisible = false; clearDividers() }
        guard drag.mode == .moving, let stage = stage(for: now.frame) else { return }
        drag.stage = stage

        let member = box(with: now.key) != nil
        var targets: [WindowKey: CGRect] = [:]
        if !member, !drag.option {
            var front: [CGRect] = []
            for w in list where w.key != now.key {
                if w.frame.width >= 200, w.frame.height >= 120, !drag.ineligible.contains(w.key), stage === self.stage(for: w.frame),
                   SnapEngine.coveredFraction(of: w.frame, by: front) <= 0.25 { targets[w.key] = w.frame }
                front.append(w.frame)
            }
        }
        let candidate = drag.engine.update(dragged: now.frame, targets: targets, edges: { [self] key in
            box(with: key)?.group.openEdges(of: key) ?? [.left, .right, .bottom]
        }, stackable: Set(targets.keys.filter { box(with: $0) != nil }))
        // Another window dragged across a group would sit under its rim, so hide the rim.
        for b in boxes where !b.group.contains(now.key) && b.isVisible {
            let joining = candidate.map { b.group.contains($0.target) } ?? false
            if !joining, b.actual.values.contains(where: { $0.intersects(now.frame.insetBy(dx: 2, dy: 2)) }) {
                b.isVisible = false; clearDividers(); stage.wake()
            }
        }
        if let candidate, let frame = targets[candidate.target] {
            if drag.shown == nil { stage.resetFrameReport() }
            if drag.shown?.target == candidate.target { drag.shown?.frame = frame } else { drag.shown = (candidate.target, frame, 0) }
            if drag.preparing?.target != candidate.target { prepare(drag, target: candidate.target, list: list, stage: stage) }
        }
        if drag.shown != nil { stage.wake() }
    }

    /// Starts the slow work while the bridge is forming, so release can animate at once.
    private func prepare(_ drag: Drag, target: WindowKey, list: [ListedWindow], stage: Stage) {
        let keys = [drag.window.key] + (box(with: target)?.group.keys ?? [target])
        refreshWallpaper()
        drag.preparing = (target, Task { @MainActor [weak self] in
            guard let self else { return nil }
            for key in keys where windows[key] == nil {
                guard let listed = list.first(where: { $0.key == key }) else { continue }
                windows[key] = await AXQueues.run(pid: listed.pid) { AXWindow.find(key, pid: listed.pid, appName: listed.appName) }
                // Not a standard window (a sheet, panel or fullscreen window), so not a target.
                if windows[key] == nil { drag.ineligible.insert(key) }
            }
            return await capture(keys, region: stage.displayFrame, stage: stage)
        })
    }

    private func endDrag() {
        guard let drag else { return }
        self.drag = nil
        defer { refreshSoon() }
        if drag.shown != nil, let stage = drag.stage { log("bridge \(stage.frameReport)") }
        guard drag.mode != .undecided else { return }
        if let own = box(with: drag.window.key) {
            perform { [self] in
                if drag.mode == .resizing { await followResize(own, key: drag.window.key, frame: drag.frame) }
                else if drag.option { await detach(drag.window.key, from: own) }
                else { await followMove(own, key: drag.window.key, frame: drag.frame) }
            }
            return
        }
        guard let candidate = drag.engine.current, !drag.option, let stage = drag.stage,
              let target = drag.shown?.frame else { drag.stage?.wake(); return }
        perform { [self] in await snap(drag, to: candidate, targetFrame: target, stage: stage) }
    }

    /// One transition at a time; input that arrives meanwhile is ignored.
    private func perform(_ work: @escaping @MainActor () async -> Void) {
        guard !busy else { return }
        busy = true
        Task { @MainActor in
            await work()
            busy = false
            refreshVisibility()
        }
    }

    // MARK: Snapping

    private func snap(_ drag: Drag, to candidate: SnapCandidate, targetFrame: CGRect, stage: Stage) async {
        let key = drag.window.key
        let shots = await drag.preparing?.task.value
        guard windows[key] != nil, windows[candidate.target] != nil else { stage.wake(); return }
        let existing = box(with: candidate.target)
        let box = existing ?? Box(SnapGroup(key: candidate.target, frame: targetFrame, gap: tuning.gap), displayID: stage.displayID)
        guard let joined = box.group.adding(key, size: drag.frame.size, to: candidate.target, edge: candidate.edge, visible: visibleArea(stage)) else {
            log("no room to snap"); stage.wake(); return
        }
        var frames = box.actual
        frames[key] = drag.frame
        remember(UndoStep(frames: frames, box: box, previous: existing?.group))
        box.group = joined
        box.actual = frames
        if existing == nil { boxes.append(box) }
        for k in joined.keys { if let w = windows[k] { events.watch(w, key: k) } }
        log("snap \(candidate.edge.rawValue)")
        await arrange(box, stage: stage, shots: shots)
        for k in joined.keys where box.minimizeButtons[k] == nil {
            guard let w = windows[k], let origin = box.actual[k]?.origin else { continue }
            if let button = await AXQueues.run(pid: w.pid, { w.minimizeButtonFrame() }) {
                box.minimizeButtons[k] = button.offsetBy(dx: -origin.x, dy: -origin.y)
            }
        }
    }

    /// Animates a box's windows from where they are to its layout, resizing the real ones
    /// behind the stand-ins. Without captures the windows simply move.
    private func arrange(_ box: Box, stage: Stage, shots: Shots?) async {
        let keys = box.group.keys
        let from = box.actual
        var goal = box.group.frames
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if let shots, keys.allSatisfy({ shots.windows[$0] != nil && from[$0] != nil }) {
            let actors = keys.compactMap { key -> Actor? in
                guard let image = shots.windows[key], let start = from[key], let end = goal[key] else { return nil }
                return Actor(key: key, image: image, fill: shots.fills[key], imageSize: start.size, from: start, to: reduceMotion ? start : end,
                             radius: (Double(radius(key)), Double(radius(key))), tuning: tuning)
            }
            await stage.begin(background: shots.background, region: shots.region, actors: actors)
        }
        let clock = ContinuousClock(), started = clock.now
        await apply(goal, to: box, visible: visibleArea(stage))
        // An app that refused to shrink gets the room it needs: one refit, never a loop.
        var refit = false, needed = box.minimums
        for (key, frame) in goal {
            guard let got = box.actual[key] else { continue }
            let over = CGSize(width: got.width - frame.width, height: got.height - frame.height)
            if over.width > 1 { needed[key, default: .zero].width = got.width; refit = true }
            if over.height > 1 { needed[key, default: .zero].height = got.height; refit = true }
            // A small excess is an app rounding to whole characters, not its smallest size.
            // Remembering that as a minimum would jam the divider.
            if over.width > Self.largestStep { box.minimums[key, default: .zero].width = got.width }
            if over.height > Self.largestStep { box.minimums[key, default: .zero].height = got.height }
        }
        if refit {
            box.group = box.group.fitting(minimums: needed, visible: visibleArea(stage))
            goal = box.group.frames
            await apply(goal, to: box, visible: visibleArea(stage))
        }
        log("AX \(clock.now - started), refit \(refit)")
        if !stage.actors.isEmpty {
            if !reduceMotion {
                for actor in stage.actors { if let f = box.actual[actor.key] { actor.spring.retarget(f) } }
                if let content = try? await WindowCapture.shareableContent() {
                    for actor in stage.actors {
                        guard let f = box.actual[actor.key], f.size != from[actor.key]?.size else { continue }
                        if let image = try? await WindowCapture.window(actor.key, in: content) { actor.showResized(image, size: f.size) }
                    }
                }
                await stage.settle()
            }
            log("snap \(stage.frameReport)")
            await stage.finish(duration: reduceMotion ? 0.25 : tuning.crossfade)
        }
    }

    private func apply(_ frames: [WindowKey: CGRect], to box: Box, visible: CGRect) async {
        let tasks = frames.compactMap { key, frame -> Task<(WindowKey, CGRect?), Never>? in
            guard let window = windows[key] else { return nil }
            let original = box.actual[key] ?? frame
            return Task {
                await AXQueues.run(pid: window.pid) {
                    let result = FrameApplier.apply(target: frame, original: original, visible: visible, to: window)
                    return (key, result.actual)
                }
            }
        }
        for task in tasks {
            let (key, frame) = await task.value
            if let frame { box.actual[key] = frame }
        }
    }

    private func capture(_ keys: [WindowKey], region: CGRect, stage: Stage) async -> Shots? {
        guard CGPreflightScreenCaptureAccess() else { return nil }
        let clock = ContinuousClock(), started = clock.now
        do {
            let content = try await WindowCapture.shareableContent()
            var images: [WindowKey: CGImage] = [:], fills: [WindowKey: CGColor] = [:]
            try await withThrowingTaskGroup(of: (WindowKey, CGImage, CGColor?).self) { group in
                for key in keys { 
                    group.addTask { // Reading pixels here keeps it off the main thread.
                        let image = try await WindowCapture.window(key, in: content)
                        return (key, image, WindowCapture.commonColor(in: image))
                    }
                }
                for try await (key, image, fill) in group { images[key] = image; fills[key] = fill }
            }
            for w in ListedWindow.current() {
                if let image = images[w.key] { radii[w.key] = WindowCapture.cornerRadius(of: image, width: w.frame.width) }
            }
            log("corner radii \(keys.compactMap { radii[$0].map { String(format: "%.1f", $0) } })")
            let background = try await WindowCapture.background(region, without: Set(keys), display: stage.displayID, in: content)
            log("captured \(keys.count) windows in \(clock.now - started)")
            return Shots(windows: images, fills: fills, background: background, region: region)
        } catch {
            log("capture failed: \(error)")
            return nil
        }
    }

    private func refreshWallpaper() {
        guard CGPreflightScreenCaptureAccess(), Date().timeIntervalSince(wallpaperDate) > 30 else { return }
        wallpaperDate = Date()
        for stage in stages.values {
            Task { @MainActor in
                if let image = try? await WindowCapture.wallpaper(display: stage.displayID) { stage.rim?.setWallpaper(image) }
            }
        }
    }

    // MARK: Changing a group

    private func followMove(_ box: Box, key: WindowKey, frame: CGRect) async {
        guard let old = box.group.frames[key], let stage = stage(for: frame) else { return }
        remember(UndoStep(frames: box.actual, box: box, previous: box.group))
        box.group.rect = box.group.rect.offsetBy(dx: frame.minX - old.minX, dy: frame.minY - old.minY)
        box.actual[key] = frame
        await arrange(box, stage: stage, shots: await capture(box.group.keys, region: stage.displayFrame, stage: stage))
    }

    private func followResize(_ box: Box, key: WindowKey, frame: CGRect) async {
        guard let stage = stage(for: frame) else { return }
        remember(UndoStep(frames: box.actual, box: box, previous: box.group))
        box.group = box.group.resized(key, to: frame)
        box.actual[key] = frame
        await arrange(box, stage: stage, shots: nil)
    }

    private func detach(_ key: WindowKey, from box: Box) async {
        remember(UndoStep(frames: box.actual, box: box, previous: box.group))
        guard let rest = box.group.removing(key) else { boxes.removeAll { $0 === box }; wakeAll(); return }
        box.group = rest
        box.actual[key] = nil
        guard let stage = stages[box.displayID] else { return }
        await arrange(box, stage: stage, shots: await capture(rest.keys, region: stage.displayFrame, stage: stage))
    }

    private func remember(_ step: UndoStep) { undoSteps = undoSteps.suffix(19) + [step] }

    func undo() {
        guard !busy, let step = undoSteps.popLast() else { return }
        perform { [self] in
            step.box.isVisible = false
            wakeAll()
            await apply(step.frames, to: step.box, visible: stages[step.box.displayID].map(visibleArea) ?? .infinite)
            if let previous = step.previous {
                step.box.group = previous
                if !boxes.contains(where: { $0 === step.box }) { boxes.append(step.box) }
            } else {
                boxes.removeAll { $0 === step.box }
            }
            log("undone")
        }
    }

    private func windowEvent(_ key: WindowKey, _ event: WindowEvents.Event) {
        guard let box = box(with: key) else { return }
        switch event {
        case .closed:
            windows[key] = nil
            perform { [self] in await detach(key, from: box) }
        case .minimized: refreshSoon()
        case .restored:
            guard box.isCollapsed, !busy else { return }
            perform { [self] in await setMinimized(false, box); box.isCollapsed = false }
        }
    }

    // MARK: Visibility and dividers

    private func refreshSoon() {
        Task { @MainActor [weak self] in
            for delay in [80, 300] { // Window order can take a moment to change after a click.
                try? await Task.sleep(for: .milliseconds(delay))
                self?.refreshVisibility()
            }
        }
    }

    /// A rim is drawn only when nothing covers its group, because the panel is above every app.
    private func refreshVisibility() {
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
            box.isVisible = found == keys.count && !covered && !box.isCollapsed
        }
        clicks.isEnabled = isEnabled && boxes.contains { $0.isVisible }
        updateDividers()
        wakeAll()
    }

    private func wakeAll() { stages.values.forEach { $0.wake() } }
    private func clearDividers() { dividers.forEach { $0.orderOut(nil) }; dividers = [] }

    private func updateDividers() {
        guard dividerDrag == nil else { return }
        clearDividers()
        guard isEnabled else { return }
        for box in boxes where box.isVisible {
            for (divider, rect) in box.group.dividers {
                var vertical = false
                if case .column = divider { vertical = true }
                let panel = DividerPanel(vertical: vertical) { [weak self, weak box] phase, delta in
                    if let self, let box { self.dragDivider(divider, of: box, phase, by: delta) }
                }
                panel.setFrame(space.flip(rect), display: true)
                panel.orderFrontRegardless()
                dividers.append(panel)
            }
        }
    }

    private func dragDivider(_ divider: SnapGroup.Divider, of box: Box, _ phase: NSEvent.Phase, by delta: CGFloat) {
        if phase == .began {
            guard !busy else { return }
            remember(UndoStep(frames: box.actual, box: box, previous: box.group))
            dividerDrag = (box, box.group)
        }
        guard let start = dividerDrag?.start, dividerDrag?.box === box else { return }
        box.group = start.moving(divider, by: delta, minimums: box.minimums)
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
    private func moveLive(_ key: WindowKey, to frame: CGRect) {
        pendingFrames[key] = frame
        guard let window = windows[key], movingLive.insert(key).inserted else { return }
        Task { @MainActor [self] in
            while let next = pendingFrames.removeValue(forKey: key) {
                await AXQueues.run(pid: window.pid) {
                    try? window.setPosition(next.origin)
                    try? window.setSize(next.size)
                }
            }
            movingLive.remove(key)
        }
    }

    private func trackActualFrames(_ box: Box) {
        for w in ListedWindow.current() where box.group.contains(w.key) { box.actual[w.key] = w.frame }
    }

    // MARK: Collapsing into the Dock

    private func interceptMinimize(_ point: CGPoint) -> Bool {
        guard isEnabled, !busy, let top = ListedWindow.current().first(where: { $0.frame.contains(point) }),
              let box = box(with: top.key), box.isVisible,
              let button = box.minimizeButtons[top.key]?.offsetBy(dx: top.frame.minX, dy: top.frame.minY),
              button.contains(point) else { return false }
        perform { [self] in await collapse(box) }
        return true
    }

    func collapseFront() {
        guard let box = boxes.first(where: { $0.isVisible }) else { return }
        perform { [self] in await collapse(box) }
    }

    func restoreCollapsed() {
        guard let box = boxes.last(where: { $0.isCollapsed }) else { return }
        perform { [self] in await expand(box) }
    }

    private func setMinimized(_ on: Bool, _ box: Box) async {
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
    private func collapse(_ box: Box) async {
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
        defer { box.isCollapsed = false; box.saved = [:] }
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

    private static let largestStep: CGFloat = 40

    /// Waits for the system to finish bringing every window of a box back. The Dock restores
    /// windows one after another, so the last can take seconds on a slow Mac.
    private func waitUntilOnScreen(_ box: Box, deadline: ContinuousClock.Instant) async {
        while ContinuousClock.now < deadline {
            let shown = ListedWindow.current().filter { box.actual[$0.key]?.size == $0.frame.size }.map(\.key)
            if Set(shown).isSuperset(of: box.group.keys) { return }
            await wait(until: .now.advanced(by: .milliseconds(50)))
        }
    }

    private func wait(until time: ContinuousClock.Instant) async { try? await Task.sleep(until: time, clock: .continuous) }

    private static let logs = ProcessInfo.processInfo.environment["LIQUIDSNAP_LOG"] != nil
    /// Timings and state only. Never window titles or content.
    private func log(_ message: @autoclosure () -> String) {
        guard Self.logs else { return }
        print("[LiquidSnap] \(message())"); fflush(stdout)
    }
}
