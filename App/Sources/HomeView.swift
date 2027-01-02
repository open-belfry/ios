import BelfryCore
import SwiftUI

// Today (panes version, 2026-12-24; web Today.tsx): what waits for me, my to-dos, what is on
// today (else what comes next), then everything new that is meant for me in one line of time.
// No buttons on event rows: the state in words; the event screen holds the actions.
// A guest's Home (board Join-Guest 4): Apply to become a member first, the channels they were
// invited to, then the belfry's places open to everyone.

struct HomeView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        let _ = model.version
        SwiftUI.Group {
            if model.derive.amGuest || model.guestReading { GuestHome() } else { MemberHome() }
        }
        .placeBar("Today", id: "today-belfry")
        .task { await model.loadRequests() }
    }
}

private struct MemberHome: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.openConversation) private var openConversation
    @State private var plus: PlusStart?
    @State private var giving: TodoRef?
    @State private var deleting: TodoRef?

    var body: some View {
        let d = model.derive
        let todos = model.myTodos, mine = todos.onMe
        let requests = model.requestCount
        let toAgree = d.charterToAgree()
        let cohost = model.pendingCohostInvites
        let today = d.startOfDay(.now)
        let coming = model.comingUp()
        let onToday = coming.filter { d.startOfDay($0.start) <= today }
        let next = onToday.isEmpty ? Array((coming.first ?? model.calendar(.mine).first).map { [$0] } ?? []) : onToday
        let news = model.newForMe()
        // the other communities', as they were (AllCommunities.swift)
        let otherTodos = model.otherRows(.todo, in: .home)
        let otherEvents = model.otherRows(.event, in: .home).filter { ($0.row.end ?? $0.row.at) > Int.now }
        let otherToday = otherEvents.filter { d.startOfDay($0.row.at) <= today }
        // nothing anywhere today: the one thing that comes next, wherever it is
        let soonest = otherEvents.min { $0.row.at < $1.row.at }
        let quiet = onToday.isEmpty && otherToday.isEmpty
        let otherNext = quiet ? [soonest].compactMap { $0 }.filter { $0.row.at < next.first?.start ?? Int.max } : otherToday
        let liveNext = onToday.isEmpty && !(otherToday.isEmpty && otherNext.isEmpty) ? [] : next
        let otherNews = (model.otherRows(.message, in: .home) + model.otherRows(.group, in: .home)).filter { ($0.row.new ?? 0) > 0 }.sorted { $0.row.at > $1.row.at }
        let live = mine.map { HomeTodo.live($0, at: $0.task.since(for: model.me)) }
        let onMe = otherTodos.isEmpty ? live : (live + otherTodos.map { HomeTodo.other($0) }).sorted { $0.at > $1.at }
        let asking = model.showsAll(.home) ? model.others.filter { ($0.kept?.asking ?? 0) > 0 } : []
        List {
            if model.access == .denied || model.launch.screen == "homedenied" {
                Section {
                    Label("You’re logged in, but not a member of \(model.config.name) yet.", systemImage: "lock").font(.callout)
                    Button("Apply to join") { model.showAlmostIn = true }.accessibilityIdentifier("almost-in")
                }
            }
            if requests > 0 || !toAgree.isEmpty || !cohost.isEmpty || !asking.isEmpty {
                Section {
                    if requests > 0 {
                        NavigationLink(value: PlaceRoute.requests) {
                            HomeRow(icon: "person.2", title: requests == 1 ? "1 asking to join" : "\(requests) asking to join",
                                    detail: requestNames())
                        }
                        .accessibilityIdentifier("home-requests")
                    }
                    if !toAgree.isEmpty {
                        NavigationLink(value: PlaceRoute.charter) {
                            HomeRow(icon: "checkmark.seal", title: toAgree.count == 1 ? "1 new agreement to read" : "\(toAgree.count) new agreements to read",
                                    detail: Self.agreementLine(toAgree[0]))
                        }
                        .accessibilityIdentifier("home-charter")
                    }
                    ForEach(cohost) { i in
                        NavigationLink(value: EventRoute(key: i.link)) {
                            HomeRow(icon: "person.badge.plus", title: "Host an event together?", detail: "\(i.by) asks you · \(i.title)")
                        }
                    }
                    ForEach(asking) { o in
                        Button { model.switchAccount(o.entry.slot) } label: {
                            HStack(alignment: .top, spacing: 12) {
                                AccountTile(entry: o.entry, size: 36)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(o.kept!.asking == 1 ? "1 asking to join" : "\(o.kept!.asking) asking to join").font(.body.weight(.semibold)).foregroundStyle(.primary)
                                    CommunityLine(entry: o.entry, asOf: o.kept!.at)
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain).rowLine(48)
                    }
                } header: { title("Waiting for you") }
            }
            // nothing at all: said once (a part with nothing in it isn't there)
            if requests == 0, toAgree.isEmpty, cohost.isEmpty, onMe.isEmpty, todos.open.isEmpty, liveNext.isEmpty, otherNext.isEmpty, news.isEmpty, otherNews.isEmpty, asking.isEmpty {
                // (the others' lists may be old: nothing is said of them)
                Text(model.showsAll(.home) ? "Nothing is waiting for you in \(model.config.name)." : "Nothing is waiting for you.").foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity).padding(.vertical, 32).listRowSeparator(.hidden)
            }
            if !onMe.isEmpty || !todos.doneToday.isEmpty { Section {
                // the three latest (UI-130); the whole list, and what is open, one tap further
                ForEach(onMe.prefix(3)) { r in
                    switch r {
                    case .live(let t, _): todo(t)
                    case .other(let o): OtherLine(o: o)
                    }
                }
                if onMe.count > 3 || (!onMe.isEmpty && !todos.open.isEmpty) || !todos.doneToday.isEmpty { showMore(.todos, "home-todos") }
            } header: { title("Your to-dos") } }
            // nothing on me: what I could take
            if onMe.isEmpty, !todos.open.isEmpty {
                Section {
                    ForEach(todos.open.prefix(3)) { r in
                        ClaimRow(ref: r) { model.openTodo = TodoKey(group: r.group, task: r.task.id) }
                    }
                    if todos.open.count > 3 { showMore(.openTodos, "home-todos-open") }
                } header: { title("Open to-dos") }
            }
            if !liveNext.isEmpty || !otherNext.isEmpty {
                Section {
                    ForEach(liveNext) { e in
                        HomeEventLine(e: e).saysCommunity(52, in: .home).opens(EventRoute(key: e.coord, ticket: nil))
                    }
                    ForEach(otherNext) { o in
                        Button { model.open(o) } label: {
                            HStack(spacing: 12) {
                                DateChip(at: o.row.at)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(o.row.title).font(.body.weight(.medium)).foregroundStyle(.primary).lineLimit(1)
                                    Text((o.row.allDay == true ? "All day" : Format.time(o.row.at)) + " · " + o.row.line).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                                    CommunityLine(entry: o.entry, asOf: o.asOf)
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                } header: { title(quiet ? "Next" : "On today") }
            }
            if !news.isEmpty || !otherNews.isEmpty { Section {
                ForEach(news) { n in
                    switch n {
                    case .mention(let e): MentionRow(e: e, fresh: true).saysCommunity(52, in: .home)
                    case .thread(let t):
                        Button { openConversation(t.conv) } label: { ThreadRow(thread: t).saysCommunity(52, in: .home).contentShape(Rectangle()) }.buttonStyle(.plain)
                    case .group(let g): PlaceLine(group: g, subtitle: model.derive.appGroupEvent(g.id).map { "in " + $0.title }).saysCommunity(52, in: .home).opens(ChatRoute(id: g.id))
                    }
                }
                ForEach(otherNews) { o in OtherLine(o: o) }
            } header: { title("New for you") } }
            // who did what across the belfry (UI-94, UI-111); a section with nothing in it isn't shown
            let latest = d.latestActivity(limit: 5)
            if !latest.isEmpty {
                Section { ForEach(latest) { a in LatestActivityRow(a: a) } } header: { title("Latest activity") }
            }
            Section {
                HomeLink(title: "All mentions", to: .mentions, id: "home-mentions")
                OthersToOpen(place: .home)
            }
        }
        .listStyle(.plain)
        // (right on the list, before any sheet: a sheet opened from inside takes the pull to refresh along)
        .refreshable { await model.refresh(); await model.loadRequests(force: true) }
        .roundPlus(.todo, open: $plus)
        .sheet(item: $giving) { r in TodoAssignSheet(group: r.group, t: r.task) }
        .confirmationDialog("Delete this to-do?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            titleVisibility: .visible, presenting: deleting) { r in
            Button("Delete", role: .destructive) { model.deleteTodo(r.task, in: r.group) }
        }
        .task { await model.loadCohostInvites() }
    }

    /// The ring ticks it off, the row opens it. To the right: give it to someone; to the left: not
    /// me, or delete it when I wrote it. A personal one ("Just me") has nobody to go to.
    @ViewBuilder private func todo(_ r: TodoRef) -> some View {
        let personal = PersonalTodos.isPlace(r.group)
        let line = TodoLine(ref: r) {
            if personal { openConversation(Notes.conv(model.me)) } else { model.openTodo = TodoKey(group: r.group, task: r.task.id) }
        }
        .saysCommunity(48, in: .home)
        if personal || !model.mayEditTodo(in: r.group) {
            line
        } else {
            line
                .swipeActions(edge: .leading) {
                    Button { hideKeyboard(); giving = r } label: { Label("Give to…", systemImage: "person.badge.plus") }.tint(.blue)
                }
                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                    if r.task.author == model.me {
                        Button { deleting = r } label: { Label("Delete", systemImage: "trash") }.tint(.red)
                    } else {
                        Button { model.assignTodo(r.task, in: r.group, to: nil) } label: { Label("Not me", systemImage: "person.slash") }.tint(.gray)
                    }
                }
        }
    }

    private func showMore(_ to: PlaceRoute, _ id: String) -> some View {
        HomeLink(title: "Show more", to: to, id: id)
    }

    /// The Home reminder's line (board home/home): the first new agreement, its title and explanation.
    static func agreementLine(_ r: Agreement) -> String {
        r.about.isEmpty ? r.title : r.title + ": " + r.about
    }

    private func requestNames() -> String {
        let names = model.agentRequests.map { $0.name + ", an agent" } + model.belfryRequests.map(\.name)
        if names.isEmpty { return "Waiting for you" }
        return names.prefix(2).joined(separator: " · ")
    }

    private func title(_ t: String) -> some View {
        // (a header is already grey: `.secondary` in it would be grey twice)
        Text(t).font(.subheadline.weight(.semibold)).foregroundStyle(Color.secondary).textCase(nil)
    }
}

/// A to-do on me: the open account's, or one another community kept.
private enum HomeTodo: Identifiable {
    case live(TodoRef, at: Int), other(OtherRow)
    var id: String { switch self { case .live(let t, _): return t.id; case .other(let o): return o.id } }
    var at: Int { switch self { case .live(_, let at): return at; case .other(let o): return o.row.at } }
}

/// A link at a part's end, not a row: only its words open (Xavier, 2027-01-01).
private struct HomeLink: View {
    @EnvironmentObject var model: AppModel
    let title: String
    let to: PlaceRoute
    let id: String
    var body: some View {
        Button(title) { hideKeyboard(); model.pushRoute = to }
            .font(.subheadline).buttonStyle(.borderless)
            .listRowSeparator(.hidden)
            .accessibilityIdentifier(id)
    }
}

/// Something new that is meant for me (Today's last part).
enum NewForMe: Identifiable {
    case mention(NostrEvent), thread(DmThread), group(Channel)
    var id: String {
        switch self {
        case .mention(let e): return "m:" + e.id
        case .thread(let t): return "t:" + t.conv
        case .group(let g): return "g:" + g.id
        }
    }
}

extension AppModel {
    /// New mentions, conversations and my groups with news, newest first (web Today.tsx). A group
    /// whose mention is in the list is not in it twice.
    func newForMe() -> [NewForMe] {
        let fresh = freshMentions
        let named = Set(fresh.compactMap { $0.tag("h") })
        var out: [(at: Int, item: NewForMe)] = fresh.map { ($0.createdAt, .mention($0)) }
        out += (dms?.threads() ?? []).filter { $0.unread > 0 }.map { ($0.last.at, .thread($0)) }
        out += myGroups.filter { !named.contains($0.id) && unread($0.id) > 0 }.map { ($0.lastActivity, .group($0)) }
        return out.sorted { $0.at > $1.at }.map(\.item)
    }
}

/// A row of Home: an icon in a rounded square, a title, a line.
struct HomeRow: View {
    let icon: String
    let title: String
    let detail: String
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon).font(.body.weight(.medium)).foregroundStyle(Color.brand)
                .frame(width: 36, height: 36)
                .background(Color.brand.opacity(0.12), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.body.weight(.semibold)).foregroundStyle(.primary)
                Text(detail).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 4)
        }
        .rowLine(48)
    }
}

/// An event in a list: the date, the title, "18:30 · you host · check-in today". No buttons.
struct HomeEventLine: View {
    @EnvironmentObject var model: AppModel
    let e: CalEvent
    var body: some View {
        HStack(spacing: 12) {
            DateChip(at: e.start)
            VStack(alignment: .leading, spacing: 2) {
                Text(e.title).font(.body.weight(.medium)).foregroundStyle(.primary).lineLimit(1)
                Text(line).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var line: String {
        var parts = [e.allDay ? "All day" : Format.time(e.start)]
        if e.meeting { parts.append(e.links.isEmpty ? "meeting" : "online meeting") }
        parts.append(model.eventStatus(e))
        return parts.joined(separator: " · ")
    }
}

/// An unread channel or group: its mark, name, last message, time, count.
struct PlaceLine: View {
    @EnvironmentObject var model: AppModel
    let group: Channel
    var subtitle: String? = nil
    var body: some View {
        let last = model.derive.messages(group.id).last
        let n = model.unread(group.id)
        // UI-104: the times in one column at the right, at the title's height in every row; the
        // number of new messages below the time
        HStack(alignment: .top, spacing: 12) {
            PlaceGlyph(group: group)
            VStack(alignment: .leading, spacing: 2) {
                GroupTitle(group: group, id: group.id).font(.body.weight(n > 0 ? .semibold : .medium)).foregroundStyle(.primary).lineLimit(1)
                if let last {
                    Text(model.name(last.ev.pubkey).components(separatedBy: " ").first.map { $0 + ": " } ?? "")
                        .font(.subheadline).foregroundStyle(.secondary)
                    + Text(preview(last.text)).font(.subheadline).foregroundStyle(.secondary)
                }
                if let subtitle { Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
            }
            .lineLimit(1)
            Spacer(minLength: 4)
            VStack(alignment: .trailing, spacing: 4) {
                if let last { Text(Format.short(last.at)).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                if n > 0 { CountBadge(n: n) }
            }
            .padding(.top, 2)
            .fixedSize()
        }
        .rowLine(52)
        .accessibilityElement(children: .combine)
    }

    private func preview(_ t: String) -> String {
        let s = model.derive.plainLine(Markdown.beforeFold(t))
        return s.isEmpty ? "a photo" : s
    }
}

/// A channel's # or a group's shape, in a grey circle.
struct PlaceGlyph: View {
    let group: Channel
    var body: some View {
        SwiftUI.Group {
            if group.isPod {
                PodShape(members: group.members.count)
                    .stroke(Color.primary, style: StrokeStyle(lineWidth: 1.6, lineJoin: .round))
                    .frame(width: 20, height: 20)
            } else {
                Image(systemName: group.isProposal ? "doc.text" : "number").font(.body.weight(.semibold))
            }
        }
        .frame(width: 40, height: 40)
        .background(Color.primary.opacity(0.07), in: Circle())
        .accessibilityHidden(true)
    }
}

// ---- a guest's Home --------------------------------------------------------------------------

private struct GuestHome: View {
    @EnvironmentObject var model: AppModel
    @State private var applying = false

    var body: some View {
        let d = model.derive
        let first = model.realName(model.me).components(separatedBy: " ").first ?? ""
        List {
            Section {
                VStack(alignment: .leading, spacing: 2) {
                    if !first.isEmpty { Text("Hello, " + first).font(.headline) }
                    Text(model.guestLine).font(.subheadline).foregroundStyle(.secondary)
                }
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 0, leading: 20, bottom: 0, trailing: 20))
            }
            Section { ApplyCard(applying: $applying) }
            let mine = model.guestChannels
            if !mine.isEmpty {
                Section("You were invited to") {
                    ForEach(mine) { g in NavigationLink(value: ChatRoute(id: g.id)) { PlaceLine(group: g) } }
                }
            }
            let open = model.openToEveryone
            let rules = model.charterRules
            if !rules.isEmpty || !open.isEmpty {
                Section("Open to everyone") {
                    if !rules.isEmpty {
                        NavigationLink(value: PlaceRoute.charter) {
                            HomeRow(icon: "checkmark.seal", title: "Charter", detail: rules.count == 1 ? "1 short agreement" : "\(rules.count) short agreements")
                        }
                    }
                    ForEach(open) { g in NavigationLink(value: ChatRoute(id: g.id)) { PlaceLine(group: g, subtitle: g.about.isEmpty ? nil : g.about) } }
                }
            }
        }
        .listStyle(.plain)
        .refreshable { await model.refresh(); await model.loadRequests(force: true) }
        .sheet(isPresented: $applying) { BecomeMemberSheet() }
        .task {
            await model.loadApplyStatus()
            await model.loadPublicCharter()
        }
    }
}

/// "Become a member of X": the one big action of a guest's Home, or the request's state in words
/// (board Join-Apply 2): "1 of 2 vouches", who vouched, what else can happen; "Not this time".
struct ApplyCard: View {
    @EnvironmentObject var model: AppModel
    @Binding var applying: Bool
    var body: some View {
        let name = model.config.name
        let s = model.applyState
        VStack(alignment: .leading, spacing: 10) {
            if let s, let a = s.application, a.isOpen {
                Text("Your request to become a member").font(.headline)
                if let line = s.line { Text(line).font(.title3.weight(.semibold)).foregroundStyle(Color.brand) }
                ForEach(a.vouchedBy, id: \.pubkey) { v in
                    HStack(spacing: 8) {
                        Avatar(pubkey: v.pubkey, size: 24)
                        Text("\(v.name.isEmpty ? model.name(v.pubkey) : v.name) vouched for you").font(.subheadline)
                    }
                }
                Text(s.accept == "vouches" ? "Any member can vouch; a steward can also say yes. You stay a guest meanwhile, and your guest access doesn't end while the request is open."
                                           : "A steward will answer. You stay a guest meanwhile, and your guest access doesn't end while the request is open.")
                    .font(.subheadline).foregroundStyle(.secondary)
            } else if let s, s.application?.state == "declined" {
                Text("Not this time").font(.headline)
                Text("The stewards didn't take your request. You stay a guest\(untilLine(s)). You can ask again later.")
                    .font(.subheadline).foregroundStyle(.secondary)
                Button { hideKeyboard(); applying = true } label: { Text("Ask again").frame(maxWidth: .infinity) }
                    .buttonStyle(.bordered)
            } else {
                Text("Become a member of \(name)").font(.headline)
                Text(acceptLine()).font(.subheadline).foregroundStyle(.secondary)
                Button { hideKeyboard(); applying = true } label: {
                    Text("Apply to become a member").frame(maxWidth: .infinity)
                }
                .buttonStyle(.brand)
                .accessibilityIdentifier("guest-apply")
            }
        }
        .padding(.vertical, 6)
    }

    private func untilLine(_ s: ApplyStatus) -> String {
        guard let u = s.until else { return "" }
        return " until " + Date(timeIntervalSince1970: TimeInterval(u)).formatted(.dateTime.weekday(.abbreviated).day().month(.wide))
    }

    private func acceptLine() -> String {
        let base = "Members see the whole town: the Town square, its events and groups."
        if (model.applyState?.accept ?? model.membership.accept) == "vouches" {
            let n = model.membership.vouches
            return base + " " + (n == 1 ? "One vouch" : "\(n) vouches") + " or a steward's yes."
        }
        return base + " A steward's yes."
    }
}

/// A guest asks to become a member (board Join-Apply 1): the belfry's question, the saved e-mail
/// (not saved: the save-your-account step first), the charter's agreements ticked one by one (sent
/// as `agreed`: the belfry signs those ticks for the new member), Send.
struct BecomeMemberSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var answer = ""
    @State private var error: ApiError?
    @State private var ticked = Set<String>()
    @State private var mustSave = false

    var body: some View {
        let rules = model.charterRules
        let needSave = model.unsavedGuest || mustSave
        NavigationStack {
            Form {
                Section {
                    Text(model.membership.accept == "vouches"
                         ? "\(model.config.name) asks one question. Members vouching, or a steward's yes, makes you a member."
                         : "\(model.config.name) asks one question. A steward's yes makes you a member.")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                Section("What brings you to \(model.config.name)?") {
                    TextField("A few words", text: $answer, axis: .vertical).lineLimit(3...8).font(.body)
                }
                Section("E-mail") {
                    if needSave {
                        Text("Save your e-mail first: the stewards need a way to reach you.").font(.subheadline)
                        SaveAccountCard()
                    } else {
                        Label("Saved", systemImage: "checkmark.circle").foregroundStyle(.secondary)
                    }
                }
                if !rules.isEmpty {
                    Section {
                        ForEach(rules) { r in
                            let on = ticked.contains(r.id)
                            TickAgreementRow(rule: r, on: on, titleWeight: .medium, tickFont: .title3) { if on { ticked.remove(r.id) } else { ticked.insert(r.id) } }
                        }
                    } header: { Text("Our charter · \(ticked.count) of \(rules.count) agreed") } footer: { Text("Tick each one you agree to.") }
                }
                if let error, error.code != "guest_not_saved" { Section { Label(error.message, systemImage: "exclamationmark.circle").foregroundStyle(.red) } }
                Section {
                    BusyButton {
                        let e = await model.applyAsGuest(answer: answer, agreed: Array(ticked))
                        if e?.code == "guest_not_saved" { mustSave = true; error = e; return }
                        error = e
                        if e == nil { dismiss() }
                    } label: { Text("Send request").frame(maxWidth: .infinity) }
                    .buttonStyle(.brand)
                    .disabled(answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || needSave || ticked.count < rules.count)
                    .accessibilityIdentifier("apply-send")
                } footer: {
                    Text("Your name and answer are shown to members; your e-mail only to stewards.")
                }
            }
            .navigationTitle("Become a member")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
            .task { await model.loadPublicCharter() }
            .onChange(of: model.unsavedGuest) { _, v in if !v { mustSave = false } }
            // a member now (a member link, or accepted): the form is not theirs (SPEC 19.43)
            .onChange(of: model.derive.amGuest) { _, guest in if !guest && !model.guestReading { dismiss() } }
        }
    }
}
