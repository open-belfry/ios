import BelfryCore
import Foundation

// What Home, Calendar and Groups read (2026-11-16): my to-dos across channels, unread places,
// the events coming up and their state in words, a guest's end date, the charter's reminder.

struct TodoRef: Identifiable, Hashable {
    let group: String
    let task: TodoTask
    var id: String { task.id }
}

/// Calendar's three lists (members) or two (guests).
enum CalendarList: String, CaseIterable, Hashable {
    case mine, invited, discover, publicEvents, going

    var title: String {
        switch self {
        case .mine: return "My calendar"
        case .invited: return "Invited"
        case .discover: return "Discover"
        case .publicEvents: return "Public events"
        case .going: return "Going"
        }
    }
}

extension AppModel {
    /// To-dos in the channels and groups I'm in: on me first, then open ones nobody took. My
    /// personal to-dos (CH-102, "Just me") are on me. Then, CH-104, the ones done today
    /// that were mine (on me, or I ticked them), latest first: they leave the list at midnight.
    var myTodos: (onMe: [TodoRef], open: [TodoRef], doneToday: [TodoRef]) {
        let ev = engine?.outboxVersion ?? -1
        let day = Int(Calendar.current.startOfDay(for: Date()).timeIntervalSince1970)
        if let c = myTodosCache, c.version == version, c.outbox == ev, c.day == day { return c.value }
        let d = derive
        let personal = personalTodos
        var onMe = personal.filter { !$0.done }.reversed().map { TodoRef(group: PersonalTodos.place, task: $0) }
        var open = [TodoRef]()
        var done = personal.filter(\.doneToday).map { TodoRef(group: PersonalTodos.place, task: $0) }
        for g in d.groups() where !Derive.hiddenPlace(g.id) && d.inChannel(g, me) {
            for t in d.tasks(g.id) {
                if t.done {
                    if t.doneToday && (t.isOn(me) || d.todoDoneBy(g.id, t)?.by == me) { done.append(TodoRef(group: g.id, task: t)) }
                } else if t.isOn(me) { onMe.append(TodoRef(group: g.id, task: t)) } else if t.assignee == nil { open.append(TodoRef(group: g.id, task: t)) }
            }
        }
        done.sort { ($0.task.doneAt ?? 0) > ($1.task.doneAt ?? 0) }
        // UI-130: what came to me last is first; CH-126: given to me by name first, then everybody's
        onMe.sort { $0.task.since(for: me) > $1.task.since(for: me) }
        open.sort { $0.task.madeAt > $1.task.madeAt }
        onMe = onMe.filter { !$0.task.everybody } + onMe.filter { $0.task.everybody }
        done = done.filter { !$0.task.everybody } + done.filter { $0.task.everybody }
        let value = (onMe: onMe, open: open, doneToday: done)
        myTodosCache = (version, ev, day, value)
        return value
    }

    /// The listed channels and groups with something unread, newest activity first.
    func unreadPlaces() -> [Channel] {
        derive.groups().filter { !Derive.hiddenPlace($0.id) && !$0.isEvent && unread($0.id) > 0 }
            .sorted { $0.lastActivity > $1.lastActivity }
    }

    /// Events I'm part of in the next 7 days (hosting, going, maybe, applied, invited and not answered).
    func comingUp(now: Int = .now) -> [CalEvent] {
        let d = derive
        let until = d.startOfDay(now) + 8 * 86400
        return d.eventsIn(.upcoming, now: now).filter { e in
            guard e.start < until, e.status != .cancelled else { return false }
            return isMine(e) || isInvited(e)
        }
    }

    func isMine(_ e: CalEvent) -> Bool {
        let d = derive
        if e.hosts.contains(me) { return true }
        switch d.myState(e) {
        case .host, .ticket, .maybe, .applied, .waitlist: return true
        default: return d.myRsvp(e) == .accepted || d.myRsvp(e) == .tentative
        }
    }

    /// A meeting I was asked to and haven't answered.
    func isInvited(_ e: CalEvent) -> Bool {
        e.invited.contains(me) && derive.myRsvp(e) == nil && !isMine(e)
    }

    /// BACK: also what was over in the last BACK days (Calendar's row of days moves back).
    func calendar(_ list: CalendarList, now: Int = .now, back: Int = 0) -> [CalEvent] {
        let now = now - back * 86_400
        let all = derive.eventsIn(.upcoming, now: now).filter { $0.status != .cancelled || isMine($0) }
        switch list {
        case .mine, .going: return all.filter { isMine($0) }
        case .invited: return all.filter { isInvited($0) }
        case .discover: return all.filter { !isMine($0) && !isInvited($0) }
        case .publicEvents:
            let mine = Set(derive.groups().filter { $0.members.contains(me) || $0.reading.contains(me) }.map(\.id))
            let local = all.filter { e in e.visibility == .public || e.channels.contains { c in mine.contains(c) } }
            // the belfry's public list (a guest can't read the calendar's relay), cached on the phone
            let known = Set(local.map(\.coord))
            let remote = publicEvents.filter { !known.contains($0.coord) && !derive.isPast($0, now: now) && $0.status != .cancelled }
            return (local + remote).sorted { $0.start < $1.start }
        }
    }

    /// An event's state in words (no buttons on rows): "you host · check-in today", "going",
    /// "invited · not answered yet", "14 going".
    func eventStatus(_ e: CalEvent, now: Int = .now) -> String {
        let d = derive
        if e.status == .cancelled { return "cancelled" }
        let today = d.startOfDay(e.start) == d.startOfDay(now)
        if e.hosts.contains(me) { return today && e.isNew && !e.meeting ? "you host · check-in today" : "you host" }
        switch d.myState(e) {
        case .ticket: return "going"
        case .maybe: return "maybe"
        case .applied: return "applied"
        case .waitlist: return "on the waitlist"
        case .cant: return "can't go"
        case .declined: return "not this time"
        default: break
        }
        if let r = d.myRsvp(e) { return r.label.lowercased() }
        if isInvited(e) { return "invited · not answered yet" }
        if e.visibility == .public { return "open to all" }
        return e.going > 0 ? "\(e.going) going" : "not answered yet"
    }

    /// Where an event is: its place, else "Online meeting" / "Meeting".
    func eventPlace(_ e: CalEvent) -> String? {
        if let l = e.location, !l.isEmpty { return l }
        if e.meeting { return e.links.isEmpty ? "Meeting" : "Online meeting" }
        return nil
    }

    /// Shared gregorian yyyy-MM-dd formatter (main actor only).
    static let ymdFormatter: DateFormatter = {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    /// A guest's last day (the `guest` tag of the newest 9000 that let me in), nil if unknown.
    var guestUntil: Date? {
        let ev = engine?.outboxVersion ?? -1
        if let c = guestUntilCache, c.version == version, c.outbox == ev { return c.date }
        let d = derive
        let newest = d.events.filter { $0.kind == 9000 && $0.tag("p") == me && ($0.tag("guest") ?? "").count == 10 }
            .max(by: Derive.byTime)
        let date = newest?.tag("guest").flatMap { AppModel.ymdFormatter.date(from: $0) }
        guestUntilCache = (version, ev, date)
        return date
    }

    /// "Guest until Mon 23 November" / "Guest".
    var guestLine: String {
        guard let u = guestUntil else { return "Guest" }
        return "Guest until " + u.formatted(.dateTime.weekday(.abbreviated).day().month(.wide))
    }

    /// "7 days left" (or "Last day").
    var guestDaysLeft: String? {
        guard let u = guestUntil else { return nil }
        let days = Calendar.current.dateComponents([.day], from: Calendar.current.startOfDay(for: .now), to: u).day ?? 0
        if days <= 0 { return "Last day" }
        return days == 1 ? "1 day left" : "\(days) days left"
    }

    /// The channels a guest was let into.
    var guestChannels: [Channel] {
        derive.groups().filter { ($0.members.contains(me) || $0.reading.contains(me)) && !$0.isEvent && !Derive.hiddenPlace($0.id) }
    }

    /// The belfry's public places a guest can read here (public channels they aren't in).
    var openToEveryone: [Channel] {
        let d = derive
        let mine = Set(guestChannels.map(\.id))
        return d.groups().filter { $0.type == .channel && d.isPublic($0) && !mine.contains($0.id) }
    }

    /// Members of the belfry (the Townsquare's people, guests and agents left out): "38 of 41 members".
    var memberKeys: Set<String> {
        let d = derive
        let base = d.group(generalId)?.members ?? []
        return Set(base.filter { !d.isGuest($0) && !d.isAgent($0) })
    }
}

extension TodoTask {
    /// CH-104: done today, in this phone's time zone. A done to-do stays in the to-do lists under
    /// "Done today" until midnight; after that only its activity line and its own screen keep it.
    var doneToday: Bool { done && Calendar.current.isDateInToday(Date(timeIntervalSince1970: TimeInterval(doneAt ?? 0))) }
}
