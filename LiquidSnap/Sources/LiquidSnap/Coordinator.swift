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
        var frameID: UUID?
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
        /// Whether a quick pull freed the window from its group. Nil until that is clear.
        var freed: Bool?
        var pull = PullDetector()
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
    var preferences = Preferences() { didSet { pill.look = preferences.look; refreshVisibility() } }
    let frames = FrameStore()
    /// The Dock icon under the pointer, if any.
    var dockApp: () -> DockApp? = { nil }
    var isEnabled = true { didSet { if !isEnabled { drag = nil }; updateDividers() } }

    private var stages: [CGDirectDisplayID: Stage] = [:]
    private var boxes: [Box] = []
    private var windows: [WindowKey: AXWindow] = [:]
    private var radii: [WindowKey: CGFloat] = [:] // Measured from captures.
    private var drag: Drag?
    private var dividerDrag: (box: Box, start: SnapGroup)?
    private var followed: Box? // Its other windows are following a drag.
    private var oldSizes: [WindowKey: CGSize] = [:]
    private let pill = GroupPill()
    private var pillDwell = Dwell<WindowKey>(delay: 0.3, grace: 0.35)
    private var pillTimer: Task<Void, Never>?
    private var pillBox: Box?
    private var singleButtons: [WindowKey: CGRect] = [:]
    private var lastButtonCheck = 0.0
    private var dividers: [DividerPanel] = []
    private var collapse: Collapse?
    private var undoSteps: [UndoStep] = []
    private var busy = false
    private let events = WindowEvents()
    private let clicks = ClickTap()
    private var monitors: [Any] = []
    private var pendingFrames: [WindowKey: (frame: CGRect, sizeToo: Bool)] = [:]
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

    private static func ease(_ value: Double, _ goal: Double, _ dt: Double, _ time: Double) -> Double {
        let next = goal + (value - goal) * exp(-dt / time)
        return abs(next - goal) < 0.004 ? goal : next
    }

    // MARK: Dragging

    /// The window picked up while something was still moving. Its drag counts from when that ends.
    private var missed: WindowKey?

    private func mouse(_ type: NSEvent.EventType, option: Bool) {
        guard isEnabled else { drag = nil; missed = nil; return }
        let point = space.flip(CGRect(origin: NSEvent.mouseLocation, size: .zero)).origin
        if busy {
            drag = nil
            if type == .leftMouseDown { missed = ListedWindow.current().first { $0.frame.contains(point) }?.key }
            if type == .leftMouseUp { missed = nil }
            return
        }
        if type == .leftMouseDragged, drag == nil, let key = missed, box(with: key) == nil {
            drag = ListedWindow.current().first { $0.key == key }.map { Drag($0, stages: stages, option: option, tuning: tuning) }
        }
        missed = nil
        switch type {
        case .leftMouseDown:
            drag = ListedWindow.current().first { $0.frame.contains(point) }
                .map { Drag($0, stages: stages, option: option, tuning: tuning) }
        case .leftMouseDragged:
            drag?.option = option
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
            for wait in [60, 140, 300, 600] {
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
            let start = drag.window.frame
            if abs(now.frame.width - start.width) > 1 || abs(now.frame.height - start.height) > 1 { drag.mode = .resizing }
            else if hypot(now.frame.minX - start.minX, now.frame.minY - start.minY) > 3 { drag.mode = .moving }
        }
        guard drag.mode != .undecided else { return }
        let own = box(with: now.key)
        if own != nil { clearDividers(); closePill() }
        guard drag.mode == .moving, let stage = stage(for: now.frame) else { own?.isVisible = false; return }
        drag.stage = stage
        if let own { leadGroup(own, drag, now.frame, stage); return }

        var targets: [WindowKey: CGRect] = [:]
        if !drag.option {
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
            drag.freed = drag.option ? true : drag.pull.update(distance: hypot(d.x, d.y), at: ProcessInfo.processInfo.systemUptime)
        }
        guard let freed = drag.freed else { return }
        if freed { box.isVisible = false; followed = nil; stage.wake(); return }
        followed = box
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
                else if drag.option || drag.freed == true { await free(drag.window.key, from: own) }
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
        updateClicks()
        Task { @MainActor in
            await work()
            busy = false
            refreshVisibility()
        }
    }

    /// Runs now, or once the animation under way is over, for what mustn't get lost.
    private func whenFree(_ work: @escaping @MainActor () -> Void) {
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
        // Before the animation ends, or a click on the glass meanwhile lands on what is behind it.
        if !box.isCollapsed { updateDividers(including: box) }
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
        guard let old = box.group.frames[key], let stage = stage(for: frame) else { return }
        remember(UndoStep(frames: box.actual, box: box, previous: box.group))
        box.group.rect = box.group.rect.offsetBy(dx: frame.minX - old.minX, dy: frame.minY - old.minY)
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
        guard let stage = stages[box.displayID] else { return }
        await arrange(box, stage: stage, shots: await capture(rest.keys, region: stage.displayFrame, stage: stage))
    }

    private func remember(_ step: UndoStep) { undoSteps = undoSteps.suffix(19) + [step] }

    func undo() { whenFree { [weak self] in self?.undoNow() } }
    private func undoNow() {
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
            whenFree { [self] in if box.group.contains(key) { perform { [self] in await detach(key, from: box) } } }
        case .minimized: refreshSoon()
        case .restored:
            guard box.isCollapsed, !busy else { return }
            perform { [self] in await setMinimized(false, box); box.isCollapsed = false; forgetSingle(box) }
        }
    }

    // MARK: Visibility and dividers

    private func refreshSoon() {
        Task { @MainActor [weak self] in
            // Window order can take a moment to change after a click, and longer after minimizing.
            for delay in [80, 300, 900] {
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
            let visible = found == keys.count && keys.count > 1 && !covered && !box.isCollapsed
            if visible != box.isVisible { log(visible ? "glass shown" : "glass hidden, \(found) of \(keys.count) windows there, covered \(covered)") }
            box.isVisible = visible
        }
        updateClicks()
        updateDividers()
        updatePersistentPill()
        wakeAll()
    }

    private func wakeAll() { stages.values.forEach { $0.wake() } }
    private func clearDividers() { dividers.forEach { $0.orderOut(nil) }; dividers = []; dividersFor = [] }

    /// What the strips over the glass were made for. Replacing one that is being clicked would close
    /// its menu, or lose half of a double-click.
    private struct DividerPlace: Equatable { let box: ObjectIdentifier; let display: CGDirectDisplayID; let frames: [WindowKey: CGRect] }
    private var dividersFor: [DividerPlace] = []

    private func updateDividers(including arranged: Box? = nil) {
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
    private func moveLive(_ key: WindowKey, to frame: CGRect, sizeToo: Bool = true) {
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

    private func trackActualFrames(_ box: Box) {
        for w in ListedWindow.current() where box.group.contains(w.key) { box.actual[w.key] = w.frame }
    }

    // MARK: Collapsing into the Dock

    private func updateClicks() {
        clicks.isEnabled = isEnabled && ((busy && !boxes.isEmpty) || boxes.contains { $0.isVisible } || overSingleButton || (dockApp() != nil && boxes.contains { $0.isCollapsed }))
    }
    private var overSingleButton = false

    private func interceptMinimize(_ point: CGPoint) -> Bool {
        guard isEnabled, let top = ListedWindow.current().first(where: { $0.frame.contains(point) }) else { return false }
        func hit(_ button: CGRect?) -> Bool { button?.offsetBy(dx: top.frame.minX, dy: top.frame.minY).contains(point) ?? false }
        if let box = box(with: top.key) {
            guard box.isVisible || busy, hit(box.minimizeButtons[top.key] ?? singleButtons[top.key]) else { return false }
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
    private func interceptDock(_ point: CGPoint) -> Bool {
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

    // MARK: Names, layouts and saved frames

    private func restOnGlass(_ p: CGPoint) {
        guard preferences.frameName != .never || pill.isOpen else { return }
        let on = boxes.first { b in
            b.isVisible && (DividerPanel.outline(of: b.group.rect).map(\.1) + b.group.dividers.values).contains { $0.contains(p) }
        }
        guard on != nil || pill.isOpen || pillDwell.deadline != nil else { return }
        let inside = pill.isOpen && pill.region.contains(p)
        switch pillDwell.update(on: on?.group.keys.first, inside: inside, at: ProcessInfo.processInfo.systemUptime) {
        case .open: if let on, !(pill.isPersistent && pillBox === on) { showPill(on, at: p) }
        case .close: if !pill.isPersistent { closePill(); updatePersistentPill() }
        case nil: if pill.isPersistent, pill.showsLayouts, !inside, on == nil { closePill(); updatePersistentPill() }
        }
        pillTimer?.cancel()
        guard let deadline = pillDwell.deadline else { return }
        pillTimer = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(max(0.005, deadline - ProcessInfo.processInfo.systemUptime)))
            if !Task.isCancelled { self?.restOnGlass(Pointer.location) }
        }
    }

    /// Someone chose in the menu when the name shows.
    var onNameDisplay: (NameDisplay) -> Void = { _ in }

    private func closePill() { pill.close(); pill.isPersistent = false; pillBox = nil; pillDwell.reset(); pillTimer?.cancel() }

    private func updatePersistentPill() {
        if let pillBox, !pillBox.isVisible { closePill() }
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

    private func relayout(_ box: Box, _ layout: SnapGroup.Layout) {
        closePill()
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

    private func part(_ box: Box) { whenFree { [weak self] in self?.partNow(box) } }
    private func partNow(_ box: Box) {
        guard boxes.contains(where: { $0 === box }) else { return }
        log("parted")
        remember(UndoStep(frames: box.actual, box: box, previous: box.group))
        closePill()
        boxes.removeAll { $0 === box }
        box.group.keys.forEach { oldSizes[$0] = nil }
        refreshVisibility()
    }

    private func menu(for box: Box) -> NSMenu {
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

    // MARK: Collapsing and restoring

    /// A window that melted alone isn't a group once it is back.
    private func forgetSingle(_ box: Box) { if box.group.keys.count == 1 { boxes.removeAll { $0 === box } } }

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

    private func log(_ message: @autoclosure () -> String) { Log.note(message()) }
}
