#if canImport(CoreGraphics)
import CoreGraphics
#endif
import XCTest
@testable import SnapCore

private func R(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> CGRect {
    CGRect(x: x, y: y, width: w, height: h)
}

final class ScreenSpaceTests: XCTestCase {
    let space = ScreenSpace(primaryHeight: 900)

    func testPrimaryDisplay() {
        XCTAssertEqual(space.flip(R(10, 20, 300, 400)), R(10, 480, 300, 400))
    }
    func testDisplayAboveHasNegativeTopLeftY() {
        // A 1080-point display above the primary: AX y is -1080...0, AppKit y is 900...1980.
        XCTAssertEqual(space.flip(R(0, -1080, 1920, 1080)), R(0, 900, 1920, 1080))
    }
    func testDisplayLeftAndBelow() {
        XCTAssertEqual(space.flip(R(-1920, 900, 1920, 1200)), R(-1920, -1200, 1920, 1200))
    }
    func testRoundTrip() {
        for r in [R(-500.5, -300, 10, 20), R(2000, 1500, 333.5, 71), R(0, 0, 1440, 900)] {
            XCTAssertEqual(space.flip(space.flip(r)), r)
        }
    }
    func testPixelSizeUsesTheDisplayScale() {
        XCTAssertTrue(ScreenSpace.pixelSize(CGSize(width: 100.5, height: 50), scale: 2) == (201, 100))
        XCTAssertTrue(ScreenSpace.pixelSize(CGSize(width: 100, height: 50), scale: 1) == (100, 50))
        XCTAssertTrue(ScreenSpace.pixelSize(.zero, scale: 2) == (1, 1))
    }
    func testDisplayIndexPicksLargestOverlap() {
        let displays = [R(0, 0, 1440, 900), R(-1920, -200, 1920, 1080)]
        XCTAssertEqual(ScreenSpace.displayIndex(for: R(-300, 0, 400, 300), displays: displays), 1)
        XCTAssertEqual(ScreenSpace.displayIndex(for: R(-100, 0, 400, 300), displays: displays), 0)
        XCTAssertNil(ScreenSpace.displayIndex(for: R(5000, 0, 400, 300), displays: displays))
    }
}

private final class FakeWindow: WindowAccess {
    var frame: CGRect
    var minSize = CGSize.zero
    var enhanced: Bool? = nil
    var timeoutOnCall: Int?
    var sizeError: WindowAccessError?
    var forcedOrigin: CGPoint?
    var calls: [String] = []
    init(_ frame: CGRect) { self.frame = frame }

    private func call(_ name: String) throws {
        calls.append(name)
        if calls.count == timeoutOnCall { throw WindowAccessError.timedOut }
    }
    func readFrame() throws -> CGRect { try call("read"); return frame }
    func setSize(_ s: CGSize) throws {
        try call("size")
        if let sizeError { throw sizeError }
        frame.size = CGSize(width: max(s.width, minSize.width), height: max(s.height, minSize.height))
    }
    func setPosition(_ p: CGPoint) throws { try call("position"); frame.origin = forcedOrigin ?? p }
    func enhancedUserInterface() throws -> Bool {
        try call("getEnhanced")
        guard let enhanced else { throw WindowAccessError.failed(-25205) }
        return enhanced
    }
    func setEnhancedUserInterface(_ on: Bool) throws { try call("enhanced=\(on)"); enhanced = on }
}

final class FrameApplierTests: XCTestCase {
    let original = R(100, 100, 300, 300)
    let visible = R(0, 25, 1440, 800)
    let target = R(392, 100, 300, 500)

    func testOrderAndResult() {
        let w = FakeWindow(original)
        let r = FrameApplier.apply(target: target, original: original, visible: visible, to: w)
        XCTAssertEqual(w.calls, ["getEnhanced", "size", "position", "size", "read"])
        XCTAssertEqual(r.actual, target)
        XCTAssertNil(r.error)
    }
    func testMinimumWidthIsAcceptedWithoutRetrying() {
        let w = FakeWindow(original); w.minSize = CGSize(width: 480, height: 0)
        let r = FrameApplier.apply(target: target, original: original, visible: visible, to: w)
        XCTAssertEqual(r.actual, R(392, 100, 480, 500))
        XCTAssertEqual(w.calls.filter { $0 == "size" }.count, 2)
    }
    func testAppThatRefusesPositionDoesNotLoop() {
        let w = FakeWindow(original); w.forcedOrigin = CGPoint(x: 5, y: 60)
        let r = FrameApplier.apply(target: target, original: original, visible: visible, to: w)
        XCTAssertEqual(r.actual?.origin, CGPoint(x: 5, y: 60))
        XCTAssertEqual(w.calls.filter { $0 == "position" }.count, 2)
        XCTAssertFalse(r.revertedToOriginal)
    }
    func testTimeoutStopsFurtherCalls() {
        let w = FakeWindow(original); w.timeoutOnCall = 2
        let r = FrameApplier.apply(target: target, original: original, visible: visible, to: w)
        XCTAssertEqual(r.error, .timedOut)
        XCTAssertNil(r.actual)
        XCTAssertEqual(w.calls.count, 2)
    }
    func testFixedSizeWindowStillMoves() {
        let w = FakeWindow(original); w.sizeError = .failed(-25200)
        let r = FrameApplier.apply(target: target, original: original, visible: visible, to: w)
        XCTAssertEqual(r.actual, R(392, 100, 300, 300))
        XCTAssertEqual(r.error, .failed(-25200))
    }
    func testEnhancedUITurnedOffThenRestored() {
        let w = FakeWindow(original); w.enhanced = true
        let r = FrameApplier.apply(target: target, original: original, visible: visible, to: w)
        XCTAssertEqual(w.calls[1], "enhanced=false")
        XCTAssertEqual(w.calls.last, "enhanced=true")
        XCTAssertFalse(r.enhancedUIRestoreFailed)
    }
    func testEnhancedUIRestoredAfterTimeout() {
        let w = FakeWindow(original); w.enhanced = true; w.timeoutOnCall = 3
        _ = FrameApplier.apply(target: target, original: original, visible: visible, to: w)
        XCTAssertEqual(w.enhanced, true)
    }
    func testOffScreenResultIsReverted() {
        let w = OffscreenOnce(original)
        let r = FrameApplier.apply(target: target, original: original, visible: visible, to: w)
        XCTAssertTrue(r.revertedToOriginal)
        XCTAssertEqual(r.actual, original)
    }
}

/// Sends the window off-screen for every position except its original one.
private final class OffscreenOnce: WindowAccess {
    let original: CGRect; var frame: CGRect
    init(_ f: CGRect) { original = f; frame = f }
    func readFrame() throws -> CGRect { frame }
    func setSize(_ s: CGSize) throws { frame.size = s }
    func setPosition(_ p: CGPoint) throws { frame.origin = p == original.origin ? p : CGPoint(x: 9000, y: 9000) }
    func enhancedUserInterface() throws -> Bool { false }
    func setEnhancedUserInterface(_ on: Bool) throws {}
}

final class SpringTests: XCTestCase {
    func testFrameRateIndependent() {
        for damping in [0.75, 1.0] {
            var a = Spring(value: 0, target: 100, response: 0.28, damping: damping), b = a
            for _ in 0..<12 { a.advance(by: 1.0 / 60) }
            for _ in 0..<24 { b.advance(by: 1.0 / 120) }
            XCTAssertEqual(a.value, b.value, accuracy: 1e-9)
            XCTAssertEqual(a.velocity, b.velocity, accuracy: 1e-7)
        }
    }
    func testUnderdampedOvershootsSlightlyThenSettles() {
        var s = Spring(value: 0, target: 100, response: 0.28, damping: 0.8), peak = 0.0
        for _ in 0..<120 { s.advance(by: 1.0 / 120); peak = max(peak, s.value) }
        XCTAssertGreaterThan(peak, 100.5); XCTAssertLessThan(peak, 104)
        XCTAssertTrue(s.isSettled)
    }
    func testCriticalNeverOvershoots() {
        var s = Spring(value: 0, target: 100, response: 0.28, damping: 1)
        for _ in 0..<240 { s.advance(by: 1.0 / 120); XCTAssertLessThanOrEqual(s.value, 100.0001) }
    }
    func testRetargetIsContinuous() {
        var s = RectSpring(from: R(0, 0, 100, 100), to: R(50, 0, 100, 200), response: 0.28, damping: 0.8)
        s.advance(by: 0.05)
        let before = s.rect
        s.retarget(R(40, 0, 120, 200))
        XCTAssertEqual(s.rect, before)
        s.advance(by: 3)
        XCTAssertTrue(s.isSettled)
        XCTAssertEqual(s.rect.width, 120, accuracy: 0.25)
    }
}

final class WindowMatcherTests: XCTestCase {
    func testMatch() {
        let list = [WindowListEntry(id: 1, pid: 9, frame: R(0, 0, 100, 100)),
                    WindowListEntry(id: 2, pid: 9, frame: R(50, 0, 100, 100)),
                    WindowListEntry(id: 3, pid: 8, frame: R(50, 0, 100, 100))]
        XCTAssertEqual(WindowMatcher.match(pid: 9, frame: R(51, 0, 100, 100), in: list), 2)
        XCTAssertNil(WindowMatcher.match(pid: 7, frame: R(0, 0, 100, 100), in: list))
    }
    func testAmbiguousMatchIsRejected() {
        let list = [WindowListEntry(id: 1, pid: 9, frame: R(0, 0, 100, 100)),
                    WindowListEntry(id: 2, pid: 9, frame: R(1, 0, 100, 100))]
        XCTAssertNil(WindowMatcher.match(pid: 9, frame: R(0, 0, 100, 100), in: list))
    }
}
