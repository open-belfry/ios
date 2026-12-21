import Foundation

// The to-do in one shape (canvas one-shape/todo-*, 2026-11-22; wire: docs/one-shape.md §3).
// Due date: ["due", "<unix seconds>"] on the kind 2100; the author's newest kind 1010 edit
// replaces the tags (its due wins; an edit without one clears it). Shown first in the pull-down,
// never in the header. The conversation weaves in quiet lines: made, took it, assigned, done,
// reopened, set the due date.

public enum TodoDue {
    /// A positive integer `due` tag, else nil.
    public static func parse(_ tags: [Tag]) -> Int? {
        guard let t = tags.first(where: { $0.count >= 2 && $0[0] == "due" }), let n = Int(t[1]), n > 0 else { return nil }
        return n
    }

    public static let descriptionLimit = 2000

    /// The ["description", Markdown] tag, trimmed, ≤ 2000 units; empty = none.
    public static func description(_ tags: [Tag]) -> String? {
        guard let t = tags.first(where: { $0.count >= 2 && $0[0] == "description" }) else { return nil }
        let s = t[1].jsTrim().sliceUnits(descriptionLimit)
        return s.isEmpty ? nil : s
    }

    /// The description shown (vectors/one-shape.json "description"): the tag, else SOURCE (the
    /// message it was made from) trimmed, when not empty and not exactly the trimmed TITLE.
    public static func resolve(tags: [Tag], title: String, source: String?) -> String? {
        if let d = description(tags) { return d }
        guard let src = source?.jsTrim(), !src.isEmpty, src != title.jsTrim() else { return nil }
        return src
    }
}

/// One quiet line in a to-do's conversation, or a comment.
public struct TodoEntry: Hashable, Sendable, Identifiable {
    public enum What: Hashable, Sendable {
        case made(from: String?)          // the author of the message it was made from
        case claimed
        case assigned(to: String)
        case unassigned(who: String)
        case letGo
        case everybody                    // given to everybody (CH-118)
        case notEverybody                 // taken off everybody
        case done
        case reopened
        case due(Int?)
        case comment(String)
    }
    public let id: String
    public let author: String
    public let at: Int
    public let what: What
    /// A comment's pictures and files (its imeta tags): pictures show under it, not as file lines.
    public var media: [Media] = []

    /// "added a picture" / "added 3 pictures" / "added a file": a comment that is only attachments.
    public static func addedLine(_ media: [Media]) -> String? {
        guard !media.isEmpty else { return nil }
        let pics = media.filter(\.isImage).count
        if pics == media.count { return pics == 1 ? "added a picture" : "added \(pics) pictures" }
        if pics == 0 { return media.count == 1 ? "added a file" : "added \(media.count) files" }
        return "added \(media.count) files"
    }
}

public extension Derive {
    /// The author's newest kind 1010 edit per to-do id (among IDS).
    func todoEdits(_ ids: Set<String>) -> [String: NostrEvent] {
        guard !ids.isEmpty else { return [:] }
        var authorOf = [String: String]()
        for e in ofKind(2100) where ids.contains(e.id) { authorOf[e.id] = e.pubkey }
        var out = [String: NostrEvent]()
        for e in ofKind(Derive.editKind) {
            guard let id = e.tag("e"), ids.contains(id), authorOf[id] == e.pubkey, !isDeleted(e.id) else { continue }
            if let had = out[id], !(had.createdAt < e.createdAt || (had.createdAt == e.createdAt && had.id < e.id)) { continue }
            out[id] = e
        }
        return out
    }

    /// The to-do's own 2100 event.
    func todoEvent(_ taskId: String) -> NostrEvent? { ofKind(2100).first { $0.id == taskId } }

    /// A comment of the to-do as a message (what a held comment reacts to): its 2103, not deleted.
    func todoComment(_ id: String) -> Message? {
        ofKind(2103).first { $0.id == id && !isDeleted($0.id) }.map(Derive.parseMedia)
    }

    /// The to-do's conversation, oldest first: the quiet lines and its comments.
    func todoLines(_ groupId: String, _ taskId: String) -> [TodoEntry] {
        guard let t = tasks(groupId).first(where: { $0.id == taskId }) else { return [] }
        let listId = Derive.listIdFor(groupId)
        var out = [TodoEntry]()
        let fromAuthor = t.source.flatMap { message(groupId, $0)?.ev.pubkey }
        out.append(TodoEntry(id: t.id, author: t.author, at: t.madeAt, what: .made(from: fromAuthor)))
        for e in inGroupSorted(groupId) where (e.kind == 2101 || e.kind == 2103) && e.tag("e") == taskId && e.tag("t") == listId {
            if e.kind == 2103 {
                let c = Derive.parseMedia(e)
                out.append(TodoEntry(id: e.id, author: e.pubkey, at: e.createdAt, what: .comment(c.text.sliceUnits(2000)), media: c.media))
                continue
            }
            let w: TodoEntry.What?
            switch e.tag("action") ?? "" {
            case "claim": w = .claimed
            case "unclaim": w = .letGo
            case "assign":
                // CH-118: `each` and no `p` = given to everybody
                if e.tag("p") == nil { w = e.tag("each") == "1" ? .everybody : nil }
                else { w = e.tag("p").flatMap { isHex64($0) ? TodoEntry.What.assigned(to: $0) : nil } }
            case "unassign":
                if e.tag("p") == nil { w = e.tag("each") == "1" ? .notEverybody : nil }
                else { w = e.tag("p").map { .unassigned(who: $0) } }
            case "done": w = .done
            case "undone": w = .reopened
            default: w = nil
            }
            if let w { out.append(TodoEntry(id: e.id, author: e.pubkey, at: e.createdAt, what: w)) }
        }
        // each author edit that changed the due date
        var last = todoEvent(taskId).flatMap { TodoDue.parse($0.tags) }
        let edits = ofKind(Derive.editKind).filter { $0.tag("e") == taskId && $0.pubkey == t.author && !isDeleted($0.id) }
            .sorted(by: Derive.byTime)
        for e in edits {
            let due = TodoDue.parse(e.tags)
            if due != last { out.append(TodoEntry(id: e.id, author: e.pubkey, at: e.createdAt, what: .due(due))) }
            last = due
        }
        return out.sorted { $0.at != $1.at ? $0.at < $1.at : $0.id < $1.id }
    }

    /// The to-do's tags as they stand: its author's newest 1010 edit (without its own e / k), else the 2100's.
    func todoCurrentTags(_ taskId: String) -> [Tag] {
        if let e = todoEdits([taskId])[taskId] {
            var dropped = Set<String>()
            return e.tags.filter { t in
                guard let k = t.first, k == "e" || k == "k", !dropped.contains(k) else { return true }
                dropped.insert(k); return false
            }
        }
        return todoEvent(taskId)?.tags ?? []
    }

    /// What the to-do says beyond its title: its description, else the text of the message it was
    /// made from, when that says more than the title.
    func todoDescription(_ groupId: String, _ t: TodoTask) -> String? {
        let src = t.source.flatMap { message(groupId, $0) }.map { plainRefs($0.text, npub: "", links: false) }
        return TodoDue.resolve(tags: t.about.map { [["description", $0]] } ?? [], title: t.title, source: src)
    }
}

public extension Derive {
    /// CH-117: per person, the to-dos of this place given to them and how many of those they
    /// finished ("2 of 5 done"), from what this device holds. Everybody's are not counted.
    func todoDoneCounts(_ groupId: String) -> [String: TodoDoneCount] {
        var out = [String: TodoDoneCount]()
        for t in tasks(groupId) {
            guard let a = t.assignee else { continue }
            out[a, default: TodoDoneCount()].all += 1
            if t.done { out[a, default: TodoDoneCount()].done += 1 }
        }
        return out
    }
}

public struct TodoDoneCount: Hashable, Sendable {
    public var done = 0
    public var all = 0
    public init(done: Int = 0, all: Int = 0) { self.done = done; self.all = all }
    /// "2 of 5 done"; nil when nothing was given to them.
    public var words: String? { all == 0 ? nil : "\(done) of \(all) done" }
}

public extension Actions {
    /// The author edits the to-do: a kind 1010 naming the 2100 with its text, CURRENT tags (as
    /// they stand) kept except `due` and `description`, then the new ones (nil = none).
    static func editTask(_ task: NostrEvent, current: [Tag], title: String, due: Int?, description: String?) -> Draft {
        let kept = current.filter { $0.first != "due" && $0.first != "description" }
        let about = description.map { $0.jsTrim().sliceUnits(TodoDue.descriptionLimit) }.flatMap { $0.isEmpty ? nil : $0 }
        let tags: [Tag] = kept + [["e", task.id], ["k", "2100"]] + (due.map { [["due", String($0)]] } ?? [])
            + (about.map { [["description", $0]] } ?? [])
        return Draft(kind: Derive.editKind, content: title, tags: tags)
    }

    /// The due date only (the description as it stands is kept when it is in CURRENT).
    static func setTaskDue(_ task: NostrEvent, title: String, due: Int?, current: [Tag]? = nil) -> Draft {
        let cur = current ?? task.tags
        return editTask(task, current: cur, title: title, due: due, description: TodoDue.description(cur))
    }
}

/// One step of a done to-do's timeline (CH-87, To-dos canvas v8 todos/done-iphone).
public struct TodoStep: Hashable, Sendable {
    public enum Kind: Hashable, Sendable {
        case done, taken, assigned(to: String), unassigned, edited, made, reopened
    }
    public let kind: Kind
    public let by: String
    public let at: Int
}

public extension Derive {
    /// A to-do's timeline, newest first by time: Done by · Reopened by · Taken by · Assigned to X by Y ·
    /// Unassigned by X (letting go too) · Edited by · Made by, only the steps that happened (no
    /// comments or due changes). To-dos canvas v9 note, web 50c7084.
    func todoTimeline(_ groupId: String, _ taskId: String) -> [TodoStep] {
        guard let t = tasks(groupId).first(where: { $0.id == taskId }) else { return [] }
        var out = [TodoStep]()
        for l in todoLines(groupId, taskId) {
            switch l.what {
            case .made: out.append(TodoStep(kind: .made, by: l.author, at: l.at))
            case .claimed: out.append(TodoStep(kind: .taken, by: l.author, at: l.at))
            case .assigned(let to): out.append(TodoStep(kind: to == l.author ? .taken : .assigned(to: to), by: l.author, at: l.at))
            case .done: out.append(TodoStep(kind: .done, by: l.author, at: l.at))
            case .reopened: out.append(TodoStep(kind: .reopened, by: l.author, at: l.at))
            case .unassigned, .letGo: out.append(TodoStep(kind: .unassigned, by: l.author, at: l.at))
            default: continue
            }
        }
        for e in ofKind(Derive.editKind) where e.tag("e") == taskId && e.pubkey == t.author && !isDeleted(e.id) {
            out.append(TodoStep(kind: .edited, by: e.pubkey, at: e.createdAt))
        }
        return out.enumerated().sorted { a, b in a.element.at != b.element.at ? a.element.at > b.element.at : a.offset > b.offset }.map(\.element)
    }

    /// Who marked it done, and when: its last "done" step (nil while open).
    func todoDoneBy(_ groupId: String, _ t: TodoTask) -> TodoStep? {
        guard t.done else { return nil }
        return todoTimeline(groupId, t.id).first { $0.kind == .done }
    }
}
