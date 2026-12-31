#if canImport(CoreGraphics)
import CoreGraphics
#endif
import XCTest
@testable import SnapCore

private func R(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> CGRect { CGRect(x: x, y: y, width: w, height: h) }

final class SnapEngineTests: XCTestCase {
    let main = R(100, 100, 600, 500)

    func testFormsAndBreaksAtDifferentDistances() {
        var e = SnapEngine(bridgeDistance: 100)
        func at(_ d: CGFloat) -> SnapCandidate? { e.update(dragged: R(700 + d, 200, 300, 300), targets: [1: main]) }
        XCTAssertNil(at(110)); XCTAssertNotNil(at(99))
        XCTAssertNotNil(at(110)); XCTAssertNotNil(at(129))
        XCTAssertNil(at(131)); XCTAssertNil(at(110))
    }
    func testJitterAtTheThresholdNeverFlickers() {
        var e = SnapEngine(bridgeDistance: 100), changes = 0, was = false
        for i in 0..<200 {
            let on = e.update(dragged: R(800 + (i % 2 == 0 ? 3 : -3), 200, 300, 300), targets: [1: main]) != nil
            if on != was { changes += 1; was = on }
        }
        XCTAssertEqual(changes, 1)
    }
    func testStrengthRisesContinuouslyFromZero() {
        let e = SnapEngine(bridgeDistance: 100)
        XCTAssertEqual(e.strength(at: 130), 0); XCTAssertEqual(e.strength(at: 0), 1)
        var last = 1.1
        for d in stride(from: 0.0, through: 130, by: 1) {
            let s = e.strength(at: d)
            XCTAssertLessThan(s, last); XCTAssertLessThan(last - s, 0.12); last = s
        }
    }
    func testEdges() {
        var e = SnapEngine(bridgeDistance: 100)
        XCTAssertEqual(e.update(dragged: R(740, 200, 300, 300), targets: [1: main])?.edge, .right); e.reset()
        XCTAssertEqual(e.update(dragged: R(150, 630, 300, 300), targets: [1: main])?.edge, .bottom); e.reset()
        XCTAssertEqual(e.update(dragged: R(-250, 200, 300, 300), targets: [1: main])?.edge, .left); e.reset()
        XCTAssertNil(e.update(dragged: R(740, 590, 300, 300), targets: [1: main]), "edges barely face")
    }
    func testClosestTargetWinsAndNoTargetsMeansNone() {
        var e = SnapEngine(bridgeDistance: 100)
        XCTAssertEqual(e.update(dragged: R(780, 100, 200, 400), targets: [1: main, 2: R(1000, 100, 300, 400)])?.target, 2)
        XCTAssertNil(e.update(dragged: R(780, 100, 200, 400), targets: [:]))
    }
    func testCoveredFraction() {
        XCTAssertEqual(SnapEngine.coveredFraction(of: main, by: []), 0)
        XCTAssertEqual(SnapEngine.coveredFraction(of: main, by: [main]), 1)
        XCTAssertEqual(SnapEngine.coveredFraction(of: main, by: [R(100, 100, 300, 500)]), 0.5, accuracy: 0.01)
    }
}

final class BridgeTests: XCTestCase {
    let a = R(0, 0, 100, 400), b = R(150, 100, 100, 200)

    func testBulgesGrowThenMeet() throws {
        let weak = try XCTUnwrap(Bridge(from: a, to: b, strength: 0.25))
        XCTAssertEqual(weak.first.maxX, 112.5); XCTAssertEqual(weak.second.minX, 137.5)
        let joined = try XCTUnwrap(Bridge(from: a, to: b, strength: 0.5))
        XCTAssertEqual(joined.first.maxX, joined.second.minX)
        XCTAssertEqual(joined.first.midY, 200)
    }
    func testNeckFillsSharedEdgeWhenJoined() throws {
        let j = try XCTUnwrap(Bridge(from: a, to: b, strength: 1, join: 1))
        XCTAssertEqual(j.first.minY, 100); XCTAssertEqual(j.first.maxY, 300)
    }
    func testVerticalAndDirectionIndependent() throws {
        let c = R(0, 420, 100, 200)
        let v = try XCTUnwrap(Bridge(from: a, to: c, strength: 1))
        XCTAssertEqual(v.first.maxY, 410)
        XCTAssertEqual(v, Bridge(from: c, to: a, strength: 1))
        XCTAssertNil(Bridge(from: a, to: b, strength: 0))
    }
}

final class SnapGroupTests: XCTestCase {
    let visible = R(0, 25, 1440, 850)
    func pair() throws -> SnapGroup {
        try XCTUnwrap(SnapGroup(key: 1, frame: R(100, 100, 600, 500), gap: 10)
            .adding(2, size: CGSize(width: 300, height: 280), to: 1, edge: .right, visible: visible))
    }

    func testPairMatchesHeightAndLeavesTargetAlone() throws {
        let f = try pair().frames
        XCTAssertEqual(f[1], R(100, 100, 600, 500)); XCTAssertEqual(f[2], R(710, 100, 300, 500))
    }
    func testLeft() throws {
        let g = try XCTUnwrap(SnapGroup(key: 1, frame: R(700, 100, 600, 500), gap: 10)
            .adding(2, size: CGSize(width: 300, height: 280), to: 1, edge: .left, visible: visible))
        XCTAssertEqual(g.frames[2], R(390, 100, 300, 500)); XCTAssertEqual(g.frames[1], R(700, 100, 600, 500))
    }
    func testMainPlusStack() throws {
        let g = try XCTUnwrap(pair().adding(3, size: CGSize(width: 400, height: 300), to: 2, edge: .bottom, visible: visible))
        XCTAssertEqual(g.frames[1], R(100, 100, 600, 500))
        XCTAssertEqual(g.frames[2], R(710, 100, 300, 245)); XCTAssertEqual(g.frames[3], R(710, 355, 300, 245))
        XCTAssertEqual(g.openEdges(of: 3), [.right, .bottom]); XCTAssertEqual(g.openEdges(of: 1), [.left, .top, .bottom])
        XCTAssertEqual(g.dividers.count, 2)
    }
    func testColumnDividerResizesEveryWindow() throws {
        let g = try XCTUnwrap(pair().adding(3, size: CGSize(width: 400, height: 300), to: 2, edge: .bottom, visible: visible))
        let m = g.moving(.column(0), by: 50)
        XCTAssertEqual(m.frames[1]?.width, 650)
        XCTAssertEqual(m.frames[2]?.width, 250); XCTAssertEqual(m.frames[3]?.width, 250)
        XCTAssertEqual(m.rect, g.rect)
        XCTAssertEqual(g.moving(.column(0), by: 5000).frames[2]?.width, 160)
        XCTAssertEqual(g.moving(.column(0), by: 5000, minimums: [3: CGSize(width: 220, height: 0)]).frames[2]?.width, 220)
        XCTAssertEqual(g.moving(.row(column: 1, row: 0), by: -45).frames[2]?.height, 200)
    }
    func testSlidesGroupToMakeRoomAndRefusesWhenImpossible() throws {
        let g = try XCTUnwrap(SnapGroup(key: 1, frame: R(800, 100, 600, 500), gap: 10)
            .adding(2, size: CGSize(width: 300, height: 280), to: 1, edge: .right, visible: visible))
        XCTAssertEqual(g.frames[2]?.maxX, 1440)
        XCTAssertNil(SnapGroup(key: 1, frame: R(0, 100, 1400, 500), gap: 10)
            .adding(2, size: CGSize(width: 300, height: 280), to: 1, edge: .right, visible: visible))
    }
    func testFittingMakesRoomForMinimumSizes() throws {
        let g = try pair().fitting(minimums: [2: CGSize(width: 400, height: 0)], visible: visible)
        XCTAssertEqual(g.frames[1], R(100, 100, 600, 500)); XCTAssertEqual(g.frames[2], R(710, 100, 400, 500))
    }
    func testNeighbours() throws {
        let g = try XCTUnwrap(pair().adding(3, size: CGSize(width: 400, height: 300), to: 2, edge: .bottom, visible: visible))
        XCTAssertEqual(Set(g.neighbours.map { "\($0)-\($1)" }), ["1-2", "1-3", "2-3"])
    }
    func testDirectResizeMovesDividersAndOuterEdges() throws {
        let inner = try pair().resized(1, to: R(100, 100, 640, 500))
        XCTAssertEqual(inner.frames[1], R(100, 100, 640, 500)); XCTAssertEqual(inner.frames[2], R(750, 100, 260, 500))
        let outer = try pair().resized(2, to: R(710, 100, 340, 540))
        XCTAssertEqual(outer.frames[1], R(100, 100, 600, 540)); XCTAssertEqual(outer.frames[2], R(710, 100, 340, 540))
        let left = try pair().resized(1, to: R(60, 100, 640, 500))
        XCTAssertEqual(left.frames[1], R(60, 100, 640, 500)); XCTAssertEqual(left.frames[2], R(710, 100, 300, 500))
    }
    func testRemoving() throws {
        let g = try XCTUnwrap(pair().adding(3, size: CGSize(width: 400, height: 300), to: 2, edge: .bottom, visible: visible))
        XCTAssertEqual(g.removing(3)?.frames[2], R(710, 100, 300, 500))
        let withoutMain = try XCTUnwrap(g.removing(1))
        XCTAssertEqual(withoutMain.frames[2], g.frames[2])
        XCTAssertNil(try pair().removing(1))
    }

    func testCornerRadiusIsMeasuredFromTransparency() {
        for radius in [0.0, 10, 16, 26] {
            for scale in [1.0, 2.0] {
                let side = Int(40 * scale), r = radius * scale
                let alpha: [UInt8] = (0..<side * side).map { i in
                    // Antialiased coverage from a 4x4 grid in each pixel.
                    var inside = 0
                    for s in 0..<16 {
                        let x = Double(i % side) + (Double(s % 4) + 0.5) / 4, y = Double(i / side) + (Double(s / 4) + 0.5) / 4
                        if x >= r || y >= r || hypot(r - x, r - y) <= r { inside += 1 }
                    }
                    return UInt8(inside * 255 / 16)
                }
                XCTAssertEqual(CornerRadius.measured(alpha: alpha, scale: scale), radius, accuracy: 0.4)
            }
        }
    }

    func testWindowDroppedOverLowerHalfOfAGroupedWindowStacks() {
        var engine = SnapEngine(bridgeDistance: 110)
        // Measured on a Mac: a 349 pt tall window can't be dragged lower than y 691 on a 1080 pt display.
        let target = CGRect(x: 892, y: 99, width: 576, height: 699)
        let dragged = CGRect(x: 906, y: 691, width: 541, height: 349)
        XCTAssertNil(engine.update(dragged: dragged, targets: [1: target]))
        XCTAssertEqual(engine.update(dragged: dragged, targets: [1: target], stackable: [1])?.edge, .bottom)
        engine.reset()
        XCTAssertNil(engine.update(dragged: dragged.offsetBy(dx: 0, dy: -400), targets: [1: target], stackable: [1]))
    }
}
