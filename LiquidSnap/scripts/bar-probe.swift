// Finds out how macOS 26 and 27 keep the switch for each menu bar app, and which public call turns
// one off. Only for the test Macs.
//   bar-probe app          a menu bar app with the letters QQ
//   bar-probe study <dir>  tries each way on it
//   bar-probe grant <log>  as an app of its own: what it may read before and after choosing the folder
//   bar-probe press        presses Return, for the open panel
import AppKit

let file = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Group Containers/group.com.apple.controlcenter/Library/Preferences/group.com.apple.controlcenter.plist")
let key = "trackedApplications", probe = "com.example.barprobe"

if CommandLine.arguments.contains("app") {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    item.button?.title = "QQ"
    let menu = NSMenu(); menu.addItem(withTitle: "Probe menu", action: nil, keyEquivalent: ""); item.menu = menu
    withExtendedLifetime(item) { app.run() }
}

if CommandLine.arguments.contains("press") {
    for down in [true, false] { CGEvent(keyboardEventSource: nil, virtualKey: 36, keyDown: down)?.post(tap: .cghidEventTap); Thread.sleep(forTimeInterval: 0.05) }
    exit(0)
}

let out = URL(fileURLWithPath: CommandLine.arguments.last ?? ".")
func say(_ s: String) { print(s); fflush(stdout) }
func wait(_ s: Double) { Thread.sleep(forTimeInterval: s) }
func shot(_ name: String) {
    let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
    p.arguments = ["-x", "-R", "0,0,1920,40", out.appendingPathComponent(name + ".png").path]
    try? p.run(); for _ in 0..<50 where p.isRunning { wait(0.1) }
}
func outer() -> [String: Any]? { (try? Data(contentsOf: file)).flatMap { try? PropertyListSerialization.propertyList(from: $0, format: nil) as? [String: Any] } }
func list(_ data: Data?) -> [Any]? { data.flatMap { try? PropertyListSerialization.propertyList(from: $0, format: nil) as? [Any] } }
func bundle(_ k: Any) -> String? { ((k as? [String: Any])?["bundle"] as? [String: Any])?["_0"] as? String }
func allowed(_ all: [Any]?) -> String {
    guard let all else { return "no list" }
    for i in stride(from: 0, to: all.count - 1, by: 2) where bundle(all[i]) == probe { return "\((all[i + 1] as? [String: Any])?["isAllowed"] ?? "no flag")" }
    return "not listed"
}
func changed(_ data: Data, to on: Bool) -> Data? {
    guard var all = list(data) else { return nil }
    for i in stride(from: 0, to: all.count - 1, by: 2) where bundle(all[i]) == probe {
        guard var v = all[i + 1] as? [String: Any] else { continue }
        v["isAllowed"] = on; all[i + 1] = v
    }
    return try? PropertyListSerialization.data(fromPropertyList: all, format: .binary, options: 0)
}
/// Where the probe's icon is, by its own account and by the window list.
func place() -> String {
    guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: probe).first else { return "not running" }
    let e = AXUIElementCreateApplication(app.processIdentifier)
    var bar: CFTypeRef?, kids: CFTypeRef?, at: CFTypeRef?
    AXUIElementCopyAttributeValue(e, "AXExtrasMenuBar" as CFString, &bar)
    var ax = "no element"
    if let bar { AXUIElementCopyAttributeValue(bar as! AXUIElement, kAXChildrenAttribute as CFString, &kids)
        if let first = (kids as? [AXUIElement])?.first { AXUIElementCopyAttributeValue(first, "AXFrame" as CFString, &at); var r = CGRect.zero; if let at { AXValueGetValue(at as! AXValue, .cgRect, &r) }; ax = "\(r)" } }
    let windows = (CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []).filter { ($0[kCGWindowLayer as String] as? Int ?? 0) == 25 }
        .map { w in "\(w[kCGWindowOwnerName as String] ?? "?"):\((w[kCGWindowBounds as String] as? [String: Any])?["X"] ?? 0)+\((w[kCGWindowBounds as String] as? [String: Any])?["Width"] ?? 0)" }
    return "element \(ax), windows at bar level \(windows)"
}
let path = file.deletingPathExtension().path as CFString
let ways: [(String, () -> Data?, (Data) -> Void)] = [
    ("preferences by path", { CFPreferencesCopyValue(key as CFString, path, kCFPreferencesCurrentUser, kCFPreferencesAnyHost) as? Data },
     { CFPreferencesSetValue(key as CFString, $0 as CFData, path, kCFPreferencesCurrentUser, kCFPreferencesAnyHost); say("  synchronize \(CFPreferencesSynchronize(path, kCFPreferencesCurrentUser, kCFPreferencesAnyHost))") }),
    ("defaults suite", { UserDefaults(suiteName: "group.com.apple.controlcenter")?.data(forKey: key) }, { UserDefaults(suiteName: "group.com.apple.controlcenter")?.set($0, forKey: key) }),
    ("the file itself", { outer()?[key] as? Data }, { data in
        guard var o = outer() else { return }
        o[key] = data
        do { try PropertyListSerialization.data(fromPropertyList: o, format: .binary, options: 0).write(to: file) } catch { say("  write failed \(error)") }
    }),
]
if CommandLine.arguments.contains("grant") {
    freopen(out.path, "a", stdout)
    let app = NSApplication.shared
    app.setActivationPolicy(.regular)
    /// On another thread: macOS may hold a read while it asks the person.
    func look(_ when: String) {
        let done = DispatchSemaphore(value: 0), started = Date()
        var line = "still waiting"
        DispatchQueue.global().async {
            let direct: String
            do { direct = "\(try Data(contentsOf: file).count) bytes" } catch { direct = "\((error as NSError).domain) \((error as NSError).code)" }
            let data = CFPreferencesCopyValue(key as CFString, path, kCFPreferencesCurrentUser, kCFPreferencesAnyHost) as? Data
            var wrote = "nothing to write"
            if let data, let off = changed(data, to: false) {
                CFPreferencesSetValue(key as CFString, off as CFData, path, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
                let ok = CFPreferencesSynchronize(path, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
                Thread.sleep(forTimeInterval: 2)
                let after = CFPreferencesCopyValue(key as CFString, path, kCFPreferencesCurrentUser, kCFPreferencesAnyHost) as? Data
                wrote = "synchronize \(ok), then reads \(allowed(list(after)))"
                CFPreferencesSetValue(key as CFString, data as CFData, path, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
                CFPreferencesSynchronize(path, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
            }
            line = "file \(direct); preferences \(data?.count ?? -1) bytes, \(wrote)"
            done.signal()
        }
        let ended = done.wait(timeout: .now() + 12) == .success
        say("\(when): \(ended ? line : "still waiting after 12 s") (\(String(format: "%.1f", Date().timeIntervalSince(started))) s)")
    }
    DispatchQueue.main.async {
        let again = CommandLine.arguments.contains("again")
        look(again ? "opened again" : "before")
        if !again {
            app.activate(ignoringOtherApps: true)
            let panel = NSOpenPanel()
            panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.prompt = "Allow"
            panel.directoryURL = file.deletingLastPathComponent()
            let answer = panel.runModal()
            say("panel: \(answer == .OK ? "chose \(panel.url?.lastPathComponent ?? "?")" : "cancelled")")
            look("after")
        }
        exit(0)
    }
    app.run()
}
say("macOS \(ProcessInfo.processInfo.operatingSystemVersionString)")
say("trusted \(AXIsProcessTrusted()), file there \(FileManager.default.fileExists(atPath: file.path)), readable \((try? Data(contentsOf: file))?.count ?? -1)")
say("keys \(outer().map { Array($0.keys) } ?? [])")
if let all = list(outer()?[key] as? Data) { say("entries \(all.count)"); for x in all { say("  \(x)".replacingOccurrences(of: "\n", with: " ")) } }
say("at first: \(place())"); shot("0-at-first")
for (n, way) in ways.enumerated() {
    say("== \(way.0)")
    guard let now = way.1() else { say("  can't read it"); continue }
    say("  reads \(now.count) bytes, allowed \(allowed(list(now)))")
    guard let off = changed(now, to: false), let on = changed(now, to: true) else { say("  not a list"); continue }
    way.2(off); wait(4)
    say("  off: reads \(allowed(list(way.1()))), file says \(allowed(list(outer()?[key] as? Data))); \(place())"); shot("\(n + 1)-off")
    way.2(on); wait(4)
    say("  on: reads \(allowed(list(way.1()))), file says \(allowed(list(outer()?[key] as? Data))); \(place())"); shot("\(n + 1)-on")
}

// What is left of an icon that is switched off.
func windowsAtTop() -> [String] {
    (CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []).filter { ((($0[kCGWindowBounds as String] as? [String: Any])?["Y"] as? CGFloat) ?? 99) < 5 }
        .map { w in let b = w[kCGWindowBounds as String] as? [String: Any] ?? [:]
            return "\(w[kCGWindowOwnerName as String] ?? "?")/\(w[kCGWindowName as String] ?? "-") level \(w[kCGWindowLayer as String] ?? 0) x \(b["X"] ?? 0) w \(b["Width"] ?? 0) h \(b["Height"] ?? 0)" }
}
func press() -> String {
    guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: probe).first else { return "not running" }
    var bar: CFTypeRef?, kids: CFTypeRef?
    AXUIElementCopyAttributeValue(AXUIElementCreateApplication(app.processIdentifier), "AXExtrasMenuBar" as CFString, &bar)
    guard let bar else { return "no bar" }
    AXUIElementCopyAttributeValue(bar as! AXUIElement, kAXChildrenAttribute as CFString, &kids)
    guard let first = (kids as? [AXUIElement])?.first else { return "no icon" }
    AXUIElementSetMessagingTimeout(first, 2)
    return "\(AXUIElementPerformAction(first, kAXPressAction as CFString).rawValue)"
}
func escape() { for d in [true, false] { CGEvent(keyboardEventSource: nil, virtualKey: 53, keyDown: d)?.post(tap: .cghidEventTap) }; wait(1) }
func fullShot(_ name: String) {
    let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture"); p.arguments = ["-x", out.appendingPathComponent(name + ".png").path]
    try? p.run(); for _ in 0..<50 where p.isRunning { wait(0.1) }
}
say("== menus and windows")
say("  entries now:"); for x in list(ways[0].1()) ?? [] { say("  \(x)".replacingOccurrences(of: "\n", with: " ")) }
for w in windowsAtTop() { say("  on:  \(w)") }
say("  press while on \(press())"); wait(1); fullShot("menu-on"); escape()
if let now = ways[0].1(), let off = changed(now, to: false), let on = changed(now, to: true) {
    ways[0].2(off); wait(3)
    for w in windowsAtTop() { say("  off: \(w)") }
    say("  press while off \(press())"); wait(1); fullShot("menu-off"); escape()
    ways[0].2(on); wait(2)
}
