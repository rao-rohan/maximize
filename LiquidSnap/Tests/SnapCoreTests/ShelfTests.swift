import XCTest
@testable import SnapCore

final class ShelfTests: XCTestCase {
    private var calendar: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }
    private let now = Date(timeIntervalSince1970: 1_800_000_000) // 08:00 UTC
    private func item(_ name: String, hoursAgo: Double) -> Shelf.Item {
        .init(url: URL(fileURLWithPath: "/x/\(name)"), date: now.addingTimeInterval(-hoursAgo * 3600))
    }

    func testGroupsByDayWithKeptFirst() {
        let items = [item("a.png", hoursAgo: 1), item("b.png", hoursAgo: 12), item("c.png", hoursAgo: 80), item("d.png", hoursAgo: 2), item("e.png", hoursAgo: 90)]
        let s = Shelf.sections(items, kept: ["e.png"], now: now, calendar: calendar)
        XCTAssertEqual(s.count, 4)
        XCTAssertEqual(s[0].heading, .kept); XCTAssertEqual(s[0].items.map(\.name), ["e.png"])
        XCTAssertEqual(s[1].heading, .today); XCTAssertEqual(s[1].items.map(\.name), ["a.png", "d.png"])
        XCTAssertEqual(s[2].heading, .yesterday)
        if case .day = s[3].heading {} else { XCTFail() }
    }

    func testFindsByNameAndByWordsInThePicture() {
        let items = [item("Screenshot 1.png", hoursAgo: 1), item("Screenshot 2.png", hoursAgo: 2)]
        let s = Shelf.sections(items, kept: [], words: ["Screenshot 2.png": "Invoice total 40 €"], query: "invoice", now: now, calendar: calendar)
        XCTAssertEqual(s.flatMap(\.items).map(\.name), ["Screenshot 2.png"])
    }

    func testOnlyOldAndNotKeptExpires() {
        let items = [item("old.png", hoursAgo: 24 * 8), item("kept.png", hoursAgo: 24 * 8), item("new.png", hoursAgo: 1)]
        XCTAssertEqual(Shelf.expired(items, kept: ["kept.png"], days: 7, now: now).map(\.name), ["old.png"])
        XCTAssertTrue(Shelf.expired(items, kept: [], days: 0, now: now).isEmpty)
    }

    func testFreeNames() {
        let taken: Set = ["a.png", "a 2.png", "folder"]
        XCTAssertEqual(FileNames.free("a.png", taken: taken.contains), "a 3.png")
        XCTAssertEqual(FileNames.free("b.png", taken: taken.contains), "b.png")
        XCTAssertEqual(FileNames.free("folder", taken: taken.contains), "folder 2")
    }
}
