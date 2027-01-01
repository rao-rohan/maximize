import AppKit
import ApplicationServices
import SnapCore

/// Reports when a grouped window closes, minimizes, comes back or moves.
@MainActor
final class WindowEvents {
    enum Event { case closed, minimized, restored, moved }

    private final class Registration {
        let key: WindowKey
        let handler: @MainActor (WindowKey, Event) -> Void
        init(_ key: WindowKey, _ handler: @escaping @MainActor (WindowKey, Event) -> Void) { self.key = key; self.handler = handler }
    }

    private var observers: [pid_t: AXObserver] = [:]
    /// Kept for the app's lifetime, because AX holds unretained pointers to them.
    private var registrations: [WindowKey: Registration] = [:]
    /// An app put another of its windows in front, which no system notification reports.
    var focusChanged: @MainActor () -> Void = {}
    var handler: @MainActor (WindowKey, Event) -> Void = { _, _ in }

    func watch(_ window: AXWindow, key: WindowKey) {
        guard registrations[key] == nil, let observer = observer(for: window.pid) else { return }
        let registration = Registration(key) { [weak self] in self?.handler($0, $1) }
        registrations[key] = registration
        nonisolated(unsafe) let context = Unmanaged.passUnretained(registration).toOpaque()
        nonisolated(unsafe) let target = observer
        Task {
            await AXQueues.run(pid: window.pid) {
                for name in [kAXUIElementDestroyedNotification, kAXWindowMiniaturizedNotification, kAXWindowDeminiaturizedNotification, kAXWindowMovedNotification, kAXWindowResizedNotification] {
                    AXObserverAddNotification(target, window.element, name as CFString, context)
                }
            }
        }
    }

    private func observer(for pid: pid_t) -> AXObserver? {
        if let existing = observers[pid] { return existing }
        var created: AXObserver?
        let status = AXObserverCreate(pid, { _, _, name, context in
            guard let context else { return }
            if name as String == kAXFocusedWindowChangedNotification {
                let me = Unmanaged<WindowEvents>.fromOpaque(context).takeUnretainedValue()
                MainActor.assumeIsolated { me.focusChanged() }
                return
            }
            let registration = Unmanaged<Registration>.fromOpaque(context).takeUnretainedValue()
            let event: Event
            switch name as String {
            case kAXUIElementDestroyedNotification: event = .closed
            case kAXWindowMiniaturizedNotification: event = .minimized
            case kAXWindowMovedNotification, kAXWindowResizedNotification: event = .moved
            default: event = .restored
            }
            // The observer's source is on the main run loop.
            MainActor.assumeIsolated { registration.handler(registration.key, event) }
        }, &created)
        guard status == .success, let created else { return nil }
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(created), .commonModes)
        observers[pid] = created
        let app = AXUIElementCreateApplication(pid)
        nonisolated(unsafe) let target = created
        nonisolated(unsafe) let context = Unmanaged.passUnretained(self).toOpaque()
        Task {
            await AXQueues.run(pid: pid) {
                AXUIElementSetMessagingTimeout(app, AXWindow.messagingTimeout)
                AXObserverAddNotification(target, app, kAXFocusedWindowChangedNotification as CFString, context)
            }
        }
        return created
    }
}

/// Intercepts left clicks so a grouped window's yellow button can collapse the whole group.
/// Active only while a group is on screen.
@MainActor
final class ClickTap {
    /// Returns true to keep the click from reaching the app.
    var intercept: (CGPoint) -> Bool = { _ in false }
    private var tap: CFMachPort?
    private var swallowing = false

    var isEnabled = false {
        didSet {
            guard isEnabled != oldValue else { return }
            if tap == nil, isEnabled { create() }
            if let tap { CGEvent.tapEnable(tap: tap, enable: isEnabled) }
        }
    }

    private func create() {
        let mask = CGEventMask(1 << CGEventType.leftMouseDown.rawValue) | CGEventMask(1 << CGEventType.leftMouseUp.rawValue)
        tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap, eventsOfInterest: mask,
                                callback: { _, type, event, context in
            guard let context else { return Unmanaged.passUnretained(event) }
            let me = Unmanaged<ClickTap>.fromOpaque(context).takeUnretainedValue()
            let location = event.location
            let swallow = MainActor.assumeIsolated { me.handle(type, at: location) }
            return swallow ? nil : Unmanaged.passUnretained(event)
        }, userInfo: Unmanaged.passUnretained(self).toOpaque())
        guard let tap else { return }
        CFRunLoopAddSource(CFRunLoopGetMain(), CFMachPortCreateRunLoopSource(nil, tap, 0), .commonModes)
    }

    private func handle(_ type: CGEventType, at point: CGPoint) -> Bool {
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            if isEnabled, let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return false
        case .leftMouseDown:
            swallowing = intercept(point)
            return swallowing
        case .leftMouseUp:
            defer { swallowing = false }
            return swallowing
        default: return false
        }
    }
}
