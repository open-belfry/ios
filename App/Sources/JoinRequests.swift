import BelfryCore
import SwiftUI

// Requests to join as messages, decided by a swipe or on the opened request (Home canvas,
// "Accept / Decline are instant", note n-home-instant; boards home/members-request-post, -open,
// -swipe, -undo, -accepted, -accepted-offline, -failed, -vouch-who, groups/request-post,
// -request-thread, -requests-accepted, -requests-failed, -request-empty; open-belfry/server
// UI-71, UI-78, UI-79, ONB-84; web chat effd96a / bca4d9e, src/core/requests.ts):
// - no Accept / Decline in a list: the row opens the request, where they are, with the error
//   line's space kept under them; a swipe is the shortcut (right = Accept, left = Decline);
// - a decision shows at once and is held 8 s with Undo; only then does it go to the outbox
//   (leaving the app sends what is held, never lost, never twice);
// - the accepted person is in the list at once, "Accepted by you", with the decision's mark
//   (none while held, the clock while it waits, one tick until the belfry has made them a member);
// - a refusal puts the row back with a red mark: "Could not be accepted" / "Could not be declined";
// - a vouch is the 👍 chip: tap vouches (or takes it back), a long press shows who and when.

/// A decision held for Undo.
struct HeldDecision: Identifiable {
    let key: String
    /// "Lina Moreau accepted"
    let label: String
    let approve: Bool
    let until: Date
    let go: @MainActor () -> Void
    var id: String { key }
}

/// Someone accepted on this device lately (a day), shown in the list before the belfry confirms.
struct AcceptedHere: Codable, Hashable, Identifiable {
    let key: String
    let name: String
    let pubkey: String?
    /// The group they were accepted in; nil: the belfry.
    let group: String?
    let at: Date
    var id: String { key }
}

/// One request to join, whatever it is for: the row, the opened request and the swipe read this.
struct JoinRequest: Identifiable {
    enum Kind { case belfry(BelfryRequest), agent(AgentRequest), group(Channel, BelfryCore.Application) }
    let kind: Kind
    let key: String
    let name: String
    let pubkey: String?
    /// "Asks to join Riverside Commons", "Asks to be your agent", "Asks to follow #Tool library"
    let asks: String
    /// "to join Riverside Commons" (the opened request's second title line)
    let to: String
    /// The group's question, when it asks one
    let question: String?
    /// Their own words (plain text)
    let text: String
    let at: Date?
    let guestLine: String?
    let tag: String?
    let canDecide: Bool
    let isAgent: Bool
    /// The 👍 chip: who vouched and when; nil: no vouching here
    let vouch: Vouches?
    var id: String { key }

    struct Vouches {
        let who: [String]
        let at: [String: Int]
        let count: Int
        let mine: Bool
        let canVouch: Bool
        /// How many it takes, when vouches let someone in
        let needed: Int?
    }
}

/// A request's key, pushed.
struct JoinRequestKey: Hashable, Identifiable { let key: String; var id: String { key } }

extension AppModel {
    static let undoSeconds: TimeInterval = 8

    // ---- what waits ----------------------------------------------------------------------------

    /// Everything on Members' "Waiting for you": agents (admins), people asking to join the belfry,
    /// requests to my groups; without the ones held for Undo.
    func waitingRequests() -> [JoinRequest] {
        let d = derive
        let admin = d.isCommunityAdmin
        var out = [JoinRequest]()
        if admin { out += agentRequests.map(joinRequest) }
        out += belfryRequests.map { joinRequest($0, admin: admin) }
        for x in d.groupRequests() { out += x.list.map { joinRequest(x.group, $0) } }
        return out.filter { heldDecisions[$0.key] == nil }
    }

    /// Requests to group G I can act on (its followers screen / page).
    func groupJoinRequests(_ g: Channel) -> [JoinRequest] {
        let d = derive
        let list = d.canAdmin(g) ? g.applications : d.groupRequestsFor(g)
        return list.map { joinRequest(g, $0) }.filter { heldDecisions[$0.key] == nil }
    }

    func joinRequest(_ key: String) -> JoinRequest? {
        if let r = waitingRequests().first(where: { $0.key == key }) { return r }
        for g in groups where key.hasPrefix("g:\(g.id):") {
            if let r = groupJoinRequests(g).first(where: { $0.key == key }) { return r }
        }
        return nil
    }

    private func joinRequest(_ a: AgentRequest) -> JoinRequest {
        JoinRequest(kind: .agent(a), key: "a:\(a.id)", name: a.name.isEmpty ? "An agent" : a.name, pubkey: a.pubkey,
                    asks: a.forMe ? "Asks to be your agent" : "Asks to join \(config.name)",
                    to: a.forMe ? "to be your agent" : "to join \(config.name)", question: nil, text: a.about,
                    at: JoinRequestTime.parse(a.created), guestLine: nil, tag: "agent", canDecide: true, isAgent: true, vouch: nil)
    }

    private func joinRequest(_ p: BelfryRequest, admin: Bool) -> JoinRequest {
        let vouching = membership.accept == "vouches"
        let by = p.vouchesBy ?? []
        var who = by.map(\.pubkey)
        if p.vouched && !who.contains(me) { who.append(me) }
        let at = Dictionary(by.filter { $0.at > 0 }.map { ($0.pubkey, $0.at) }, uniquingKeysWith: { a, _ in a })
        let v = JoinRequest.Vouches(who: who, at: at, count: max(p.vouches, who.count), mine: p.vouched,
                                    canVouch: vouching || !admin, needed: vouching ? membership.vouches : nil)
        return JoinRequest(kind: .belfry(p), key: "p:\(p.id)", name: p.name.isEmpty ? "Someone" : p.name, pubkey: p.pubkey,
                           asks: "Asks to join \(config.name)", to: "to join \(config.name)", question: nil, text: p.motivation,
                           at: JoinRequestTime.parse(p.created), guestLine: p.isGuest ? BelfryCore_guestLine(p) : nil,
                           tag: p.isGuest ? "guest" : nil, canDecide: admin, isAgent: false, vouch: v)
    }

    private func joinRequest(_ g: Channel, _ a: BelfryCore.Application) -> JoinRequest {
        let d = derive
        let who = d.vouchesFor(g, a)
        let labels = d.vouchLabels()[a.id] ?? [:]
        let at = Dictionary(who.compactMap { pk in labels[pk].map { (pk, $0.at) } }, uniquingKeysWith: { x, _ in x })
        let verb = g.followsIt ? "follow" : "join"
        let label = d.eventOfGroup(g.id)?.title ?? (g.followsIt ? "#" + g.name : g.name)
        let admin = d.canAdmin(g)
        let v: JoinRequest.Vouches? = g.vouches > 0 || !who.isEmpty
            ? JoinRequest.Vouches(who: who, at: at, count: who.count, mine: who.contains(me), canVouch: !g.admins.contains(me) && g.vouches > 0,
                                  needed: g.vouches > 0 ? g.vouches : nil)
            : nil
        return JoinRequest(kind: .group(g, a), key: "g:\(g.id):\(a.pubkey)", name: name(a.pubkey), pubkey: a.pubkey,
                           asks: "Asks to \(verb) \(label)", to: "to \(verb) \(label)",
                           question: g.prompt.flatMap { $0.isEmpty ? nil : $0 }, text: a.answer,
                           at: a.at > 0 ? Date(timeIntervalSince1970: TimeInterval(a.at)) : nil, guestLine: nil,
                           tag: d.kindLabel(a.pubkey), canDecide: admin, isAgent: false, vouch: v)
    }

    // ---- deciding ------------------------------------------------------------------------------

    /// Accept or decline R: shown at once, held 8 s with Undo, then queued (UI-78).
    func decide(_ r: JoinRequest, approve: Bool) {
        let label: String
        switch r.kind {
        case .agent: label = "\(r.name) \(approve ? "let in as your agent" : "declined")"
        default: label = "\(r.name) \(approve ? "accepted" : "declined")"
        }
        var local: AcceptedHere?
        var go: @MainActor () -> Void
        switch r.kind {
        case .belfry(let p):
            local = AcceptedHere(key: r.key, name: r.name, pubkey: p.pubkey, group: nil, at: Date())
            go = { [weak self] in Task { _ = await self?.decideApplication(p.id, approve: approve) } }
        case .agent(let a):
            go = { [weak self] in Task { _ = await self?.decideAgentRequest(a.id, approve: approve) } }
        case .group(let g, let a):
            local = AcceptedHere(key: r.key, name: r.name, pubkey: a.pubkey, group: g.id, at: Date())
            if let x = derive.eventRequest(group: g.id, applicant: a.pubkey) {
                // an event's request: as the event decides (POST /events/<d>/decide, its ticket), never a
                // member-signed 9000 a co-host by role can't sign (the lead, 2026-12-09)
                go = { [weak self] in Task { _ = await self?.decide(x.event, a.pubkey, approve: approve, ticket: x.application?.ticket, application: x.application?.ev) } }
            } else {
                go = { [weak self] in Task { _ = await self?.decideGroupRequest(g, a.pubkey, approve: approve) } }
            }
        }
        hold(r.key, label: label, approve: approve, local: approve ? local : nil, go: go)
    }

    private func hold(_ key: String, label: String, approve: Bool, local: AcceptedHere?, go: @escaping @MainActor () -> Void) {
        holdTasks[key]?.cancel()
        refusedDecisions[key] = nil
        heldDecisions[key] = HeldDecision(key: key, label: label, approve: approve, until: Date().addingTimeInterval(Self.undoSeconds), go: go)
        if let local { addAccepted(local) }
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        holdTasks[key] = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(Self.undoSeconds * 1_000_000_000))
            guard !Task.isCancelled, let self, let h = self.heldDecisions.removeValue(forKey: key) else { return }
            self.holdTasks[key] = nil
            h.go()
        }
    }

    /// Undo: nothing was sent; the request is back as it was.
    func undoDecision(_ key: String) {
        holdTasks.removeValue(forKey: key)?.cancel()
        heldDecisions[key] = nil
        dropAccepted(key)
    }

    /// Leaving the app: what is held goes now.
    func flushHeldDecisions() {
        for (key, h) in heldDecisions {
            holdTasks.removeValue(forKey: key)?.cancel()
            heldDecisions[key] = nil
            h.go()
        }
    }

    /// The belfry (or the relay) refused a decision for good: the row is back with a red mark,
    /// nothing stays stuck in the outbox.
    func decisionRefused(_ item: OutboxItem) {
        let cal = derive.calendar
        guard let k = Decisions.key(item, eventGroup: { d in cal.first { $0.d == d }?.groupId }) else { return }
        refusedDecisions[k.key] = k.approve
        dropAccepted(k.key)
        engine?.cancel(item.localId)
        if k.key.hasPrefix("p:"), let id = Int(k.key.dropFirst(2)) { decidedApplications.remove(id) }
        if k.key.hasPrefix("a:"), let id = Int(k.key.dropFirst(2)) { decidedAgentRequests.remove(id) }
        Task { await loadRequests(force: true) }
    }

    /// "Could not be accepted" / "Could not be declined" for R, or nil.
    func refusal(_ r: JoinRequest) -> String? {
        if let approve = refusedDecisions[r.key] { return approve ? "Could not be accepted" : "Could not be declined" }
        switch r.kind {
        case .belfry(let p) where p.failed: return "Could not be accepted"
        case .agent(let a) where a.failed: return "Could not be let in"
        default: return nil
        }
    }

    // ---- accepted at once ----------------------------------------------------------------------

    private func addAccepted(_ a: AcceptedHere) {
        loadAccepted()
        acceptedHere = acceptedHere.filter { $0.key != a.key } + [a]
        saveAccepted()
    }

    private func dropAccepted(_ key: String) {
        guard acceptedHere.contains(where: { $0.key == key }) else { return }
        acceptedHere.removeAll { $0.key == key }
        saveAccepted()
    }

    private func saveAccepted() { if engine?.localOnly != true { engine?.db.set("req-accepted", acceptedHere) } }

    func loadAccepted() {
        guard acceptedHere.isEmpty, let kept = engine?.db.get("req-accepted", as: [AcceptedHere].self) else { return }
        acceptedHere = kept.filter { Date().timeIntervalSince($0.at) < 86400 }
    }

    /// People accepted here (in GROUP; nil: the belfry) not yet a member for real, minus NOT
    /// (who the list shows already).
    func acceptedShown(group: String?, members: Set<String>) -> [AcceptedHere] {
        acceptedHere.filter { a in
            a.group == group && Date().timeIntervalSince(a.at) < 86400 && !(a.pubkey.map { members.contains($0) } ?? false)
        }
    }

    /// The accepted row's mark: none while held (nothing sent) or online under 2 s; the clock
    /// while it waits; one tick once the belfry has it.
    func acceptedMark(_ a: AcceptedHere) -> SendMark? {
        if heldDecisions[a.key] != nil { return nil }
        let cal = derive.calendar
        let waiting = (engine?.outboxItems() ?? []).first { Decisions.key($0, eventGroup: { d in cal.first { $0.d == d }?.groupId })?.key == a.key && $0.status != .failed }
        guard let waiting else { return .one }
        if online && Date().timeIntervalSince1970 - TimeInterval(waiting.createdAt) < 2 { return nil }
        return .clock
    }

    // ---- vouching ------------------------------------------------------------------------------

    /// Tap on the 👍 chip: vouch, or take my vouch back.
    func toggleVouch(_ r: JoinRequest) {
        guard let v = r.vouch, v.canVouch else { return }
        switch r.kind {
        case .belfry(let p):
            let now = Int(Date().timeIntervalSince1970)
            belfryRequests = belfryRequests.map { $0.id == p.id ? $0.vouching(!v.mine, me: me, at: now) : $0 }
            if let engine, !engine.localOnly {
                engine.enqueueCall(Decisions.vouchCall(base: config.apiBase, id: p.id, on: !v.mine), display: callDisplay(Decisions.applications))
            }
        case .group(let g, let a):
            vouch(g, a, on: !v.mine)
        case .agent:
            break
        }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }
}

/// "Guest in #garden since 12 Nov, invited by Ana"
private func BelfryCore_guestLine(_ p: BelfryRequest) -> String { guestLine(p) }

enum JoinRequestTime {
    /// The belfry's "2026-12-05 09:40:00" (UTC) or an ISO date.
    static func parse(_ s: String) -> Date? {
        guard !s.isEmpty else { return nil }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        for fmt in ["yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd'T'HH:mm:ssZ"] {
            f.dateFormat = fmt
            if let d = f.date(from: String(s.prefix(fmt.count + 6))) ?? f.date(from: s) { return d }
        }
        return ISO8601DateFormatter().date(from: s)
    }
}
