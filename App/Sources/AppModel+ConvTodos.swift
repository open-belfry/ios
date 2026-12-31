import BelfryCore
import Foundation

// To-dos in any private conversation (CH-103, encrypted.md §30b; boards messages/dm-todos-*):
// the conversation's to-dos are rumors in its format 3 copies, kept by DirectMessages. A place
// "dm:<conv>" lets the to-do pieces shared with channels (TodoTick) reach them.
extension AppModel {
    static let convPlacePrefix = "dm:"
    static func convPlace(_ conv: String) -> String { convPlacePrefix + conv }
    static func convOf(place: String) -> String? { place.hasPrefix(convPlacePrefix) ? String(place.dropFirst(convPlacePrefix.count)) : nil }

    /// A conversation offers To-do only in format 3 (the lead, 2026-12-16), never e-mail or
    /// someone outside; Notes keeps its personal to-dos ("Just me").
    func convTodosOffered(_ conv: String) -> Bool {
        (sealed.format3 || isDemo) && !MailThreads.isMail(conv) && !Outside.isOutside(conv) && !Notes.isNotes(conv, me: me)
    }

    func convTodos(_ conv: String) -> [TodoTask] { dms?.todos(conv) ?? [] }
    func convSteps(_ conv: String) -> [ConvTodos.Step] { dms?.todoSteps(conv) ?? [] }
    /// The conversation's people, me first.
    func convPeople(_ conv: String) -> [String] {
        let all = dms?.todoPeople(conv) ?? [me]
        return [me] + all.filter { $0 != me }.sorted { name($0) < name($1) }
    }

    /// A new to-do in CONV, on TO (me: I take it; another: given to them; nil: nobody).
    func addConvTodo(_ title: String, conv: String, to: String?, due: Int? = nil, files: [Attachment] = []) async {
        let t = title.jsTrim()
        guard !t.isEmpty, Actions.taskOver(t) == 0, let dms else { return }
        let people = dms.todoPeople(conv)
        // CH-111: its files are sealed and uploaded first, then named in the rumor
        guard let sealed = await sealTodoFiles(files) else { return }
        let made = ConvTodos.create(title: t, people: people, me: me, at: dms.todoAt(after: nil), due: due, files: sealed)
        guard await sendConvTodo(made, conv: conv) else { return }
        if let to { await convTodo(made.id, conv: conv, to == me ? "claim" : "assign", to: to == me ? nil : to) }
    }

    /// One step of a conversation's to-do: claim | unclaim | done | undone | delete | assign | unassign.
    func convTodo(_ task: String, conv: String, _ action: String, to: String? = nil) async {
        guard let dms else { return }
        let r = ConvTodos.step(task, action, to: to, people: dms.todoPeople(conv), me: me, at: dms.todoAt(after: task))
        _ = await sendConvTodo(r, conv: conv)
    }

    /// Who TASK is on: me claims it, another is given it, nil lets it go (unclaim / unassign).
    func assignConvTodo(_ t: TodoTask, conv: String, to: String?) async {
        if let to {
            await convTodo(t.id, conv: conv, to == me ? "claim" : "assign", to: to == me ? nil : to)
        } else if let a = t.assignee {
            await convTodo(t.id, conv: conv, a == me ? "unclaim" : "unassign", to: a == me ? nil : a)
        }
    }

    func commentConvTodo(_ t: TodoTask, conv: String, text: String, files: [Attachment] = []) async {
        let s = text.jsTrim()
        guard !s.isEmpty || !files.isEmpty, let dms else { return }
        guard let sealed = await sealTodoFiles(files) else { return }
        _ = await sendConvTodo(ConvTodos.remark(t.id, text: s, people: dms.todoPeople(conv), me: me, at: dms.todoAt(after: t.id), files: sealed), conv: conv)
    }

    /// The files of a conversation's to-do or comment (CH-111), each encrypted on the phone and
    /// uploaded (ten at most a send, as the web); nil when one could not go: nothing is sent then.
    private func sealTodoFiles(_ files: [Attachment]) async -> [DmFile]? {
        guard let dms else { return files.isEmpty ? [] : nil }
        var out = [DmFile]()
        for a in files.prefix(10) {
            guard let data = try? Data(contentsOf: AppModel.attachmentsDir.appendingPathComponent(a.file)) else { continue }
            let dim = a.width.flatMap { w in a.height.map { "\(w)x\($0)" } }
            do {
                out.append(try await dms.sealTodoFile(data, mime: a.mime, name: a.name, dim: dim, guest: derive.maybeGuest))
            } catch {
                let guest = derive.maybeGuest
                let big = data.count > (guest ? DmFiles.guestMaxBytes : DmFiles.maxBytes)
                personalError = big ? DmFiles.tooLarge(guest: guest) : "The file could not be uploaded. Try again."
                objectWillChange.send()
                return nil
            }
        }
        return out
    }

    /// Sends one rumor; refused: said in the alert line, nothing kept.
    @discardableResult func sendConvTodo(_ r: NostrEvent, conv: String) async -> Bool {
        guard let dms else { return false }
        defer { objectWillChange.send() }
        do { try await dms.sendTodo(r, conv: conv); return true } catch {
            personalError = (error as? EncEngine.Held)?.errorDescription ?? "Your to-do could not be saved. Try again."
            return false
        }
    }

    /// The header's count (Xavier, 16 Dec: "just the todo icon and number of open ones"; board
    /// messages/dm-todos-header): the open ones and whether one is on me (the number in blue).
    /// With an agent (CH-105, board dm-todos-agent): its to-dos today, done of all ("3/11"), the
    /// ring filling as they get done. nil: no to-do here today.
    func convTodoCount(_ conv: String) -> (open: Int, onMe: Bool, agent: (done: Int, all: Int)?)? {
        let shown = ConvTodoWords.ordered(convTodos(conv))
        guard !shown.isEmpty else { return nil }
        let open = shown.filter { !$0.done }
        let agent = convAgent(conv).map { a -> (done: Int, all: Int) in
            let its = shown.filter { $0.assignee == a }
            return (its.filter(\.done).count, its.count)
        }
        return (open.count, open.contains { $0.assignee == me }, agent.flatMap { $0.all > 0 ? $0 : nil })
    }

    /// The agent of a one-to-one conversation with an agent; nil otherwise.
    func convAgent(_ conv: String) -> String? {
        let peers = MailThreads.peers(conv).filter { $0 != me }
        guard peers.count == 1, let p = peers.first, derive.isAgent(p) else { return nil }
        return p
    }

    /// "You", or a first name.
    func todoFirst(_ pk: String) -> String { pk == me ? "You" : firstName(pk) }
}

// One person's to-dos (boards todo-column/phone-profile, -phone-one-person; UI-64): the channels'
// (`Derive.personTodos` / `personTodosToday`: only the groups I may read) and the ones of the
// conversations I am in with them (never Notes, e-mail or someone outside), each with its place
// ("dm:<conv>" for a conversation's). The profile's summary and the pushed column read the same.
extension AppModel {
    /// The conversations' to-dos on PK.
    func personConvTodos(_ pk: String) -> [PersonTodo] {
        guard let dms else { return [] }
        var out = [PersonTodo]()
        for c in dms.allTodos() where !Notes.isNotes(c.conv, me: me) && !MailThreads.isMail(c.conv) && !Outside.isOutside(c.conv) {
            let place = AppModel.convPlace(c.conv)
            for t in c.todos where t.assignee == pk { out.append(PersonTodo(group: place, task: t)) }
        }
        return out
    }

    /// Someone is on it now: a conversation's to-do its person took (claim); a channel's, a fresh
    /// heartbeat (the profile's rule, UI-64).
    static func todoIsOn(_ r: PersonTodo, now: Int) -> Bool {
        guard !r.task.done, r.task.assignee != nil else { return false }
        return convOf(place: r.group) != nil ? r.task.claimed : r.task.isWorking(now: now)
    }

    /// The profile's summary: working on now, on it, done lately (14 days, at most 5).
    func personTodoSummary(_ pk: String) -> PersonTodos {
        let now = Int.now
        var out = derive.personTodos(of: pk, now: now)
        let since = now - Derive.doneLatelyDays * 86400
        for r in personConvTodos(pk) {
            if r.task.done {
                if (r.task.doneAt ?? 0) >= since { out.done.append(r) }
            } else if AppModel.todoIsOn(r, now: now) {
                out.working.append(r)
            } else {
                out.onIt.append(r)
            }
        }
        out.onIt.sort { $0.task.madeAt != $1.task.madeAt ? $0.task.madeAt > $1.task.madeAt : $0.task.id < $1.task.id }
        out.done = Array(out.done.sorted { ($0.task.doneAt ?? 0) > ($1.task.doneAt ?? 0) }.prefix(Derive.doneLatelyMax))
        // CH-126: by name first, then everybody's
        out.working = out.working.namedFirst(); out.onIt = out.onIt.namedFirst(); out.done = out.done.namedFirst()
        return out
    }

    /// The one-person column: the open ones on PK and the ones done today.
    func personColumn(_ pk: String) -> [PersonTodo] {
        let start = Int(Calendar.current.startOfDay(for: Date()).timeIntervalSince1970)
        let convs = personConvTodos(pk).filter { !$0.task.done || ($0.task.doneAt ?? 0) >= start }
        return (derive.personTodosToday(of: pk, dayStart: start) + convs).namedFirst()
    }

    /// "1 of 3 done today": done today of all of PK's column.
    func personProgress(_ pk: String) -> (done: Int, all: Int) {
        let all = personColumn(pk)
        return (all.filter(\.task.done).count, all.count)
    }

    /// Where a to-do of PK's lives: "#garden", "DM with you" (ours), "DM with Lina" (on my own
    /// profile), a group conversation's people.
    func todoPlaceName(_ place: String, for pk: String) -> String {
        guard let conv = AppModel.convOf(place: place) else { return derive.label(place) }
        let others = MailThreads.peers(conv).filter { $0 != me }
        if others.count == 1 { return others[0] == pk ? "DM with you" : "DM with " + firstName(others[0]) }
        return convName(self, conv)
    }

    /// Where "Add a to-do for <name>…" puts a new one: our conversation, already on them (board
    /// todo-column/one-person); nil where that conversation offers no to-dos (me, a guest, not
    /// format 3).
    func personAddConv(_ pk: String) -> String? {
        guard pk != me, !guestReading, !derive.isGuest(me), !derive.isGuest(pk) else { return nil }
        let conv = MailThreads.nostrConv(author: pk, pTags: [], me: me)
        return convTodosOffered(conv) ? conv : nil
    }
}
