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
    /// The chosen day (its midnight), 0 = today: the list begins there.
    @State private var from = 0
    @State private var plus: PlusStart?
    @State private var listTop = ListTop()
    @State private var demoDone = false   // screenshots: the demo swipe / open happened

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
        let others = current == .mine ? model.otherRows(.event, in: .calendar) : []
        let parts = days.parts(items(events) + others.map { .init(key: $0.id, start: $0.row.at, end: $0.row.end ?? $0.row.at + 3600) }, invited: items(waiting), from: begins)
        let byKey = Dictionary((events + waiting).map { ($0.coord, $0) }, uniquingKeysWith: { a, _ in a })
        let byOther = Dictionary(others.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        List {
            if invited {
                // To co-host, then event invitations (boards events/cohost-list, -list-swipe)
                InvitedSections()
            } else {
                ForEach(parts, id: \.day) { p in
                    Section {
                        ForEach(p.keys, id: \.self) { k in
                            if let e = byKey[k] { CalendarRow(e: e).saysCommunity(98, in: .calendar).opens(EventRoute(key: e.coord, ticket: nil)) }
                            else if let o = byOther[k] { OtherEventRow(o: o) }
                        }
                        // the chosen day is there also with nothing on it, with what can be made for it
                        if p.keys.isEmpty {
                            HStack(spacing: 4) {
                                Text(begins < days.today ? "Nothing was on." : "Nothing on this day.").foregroundStyle(.secondary)
                                if !guest, begins >= days.today {
                                    Button("Add an event") { hideKeyboard(); plus = PlusStart(kind: .event, day: begins) }
                                        .buttonStyle(.borderless).accessibilityIdentifier("day-add-event")
                                }
                            }
                            .font(.subheadline).listRowSeparator(.hidden)
                        }
                    } header: {
                        Text(title(p.day, days)).font(.subheadline.weight(.semibold)).foregroundStyle(Color.secondary).textCase(nil)
                            .background(ScrollViewFinder { listTop.view = $0 })
                            .accessibilityIdentifier(p.day == begins ? "day-heading" : "day-heading-other")
                    }
                }
                if parts.count == 1, from == 0, parts[0].keys.isEmpty {
                    Text(empty(current)).font(.subheadline).foregroundStyle(.secondary).listRowSeparator(.hidden)
                }
                if current == .mine { OthersToOpen(place: .calendar) }
            }
        }
        // another day: from its top, however far the list was scrolled. (Never by a new `.id`: the row of
        // days over it was made anew with it, and jumped to the day that was tapped.)
        .onChange(of: begins) { _, _ in listTop.up() }
        .listStyle(.plain)
        .modifier(DayAtTop(top: listTop, days: parts.map(\.day)))
        // on the list itself, before the bar of days: its room at the end is not for their row
        .roundPlus(.event, day: madeFor, open: $plus)
        // the kinds and the row of days stay while the list moves
        .chipsBar {
            VStack(spacing: 8) {
                FilterChipRow(chips: lists.map { (key: $0, title: label($0), id: "calendar-chip-\($0)") },
                              picked: Binding(get: { current }, set: { list = $0; from = 0; listTop.up() }))
                if !invited {
                    DayRow(days: days, from: begins, marks: marks(days, events, waiting, others), top: listTop) { d in
                        from = d == days.today ? 0 : d
                        listTop.up() // also for the day it begins with already
                    }
                    .padding(.horizontal, 12)
                }
            }
        }
        .placeBar("Calendar", id: "calendar-title")
        .safeAreaInset(edge: .bottom) { DecisionUndoBar().animation(.snappy, value: model.heldDecisions.count) }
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

    /// The + makes for the chosen day, when that day is not over.
    private var madeFor: Int { from > .now ? from : 0 }

    private func items(_ l: [CalEvent]) -> [CalendarDays.Item] {
        let d = model.derive
        return l.map { .init(key: $0.coord, start: $0.start, end: d.endsAt($0)) }
    }

    private func marks(_ days: CalendarDays, _ events: [CalEvent], _ waiting: [CalEvent], _ others: [OtherRow]) -> [Int: Bool] {
        var out = [Int: Bool]()
        for o in others { for d in days.days(.init(key: o.id, start: o.row.at, end: o.row.end ?? o.row.at)) { out[d] = true } }
        for x in items(events) { for d in days.days(x) { out[d] = true } }
        for x in items(waiting) { for d in days.days(x) { out[d] = false } }
        return out
    }

    /// "Today, Friday 1 January"; the year with a day of another one.
    private func title(_ t: Int, _ days: CalendarDays) -> String {
        let d = Date(timeIntervalSince1970: TimeInterval(t)), now = Date(timeIntervalSince1970: TimeInterval(days.today))
        let same = Calendar.current.component(.year, from: d) == Calendar.current.component(.year, from: now)
        let words = same ? d.formatted(.dateTime.weekday(.wide).day().month(.wide)) : d.formatted(.dateTime.weekday(.wide).day().month(.wide).year())
        return t == days.today ? "Today, " + words : words
    }
}

/// The list's own scroll view: to go to its top, and the day that stands there. Only the row of days
/// watches it: the whole list made anew at each day passing by held the finger back.
@MainActor final class ListTop: ObservableObject {
    weak var view: UIScrollView?
    /// The day at the top of the list as it stands; nil: the one it begins with.
    @Published private(set) var day: Int?
    func up() {
        day = nil
        DispatchQueue.main.async { [weak self] in
            guard let v = self?.view else { return }
            v.setContentOffset(CGPoint(x: 0, y: -v.adjustedContentInset.top), animated: false)
        }
    }
    /// The list moved: DAYS are its sections, in order. The row just under the pinned heading says which.
    func look(_ days: [Int]) {
        guard let v = view as? UICollectionView else { return }
        let y = v.contentOffset.y + v.adjustedContentInset.top
        guard let at = v.indexPathForItem(at: CGPoint(x: v.bounds.midX, y: y + 48)), at.section < days.count else { return }
        let now = y < 8 || at.section == 0 ? nil : days[at.section]
        if now != day { day = now }
    }
}

private struct DayAtTop: ViewModifier {
    let top: ListTop
    let days: [Int]
    func body(content: Content) -> some View {
        if #available(iOS 18, *) {
            content.onScrollGeometryChange(for: Int.self) { Int($0.contentOffset.y / 12) } action: { _, _ in top.look(days) }
        } else { content }
    }
}

/// One event: time column, a coloured bar, title, "place · state" (and how many go when I host).
private struct CalendarRow: View {
    @EnvironmentObject var model: AppModel
    let e: CalEvent
    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 1) {
                Text(e.allDay ? "All day" : Format.time(e.start)).font(.subheadline.weight(.medium))
                if let end = e.end, !e.allDay { Text(Format.time(end)).font(.subheadline).foregroundStyle(.secondary) }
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
        .rowLine(98)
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

/// Another community's event, as it was; a tap opens it there.
private struct OtherEventRow: View {
    @EnvironmentObject var model: AppModel
    let o: OtherRow
    var body: some View {
        Button { model.open(o) } label: {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(o.row.allDay == true ? "All day" : Format.time(o.row.at)).font(.subheadline.weight(.medium))
                    if let end = o.row.end, o.row.allDay != true { Text(Format.time(end)).font(.subheadline).foregroundStyle(.secondary) }
                }
                .lineLimit(1).minimumScaleFactor(0.75)
                .frame(width: 70, alignment: .leading)
                RoundedRectangle(cornerRadius: 2).fill(AccountSwitch.color(o.entry)).frame(width: 4)
                VStack(alignment: .leading, spacing: 2) {
                    Text(o.row.title).font(.body.weight(.medium)).lineLimit(2)
                    Text(o.row.line).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                    CommunityLine(entry: o.entry, asOf: o.asOf)
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, 2)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .rowLine(98)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Opens it in " + AccountSwitch.title(o.entry))
        .accessibilityIdentifier("other-event")
    }
}

/// The row of days (EV-121): one month's name, seven days on show, moved sideways only; it stops at a
/// day. The disc is the chosen day, which the list below begins with: the one that was tapped (the row
/// stays where it is), or the first on show once the row was moved. While the list is scrolled, the row
/// goes along: the disc is then the day at the top of the list.
struct DayRow: View {
    let days: CalendarDays
    let from: Int
    /// true: something is on; false: an invitation without an answer (a ring).
    let marks: [Int: Bool]
    @ObservedObject var top: ListTop
    let choose: (Int) -> Void
    /// The day the row went to along with the list: nothing was chosen by it.
    @State private var along: Int?
    /// The first day on show, as the row stands.
    @State private var first: Int?
    @State private var settle: Task<Void, Never>?
    @ScaledMetric(relativeTo: .title3) private var height: CGFloat = 78
    @ScaledMetric(relativeTo: .title3) private var disc: CGFloat = 38

    init(days: CalendarDays, from: Int, marks: [Int: Bool], top: ListTop, choose: @escaping (Int) -> Void) {
        self.days = days; self.from = from; self.marks = marks; self.top = top; self.choose = choose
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
                if from != days.today || first != nil && first != days.today {
                    Button("Today") {
                        along = nil
                        choose(days.today)
                        withAnimation { first = days.today }
                    }
                    .buttonStyle(.borderless)
                    .accessibilityIdentifier("days-today")
                }
            }
            .frame(minHeight: 30)
            .padding(.horizontal, 4) // from where the other lines start
            ScrollView(.horizontal) {
                LazyHStack(spacing: 0) {
                    ForEach(row, id: \.self) { d in
                        cell(d).containerRelativeFrame(.horizontal, count: 7, spacing: 0)
                    }
                }
                .scrollTargetLayout()
                // never up or down: what is in it is exactly as high as the row
                .frame(height: height)
                .background(ScrollViewFinder { v in v.alwaysBounceVertical = false; v.isDirectionalLockEnabled = true; v.contentInsetAdjustmentBehavior = .never })
            }
            .scrollIndicators(.hidden)
            .scrollBounceBehavior(.basedOnSize, axes: .vertical)
            // as far as the finger throws it, to a day: by itself a phone stops it after a few
            .scrollTargetBehavior(.viewAligned(limitBehavior: .never))
            .scrollPosition(id: $first, anchor: .leading)
            .frame(height: height)
        }
        // the list follows once the row rests: made anew at each day passing by, it held the finger back
        .onChange(of: first) { _, _ in
            settle?.cancel()
            settle = Task { @MainActor in
                try? await Task.sleep(nanoseconds: 180_000_000)
                guard !Task.isCancelled, let first, first != from || along != nil, first != along else { return }
                along = nil
                choose(first)
            }
        }
        .onChange(of: top.day) { _, d in
            // back at its beginning, the row too (not when a day was chosen: it stays where it is then)
            guard let to = d ?? (along == nil ? nil : from), row.contains(to) else { return }
            along = to
            withAnimation(.snappy) { first = to }
        }
        .sensoryFeedback(.selection, trigger: from)
        // another list was chosen: it begins at today again
        .onChange(of: from) { _, f in if f == days.today, let t = first, t > f || f >= days.midnight(t, 7) { first = f } }
    }

    private func date(_ t: Int) -> Date { Date(timeIntervalSince1970: TimeInterval(t)) }

    private func cell(_ d: Int) -> some View {
        let today = d == days.today, on = d == (top.day ?? from), mark = marks[d]
        return Button { along = nil; choose(d) } label: {
            VStack(spacing: 4) {
                Text(date(d).formatted(.dateTime.weekday(.abbreviated))).font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                Text(date(d).formatted(.dateTime.day())).font(.title3.weight(today || on ? .bold : .regular))
                    .foregroundStyle(on ? Theme.onAccent : today ? Color.brand : Color.primary)
                    .frame(width: disc, height: disc)
                    .background(on ? Theme.accent : Color.clear, in: Circle())
                    .overlay { if today, !on { Circle().strokeBorder(Color.secondary, lineWidth: 1) } }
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
