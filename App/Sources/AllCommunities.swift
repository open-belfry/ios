import BelfryCore
import SwiftUI

// All communities at once (UI-117; Xavier, 2027-01-01: "By default it should be 'All communities'
// combined"): Today, Calendar, Messages and Groups show every account on this phone together. ONE account
// is live, as ever; the rows of the others are what their lists were when they were last open
// (KeptLists, in their own databases), and each says so: "Hillside Makers · as of 14:05". A tap switches to
// that account and opens the thing there; nothing is done to another community's thing from its row.
// Town is always one community's. With one account none of this shows.

/// One other account and what it kept; nil: it has not been open since this version.
struct OtherPlace: Identifiable, Equatable {
    let entry: AccountEntry
    let kept: KeptLists?
    var id: String { entry.slot }
}

/// A row of another community.
struct OtherRow: Identifiable, Equatable {
    let entry: AccountEntry
    let asOf: Int
    let row: KeptLists.Row
    var id: String { entry.slot + "|" + row.part.rawValue + "|" + row.id }
}

extension AppModel {
    static let oneKey = "belfry-one-community"

    /// PLACE shows all communities: more than one on this phone, and not one alone picked there.
    func showsAll(_ place: AppTab) -> Bool { place != .town && !onePicked.contains(place.rawValue) && !others.isEmpty && !guestReading }

    /// All, or the open one alone, in PLACE; the other places stay as they were (as on the web).
    func pickAll(_ on: Bool, in place: AppTab) {
        if on { onePicked.remove(place.rawValue) } else { onePicked.insert(place.rawValue) }
        if !isDemo { UserDefaults.standard.set(onePicked.sorted(), forKey: AppModel.oneKey) }
    }

    /// The other communities' rows of PART, as they were; none while one community is picked in PLACE.
    func otherRows(_ part: KeptLists.Part, in place: AppTab) -> [OtherRow] {
        guard showsAll(place) else { return [] }
        return others.flatMap { o in (o.kept?.rows(part) ?? []).map { OtherRow(entry: o.entry, asOf: o.kept!.at, row: $0) } }
    }

    /// What the other accounts kept, read from their databases away from the main thread. An account signed
    /// out elsewhere (closed) is not on the list, so nothing of it is read or shown.
    func loadOthers() {
        guard !isDemo else { return }
        let list = KeptLists.others(accounts.accounts, open: Keychain.slot), open = Keychain.slot
        let files = list.map { AppModel.dbURL($0.domain, slot: $0.slot).path }
        // at once with what is known, so the bar says the right name
        if others.map(\.entry.slot) != list.map(\.slot) { others = list.map { e in OtherPlace(entry: e, kept: others.first { $0.entry == e }?.kept) } }
        Task { [weak self] in
            let read = await Task.detached(priority: .userInitiated) {
                zip(list, files).map { e, f -> OtherPlace in
                    guard FileManager.default.fileExists(atPath: f), let db = try? Database(path: f) else { return OtherPlace(entry: e, kept: nil) }
                    defer { db.close() }
                    return OtherPlace(entry: e, kept: KeptLists.read(db, pubkey: e.pubkey))
                }
            }.value
            // another account was opened, or one signed out, meanwhile: that one reads again itself
            guard let self, Keychain.slot == open else { return }
            let still = Set(self.accounts.accounts.map(\.slot))
            let now = read.filter { still.contains($0.entry.slot) }
            if now != self.others { self.others = now }
        }
    }

    /// This account's lists, whole, into its own database: when it is left, and now and then while it is open.
    func keepLists() {
        guard !isDemo, !guestReading, phase == .ready, let engine, !me.isEmpty, session?.pubkey ?? me == me else { return }
        // as of when they were true: offline the last time stays
        let was = KeptLists.read(engine.db, pubkey: me)
        let at = engine.online ? Int.now : was?.at ?? .now
        engine.db.set(KeptLists.key, KeptLists(pubkey: me, at: at, asking: requestCount, rows: keptRows()))
    }

    /// Soon, and at most every 30 s while things change.
    func keepListsSoon() {
        guard keepTask == nil, !isDemo, accounts.accounts.count > 1 else { return }
        let slot = Keychain.slot
        keepTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 30_000_000_000)
            guard let self, !Task.isCancelled else { return }
            self.keepTask = nil
            if Keychain.slot == slot { self.keepLists() }
        }
    }

    private func keptRows() -> [KeptLists.Row] {
        let d = derive
        var out = myTodos.onMe.map { r in
            KeptLists.Row(part: .todo, id: r.task.id, group: r.group, title: d.shownWords(r.task.title),
                          line: PersonalTodos.isPlace(r.group) ? PersonalTodos.label : d.label(r.group), at: r.task.since(for: me))
        }
        out += calendar(.mine).sorted { $0.start < $1.start }.map { e in
            KeptLists.Row(part: .event, id: e.coord, title: e.title, line: ([eventPlace(e)].compactMap { $0 } + [eventStatus(e)]).joined(separator: " · "),
                          at: e.start, end: d.endsAt(e), allDay: e.allDay)
        }
        let notes = Notes.conv(me)
        out += (dms?.threads() ?? []).filter { $0.conv != notes }.sorted { $0.last.at > $1.last.at }.map { t in
            KeptLists.Row(part: .message, id: t.conv, title: convName(self, t.conv), line: ThreadRow.words(self, t), at: t.last.at, new: t.unread)
        }
        out += myGroups.sorted { $0.lastActivity > $1.lastActivity }.map { g in
            let last = d.messages(g.id).last
            let who = last.map { firstName($0.ev.pubkey) + ": " } ?? ""
            return KeptLists.Row(part: .group, id: g.id, title: g.named ? g.label : BelfryCore.Group.kindTitle(g.id),
                                 line: last.map { who + d.plainLine(Markdown.beforeFold($0.text)) } ?? "", at: g.lastActivity, new: unread(g.id))
        }
        return out
    }

    /// A row of another community was tapped: that account, then the thing. Gone there: said, and one stays there.
    func open(_ o: OtherRow) {
        hideKeyboard()
        if isDemo { showToast("The demo has one community only"); return }
        let slot = o.entry.slot, r = o.row
        let place: AppTab = r.part == .event ? .calendar : r.part == .message ? .messages : r.part == .group ? .groups : .home
        switchAccount(slot, to: place)
        Task { [weak self] in
            // its store is read at once; the first snapshot may take a moment
            for i in 0..<20 {
                try? await Task.sleep(nanoseconds: 300_000_000)
                guard let self, Keychain.slot == slot else { return }
                if i < 2 || !self.has(r) { continue }
                switch r.part {
                case .todo:
                    if let g = r.group, PersonalTodos.isPlace(g) { self.pushOpen = PushOpen(channel: nil, message: nil, conv: Notes.conv(self.me)) }
                    else { self.openTodo = TodoKey(group: r.group ?? "", task: r.id) }
                case .event: self.openEvent = r.id
                case .message: self.pushOpen = PushOpen(channel: nil, message: nil, conv: r.id)
                case .group: self.pushOpen = PushOpen(channel: r.id, message: nil)
                }
                return
            }
            guard let self, Keychain.slot == slot else { return }
            self.showToast("It is no longer there.")
        }
    }

    /// It is (still) in the open account's store.
    private func has(_ r: KeptLists.Row) -> Bool {
        switch r.part {
        case .todo: return r.group.map { g in PersonalTodos.isPlace(g) ? personalTodos.contains { $0.id == r.id } : derive.tasks(g).contains { $0.id == r.id } } ?? false
        case .event: return derive.eventByKey(r.id) != nil
        case .message: return dms?.threads().contains { $0.conv == r.id } ?? false
        case .group: return derive.group(r.id) != nil
        }
    }

    /// The demo's other communities (`-all`).
    static func demoOthers() -> [OtherPlace] {
        var b = AccountEntry(slot: "demo-2", domain: "hillsidemakers.example", pubkey: "b")
        b.community = "Hillside Makers"; b.address = "sam@hillsidemakers.example"; b.role = "Member"
        var o = AccountEntry(slot: "demo-4", domain: "opensourcevillage.org", pubkey: "o")
        o.community = "Open Source Village"; o.address = "sam@opensourcevillage.org"; o.role = "Steward"
        let now = Int.now, day = Int(Calendar.current.startOfDay(for: .now).timeIntervalSince1970)
        func r(_ p: KeptLists.Part, _ id: String, _ t: String, _ l: String, _ at: Int, end: Int? = nil, new: Int? = nil) -> KeptLists.Row {
            .init(part: p, id: id, group: p == .todo ? "g" : nil, title: t, line: l, at: at, end: end, allDay: p == .event ? false : nil, new: new)
        }
        return [
            OtherPlace(entry: b, kept: KeptLists(pubkey: "b", at: now - 5400, asking: 0, rows: [
                r(.todo, "t", "Order the birch plywood", "#workshop", now - 600),
                r(.event, "e", "Open workshop night", "The old forge · going", day + 2 * 86_400 + 19 * 3600, end: day + 2 * 86_400 + 22 * 3600),
                r(.message, "m", "Tomas Reed", "The saw is fixed, come and try it", now - 900, new: 1),
                r(.group, "g", "Lathe group", "Mia: Friday works for me", now - 1200, new: 3)])),
            OtherPlace(entry: o, kept: KeptLists(pubkey: "o", at: now - 86_400, asking: 2, rows: [
                r(.event, "e", "Planning call", "Online meeting · you host", day + 86_400 + 10 * 3600, end: day + 86_400 + 11 * 3600),
                r(.message, "m", "Priya Nair", "You: See you there", now - 90_000)])),
        ]
    }
}

/// "Hillside Makers · as of 14:05", with its colour; the live one's has no time.
struct CommunityLine: View {
    let entry: AccountEntry
    var asOf: Int? = nil
    var body: some View {
        HStack(spacing: 5) {
            RoundedRectangle(cornerRadius: 3, style: .continuous).fill(AccountSwitch.color(entry).gradient).frame(width: 10, height: 10).accessibilityHidden(true)
            Text(AccountSwitch.title(entry) + (asOf.map { " · as of " + CommunityLine.time($0) } ?? "")).lineLimit(1)
        }
        .font(.caption).foregroundStyle(.secondary)
        .accessibilityIdentifier(asOf == nil ? "community-live" : "community-other")
    }
    static func time(_ t: Int) -> String {
        let d = Date(timeIntervalSince1970: TimeInterval(t))
        if Calendar.current.isDateInToday(d) { return Format.time(t) }
        if Calendar.current.isDateInYesterday(d) { return "yesterday" }
        return d.formatted(.dateTime.day().month(.abbreviated))
    }
}

/// Under a row of the live community, while all are shown: whose it is. IN: where the row's words begin.
private struct SaysCommunity: ViewModifier {
    @EnvironmentObject var model: AppModel
    let inset: CGFloat
    let place: AppTab
    func body(content: Content) -> some View {
        if model.showsAll(place), let e = model.liveEntry {
            VStack(alignment: .leading, spacing: 3) { content; CommunityLine(entry: e).padding(.leading, inset) }
        } else { content }
    }
}
extension View {
    func saysCommunity(_ inset: CGFloat, in place: AppTab) -> some View { modifier(SaysCommunity(inset: inset, place: place)) }
}
extension AppModel {
    /// With more communities on this phone: the one a conversation or a group on screen is in, and so the one
    /// that is written in (the rows of Messages don't say it: MSG-118).
    var writesIn: String? { others.isEmpty ? nil : config.name }

    /// The open account, as the lists name it.
    var liveEntry: AccountEntry? {
        if isDemo { var a = AccountEntry(slot: "", domain: config.domain, pubkey: nil); a.community = config.name; return a }
        return accounts.open
    }
}

/// A conversation, a group or a to-do of another community. No circle to tick, no button: a tap opens it there.
struct OtherLine: View {
    @EnvironmentObject var model: AppModel
    let o: OtherRow
    /// It says which community it is from; in Messages it never does (MSG-118).
    var named = true
    var body: some View {
        let new = o.row.new ?? 0
        Button { model.open(o) } label: {
            // (a to-do's circle and words stand where the open community's do)
            HStack(alignment: .top, spacing: o.row.part == .todo ? 6 : 12) {
                if o.row.part == .todo {
                    Image(systemName: "circle").font(.title2).foregroundStyle(.tertiary).frame(width: 42, height: 28).accessibilityHidden(true)
                } else if named { AccountTile(entry: o.entry, size: 40) }
                else { FaceCircle(name: o.row.title, picture: nil, seed: o.row.id, size: 40) }
                VStack(alignment: .leading, spacing: 2) {
                    Text(o.row.title).font(.body.weight(new > 0 ? .semibold : .medium)).foregroundStyle(.primary).lineLimit(o.row.part == .todo ? 3 : 1)
                    if !o.row.line.isEmpty { Text(o.row.line).font(.subheadline).foregroundStyle(new > 0 ? .primary : .secondary).lineLimit(1) }
                    if named { CommunityLine(entry: o.entry, asOf: o.asOf) }
                }
                Spacer(minLength: 4)
                if o.row.part != .todo {
                    VStack(alignment: .trailing, spacing: 4) {
                        Text(Format.brief(o.row.at)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        if new > 0 { CountBadge(n: new) }
                    }
                    .padding(.top, 2).fixedSize()
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .rowLine(52)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Opens it in " + AccountSwitch.title(o.entry))
        .accessibilityIdentifier("other-row")
    }
}

/// At a list's end: the communities nothing is known of yet on this phone.
struct OthersToOpen: View {
    @EnvironmentObject var model: AppModel
    let place: AppTab
    var body: some View {
        if model.showsAll(place) {
            ForEach(model.others.filter { $0.kept == nil }) { o in
                Button { model.switchAccount(o.entry.slot) } label: {
                    HStack(spacing: 12) {
                        AccountTile(entry: o.entry, size: 28).frame(width: 40)
                        Text("Open \(AccountSwitch.title(o.entry)) once to see it here.").font(.subheadline).foregroundStyle(.secondary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("other-to-open")
            }
        }
    }
}
