// Which features a test Mac can really exercise. Run as an app of its own.
import AppKit
import CoreAudio
import EventKit
import ServiceManagement
import Vision

freopen(CommandLine.arguments.last!, "a", stdout)
func say(_ s: String) { print(s); fflush(stdout) }
func picture(_ draw: (CGContext) -> Void) -> CGImage {
    let c = CGContext(data: nil, width: 900, height: 900, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    c.setFillColor(CGColor(srgbRed: 0.5, green: 0.6, blue: 0.7, alpha: 1)); c.fill(CGRect(x: 0, y: 0, width: 900, height: 900)); draw(c); return c.makeImage()!
}
func faces(_ image: CGImage) -> String {
    let r = VNDetectFaceRectanglesRequest()
    do { try VNImageRequestHandler(cgImage: image).perform([r]) } catch { return "\(error)" }
    return "\((r.results ?? []).map { "\($0.confidence) \($0.boundingBox)" })"
}
func oval(_ c: CGContext, _ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ rgb: (CGFloat, CGFloat, CGFloat)) { c.setFillColor(CGColor(srgbRed: rgb.0, green: rgb.1, blue: rgb.2, alpha: 1)); c.fillEllipse(in: CGRect(x: x - w / 2, y: y - h / 2, width: w, height: h)) }
let drawn = picture { c in
    oval(c, 450, 520, 420, 560, (0.25, 0.16, 0.1))            // Hair
    c.setFillColor(CGColor(srgbRed: 0.78, green: 0.58, blue: 0.46, alpha: 1)); c.fill(CGRect(x: 380, y: 100, width: 140, height: 200))
    oval(c, 450, 460, 350, 470, (0.87, 0.68, 0.56))           // Face
    let shade = CGGradient(colorsSpace: nil, colors: [CGColor(srgbRed: 0.4, green: 0.2, blue: 0.1, alpha: 0), CGColor(srgbRed: 0.4, green: 0.2, blue: 0.1, alpha: 0.45)] as CFArray, locations: [0.5, 1])!
    c.saveGState(); c.addEllipse(in: CGRect(x: 275, y: 225, width: 350, height: 470)); c.clip()
    c.drawRadialGradient(shade, startCenter: CGPoint(x: 450, y: 480), startRadius: 0, endCenter: CGPoint(x: 450, y: 460), endRadius: 250, options: []); c.restoreGState()
    for x in [375.0, 525.0] {
        oval(c, x, 505, 86, 50, (0.7, 0.5, 0.4)); oval(c, x, 500, 70, 32, (0.97, 0.96, 0.95)); oval(c, x, 500, 32, 32, (0.3, 0.2, 0.12)); oval(c, x, 500, 15, 15, (0.02, 0.02, 0.02)); oval(c, x + 5, 506, 6, 6, (1, 1, 1))
        oval(c, x, 548, 96, 16, (0.22, 0.14, 0.09))
    }
    oval(c, 450, 410, 64, 40, (0.78, 0.56, 0.45)); oval(c, 450, 440, 30, 110, (0.92, 0.75, 0.64)); oval(c, 432, 400, 14, 9, (0.35, 0.18, 0.14)); oval(c, 468, 400, 14, 9, (0.35, 0.18, 0.14))
    oval(c, 450, 325, 130, 44, (0.72, 0.32, 0.3)); oval(c, 450, 328, 110, 7, (0.35, 0.1, 0.1))
}
say("drawn face: \(faces(drawn))")
for dir in ["/Library/User Pictures", "/System/Library/CoreServices/DefaultDesktop.heic", "/System/Library/Desktop Pictures"] {
    let all = (FileManager.default.enumerator(atPath: dir)?.allObjects as? [String] ?? []).filter { ["heic", "png", "tif", "jpg", "jpeg"].contains(($0 as NSString).pathExtension.lowercased()) }
    say("\(dir): \(all.count) pictures")
    for f in all.prefix(150) {
        guard let image = NSImage(contentsOfFile: dir + "/" + f)?.cgImage(forProposedRect: nil, context: nil, hints: nil) else { continue }
        let found = faces(image); if found != "[]" { say("  face in \(f): \(found)") }
    }
}
var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain), size: UInt32 = 0
AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size); say("sound devices: \(size / 4)")
say("open at login: \(SMAppService.mainApp.status.rawValue)")
do { try SMAppService.mainApp.register(); say("  registered, status \(SMAppService.mainApp.status.rawValue)"); try SMAppService.mainApp.unregister(); say("  unregistered, status \(SMAppService.mainApp.status.rawValue)") } catch { say("  \(error)") }
let app = NSApplication.shared
app.setActivationPolicy(.regular)
Task { @MainActor in
    say("calendar before: \(EKEventStore.authorizationStatus(for: .event).rawValue)")
    let store = EKEventStore()
    do { say("  asked: \(try await store.requestFullAccessToEvents())") } catch { say("  \(error)") }
    say("  after: \(EKEventStore.authorizationStatus(for: .event).rawValue), calendars \(store.calendars(for: .event).map(\.title)), default \(store.defaultCalendarForNewEvents?.title ?? "none"), sources \(store.sources.map(\.title))")
    exit(0)
}
app.run()
