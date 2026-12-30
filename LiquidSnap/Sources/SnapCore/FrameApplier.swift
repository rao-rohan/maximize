import Foundation

public enum WindowAccessError: Error, Equatable, Sendable {
    /// The app did not answer in time. It may still act on the request later.
    case timedOut
    case failed(Int32)
}

/// The few window operations the mover needs. The app implements it with AX, tests with fakes.
public protocol WindowAccess {
    func readFrame() throws -> CGRect
    func setSize(_ size: CGSize) throws
    func setPosition(_ origin: CGPoint) throws
    func enhancedUserInterface() throws -> Bool
    func setEnhancedUserInterface(_ on: Bool) throws
}

public struct ApplyResult: Equatable, Sendable {
    public var requested: CGRect
    public var actual: CGRect?
    public var error: WindowAccessError?
    public var positionCorrected = false
    public var revertedToOriginal = false
    public var enhancedUIWasOn = false
    public var enhancedUIRestoreFailed = false
}

public enum FrameApplier {
    /// Size, position, size, read back, then at most one position correction. Never retries.
    /// A timeout ends the sequence, because each further call would block for the full timeout.
    /// Other errors don't: a fixed-size window rejects the size but can still be moved.
    public static func apply(
        target: CGRect, original: CGRect, layout: SnapLayout?, to window: some WindowAccess
    ) -> ApplyResult {
        var result = ApplyResult(requested: target)
        func attempt(_ operation: () throws -> Void) {
            guard result.error != .timedOut else { return }
            do { try operation() } catch let error as WindowAccessError {
                if result.error == nil || error == .timedOut { result.error = error }
            } catch {
                if result.error == nil { result.error = .failed(-1) }
            }
        }

        attempt {
            // Most apps don't expose this attribute, so a plain failure here means "off".
            do { result.enhancedUIWasOn = try window.enhancedUserInterface() }
            catch WindowAccessError.failed { }
        }
        if result.enhancedUIWasOn { attempt { try window.setEnhancedUserInterface(false) } }

        attempt { try window.setSize(target.size) }
        attempt { try window.setPosition(target.origin) }
        attempt { try window.setSize(target.size) }
        attempt { result.actual = try window.readFrame() }

        if let actual = result.actual {
            let wanted = layout?.origin(for: actual.size) ?? target.origin
            if abs(wanted.x - actual.minX) > 1 || abs(wanted.y - actual.minY) > 1 {
                attempt { try window.setPosition(wanted) }
                attempt { result.actual = try window.readFrame() }
                result.positionCorrected = true
            }
        }
        if let layout, let actual = result.actual, !isReachable(actual, in: layout.visible) {
            attempt { try window.setSize(original.size) }
            attempt { try window.setPosition(original.origin) }
            attempt { result.actual = try window.readFrame() }
            result.revertedToOriginal = true
        }

        if result.enhancedUIWasOn {
            // Tried even after a timeout: leaving another app's setting changed is worse than
            // one more bounded wait.
            do { try window.setEnhancedUserInterface(true) }
            catch { result.enhancedUIRestoreFailed = true }
        }
        return result
    }

    /// True when enough of the top strip, where title bars live, is on-screen to grab.
    static func isReachable(_ frame: CGRect, in visible: CGRect) -> Bool {
        let bar = CGRect(x: frame.minX, y: frame.minY, width: frame.width, height: 28)
        let i = bar.intersection(visible)
        return !i.isNull && i.width >= min(80, frame.width) && i.height >= 14
    }
}
