import ApplicationServices
import Darwin
import SnapCore

// The app's only private symbol. Resolved at run time, so if a macOS update removes it the
// app still launches and falls back to matching by PID and frame.
private typealias GetWindow = @convention(c) (AXUIElement, UnsafeMutablePointer<CGWindowID>) -> AXError

private let getWindow: GetWindow? = {
    let defaultHandle = UnsafeMutableRawPointer(bitPattern: -2) // RTLD_DEFAULT
    guard let symbol = dlsym(defaultHandle, "_AXUIElementGetWindow") else { return nil }
    return unsafeBitCast(symbol, to: GetWindow.self)
}()

enum WindowIDResolver {
    static func windowID(of element: AXUIElement, pid: pid_t, frame: CGRect) -> CGWindowID? {
        var id: CGWindowID = 0
        if let getWindow, getWindow(element, &id) == .success, id != 0 { return id }
        return WindowMatcher.match(pid: pid, frame: frame, in: windowList())
    }

    private static func windowList() -> [WindowListEntry] {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        let list = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] ?? []
        return list.compactMap { info in
            guard let id = info[kCGWindowNumber as String] as? UInt32,
                  let pid = info[kCGWindowOwnerPID as String] as? Int32,
                  let bounds = info[kCGWindowBounds as String] as? [String: Any],
                  let frame = CGRect(dictionaryRepresentation: bounds as CFDictionary) else { return nil }
            return WindowListEntry(id: id, pid: pid, frame: frame)
        }
    }
}
