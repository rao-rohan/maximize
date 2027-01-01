import AppKit
import ApplicationServices
import SnapCore

/// One third-party window. Every method blocks on that app, for at most `messagingTimeout` per
/// call, so call them only from the app's queue (see `AXQueues`), never from the main thread.
///
/// Unchecked Sendable: both elements are immutable references, and calls are serialized per app.
final class AXWindow: WindowAccess, @unchecked Sendable {
    static let messagingTimeout: Float = 0.25

    let pid: pid_t
    let appName: String
    let title: String
    let windowID: CGWindowID?
    let isMinimized: Bool
    private let app: AXUIElement
    let element: AXUIElement

    private init(pid: pid_t, appName: String, title: String, windowID: CGWindowID?,
                 isMinimized: Bool, app: AXUIElement, element: AXUIElement) {
        self.pid = pid; self.appName = appName; self.title = title
        self.windowID = windowID; self.isMinimized = isMinimized; self.app = app; self.element = element
    }

    /// Standard windows on this desktop. Empty if the app doesn't answer.
    static func windows(pid: pid_t, appName: String, minimizedToo: Bool = false, fullScreenToo: Bool = false) -> [AXWindow] {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, messagingTimeout)
        guard let elements = (try? copy(app, kAXWindowsAttribute)) as? [AXUIElement] else { return [] }
        return elements.compactMap { element in
            AXUIElementSetMessagingTimeout(element, messagingTimeout)
            let isMinimized = (try? copy(element, kAXMinimizedAttribute)) as? Bool == true
            // Some apps stop calling a window standard while it is minimized.
            guard isMinimized ? minimizedToo : (try? copy(element, kAXSubroleAttribute)) as? String == kAXStandardWindowSubrole,
                  fullScreenToo || (try? copy(element, "AXFullScreen")) as? Bool != true,
                  let frame = try? Self.frame(of: element) else { return nil }
            return AXWindow(
                pid: pid, appName: appName,
                title: (try? copy(element, kAXTitleAttribute)) as? String ?? "",
                windowID: WindowIDResolver.windowID(of: element, pid: pid, frame: frame),
                isMinimized: isMinimized, app: app, element: element)
        }
    }

    static func find(_ id: CGWindowID, pid: pid_t, appName: String) -> AXWindow? {
        windows(pid: pid, appName: appName).first { $0.windowID == id }
    }

    func setMinimized(_ on: Bool) {
        AXUIElementSetAttributeValue(element, kAXMinimizedAttribute as CFString, NSNumber(value: on))
    }

    /// Asked now, unlike `isMinimized`, which is how it was when the window was found.
    func isMinimizedNow() -> Bool { (try? Self.copy(element, kAXMinimizedAttribute)) as? Bool == true }

    /// The yellow button, in global points.
    func minimizeButtonFrame() -> CGRect? {
        guard let button = Self.related(element, kAXMinimizeButtonAttribute) else { return nil }
        return try? Self.frame(of: button)
    }

    func close() {
        guard let button = Self.related(element, kAXCloseButtonAttribute) else { return }
        AXUIElementPerformAction(button, kAXPressAction as CFString)
    }

    /// Items of the app's Window menu by title. macOS lists windows there from every desktop, and
    /// choosing one is the public way to reach a window on another desktop.
    static func windowMenu(pid: pid_t) -> [String: AXUIElement] {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, messagingTimeout)
        func children(_ e: AXUIElement) -> [AXUIElement] { (try? copy(e, kAXChildrenAttribute)) as? [AXUIElement] ?? [] }
        guard let bar = related(app, kAXMenuBarAttribute) else { return [:] }
        for title in children(bar).reversed() { // It is near the end.
            guard let menu = children(title).first else { continue }
            let items = children(menu)
            guard items.contains(where: { (try? copy($0, kAXIdentifierAttribute)) as? String == "performMiniaturize:" }) else { continue }
            return Dictionary(items.compactMap { item in
                ((try? copy(item, kAXTitleAttribute)) as? String).map { ($0, item) }
            }, uniquingKeysWith: { a, _ in a })
        }
        return [:]
    }

    static func activate(pid: pid_t) {
        AXUIElementSetAttributeValue(AXUIElementCreateApplication(pid), kAXFrontmostAttribute as CFString, NSNumber(value: true))
    }

    func raise() {
        AXUIElementPerformAction(element, kAXRaiseAction as CFString)
        AXUIElementSetAttributeValue(app, kAXFrontmostAttribute as CFString, NSNumber(value: true))
    }

    // MARK: WindowAccess

    func readFrame() throws -> CGRect { try Self.frame(of: element) }

    func setSize(_ size: CGSize) throws {
        var size = size
        guard let value = AXValueCreate(.cgSize, &size) else { throw WindowAccessError.failed(-1) }
        try Self.check(AXUIElementSetAttributeValue(element, kAXSizeAttribute as CFString, value))
    }

    func setPosition(_ origin: CGPoint) throws {
        var origin = origin
        guard let value = AXValueCreate(.cgPoint, &origin) else { throw WindowAccessError.failed(-1) }
        try Self.check(AXUIElementSetAttributeValue(element, kAXPositionAttribute as CFString, value))
    }

    func enhancedUserInterface() throws -> Bool {
        try Self.copy(app, "AXEnhancedUserInterface") as? Bool ?? false
    }

    func setEnhancedUserInterface(_ on: Bool) throws {
        try Self.check(AXUIElementSetAttributeValue(
            app, "AXEnhancedUserInterface" as CFString, NSNumber(value: on)))
    }

    // MARK: Helpers

    static func frame(of element: AXUIElement) throws -> CGRect {
        var origin = CGPoint.zero, size = CGSize.zero
        let position = try copy(element, kAXPositionAttribute), dimensions = try copy(element, kAXSizeAttribute)
        // A CFTypeRef can't be conditionally cast to a CF class, so check the type ID first.
        guard CFGetTypeID(position) == AXValueGetTypeID(), CFGetTypeID(dimensions) == AXValueGetTypeID(),
              AXValueGetValue(position as! AXValue, .cgPoint, &origin),
              AXValueGetValue(dimensions as! AXValue, .cgSize, &size) else { throw WindowAccessError.failed(-1) }
        return CGRect(origin: origin, size: size)
    }

    static func copy(_ element: AXUIElement, _ name: String) throws -> CFTypeRef {
        var value: CFTypeRef?
        try check(AXUIElementCopyAttributeValue(element, name as CFString, &value))
        guard let value else { throw WindowAccessError.failed(AXError.noValue.rawValue) }
        return value
    }

    /// An attribute that is an element itself, such as the parent or a button.
    static func related(_ element: AXUIElement, _ name: String) -> AXUIElement? {
        // As in `frame(of:)`: the cast can't fail, so the type ID has to be checked.
        guard let value = try? copy(element, name), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    private static func check(_ error: AXError) throws {
        switch error {
        case .success: return
        case .cannotComplete: throw WindowAccessError.timedOut
        default: throw WindowAccessError.failed(error.rawValue)
        }
    }
}

/// One serial queue per app: a hung app delays only itself, and calls to an app never overlap.
@MainActor
enum AXQueues {
    private static var queues: [pid_t: DispatchQueue] = [:]

    static func run<T>(pid: pid_t, _ work: @escaping () -> T) async -> T {
        let queue = queues[pid] ?? DispatchQueue(label: "LiquidSnap.AX.\(pid)", qos: .userInteractive)
        queues[pid] = queue
        return await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: work()) }
        }
    }
}
