import XCTest
@testable import SnapCore
#if canImport(CoreGraphics)
import CoreGraphics
#endif

final class EditToolTests: XCTestCase {
    func testToolsFitTheFiles() {
        XCTAssertTrue(EditTool.available(for: .photo, count: 1).contains(.crop))
        XCTAssertFalse(EditTool.available(for: .photo, count: 1).contains(.collage))
        XCTAssertTrue(EditTool.available(for: .photo, count: 3).contains(.collage))
        XCTAssertFalse(EditTool.available(for: .photo, count: 3).contains(.crop))
        XCTAssertEqual(EditTool.available(for: .other, count: 1), [.share, .rename, .duplicate, .zip, .copyPath])
        XCTAssertFalse(EditTool.available(for: .zip, count: 1).contains(.zip))
        XCTAssertEqual(EditTool.order([.smaller, .convert, .crop], lastUsed: .crop), [.crop, .smaller, .convert])
        XCTAssertEqual(EditTool.order([.smaller], lastUsed: .sign), [.smaller])
    }

    func testPageRanges() {
        XCTAssertEqual(PageRanges.parse("1-3, 5", count: 9), [1, 2, 3, 5])
        XCTAssertEqual(PageRanges.parse("8-", count: 9), [8, 9])
        XCTAssertEqual(PageRanges.parse("-2", count: 9), [1, 2])
        for bad in ["", "0", "10", "3-1", "a", "1-2-3"] { XCTAssertNil(PageRanges.parse(bad, count: 9), bad) }
    }

    func testCropKeepsItsShapeInsideThePicture() {
        var c = CropBox(picture: CGSize(width: 4000, height: 3000))
        c.setRatio(1)
        XCTAssertEqual(c.pixels(), CGRect(x: 500, y: 0, width: 3000, height: 3000))
        c.drag(left: false, top: false, to: CGPoint(x: 0.5, y: 0.2))
        XCTAssertEqual(c.pixels().width, c.pixels().height, accuracy: 1)
        c.drag(left: false, top: false, to: CGPoint(x: 9, y: 9))
        XCTAssertLessThanOrEqual(c.rect.maxX, 1.0001); XCTAssertLessThanOrEqual(c.rect.maxY, 1.0001)
        c.move(by: CGPoint(x: -5, y: 5))
        XCTAssertEqual(c.rect.minX, 0); XCTAssertLessThanOrEqual(c.rect.maxY, 1.0001)
        c.setRatio(nil)
        c.drag(left: true, top: true, to: CGPoint(x: 0.99, y: 0.99))
        XCTAssertGreaterThan(c.rect.width, 0)
        var v = CropBox(picture: CGSize(width: 1919, height: 1081)); v.setRatio(16.0 / 9)
        let p = v.pixels(even: true)
        XCTAssertEqual(p.width.truncatingRemainder(dividingBy: 2), 0); XCTAssertEqual(p.height.truncatingRemainder(dividingBy: 2), 0)
    }

    func testFindsNumbersAndAddressesToCover() {
        let text = "Quote 12 for ama@example.com, call +44 20 7946 0958 or (555) 010-7788. IBAN DE89 3704 0044 0532 0130 00. Due 2026-12-31, total 1,250.00."
        let found = Sensitive.ranges(in: text).map { String(text[$0]) }
        XCTAssertTrue(found.contains("ama@example.com"), "\(found)")
        XCTAssertTrue(found.contains { $0.contains("7946") }, "\(found)")
        XCTAssertTrue(found.contains { $0.contains("7788") }, "\(found)")
        XCTAssertTrue(found.contains { $0.hasPrefix("DE89") }, "\(found)")
        XCTAssertFalse(found.contains { $0.contains("2026") || $0.contains("1,250") || $0 == "12" }, "\(found)")
    }

    func testCollageFillsTheSheetWithoutOverlap() {
        for n in 1...9 {
            for row in [true, false] {
                let size = CGSize(width: 1200, height: 900), cells = Collage.cells(count: n, row: row, size: size, gap: 10)
                XCTAssertEqual(cells.count, n)
                for (i, c) in cells.enumerated() {
                    XCTAssertTrue(CGRect(origin: .zero, size: size).contains(c))
                    XCTAssertFalse(cells[..<i].contains { $0.intersects(c) })
                }
            }
        }
    }
}
