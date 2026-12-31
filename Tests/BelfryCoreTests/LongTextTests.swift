import XCTest
@testable import BelfryCore

/// MSG-92 (30 Dec 2026): the cases a message's shortening is judged by, as the web's lib/fold.ts counts them.
final class LongTextTests: XCTestCase {
    private func lines(_ n: Int, _ s: String = "word") -> String { Array(repeating: s, count: n).joined(separator: "\n") }

    func testTenLinesShowWhole() {
        XCTAssertNil(LongText.shorten(lines(10)))
        XCTAssertNil(LongText.shorten(String(repeating: "a", count: 400)))
        XCTAssertNil(LongText.shorten(lines(10) + "\n\n\n"), "empty lines at the end are no lines")
    }

    func testItBreaksAtTheLastEmptyLineOfTheFirstTen() throws {
        let s = try XCTUnwrap(LongText.shorten(lines(3) + "\n\n" + lines(4, "second") + "\n\n" + lines(6, "third")))
        XCTAssertFalse(s.cut)
        XCTAssertEqual(s.head, lines(3) + "\n\n" + lines(4, "second"))
    }

    func testWithoutOneItIsCutAfterEight() throws {
        for t in [lines(11), String(repeating: "a", count: 401), "Hello\n\n" + lines(12), lines(10) + "\n\n" + lines(3)] {
            let s = try XCTUnwrap(LongText.shorten(t))
            XCTAssertEqual(s.cut, !t.hasPrefix(lines(10) + "\n\n"), t)
        }
    }

    func testNeverInsideCode() throws {
        let s = try XCTUnwrap(LongText.shorten("Two\nlines\n```\na\n\nb\n```\n" + lines(8)))
        XCTAssertTrue(s.cut, "the only empty line stands in the code")
    }

    func testALongLinkCountsAsWhatItShows() {
        let link = "https://example.org/" + String(repeating: "x", count: 300)
        XCTAssertNil(LongText.shorten(lines(9) + "\n" + link))
    }
}
