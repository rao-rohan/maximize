import XCTest
@testable import SnapCore
#if canImport(CoreGraphics)
import CoreGraphics
#endif

final class PickerTests: XCTestCase {
    func testDwellOpensAfterRestingAndForgivesAGap() {
        var d = Dwell<Int>(delay: 0.25, grace: 0.25)
        XCTAssertNil(d.update(on: 1, at: 0))
        XCTAssertEqual(d.deadline, 0.25)
        XCTAssertNil(d.update(on: 2, at: 0.2)) // Moving on restarts the wait.
        XCTAssertNil(d.update(on: 2, at: 0.4))
        XCTAssertEqual(d.update(on: 2, at: 0.45), .open(2))
        XCTAssertNil(d.update(on: nil, at: 0.5))
        XCTAssertNil(d.update(on: nil, inside: true, at: 0.7)) // Reached the cards in time.
        XCTAssertNil(d.update(on: nil, at: 5))
        XCTAssertEqual(d.update(on: nil, at: 5.25), .close)
        XCTAssertNil(d.update(on: nil, at: 6))
    }

    func testDwellSwitchesBetweenIcons() {
        var d = Dwell<Int>(delay: 0.1, grace: 1)
        _ = d.update(on: 1, at: 0)
        XCTAssertEqual(d.update(on: 1, at: 0.1), .open(1))
        XCTAssertNil(d.update(on: 2, at: 0.2))
        XCTAssertEqual(d.update(on: 2, at: 0.31), .open(2))
    }

    func testWhatTheShortcutOpenedClosesOnLeaving() {
        var d = Dwell<Int>(delay: 0.25, grace: 0.25)
        d.open(1)
        XCTAssertNil(d.update(on: 1, at: 0)) // Still on it: nothing to open again.
        XCTAssertNil(d.update(on: nil, at: 1))
        XCTAssertEqual(d.deadline, 1.25)
        XCTAssertEqual(d.update(on: nil, at: 1.25), .close)
    }

    func testWindowsAreFoundInTheMenuByTitle() {
        XCTAssertEqual(WindowTitles.places(of: ["Plan", "Notes"], in: ["Zoom", "Notes", "Plan"]), [2, 1])
        // Two alike are two windows.
        XCTAssertEqual(WindowTitles.places(of: ["Plan", "Plan"], in: ["Plan", "Plan"]), [0, 1])
        // The size in the title is another one in full screen.
        XCTAssertEqual(WindowTitles.places(of: ["ada — -zsh — 270×78"], in: ["Minimize", "ada — -zsh — 80×24"]), [1])
        // An exact match is never lost to a window that is only alike.
        XCTAssertEqual(WindowTitles.places(of: ["Report 1", "Report 2"], in: ["Report 2"]), [nil, 0])
        // Hidden helper windows aren't in the menu.
        XCTAssertEqual(WindowTitles.places(of: ["Focus Proxy", "Min"], in: ["Minimize", "Zoom"]), [nil, nil])
    }

    func testGridStaysOnScreenAndNeverOverlaps() {
        let area = CGRect(x: 0, y: 25, width: 1440, height: 800)
        for side in [DropGrid.Side.bottom, .left, .right] {
            for count in 1...12 {
                let icon = side == .bottom ? CGRect(x: 1380, y: 840, width: 50, height: 50)
                    : CGRect(x: side == .left ? 5 : 1385, y: 700, width: 50, height: 50)
                let g = DropGrid(count: count, card: CGSize(width: 200, height: 150), icon: icon, side: side, area: area)
                XCTAssertEqual(g.frames.count, count)
                for (i, f) in g.frames.enumerated() {
                    XCTAssertTrue(area.insetBy(dx: -1, dy: -1).contains(f), "\(side) \(count) \(f)")
                    XCTAssertFalse(g.frames[..<i].contains { $0.intersects(f) })
                }
            }
        }
    }

    func testArrowKeysReachNeighboursAndStopAtEdges() {
        let g = DropGrid(count: 5, card: CGSize(width: 200, height: 150), icon: CGRect(x: 300, y: 700, width: 50, height: 50),
                         side: .bottom, area: CGRect(x: 0, y: 0, width: 660, height: 690))
        XCTAssertEqual(g.columns, 3)
        XCTAssertEqual(g.index(from: 0, .right), 1)
        XCTAssertEqual(g.index(from: 0, .left), 0)
        XCTAssertEqual(g.index(from: 0, .up), 3)
        XCTAssertEqual(g.index(from: 3, .down), 0)
    }

    func testTextMatchIgnoresCaseAccentsAndOrder() {
        XCTAssertTrue(TextMatch.matches("resu mein", "Mein Résumé.pdf"))
        XCTAssertFalse(TextMatch.matches("invoice", "Résumé.pdf"))
        XCTAssertTrue(TextMatch.matches("", "anything"))
    }

    func testDoubleTap() {
        var d = DoubleTap(window: 0.35)
        func tap(_ t: Double) -> Bool { _ = d.modifiers(down: true, alone: true, at: t); return d.modifiers(down: false, alone: true, at: t + 0.05) }
        XCTAssertFalse(tap(0)); XCTAssertTrue(tap(0.2))
        XCTAssertFalse(tap(0.4)) // A third tap starts over.
        XCTAssertFalse(tap(2)); d.cancel(); XCTAssertFalse(tap(2.2)) // Typing in between.
        XCTAssertFalse(tap(5)); XCTAssertFalse(tap(6)) // Too slow.
        _ = d.modifiers(down: true, alone: true, at: 9)
        XCTAssertFalse(d.modifiers(down: false, alone: true, at: 10)) // Held.
        XCTAssertFalse(tap(10.1))
    }

    func testPreferencesSurviveMissingAndBrokenValues() {
        var p = Preferences()
        p.look = .paper; p.dockDelay = 1
        XCTAssertEqual(Preferences(saved: p.encoded()), p)
        let partial = Preferences(saved: Data(#"{"look":"smoke","dockDelay":"broken","unknown":1}"#.utf8))
        XCTAssertEqual(partial.look, .smoke)
        XCTAssertEqual(partial.dockDelay, Preferences().dockDelay)
        XCTAssertEqual(Preferences(saved: Data("nonsense".utf8)), Preferences())
    }
}
