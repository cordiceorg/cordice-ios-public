import XCTest
@testable import CordiceKit

/// Same cases as cordice-web/src/api/__tests__ (pts.ts) and the server's pts.rs.
final class PtsTrackerTests: XCTestCase {
    func testInOrderUpdatesApply() {
        var t = PtsTracker<String>(pts: 10)
        XCTAssertEqual(t.push(pts: 11, count: 1, item: "a", now: 0), ["a"])
        XCTAssertEqual(t.push(pts: 12, count: 1, item: "b", now: 0), ["b"])
        XCTAssertEqual(t.pts, 12)
        XCTAssertFalse(t.hasGap)
    }

    func testDuplicatesAreDropped() {
        var t = PtsTracker<String>(pts: 10)
        _ = t.push(pts: 11, count: 1, item: "a", now: 0)
        XCTAssertEqual(t.push(pts: 11, count: 1, item: "a", now: 0), [])
        XCTAssertEqual(t.push(pts: 9, count: 1, item: "old", now: 0), [])
        XCTAssertEqual(t.pts, 11)
    }

    func testUnsequencedPassThrough() {
        var t = PtsTracker<String>(pts: 10)
        XCTAssertEqual(t.push(pts: 0, count: 0, item: "typing", now: 0), ["typing"])
        XCTAssertEqual(t.pts, 10)
    }

    func testReorderedPushesFillTheGap() {
        var t = PtsTracker<String>(pts: 10)
        XCTAssertEqual(t.push(pts: 12, count: 1, item: "b", now: 0), [])
        XCTAssertTrue(t.hasGap)
        XCTAssertEqual(t.push(pts: 13, count: 1, item: "c", now: 0.1), [])
        XCTAssertEqual(t.push(pts: 11, count: 1, item: "a", now: 0.2), ["a", "b", "c"])
        XCTAssertEqual(t.pts, 13)
        XCTAssertFalse(t.hasGap)
    }

    func testGapNeedsDifferenceAfterWait() {
        var t = PtsTracker<String>(pts: 10)
        _ = t.push(pts: 12, count: 1, item: "b", now: 100)
        XCTAssertFalse(t.needsDifference(now: 100.2))
        XCTAssertTrue(t.needsDifference(now: 100.5))
    }

    func testResetAfterDifferenceDrainsWhatFollows() {
        var t = PtsTracker<String>(pts: 10)
        _ = t.push(pts: 12, count: 1, item: "b", now: 0)
        _ = t.push(pts: 15, count: 1, item: "e", now: 0)
        // getDifference returned everything up to 13 (covering "b"); 14 is still missing.
        XCTAssertEqual(t.reset(to: 13, now: 1), [])
        XCTAssertEqual(t.pts, 13)
        XCTAssertTrue(t.hasGap)
        XCTAssertEqual(t.reset(to: 14, now: 2), ["e"])
        XCTAssertEqual(t.pts, 15)
        XCTAssertFalse(t.hasGap)
    }

    func testResetNeverMovesBackwards() {
        var t = PtsTracker<String>(pts: 20)
        XCTAssertEqual(t.reset(to: 5, now: 0), [])
        XCTAssertEqual(t.pts, 20)
    }
}
