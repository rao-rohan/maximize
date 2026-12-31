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

    /// Titled windows of an app that aren't on this desktop. Titles need Screen Recording.
    static func elsewhere(pid: pid_t) -> [(key: WindowKey, title: String, frame: CGRect)] {
        let list = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return list.compactMap { info in
            guard info[kCGWindowOwnerPID as String] as? Int32 == pid, info[kCGWindowLayer as String] as? Int == 0,
                  info[kCGWindowIsOnscreen as String] as? Bool != true,
                  let title = info[kCGWindowName as String] as? String, !title.isEmpty,
                  let key = info[kCGWindowNumber as String] as? UInt32,
                  let bounds = info[kCGWindowBounds as String] as? [String: Any],
                  let frame = CGRect(dictionaryRepresentation: bounds as CFDictionary) else { return nil }
            return (key, title, frame)
        }
    }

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

/// A running app's icon in the Dock.
struct DockApp: Equatable {
    let name: String
    let url: URL
    let frame: CGRect
    static func == (a: DockApp, b: DockApp) -> Bool { a.url == b.url } // Magnification moves the frame.
}

enum DockIcons {
    enum Edge: String { case bottom, left, right }
    static var edge: Edge {
        let value = CFPreferencesCopyAppValue("orientation" as CFString, "com.apple.dock" as CFString) as? String
        return value.flatMap(Edge.init) ?? .bottom
    }

    /// The app whose icon is at a point, asked of the Dock itself so magnification is accounted for.
    /// Blocks on the Dock, so call it on an AX queue.
    static func app(at point: CGPoint, dock pid: pid_t) -> DockApp? {
        let dock = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(dock, AXWindow.messagingTimeout)
        var found: AXUIElement?
        guard AXUIElementCopyElementAtPosition(dock, Float(point.x), Float(point.y), &found) == .success, let item = found,
              (try? AXWindow.copy(item, kAXSubroleAttribute)) as? String == kAXApplicationDockItemSubrole,
              let url = (try? AXWindow.copy(item, kAXURLAttribute)) as? URL,
              let frame = try? AXWindow.frame(of: item) else { return nil }
        return DockApp(name: (try? AXWindow.copy(item, kAXTitleAttribute)) as? String ?? "", url: url.standardizedFileURL, frame: frame)
    }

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
