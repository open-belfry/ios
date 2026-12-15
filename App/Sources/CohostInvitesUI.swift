import BelfryCore
import SwiftUI

// Co-host invitations where people look (boards events/cohost-cal-two, -cal-many, -list,
// -list-swipe, -list-undo, -list-open; GET /me/cohost-invites, docs/checkin.md 2026-12-15): an
// invitee outside the event's group may never open the event, so the Calendar says it. One or two:
// a line each at the top of Calendar; three or more: one line with the count, pushing the list.
// A row opens the event with its banner (events/cohost-banner); the list's swipe is the shortcut
// (UI-78: Accept / Decline at once, Undo for 8 s, nothing sent meanwhile). Ignore stays on the
// banner and is this device's own: one set of ignored invitation ids for the banner and the list.

extension AppModel {
    /// The invitations to show: this account's, not ignored here, not answered or held for Undo.
    var pendingCohostInvites: [CohostInviteItem] {
        guard cohostInvitesOf == me else { return [] }
        let ignored = cohostIgnored
        return cohostInvites.filter { !ignored.contains($0.id) && heldDecisions[Self.cohostKey($0)] == nil && !cohostAccepted.contains($0.d) }
    }

    static func cohostKey(_ i: CohostInviteItem) -> String { "co:" + i.id }

    /// The stored list at once, then the belfry's answer (never for guests or while reading as one).
    func loadCohostInvites() async {
        if cohostInvitesOf != me {
            cohostInvites = engine?.db.get("cohost-invites", as: [CohostInviteItem].self) ?? []
            cohostInvitesOf = me
        }
        if isDemo || engine?.localOnly == true { cohostInvites = demoCohostInvites(); return }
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
        let label = accept ? "Co-host of \(i.title)" : "Declined \(i.title)"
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
        case "cohostcal": n = 2
        case "cohostcalmany", "cohostlist", "cohostundo", "cohostopen": n = 8
        default: n = 0
        }
        let d = derive
        let events = d.eventsIn(.upcoming, now: .now).filter { !$0.hosts.contains(me) && $0.creator != me }
        guard n > 0, !events.isEmpty else { return [] }
        return (0..<n).map { k in
            let e = events[k % events.count]
            let start = e.start + (k / events.count) * 7 * 86400
            return CohostInviteItem(id: "demo-co-\(k)", d: e.d, link: e.link, title: e.title, start: start,
                                    by: d.displayName(e.creator), picture: nil, at: Int.now - [7200, 86400, 86400, 7200, 4 * 86400][k % 5])
        }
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

/// The top of Calendar (boards events/cohost-cal-two, -cal-many): a line per invitation when
/// there are one or two, else one line with the count (the Members pending line's shape).
struct CohostCalendarLines: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        let list = model.pendingCohostInvites
        if !list.isEmpty {
            Section {
                if list.count <= 2 {
                    ForEach(list) { i in
                        NavigationLink(value: EventRoute(key: i.link)) {
                            HStack(spacing: 12) {
                                InviterFace(i: i, size: 32)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(verbatim: "\(i.by) invited you to co-host").font(.body)
                                    Text(verbatim: cohostSubline(i)).font(.subheadline).foregroundStyle(.secondary)
                                }
                            }
                        }
                        .accessibilityIdentifier("cohost-line")
                    }
                } else {
                    NavigationLink(value: PlaceRoute.cohostInvites) {
                        HStack(spacing: 12) {
                            FacePile(list: Array(list.prefix(3)))
                            Text("\(list.count) invitations to co-host").font(.body)
                            Spacer(minLength: 8)
                            CountBadge(n: list.count, tint: .red).accessibilityHidden(true)
                        }
                    }
                    .accessibilityIdentifier("cohost-pending")
                }
            }
        }
    }

    private func cohostSubline(_ i: CohostInviteItem) -> String {
        guard let s = i.start else { return i.title }
        let day = Date(timeIntervalSince1970: TimeInterval(s)).formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated))
        return i.title + " · " + day
    }
}

/// Up to three inviters' faces, overlapping.
private struct FacePile: View {
    let list: [CohostInviteItem]
    var body: some View {
        HStack(spacing: -8) {
            ForEach(list) { i in
                InviterFace(i: i, size: 26).overlay(Circle().stroke(Color(.systemBackground), lineWidth: 2))
            }
        }
        .accessibilityHidden(true)
    }
}

/// Invitations to co-host (board events/cohost-list): soonest first, a row per event (the date,
/// its title, who invited and when); no buttons; a tap opens the event, a swipe answers with Undo.
struct CohostInvitesScreen: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        let _ = model.version
        let list = model.pendingCohostInvites
        List {
            Section {
                ForEach(list) { i in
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
                if list.isEmpty { Text("No invitations to co-host.").foregroundStyle(.secondary) }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Invitations to co-host")
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom) { DecisionUndoBar().animation(.snappy, value: model.heldDecisions.count) }
        .refreshable { await model.loadCohostInvites() }
        .task {
            await model.loadCohostInvites()
            // screenshots (demo data only): the Undo bar after accepting the first one
            if model.launch.screen == "cohostundo", model.engine?.localOnly == true, let first = model.pendingCohostInvites.first {
                try? await Task.sleep(nanoseconds: 700_000_000)
                withAnimation { model.answerCohostSwiped(first, accept: true) }
            }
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
    let i: CohostInviteItem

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
                Text(verbatim: i.title).font(.body.weight(.semibold)).lineLimit(2)
                HStack(spacing: 6) {
                    InviterFace(i: i, size: 18)
                    Text(verbatim: i.by + " · " + CohostInviteRow.when(i.at)).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                }
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("cohost-row")
    }
}
