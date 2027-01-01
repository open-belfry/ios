import Foundation

// The row of days over the calendar (EV-121; web lib/days.ts, ui/DayLine.tsx, ui/Places.tsx): the
// chosen day (tapped, or the first one on show once the row was moved) says from when the list below
// begins, and the list has no end. That day has its heading also with nothing on it. Rules only; the row itself is the app's (DayRow).

public struct CalendarDays {
    public static let back = 90, ahead = 365

    /// What the list needs of an event: its key, its start and when it is over (unix seconds).
    public struct Item: Equatable, Sendable {
        public let key: String, start: Int, end: Int
        public init(key: String, start: Int, end: Int) { self.key = key; self.start = start; self.end = end }
    }

    public struct Part: Equatable, Sendable {
        /// Its midnight.
        public let day: Int
        public internal(set) var keys: [String]
    }

    let cal: Calendar
    let now: Int
    public let today: Int

    public init(calendar: Calendar, now: Int) {
        var c = calendar
        c.firstWeekday = 2   // weeks begin on Monday, as in the web
        cal = c
        self.now = now
        today = Int(c.startOfDay(for: Date(timeIntervalSince1970: TimeInterval(now))).timeIntervalSince1970)
    }

    /// The midnight of T's day, DAYS later (a day is not always 24 hours).
    public func midnight(_ t: Int, _ days: Int = 0) -> Int {
        let d = cal.startOfDay(for: Date(timeIntervalSince1970: TimeInterval(t)))
        return Int((cal.date(byAdding: .day, value: days, to: d) ?? d).timeIntervalSince1970)
    }

    /// Every day of the row, as midnights.
    public var row: [Int] { (-CalendarDays.back...CalendarDays.ahead).map { midnight(today, $0) } }

    /// The days something is on (at most 60), for the marks.
    public func days(_ x: Item) -> [Int] {
        var out = [midnight(x.start)]
        while out.count < 60 {
            let next = midnight(out[0], out.count)
            if next >= x.end { break }
            out.append(next)
        }
        return out
    }

    /// FROM: the midnight the list begins at; today: from now on, where what is over goes.
    public func listed(_ x: Item, from: Int) -> Bool { x.end > (from == today ? now : from) }

    /// The list from FROM on, every day under its own date (Xavier, 2027-01-01: "I expect to see that date
    /// instead of later"). FROM's own day is always there, also with nothing on it; what began before it
    /// and still runs stands there. INVITED: my invitations without an answer, with that day only.
    public func parts(_ items: [Item], invited: [Item] = [], from: Int) -> [Part] {
        let known = Set(items.map(\.key)), next = midnight(from, 1)
        let all = (items + invited.filter { !known.contains($0.key) && $0.start < next }).filter { listed($0, from: from) }
            .sorted { ($0.start, $0.key) < ($1.start, $1.key) }
        var out = [Part(day: from, keys: [])]
        for x in all {
            let day = midnight(max(x.start, from))
            if out.last?.day == day { out[out.count - 1].keys.append(x.key) } else { out.append(Part(day: day, keys: [x.key])) }
        }
        return out
    }
}
