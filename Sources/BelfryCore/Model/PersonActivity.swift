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
    /// SKIP: to-dos shown in the profile's To-dos section (UI-64): their lines are left out here.
    public func personActivity(of pk: String, limit: Int = 10, skip: Set<String> = []) -> [PersonActivity] {
        var out = [PersonActivity]()
        let gone = self.gone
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
                // the whole first line (up to 1000): the screen shortens links first, then cuts by lines,
                // so an address is never cut before it is shortened (a bare "https://" was shown)
                add(e, .wrote(text: first.sliceUnits(1000)))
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
            if authorOf(e) == pk, !gone.contains(e.id), !skip.contains(e.id) { add(e, .createdTodo(title: e.content.sliceUnits(140))) }
        }
        for e in ofKind(2101) where authorOf(e) == pk && e.tag("action") == "done" {
            guard let t = e.tag("e"), !gone.contains(t), !skip.contains(t), let title = titles[t] else { continue }
            add(e, .completedTodo(title: title.sliceUnits(140)), target: t)
        }
        // groups started
        for e in ofKind(9007) where authorOf(e) == pk { add(e, .createdGroup) }
        return Array(out.sorted { $0.at != $1.at ? $0.at > $1.at : $0.id < $1.id }.prefix(limit))
    }
}

// UI-64 (Xavier, 29 Nov: "If the profile has claimed todos or recently done todos always show them
// first. Then a different section for latest activity."): a profile's to-dos, first. Working on now
// (a fresh heartbeat), then on it (claimed or given), then done lately (the last 14 days, at most 5,
// by them: on it when done, or the one who ticked it). Only in groups the viewer can read.
public struct PersonTodo: Hashable, Sendable, Identifiable {
    public let group: String
    public let task: TodoTask
    public var id: String { task.id }
    /// GROUP: a channel's id, or the app's place of a conversation ("dm:<conv>").
    public init(group: String, task: TodoTask) { self.group = group; self.task = task }
}

public struct PersonTodos: Hashable, Sendable {
    public var working = [PersonTodo]()
    public var onIt = [PersonTodo]()
    public var done = [PersonTodo]()
    public init() {}
    public var isEmpty: Bool { working.isEmpty && onIt.isEmpty && done.isEmpty }
    /// The to-dos shown here: Recent activity leaves their lines out.
    public var ids: Set<String> { Set((working + onIt + done).map(\.task.id)) }
}

extension Derive {
    public static let doneLatelyDays = 14
    public static let doneLatelyMax = 5

    public func personTodos(of pk: String, now: Int = Int(Date().timeIntervalSince1970)) -> PersonTodos {
        var out = PersonTodos()
        let ticked = todosTicked(by: pk)
        let since = now - Derive.doneLatelyDays * 86400
        for g in profileTodoGroups() {
            for t in tasks(g.id).map({ $0.seen(by: pk) }) {
                if t.openFor(pk) {
                    if t.isWorking(now: now) { out.working.append(PersonTodo(group: g.id, task: t)) } else { out.onIt.append(PersonTodo(group: g.id, task: t)) }
                } else if t.done, let at = t.doneAt, at >= since, t.isOn(pk) || ticked.contains(t.id) {
                    out.done.append(PersonTodo(group: g.id, task: t))
                }
            }
        }
        out.working.sort { ($0.task.beat ?? 0) > ($1.task.beat ?? 0) }
        out.onIt.sort { $0.task.madeAt != $1.task.madeAt ? $0.task.madeAt > $1.task.madeAt : $0.task.id < $1.task.id }
        out.done = Array(out.done.sorted { ($0.task.doneAt ?? 0) > ($1.task.doneAt ?? 0) }.prefix(Derive.doneLatelyMax))
        // CH-126: by name first, then everybody's
        out.working = out.working.namedFirst(); out.onIt = out.onIt.namedFirst(); out.done = out.done.namedFirst()
        return out
    }

    /// One person's to-dos of today, for their To-dos column (boards todo-column/one-person,
    /// -phone-one-person): the open ones on them and the ones done since DAYSTART (on them, or
    /// ticked by them), in the same groups as `personTodos`, in the order they were made.
    public func personTodosToday(of pk: String, dayStart: Int) -> [PersonTodo] {
        let ticked = todosTicked(by: pk)
        var out = [PersonTodo]()
        for g in profileTodoGroups() {
            for t in tasks(g.id).map({ $0.seen(by: pk) }) {
                let open = t.openFor(pk)
                let doneToday = t.done && (t.doneAt ?? 0) >= dayStart && (t.isOn(pk) || ticked.contains(t.id))
                if open || doneToday { out.append(PersonTodo(group: g.id, task: t)) }
            }
        }
        return out.sorted { $0.task.madeAt != $1.task.madeAt ? $0.task.madeAt < $1.task.madeAt : $0.task.id < $1.task.id }.namedFirst()
    }

    /// The groups a profile's to-dos come from: the listed ones the viewer may read.
    private func profileTodoGroups() -> [Group] {
        groups().filter { g in !Derive.hiddenPlace(g.id) && (!(g.closed || g.isPrivate) || g.members.contains(me)) }
    }

    /// The to-dos PK marked done themselves.
    private func todosTicked(by pk: String) -> Set<String> {
        var ticked = Set<String>()
        for e in ofKind(2101) where authorOf(e) == pk && e.tag("action") == "done" { if let t = e.tag("e") { ticked.insert(t) } }
        return ticked
    }
}

public extension Derive {
    /// UI-68 "Active in": each place of ACTIVITY (newest first) once, with its latest time, most
    /// recent first. Only what the viewer may read: ACTIVITY is already filtered (UI-62).
    static func activeIn(_ activity: [PersonActivity]) -> [(group: String, at: Int)] {
        var seen = Set<String>(), out = [(group: String, at: Int)]()
        for a in activity where !a.group.isEmpty && !seen.contains(a.group) {
            seen.insert(a.group)
            out.append((a.group, a.at))
        }
        return out
    }
}
