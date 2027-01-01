import AppKit
import CoreLocation
import EventKit
import ServiceManagement
import SnapCore
import SwiftUI

/// What the settings window shows and changes.
@MainActor @Observable
final class SettingsModel {
    var preferences: Preferences { didSet { if preferences != oldValue { onChange(preferences) } } }
    var frames: [SavedFrame] = []
    var recording = false
    var shortcutTaken = false
    var atLogin = SMAppService.mainApp.status == .enabled
    var page = Page.general
    @ObservationIgnored var onChange: (Preferences) -> Void = { _ in }
    @ObservationIgnored var store: FrameStore?
    @ObservationIgnored var openFrame: (SavedFrame) -> Void = { _ in }
    @ObservationIgnored var bringIn: () -> Int = { 0 }
    @ObservationIgnored var retakeIcons: () -> Void = {}
    /// Opens macOS's folder of menu bar switches, to be allowed.
    @ObservationIgnored var allowSwitches: () -> Void = {}
    @ObservationIgnored var needsSwitches: () -> Bool = { false }
    @ObservationIgnored var putAllAway: () -> Void = {}
    @ObservationIgnored var showGuide: () -> Void = {}

    init(_ preferences: Preferences) { self.preferences = preferences }

    enum Page: String, CaseIterable, Identifiable {
        case general, look, finder, menuBar, dock, edge, windows, privacy, all
        var id: String { rawValue }
        var title: LocalizedStringKey {
            switch self {
            case .general: "General"
            case .look: "Look"
            case .finder: "Finder"
            case .menuBar: "Menu Bar"
            case .dock: "Dock"
            case .edge: "Edge"
            case .windows: "Windows"
            case .privacy: "Privacy"
            case .all: "Everything"
            }
        }
        var symbol: String {
            switch self {
            case .general: "gearshape"
            case .look: "drop"
            case .finder: "folder"
            case .menuBar: "menubar.rectangle"
            case .dock: "dock.rectangle"
            case .edge: "sidebar.left"
            case .windows: "macwindow.on.rectangle"
            case .privacy: "hand.raised"
            case .all: "list.bullet"
            }
        }
    }

    func setLogin(_ on: Bool) {
        // Fails for a copy that was never installed, so show what is really true afterwards.
        do { if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() } } catch { NSSound.beep() }
        atLogin = SMAppService.mainApp.status == .enabled
    }
    func refresh() { frames = store?.frames ?? []; atLogin = SMAppService.mainApp.status == .enabled }
}

private let delays: [(LocalizedStringKey, Double)] = [("A moment", 0.25), ("Half a second", 0.5), ("One second", 1)]

/// Picks one of three waits. A value from elsewhere counts as the nearest.
private struct DelayPicker: View {
    let title: LocalizedStringKey
    @Binding var value: Double
    init(_ title: LocalizedStringKey, _ value: Binding<Double>) { self.title = title; _value = value }
    var body: some View {
        Picker(title, selection: Binding(get: { delays.min { abs($0.1 - value) < abs($1.1 - value) }?.1 ?? 0.25 }, set: { value = $0 })) {
            ForEach(delays, id: \.1) { Text($0.0).tag($0.1) }
        }
    }
}

struct SettingsView: View {
    @Bindable var model: SettingsModel
    @State private var search = ""

    var body: some View {
        NavigationSplitView {
            List(SettingsModel.Page.allCases, selection: Binding(get: { model.page }, set: { model.page = $0 ?? .general })) { page in
                Label(page.title, systemImage: page.symbol).tag(page)
            }
            .navigationSplitViewColumnWidth(170)
        } detail: {
            Form { content }
                .formStyle(.grouped)
                .navigationTitle(model.page.title)
        }
        .frame(minWidth: 700, minHeight: 500)
        .onAppear { model.refresh() }
    }

    @ViewBuilder private var content: some View {
        switch model.page {
        case .general: general
        case .look: look
        case .finder: finder
        case .menuBar: menuBar
        case .dock: dock
        case .edge: edge
        case .windows: windows
        case .privacy: privacy
        case .all: all
        }
    }

    // MARK: Pages

    @ViewBuilder private var general: some View {
        Section {
            LookTile(look: model.preferences.look.usable).id(model.preferences.look)
                .frame(height: 96).clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .accessibilityHidden(true)
        }
        Section {
            Picker("Shortcut", selection: Binding(get: { model.preferences.shortcut }, set: { model.shortcutTaken = false; model.preferences.shortcut = $0 })) {
                Text("Double-tap ⌥ Option").tag(Shortcut.doubleTap(.option))
                Text("Double-tap ⌃ Control").tag(Shortcut.doubleTap(.control))
                Text("Double-tap ⌘ Command").tag(Shortcut.doubleTap(.command))
                if case .keys(_, _, let label) = model.preferences.shortcut { Text(verbatim: label).tag(model.preferences.shortcut) }
            }
            LabeledContent("Your own keys") {
                Button(model.recording ? "Press the keys…" : "Record Shortcut…") { model.recording.toggle() }
            }
            .background { if model.recording { KeyRecorder(model: model).frame(width: 0, height: 0) } }
            if model.shortcutTaken { Label("macOS or another app already uses those keys", systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
        } footer: {
            Text("Point at something first. On a file it shows what can be done to it, on a folder what is inside, on an app in the Dock its windows, and at the edge what has landed there.")
        }
        Section {
            Toggle("Open LiquidSnap at login", isOn: Binding(get: { model.atLogin }, set: { model.setLogin($0) }))
            Picker("Language", selection: Binding(get: { Languages.chosen }, set: { Languages.chosen = $0 })) {
                Text("Same as this Mac").tag("")
                ForEach(Languages.all, id: \.0) { Text(verbatim: $0.1).tag($0.0) }
            }
            if Languages.changed { Text("The new language shows when LiquidSnap opens next.").foregroundStyle(.secondary) }
            Button("Show the Welcome Guide") { model.showGuide() }
        }
    }

    @ViewBuilder private var look: some View {
        Section {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 140))], spacing: 14) {
                ForEach(Look.available, id: \.self) { look in
                    Button { model.preferences.look = look } label: {
                        VStack(spacing: 6) {
                            LookTile(look: look).frame(height: 84)
                                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                .overlay { RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(model.preferences.look.usable == look ? Color.accentColor : .clear, lineWidth: 3) }
                            Text(verbatim: look.name).font(.callout)
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(model.preferences.look.usable == look ? .isSelected : [])
                }
            }
        }
    }

    @ViewBuilder private var finder: some View {
        Section {
            Toggle("Drop into any folder", isOn: $model.preferences.dropIntoFolders)
            Group {
                Toggle("Remember where things go", isOn: $model.preferences.rememberPlaces)
                Toggle("Folders with this kind of file first", isOn: $model.preferences.sameKindFirst)
                DelayPicker("Open after resting on a folder for", $model.preferences.folderDelay)
                Toggle("New folders while dragging", isOn: $model.preferences.newFolders)
                Toggle("Take files out with the shortcut", isOn: $model.preferences.takeFilesOut)
            }.disabled(!model.preferences.dropIntoFolders)
        } footer: { Text("Hold a file over a folder and steer through its columns.") }
        Section {
            Toggle("Edit files where they are", isOn: $model.preferences.editFiles)
            LabeledContent("Your signature") {
                Button("Remove") { Signature.saved = nil; model.refresh() }.disabled(Signature.saved == nil)
            }
        } footer: { Text("Point at a file and use the shortcut. Your own file is never written over.") }
    }

    private static let zones = ["Europe/London", "America/New_York", "America/Los_Angeles", "Europe/Berlin", "Asia/Dubai", "Asia/Tokyo"]
    private static func city(_ id: String) -> String { id == "America/Los_Angeles" ? "San Francisco" : id.split(separator: "/").last.map { $0.replacingOccurrences(of: "_", with: " ") } ?? id }

    @ViewBuilder private var menuBar: some View {
        Section {
            Toggle("Show when I rest on an icon", isOn: $model.preferences.barOnRest)
            Picker("Second time zone", selection: $model.preferences.secondZone) {
                Text("None").tag(String?.none)
                ForEach(Self.zones, id: \.self) { Text(verbatim: Self.city($0)).tag(String?.some($0)) }
            }
        } footer: { Text("Battery, clock, sound, Wi-Fi and Now Playing each have a line.") }
        Section {
            Toggle("Menu bar apps under one arrow", isOn: $model.preferences.barApps)
            if model.preferences.barApps, model.needsSwitches() {
                LabeledContent("Your icons are still in the menu bar") { Button("Allow…") { model.allowSwitches(); model.refresh() } }
            }
            Picker("Also from the edge of the screen", selection: $model.preferences.barEdge) {
                Text("Off").tag("off")
                ForEach(["left", "right"].filter { $0 != DockIcons.edge.rawValue }, id: \.self) { Text($0 == "left" ? "Left" : "Right").tag($0) }
            }
            LabeledContent("All at once") {
                HStack {
                    Button("Put Away") { model.putAllAway() }
                    Button("Bring Back") { model.preferences.barApps = false }.disabled(!model.preferences.barApps)
                }
            }
            Picker("Icons", selection: $model.preferences.barIconsOwn) {
                Text("The app’s own").tag(true)
                Text("As in the menu bar").tag(false)
            }
            Toggle("Show names", isOn: $model.preferences.barNames)
            Button("Take New Pictures of the Icons") { model.retakeIcons() }.disabled(model.preferences.barIconsOwn)
        }
    }

    @ViewBuilder private var dock: some View {
        Section {
            Toggle("Show windows when I rest on an app", isOn: $model.preferences.dockOnRest)
            DelayPicker("Open after resting for", $model.preferences.dockDelay)
            Toggle("Minimized windows too", isOn: $model.preferences.dockMinimized)
        }
        Section {
            Toggle("Drop a file into any window", isOn: $model.preferences.dropIntoWindows)
            Toggle("Put the window back afterwards", isOn: $model.preferences.putWindowBack).disabled(!model.preferences.dropIntoWindows)
        } footer: { Text("Take a file to an app in the Dock, steer into one of its windows, and let go there.") }
    }

    @ViewBuilder private var edge: some View {
        Section {
            Toggle("Screenshots and recordings", isOn: $model.preferences.catchScreenshots)
            Toggle("Skip the system’s own thumbnail", isOn: $model.preferences.skipThumbnail).disabled(!model.preferences.catchScreenshots)
            Toggle("AirDrops", isOn: $model.preferences.catchAirDrops)
            LabeledContent("Another screenshot app") {
                HStack {
                    if let path = model.preferences.extraShelfFolder {
                        Text(verbatim: FileManager.default.displayName(atPath: path)).foregroundStyle(.secondary)
                        Button("Remove") { model.preferences.extraShelfFolder = nil }
                    }
                    Button("Choose…") { chooseFolder() }
                }
            }
            LabeledContent("Where they are") {
                Button("Show in Finder") {
                    try? FileManager.default.createDirectory(at: EdgeShelf.folder, withIntermediateDirectories: true)
                    NSWorkspace.shared.open(EdgeShelf.folder)
                }
            }
            Button("Bring In Screenshots from the Desktop") {
                let n = model.bringIn()
                Note.show(n == 0 ? String(localized: "There were none on the desktop") : String(localized: "Brought in \(n)"), look: model.preferences.look, seconds: 3)
            }
        }
        Section {
            Picker("Side of the screen", selection: $model.preferences.edgeIsLeft) {
                if DockIcons.edge != .left { Text("Left").tag(true) }
                if DockIcons.edge != .right { Text("Right").tag(false) }
            }
            DelayPicker("Rest before it opens", $model.preferences.edgeDelay)
            Toggle("Peek when something lands", isOn: $model.preferences.peek)
            Toggle("Saved frames at the top", isOn: $model.preferences.framesAtEdge)
            Picker("Move to the Trash after", selection: $model.preferences.trashAfterDays) {
                Text("Never").tag(0)
                ForEach([7, 30, 90], id: \.self) { Text("\($0) days").tag($0) }
            }
        } footer: { Text("Files are kept in Pictures, in the LiquidSnap folder. What you mark to keep is never thrown away.") }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true; panel.canChooseFiles = false
        if panel.runModal() == .OK { model.preferences.extraShelfFolder = panel.url?.path }
    }

    @ViewBuilder private var windows: some View {
        Section {
            Toggle("Join windows", isOn: $model.preferences.joinWindows)
            Picker("Join up to", selection: $model.preferences.joinLimit) {
                Text("Automatic").tag(0)
                ForEach([2, 3, 4, 6, 8], id: \.self) { Text(verbatim: "\($0)").tag($0) }
            }.disabled(!model.preferences.joinWindows)
            LabeledContent("Layouts") {
                Text(verbatim: [String(localized: "Columns"), String(localized: "Grid"), String(localized: "Main + stack"), String(localized: "Bento")].joined(separator: ", "))
            }
            Toggle("Melt into the Dock", isOn: $model.preferences.melt)
            Picker("Show a frame’s name", selection: $model.preferences.frameName) {
                Text("When I point at the glass").tag(NameDisplay.hover)
                Text("Always").tag(NameDisplay.always)
                Text("Never").tag(NameDisplay.never)
            }
        } footer: {
            VStack(alignment: .leading) {
                Text("Drag a window close to another until the glass between them connects, then let go.")
                Text("Hold Command and drag one away to take it out.")
            }
        }
        Section("Saved frames") {
            if model.frames.isEmpty { Text("Right-click the glass around joined windows to save them.").foregroundStyle(.secondary) }
            ForEach(model.frames, id: \.id) { frame in
                HStack {
                    TextField("Name", text: Binding(get: { frame.name }, set: { model.store?.rename(frame.id, to: $0); model.refresh() })).labelsHidden()
                    Button("Open") { model.openFrame(frame) }
                    Button("Delete", role: .destructive) { model.store?.delete(frame.id); model.refresh() }
                }
            }
        }
    }

    @ViewBuilder private var privacy: some View {
        // Permissions change in System Settings, so ask again every second while this shows.
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            VStack(alignment: .leading, spacing: 14) {
                permission(Permission.name, "Needed. Sees what is under your pointer and moves windows.", AXIsProcessTrusted(), "Privacy_Accessibility")
                permission("Screen Recording", "Pictures of your windows while they move, and in the Dock’s drops. Nothing is recorded or saved.", CGPreflightScreenCaptureAccess(), "Privacy_ScreenCapture")
                if BarApps.usesSwitches {
                    permission("Menu bar switches", "To put menu bar apps under one arrow. Turned back on when LiquidSnap quits.", !model.needsSwitches(), nil)
                }
                permission("Calendars", "Your next meeting, when you rest on the clock.", EKEventStore.authorizationStatus(for: .event) == .fullAccess, "Privacy_Calendars")
                permission("Location", "Only for the name of your Wi-Fi network.", [.authorizedAlways, .authorized].contains(CLLocationManager().authorizationStatus), "Privacy_LocationServices")
                permission("Automation", "Asks Music or Spotify for the song, and Pages, Numbers or Keynote for a PDF.", nil, "Privacy_Automation")
                permission("Files & Folders", "Puts new files next to yours.", nil, "Privacy_FilesAndFolders")
            }
        }
        Text("LiquidSnap never uses the network.").foregroundStyle(.secondary)
    }

    private func permission(_ name: LocalizedStringKey, _ why: LocalizedStringKey, _ on: Bool?, _ page: String?) -> some View {
        HStack(alignment: .top) {
            Image(systemName: on == nil ? "questionmark.circle" : on == true ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(on == true ? .green : .secondary)
                .accessibilityLabel(on == true ? "Allowed" : on == nil ? "macOS asks when it’s needed" : "Not allowed")
            VStack(alignment: .leading) { Text(name); Text(why).font(.callout).foregroundStyle(.secondary) }
            Spacer()
            if let page {
                Button("Open Settings…") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(page)") { NSWorkspace.shared.open(url) }
                }
            } else if on == false { Button("Allow…") { model.allowSwitches() } }
        }
    }

    private var switches: [(name: String, place: String, value: Binding<Bool>)] {
        let p = $model.preferences
        let finder = String(localized: "Finder"), bar = String(localized: "Menu Bar"), dock = String(localized: "Dock"), edge = String(localized: "Edge"), windows = String(localized: "Windows")
        let all: [(String, String, Binding<Bool>)] = [
            (String(localized: "Drop into any folder"), finder, p.dropIntoFolders), (String(localized: "Take files out with the shortcut"), finder, p.takeFilesOut),
            (String(localized: "Edit files where they are"), finder, p.editFiles),
            (String(localized: "Show when I rest on an icon"), bar, p.barOnRest), (String(localized: "Menu bar apps under one arrow"), bar, p.barApps)]
        return all + [
            (String(localized: "Show windows when I rest on an app"), dock, p.dockOnRest), (String(localized: "Drop a file into any window"), dock, p.dropIntoWindows),
            (String(localized: "Screenshots and recordings"), edge, p.catchScreenshots), (String(localized: "AirDrops"), edge, p.catchAirDrops), (String(localized: "Peek when something lands"), edge, p.peek),
            (String(localized: "Join windows"), windows, p.joinWindows), (String(localized: "Melt into the Dock"), windows, p.melt)]
    }

    @ViewBuilder private var all: some View {
        Section {
            TextField("Search", text: $search)
            ForEach(switches.filter { search.isEmpty || TextMatch.matches(search, $0.name + " " + $0.place) }, id: \.name) { item in
                Toggle(isOn: item.value) { Text(verbatim: item.name); Text(verbatim: item.place) }
            }
        }
    }
}

/// The real material over a small picture.
/// What System Settings calls the needed permission on this Mac.
enum Permission {
    static var name: LocalizedStringKey {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        if v.majorVersion < 27 { return "Accessibility" }
// Left in English: how Apple translates these isn't known here, and a made-up name is hard to find.
        let new = v.majorVersion == 27 && v.minorVersion < 3 ? "Device Control and Data Access" : "System & App Protection Override"
        return LocalizedStringKey(new)
    }
}

private struct LookTile: NSViewRepresentable {
    let look: Look
    func makeNSView(context: Context) -> NSView {
        let back = Backdrop()
        let glass = GlassView(look: look, radius: 14)
        back.addSubview(glass)
        return back
    }
    func updateNSView(_ view: NSView, context: Context) {}
    private final class Backdrop: NSView {
        override func layout() { super.layout(); subviews.first?.frame = bounds.insetBy(dx: bounds.width * 0.2, dy: bounds.height * 0.24) }
        override func draw(_ dirtyRect: NSRect) {
            NSGradient(colors: [.systemIndigo, .systemPink, .systemOrange])?.draw(in: bounds, angle: 35)
            NSColor.white.withAlphaComponent(0.55).setFill()
            for i in 0..<5 { NSBezierPath(ovalIn: CGRect(x: CGFloat(i) * bounds.width / 5, y: bounds.midY - 14 + CGFloat(i % 2) * 18, width: 16, height: 16)).fill() }
        }
    }
}

/// Listens for the next key combination while it is in the window.
private struct KeyRecorder: NSViewRepresentable {
    let model: SettingsModel
    func makeNSView(context: Context) -> NSView { Recorder(model) }
    func updateNSView(_ view: NSView, context: Context) {}
    static func dismantleNSView(_ view: NSView, coordinator: ()) { (view as? Recorder)?.stop() }

    private final class Recorder: NSView {
        private var monitor: Any?
        init(_ model: SettingsModel) {
            super.init(frame: .zero)
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
                let flags = event.modifierFlags, key = event.charactersIgnoringModifiers ?? "", code = event.keyCode
                MainActor.assumeIsolated {
                    if code == 53 { model.recording = false; return }
                    var modifiers: UInt32 = 0
                    for (flag, bit) in [(NSEvent.ModifierFlags.command, Shortcut.command), (.option, Shortcut.option), (.control, Shortcut.control), (.shift, Shortcut.shift)] where flags.contains(flag) { modifiers |= bit }
                    guard let new = Shortcut.recorded(code: UInt32(code), modifiers: modifiers, key: code == 49 ? "Space" : key) else { NSSound.beep(); return }
                    model.recording = false
                    model.shortcutTaken = false
                    model.preferences.shortcut = new
                }
                return nil
            }
        }
        required init?(coder: NSCoder) { nil }
        func stop() { if let monitor { NSEvent.removeMonitor(monitor) }; monitor = nil }
    }
}

enum Languages {
    static let all = [("en", "English"), ("de", "Deutsch"), ("fr", "Français"), ("pt-BR", "Português (Brasil)"), ("es", "Español"), ("it", "Italiano"), ("ja", "日本語"), ("ko", "한국어"), ("zh-Hans", "简体中文")]
    @MainActor private(set) static var changed = false
    /// Empty follows the Mac.
    @MainActor static var chosen: String {
        get {
            guard let own = UserDefaults.standard.persistentDomain(forName: Bundle.main.bundleIdentifier ?? "")?["AppleLanguages"] as? [String] else { return "" }
            return own.first ?? ""
        }
        set {
            if newValue.isEmpty { UserDefaults.standard.removeObject(forKey: "AppleLanguages") } else { UserDefaults.standard.set([newValue], forKey: "AppleLanguages") }
            changed = true
        }
    }
}

// MARK: Welcome

struct WelcomeView: View {
    @Bindable var model: SettingsModel
    let done: () -> Void
    @State private var step = 0

    var body: some View {
        VStack(spacing: 18) {
            Group {
                switch step {
                case 0: allow
                case 1: choose
                default: attempt
                }
            }
            .frame(maxHeight: .infinity)
            HStack {
                if step > 0 { Button("Back") { step -= 1 } }
                Spacer()
                Text(verbatim: "\(step + 1) / 3").foregroundStyle(.secondary).monospacedDigit()
                Spacer()
                Button(step == 2 ? "Done" : "Continue") { if step == 2 { done() } else { step += 1 } }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 520, height: 440)
    }

    private var allow: some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            VStack(alignment: .leading, spacing: 16) {
                Text("Two permissions first").font(.title2.bold())
                ask(Permission.name, "Lets LiquidSnap see what is under your pointer and move windows. Nothing works without it.", AXIsProcessTrusted()) {
                    let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
                    _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
                }
                ask("Screen Recording", "For still pictures of windows as they move. Without it they move with no picture.", CGPreflightScreenCaptureAccess()) { CGRequestScreenCaptureAccess() }
                if BarApps.usesSwitches {
                    ask("Menu bar switches", "Optional, to put menu bar apps under one arrow. Turned back on when LiquidSnap quits.", !model.needsSwitches()) { model.allowSwitches() }
                }
                Text("Everything stays on this Mac. LiquidSnap never uses the network.").foregroundStyle(.secondary)
            }
        }
    }
    private func ask(_ name: LocalizedStringKey, _ why: LocalizedStringKey, _ on: Bool, _ request: @escaping () -> Void) -> some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading) { Text(name).bold(); Text(why).fixedSize(horizontal: false, vertical: true) }
            Spacer()
            if on { Label("Allowed", systemImage: "checkmark.circle.fill").foregroundStyle(.green) } else { Button("Allow…", action: request) }
        }
    }

    private var choose: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("What should it do?").font(.title2.bold())
            Form {
                Toggle("Join windows", isOn: $model.preferences.joinWindows)
                Toggle("Show windows when I rest on an app", isOn: $model.preferences.dockOnRest)
                Toggle("Drop into any folder", isOn: $model.preferences.dropIntoFolders)
                Toggle("Edit files where they are", isOn: $model.preferences.editFiles)
                Toggle("Screenshots and recordings at the edge", isOn: $model.preferences.catchScreenshots)
                Toggle("Show when I rest on an icon", isOn: $model.preferences.barOnRest)
                Toggle("Menu bar apps under one arrow", isOn: $model.preferences.barApps)
            }.formStyle(.grouped)
        }
    }

    private var attempt: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Try it").font(.title2.bold())
            Label("Drag a window close to another until the glass between them connects, then let go.", systemImage: "macwindow.on.rectangle")
            Label("Rest on an app in the Dock to see its windows.", systemImage: "dock.rectangle")
            Label("Hold a file over a folder and steer through its columns.", systemImage: "folder")
            Label("Point at a file and double-tap Option to edit it right there.", systemImage: "wand.and.stars")
        }
    }
}
