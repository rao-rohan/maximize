import AppKit
import CoreGraphics
import SnapCore

/// The window server's own view of ordinary windows, front to back. Reading it doesn't involve
/// the apps, so it is fast enough for every frame of a drag and can't be blocked by a hung app.
struct ListedWindow {
    let key: WindowKey
    let pid: pid_t
    let appName: String
    let frame: CGRect

    static func current() -> [ListedWindow] {
        let me = ProcessInfo.processInfo.processIdentifier
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return list.compactMap { info in
            guard info[kCGWindowLayer as String] as? Int == 0,
                  (info[kCGWindowAlpha as String] as? Double ?? 1) > 0,
                  let key = info[kCGWindowNumber as String] as? UInt32,
                  let pid = info[kCGWindowOwnerPID as String] as? Int32, pid != me,
                  let bounds = info[kCGWindowBounds as String] as? [String: Any],
                  let frame = CGRect(dictionaryRepresentation: bounds as CFDictionary) else { return nil }
            return ListedWindow(key: key, pid: pid, appName: info[kCGWindowOwnerName as String] as? String ?? "", frame: frame)
        }
    }
}

enum DockIcons {
    /// Frame of an app's Dock icon in global points. The Dock lists its items through the
    /// public Accessibility API. Blocks on the Dock, so call it on an AX queue.
    static func frame(appName: String, dock pid: pid_t) -> CGRect? {
        let dock = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(dock, AXWindow.messagingTimeout)
        guard let lists = try? AXWindow.copy(dock, kAXChildrenAttribute) as? [AXUIElement] else { return nil }
        for list in lists {
            guard let items = try? AXWindow.copy(list, kAXChildrenAttribute) as? [AXUIElement] else { continue }
            for item in items where (try? AXWindow.copy(item, kAXTitleAttribute)) as? String == appName {
                return try? AXWindow.frame(of: item)
            }
        }
        return nil
    }

    static var pid: pid_t? {
        NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first?.processIdentifier
    }
}
