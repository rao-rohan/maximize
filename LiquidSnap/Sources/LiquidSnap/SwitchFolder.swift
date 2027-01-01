import AppKit
import SnapCore

/// The folder in which macOS 26 and later keep the menu bar switches. The person allows it once, in
/// an open panel; the app reads and changes only the one list in it, through cfprefsd, which tells
/// the menu bar.
final class SwitchFolder: @unchecked Sendable {
    struct Turned { var changed: Set<String> = [], unlisted: Set<String> = [], refused = false }

    private static let url = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Group Containers/group.com.apple.controlcenter/Library/Preferences", isDirectory: true)
    private static let file = url.appendingPathComponent("group.com.apple.controlcenter").path as CFString
    private static let key = "trackedApplications" as CFString
    private static let saved = "barSwitchFolder"

    /// Only one change at a time: each reads the whole list and writes it back.
    private let queue = DispatchQueue(label: "menu bar switches", qos: .userInitiated)
    @MainActor private(set) var isAllowed = false

    @MainActor init() {
        guard let bookmark = UserDefaults.standard.data(forKey: Self.saved) else { return }
        var isStale = false
        guard let url = try? URL(resolvingBookmarkData: bookmark, options: .withSecurityScope, bookmarkDataIsStale: &isStale), Self.isTheOne(url) else { return }
        _ = url.startAccessingSecurityScopedResource()
        isAllowed = true
        if isStale { remember(url) }
    }

    /// Asks with the folder already open, so one click is enough.
    @MainActor func ask() -> Bool {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true; panel.canChooseFiles = false
        panel.directoryURL = Self.url
        panel.prompt = String(localized: "Allow")
        panel.message = String(localized: "macOS keeps the menu bar switches in this folder. Just click Allow.")
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return false }
        guard Self.isTheOne(url) else { NSSound.beep(); return false }
        remember(url)
        isAllowed = true
        return true
    }

    @MainActor private func remember(_ url: URL) {
        UserDefaults.standard.set(try? url.bookmarkData(options: .withSecurityScope), forKey: Self.saved)
    }
    private static func isTheOne(_ other: URL) -> Bool { other.resolvingSymlinksInPath().path == url.resolvingSymlinksInPath().path }

    func turn(_ owners: Set<String>, on: Bool) async -> Turned {
        await withCheckedContinuation { done in queue.async { done.resume(returning: Self.turn(owners, on: on)) } }
    }
    func isOff(_ owner: String) async -> Bool {
        await withCheckedContinuation { done in queue.async { done.resume(returning: Self.read()?.isOn(owner) == false) } }
    }
    /// For quitting, when there is no later.
    func turnNow(_ owners: Set<String>, on: Bool) -> Turned { queue.sync { Self.turn(owners, on: on) } }

    private static func read() -> BarSwitches? {
        CFPreferencesSynchronize(file, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        return (CFPreferencesCopyValue(key, file, kCFPreferencesCurrentUser, kCFPreferencesAnyHost) as? Data).flatMap(BarSwitches.init)
    }

    private static func turn(_ owners: Set<String>, on: Bool) -> Turned {
        var result = Turned()
        guard !owners.isEmpty else { return result }
        guard var switches = read() else { result.refused = true; return result }
        for owner in owners {
            switch switches.isOn(owner) {
            case nil: result.unlisted.insert(owner)
            case on: break
            default: switches.set(owner, on: on); result.changed.insert(owner)
            }
        }
        guard !result.changed.isEmpty, let data = switches.data else { return result }
        CFPreferencesSetValue(key, data as CFData, file, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        // What counts is what is there afterwards.
        let after = read()
        result.changed = result.changed.filter { after?.isOn($0) == on }
        result.refused = result.changed.isEmpty
        return result
    }
}
