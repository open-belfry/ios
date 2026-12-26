import BelfryCore
import SwiftUI

// Co-host invitations in Calendar's Invited (boards events/cohost-cal-many, -list, -list-swipe,
// -list-undo, -list-open, redrawn on Xavier's comment 2026-12-15; GET /me/cohost-invites,
// docs/checkin.md): an invitee outside the event's group may never open the event, so Calendar
// says it. No line on top of Calendar: the Invited filter shows how many invitations are new
// (event and co-host together; opening Invited clears it) and Calendar in the tab bar a dot.
// Invited lists "To co-host" first, then the event invitations, each soonest first. A row opens
// the event with its banner (events/cohost-banner); a co-host row's swipe is the shortcut (UI-78:
// Accept / Decline at once, Undo for 8 s, nothing sent meanwhile). Ignore stays on the banner and
// is this device's own: one set of ignored invitation ids for the banner and the list.

extension AppModel {
    /// The invitations to show: this account's, not ignored here, not answered or held for Undo.
    var pendingCohostInvites: [CohostInviteItem] {
        // demo (screenshots): made from the demo's events when read, as they may arrive after the first read
        let demo = isDemo || engine?.localOnly == true
        guard demo || cohostInvitesOf == me else { return [] }
        let ignored = cohostIgnored
        return (demo ? demoCohostInvites() : cohostInvites).filter { !ignored.contains($0.id) && heldDecisions[Self.cohostKey($0)] == nil && !cohostAccepted.contains($0.d) }
    }

    static func cohostKey(_ i: CohostInviteItem) -> String { "co:" + i.id }

    /// What Invited holds now, by key: "co:<id>" per co-host invitation, "ev:<coord>" per event invitation.
    var invitedKeys: Set<String> {
        Set(pendingCohostInvites.map { "co:" + $0.id } + calendar(.invited).map { "ev:" + $0.coord })
    }

    /// Invitations not seen on Invited yet (this device, this account): the number on Invited and the tab's dot.
    var newInvitedCount: Int {
        let seen = Set(UserDefaults.standard.stringArray(forKey: Self.perAccount("invited-seen")) ?? [])
        return invitedKeys.subtracting(seen).count
    }

    /// Invited is open: what it shows counts as seen.
    func markInvitedSeen() {
        let key = Self.perAccount("invited-seen")
        let now = invitedKeys
        let had = Set(UserDefaults.standard.stringArray(forKey: key) ?? [])
        guard !now.isSubset(of: had) else { return }
        // only what is still invited is kept, so the list stays short
        UserDefaults.standard.set(Array(now), forKey: key)
        objectWillChange.send()
    }

    /// The stored list at once, then the belfry's answer (never for guests or while reading as one).
    func loadCohostInvites() async {
        if cohostInvitesOf != me {
            cohostInvites = engine?.db.get("cohost-invites", as: [CohostInviteItem].self) ?? []
            cohostInvitesOf = me
        }
        if isDemo || engine?.localOnly == true { return }
        guard !guestReading, !derive.amGuest else { return }
        let who = me
        guard let got = try? await api.myCohostInvites(), who == me else { return }
        cohostInvites = got
        engine?.db.set("cohost-invites", got)
    }

    /// The banner answered (or found nothing to answer) for the event D: its row goes.
    func dropCohostInvite(d: String) {
        guard cohostInvites.contains(where: { $0.d == d }) else { return }
        cohostInvites.removeAll { $0.d == d }
        engine?.db.set("cohost-invites", cohostInvites)
    }

    /// A swipe in the list: gone at once, held 8 s with Undo, then answered on the event.
    func answerCohostSwiped(_ i: CohostInviteItem, accept: Bool) {
        let title = derive.shownWords(i.title)
        let label = accept ? "Co-host of \(title)" : "Declined \(title)"
        hold(Self.cohostKey(i), label: label, approve: accept, local: nil) { [weak self] in
            Task { await self?.sendCohostAnswer(i, accept: accept) }
        }
    }

    private func sendCohostAnswer(_ i: CohostInviteItem, accept: Bool) async {
        if !(isDemo || engine?.localOnly == true) {
            do { _ = try await api.answerCohost(d: i.d, accept: accept) } catch let x as ApiError {
                // nothing to answer any more (lapsed, withdrawn, the event over): the row goes, with the reason
                if ["no_invite", "event_over", "cancelled", "archived"].contains(x.code) { dropCohostInvite(d: i.d) }
                showToast(x.message)
                return
            } catch {
                showToast(BelfryAPI.network)
                return
            }
        }
        dropCohostInvite(d: i.d)
        eventViewers[i.d]?.cohostInvite = nil
        if accept { cohostAccepted.insert(i.d) }
    }

    /// Demo data only: the screenshots' invitations, from the demo's own upcoming events.
    private func demoCohostInvites() -> [CohostInviteItem] {
        let n: Int
        switch launch.screen ?? "" {
        case "cohostcalmany", "cohostlist", "cohostundo", "cohostopen": n = 8
        default: n = 0
        }
        let d = derive
        // demo: Sam hosts most demo events; the ones he doesn't come first (their banner opens in cohostopen)
        let upcoming = d.eventsIn(.upcoming, now: .now)
        let events = upcoming.filter { !$0.hosts.contains(me) } + upcoming.filter { $0.hosts.contains(me) }
        guard n > 0, !events.isEmpty else { return [] }
        let made: [CohostInviteItem] = (0..<n).map { k in
            let e = events[k % events.count]
            let start = e.start + (k / events.count) * 7 * 86400
            return CohostInviteItem(id: "demo-co-\(k)", d: e.d, link: e.link, title: e.title, start: start,
                                    by: d.displayName(e.creator == me ? Demo.signer(["dev", "ben", "ana"][k % 3]).pubkey : e.creator), picture: nil, at: Int.now - [7200, 86400, 86400, 7200, 4 * 86400][k % 5])
        }
        return made.sorted { ($0.start ?? 0) < ($1.start ?? 0) }
    }
}

/// The inviter's face: their picture when the belfry gave one, else their initial.
struct InviterFace: View {
    let i: CohostInviteItem
    var size: CGFloat = 32
    var body: some View {
        if let p = i.picture, let url = URL(string: p) {
            CachedImage(url: url) { phase in
                if let img = phase.image { img.resizable().scaledToFill() } else { LetterFace(name: i.by, size: size) }
            }
            .frame(width: size, height: size).clipShape(Circle())
            .accessibilityHidden(true)
        } else {
            LetterFace(name: i.by, size: size)
        }
    }
}

/// "now", "12 min ago", "2 h ago", "yesterday", "Fri", "Nov 6": when it was sent (board events/cohost-list).
extension CohostInviteRow {
    static func when(_ at: Int, now: Int = .now) -> String {
        let d = max(0, now - at)
        if d < 60 { return "now" }
        if d < 3600 { return "\(d / 60) min ago" }
        if d < 86400 { return "\(d / 3600) h ago" }
        let date = Date(timeIntervalSince1970: TimeInterval(at))
        if Calendar.current.isDateInYesterday(date) { return "yesterday" }
        if d < 6 * 86400 { return date.formatted(.dateTime.weekday(.abbreviated)) }
        return date.formatted(.dateTime.month(.abbreviated).day())
    }
}

/// One invitation: the date chip (month over day), the event's title, the inviter and when.
struct CohostInviteRow: View {
    @EnvironmentObject var model: AppModel
    let i: CohostInviteItem
    /// an event invitation's inviter (their face from their profile)
    var pubkey: String? = nil

    var body: some View {
        HStack(spacing: 12) {
            VStack(spacing: 0) {
                if let s = i.start {
                    let date = Date(timeIntervalSince1970: TimeInterval(s))
                    Text(date.formatted(.dateTime.month(.abbreviated))).font(.caption2.weight(.semibold)).foregroundStyle(.red)
                    Text(date.formatted(.dateTime.day())).font(.title3.weight(.semibold)).monospacedDigit()
                } else {
                    Image(systemName: "calendar").font(.title3).foregroundStyle(.secondary)
                }
            }
            .frame(width: 44, height: 44)
            .background(Color(.secondarySystemFill), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .accessibilityHidden(i.start == nil)
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: model.derive.shownWords(i.title)).font(.body.weight(.semibold)).lineLimit(2)
                HStack(spacing: 6) {
                    if let pubkey { Avatar(pubkey: pubkey, size: 18) } else { InviterFace(i: i, size: 18) }
                    Text(verbatim: i.by + " · " + CohostInviteRow.when(i.at)).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                }
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("cohost-row")
    }
}

/// Invited (boards events/cohost-list, -list-swipe, -list-undo): "To co-host" first, then the
/// event invitations, each soonest first; a row opens the event; a co-host row's swipe answers.
struct InvitedSections: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        let co = model.pendingCohostInvites
        let evs = model.calendar(.invited).sorted { $0.start < $1.start }
        if co.isEmpty && evs.isEmpty {
            Section {
                Text("No invitations waiting.").font(.subheadline).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity).padding(.vertical, 24)
                    .listRowBackground(Color.clear)
            }
        }
        if !co.isEmpty {
            Section {
                ForEach(co) { i in
                    NavigationLink(value: EventRoute(key: i.link)) { CohostInviteRow(i: i) }
                        .swipeActions(edge: .leading, allowsFullSwipe: true) {
                            Button { withAnimation { model.answerCohostSwiped(i, accept: true) } } label: {
                                Label("Accept", systemImage: "checkmark")
                            }
                            .tint(.green)
                            .accessibilityIdentifier("cohost-swipe-accept")
                        }
                        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                            Button { withAnimation { model.answerCohostSwiped(i, accept: false) } } label: {
                                Label("Decline", systemImage: "xmark")
                            }
                            .tint(.red)
                            .accessibilityIdentifier("cohost-swipe-decline")
                        }
                }
            } header: { header("To co-host · \(co.count)") }
        }
        if !evs.isEmpty {
            Section {
                ForEach(evs) { e in
                    NavigationLink(value: EventRoute(key: e.coord, ticket: nil)) {
                        CohostInviteRow(i: CohostInviteItem(id: e.coord, d: e.d, link: e.link, title: e.title, start: e.start,
                                                            by: model.derive.displayName(e.author), picture: nil, at: e.ev.createdAt),
                                        pubkey: e.author)
                    }
                }
            } header: { header("Invited · \(evs.count)") }
        }
    }

    private func header(_ t: String) -> some View {
        Text(verbatim: t).font(.title3.bold()).foregroundStyle(.primary).textCase(nil).padding(.horizontal, -4)
    }
}
