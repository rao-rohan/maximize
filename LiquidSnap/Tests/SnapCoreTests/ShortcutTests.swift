import XCTest
@testable import SnapCore

final class ShortcutTests: XCTestCase {
    func testNeedsAModifier() {
        XCTAssertNil(Shortcut.recorded(code: 40, modifiers: 0, key: "k"))
        XCTAssertNil(Shortcut.recorded(code: 40, modifiers: Shortcut.shift, key: "k"))
        XCTAssertEqual(Shortcut.recorded(code: 40, modifiers: Shortcut.command | Shortcut.shift, key: "k"), .keys(code: 40, modifiers: 768, label: "⇧⌘K"))
    }
    func testIsSaved() {
        var p = Preferences()
        p.shortcut = .keys(code: 40, modifiers: 256, label: "⌘K"); p.secondZone = "Asia/Tokyo"; p.folderDelay = 1
        XCTAssertEqual(Preferences(saved: p.encoded()), p)
        p.shortcut = .doubleTap(.control)
        XCTAssertEqual(Preferences(saved: p.encoded()), p)
    }
}
