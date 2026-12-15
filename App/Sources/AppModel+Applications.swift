import BelfryCore
import Foundation

// Applications to an event, the hosts' side (open-belfry/server docs/event-applications.md at
// 5c602c1, EV-73 … EV-78; Xavier via the lead, 2026-12-15): an application goes to the event's
// hosts only, as a record of the belfry (never on a relay), and is a thread between the applicant
// and the hosts. Offline first: each event's list and each opened application are kept on the
// phone (kv `event-apps:<d>`, `event-app:<id>`) and shown at once; the belfry's copy follows.
// Every write is a call through the outbox (comments, reactions, decisions), shown at once:
// - a decision is ALWAYS `POST /events/<d>/decide` (by `application` id, or by `pubkey` for the
//   old kind still in the group), members included: a host never publishes a 9000 / 9001 for it,
//   so the belfry's payment rules hold;
// - a queued comment shows at the end of the thread with the clock; a refused one in red;
// - a queued reaction shows as if done.

extension AppModel {
    // ---- reading ---------------------------------------------------------------------------------

    /// The hosts' list of E as stored, with what waits in the outbox over it.
    func hostApplications(_ e: CalEvent) -> HostApplications? {
        guard var l = hostApps[e.d] else { return nil }
        l.applications = l.applications.map(withQueued)
        return l
    }

    /// How many wait for a host's word at E (records and the old kind; none before the list was read).
    func applicationsWaiting(_ e: CalEvent) -> Int {
        guard let l = hostApplications(e) else { return 0 }
        return l.applications.filter { $0.open && decisionQueued($0.id) == nil }.count + l.earlier.filter { earlierDecision(e, $0) == nil }.count
    }

    /// One application with its thread: the whole copy when it was opened, else the list's row.
    func application(_ e: CalEvent, _ id: String) -> EventApplicationRecord? {
        let r = appRecords[id] ?? hostApps[e.d]?.applications.first { $0.id == id }
        return r.map(withQueued)
    }

    /// The stored list first, then the belfry's (hosts only).
    func loadHostApplications(_ e: CalEvent) async {
        if hostApps[e.d] == nil, let l = engine?.db.get("event-apps:" + e.d, as: HostApplications.self) { hostApps[e.d] = l }
        if isDemo || engine?.localOnly == true {
            if hostApps[e.d] == nil { hostApps[e.d] = demoApplications(e) }
            return
        }
        guard !guestReading, let l = try? await api.eventApplications(link: e.link) else { return }
        hostApps[e.d] = l
        engine?.db.set("event-apps:" + e.d, l)
    }

    /// The stored application first, then the belfry's whole thread.
    func loadApplication(_ e: CalEvent, _ id: String) async {
        if appRecords[id] == nil, let r = engine?.db.get("event-app:" + id, as: EventApplicationRecord.self) { appRecords[id] = r }
        if isDemo || engine?.localOnly == true { return }
        guard !guestReading, let r = try? await api.eventApplication(link: e.link, id: id) else { return }
        appRecords[id] = r
        engine?.db.set("event-app:" + id, r)
        // the list's row follows what the thread says
        if var l = hostApps[e.d], let i = l.applications.firstIndex(where: { $0.id == id }) {
            var row = r; row.comments = []
            l.applications[i] = row
            hostApps[e.d] = l
            engine?.db.set("event-apps:" + e.d, l)
        }
    }

    // ---- writing ---------------------------------------------------------------------------------

    /// A host's comment on R: queued, shown at once at the end of the thread.
    func commentOnApplication(_ e: CalEvent, _ r: EventApplicationRecord, _ text: String) {
        let t = text.jsTrim()
        guard !t.isEmpty else { return }
        if isDemo || engine?.localOnly == true {
            demoAdd(r) { x in
                x.comments.append(ApplicationComment(id: "c_demo\(x.comments.count)", name: "You", picture: nil, role: "host",
                                                     at: .now, text: t, mine: true, reactions: []))
                x.commentCount = x.comments.count
            }
            return
        }
        let call = EventApplicationCalls.comment(api: config.apiBase, link: e.link, id: r.id, text: t.sliceUnits(8000))
        engine?.enqueueCall(call, display: callDisplay("/events/" + e.link + "/applications"))
    }

    /// Add (or take away) my EMOJI on R, or on its comment COMMENT.
    func reactOnApplication(_ e: CalEvent, _ r: EventApplicationRecord, _ emoji: String, comment: String? = nil) {
        let on: Bool
        if let comment { on = !(r.comments.first { $0.id == comment }?.reactions.contains { $0.emoji == emoji && $0.mine } ?? false) }
        else { on = !r.reactions.contains { $0.emoji == emoji && $0.mine } }
        if on { EmojiUsage.record(emoji) }
        if isDemo || engine?.localOnly == true {
            demoAdd(r) { x in
                if let comment, let i = x.comments.firstIndex(where: { $0.id == comment }) {
                    x.comments[i].reactions = ApplicationReaction.toggled(x.comments[i].reactions, emoji, on: on)
                } else if comment == nil {
                    x.reactions = ApplicationReaction.toggled(x.reactions, emoji, on: on)
                }
            }
            return
        }
        let call = EventApplicationCalls.react(api: config.apiBase, link: e.link, id: r.id, emoji: emoji, comment: comment, remove: !on)
        engine?.enqueueCall(call, display: callDisplay("/events/" + e.link + "/applications"))
    }

    /// Approve or decline R: `POST /events/<d>/decide {"application"}` through the outbox, shown at once.
    func decideApplication(_ e: CalEvent, _ r: EventApplicationRecord, approve: Bool) {
        if isDemo || engine?.localOnly == true {
            demoAdd(r) { x in x.state = approve ? (x.priced ? .approved : .in) : .declined; x.decidedAt = .now }
            return
        }
        let call = Decisions.eventCall(base: config.apiBase, d: e.d, pubkey: nil, application: r.id, approve: approve, ticket: nil)
        engine?.enqueueCall(call, display: callDisplay("/events/" + e.d + "/decide"))
    }

    /// Approve or decline one of the old kind (a 9021 still in the group): by its key, through the
    /// belfry as well; the 9000 / 9001 the belfry will publish shows at once (never signed here).
    func decideEarlier(_ e: CalEvent, _ a: EarlierApplication, approve: Bool) {
        let shown = EventActions.decide(e, pubkey: a.pubkey, approve: approve, ticketD: a.ticket)
        if isDemo || engine?.localOnly == true {
            engine?.enqueue(shown)
            if var l = hostApps[e.d] { l.earlier.removeAll { $0.pubkey == a.pubkey }; hostApps[e.d] = l }
            return
        }
        engine?.enqueueCall(Decisions.eventCall(base: config.apiBase, d: e.d, pubkey: a.pubkey, approve: approve, ticket: a.ticket), display: shown)
    }

    /// An earlier application decided on this device (queued or refused): approve?, else nil.
    func earlierDecision(_ e: CalEvent, _ a: EarlierApplication) -> Bool? {
        for i in engine?.outboxItems() ?? [] {
            if let k = Decisions.key(i, eventGroup: { $0 == e.d ? e.groupId : nil }), k.key == "g:\(e.groupId):\(a.pubkey)" { return k.approve }
        }
        return nil
    }

    /// A decision on application ID waiting in the outbox (or refused): approve? and whether it failed.
    func decisionQueued(_ id: String) -> (approve: Bool, failed: Bool)? {
        for i in engine?.outboxItems() ?? [] {
            if let k = Decisions.key(i), k.key == "ap:" + id { return (k.approve, i.status == .failed) }
        }
        return nil
    }

    /// After a call of this kind went through: read the event's list (and the open thread) again.
    func applicationCallDone(_ path: String) {
        let parts = path.split(separator: "/").map(String.init)
        guard let i = parts.firstIndex(of: "events"), i + 1 < parts.count else { return }
        let key = parts[i + 1].removingPercentEncoding ?? parts[i + 1]
        guard let e = derive.eventByLink(key) ?? derive.calendar.first(where: { $0.d == key }) else { return }
        Task { @MainActor in
            await loadHostApplications(e)
            if let j = parts.firstIndex(of: "applications"), j + 1 < parts.count { await loadApplication(e, parts[j + 1]) }
        }
    }

    // ---- what waits in the outbox, over the stored copy -------------------------------------------

    /// Queued comments (with the clock), reactions (as if done) and the decision (its state) over R.
    func withQueued(_ r: EventApplicationRecord) -> EventApplicationRecord {
        guard let items = engine?.outboxItems(), !items.isEmpty else { return r }
        var x = r
        for i in items.sorted(by: { $0.createdAt < $1.createdAt }) {
            guard let c = i.http else { continue }
            if let q = EventApplicationCalls.queuedComment(c), q.id == r.id {
                let id = (i.status == .failed ? "failed:" : "queued:") + i.localId
                x.comments.append(ApplicationComment(id: id, name: "You", picture: nil, role: "host", at: i.createdAt, text: q.text, mine: true, reactions: []))
                x.commentCount += 1
            } else if i.status == .queued, let q = EventApplicationCalls.queuedReaction(c), q.id == r.id {
                if let cid = q.comment, let k = x.comments.firstIndex(where: { $0.id == cid }) {
                    x.comments[k].reactions = ApplicationReaction.toggled(x.comments[k].reactions, q.emoji, on: q.on)
                } else if q.comment == nil {
                    x.reactions = ApplicationReaction.toggled(x.reactions, q.emoji, on: q.on)
                }
            } else if i.status == .queued, let k = Decisions.key(i), k.key == "ap:" + r.id, x.state == .pending {
                x.state = k.approve ? (x.priced ? .approved : .in) : .declined
            }
        }
        return x
    }

    /// Take away a refused comment from the outbox (its "Not sent" line's Delete).
    func dropFailedComment(_ localId: String) { engine?.dropOutbox(localId) }

    // ---- the applicant's side --------------------------------------------------------------------

    /// Where I stand with E: the relay's word, else what the belfry said (`me.applied`…) or what I
    /// sent from this device (an application is no longer a 9021 the relay shows).
    func myEventState(_ e: CalEvent) -> MyState {
        let s = derive.myState(e)
        guard s == .none || s == .host else { return s }
        if let a = eventViewers[e.d]?.applied {
            switch a { case "declined": return .declined; case "waitlist": return .waitlist; default: return .applied }
        }
        if let a = appliedHere[e.d] { return a == "waitlist" ? .waitlist : .applied }
        return s
    }

    // ---- the demo ----------------------------------------------------------------------------------

    private func demoAdd(_ r: EventApplicationRecord, _ change: (inout EventApplicationRecord) -> Void) {
        var x = appRecords[r.id] ?? r
        change(&x)
        appRecords[x.id] = x
        if var l = hostApps[x.eventD], let i = l.applications.firstIndex(where: { $0.id == x.id }) {
            var row = x; row.comments = []
            l.applications[i] = row
            hostApps[x.eventD] = l
        }
    }

    /// The demo's applications to the garden work day (Sam hosts it): Gus asks with a thread, Lina
    /// asks, Ben was approved for Lunch and may pay; Emma's 9021 is the old kind.
    func demoApplications(_ e: CalEvent) -> HostApplications {
        guard e.d == "2026-gwday1" else { return HostApplications(applications: [], earlier: [], at: .now) }
        let now = Int.now
        func rec(_ id: String, _ name: String, _ who: String, _ t: String, _ title: String, priced: Bool, _ state: EventApplicationRecord.State,
                 _ answer: String, _ ago: Int, comments: [ApplicationComment] = [], reactions: [ApplicationReaction] = []) -> EventApplicationRecord {
            EventApplicationRecord(id: id, eventD: e.d, eventLink: e.link, eventTitle: e.title, ticket: e.d + ":" + t, ticketTitle: title,
                                   priced: priced, waitlist: false, state: state, answer: answer, created: now - ago,
                                   lastActivity: comments.last?.at ?? now - ago, decidedAt: state == .pending ? nil : now - ago / 2,
                                   name: name, picture: nil, pubkey: Demo.signer(who).pubkey, emailKnown: true, reactions: reactions,
                                   comments: comments, commentCount: comments.count, canPay: state == .approved)
        }
        let gus = [
            ApplicationComment(id: "c_demo_g1", name: "Dev Patel", picture: nil, role: "host", at: now - 3 * 3600,
                               text: "Lovely! Could you do the morning, 10 to 12?", mine: false, reactions: [ApplicationReaction(emoji: "👍", count: 1, mine: true)]),
            ApplicationComment(id: "c_demo_g2", name: "Gus", picture: nil, role: "applicant", at: now - 2 * 3600,
                               text: "Yes, the morning works. I’ll bring my own gloves.", mine: false, reactions: []),
        ]
        let apps = [
            rec("ap_demogus00001", "Gus", "ben", "help", "Helping hand", priced: false, .pending,
                "I can show how to start a compost heap, and I have a wheelbarrow.", 5 * 3600, comments: gus,
                reactions: [ApplicationReaction(emoji: "🙏", count: 1, mine: false)]),
            rec("ap_demolina0001", "Lina Moreau", "lina", "help", "Helping hand", priced: false, .pending,
                "Seeds from my grandmother’s tomatoes, and two free hands.", 26 * 3600),
            rec("ap_demoben00001", "Ben", "ben", "lunch", "Lunch", priced: true, .approved,
                "Vegetarian, please. Happy to wash up after.", 30 * 3600),
        ]
        return HostApplications(applications: apps, earlier: [], at: now)
    }
}

private extension Int {
    static var now: Int { Int(Date().timeIntervalSince1970) }
}
