import AppKit
import ScreenCaptureKit
import SnapCore

/// Owns every group and drag, and turns user input into bridges, snaps, resizes and collapses.
@MainActor
final class Coordinator {
    /// A snapped group plus what is known about its real windows.
    final class Box {
        var group: SnapGroup
        var displayID: CGDirectDisplayID
        /// Frames the apps really have, which can differ from the layout.
        var actual: [WindowKey: CGRect]
        /// Where this app last put them. Far from there, something else has moved them.
        var placed: [WindowKey: CGRect] = [:]
        var minimums: [WindowKey: CGSize] = [:]
        var minimizeButtons: [WindowKey: CGRect] = [:] // Relative to the window's origin.
        var saved: [WindowKey: CGImage] = [:]
        var isVisible = false, isCollapsed = false
        var presence = 0.0
        var frameID: UUID?
        init(_ group: SnapGroup, displayID: CGDirectDisplayID) {
            self.group = group; self.displayID = displayID; actual = group.frames
        }
    }

    struct Shots { var windows: [WindowKey: CGImage]; var fills: [WindowKey: CGColor]; var background: CGImage; var region: CGRect }

    final class Drag {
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
        /// Command is held, which takes a window out of its group.
        var command = false
        /// Whether the window is on its way out of its group, settled when it starts to move.
        var freed: Bool?
        var preparing: (target: WindowKey, task: Task<Shots?, Never>)?
        init(_ window: ListedWindow, stages: [CGDirectDisplayID: Stage], option: Bool, tuning: Tuning) {
            self.window = window; displays = stages; frame = window.frame; self.option = option
            engine = SnapEngine(bridgeDistance: tuning.bridgeDistance)
        }
    }

    struct Collapse { var icons: [WindowKey: CGRect]; var presence = 0.0 }
    struct UndoStep { let frames: [WindowKey: CGRect]; let box: Box; let previous: SnapGroup? }

    var tuning = Tuning() {
        didSet { for s in stages.values { s.tuning = tuning; s.wake() } }
    }
    var preferences = Preferences() { didSet { pill.look = preferences.look; refreshVisibility() } }
    let frames = FrameStore()
    /// The Dock icon under the pointer, if any.
    var dockApp: () -> DockApp? = { nil }
    var isEnabled = true { didSet { if !isEnabled { drag = nil }; updateDividers() } }

    var stages: [CGDirectDisplayID: Stage] = [:]
    var boxes: [Box] = []
    var windows: [WindowKey: AXWindow] = [:]
    private var radii: [WindowKey: CGFloat] = [:] // Measured from captures.
    var drag: Drag?
    var dividerDrag: (box: Box, start: SnapGroup)?
    private var followed: Box? // Its other windows are following a drag.
    var oldSizes: [WindowKey: CGSize] = [:]
    let pill = GroupPill()
    var pillDwell = Dwell<WindowKey>(delay: 0.3, grace: 0.35)
    var pillTimer: Task<Void, Never>?
    var pillBox: Box?
    var singleButtons: [WindowKey: CGRect] = [:]
    var lastButtonCheck = 0.0
    var dividers: [DividerPanel] = []
    var collapse: Collapse?
    private var undoSteps: [UndoStep] = []
    var busy = false
    let events = WindowEvents()
    let clicks = ClickTap()
    private var monitors: [Any] = []
    var pendingFrames: [WindowKey: (frame: CGRect, sizeToo: Bool)] = [:]
    var movingLive: Set<WindowKey> = []
    private var wallpaperDate = Date.distantPast
    var space: ScreenSpace { ScreenSpace(primaryHeight: NSScreen.screens.first?.frame.height ?? 0) }
    var dividersFor: [DividerPlace] = []
    var overSingleButton = false
    /// Someone chose in the menu when the name shows.
    var onNameDisplay: (NameDisplay) -> Void = { _ in }

    // MARK: Lifecycle

    func start() {
        rebuildStages()
        refreshWallpaper()
        log("reduce motion \(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion), rim \(stages.values.allSatisfy { $0.rim != nil })")
        monitors.append(NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp]) { [weak self] event in
            let type = event.type, flags = event.modifierFlags
            MainActor.assumeIsolated { self?.mouse(type, at: Pointer.location(of: event), option: flags.contains(.option), command: flags.contains(.command)) }
        } as Any)
        monitors.append(NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask), code = event.keyCode
            if code == 53 { MainActor.assumeIsolated { self?.leaveLayouts() } }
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
        events.focusChanged = { [weak self] in self?.refreshSoon() }
        events.handler = { [weak self] in self?.windowEvent($0, $1) }
        clicks.intercept = { [weak self] p in
            guard let self else { return false }
            return self.interceptMinimize(p) || self.interceptDock(p)
        }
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
        // The system moves the windows of a display that went away.
        for box in boxes where stages[box.displayID] == nil { adopt(box) }
        checkMovedSoon()
    }

    /// Draws a group's glass on the display that shows most of it.
    private func adopt(_ box: Box, at rect: CGRect? = nil) {
        guard let stage = stage(for: rect ?? box.group.rect) ?? stages.values.first, stage.displayID != box.displayID else { return }
        let old = stages[box.displayID]
        box.displayID = stage.displayID
        old?.wake(); stage.wake()
    }

    func stage(for frame: CGRect) -> Stage? {
        let all = Array(stages.values)
        return ScreenSpace.displayIndex(for: frame, displays: all.map(\.displayFrame)).map { all[$0] }
    }

    func visibleArea(_ stage: Stage) -> CGRect {
        let screen = NSScreen.screens.first { space.flip($0.frame) == stage.displayFrame }
        return screen.map { space.flip($0.visibleFrame) } ?? stage.displayFrame
    }

    /// The measured radius, shifted by how far the slider is from its default.
    func radius(_ key: WindowKey) -> CGFloat {
        guard let measured = radii[key] else { return CGFloat(tuning.cornerRadius) }
        return max(0, measured + CGFloat(tuning.cornerRadius - Tuning().cornerRadius))
    }

    func box(with key: WindowKey) -> Box? { boxes.first { $0.group.contains(key) } }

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
            if dividerDrag?.box === box || followed === box { trackActualFrames(box); animating = true }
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

    static func ease(_ value: Double, _ goal: Double, _ dt: Double, _ time: Double) -> Double {
        let next = goal + (value - goal) * exp(-dt / time)
        return abs(next - goal) < 0.004 ? goal : next
    }

    // MARK: Dragging

    /// The window picked up while something was still moving, and where. Its drag counts from when
    /// that ends.
    private var missed: (window: ListedWindow, pointer: CGPoint, option: Bool, droppedAt: CGPoint?)?

    /// The hand may hold still by the time the animation ends, or have let go already, and then no
    /// event would say that it took a window along.
    private func pickUpMissed() {
        guard let (window, start, option, droppedAt) = missed else { return }
        if droppedAt != nil { missed = nil }
        guard drag == nil, droppedAt != nil || NSEvent.pressedMouseButtons & 1 != 0, box(with: window.key) == nil,
              let now = ListedWindow.current().first(where: { $0.key == window.key })?.frame else { return }
        let point = droppedAt ?? Pointer.location, by = CGVector(dx: point.x - start.x, dy: point.y - start.y)
        // It went where the hand went, so the hand moved it and not the animation.
        guard hypot(by.dx, by.dy) > 3, now.size == window.frame.size,
              hypot(now.minX - window.frame.minX - by.dx, now.minY - window.frame.minY - by.dy) < 8 else { return }
        missed = nil
        drag = Drag(window, stages: stages, option: option, tuning: tuning)
        updateDrag()
        if droppedAt == nil { catchUp() } else { endDrag() }
    }

    private func mouse(_ type: NSEvent.EventType, at point: CGPoint, option: Bool, command: Bool) {
        if type == .leftMouseDown, !pill.region.contains(point) { leaveLayouts() }
        guard isEnabled else { drag = nil; missed = nil; return }
        if busy {
            drag = nil
            if type == .leftMouseDown { missed = ListedWindow.current().first { $0.frame.contains(point) }.map { ($0, point, option, nil) } }
            missed?.option = option
            if type == .leftMouseUp { missed?.droppedAt = point }
            return
        }
        // Taken during the animation, held still, and let go after it.
        if type == .leftMouseUp, drag == nil, missed != nil {
            missed?.option = option
            missed?.droppedAt = point
            pickUpMissed()
            return
        }
        if type == .leftMouseDragged, drag == nil, let key = missed?.window.key, box(with: key) == nil {
            drag = ListedWindow.current().first { $0.key == key }.map { Drag($0, stages: stages, option: option, tuning: tuning) }
        }
        missed = nil
        switch type {
        case .leftMouseDown:
            drag = ListedWindow.current().first { $0.frame.contains(point) }
                .map { Drag($0, stages: stages, option: option, tuning: tuning) }
            drag?.command = command
        case .leftMouseDragged:
            drag?.option = option
            drag?.command = command
            // While a bridge shows, every frame already reads the window list. Reading it is the
            // costliest part of a drag, so don't do it again for the event.
            if drag?.stage?.isRunning != true { updateDrag() }
            catchUp()
        case .leftMouseUp:
            drag?.option = option
            updateDrag()
            endDrag()
        default: break
        }
    }

    /// The system can move the window a moment after the pointer's last event. With the pointer then
    /// held still nothing else would say so, and the other windows would stay behind.
    private func catchUp() {
        lateUpdate?.cancel()
        guard let current = drag else { return }
        lateUpdate = Task { @MainActor [weak self] in
            for wait in [60, 140, 300, 600, 1000, 2000] {
                try? await Task.sleep(for: .milliseconds(wait))
                guard !Task.isCancelled, let self, self.drag === current, !self.busy else { return }
                self.updateDrag()
            }
        }
    }
    private var lateUpdate: Task<Void, Never>?

    private func updateDrag() {
        guard let drag else { return }
        let list = ListedWindow.current()
        guard let now = list.first(where: { $0.key == drag.window.key }) else { return }
        drag.frame = now.frame
        if drag.mode == .undecided {
            switch HandMotion(from: drag.window.frame, to: now.frame) {
            case .moving: drag.mode = .moving
            case .resizing: drag.mode = .resizing
            case nil: break
            }
        }
        guard drag.mode != .undecided else { return }
        let own = box(with: now.key)
        if own != nil { clearDividers(); closePill() }
        guard drag.mode == .moving, let stage = stage(for: now.frame) else { own?.isVisible = false; return }
        drag.stage = stage
        if let own { leadGroup(own, drag, now.frame, stage); return }

        var targets: [WindowKey: CGRect] = [:]
        if !drag.option, !ScreenSpace.isAtEdge(Pointer.location, of: stage.displayFrame) {
            var front: [CGRect] = []
            for w in list where w.key != now.key {
                if w.frame.width >= 200, w.frame.height >= 120, !drag.ineligible.contains(w.key), stage === self.stage(for: w.frame),
                   SnapEngine.coveredFraction(of: w.frame, by: front) <= 0.25 { targets[w.key] = w.frame }
                front.append(w.frame)
            }
        }
        let candidate = drag.engine.update(dragged: now.frame, targets: targets, edges: { [self] key in
            box(with: key)?.group.openEdges(of: key) ?? [.left, .right, .top, .bottom]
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

    /// Moves a group's other windows along with the one being dragged. The dragged one belongs to
    /// the system until the mouse is released, so it is never touched here.
    private func leadGroup(_ box: Box, _ drag: Drag, _ frame: CGRect, _ stage: Stage) {
        let start = drag.window.frame, d = CGPoint(x: frame.minX - start.minX, y: frame.minY - start.minY)
        if drag.freed == nil {
            drag.freed = drag.command || drag.option
            log(drag.freed == true ? "taking one out" : "moving together")
        }
        if drag.freed == true { box.isVisible = false; followed = nil; stage.wake(); return }
        followed = box
        adopt(box, at: box.group.rect.offsetBy(dx: d.x, dy: d.y))
        for (key, r) in box.group.frames where key != drag.window.key { moveLive(key, to: r.offsetBy(dx: d.x, dy: d.y), sizeToo: false) }
        stage.wake()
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
        if drag.mode == .undecided, let own = box(with: drag.window.key) { bringForward(own, last: drag.window.key) }
        if drag.shown != nil, let stage = drag.stage { log("bridge \(stage.frameReport)") }
        guard drag.mode != .undecided else { return }
        if let own = box(with: drag.window.key) {
            perform { [self] in
                if drag.mode == .resizing { await followResize(own, key: drag.window.key, frame: drag.frame) }
                else if drag.freed == true { await takeOut(drag, from: own) }
                else { await followMove(own, key: drag.window.key, frame: drag.frame) }
            }
            return
        }
        guard let candidate = drag.engine.current, !drag.option, let stage = drag.stage,
              let target = drag.shown?.frame else { drag.stage?.wake(); return }
        perform { [self] in await snap(drag, to: candidate, targetFrame: target, stage: stage) }
    }

    /// One transition at a time; input that arrives meanwhile is ignored.
    func perform(_ work: @escaping @MainActor () async -> Void) {
        guard !busy else { return }
        busy = true
        updateClicks()
        Task { @MainActor in
            await work()
            busy = false
            refreshVisibility()
            pickUpMissed()
        }
    }

    /// Runs now, or once the animation under way is over, for what mustn't get lost.
    func whenFree(_ work: @escaping @MainActor () -> Void) {
        guard busy else { work(); return }
        log("waiting for the animation to end")
        Task { @MainActor [weak self] in
            for _ in 0..<200 where self?.busy == true { try? await Task.sleep(for: .milliseconds(50)) }
            if self?.busy == false { work() }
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
            await sendBack(drag, stage); return
        }
        guard joined.keys.count <= limit(on: stage) else { await sendBack(drag, stage); return }
        for (k, size) in [(key, drag.frame.size), (candidate.target, targetFrame.size)] where oldSizes[k] == nil { oldSizes[k] = size }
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

    private func limit(on stage: Stage) -> Int {
        preferences.joinLimit > 0 ? preferences.joinLimit : JoinLimit.automatic(width: stage.displayFrame.width)
    }

    /// Returns a window that can't join to where it was picked up.
    private func sendBack(_ drag: Drag, _ stage: Stage) async {
        log("no room to snap")
        stage.wake()
        guard let window = windows[drag.window.key] else { return }
        let to = drag.window.frame, from = drag.frame, visible = visibleArea(stage)
        _ = await AXQueues.run(pid: window.pid) { FrameApplier.apply(target: to, original: from, visible: visible, to: window) }
        Note.show(String(localized: "There’s no room for one more here"), look: preferences.look, seconds: 3)
    }

    /// Let go too soon, it goes back to the others.
    private func takeOut(_ drag: Drag, from box: Box) async {
        guard !TakingOut.isOut(from: drag.window.frame, to: drag.frame) else { await free(drag.window.key, from: box); return }
        log("let go too soon, going back")
        guard let stage = stages[box.displayID] else { return }
        box.actual[drag.window.key] = drag.frame
        await arrange(box, stage: stage, shots: await capture(box.group.keys, region: stage.displayFrame, stage: stage))
    }

    /// Takes a window out and gives it the size it had before it joined.
    private func free(_ key: WindowKey, from box: Box) async {
        log("free")
        if let window = windows[key], let size = oldSizes[key] { await AXQueues.run(pid: window.pid) { try? window.setSize(size) } }
        oldSizes[key] = nil
        await detach(key, from: box)
    }

    /// Clicking one window of a group brings the covered ones forward too.
    private func bringForward(_ box: Box, last: WindowKey) {
        let list = ListedWindow.current(), keys = box.group.keys
        guard box.group.keys.count > 1, list.prefix(keys.count).contains(where: { !keys.contains($0.key) }) else { return }
        perform { [self] in
            // The clicked one last, so it keeps the keyboard.
            for key in keys.filter({ $0 != last }) + [last] {
                guard let window = windows[key] else { continue }
                await AXQueues.run(pid: window.pid) { window.raise() }
                try? await Task.sleep(for: .milliseconds(30))
            }
            log("brought forward")
        }
    }

    /// Animates a box's windows from where they are to its layout, resizing the real ones
    /// behind the stand-ins. Without captures the windows simply move.
    func arrange(_ box: Box, stage: Stage, shots: Shots?) async {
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
        // Before the animation ends, or a click on the glass meanwhile lands on what is behind it.
        if !box.isCollapsed { updateDividers(including: box) }
        if !stage.actors.isEmpty {
            if !reduceMotion {
                for actor in stage.actors { if let f = box.actual[actor.key] { actor.spring.retarget(f) } }
                await showResized(stage.actors.filter { box.actual[$0.key]?.size != from[$0.key]?.size }, as: box.actual)
                await stage.settle()
            }
            log("snap \(stage.frameReport)")
            await stage.finish(duration: reduceMotion ? 0.25 : tuning.crossfade)
        }
    }

    /// Gives stand-ins the picture of their window at its new size. Nobody can pick up a window
    /// before this is over, so what takes longer is left out: the real one shows a moment later.
    private func showResized(_ actors: [Actor], as frames: [WindowKey: CGRect]) async {
        guard !actors.isEmpty else { return }
        let pictures = Task { @MainActor in
            guard let content = try? await WindowCapture.shareableContent() else { return }
            await withTaskGroup(of: (WindowKey, CGImage?).self) { group in
                for key in actors.map(\.key) { group.addTask { (key, try? await WindowCapture.window(key, in: content)) } }
                for await (key, image) in group {
                    guard !Task.isCancelled else { return }
                    if let image, let size = frames[key]?.size { actors.first { $0.key == key }?.showResized(image, size: size) }
                }
            }
        }
        let end = ContinuousClock.now + .milliseconds(700)
        while ContinuousClock.now < end, actors.contains(where: { !$0.hasResized }) { try? await Task.sleep(for: .milliseconds(15)) }
        pictures.cancel()
    }

    private func apply(_ frames: [WindowKey: CGRect], to box: Box, visible: CGRect) async {
        let tasks = frames.compactMap { key, frame -> Task<(WindowKey, CGRect?), Never>? in
            guard let window = windows[key] else { return nil }
            let original = box.actual[key] ?? frame
            return Task {
                func move() async -> ApplyResult {
                    await AXQueues.run(pid: window.pid) { FrameApplier.apply(target: frame, original: original, visible: visible, to: window) }
                }
                var result = await move()
                if result.error == .timedOut {
                    // Once more, for an app that was only busy. One that has frozen costs the same
                    // short wait again, and no more.
                    try? await Task.sleep(for: .milliseconds(500))
                    result = await move()
                    Log.note("asked a busy app again, \(result.error == nil ? "and it answered" : "without an answer")")
                }
                return (key, result.actual)
            }
        }
        for task in tasks {
            let (key, frame) = await task.value
            if let frame { box.actual[key] = frame }
            box.placed[key] = box.actual[key]
        }
    }

    func capture(_ keys: [WindowKey], region: CGRect, stage: Stage) async -> Shots? {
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
            log("capture failed: \((error as NSError).domain) \((error as NSError).code)")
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
        guard let old = box.group.frames[key] else { return }
        remember(UndoStep(frames: box.actual, box: box, previous: box.group))
        box.group.rect = box.group.rect.offsetBy(dx: frame.minX - old.minX, dy: frame.minY - old.minY)
        adopt(box)
        guard let stage = stages[box.displayID] else { return }
        // Joined windows share a display, so one let go across two goes to the nearer.
        if stages.values.contains(where: { $0 !== stage && $0.displayFrame.intersects(box.group.rect) }) {
            box.group = box.group.brought(into: visibleArea(stage), minimums: box.minimums)
        }
        box.actual[key] = frame
        while !movingLive.isEmpty { try? await Task.sleep(for: .milliseconds(10)) }
        trackActualFrames(box)
        followed = nil
        // Usually the others are already there. Only a move the group can't follow needs animating.
        let near = box.group.frames.allSatisfy { k, f in box.actual[k].map { hypot($0.minX - f.minX, $0.minY - f.minY) < 40 } ?? false }
        await arrange(box, stage: stage, shots: near ? nil : await capture(box.group.keys, region: stage.displayFrame, stage: stage))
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
        followed = nil
        guard let rest = box.group.removing(key) else { boxes.removeAll { $0 === box }; wakeAll(); return }
        box.group = rest
        box.actual[key] = nil
        box.placed[key] = nil
        guard let stage = stages[box.displayID] else { return }
        await arrange(box, stage: stage, shots: await capture(rest.keys, region: stage.displayFrame, stage: stage))
    }

    func remember(_ step: UndoStep) { undoSteps = undoSteps.suffix(19) + [step] }

    func undo() { whenFree { [weak self] in self?.undoNow() } }
    private func undoNow() {
        guard !busy, let step = undoSteps.popLast() else { return }
        perform { [self] in
            step.box.isVisible = false
            wakeAll()
            adopt(step.box, at: step.frames.values.reduce(.null) { $0.union($1) })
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
            whenFree { [self] in if box.group.contains(key) { perform { [self] in await detach(key, from: box) } } }
        case .minimized: refreshSoon()
        case .moved: checkMovedSoon()
        case .restored:
            guard box.isCollapsed, !busy else { return }
            perform { [self] in await setMinimized(false, box); box.isCollapsed = false; forgetSingle(box) }
        }
    }

    /// A window manager's shortcut or the system's tiling can move a joined window. That one leaves
    /// its group, or the glass would be drawn around a window that is elsewhere. Animated by those
    /// that do it, so this looks when things have come to rest.
    private func checkMovedSoon() {
        // Our own moves end with the windows where they were put, and need no look.
        guard drag?.mode != .moving, dividerDrag == nil, movingLive.isEmpty, boxes.contains(where: { $0.group.keys.count > 1 }) else { return }
        movedCheck?.cancel()
        movedCheck = Task { @MainActor [weak self] in
            for _ in 0..<20 {
                try? await Task.sleep(for: .milliseconds(700))
                guard !Task.isCancelled, let self else { return }
                if busy || dividerDrag != nil || NSEvent.pressedMouseButtons & 1 != 0 { continue }
                checkMoved()
                return
            }
        }
    }
    private var movedCheck: Task<Void, Never>?

    private func checkMoved() {
        let now = Dictionary(ListedWindow.current().map { ($0.key, $0.frame) }) { a, _ in a }
        for box in boxes where box.group.keys.count > 1 && !box.isCollapsed && box.group.keys.allSatisfy({ now[$0] != nil }) {
            // An app that was too busy to answer can have done what it was asked since.
            for (key, goal) in box.group.frames {
                if let f = now[key], GroupDrift(placed: [key: goal], now: [key: f], tolerance: Self.largestStep) == .none { box.placed[key] = f }
            }
            switch GroupDrift(placed: box.placed.filter { box.group.contains($0.key) }, now: now, tolerance: Self.largestStep) {
            case .none: continue
            case .together(let dx, let dy):
                log("the group was moved by something else")
                box.group.rect = box.group.rect.offsetBy(dx: dx, dy: dy)
                box.placed = box.placed.mapValues { $0.offsetBy(dx: dx, dy: dy) }
                adopt(box)
                refreshVisibility()
            case .apart(let keys):
                log("moved by something else: \(keys.count) of \(box.group.keys.count) leave")
                perform { [self] in
                    for key in keys where boxes.contains(where: { $0 === box }) { oldSizes[key] = nil; await detach(key, from: box) }
                }
                return // One at a time. What is left is looked at when it has moved.
            }
        }
    }

    func wait(until time: ContinuousClock.Instant) async { try? await Task.sleep(until: time, clock: .continuous) }
    func log(_ message: @autoclosure () -> String) { Log.note(message()) }
}
