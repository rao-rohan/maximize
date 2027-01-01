import XCTest
@testable import SnapCore

final class HandMotionTests: XCTestCase {
    private let start = CGRect(x: 100, y: 100, width: 600, height: 400)

    func testMoveAndResize() {
        XCTAssertNil(HandMotion(from: start, to: start.offsetBy(dx: 2, dy: 1)))
        XCTAssertEqual(HandMotion(from: start, to: start.offsetBy(dx: 0, dy: 9)), .moving)
        // The right edge, the left edge, a corner, and a corner with Option held.
        XCTAssertEqual(HandMotion(from: start, to: CGRect(x: 100, y: 100, width: 640, height: 400)), .resizing)
        XCTAssertEqual(HandMotion(from: start, to: CGRect(x: 60, y: 100, width: 640, height: 400)), .resizing)
        XCTAssertEqual(HandMotion(from: start, to: CGRect(x: 60, y: 80, width: 640, height: 420)), .resizing)
        XCTAssertEqual(HandMotion(from: start, to: CGRect(x: 80, y: 90, width: 640, height: 420)), .resizing)
    }

    func testWindowDraggedOffATileIsMoving() {
        let tile = CGRect(x: 0, y: 30, width: 960, height: 1000)
        XCTAssertEqual(HandMotion(from: tile, to: CGRect(x: 300, y: 42, width: 600, height: 400)), .moving)
        // Straight sideways, so the top stays where it was.
        XCTAssertEqual(HandMotion(from: tile, to: CGRect(x: 250, y: 30, width: 600, height: 400)), .moving)
    }

    func testDrift() {
        let placed: [WindowKey: CGRect] = [1: start, 2: start.offsetBy(dx: 610, dy: 0)]
        XCTAssertEqual(GroupDrift(placed: placed, now: placed), .none)
        // Rounded to whole characters.
        XCTAssertEqual(GroupDrift(placed: placed, now: [1: start, 2: CGRect(x: 710, y: 100, width: 583, height: 391)]), .none)
        XCTAssertEqual(GroupDrift(placed: placed, now: [1: start, 2: CGRect(x: 960, y: 30, width: 960, height: 1000)]), .apart([2]))
        XCTAssertEqual(GroupDrift(placed: placed, now: placed.mapValues { $0.offsetBy(dx: -900, dy: 50) }), .together(dx: -900, dy: 50))
        // One that isn't on screen can't say where the group went.
        XCTAssertEqual(GroupDrift(placed: placed, now: [2: start]), .apart([2]))
    }

    func testTakingOut() {
        XCTAssertFalse(TakingOut.isOut(from: start, to: start.offsetBy(dx: 30, dy: 30)))
        XCTAssertTrue(TakingOut.isOut(from: start, to: start.offsetBy(dx: 300, dy: 0)))
    }

    func testEdgeOfDisplay() {
        let second = CGRect(x: 1920, y: 0, width: 1280, height: 800)
        XCTAssertTrue(ScreenSpace.isAtEdge(CGPoint(x: 1920, y: 300), of: second))
        XCTAssertTrue(ScreenSpace.isAtEdge(CGPoint(x: 3199, y: 300), of: second))
        XCTAssertFalse(ScreenSpace.isAtEdge(CGPoint(x: 2000, y: 20), of: second))
    }

    func testBroughtOntoOneDisplay() throws {
        let visible = CGRect(x: 1920, y: 25, width: 1280, height: 700)
        let group = try XCTUnwrap(SnapGroup(key: 1, frame: CGRect(x: 1500, y: 600, width: 800, height: 600), gap: 10)
            .adding(2, size: CGSize(width: 800, height: 600), to: 1, edge: .right, visible: CGRect(x: 0, y: 0, width: 4000, height: 2000)))
        let brought = group.brought(into: visible)
        XCTAssertTrue(visible.contains(brought.rect))
        XCTAssertEqual(brought.rect.width, 1280, accuracy: 0.01)
        let a = try XCTUnwrap(brought.frames[1]), b = try XCTUnwrap(brought.frames[2])
        XCTAssertEqual(a.width, b.width, accuracy: 0.01)
        XCTAssertEqual(b.minX - a.maxX, 10, accuracy: 0.01)
        // One that fits keeps its size.
        XCTAssertEqual(SnapGroup(key: 1, frame: CGRect(x: 1800, y: 90, width: 500, height: 300), gap: 10).brought(into: visible).rect, CGRect(x: 1920, y: 90, width: 500, height: 300))
    }
}
