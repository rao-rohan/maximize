import XCTest
@testable import SnapCore

final class BarIconTests: XCTestCase {
    func testKnowsTheSystemsIcons() {
        XCTAssertEqual(BarIcon(identifier: "com.apple.menuextra.clock"), .clock)
        XCTAssertEqual(BarIcon(identifier: "com.apple.menuextra.now-playing"), .nowPlaying)
        XCTAssertEqual(BarIcon(identifier: "com.apple.menuextra.WiFi"), .wifi)
        XCTAssertNil(BarIcon(identifier: "com.apple.menuextra.controlcenter"))
        XCTAssertNil(BarIcon(identifier: "com.example.battery"))
    }
    func testSignal() {
        XCTAssertEqual(Signal(dBm: -45), .strong); XCTAssertEqual(Signal(dBm: -65), .good); XCTAssertEqual(Signal(dBm: -85), .weak)
    }
    func testDividerGoesBetweenAppsAndTheSystem() {
        func item(_ x: CGFloat, _ system: Bool) -> BarItem { BarItem(pid: 1, frame: CGRect(x: x, y: 0, width: 30, height: 24), isSystem: system) }
        let items = [item(600, false), item(660, false), item(720, true), item(760, true), item(630, true)]
        XCTAssertEqual(BarOrder.divider(items, barEnd: 800), 80)
        XCTAssertEqual(BarOrder.hidden(items, dividerX: 710).count, 2)
        XCTAssertEqual(BarOrder.divider([], barEnd: 800), 0)
    }
    func testAFullBarGivesUpTheFurthestApp() {
        func item(_ pid: Int32, _ x: CGFloat, _ system: Bool = false) -> BarItem { BarItem(pid: pid, frame: CGRect(x: x, y: 0, width: 30, height: 24), isSystem: system) }
        let items = [item(1, 600), item(2, 630), item(3, 660), item(9, 690, true)]
        XCTAssertEqual(BarOrder.overflow(items, keep: 3, from: 680, to: 800), [])
        XCTAssertEqual(BarOrder.overflow(items, keep: 3, from: 690, to: 800), [1])
        XCTAssertEqual(BarOrder.overflow(items, keep: 1, from: 690, to: 800), [2], "not the one just brought up")
        XCTAssertEqual(BarOrder.overflow(items, keep: 3, from: 790, to: 800), [1, 2], "macOS's own stay")
        XCTAssertEqual(BarOrder.overflow([item(1, 570), item(1, 600), item(3, 660)], keep: 3, from: 750, to: 800), [1], "both icons of one app go together")
    }
}
