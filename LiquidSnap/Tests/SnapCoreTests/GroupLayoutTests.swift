import XCTest
@testable import SnapCore
#if canImport(CoreGraphics)
import CoreGraphics
#endif

final class GroupLayoutTests: XCTestCase {
    private let visible = CGRect(x: 0, y: 25, width: 1920, height: 975)

    private func group(_ n: Int) throws -> SnapGroup {
        try XCTUnwrap(SnapGroup(columns: (1...n).map { .init(cells: [.init(key: WindowKey($0), weight: 1)], weight: 1) },
                                rect: CGRect(x: 100, y: 100, width: 1500, height: 800), gap: 10))
    }

    private func assertTiles(_ g: SnapGroup, _ line: UInt = #line) {
        let f = Array(g.frames.values)
        for (i, a) in f.enumerated() {
            XCTAssertTrue(g.rect.insetBy(dx: -0.5, dy: -0.5).contains(a), line: line)
            XCTAssertFalse(f[..<i].contains { $0.intersects(a) }, line: line)
        }
        let area = f.reduce(0) { $0 + $1.width * $1.height }
        XCTAssertGreaterThan(area, g.rect.width * g.rect.height * 0.95, line: line)
    }

    func testEveryLayoutTilesTheSameArea() throws {
        for n in 2...6 {
            let g = try group(n)
            for layout in SnapGroup.Layout.allCases {
                guard let a = g.arranged(layout, big: 2) else {
                    XCTAssertTrue(n == 2 && [.mainStack, .bento].contains(layout) || n == 6, "\(layout) \(n)"); continue
                }
                XCTAssertEqual(Set(a.keys), Set(g.keys)); XCTAssertEqual(a.rect, g.rect)
                assertTiles(a)
            }
        }
    }

    func testBigWindowGetsTheLargestPlaceAndTwoMakeRows() throws {
        for layout in [SnapGroup.Layout.mainStack, .bento] {
            let f = try XCTUnwrap(try group(4).arranged(layout, big: 3)).frames
            let areas = f.mapValues { $0.width * $0.height }
            XCTAssertEqual(areas.max { $0.value < $1.value }?.key, 3)
        }
        let rows = try XCTUnwrap(try group(2).arranged(.grid, big: 1)).frames
        XCTAssertEqual(rows[1]?.minX, rows[2]?.minX)
        XCTAssertNotEqual(rows[1]?.minY, rows[2]?.minY)
    }

    func testLayoutThatWouldBreakAMinimumIsNotOffered() throws {
        XCTAssertNil(try group(4).arranged(.columns, big: 1, minimums: [2: CGSize(width: 500, height: 200)]))
        XCTAssertNotNil(try group(4).arranged(.grid, big: 1, minimums: [2: CGSize(width: 500, height: 200)]))
    }

    func testStretchingKeepsSharesAndStopsAtMinimums() throws {
        let g = try group(3)
        let wide = g.stretching([.right, .bottom], by: CGPoint(x: 200, y: 50), visible: visible)
        XCTAssertEqual(wide.rect, CGRect(x: 100, y: 100, width: 1700, height: 850))
        let w = wide.frames.values.map(\.width)
        XCTAssertLessThan((w.max() ?? 0) - (w.min() ?? 0), 2)
        let small = g.stretching(.left, by: CGPoint(x: 5000, y: 0), minimums: [1: CGSize(width: 300, height: 100)], visible: visible)
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(small.frames[1]).width, 299)
        XCTAssertEqual(small.rect.maxX, g.rect.maxX)
        XCTAssertEqual(g.stretching(.right, by: CGPoint(x: 5000, y: 0), visible: visible).rect.maxX, visible.maxX)
    }

    func testAMuchNearerWindowTakesABridgeOver() {
        var e = SnapEngine(bridgeDistance: 120)
        let below = CGRect(x: 1060, y: 600, width: 700, height: 340), beside = CGRect(x: 180, y: 120, width: 560, height: 480)
        let targets: [WindowKey: CGRect] = [1: below, 2: beside]
        func at(_ x: CGFloat, _ y: CGFloat) -> CGRect { CGRect(x: x, y: y, width: 560, height: 330) }
        XCTAssertEqual(e.update(dragged: at(1100, 200), targets: targets)?.target, 1)
        // 110 points from the one it began with, 70 from the other: not enough to change.
        XCTAssertEqual(e.update(dragged: at(810, 160), targets: targets)?.target, 1)
        // 130 from one, 30 from the other.
        XCTAssertEqual(e.update(dragged: at(770, 140), targets: targets), SnapCandidate(target: 2, edge: .right, distance: 30))
        // And it doesn't jump back a moment later.
        XCTAssertEqual(e.update(dragged: at(800, 155), targets: targets)?.target, 2)
    }

    func testDroppingAbove() throws {
        var e = SnapEngine(bridgeDistance: 100)
        let main = CGRect(x: 100, y: 500, width: 600, height: 400)
        XCTAssertEqual(e.update(dragged: CGRect(x: 120, y: 140, width: 500, height: 300), targets: [1: main])?.edge, .top)
        let single = SnapGroup(key: 1, frame: main, gap: 10)
        let grown = try XCTUnwrap(single.adding(2, size: CGSize(width: 500, height: 300), to: 1, edge: .top, visible: visible))
        XCTAssertEqual(grown.frames[2], CGRect(x: 100, y: 190, width: 600, height: 300))
        XCTAssertEqual(grown.frames[1], main)
        let g = try XCTUnwrap(try group(2).adding(3, size: CGSize(width: 500, height: 300), to: 1, edge: .top, visible: visible))
        let f = g.frames
        XCTAssertLessThan(try XCTUnwrap(f[3]).minY, try XCTUnwrap(f[1]).minY)
        XCTAssertEqual(f[1]?.maxY, f[2]?.maxY)
    }

    func testSavedFrameRoundTripsAndClosesUpOverMissingApps() throws {
        let g = try XCTUnwrap(try group(3).arranged(.mainStack, big: 1))
        let apps: [WindowKey: (bundleID: String, name: String)] = [1: ("a", "A"), 2: ("b", "B"), 3: ("c", "C")]
        let saved = SavedFrame(name: "Morning", group: g, visible: visible, apps: apps)
        let read = try JSONDecoder().decode(SavedFrame.self, from: JSONEncoder().encode(saved))
        XCTAssertEqual(read, saved)
        let back = try XCTUnwrap(read.group(windows: [11, 12, 13], visible: visible, gap: 10))
        XCTAssertEqual(back.frames[11], g.frames[1])
        XCTAssertEqual(back.frames[13], g.frames[3])
        let short = try XCTUnwrap(read.group(windows: [11, nil, 13], visible: visible, gap: 10))
        XCTAssertEqual(short.keys, [11, 13])
        assertTiles(short)
        XCTAssertNil(read.group(windows: [nil, nil, nil], visible: visible, gap: 10))
        // Another display: still inside it.
        let laptop = CGRect(x: 0, y: 30, width: 1280, height: 700)
        XCTAssertTrue(laptop.contains(try XCTUnwrap(read.group(windows: [1, 2, 3], visible: laptop, gap: 10)).rect))
    }

    func testQuickPullFreesAndSlowMoveDoesNot() {
        var fast = PullDetector()
        XCTAssertNil(fast.update(distance: 5, at: 0))
        XCTAssertNil(fast.update(distance: 60, at: 0.03))
        XCTAssertEqual(fast.update(distance: 160, at: 0.08), true)
        var slow = PullDetector()
        XCTAssertNil(slow.update(distance: 5, at: 0))
        XCTAssertNil(slow.update(distance: 40, at: 0.1))
        XCTAssertEqual(slow.update(distance: 90, at: 0.2), false)
    }

    func testAutomaticLimit() {
        XCTAssertEqual(JoinLimit.automatic(width: 1440), 4)
        XCTAssertGreaterThan(JoinLimit.automatic(width: 2560), 5)
    }
}
