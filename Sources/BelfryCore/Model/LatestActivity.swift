import Foundation

// "Latest activity" on Today (UI-94, UI-111): who did what across the belfry. Everyone's, only from
// places the viewer can read, never a private conversation (none is in this log). The same person,
// kind and place within an hour is one row with a count. What was written is never in it.

public struct LatestActivity: Hashable, Sendable, Identifiable {
    public enum Did: String, Hashable, Sendable { case posted, replied, addedTodo, took, assigned, completed, addedEvent, going, maybe, voted, startedGroup }
    /// The newest event of the row.
    public let id: String
    public let at: Int
    public let who: String
    public let did: Did
    /// The channel or group (empty: none).
    public let group: String
    /// What a tap opens: a message's or to-do's id, an event's key.
    public let target: String
    public var count = 1
    /// `assigned`: to whom ("" = everybody).
    public var to: String?

    /// After the person's name. NAME: of the person a to-do was given to.
    public func words(to name: String?) -> String {
        let n = count
        switch did {
        case .posted: return n == 1 ? "posted" : "sent \(n) messages"
        case .replied: return n == 1 ? "replied" : "sent \(n) replies"
        case .addedTodo: return n == 1 ? "added a to-do" : "added \(n) to-dos"
        case .took: return n == 1 ? "took a to-do" : "took \(n) to-dos"
        case .assigned: return n == 1 ? "assigned " + (name ?? "someone") : "assigned \(n) to-dos"
        case .completed: return n == 1 ? "completed a to-do" : "completed \(n) to-dos"
        case .addedEvent: return n == 1 ? "added an event" : "added \(n) events"
        case .going: return n == 1 ? "is going" : "is going to \(n) events"
        case .maybe: return n == 1 ? "might go" : "might go to \(n) events"
        case .voted: return n == 1 ? "voted" : "voted \(n) times"
        case .startedGroup: return n == 1 ? "started a group" : "started \(n) groups"
        }
    }
    public var kind: String {
        switch did {
        case .posted: return "Message"
        case .replied: return "Reply"
        case .addedTodo, .took, .assigned, .completed: return "To-do"
        case .addedEvent, .going, .maybe: return "Event"
        case .voted: return "Proposal"
        case .startedGroup: return "Group"
        }
    }
    public var icon: String {
        switch did {
        case .posted, .replied: return "text.bubble"
        case .addedTodo, .took, .assigned: return "checklist"
        case .completed: return "checkmark.circle"
        case .addedEvent, .going, .maybe: return "calendar"
        case .voted: return "checkmark.seal"
        case .startedGroup: return "person.3"
        }
    }
}

extension Derive {
    static let latestDays = 14, latestKept = 30
    /// Where the belfry tests itself (UI-111): by id, never by name.
    static func testPlace(_ h: String) -> Bool { h == "tests" || h.hasPrefix("pod-tests-") }

    /// Newest first, at most LIMIT rows; worked out once per snapshot.
    public func latestActivity(limit: Int = 5, now: Int = Int(Date().timeIntervalSince1970)) -> [LatestActivity] {
        if let c = latestCache { return Array(c.prefix(limit)) }
        let since = now - Derive.latestDays * 86_400
        let gone = deleted()
        var can = [String: Bool]()
        func readable(_ h: String) -> Bool {
            if let c = can[h] { return c }
            let ok: Bool = {
                // a place whose details have not arrived: not known if it is private, so not shown
                guard !Derive.hiddenPlace(h), !Derive.testPlace(h), let g = group(h), g.named else { return false }
                return !(g.closed || g.isPrivate) || g.members.contains(me)
            }()
            can[h] = ok
            return ok
        }
        func recent(_ k: Int) -> [NostrEvent] { ofKind(k).filter { $0.createdAt >= since && !gone.contains($0.id) } }
        var all = [LatestActivity]()
        func add(_ e: NostrEvent, _ did: LatestActivity.Did, _ h: String?, _ target: String, who: String? = nil, to: String? = nil) {
            guard let h, readable(h) else { return }
            let who = who ?? authorOf(e)
            // about people: what the belfry itself writes (its checks, its notes) is not news (the lead, 2026-12-25)
            if belfryKeys.contains(who) { return }
            all.append(LatestActivity(id: e.id, at: e.createdAt, who: who, did: did, group: h, target: target, to: to))
        }
        for e in recent(9) where !e.content.isEmpty { add(e, .posted, e.tag("h"), e.id) }
        for e in recent(1111) where !e.content.isEmpty { add(e, .replied, e.tag("h"), e.id) }
        for e in recent(2100) { add(e, .addedTodo, e.tag("h"), e.id) }
        for e in recent(2101) {
            guard let t = e.tag("e"), !gone.contains(t) else { continue }
            switch e.tag("action") {
            case "claim": add(e, .took, e.tag("h"), t)
            case "assign": if e.tag("p") != nil || e.tag("each") == "1" { add(e, .assigned, e.tag("h"), t, to: e.tag("p") ?? "") }
            case "done": add(e, .completed, e.tag("h"), t)
            default: break
            }
        }
        for ev in calendar {
            let place = ev.channels.first(where: readable) ?? ev.groupId
            if ev.ev.createdAt >= since { add(ev.ev, .addedEvent, place, ev.d, who: ev.creator) }
            for (pk, r) in ev.rsvpEvents where r.createdAt >= since {
                switch ev.rsvps[pk] {
                case .accepted?: add(r, .going, place, ev.d, who: pk)
                case .tentative?: add(r, .maybe, place, ev.d, who: pk)
                default: break
                }
            }
        }
        let polls = Dictionary(proposals.compactMap { p in p.poll.map { ($0.ev.id, p) } }, uniquingKeysWith: { a, _ in a })
        for e in recent(1018) {
            guard let id = e.tag("e"), let p = polls[id], p.poll?.votes[e.pubkey] != nil else { continue }
            add(e, .voted, p.groupId, p.coord, who: e.pubkey)
        }
        for e in recent(9007) { add(e, .startedGroup, e.tag("h"), e.tag("h") ?? "") }
        all.sort { $0.at != $1.at ? $0.at > $1.at : $0.id < $1.id }
        // a row takes in what the same person did of the same kind in the same place in the hour before it
        var rows = [LatestActivity](), open = [String: Int]()
        for a in all {
            let key = a.who + "|" + a.did.rawValue + "|" + a.group
            if let i = open[key], rows[i].at - a.at <= 3600 { rows[i].count += 1; continue }
            if rows.count >= Derive.latestKept { break }
            open[key] = rows.count
            rows.append(a)
        }
        latestCache = rows
        return Array(rows.prefix(limit))
    }
}
