import XCTest
@testable import SnapCore

final class BarSwitchesTests: XCTestCase {
    /// As read from macOS 27.0.1, with made-up names.
    private func list(_ on: Bool = true) -> [Any] {
        func app(_ id: String) -> [String: Any] { ["bundle": ["_0": id]] }
        func tool(_ path: String) -> [String: Any] { ["adhocBinary": ["_0": ["relative": "file://" + path]]] }
        return [app("com.example.one"), ["isAllowed": on, "location": app("com.example.one"), "menuItemLocations": [tool("/Applications/One.app/Contents/MacOS/One")]] as [String: Any],
                tool("/private/tmp/Some%20Tool"), ["isAllowed": true, "location": tool("/private/tmp/Some%20Tool"), "menuItemLocations": [Any]()] as [String: Any],
                ["somethingNew": 1], ["isAllowed": true]]
    }
    private func data(_ list: [Any]) -> Data { try! PropertyListSerialization.data(fromPropertyList: list, format: .binary, options: 0) }

    func testFindsAppsAndLooseTools() throws {
        let s = try XCTUnwrap(BarSwitches(data(list())))
        XCTAssertEqual(s.isOn("com.example.one"), true)
        XCTAssertEqual(s.isOn(try XCTUnwrap(BarSwitches.owner(id: nil, file: URL(fileURLWithPath: "/tmp/Some Tool")))), true)
        XCTAssertNil(s.isOn("com.example.two"))
        XCTAssertEqual(BarSwitches.owner(id: "com.example.one", file: URL(fileURLWithPath: "/x")), "com.example.one")
    }
    func testChangesOnlyTheSwitch() throws {
        var s = try XCTUnwrap(BarSwitches(data(list())))
        s.set("com.example.one", on: false); s.set("com.example.two", on: false)
        let written = try PropertyListSerialization.propertyList(from: XCTUnwrap(s.data), format: nil) as? NSArray
        XCTAssertEqual(written, list(false) as NSArray)
        XCTAssertEqual(try XCTUnwrap(BarSwitches(XCTUnwrap(s.data))).isOn("com.example.one"), false)
    }
    func testLeavesAnUnknownListAlone() {
        XCTAssertNil(BarSwitches(Data("nonsense".utf8)))
        XCTAssertNil(BarSwitches(data([["bundle": ["_0": "a"]]])), "an owner with no entry")
        XCTAssertNil(BarSwitches(data([["bundle": ["_0": "a"]], "text"])))
        XCTAssertNotNil(BarSwitches(data([])))
    }
}
