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
    func addConvTodo(_ title: String, conv: String, to: String?, due: Int? = nil) async {
        let t = title.jsTrim()
        guard !t.isEmpty, Actions.taskOver(t) == 0, let dms else { return }
        let people = dms.todoPeople(conv)
        let made = ConvTodos.create(title: t, people: people, me: me, at: dms.todoAt(after: nil), due: due)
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

    func commentConvTodo(_ t: TodoTask, conv: String, text: String) async {
        let s = text.jsTrim()
        guard !s.isEmpty, let dms else { return }
        _ = await sendConvTodo(ConvTodos.remark(t.id, text: s, people: dms.todoPeople(conv), me: me, at: dms.todoAt(after: t.id)), conv: conv)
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

    /// The header's line: "3 open · 1 on you · Lina on 1 · 1 done" (boards dm-todos-header, group).
    /// An agent's conversation: "Working on 1 of 5 · 2 done" (dm-todos-agent).
    func convTodoLine(_ conv: String) -> [String] {
        let all = convTodos(conv)
        guard !all.isEmpty else { return [] }
        let open = all.filter { !$0.done }
        let done = all.filter { $0.done && Calendar.current.isDateInToday(Date(timeIntervalSince1970: TimeInterval($0.doneAt ?? 0))) }
        if let agent = convAgent(conv) {
            let now = open.filter { $0.assignee == agent && $0.claimed }.count
            var out = [now > 0 ? "Working on \(now) of \(all.count)" : "\(open.count) open"]
            if !done.isEmpty { out.append("\(done.count) done") }
            return out
        }
        var out = ["\(open.count) open"]
        let mine = open.filter { $0.assignee == me }.count
        if mine > 0 { out[0] += " · \(mine) on you" }
        let others = Dictionary(grouping: open.compactMap(\.assignee).filter { $0 != me }, by: { $0 })
        for (pk, n) in others.sorted(by: { $0.value.count > $1.value.count }).prefix(1) {
            out.append("\(todoFirst(pk)) on \(n.count)")
        }
        if !done.isEmpty { out.append("\(done.count) done") }
        return out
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
