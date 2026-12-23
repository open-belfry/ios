import Foundation

// Activity previews (canvas one-shape/action-previews, 2026-11-22; docs/one-shape.md §3): an
// action about an item shows in a channel's feed as one line, "<first name> <verb>: <item>",
// that opens a small preview of the item with its quick action. Collapsed by default; a preview
// that needs me starts open (a to-do on me, an event I haven't answered, a vote I haven't cast).
// Whether one is open is remembered on the device only.

public enum ActivityItem: Hashable, Sendable {
    /// A to-do (its id).
    case todo(String)
    /// A calendar event (its coordinate).
    case event(String)
    /// A proposal (its coordinate).
    case proposal(String)
}

public struct Activity: Hashable, Sendable, Identifiable {
    /// The event that is the action.
    public let id: String
    public let at: Int
    public let who: String
    /// "made a to-do", "finished", "is going", "might go", "voted".
    public let verb: String
    public let title: String
    public let item: ActivityItem
    /// An answer shown in the event's own conversation (one-shape/event-rsvp-line): a plain line,
    /// "You're going" / "Lina Moreau is going", since the event is the header there.
    public var own: Rsvp? = nil
    /// "gave … to X": the person a to-do was assigned to.
    public var to: String? = nil
    /// The SF Symbol of the item's kind.
    public var icon: String {
        switch item {
        case .todo: return verb == Activity.finished ? "checkmark.circle" : (verb == Activity.took || verb == Activity.gave) ? "person.badge.plus" : "checklist"
        case .event: return "calendar"
        case .proposal: return "checkmark.seal"
        }
    }

    public static let madeTodo = "made a to-do"
    public static let finished = "finished"
    public static let going = "is going"
    public static let maybe = "might go"
    public static let voted = "voted"
    public static let took = "took"
    public static let gave = "gave"
}

/// Which to-do events get a line in a channel's feed (SPEC 19.71, vectors/activity.json; the
/// lead's one rule for the three apps, 2026-11-30): made (2100), took (2101 claim), gave … to X
/// (2101 assign with a p), gave … to everybody (2101 assign with `["each","1"]` and no p; the lead,
/// 2026-12-22), marked done (2101 done). Never unassign (with each or not), working, undone /
/// reopened, edit, comments (2103), delete.
public enum ActivityRules {
    public static func todoVerb(kind: Int, action: String?, p: String?, each: Bool = false) -> String? {
        if kind == 2100 { return Activity.madeTodo }
        guard kind == 2101 else { return nil }
        switch action {
        case "claim": return Activity.took
        case "assign": return (p ?? "").isEmpty && !each ? nil : Activity.gave
        case "done": return Activity.finished
        default: return nil
        }
    }

    /// A line's words around the item's title (after the author's first name).
    /// The receiver's place in a "gave" line when it went to everybody.
    public static let everybody = "everybody"

    public static func words(verb: String, title: String, to: String?) -> (before: String, after: String) {
        switch verb {
        case Activity.finished: return (" marked ", " done")
        case Activity.took: return (" took ", "")
        case Activity.gave: return (" gave ", to.map { " to " + $0 } ?? "")
        default: return (" " + verb + ": ", "")
        }
    }
}

public extension Derive {
    /// A channel's activity lines, oldest first: to-dos made and finished, answers to the events
    /// whose card was sent here (going / maybe), votes on its proposals.
    func activities(_ groupId: String) -> [Activity] {
        if let c = activitiesCache[groupId] { return c }
        var out = [Activity]()
        let listId = Derive.listIdFor(groupId)
        let titles = Dictionary(tasksWithMoved(groupId).map { ($0.id, $0.title) }, uniquingKeysWith: { a, _ in a })
        for e in (taskEventsByList[listId] ?? []) where (e.kind == 2100 || e.kind == 2101) && e.tag("h") == groupId {
            let p = e.tag("p")
            let each = e.tag("each") == "1"
            // CH-109: no line for a move, nor for the state carried over with it
            if e.kind == 2101, TodoMove.carried(e.tags) { continue }
            guard let verb = ActivityRules.todoVerb(kind: e.kind, action: e.tag("action"), p: p, each: each) else { continue }
            let tid = e.kind == 2100 ? e.id : (e.tag("e") ?? "")
            guard let t = titles[tid] else { continue }
            var a = Activity(id: e.id, at: e.createdAt, who: e.pubkey, verb: verb, title: t, item: .todo(tid))
            // to a person by name, else to everybody (`TodoTask.everybodyKey`)
            if verb == Activity.gave { a.to = (p ?? "").isEmpty ? TodoTask.everybodyKey : p }
            out.append(a)
        }
        for ev in calendar where ev.channels.contains(groupId) {
            for (pk, r) in ev.rsvpEvents {
                let s = ev.rsvps[pk]
                guard s == .accepted || s == .tentative else { continue }
                out.append(Activity(id: r.id, at: r.createdAt, who: pk, verb: s == .accepted ? Activity.going : Activity.maybe,
                                    title: ev.title, item: .event(ev.coord)))
            }
        }
        // the event's own conversation: every answer (going, maybe, can't go) as a plain line
        if let ev = eventOfGroup(groupId), !ev.channels.contains(groupId) {
            for l in rsvpLines(ev) {
                guard let r = ev.rsvpEvents[l.pubkey] else { continue }
                out.append(Activity(id: r.id, at: l.at, who: l.pubkey, verb: "", title: ev.title, item: .event(ev.coord), own: l.rsvp))
            }
        }
        for p in proposalsIn(groupId) {
            guard let poll = p.poll else { continue }
            var latest = [String: NostrEvent]()
            for x in ofKind(1018) where x.tag("e") == poll.ev.id {
                if let o = latest[x.pubkey], o.createdAt > x.createdAt { continue }
                latest[x.pubkey] = x
            }
            for (pk, x) in latest where poll.votes[pk] != nil {
                out.append(Activity(id: x.id, at: x.createdAt, who: pk, verb: Activity.voted, title: p.title, item: .proposal(p.coord)))
            }
        }
        out.sort { $0.at != $1.at ? $0.at < $1.at : $0.id < $1.id }
        activitiesCache[groupId] = out
        return out
    }

    /// The preview starts open: the item waits for me (a to-do on me and not done; an event to
    /// come I haven't answered; a proposal open for votes I haven't voted on).
    func activityNeedsMe(_ a: Activity, groupId: String, now: Int) -> Bool {
        guard !me.isEmpty else { return false }
        switch a.item {
        case .todo(let tid):
            guard let t = tasksWithMoved(groupId).first(where: { $0.id == tid }) else { return false }
            return t.openFor(me)
        case .event(let coord):
            guard let ev = calendar.first(where: { $0.coord == coord }) else { return false }
            return (ev.end ?? ev.start) > now && ev.rsvps[me] == nil
        case .proposal(let coord):
            guard let p = proposals.first(where: { $0.coord == coord }) else { return false }
            return p.status == .voting && p.poll != nil && myVote(p) == nil
        }
    }
}
