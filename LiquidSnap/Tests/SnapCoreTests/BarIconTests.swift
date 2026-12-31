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
}
