import XCTest
@testable import BelfryCore

/// EV-121: the row of days decides what the calendar's list begins with.
final class CalendarDaysTests: XCTestCase {
    private var cal: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "Europe/Brussels")!; return c }
    private func t(_ m: Int, _ d: Int, _ h: Int = 0) -> Int {
        Int(cal.date(from: DateComponents(year: 2026, month: m, day: d, hour: h))!.timeIntervalSince1970)
    }
    private func item(_ k: String, _ a: Int, _ b: Int) -> CalendarDays.Item { .init(key: k, start: a, end: b) }

    func testEveryDayHasItsDateAndWhatIsOverGoes() {
        let c = CalendarDays(calendar: cal, now: t(6, 10, 12))
        let l = [item("over", t(6, 10, 8), t(6, 10, 9)), item("running", t(6, 9, 20), t(6, 10, 14)), item("fri", t(6, 12, 10), t(6, 12, 11)),
                 item("fri2", t(6, 12, 18), t(6, 12, 19)), item("later", t(9, 1, 10), t(9, 1, 11))]
        let p = c.parts(l, from: c.today)
        XCTAssertEqual(p.map(\.day), [c.today, t(6, 12), t(9, 1)])
        XCTAssertEqual(p.map(\.keys), [["running"], ["fri", "fri2"], ["later"]])
    }

    func testMovedBackWhatStillRunsStandsUnderTheFirstDay() {
        let c = CalendarDays(calendar: cal, now: t(6, 10, 12))
        let l = [item("before", t(6, 5, 8), t(6, 5, 9)), item("long", t(6, 6, 8), t(6, 7, 9)), item("mon", t(6, 8, 8), t(6, 8, 9)), item("mon2", t(6, 8, 10), t(6, 8, 11))]
        let p = c.parts(l, from: t(6, 7))
        XCTAssertEqual(p.map(\.day), [t(6, 7), t(6, 8)])
        XCTAssertEqual(p.map(\.keys), [["long"], ["mon", "mon2"]])
    }

    func testTheChosenDayIsThereWithNothingOnIt() {
        let c = CalendarDays(calendar: cal, now: t(6, 10, 12))
        let l = [item("later", t(6, 22, 10), t(6, 22, 11))]
        XCTAssertEqual(c.parts(l, from: t(6, 18)).map(\.keys), [[], ["later"]])
        XCTAssertEqual(c.parts([], from: c.today).map(\.day), [c.today])
        // an invitation without an answer stands with its day, and only when that day is the chosen one
        let inv = [item("inv", t(6, 18, 9), t(6, 18, 10))]
        XCTAssertEqual(c.parts(l, invited: inv, from: t(6, 18))[0].keys, ["inv"])
        XCTAssertFalse(c.parts(l, invited: inv, from: t(6, 17)).contains { $0.keys.contains("inv") })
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
