import XCTest
@testable import BelfryCore

/// EV-121: the row of days decides what the calendar's list begins with.
final class CalendarDaysTests: XCTestCase {
    private var cal: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "Europe/Brussels")!; return c }
    private func t(_ m: Int, _ d: Int, _ h: Int = 0) -> Int {
        Int(cal.date(from: DateComponents(year: 2026, month: m, day: d, hour: h))!.timeIntervalSince1970)
    }
    private func item(_ k: String, _ a: Int, _ b: Int) -> CalendarDays.Item { .init(key: k, start: a, end: b) }

    func testFromTodayWhatIsOverGoes() {
        let c = CalendarDays(calendar: cal, now: t(6, 10, 12))   // a Wednesday
        let l = [item("over", t(6, 10, 8), t(6, 10, 9)), item("running", t(6, 9, 20), t(6, 10, 14)), item("fri", t(6, 12, 10), t(6, 12, 11)),
                 item("next", t(6, 15, 10), t(6, 15, 11)), item("later", t(6, 22, 10), t(6, 22, 11))]
        let p = c.parts(l, from: c.today, picked: false)
        XCTAssertEqual(p.map(\.heading), [.today, .thisWeek, .nextWeek, .later])
        XCTAssertEqual(p.map(\.keys), [["running"], ["fri"], ["next"], ["later"]])
    }

    func testMovedBackEachDayHasItsHeadingAndTheListHasNoEnd() {
        let c = CalendarDays(calendar: cal, now: t(6, 10, 12))
        let l = [item("before", t(6, 5, 8), t(6, 5, 9)), item("long", t(6, 6, 8), t(6, 7, 9)), item("mon", t(6, 8, 8), t(6, 8, 9)),
                 item("mon2", t(6, 8, 10), t(6, 8, 11)), item("later", t(9, 1, 10), t(9, 1, 11))]
        let p = c.parts(l, from: t(6, 7), picked: false)
        XCTAssertEqual(p.map(\.heading), [.day(t(6, 7)), .day(t(6, 8)), .later])
        XCTAssertEqual(p.map(\.keys), [["long"], ["mon", "mon2"], ["later"]])
    }

    func testATappedDayIsThereWithNothingOnIt() {
        let c = CalendarDays(calendar: cal, now: t(6, 10, 12))
        let l = [item("later", t(6, 22, 10), t(6, 22, 11))]
        let p = c.parts(l, from: t(6, 18), picked: true)
        XCTAssertEqual(p.map(\.heading), [.day(t(6, 18)), .later])
        XCTAssertEqual(p[0].keys, [])
        XCTAssertTrue(p[0].picked)
        // an invitation without an answer stands with its day, and only when that day is tapped
        let inv = [item("inv", t(6, 18, 9), t(6, 18, 10))]
        XCTAssertEqual(c.parts(l, invited: inv, from: t(6, 18), picked: true)[0].keys, ["inv"])
        XCTAssertFalse(c.parts(l, invited: inv, from: t(6, 18), picked: false).contains { $0.keys.contains("inv") })
    }

    func testTodayTappedIsNotThereTwice() {
        let c = CalendarDays(calendar: cal, now: t(6, 10, 12))
        let p = c.parts([item("a", t(6, 10, 18), t(6, 10, 19))], from: c.today, picked: true)
        XCTAssertEqual(p.map(\.heading), [.today])
        XCTAssertEqual(p[0].keys, ["a"])
    }

    func testDaysOfAnEventAndTheRowOverTheClockChange() {
        let c = CalendarDays(calendar: cal, now: t(6, 10, 12))
        XCTAssertEqual(c.days(item("a", t(6, 10, 18), t(6, 12, 0))), [t(6, 10), t(6, 11)])
        XCTAssertEqual(c.days(item("b", t(10, 24, 18), t(10, 26, 9))), [t(10, 24), t(10, 25), t(10, 26)])
        XCTAssertEqual(c.row.count, CalendarDays.back + 1 + CalendarDays.ahead)
        XCTAssertEqual(c.row[CalendarDays.back], c.today)
        XCTAssertTrue(c.row.contains(t(10, 26)))
    }
}
