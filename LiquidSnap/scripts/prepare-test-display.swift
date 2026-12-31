// Test machines only: picks a roomy display mode and a colourful still wallpaper.
import AppKit

let display = CGMainDisplayID()
let modes = (CGDisplayCopyAllDisplayModes(display, nil) as? [CGDisplayMode] ?? []).filter { $0.isUsableForDesktopGUI() }
print("modes:", Set(modes.map { "\($0.width)x\($0.height)" }).sorted())
if let mode = modes.filter({ $0.width <= 1920 && $0.height <= 1200 }).max(by: { $0.width * $0.height < $1.width * $1.height }) {
    var config: CGDisplayConfigRef?
    CGBeginDisplayConfiguration(&config)
    CGConfigureDisplayWithDisplayMode(config, display, mode, nil)
    print("set \(mode.width)x\(mode.height):", CGCompleteDisplayConfiguration(config, .forSession).rawValue)
}

let size = NSSize(width: 1920, height: 1200)
let image = NSImage(size: size, flipped: false) { rect in
    NSGradient(colors: [
        NSColor(srgbRed: 0.72, green: 0.17, blue: 0.16, alpha: 1), NSColor(srgbRed: 0.93, green: 0.49, blue: 0.18, alpha: 1),
        NSColor(srgbRed: 0.98, green: 0.78, blue: 0.30, alpha: 1), NSColor(srgbRed: 0.29, green: 0.52, blue: 0.80, alpha: 1),
    ])?.draw(in: rect, angle: 62)
    return true
}
if let tiff = image.tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
    let url = URL(fileURLWithPath: "/tmp/wallpaper.png")
    try png.write(to: url)
    for screen in NSScreen.screens { try NSWorkspace.shared.setDesktopImageURL(url, for: screen) }
}
