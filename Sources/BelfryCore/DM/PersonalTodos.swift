import Foundation

/// Personal to-dos (open-belfry/server CH-102, docs/encrypted.md §30; web chat 0b0c290; Xavier,
/// 2026-12-15: "yes for personal todos"). No new kind and no new place: the usual to-do kinds
/// (2100 = the to-do, its title as content; 2101 = an action on it; 2103 = a comment) carried as a
/// RUMOR inside Notes to myself, by the same path as any note (format 3: the 8572 copy to my own
/// account; format 2: the gift wrap to myself). End-to-end encrypted, on every device of mine.
/// - Written: `p` = me only; no `h`, no `t`; 2101 / 2103 point at the 2100 with `e`.
/// - Read only when the rumor's pubkey is mine, it has no `h`, and it has no `p` other than mine;
///   anything else of these kinds in a people conversation is dropped (vectors/personal-todos.json).
/// - Not messages: no unread count, no bubble. Shown in My to-dos ("Just me" where a channel's name
///   goes; a tap opens Notes to myself).
public enum PersonalTodos {
    /// The to-do kinds a personal to-do may use (2102 is a channel's list: never here).
    public static let kinds: ClosedRange<Int> = 2100...2103
    /// The place a personal to-do is said to be in, wherever the app passes a to-do's group.
    public static let place = "@me"
    /// Where a channel's name goes.
    public static let label = "Just me"

    public static func isPlace(_ group: String) -> Bool { group == place }

    /// A rumor of these kinds that is a personal to-do of mine (else: dropped).
    public static func keep(_ rumor: NostrEvent, me: String) -> Bool {
        guard kinds.contains(rumor.kind), !me.isEmpty, rumor.pubkey == me else { return false }
        if rumor.tags.contains(where: { $0.first == "h" }) { return false }
        return rumor.tagValues("p").allSatisfy { $0 == me }
    }

    // ---- writing ---------------------------------------------------------------------------------

    public static func create(title: String, me: String, at: Int) -> NostrEvent {
        GiftWrap.rumor(kind: 2100, pubkey: me, tags: [["p", me]], content: title, createdAt: at)
    }

    /// ACTION: claim | unclaim | done | undone | delete
    public static func action(_ task: String, _ action: String, me: String, at: Int) -> NostrEvent {
        GiftWrap.rumor(kind: 2101, pubkey: me, tags: [["p", me], ["e", task], ["action", action]], content: "", createdAt: at)
    }

    public static func comment(_ task: String, text: String, me: String, at: Int) -> NostrEvent {
        GiftWrap.rumor(kind: 2103, pubkey: me, tags: [["p", me], ["e", task]], content: text, createdAt: at)
    }

    // ---- reading ---------------------------------------------------------------------------------

    /// My personal to-dos from their rumors (any order), in the order they were made; PENDING:
    /// the ids still on their way.
    public static func fold(_ rumors: [NostrEvent], me: String, pending: Set<String> = []) -> [TodoTask] {
        var tasks = [String: TodoTask]()
        var order = [String]()
        for e in rumors.filter({ keep($0, me: me) }).sorted(by: { ($0.createdAt, $0.kind, $0.id) < ($1.createdAt, $1.kind, $1.id) }) {
            if e.kind == 2100 {
                let title = e.content.jsTrim().sliceUnits(300)
                guard !title.isEmpty, tasks[e.id] == nil else { continue }
                order.append(e.id)
                var t = TodoTask(id: e.id, title: title, author: me, pending: pending.contains(e.id), source: nil)
                t.madeAt = e.createdAt
                tasks[e.id] = t
                continue
            }
            guard let tid = e.tag("e"), var t = tasks[tid] else { continue }
            if e.kind == 2103 {
                let text = e.content.jsTrim()
                if !text.isEmpty { t.comments.append(TaskComment(author: me, text: text.sliceUnits(2000), at: e.createdAt)) }
            } else if e.kind == 2101 {
                switch e.tag("action") ?? "" {
                case "claim": t.assignee = me; t.claimed = true
                case "unclaim": t.assignee = nil; t.claimed = false
                case "done": t.done = true; t.doneAt = e.createdAt
                case "undone": t.done = false; t.doneAt = nil
                case "delete": tasks[tid] = nil; order.removeAll { $0 == tid }; continue
                default: break
                }
            }
            tasks[tid] = t
        }
        return order.compactMap { tasks[$0] }
    }
}
