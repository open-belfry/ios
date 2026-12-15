import XCTest
@testable import BelfryCore

/// MSG-108: one row, one height, each picture its own shape.
final class PictureRowTests: XCTestCase {
    func testOwnShapeAtOneHeight() {
        // four screenshots of a website: landscape, portrait, square, wide
        let w = PictureRow.widths([(1280, 720), (720, 1280), (800, 800), (1600, 800)], height: 160)
        XCTAssertEqual(w, [284, 90, 160, 320])
    }

    func testUnknownDimIsFourByThree() {
        XCTAssertEqual(PictureRow.widths([(nil, nil), (0, 10), (10, 0)], height: 150), [200, 200, 200])
    }

    func testExtremesBounded() {
        XCTAssertEqual(PictureRow.ratio(w: 6000, h: 500), 3.0)
        XCTAssertEqual(PictureRow.ratio(w: 500, h: 6000), 0.4)
    }

    func testTotalAndScroll() {
        let w = PictureRow.widths([(1280, 720), (1280, 720), (1280, 720)], height: 160)
        XCTAssertEqual(PictureRow.total(w, gap: 4), 284 * 3 + 8)
        XCTAssertEqual(PictureRow.total([], gap: 4), 0)
        XCTAssertEqual(PictureRow.total([100], gap: 4), 100)
    }

    func testDimString() {
        XCTAssertEqual(PictureRow.dim("1280x720").w, 1280)
        XCTAssertEqual(PictureRow.dim("1280x720").h, 720)
        XCTAssertNil(PictureRow.dim("x720").w)
        XCTAssertNil(PictureRow.dim(nil).w)
        XCTAssertNil(PictureRow.dim("0x5").w)
    }
}
