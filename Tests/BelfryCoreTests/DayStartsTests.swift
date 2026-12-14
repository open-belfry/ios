import Foundation
import XCTest
@testable import BelfryCore

/// MSG-107: a date line before the first message and wherever the day changes.
final class DayStartsTests: XCTestCase {
    func testTheFirstRowAndEachNewDay() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Europe/Brussels")!
        // 2026-12-13 23:30 and 23:59 Brussels, 2026-12-14 00:01, then 2026-12-16 09:00
        let a = 1_797_201_000, b = a + 29 * 60, c = a + 31 * 60, d = a + 2 * 86400 + 9 * 3600
        let starts = DayStarts.of([("a", a), ("b", b), ("c", c), ("d", d)], calendar: cal)
        XCTAssertEqual(starts, ["a", "c", "d"])
        XCTAssertEqual(DayStarts.of([], calendar: cal), [])
        // the same moments read in UTC split elsewhere: the phone's own zone decides
        var utc = Calendar(identifier: .gregorian); utc.timeZone = TimeZone(identifier: "UTC")!
        XCTAssertEqual(DayStarts.of([("a", a), ("b", b), ("c", c)], calendar: utc), ["a"])
    }
}
