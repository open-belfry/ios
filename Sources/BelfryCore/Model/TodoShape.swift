import Foundation

// The to-do in one shape (canvas one-shape/todo-*, 2026-11-22; wire: docs/one-shape.md §3).
// Due date: ["due", "<unix seconds>"] on the kind 2100; the newest kind 1010 edit, by anyone who
// may do the to-do (CH-106, 2026-12-22; its author only before), replaces the title and the tags
// (its due wins; an edit without one clears it). Shown first in the pull-down,
// never in the header. The conversation weaves in quiet lines: made, took it, assigned, done,
// reopened, set the due date.

public enum TodoDue {
    /// A positive integer `due` tag, else nil.
    public static func parse(_ tags: [Tag]) -> Int? {
        guard let t = tags.first(where: { $0.count >= 2 && $0[0] == "due" }), let n = Int(t[1]), n > 0 else { return nil }
        return n
    }

    public static let descriptionLimit = 2000

    /// CH-125: is a to-do's text long enough to fold (about four lines on a phone; Android TodoShape.isLong)?
    public static func isLong(_ text: String) -> Bool {
        text.count > 180 || text.jsTrim().components(separatedBy: "\n").count > 4
    }

    /// CH-125: a long text folded, its paragraphs and list marks kept: about ROWS rows of WIDTH
    /// characters, cut after a whole word (so never inside a link) with " …" (Android TodoShape.folded).
    /// A text that is not long comes back whole.
    public static func folded(_ text: String, rows: Int = 4, width: Int = 48) -> String {
        let all = text.jsTrim()
        guard isLong(all) else { return all }
        var out: [String] = []
        var left = rows
        let lines = all.components(separatedBy: "\n")
        var cut = false
        for line in lines {
            if line.jsTrim().isEmpty {
                // an empty line between paragraphs costs no row
                out.append("")
                continue
            }
            if left <= 0 { cut = true; break }
            let need = max(1, (line.count + width - 1) / width)
            if need <= left {
                out.append(line)
                left -= need
                continue
            }
            // the part of this line that fits, ending on a whole word
            var kept = ""
            for word in line.components(separatedBy: " ") {
                let next = kept.isEmpty ? word : kept + " " + word
                if next.count > left * width { break }
                kept = next
            }
            if !kept.isEmpty { out.append(kept) }
            left = 0
            cut = true
            break
        }
        while let last = out.last, last.isEmpty { out.removeLast() }
        if out.isEmpty { return String(all.prefix(rows * width)) + " …" }
        if cut { out[out.count - 1] += " …" }
        return out.joined(separator: "\n")
    }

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

/// What is attached to a to-do, for its top bar (CH-125; Android TodoFiles.counts): how many
/// pictures, and the other files by kind.
public struct TodoAttached: Hashable, Sendable {
    public let pictures: Int
    /// The other files by kind, in the order met: ("PDF", 2).
    public let files: [(kind: String, count: Int)]
    public static func == (a: TodoAttached, b: TodoAttached) -> Bool { a.pictures == b.pictures && a.fileText == b.fileText }
    public func hash(into h: inout Hasher) { h.combine(pictures); h.combine(fileText) }
    public var none: Bool { pictures == 0 && files.isEmpty }
    /// "1 PDF", "2 MP3 · 1 PDF"; "4 files" when there are more than two kinds; nil without files.
    public var fileText: String? {
        if files.isEmpty { return nil }
        if files.count > 2 { return "\(files.reduce(0) { $0 + $1.count }) files" }
        return files.map { "\($0.count) \($0.kind)" }.joined(separator: " · ")
    }
    /// Spoken: "2 pictures, 1 PDF".
    public var words: String {
        [pictures == 0 ? nil : pictures == 1 ? "1 picture" : "\(pictures) pictures", fileText].compactMap { $0 }.joined(separator: ", ")
    }

    /// A file's kind in capitals ("PDF"): from its name, else its address, else its type; "FILE" when none says.
    public static func kind(_ m: Media) -> String {
        func ext(_ s: String?) -> String? {
            guard let s, let dot = s.lastIndex(of: ".") else { return nil }
            let e = String(s[s.index(after: dot)...])
            return !e.isEmpty && e.count <= 4 && e.allSatisfy { $0.isLetter || $0.isNumber } ? e : nil
        }
        let path = m.url.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? ""
        let last = path.split(separator: "/").last.map(String.init)
        let sub = m.mime.split(separator: "/").count == 2 ? m.mime.split(separator: "/").last.map(String.init) : nil
        let fromType = sub.flatMap { $0.split(whereSeparator: { $0 == "." || $0 == "-" }).last.map(String.init) }
            .flatMap { !$0.isEmpty && $0.count <= 4 && $0.allSatisfy { $0.isLetter || $0.isNumber } ? $0 : nil }
        return (ext(m.name) ?? ext(last) ?? fromType)?.uppercased() ?? "FILE"
    }

    /// The to-do's own files, then its comments' (each address once).
    public static func of(_ own: [Media], lines: [TodoEntry] = []) -> TodoAttached {
        var seen = Set<String>()
        var pictures = 0
        var kinds = [String]()
        var counts = [String: Int]()
        let comments = lines.filter { if case .comment = $0.what { return true }; return false }.flatMap(\.media)
        for m in own + comments where seen.insert(m.url).inserted {
            if m.isImage { pictures += 1; continue }
            let k = kind(m)
            if counts[k] == nil { kinds.append(k) }
            counts[k, default: 0] += 1
        }
        return TodoAttached(pictures: pictures, files: kinds.map { ($0, counts[$0] ?? 0) })
    }
}

/// What a new version of a to-do changed (CH-106): each line of the feed says it, a tap shows the version.
public struct TodoChange: Hashable, Sendable {
    public var title = false
    public var description = false
    /// The description was taken away (with `description`).
    public var descriptionRemoved = false
    public var files = false
    public var dueChanged = false
    public var due: Int?
    public init() {}
    public var isEmpty: Bool { !title && !description && !files && !dueChanged }
    public var onlyDue: Bool { dueChanged && !title && !description && !files }
    /// "changed the title and the description", "removed the description", "set the due date to …" (DUE
    /// formats a date); never empty for a change that is not.
    public func words(due format: (Int) -> String) -> String {
        var parts = [String]()
        var changed = [String]()
        if title { changed.append("the title") }
        if description && !descriptionRemoved { changed.append("the description") }
        if files { changed.append("the files") }
        if !changed.isEmpty { parts.append("changed " + TodoChange.list(changed)) }
        if descriptionRemoved { parts.append("removed the description") }
        if dueChanged { parts.append(due.map { "set the due date to " + format($0) } ?? "removed the due date") }
        return TodoChange.list(parts)
    }
    static func list(_ a: [String]) -> String {
        a.count <= 1 ? a.joined() : a.dropLast().joined(separator: ", ") + " and " + (a.last ?? "")
    }
}

/// A to-do as one of its versions said it (the 2100, then each 1010 that counts), CH-106.
public struct TodoVersion: Hashable, Sendable, Identifiable {
    public let id: String
    public let by: String
    public let at: Int
    public let title: String
    public let due: Int?
    public let about: String?
    public let media: [Media]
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
        case started                      // CH-130: one line when a stretch of work starts
        case stopped                      // and one when it is paused; none per heartbeat
        case due(Int?)
        /// A new version (a 1010, CH-106) that changed more than the due date.
        case edited(TodoChange)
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
    /// The newest kind 1010 edit per to-do id (among IDS), by anyone (CH-106: who may do a to-do
    /// may edit it; the relay takes a 1010 only from someone who may write in the place). One
    /// without a title counts for nothing (web model.ts tasklist).
    /// UP TO (CH-109): per to-do moved away, the time of its move; an edit dated after it counts for nothing.
    func todoEdits(_ ids: Set<String>, upTo: [String: Int] = [:]) -> [String: NostrEvent] {
        guard !ids.isEmpty else { return [:] }
        var out = [String: NostrEvent]()
        for e in ofKind(Derive.editKind) {
            guard let id = e.tag("e"), ids.contains(id), !deleted().contains(e.id), !Derive.todoTitleAndFiles(e).title.isEmpty else { continue }
            if let limit = upTo[id], e.createdAt > limit { continue }
            if let had = out[id], !(had.createdAt < e.createdAt || (had.createdAt == e.createdAt && had.id < e.id)) { continue }
            out[id] = e
        }
        return out
    }

    /// The to-do's own 2100 event.
    func todoEvent(_ taskId: String) -> NostrEvent? { ofKind(2100).first { $0.id == taskId } }

    /// A comment of the to-do as a message (what a held comment reacts to): its 2103, not deleted.
    func todoComment(_ id: String) -> Message? {
        ofKind(2103).first { $0.id == id && !deleted().contains($0.id) }.map(Derive.parseMedia)
    }

    /// The to-do's conversation, oldest first: the quiet lines and its comments.
    func todoLines(_ groupId: String, _ taskId: String) -> [TodoEntry] {
        guard let t = tasksWithMoved(groupId).first(where: { $0.id == taskId }) else { return [] }
        let listId = Derive.listIdFor(groupId)
        var out = [TodoEntry]()
        let fromAuthor = t.source.flatMap { message(groupId, $0)?.ev.pubkey }
        out.append(TodoEntry(id: t.id, author: t.author, at: t.madeAt, what: .made(from: fromAuthor)))
        // who is in a stretch of work, and their last heartbeat (CH-130)
        var onIt = [String: Int]()
        for e in inGroupSorted(groupId) where (e.kind == 2101 || e.kind == 2103) && e.tag("e") == taskId && e.tag("t") == listId {
            if e.kind == 2103 {
                if deleted().contains(e.id) { continue }
                let c = Derive.parseMedia(e)
                out.append(TodoEntry(id: e.id, author: e.pubkey, at: e.createdAt, what: .comment(c.text.sliceUnits(2000)), media: c.media))
                continue
            }
            // CH-109: the state the mover sent again in the new place says nothing new
            if TodoMove.carried(e.tags) { continue }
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
            case "done": w = .done; onIt[e.pubkey] = nil
            case "undone": w = .reopened
            case "working":
                // the first of a stretch; an agent's stretch ends with a gap over 5 minutes
                let last = onIt[e.pubkey]
                onIt[e.pubkey] = e.createdAt
                if let last, !(isAgent(e.pubkey) && e.createdAt - last >= TodoTask.beatFresh) { w = nil } else { w = .started }
            case "idle": w = onIt.removeValue(forKey: e.pubkey) == nil ? nil : .stopped
            default: w = nil
            }
            if let w {
                switch w {
                case .assigned, .unassigned, .letGo, .everybody, .notEverybody: onIt = [:]
                default: break
                }
                out.append(TodoEntry(id: e.id, author: e.pubkey, at: e.createdAt, what: w))
            }
        }
        // each new version (CH-106: by anyone) that changed something: what it changed
        let versions = todoVersions(taskId)
        for (i, v) in versions.enumerated().dropFirst() {
            let c = TodoChange.between(versions[i - 1], v)
            if c.isEmpty { continue }
            out.append(TodoEntry(id: v.id, author: v.by, at: v.at, what: c.onlyDue ? .due(c.due) : .edited(c)))
        }
        return out.sorted { $0.at != $1.at ? $0.at < $1.at : $0.id < $1.id }
    }

    /// The to-do's versions, oldest first: its 2100, then each 1010 that counts (CH-106).
    func todoVersions(_ taskId: String) -> [TodoVersion] {
        guard let first = todoEvent(taskId) else { return [] }
        let edits = ofKind(Derive.editKind).filter { $0.tag("e") == taskId && !deleted().contains($0.id) }.sorted(by: Derive.byTime)
        return ([first] + edits).compactMap { e in
            let (title, media) = Derive.todoTitleAndFiles(e)
            guard !title.isEmpty else { return nil }
            return TodoVersion(id: e.id, by: e.pubkey, at: e.createdAt, title: title, due: TodoDue.parse(e.tags),
                               about: TodoDue.description(e.tags), media: media)
        }
    }

    /// The to-do's text as it stands (the title, then its files' addresses): the newest edit's, else the 2100's.
    func todoCurrentContent(_ taskId: String) -> String? {
        todoEdits([taskId])[taskId]?.content ?? todoEvent(taskId)?.content
    }

    /// The to-do's tags as they stand: the newest 1010 edit (without its own e / k), else the 2100's.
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

    /// Under PK's face of a To-dos column (CH-115 / CH-118; Android ConvTodos.face): the to-dos of
    /// SHOWN (the open ones and today's done) on PK, plus every one given to everybody: open while PK
    /// has not done it, done once PK has (PK's own mark, not the reader's; one marked before DAYSTART
    /// has left their day and is not counted).
    public static func face(_ shown: [TodoTask], _ pk: String, dayStart: Int) -> TodoDoneCount {
        var c = TodoDoneCount()
        for t in shown {
            if t.everybody {
                if let at = t.doneBy[pk] {
                    if at >= dayStart { c.done += 1; c.all += 1 }
                } else {
                    c.all += 1
                }
            } else if t.assignee == pk {
                c.all += 1
                if t.done { c.done += 1 }
            }
        }
        return c
    }
    /// "2 of 5 done"; nil when nothing was given to them.
    public var words: String? { all == 0 ? nil : "\(done) of \(all) done" }
}

public extension TodoChange {
    /// What version B changed in A.
    static func between(_ a: TodoVersion, _ b: TodoVersion) -> TodoChange {
        var c = TodoChange()
        c.title = a.title != b.title
        c.description = a.about != b.about
        c.descriptionRemoved = a.about != nil && b.about == nil
        c.files = a.media.map(\.url) != b.media.map(\.url)
        c.dueChanged = a.due != b.due
        c.due = b.due
        return c
    }
}

public extension Actions {
    /// A to-do's text with a new title: the title (≤ 300), then each file's address on its own
    /// line, as a new one's (CH-111; web actions.ts editGroupTodo).
    static func todoContent(title: String, media: [Media]) -> String {
        ([title.jsTrim().sliceUnits(300)] + media.map(\.url)).joined(separator: "\n")
    }

    /// Someone who may do the to-do edits it (CH-106): a kind 1010 naming the 2100 with its text
    /// (TITLE: the whole content as it stands or `todoContent`), CURRENT tags (as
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
        guard let t = tasksWithMoved(groupId).first(where: { $0.id == taskId }) else { return [] }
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
        for e in ofKind(Derive.editKind) where e.tag("e") == taskId && !deleted().contains(e.id) && !Derive.todoTitleAndFiles(e).title.isEmpty {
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

/// CH-126 (Xavier, 22 Dec: "the priority is always the strongest signal"): in one person's list the
/// to-dos given to them by name come first, then everybody's; inside each half the order stays.
public extension Array where Element == TodoTask {
    func namedFirst() -> [TodoTask] { filter { !$0.everybody } + filter { $0.everybody } }

    /// UI-133: the face a list opens on: "" (Nobody) only when an open one has nobody on it, else nil (all of them).
    var opensOn: String? { contains { !$0.done && $0.assignee == nil && !$0.everybody } ? "" : nil }

    /// Everybody's to-dos as PK's own list has them (CH-118): each as PK reads it (their mark, not the
    /// reader's), open or marked by them since DAYSTART; one they marked before has left their day.
    func everybodys(for pk: String, dayStart: Int) -> [TodoTask] {
        filter { $0.everybody }.compactMap { t in
            if let at = t.doneBy[pk], at < dayStart { return nil }
            return t.seen(by: pk)
        }
    }
}

public extension TodoTask {
    /// Since when it is PK's: given to them or taken, else since it is there (UI-130: the latest first).
    func since(for pk: String) -> Int { Swift.max(madeAt, assignee == pk ? takenAt : 0) }
}

public extension Array where Element == PersonTodo {
    func namedFirst() -> [PersonTodo] { filter { !$0.task.everybody } + filter { $0.task.everybody } }
}
