// Asks macOS for an app's icon. On some test Macs the system's icon service never answers, and then
// no app can open a window. The workflow runs this with a time limit.
import AppKit

let icon = NSWorkspace.shared.icon(forFile: "/System/Applications/TextEdit.app")
var rect = CGRect(x: 0, y: 0, width: 32, height: 32)
print(icon.cgImage(forProposedRect: &rect, context: nil, hints: nil) == nil ? "no icon" : "icons work")
