// Checks that an app has a window, and that all of it is on the screen.
// Usage: swift first-window.swift <process id>
import AppKit

let pid = Int(CommandLine.arguments[1])!
let screen = CGDisplayBounds(CGMainDisplayID())
let all = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
let windows = all.filter { $0[kCGWindowOwnerPID as String] as? Int == pid && $0[kCGWindowLayer as String] as? Int == 0 }
    .compactMap { CGRect(dictionaryRepresentation: $0[kCGWindowBounds as String] as! CFDictionary) }
print("screen \(screen), windows \(windows)")
guard !windows.isEmpty else { print("::error::It shows no window on its first start"); exit(1) }
guard windows.allSatisfy(screen.contains) else { print("::error::A window is partly off the screen"); exit(1) }
