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
    public static let actions: Set<String> = ["claim", "unclaim", "working", "idle", "done", "undone", "assign", "unassign", "delete", "moved"]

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
        // CH-111: one that is only files is kept (named after the first file)
        if r.kind == todo { return trimmed(r.content).isEmpty && !carriesFiles(r) ? "no title" : nil }
        guard let e = one(r, "e"), Enc.isKey(e) else { return "no single e" }
        if r.kind == comment { return trimmed(r.content).isEmpty && !carriesFiles(r) ? "an empty comment" : nil }
        guard let a = one(r, "action"), actions.contains(a) else { return "an unknown action" }
        if a == "assign" || a == "unassign" {
            let to = vals(r, "to")
            if to.count != 1 { return "assign / unassign without one to" }
            if !want.contains(to[0]) { return "to names someone outside the conversation" }
        }
        if a == "moved", TodoMove.movedTo(r.tags) == nil { return "moved without one valid moved-to" }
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
                let f = files(of: r)
                var t = TodoTask(id: r.id, title: title(r, f), author: r.pubkey, pending: pending.contains(r.id), source: nil)
                t.files = f.sealed
                t.media = f.plain
                t.madeAt = r.createdAt
                t.due = due(r)
                t.movedFrom = TodoMove.movedFrom(r.tags)
                tasks[r.id] = t
                order.append(r.id)
                continue
            }
            guard let tid = one(r, "e"), var t = tasks[tid] else { continue }
            // CH-109: once moved, nothing dated after the move counts here (the same second does)
            if let m = t.moved, r.createdAt > m.at { continue }
            if r.kind == comment {
                let f = files(of: r)
                t.comments.append(TaskComment(author: r.pubkey, text: strip(r.content, f).sliceUnits(2000), at: r.createdAt, media: f.plain, files: f.sealed, id: r.id))
                tasks[tid] = t
                continue
            }
            let to = one(r, "to")
            let whoWas = t.whoKey
            defer {
                // CH-115: a change of who that is still on its way
                if var now = tasks[tid], now.whoKey != whoWas {
                    now.whoPendingFrom = pending.contains(r.id) ? whoWas : nil
                    tasks[tid] = now
                }
            }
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
            // the one it is on starts / stops working on it (todo-who-mine; Android's onItSince):
            // on it now is `claimed`, as after a claim
            case "working": if t.assignee == r.pubkey { t.claimed = true }
            case "idle": if t.assignee == r.pubkey { t.claimed = false }
            // the earliest valid one wins (kept rumors come in date order)
            case "moved":
                if t.moved == nil, let to = TodoMove.movedTo(r.tags) { t.moved = TodoMoved(by: r.pubkey, at: r.createdAt, place: to.place, id: to.id) }
            default: break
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

    /// A folded run's words after the name.
    public static func runWords(_ verb: String, _ n: Int) -> String {
        switch verb {
        case "claim": return "took \(n) to-dos"
        case "unclaim": return "let go of \(n) to-dos"
        case "assign": return "gave \(n) to-dos to others"
        case "unassign": return "took \(n) to-dos off others"
        case "done": return "marked \(n) to-dos done"
        case "undone": return "reopened \(n) to-dos"
        default: return "worked on \(n) to-dos"
        }
    }

    /// CH-85 in a conversation: ROWS in their order, four or more steps in a row by one person with one
    /// verb on one day as one part; everything else a part of its own. STEP: nil for what never folds.
    public static func runs<Row>(_ rows: [Row], min: Int = ActivityRuns.min, calendar: Calendar = .current, step: (Row) -> Step?) -> [[Row]] {
        func day(_ s: Step) -> Date { calendar.startOfDay(for: Date(timeIntervalSince1970: TimeInterval(s.at))) }
        var out = [[Row]](), i = 0
        while i < rows.count {
            guard let a = step(rows[i]) else { out.append([rows[i]]); i += 1; continue }
            var j = i + 1
            while j < rows.count, let b = step(rows[j]), b.who == a.who, b.verb == a.verb, day(b) == day(a) { j += 1 }
            if j - i >= min { out.append(Array(rows[i..<j])) } else { out += rows[i..<j].map { [$0] } }
            i = j
        }
        return out
    }

    public static func steps(_ rumors: [NostrEvent], people: [String]) -> [Step] {
        let live = Dictionary(fold(rumors, people: people).map { ($0.id, $0.title) }, uniquingKeysWith: { a, _ in a })
        // CH-109: the state the mover carried over shows no line (the to-do's "moved here" stands for it)
        return rumors.filter { dropWhy($0, people: people) == nil && $0.kind != comment && !($0.kind == action && TodoMove.carried($0.tags)) }
            .sorted { ($0.createdAt, $0.id) < ($1.createdAt, $1.id) }
            .compactMap { r in
                let task = r.kind == todo ? r.id : (one(r, "e") ?? "")
                guard let title = live[task] else { return nil }
                let verb = r.kind == todo ? "made" : (one(r, "action") ?? "")
                if verb == "delete" { return nil }
                return Step(id: r.id, who: r.pubkey, verb: verb, task: task, title: title, to: one(r, "to"), at: r.createdAt)
            }
    }

    // ---- files (CH-111, the web's convtodos.ts imetaOf; vectors/dm-todos.json "files") ------------

    static let fileLimit = 20
    private static let hexRx = Rx("^[0-9a-f]+$")
    private static func hex(_ s: String?, _ bytes: Int) -> String? {
        guard let s, s.utf8.count == bytes * 2, hexRx.test(s) else { return nil }
        return s
    }

    /// One imeta's fields ("name value"; the first of a repeated field wins).
    private static func fields(_ t: Tag) -> [String: String] {
        var f = [String: String]()
        for p in t.dropFirst() {
            guard let sp = p.firstIndex(of: " ") else { continue }
            let k = String(p[..<sp])
            if f[k] == nil { f[k] = String(p[p.index(after: sp)...]) }
        }
        return f
    }

    private static func isFile(_ f: [String: String]) -> Bool {
        guard let u = f["url"], u.hasPrefix("https://"), u.utf8.count > 8, !u.contains(where: { $0 == " " || $0.isNewline }) else { return false }
        return true
    }

    static func carriesFiles(_ r: NostrEvent) -> Bool {
        r.tags.contains { $0.first == "imeta" && isFile(fields($0)) }
    }

    /// A rumor's files, at most 20, in tag order: SEALED ones carry a key (downloaded, x checked,
    /// decrypted, ox checked, like the conversation's message files; a sealed one whose fields are
    /// wrong keeps an empty key and "can't be opened"); PLAIN ones are shown from their address.
    public static func files(of r: NostrEvent) -> (sealed: [DmFile], plain: [Media]) {
        var sealed = [DmFile](), plain = [Media]()
        for t in r.tags where t.first == "imeta" {
            if sealed.count + plain.count >= fileLimit { break }
            let f = fields(t)
            guard isFile(f), let url = f["url"] else { continue }
            let mime = f["m"] ?? "application/octet-stream"
            let dim = f["dim"]
            guard f["decryption-key"] != nil else {
                let d = (dim ?? "").split(separator: "x").map { Int($0) ?? 0 }
                plain.append(Media(url: url, mime: mime, name: f["alt"], w: d.count > 0 && d[0] > 0 ? d[0] : nil, h: d.count > 1 && d[1] > 0 ? d[1] : nil))
                continue
            }
            let ok = f["encryption-algorithm"] == "aes-gcm"
            if ok, let key = hex(f["decryption-key"], 32), let nonce = hex(f["decryption-nonce"], 12), let x = hex(f["x"], 32), let ox = hex(f["ox"], 32) {
                sealed.append(DmFile(url: url, mime: mime, key: key, nonce: nonce, x: x, ox: ox, size: Int(f["size"] ?? "") ?? 0, name: f["alt"], dim: dim))
            } else {
                sealed.append(DmFile(url: url, mime: mime, key: "", nonce: "", x: "", ox: "", size: 0, name: f["alt"], dim: dim))
            }
        }
        return (sealed, plain)
    }

    /// TEXT without its files' addresses (a conversation's rumor has none; one that came with
    /// them is never shown with them).
    static func strip(_ text: String, _ f: (sealed: [DmFile], plain: [Media])) -> String {
        var s = text
        for u in f.sealed.map(\.url) + f.plain.map(\.url) { s = s.components(separatedBy: u).joined() }
        return trimmed(s)
    }

    /// A to-do's title: its content without file addresses, 300 units; only files: the first file's name.
    static func title(_ r: NostrEvent, _ f: (sealed: [DmFile], plain: [Media])) -> String {
        let t = strip(r.content, f).sliceUnits(300)
        if !t.isEmpty { return t }
        if let s = f.sealed.first { return s.shownName.sliceUnits(300) }
        if let p = f.plain.first { return DmFiles.shownName(p.name, mime: p.mime).sliceUnits(300) }
        return t
    }

    /// The imeta of one sealed file, as the web writes it: url, m, size (plain bytes), x (of the
    /// ciphertext), ox (of the plain file), the algorithm, key, nonce; dim for a picture; alt (the
    /// name, 120 units) for a file that is neither a picture nor audio.
    public static func imeta(_ f: DmFile) -> Tag {
        var t: Tag = ["imeta", "url \(f.url)", "m \(f.mime.isEmpty ? "application/octet-stream" : f.mime)", "size \(f.size)", "x \(f.x)", "ox \(f.ox)",
                      "encryption-algorithm aes-gcm", "decryption-key \(f.key)", "decryption-nonce \(f.nonce)"]
        if f.isPicture, let d = f.dim, !d.isEmpty { t.append("dim \(d)") }
        if !f.isPicture, !f.isAudio, let n = f.name?.jsTrim(), !n.isEmpty { t.append("alt \(n.sliceUnits(120))") }
        return t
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
    /// FILES: sealed and uploaded already; one imeta each, in the order picked. The content is the title alone.
    public static func create(title: String, people: [String], me: String, at: Int, due: Int? = nil, files: [DmFile] = []) -> NostrEvent {
        GiftWrap.rumor(kind: todo, pubkey: me, tags: tags(people, (due.map { [["due", String($0)]] } ?? []) + files.map(imeta)), content: title, createdAt: at)
    }

    /// ACTION: claim | unclaim | working | idle | done | undone | assign | unassign | delete; TO for
    /// assign / unassign (a participant).
    public static func step(_ task: String, _ a: String, to: String? = nil, people: [String], me: String, at: Int) -> NostrEvent {
        var more: [Tag] = [["e", task], ["action", a]]
        if let to { more.append(["to", to]) }
        return GiftWrap.rumor(kind: action, pubkey: me, tags: tags(people, more), content: "", createdAt: at)
    }

    public static func remark(_ task: String, text: String, people: [String], me: String, at: Int, files: [DmFile] = []) -> NostrEvent {
        GiftWrap.rumor(kind: comment, pubkey: me, tags: tags(people, [["e", task]] + files.map(imeta)), content: text, createdAt: at)
    }
}
