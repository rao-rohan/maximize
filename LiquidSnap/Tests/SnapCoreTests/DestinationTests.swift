import XCTest
@testable import SnapCore

final class DestinationTests: XCTestCase {
    func testAnInvoiceGoesWhereTheLastInvoiceWent() {
        var d = Destinations()
        let t = Date(timeIntervalSince1970: 0)
        d.record("Invoice 2025-01.pdf", to: "/h/Clients/Juniper/2025", at: t)
        d.record("Menu.pdf", to: "/h/Clients/Food", at: t.addingTimeInterval(10))
        XCTAssertEqual(d.best(for: "invoice 77.pdf", inside: "/h/Clients"), "/h/Clients/Juniper/2025")
        XCTAssertEqual(d.best(for: "Other.pdf", inside: "/h/Clients"), "/h/Clients/Food") // Same type, latest.
        XCTAssertNil(d.best(for: "photo.heic", inside: "/h/Clients"))
        XCTAssertNil(d.best(for: "invoice.pdf", inside: "/h/Cli")) // Not a real parent.
        XCTAssertEqual(Destinations.step(from: "/h/Clients", towards: "/h/Clients/Juniper/2025"), "/h/Clients/Juniper")
        XCTAssertEqual(d.recent(inside: "/h", limit: 1), ["/h/Clients/Food"])
    }

    func testRecordingAgainMovesToTheFrontWithoutDuplicates() {
        var d = Destinations()
        for i in 0..<400 { d.record("a\(i).txt", to: "/x/\(i % 3)", at: Date(timeIntervalSince1970: Double(i))) }
        XCTAssertEqual(d.entries.count, 3)
        XCTAssertEqual(d.recent(inside: "/x", limit: 5), ["/x/0", "/x/2", "/x/1"])
    }

    func testSearchOrder() {
        let paths = ["/a/b/Old Clients", "/a/Clients", "/a/b/c/Clients 2", "/a/Reclient", "/a/Photos"]
        XCTAssertEqual(FolderRank.order(paths, query: "clie"), ["/a/Clients", "/a/b/c/Clients 2", "/a/b/Old Clients", "/a/Reclient"])
    }
}
