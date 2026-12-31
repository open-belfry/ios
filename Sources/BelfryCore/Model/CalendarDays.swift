import Foundation

// The row of days over the calendar (EV-121; web lib/days.ts, ui/DayLine.tsx, ui/Places.tsx): the
// first day on show says from when the list below begins, and the list has no end. A tapped day has
// its heading also with nothing on it. Rules only; the row itself is the app's (DayRow).

public struct CalendarDays {
    public static let back = 90, ahead = 365

    /// What the list needs of an event: its key, its start and when it is over (unix seconds).
    public struct Item: Equatable, Sendable {
        public let key: String, start: Int, end: Int
        public init(key: String, start: Int, end: Int) { self.key = key; self.start = start; self.end = end }
    }

    public enum Heading: Hashable, Sendable { case day(Int), today, thisWeek, nextWeek, later }

    public struct Part: Equatable, Sendable {
        public let heading: Heading
        public let keys: [String]
        /// The day that was tapped: shown also when it has no events.
        public var picked = false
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

    /// The list from FROM on. What began before it stands under that day. PICKED: it was tapped;
    /// INVITED: my invitations without an answer, which stand with that day's events only.
    public func parts(_ items: [Item], invited: [Item] = [], from: Int, picked: Bool) -> [Part] {
        let shown = items.filter { listed($0, from: from) }.sorted { ($0.start, $0.key) < ($1.start, $1.key) }
        func at(_ x: Item) -> Int { max(x.start, from) }
        func between(_ a: Int, _ b: Int) -> [String] { shown.filter { at($0) >= a && at($0) < b }.map(\.key) }
        var out = [Part](), start = from
        if picked {
            start = midnight(from, 1)
            let known = Set(shown.map(\.key))
            let day = shown.filter { at($0) < start } + invited.filter { !known.contains($0.key) && listed($0, from: from) && $0.start < start }
            out.append(Part(heading: from == today ? .today : .day(from), keys: day.sorted { ($0.start, $0.key) < ($1.start, $1.key) }.map(\.key), picked: true))
        }
        // each earlier day on its own, when the row was moved back
        for x in shown where at(x) >= start && at(x) < today {
            let day = midnight(at(x))
            if out.last?.heading == .day(day), out.last?.picked == false {
                out[out.count - 1] = Part(heading: .day(day), keys: out[out.count - 1].keys + [x.key])
            } else { out.append(Part(heading: .day(day), keys: [x.key])) }
        }
        let week = cal.dateInterval(of: .weekOfYear, for: Date(timeIntervalSince1970: TimeInterval(today))).map { Int($0.start.timeIntervalSince1970) } ?? today
        let tomorrow = midnight(today, 1), next = midnight(week, 7), after = midnight(week, 14)
        let rest: [(Heading, Int, Int)] = [(.today, today, tomorrow), (.thisWeek, tomorrow, next), (.nextWeek, next, after), (.later, after, Int.max)]
        for (h, a, b) in rest {
            let keys = between(max(start, a), b)
            if !keys.isEmpty { out.append(Part(heading: h, keys: keys)) }
        }
        return out
    }
}
