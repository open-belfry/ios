import Foundation

/// To-dos in any private conversation (open-belfry/server CH-103, docs/encrypted.md §30b; Xavier,
/// 2026-12-16: "in a DM conversation like in any group conversation anyone should be able to add
/// todos assign and update them"). The usual 2100 / 2101 / 2103 as RUMORS of a people conversation
/// (format 3: one 8572 copy per person, §6): `p` = every participant (exactly that set), no `h`, no
/// `t`. Personal to-dos (§30, `PersonalTodos`) are the case of a conversation of one.
/// Port of the web's src/core/convtodos.ts (chat 08cf133); checked by vectors/dm-todos.json and
/// vectors/personal-todos.json. Pure: no store, no network.
public enum ConvTodos {
    public static let todo = 2100, action = 2101, comment = 2103
    public static let actions: Set<String> = ["claim", "unclaim", "working", "idle", "done", "undone", "assign", "unassign", "delete"]

    private static func vals(_ r: NostrEvent, _ k: String) -> [String] { r.tags.filter { $0.count > 1 && $0[0] == k }.map { $0[1] } }
    private static func one(_ r: NostrEvent, _ k: String) -> String? { let v = vals(r, k); return v.count == 1 ? v[0] : nil }
    private static func trimmed(_ s: String) -> String { s.jsTrim() }

    /// Why a rumor found in the conversation of PEOPLE (every participant, me included) is dropped,
    /// or nil to keep it. The words are for people; apps compare only kept or dropped.
    public static func dropWhy(_ r: NostrEvent, people: [String]) -> String? {
        guard r.kind == todo || r.kind == action || r.kind == comment else { return "not a to-do kind" }
        if !vals(r, "h").isEmpty || !vals(r, "t").isEmpty { return "an h or t tag: a channel’s to-do" }
        let want = Array(Set(people)).sorted(), ps = Array(Set(vals(r, "p"))).sorted()
        if ps != want { return "its p are not the conversation’s people" }
        if !want.contains(r.pubkey) { return "its author is not a participant" }
        if r.kind == todo { return trimmed(r.content).isEmpty ? "no title" : nil }
        guard let e = one(r, "e"), Enc.isKey(e) else { return "no single e" }
        if r.kind == comment { return trimmed(r.content).isEmpty ? "an empty comment" : nil }
        guard let a = one(r, "action"), actions.contains(a) else { return "an unknown action" }
        if a == "assign" || a == "unassign" {
            let to = vals(r, "to")
            if to.count != 1 { return "assign / unassign without one to" }
            if !want.contains(to[0]) { return "to names someone outside the conversation" }
        }
        return nil
    }

    /// The people of the conversation a to-do rumor is written for: its `p` set (in format 3 the
    /// conversation key already holds exactly those people, §6).
    public static func people(of r: NostrEvent) -> [String] { Array(Set(vals(r, "p").filter(Enc.isKey))).sorted() }

    /// The conversation's to-dos from its rumors (any order): kept rumors only, in date order (the
    /// same second: by id). Any participant adds, claims, assigns and updates; only the author
    /// deletes. PENDING: ids still on their way. In the order they were made.
    public static func fold(_ rumors: [NostrEvent], people: [String], pending: Set<String> = []) -> [TodoTask] {
        let kept = rumors.filter { dropWhy($0, people: people) == nil }.sorted { ($0.createdAt, $0.id) < ($1.createdAt, $1.id) }
        var tasks = [String: TodoTask]()
        var order = [String]()
        for r in kept {
            if r.kind == todo {
                guard tasks[r.id] == nil else { continue }
                var t = TodoTask(id: r.id, title: trimmed(r.content).sliceUnits(300), author: r.pubkey, pending: pending.contains(r.id), source: nil)
                t.madeAt = r.createdAt
                t.due = due(r)
                tasks[r.id] = t
                order.append(r.id)
                continue
            }
            guard let tid = one(r, "e"), var t = tasks[tid] else { continue }
            if r.kind == comment {
                t.comments.append(TaskComment(author: r.pubkey, text: r.content.sliceUnits(2000), at: r.createdAt))
                tasks[tid] = t
                continue
            }
            let to = one(r, "to")
            switch one(r, "action") ?? "" {
            case "claim": t.assignee = r.pubkey; t.claimed = true
            case "unclaim": if t.assignee == r.pubkey { t.assignee = nil; t.claimed = false }
            case "assign": t.assignee = to; t.claimed = false
            case "unassign": if t.assignee == to { t.assignee = nil; t.claimed = false }
            case "done": t.done = true; t.doneAt = r.createdAt
            case "undone": t.done = false; t.doneAt = nil
            case "delete":
                if r.pubkey == t.author { tasks[tid] = nil; order.removeAll { $0 == tid } }
                continue
            default: break   // working / idle: known, nothing to show yet
            }
            tasks[tid] = t
        }
        return order.compactMap { tasks[$0] }
    }

    /// One step of a to-do as the conversation shows it (CH-103 boards: "Lina made a to-do",
    /// "Lina is on Book the hall", "Lina marked Print the poster done"). Kept steps only, in date
    /// order; steps of a deleted to-do and comments are left out (they show on the to-do).
    public struct Step: Hashable, Sendable, Identifiable {
        public let id: String
        public let who: String
        /// made | claim | unclaim | assign | unassign | done | undone | working | idle
        public let verb: String
        public let task: String
        public let title: String
        public let to: String?
        public let at: Int
    }

    public static func steps(_ rumors: [NostrEvent], people: [String]) -> [Step] {
        let live = Dictionary(fold(rumors, people: people).map { ($0.id, $0.title) }, uniquingKeysWith: { a, _ in a })
        return rumors.filter { dropWhy($0, people: people) == nil && $0.kind != comment }
            .sorted { ($0.createdAt, $0.id) < ($1.createdAt, $1.id) }
            .compactMap { r in
                let task = r.kind == todo ? r.id : (one(r, "e") ?? "")
                guard let title = live[task] else { return nil }
                let verb = r.kind == todo ? "made" : (one(r, "action") ?? "")
                if verb == "delete" { return nil }
                return Step(id: r.id, who: r.pubkey, verb: verb, task: task, title: title, to: one(r, "to"), at: r.createdAt)
            }
    }

    /// The 2100's due date: one `due` tag of digits only (a positive number); anything else is
    /// ignored and the to-do kept (vectors/dm-todos.json, chat bc6d58d).
    static func due(_ r: NostrEvent) -> Int? {
        guard let v = one(r, "due"), !v.isEmpty, v.utf8.allSatisfy({ $0 >= 48 && $0 <= 57 }), let n = Int(v), n > 0 else { return nil }
        return n
    }

    /// What the conversation's header shows: open, of them assigned, done.
    public struct State: Equatable, Sendable {
        public var open = 0, assigned = 0, done = 0
        public init(open: Int = 0, assigned: Int = 0, done: Int = 0) { self.open = open; self.assigned = assigned; self.done = done }
    }

    public static func state(_ todos: [TodoTask]) -> State {
        let open = todos.filter { !$0.done }
        return State(open: open.count, assigned: open.filter { $0.assignee != nil }.count, done: todos.count - open.count)
    }

    /// §30b: each person's copy is silent (no push), except the copy to the person an assignment
    /// gives the to-do to, when that is not its sender (they are told).
    public static func silentCopy(_ r: NostrEvent, recipient: String) -> Bool {
        if r.kind == action, one(r, "action") == "assign", one(r, "to") == recipient, recipient != r.pubkey { return false }
        return true
    }

    // ---- writing ---------------------------------------------------------------------------------

    /// The tags of a to-do rumor in the conversation of PEOPLE: p = every participant, then the rest.
    public static func tags(_ people: [String], _ more: [Tag] = []) -> [Tag] {
        Array(Set(people)).sorted().map { ["p", $0] } + more
    }

    /// DUE: ["due", <unix seconds>] on the 2100, as a channel's to-do (§30b, the lead 2026-12-16).
    public static func create(title: String, people: [String], me: String, at: Int, due: Int? = nil) -> NostrEvent {
        GiftWrap.rumor(kind: todo, pubkey: me, tags: tags(people, due.map { [["due", String($0)]] } ?? []), content: title, createdAt: at)
    }

    /// ACTION: claim | unclaim | working | idle | done | undone | assign | unassign | delete; TO for
    /// assign / unassign (a participant).
    public static func step(_ task: String, _ a: String, to: String? = nil, people: [String], me: String, at: Int) -> NostrEvent {
        var more: [Tag] = [["e", task], ["action", a]]
        if let to { more.append(["to", to]) }
        return GiftWrap.rumor(kind: action, pubkey: me, tags: tags(people, more), content: "", createdAt: at)
    }

    public static func remark(_ task: String, text: String, people: [String], me: String, at: Int) -> NostrEvent {
        GiftWrap.rumor(kind: comment, pubkey: me, tags: tags(people, [["e", task]]), content: text, createdAt: at)
    }
}
