import AppKit
import SnapCore

/// Pointer moves, clicks and the double-tapped modifier, over every app including this one.
/// Costs nothing while the mouse and keyboard are still.
@MainActor
final class Pointer {
    var onMove: (CGPoint) -> Void = { _ in }
    var onPress: (CGPoint) -> Void = { _ in }
    var onDrag: (CGPoint) -> Void = { _ in }
    var onKey: () -> Void = {}
    var onRelease: () -> Void = {}
    var onDoubleTap: (CGPoint) -> Void = { _ in }
    /// The key to tap twice, or nil when the shortcut is something else.
    var watched: NSEvent.ModifierFlags? = .option
    private var tap = DoubleTap()
    private var monitors: [Any] = []

    static var location: CGPoint {
        ScreenSpace(primaryHeight: NSScreen.screens.first?.frame.height ?? 0).flip(CGRect(origin: NSEvent.mouseLocation, size: .zero)).origin
    }

    /// Where something happened. When the Mac is slow the pointer is elsewhere by the time it is told.
    static func location(of event: NSEvent) -> CGPoint { event.cgEvent?.location ?? location }

    func start() {
        let mask: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged, .leftMouseUp, .leftMouseDown, .rightMouseDown, .flagsChanged, .keyDown]
        monitors.append(NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] event in
            MainActor.assumeIsolated { self?.handle(event) }
        } as Any)
        monitors.append(NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
            MainActor.assumeIsolated { self?.handle(event) }
            return event
        } as Any)
    }

    private func handle(_ event: NSEvent) {
        switch event.type {
        case .mouseMoved: onMove(Self.location)
        case .leftMouseDragged: onDrag(Self.location)
        case .leftMouseUp: onRelease()
        case .leftMouseDown, .rightMouseDown: tap.cancel(); onPress(Self.location(of: event))
        case .keyDown: tap.cancel(); onKey()
        case .flagsChanged:
            let flags = event.modifierFlags.intersection([.option, .command, .control, .shift])
            guard let watched else { return }
            if tap.modifiers(down: flags.contains(watched), alone: flags.subtracting(watched).isEmpty, at: event.timestamp) {
                onDoubleTap(Self.location)
            }
        default: break
        }
    }
}
