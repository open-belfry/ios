import Foundation

// A person's latest activity, shown on their profile (Xavier, 29 Nov: "by going on the profile of
// someone, I should be able to see that, oh, they just signed up for this event, or created an
// event, or created a to-do, completed a to-do"). Built only from what this device already holds
// (nothing is fetched for it), so it never shows what the viewer can't read; private messages
// never count. The person is the author the groups key signed for, when it did (`authorOf`).

public struct PersonActivity: Hashable, Sendable, Identifiable {
    public enum What: Hashable, Sendable {
        /// a message or a reply in a group (its first line)
        case wrote(text: String)
        case createdEvent(title: String)
        /// going / maybe / can't go
        case rsvp(Rsvp, title: String)
        case createdTodo(title: String)
        case completedTodo(title: String)
        case createdGroup
    }
    public let id: String
    public let at: Int
    public let what: What
    /// the group it happened in (empty: none)
    public let group: String
    /// what a tap opens: an event's key, a message's id
    public let target: String?
}

extension Derive {
    /// PK's latest activity, newest first, at most LIMIT.
    public func personActivity(of pk: String, limit: Int = 10) -> [PersonActivity] {
        var out = [PersonActivity]()
        let gone = deleted()
        // UI-62's hard limits: never a DM (none are in this log), never a group the viewer can't read
        // (a closed or private one they're not in), never a deleted message
        func readable(_ h: String) -> Bool {
            if h.isEmpty { return true }
            guard let g = group(h) else { return false }
            return !(g.closed || g.isPrivate) || g.members.contains(me)
        }
        func add(_ e: NostrEvent, _ w: PersonActivity.What, group: String? = nil, target: String? = nil) {
            guard readable(group ?? e.tag("h") ?? ""), readable(e.tag("h") ?? "") else { return }
            out.append(PersonActivity(id: e.id, at: e.createdAt, what: w, group: group ?? e.tag("h") ?? "", target: target ?? e.id))
        }
        // messages and replies in groups
        for k in [9, 1111] {
            for e in ofKind(k) where authorOf(e) == pk && !e.content.isEmpty && !gone.contains(e.id) {
                let first = e.content.split(whereSeparator: \.isNewline).first.map(String.init) ?? e.content
                add(e, .wrote(text: first.sliceUnits(140)))
            }
        }
        // events made, and answered
        for ev in calendar {
            if ev.creator == pk { add(ev.ev, .createdEvent(title: ev.title), target: ev.d) }
        }
        for ev in calendar {
            guard let r = ev.rsvpEvents[pk], let st = ev.rsvps[pk] else { continue }
            add(r, .rsvp(st, title: ev.title), group: "", target: ev.d)
        }
        // to-dos made and completed
        var titles = [String: String]()
        for e in ofKind(2100) {
            titles[e.id] = e.content
            if authorOf(e) == pk, !gone.contains(e.id) { add(e, .createdTodo(title: e.content.sliceUnits(140))) }
        }
        for e in ofKind(2101) where authorOf(e) == pk && e.tag("action") == "done" {
            guard let t = e.tag("e"), let title = titles[t] else { continue }
            add(e, .completedTodo(title: title.sliceUnits(140)), target: t)
        }
        // groups started
        for e in ofKind(9007) where authorOf(e) == pk { add(e, .createdGroup) }
        return Array(out.sorted { $0.at != $1.at ? $0.at > $1.at : $0.id < $1.id }.prefix(limit))
    }
}
