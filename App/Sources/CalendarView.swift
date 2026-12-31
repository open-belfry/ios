import BelfryCore
import SwiftUI

// Calendar (2026-11-16, board iOS-CalGroups): My calendar (going, maybe, hosting) · Invited (not
// answered yet) · Discover (the belfry's other events); meetings are events too. A row of days on
// top (EV-121, 2026-12-31; CalendarDays has the rules): the list begins at the first day on show, a
// tapped day has its heading also with nothing on it. No buttons on rows: a row says its state and
// pushes the event screen.
// Guests (board Join-Guest 5): Public events · Going.

struct CalendarView: View {
    @EnvironmentObject var model: AppModel
    @State private var list: CalendarList?
    /// The day the list begins at (its midnight), 0 = today; PICKED: that day was tapped.
    @State private var from = 0
    @State private var picked = false
    @State private var making: Making?
    @State private var demoDone = false   // screenshots: the demo swipe / open happened

    /// What is being made, and for which day (0: none was asked for).
    private struct Making: Identifiable {
        let meeting: Bool, day: Int
        var id: String { "\(meeting) \(day)" }
        var date: Date? { day == 0 ? nil : Date(timeIntervalSince1970: TimeInterval(day)) }
    }

    var body: some View {
        let _ = model.version
        let guest = model.derive.amGuest || model.guestReading
        let lists: [CalendarList] = guest ? [.publicEvents, .going] : [.mine, .invited, .discover]
        let current = list.flatMap { lists.contains($0) ? $0 : nil } ?? lists[0]
        let invited = current == .invited && !guest
        let days = CalendarDays(calendar: model.derive.calendarForDays, now: .now)
        let begins = from == 0 ? days.today : from
        let events = invited ? [] : model.calendar(current, back: CalendarDays.back)
        // a member's invitations without an answer stand in Invited: the row still shows them, as a ring
        let waiting = guest || invited ? [] : model.calendar(.invited)
        let parts = days.parts(items(events), invited: items(waiting), from: begins, picked: picked)
        let byKey = Dictionary((events + waiting).map { ($0.coord, $0) }, uniquingKeysWith: { a, _ in a })
        List {
            Section {
                Picker("Which events", selection: Binding(get: { current }, set: { list = $0; from = 0; picked = false })) {
                    ForEach(lists, id: \.self) { l in Text(label(l)).tag(l) }
                }
                .pickerStyle(.segmented)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
                if !invited {
                    DayRow(days: days, from: begins, picked: picked, marks: marks(days, events, waiting)) { d, tapped in
                        from = d == days.today ? 0 : d
                        picked = tapped
                    }
                        .listRowBackground(Color.clear)
                        .listRowInsets(EdgeInsets(top: 0, leading: 12, bottom: 0, trailing: 12))
                }
            }
            if invited {
                // To co-host, then event invitations (boards events/cohost-list, -list-swipe)
                InvitedSections()
            } else if parts.isEmpty {
                Section {
                    Text(from == 0 ? empty(current) : "Nothing from \(dayWords(from)) on.").font(.subheadline).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity).padding(.vertical, 24)
                        .listRowBackground(Color.clear)
                }
            } else {
                ForEach(parts, id: \.heading) { p in
                    Section {
                        ForEach(p.keys, id: \.self) { k in
                            if let e = byKey[k] {
                                NavigationLink(value: EventRoute(key: e.coord, ticket: nil)) { CalendarRow(e: e, showDay: [.thisWeek, .nextWeek, .later].contains(p.heading)) }
                            }
                        }
                        // a day with nothing on it: only what can be made for it (Xavier, 2026-12-31)
                        if p.picked, p.keys.isEmpty, !guest, begins >= days.today {
                            Button("Add an event") { hideKeyboard(); making = Making(meeting: false, day: begins) }.accessibilityIdentifier("day-add-event")
                            Button("Add a meeting") { hideKeyboard(); making = Making(meeting: true, day: begins) }.accessibilityIdentifier("day-add-meeting")
                        }
                    } header: {
                        HStack {
                            Text(title(p.heading)).font(.title3.bold()).foregroundStyle(.primary)
                            Spacer()
                            if p.heading == .today { Text(Date.now.formatted(.dateTime.weekday(.wide).day())).font(.subheadline).foregroundStyle(.secondary) }
                        }
                        .textCase(nil)
                        .padding(.horizontal, -4)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .placeChrome("Calendar")
        .toolbar {
            if !guest {
                ToolbarItem(placement: .topBarTrailing) {
                    // + asks: a public event or a meeting (Xavier, 2026-11-22; board events/calendar-new)
                    Menu {
                        Button { hideKeyboard(); making = Making(meeting: false, day: madeFor) } label: { Label("Event", systemImage: "calendar.badge.plus") }
                        Button { hideKeyboard(); making = Making(meeting: true, day: madeFor) } label: { Label("Meeting", systemImage: "person.2") }
                    } label: { Image(systemName: "plus") }
                    .accessibilityLabel("New event or meeting")
                    .accessibilityIdentifier("calendar-new")
                }
            }
        }
        .sheet(item: $making) { m in
            if m.meeting { MeetingFormSheet(channel: generalId, day: m.date) } else { EventFormSheet(editing: nil, channel: generalId, day: m.date) }
        }
        .safeAreaInset(edge: .bottom) { DecisionUndoBar().animation(.snappy, value: model.heldDecisions.count) }
        .refreshable { await model.refresh(); if guest { await model.loadPublicEvents() } else { await model.loadCohostInvites() } }
        .task {
            if guest { await model.loadPublicEvents(); return }
            await model.loadCohostInvites()
            await demoScreens()
        }
        // opening Invited clears its number and the tab's dot; what arrives while it is open counts as seen
        .onChange(of: list) { _, l in if l == .invited { model.markInvitedSeen() } }
        .onChange(of: model.pendingCohostInvites.count) { _, _ in demoStep() }
        .onChange(of: model.newInvitedCount) { _, n in if n > 0 && list == .invited { model.markInvitedSeen() } }
    }

    /// Screenshots (demo invitations only): Invited open; cohostundo accepts the first co-host row.
    private func demoScreens() async {
        guard model.isDemo || model.engine?.localOnly == true, ["cohostlist", "cohostundo", "cohostopen"].contains(model.launch.screen ?? "") else { return }
        list = .invited
        demoStep()
    }

    /// The demo's events (and so its invitations) arrive a moment after launch: act once they are there.
    /// cohostundo accepts the first row; cohostopen opens the first row's event that Sam doesn't host.
    private func demoStep() {
        guard !demoDone, model.isDemo || model.engine?.localOnly == true else { return }
        let rows = model.pendingCohostInvites
        switch model.launch.screen {
        case "cohostundo":
            guard let first = rows.first else { return }
            demoDone = true
            withAnimation { model.answerCohostSwiped(first, accept: true) }
        case "cohostopen":
            let d = model.derive
            guard let i = rows.first(where: { d.eventByLink($0.link).map { !$0.hosts.contains(model.me) } ?? false }) else { return }
            demoDone = true
            model.openEvent = i.link
        default: return
        }
    }

    private func label(_ l: CalendarList) -> String {
        if l == .invited {
            // new invitations, event and co-host together (board events/cohost-cal-many)
            let n = model.newInvitedCount
            return n > 0 ? "Invited \(n)" : "Invited"
        }
        return l.title
    }

    private func empty(_ l: CalendarList) -> String {
        switch l {
        case .mine, .going: return "You're not going to anything yet. Discover shows what's on."
        case .invited: return "No invitations waiting."
        case .discover, .publicEvents: return "Nothing planned yet."
        }
    }

    /// The + makes for the day that was tapped, when that day is not over.
    private var madeFor: Int { picked && from > .now ? from : 0 }

    private func items(_ l: [CalEvent]) -> [CalendarDays.Item] {
        let d = model.derive
        return l.map { .init(key: $0.coord, start: $0.start, end: d.endsAt($0)) }
    }

    private func marks(_ days: CalendarDays, _ events: [CalEvent], _ waiting: [CalEvent]) -> [Int: Bool] {
        var out = [Int: Bool]()
        for x in items(events) { for d in days.days(x) { out[d] = true } }
        for x in items(waiting) { for d in days.days(x) { out[d] = false } }
        return out
    }

    private func dayWords(_ t: Int) -> String {
        Date(timeIntervalSince1970: TimeInterval(t)).formatted(.dateTime.weekday(.wide).day().month(.wide))
    }

    private func title(_ h: CalendarDays.Heading) -> String {
        switch h {
        case .day(let t): return Date(timeIntervalSince1970: TimeInterval(t)).formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated))
        case .today: return "Today"
        case .thisWeek: return "This week"
        case .nextWeek: return "Next week"
        case .later: return "Later"
        }
    }
}

/// One event: time column, a coloured bar, title, "place · state" (and how many go when I host).
private struct CalendarRow: View {
    @EnvironmentObject var model: AppModel
    let e: CalEvent
    let showDay: Bool
    var body: some View {
        let date = Date(timeIntervalSince1970: TimeInterval(e.start))
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 1) {
                if showDay { Text(date.formatted(.dateTime.weekday(.abbreviated))).font(.subheadline) }
                Text(e.allDay ? "All day" : Format.time(e.start)).font(showDay ? .subheadline : .subheadline.weight(.medium))
                    .foregroundStyle(showDay ? .secondary : .primary)
                if !showDay, let end = e.end, !e.allDay { Text(Format.time(end)).font(.subheadline).foregroundStyle(.secondary) }
            }
            .lineLimit(1)
            .minimumScaleFactor(0.75)
            .frame(width: 70, alignment: .leading)
            RoundedRectangle(cornerRadius: 2).fill(tint).frame(width: 4)
            VStack(alignment: .leading, spacing: 2) {
                Text(e.title).font(.body.weight(.medium)).lineLimit(2)
                Text(line).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }

    private var line: String {
        var parts = [String]()
        if let p = model.eventPlace(e) { parts.append(p) }
        if let ch = e.channels.first, let g = model.group(ch), ch != generalId, g.named { parts.append(g.name) }
        parts.append(model.eventStatus(e))
        return parts.joined(separator: " · ")
    }

    private var tint: Color {
        if e.status == .cancelled { return .secondary }
        if e.hosts.contains(model.me) { return .orange }
        if e.meeting { return .pink }
        if model.isInvited(e) { return .red }
        let palette: [Color] = [.blue, .green, .teal, .indigo, .purple]
        return palette[e.d.utf8.reduce(0) { $0 &+ Int($1) } % palette.count]
    }
}

/// The row of days (EV-121): one month's name, seven days on show, moved sideways by a finger, back
/// too; it stops at a day. The list below begins at the first one on show. A tap picks a day and
/// the row stays where it is; moving the row lets go of it.
struct DayRow: View {
    let days: CalendarDays
    let from: Int
    let picked: Bool
    /// true: something is on; false: an invitation without an answer (a ring).
    let marks: [Int: Bool]
    let choose: (Int, Bool) -> Void
    /// The first day on show, as the row stands.
    @State private var first: Int?
    @ScaledMetric(relativeTo: .title3) private var height: CGFloat = 78
    @ScaledMetric(relativeTo: .title3) private var disc: CGFloat = 38

    init(days: CalendarDays, from: Int, picked: Bool, marks: [Int: Bool], choose: @escaping (Int, Bool) -> Void) {
        self.days = days; self.from = from; self.picked = picked; self.marks = marks; self.choose = choose
        _first = State(initialValue: from)
    }

    /// The row's days, made once and again when the day has changed.
    private static var made: (today: Int, row: [Int]) = (0, [])
    private var row: [Int] {
        if DayRow.made.today != days.today { DayRow.made = (days.today, days.row) }
        return DayRow.made.row
    }

    var body: some View {
        VStack(spacing: 6) {
            HStack {
                Text(date(first ?? days.today).formatted(.dateTime.month(.wide).year())).font(.headline)
                    .accessibilityIdentifier("days-month")
                Spacer()
                if picked || from != days.today {
                    Button("Today") {
                        choose(days.today, false)
                        withAnimation { first = days.today }
                    }
                    .buttonStyle(.borderless)
                    .accessibilityIdentifier("days-today")
                }
            }
            .frame(minHeight: 30)
            ScrollView(.horizontal) {
                LazyHStack(spacing: 0) {
                    ForEach(row, id: \.self) { d in
                        cell(d).containerRelativeFrame(.horizontal, count: 7, spacing: 0)
                    }
                }
                .scrollTargetLayout()
            }
            .scrollIndicators(.hidden)
            .scrollTargetBehavior(.viewAligned)
            .scrollPosition(id: $first, anchor: .leading)
            .frame(height: height)
        }
        .onChange(of: first) { _, new in
            guard let new, new != from || picked else { return }
            choose(new, false)
        }
        // another list was chosen: it begins at today again
        .onChange(of: from) { _, f in if f == days.today, !picked, first != f { first = f } }
    }

    private func date(_ t: Int) -> Date { Date(timeIntervalSince1970: TimeInterval(t)) }

    private func cell(_ d: Int) -> some View {
        let today = d == days.today, on = picked && d == from, mark = marks[d]
        return Button { choose(d, true) } label: {
            VStack(spacing: 4) {
                Text(date(d).formatted(.dateTime.weekday(.abbreviated))).font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                Text(date(d).formatted(.dateTime.day())).font(.title3.weight(today || on ? .bold : .regular))
                    .foregroundStyle(on ? Theme.onAccent : today ? Color.brand : Color.primary)
                    .frame(width: disc, height: disc)
                    .background(on ? Theme.accent : today ? Color.secondary.opacity(0.18) : Color.clear, in: Circle())
                ZStack {
                    if mark == true { Circle().fill(Color.secondary) } else if mark == false { Circle().strokeBorder(Color.red, lineWidth: 1.5) }
                }
                .frame(width: 7, height: 7)
            }
            .lineLimit(1)
            .minimumScaleFactor(0.6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(date(d).formatted(.dateTime.weekday(.wide).day().month(.wide)) + (mark == true ? ", something is on" : mark == false ? ", an invitation without an answer" : ""))
        .accessibilityAddTraits(on ? .isSelected : [])
        .accessibilityIdentifier(today ? "day-today" : "day-\((d - days.today + 43_200) / 86_400)")
    }
}
