import BelfryCore
import SwiftUI

// To-dos in any private conversation (CH-103; boards messages/dm-todos-header, -pulled, -add-menu,
// -add, -assign, -group, -group-pulled, -group-add, -agent, -agent-pulled). The header's line under
// the name pulls the conversation's to-dos down (the app's one pull-down, PullPanel); the feed
// has a card where a to-do was made and a quiet line for each step; ＋ → To-do first.

struct ConvTodoRoute: Hashable, Identifiable { let id: String }

/// After the lock, on the name's line (Xavier, 17 Dec): the to-do icon and the number of open ones, blue when one is on me; with an
/// agent, its ring filling with today's progress and "3/11", done of all today, in orange
/// (boards messages/dm-todos-header, -agent; Xavier, 16 Dec; CH-105).
struct ConvTodoHeaderLine: View {
    @EnvironmentObject var model: AppModel
    let conv: String
    var body: some View {
        if let c = model.convTodoCount(conv) {
            HStack(spacing: 4) {
                if let a = c.agent {
                    TodoProgressRing(fraction: Double(a.done) / Double(a.all), color: .orange, width: 2).frame(width: 11, height: 11)
                    Text("\(a.done)/\(a.all)").fontWeight(.semibold).monospacedDigit().foregroundStyle(Color.orange)
                } else {
                    Image(systemName: "checkmark.circle").foregroundStyle(.secondary)
                    Text("\(c.open)").fontWeight(.semibold).foregroundStyle(c.onMe ? Color.blue : Color.secondary)
                }
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold)).foregroundStyle(.tertiary)
            }
            .font(.caption2.weight(.medium)).lineLimit(1)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(c.agent.map { "\($0.done) of \($0.all) done today" } ?? (c.open == 1 ? "1 open to-do" : "\(c.open) open to-dos"))
            .accessibilityHint("Shows the to-dos")
            .accessibilityIdentifier("dm-todo-line")
        }
    }
}

/// A group's header: the other people's faces (three at most), each with a small blue badge of
/// the open to-dos on them; none for zero (Xavier, 16 Dec; boards dm-todos-group, -group-pulled).
struct ConvTodoFaces: View {
    @EnvironmentObject var model: AppModel
    let conv: String
    var body: some View {
        let open = model.convTodos(conv).filter { !$0.done }
        let people = MailThreads.peers(conv).filter { $0 != model.me }.prefix(3)
        HStack(spacing: 4) {
            ForEach(Array(people), id: \.self) { pk in
                let n = open.filter { $0.assignee == pk }.count
                Avatar(pubkey: pk, size: 28)
                    .overlay(alignment: .bottomTrailing) {
                        if n > 0 {
                            Text("\(n)").font(.system(size: 10, weight: .bold)).foregroundStyle(.white)
                                .padding(.horizontal, 4).frame(minWidth: 16, minHeight: 16)
                                .background(Color.blue, in: Capsule())
                                .overlay(Capsule().stroke(Color(.systemBackground), lineWidth: 1.5))
                                .offset(x: 5, y: 3)
                        }
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(model.firstName(pk) + (n > 0 ? ", \(n) open to-do\(n == 1 ? "" : "s") on them" : ""))
            }
        }
        .padding(.trailing, 4)
    }
}

/// Where a to-do stands, in words: "on it", "up next", "Nobody yet", "done 9:30".
@MainActor enum ConvTodoWords {
    static func state(_ model: AppModel, _ t: TodoTask, agent: String? = nil, since: Int? = nil) -> String {
        let s = bare(model, t, agent: agent, since: since)
        guard !t.done, let due = t.due else { return s }
        return s + " · due " + dueWords(due)
    }
    /// "Sat 5 Dec, 9 AM" (as Android; fixed English like the app's other day labels; minutes only
    /// when they aren't :00).
    static func dueWords(_ due: Int) -> String {
        let d = Date(timeIntervalSince1970: TimeInterval(due))
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = Calendar.current.component(.minute, from: d) == 0 ? "EEE d MMM, h a" : "EEE d MMM, h:mm a"
        return f.string(from: d)
    }
    private static func bare(_ model: AppModel, _ t: TodoTask, agent: String?, since: Int?) -> String {
        if t.done {
            // an agent's own steps: "Done 9:39" (board dm-todos-agent-pulled)
            if agent != nil, t.assignee == agent { return "Done " + clock(t.doneAt) }
            return (t.assignee.map { model.todoFirst($0) + " · " } ?? "") + "done " + clock(t.doneAt)
        }
        guard let a = t.assignee else { return "Nobody yet" }
        if t.claimed { return a == agent ? "Working on it now" + (since.map { " · since " + clock($0) } ?? "") : model.todoFirst(a) + " · on it" + (since.map { " since " + clock($0) } ?? "") }
        return (a == agent ? model.name(a) : model.todoFirst(a)) + " · up next"
    }
    static func clock(_ at: Int?) -> String {
        guard let at else { return "" }
        return Date(timeIntervalSince1970: TimeInterval(at)).formatted(date: .omitted, time: .shortened)
    }
    /// When its assignee last took it (claim), for "since 10:12".
    static func since(_ steps: [ConvTodos.Step], _ t: TodoTask) -> Int? {
        steps.last { $0.task == t.id && ($0.verb == "claim" || $0.verb == "working") && $0.who == t.assignee }?.at
    }
    /// The order of the pulled list: on it, up next, nobody, then done today (CH-104: done ones
    /// stay until midnight, under "Done today").
    static func ordered(_ todos: [TodoTask]) -> [TodoTask] {
        func rank(_ t: TodoTask) -> Int { t.done ? 3 : t.assignee == nil ? 2 : t.claimed ? 0 : 1 }
        return todos.filter { !$0.done || $0.doneToday }
            .enumerated().sorted { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }.map(\.element)
    }
}

/// A progress ring: the track, then the part done from the top (boards todo-column/*).
struct TodoProgressRing: View {
    let fraction: Double
    var color: Color = .green
    var width: CGFloat = 3
    var body: some View {
        ZStack {
            Circle().stroke(Color.secondary.opacity(0.2), lineWidth: width)
            Circle().trim(from: 0, to: max(0, min(1, fraction)))
                .stroke(color, style: StrokeStyle(lineWidth: width, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
    }
}

/// Where a To-dos column's to-dos come from: one conversation (pulled down in it), or one person
/// (pushed from their profile's All to-dos, board todo-column/phone-one-person).
enum TodoColumnSource: Hashable { case conv(String), person(String), channel(String) }

/// The To-dos column (canvas "Belfry · To-dos column", boards todo-column/phone-group,
/// -phone-person, -agent, -phone-one-person; Xavier approved 16 Dec). Pulled down in a
/// conversation: with people, their faces, each ringed with its progress today and done/all,
/// Nobody yet last (dashed); a face tapped shows only theirs (tap again, or Show all, to clear);
/// with an agent, its face and "2 of 5 done today". One person: no faces, their face with the
/// ring and "1 of 3 done today"; each row says where the to-do lives. Then Add a to-do, Working on
/// now, Up next, Open, Done today (done ones leave at midnight, CH-104).
struct ConvTodosPulled: View {
    @EnvironmentObject var model: AppModel
    let source: TodoColumnSource
    /// Opens a to-do: its place (a channel's id, or "dm:<conv>") and the to-do.
    let open: (PersonTodo) -> Void
    /// Add a to-do, for the face picked ("" = nobody, nil = no one picked); nil: no Add row.
    let add: ((String?) -> Void)?
    /// The screenshot of board dm-todos-assign: Assign to opens on the first to-do nobody is on.
    var autoAssign = false
    /// The screenshot of board todo-column/group-person: the first other face picked.
    var autoFilter = false
    @State private var assigning: PersonTodo? = nil
    /// The face picked: a pubkey, "" for Nobody, nil for everyone; the picked face tapped again shows
    /// everything. Not picked yet (the outer nil): the list opens on Nobody (CH-110), but only when a
    /// to-do has nobody on it (UI-133), as the to-dos were when they came: taking the last one
    /// doesn't turn the list over.
    @State private var chosen: String??
    /// A column without faces (one person, an agent's conversation) shows everything.
    private var filter: String? {
        if person != nil { return nil }
        if let conv, model.convAgent(conv) != nil { return nil }
        return chosen ?? items.map(\.task).opensOn
    }
    /// Told the face picked: the composer at the foot says "New to-do for Ben" (board todo-column/add-person).
    var onFilter: (String?) -> Void = { _ in }

    /// A conversation's column; OPEN gets the to-do's id.
    init(conv: String, open: @escaping (String) -> Void, add: @escaping (String?) -> Void = { _ in }, autoAssign: Bool = false, autoFilter: Bool = false,
         onFilter: @escaping (String?) -> Void = { _ in }) {
        self.onFilter = onFilter
        source = .conv(conv)
        self.open = { open($0.task.id) }
        // no add row in a conversation on a phone (Xavier, 17 Dec): ＋ in the composer makes the to-do
        self.add = nil
        self.autoAssign = autoAssign
        self.autoFilter = autoFilter
    }

    /// One person's column (from their profile); ADD nil: no Add row (me, a guest…).
    init(person: String, open: @escaping (PersonTodo) -> Void, add: ((String?) -> Void)?) {
        source = .person(person)
        self.open = open
        self.add = add
    }

    /// A channel's or a group's column (its To-dos screen): the same faces and sections
    /// (Xavier, 20 Dec: "so that I can see the breakdown per person").
    init(channel: String, onFilter: @escaping (String?) -> Void = { _ in }, open: @escaping (PersonTodo) -> Void) {
        source = .channel(channel)
        self.open = open
        self.add = nil
        self.onFilter = onFilter
    }

    private var conv: String? { if case .conv(let c) = source { return c } else { return nil } }
    private var channel: String? { if case .channel(let c) = source { return c } else { return nil } }
    private var person: String? { if case .person(let p) = source { return p } else { return nil } }

    /// The column's to-dos with their places.
    private var items: [PersonTodo] {
        switch source {
        case .conv(let c):
            let place = AppModel.convPlace(c)
            return ConvTodoWords.ordered(model.convTodos(c)).map { PersonTodo(group: place, task: $0) }
        case .person(let pk):
            return model.personColumn(pk)
        case .channel(let id):
            // open ones, then today's done (CH-104: a done one leaves at midnight)
            return model.derive.tasks(id).filter { !$0.done || $0.doneToday }.map { PersonTodo(group: id, task: $0) }
        }
    }

    /// A channel's faces: me, then everyone a to-do here is on, most open first.
    private func channelPeople(_ shown: [TodoTask]) -> [String] {
        var open = [String: Int]()
        var order = [String]()
        for t in shown {
            // whoever had one of these by name keeps their face (their only to-do given to everybody)
            for was in t.hadByName where was != t.assignee && open[was] == nil { order.append(was); open[was] = 0 }
            guard let a = t.assignee else { continue }
            if open[a] == nil { order.append(a) }
            open[a, default: 0] += t.done ? 0 : 1
        }
        let rest = order.filter { $0 != model.me }.sorted { (open[$0] ?? 0) > (open[$1] ?? 0) }
        return [model.me] + rest
    }

    /// Under face F ("" = Nobody): on them; everybody's while they have not done it (mine: also
    /// once I have, until midnight) (CH-118). A to-do just given away from F stays, dimmed, until
    /// that has reached the belfry (CH-115).
    private func inList(_ t: TodoTask, _ f: String) -> Bool {
        if t.whoPendingFrom == f, !t.done { return true }
        if f.isEmpty { return t.assignee == nil && !t.everybody && !t.done }
        return t.assignee == f || (t.everybody && (f == model.me || t.doneBy[f] == nil))
    }

    /// Another person's face is picked: everybody's rows follow THEIR mark (the lead, 22 Dec).
    private var theirFace: String? { filter.flatMap { $0.isEmpty || $0 == model.me ? nil : $0 } }

    /// What is under face F: given by name first, then everybody's (CH-126). Another person's
    /// everybody's are read as that person has them (their mark, today's only), in a channel.
    private func listFor(_ f: String, _ shown: [PersonTodo], dayStart: Int) -> [PersonTodo] {
        let theirs = shown.filter { inList($0.task, f) }
        if f.isEmpty { return theirs }
        guard f != model.me, let channel else { return theirs.namedFirst() }
        let named = theirs.filter { !$0.task.everybody }
        let each = model.derive.tasks(channel).everybodys(for: f, dayStart: dayStart).map { PersonTodo(group: channel, task: $0) }
        return named + each
    }

    var body: some View {
        let shown = items
        let now = Int.now
        let steps = stepsByConv(shown)
        let agent = conv.flatMap { model.convAgent($0) }
        // one person's list (CH-126): given to them by name first, then everybody's; no face picked: as it was
        let dayStart = Int(Calendar.current.startOfDay(for: Date()).timeIntervalSince1970)
        let list = filter.map { f in listFor(f, shown, dayStart: dayStart) } ?? shown
        // a channel's faces count everybody's to-dos by each person's own mark: also one I did before today
        let forFaces: [TodoTask] = channel.map { id in model.derive.tasks(id).filter { $0.everybody || !$0.done || $0.doneToday } } ?? shown.map(\.task)
        VStack(alignment: .leading, spacing: 0) {
            // no title row on a phone (board todo-column/phone-group): the faces come first,
            // the conversation's header above already shows the count
            if let person {
                personHead(person, shown.map(\.task))
            } else if let conv, !shown.isEmpty {
                if let agent { agentHead(agent, shown.map(\.task)) } else { faces(model.convPeople(conv), shown.map(\.task)) }
            } else if channel != nil, !forFaces.isEmpty {
                // (also when all that is left is everybody's one I did before today: others still have it)
                faces(channelPeople(shown.map(\.task)), forFaces)
            }
            if let add {
                Button { add(filter) } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "plus").foregroundStyle(.secondary)
                        Text(addWords).foregroundStyle(.secondary)
                        Spacer()
                    }
                    .font(.body).padding(.horizontal, 14).frame(minHeight: 44)
                    .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.secondary.opacity(0.3), lineWidth: 1))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 16).padding(.vertical, 8)
                .accessibilityIdentifier("dm-todo-add")
                if let person {
                    // board todo-column/one-person: where the new one goes
                    Text("It goes in your DM with \(model.firstName(person)), already on them.")
                        .font(.footnote).foregroundStyle(.secondary).padding(.horizontal, 20).padding(.bottom, 6)
                }
            }
            if shown.isEmpty && (channel == nil || forFaces.isEmpty) {
                Text("No to-dos yet. Write one below.")
                    .font(.subheadline).foregroundStyle(.secondary).padding(.horizontal, 16).padding(.vertical, 8)
            } else if list.isEmpty, let f = filter {
                Text(f.isEmpty ? "Every to-do is on someone. Tap a face to see theirs." : "Nothing on \(f == model.me ? "you" : model.firstName(f)) today.")
                    .font(.subheadline).foregroundStyle(.secondary).padding(.horizontal, 16).padding(.vertical, 8)
            }
            let working = list.filter { AppModel.todoIsOn($0, now: now) }
            let next = list.filter { !$0.task.done && ($0.task.assignee != nil || $0.task.everybody) && !AppModel.todoIsOn($0, now: now) }
            let nobody = list.filter { !$0.task.done && $0.task.assignee == nil && !$0.task.everybody }
            let done = list.filter(\.task.done)
            // who a swipe offers, once per place (not once per row per redraw)
            let recent = Dictionary(uniqueKeysWithValues: Set(list.map(\.group)).map { ($0, model.todoRecentPeople($0)) })
            // lazy: a long column builds only the rows on screen
            // ONE ForEach over headings and rows: a to-do that changes section moves inside one list
            // and keeps its row. Four ForEach blocks, one per section, were here until 22 Dec: a row
            // that went from "Open" to "Up next" while the column was under the pushed to-do kept its
            // old words ("Nobody yet" under Up next: Xavier's screenshot; UI test, run 51056758906).
            let flat = ColumnItem.flat([("Working on now", working, false), ("Up next", next, true), ("Open", nobody, true), ("Done today", done, true)])
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(flat) { item in
                    switch item {
                    case .heading(_, let words):
                        Text(words).font(.caption.weight(.semibold)).textCase(.uppercase)
                            .foregroundStyle(.secondary).padding(.horizontal, 16).padding(.top, 10).padding(.bottom, 2)
                    case .row(let r):
                        row(r, steps: steps, agent: agent, recent: recent)
                    }
                }
            }
        }
        .padding(.bottom, 8)
        .accessibilityIdentifier(person != nil ? "person-todos-column" : channel != nil ? "channel-todos-column" : "dm-todos-pulled")
        .onChange(of: items.isEmpty, initial: true) { _, none in if !none, chosen == nil { chosen = .some(items.map(\.task).opensOn) } }
        .onChange(of: chosen) { _, f in onFilter(f ?? nil) }
        .sheet(item: $assigning) { r in
            if let c = AppModel.convOf(place: r.group) { ConvAssignSheet(conv: c, t: r.task) }
            else {
                TodoAssignSheet(group: r.group, t: r.task)
            }
        }
        .task {
            guard let conv else { return }
            if autoFilter {
                try? await Task.sleep(nanoseconds: 500_000_000)
                chosen = .some(model.convPeople(conv).first { $0 != model.me })
            }
            guard autoAssign else { return }
            try? await Task.sleep(nanoseconds: 700_000_000)
            assigning = items.first { !$0.task.done && $0.task.assignee == nil }
        }
    }

    private var addWords: String {
        if let person { return "Add a to-do for \(model.firstName(person))…" }
        guard let f = filter, !f.isEmpty else { return "Add a to-do…" }
        return f == model.me ? "Add a to-do for you…" : "Add a to-do for \(model.firstName(f))…"
    }

    /// The conversations' steps, once each (for "on it since 10:12").
    private func stepsByConv(_ shown: [PersonTodo]) -> [String: [ConvTodos.Step]] {
        var out = [String: [ConvTodos.Step]]()
        for r in shown {
            if let c = AppModel.convOf(place: r.group), out[c] == nil { out[c] = model.convSteps(c) }
        }
        return out
    }

    /// When its person took it: a conversation's claim, a channel's working stretch.
    private func since(_ r: PersonTodo, _ steps: [String: [ConvTodos.Step]]) -> Int? {
        if let c = AppModel.convOf(place: r.group) { return ConvTodoWords.since(steps[c] ?? [], r.task) }
        return r.task.workingSince
    }

    /// A face ringed with today's progress, the name, "2 of 5 done today".
    private func head(_ pk: String, done: Int, all: Int, color: Color, note: String = "") -> some View {
        HStack(spacing: 12) {
            ZStack {
                TodoProgressRing(fraction: all == 0 ? 0 : Double(done) / Double(all), color: color)
                Avatar(pubkey: pk, size: 36)
            }
            .frame(width: 50, height: 50)
            VStack(alignment: .leading, spacing: 1) {
                Text(model.name(pk)).font(.body.weight(.semibold)).lineLimit(1)
                Text("\(done) of \(all) done today" + note).font(.footnote).foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(.horizontal, 16).padding(.vertical, 6)
        .accessibilityElement(children: .combine)
    }

    /// An agent's conversation: no faces; its face ringed in its working colour, "2 of 5 done today".
    private func agentHead(_ agent: String, _ shown: [TodoTask]) -> some View {
        let mine = shown.filter { $0.assignee == agent }
        return head(agent, done: mine.filter(\.done).count, all: mine.count, color: .orange)
    }

    /// One person (board todo-column/one-person): their face, "1 of 3 done today", only what I can see.
    private func personHead(_ pk: String, _ shown: [TodoTask]) -> some View {
        head(pk, done: shown.filter(\.done).count, all: shown.count, color: model.derive.isAgent(pk) ? .orange : .green,
             note: " · only what you can see")
    }

    /// The faces (CH-110): Nobody first, then me, then the others, each with its ring and done/all today.
    private func faces(_ people: [String], _ shown: [TodoTask]) -> some View {
        let nobody = shown.filter { !$0.done && $0.assignee == nil && !$0.everybody }.count
        // once for the row of faces: everybody's count under every face (CH-118), each person's own done
        let dayStart = Int(Calendar.current.startOfDay(for: Date()).timeIntervalSince1970)
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                face(key: "", name: "Nobody", count: "\(nobody)", label: "Nobody yet: \(nobody) open") {
                    ZStack {
                        Circle().strokeBorder(Color.secondary.opacity(0.5), style: StrokeStyle(lineWidth: 1.5, dash: [3, 3]))
                            .frame(width: 36, height: 36)
                        Image(systemName: "person").font(.system(size: 15)).foregroundStyle(.secondary)
                    }
                }
                ForEach(people, id: \.self) { pk in
                    let n = TodoDoneCount.face(shown, pk, dayStart: dayStart)
                    face(key: pk, name: pk == model.me ? "You" : model.firstName(pk), count: "\(n.done)/\(n.all)",
                         label: "\(pk == model.me ? "You" : model.firstName(pk)): \(n.done) of \(n.all) done today") {
                        ZStack {
                            TodoProgressRing(fraction: n.all == 0 ? 0 : Double(n.done) / Double(n.all))
                            Avatar(pubkey: pk, size: 36)
                        }
                    }
                }
            }
            .padding(.horizontal, 10)
        }
        .padding(.bottom, 4)
    }

    private func face<V: View>(key: String, name: String, count: String, label: String, @ViewBuilder pic: () -> V) -> some View {
        let sel = filter == key
        return Button {
            chosen = .some(sel ? nil : key)
        } label: {
            VStack(spacing: 3) {
                pic().frame(width: 50, height: 50)
                Text(name).font(.caption.weight(sel ? .bold : .medium)).foregroundStyle(.primary).lineLimit(1)
                Text(count).font(.caption.weight(.semibold)).monospacedDigit().foregroundStyle(sel ? Color.accentColor : .secondary)
            }
            .frame(width: 62).padding(.vertical, 4)
            .background(sel ? Color.accentColor.opacity(0.12) : Color.clear, in: RoundedRectangle(cornerRadius: 12))
            .opacity(filter == nil || sel ? 1 : 0.45)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityAddTraits(sel ? .isSelected : [])
        .accessibilityIdentifier("dm-todo-face")
    }


    /// Under the title: where it stands; one person's rows say where it lives first ("#townsquare ·
    /// on it since 10:12", "Garden crew", "DM with you · done 9:30").
    private func words(_ r: PersonTodo, steps: [String: [ConvTodos.Step]], agent: String?) -> String {
        let t = r.task
        if channel != nil { return channelWords(r) }
        guard let person else { return ConvTodoWords.state(model, t, agent: agent, since: since(r, steps)) }
        var s = model.todoPlaceName(r.group, for: person)
        if t.done {
            s += " · done " + ConvTodoWords.clock(t.doneAt)
        } else if AppModel.todoIsOn(r, now: Int.now) || t.claimed {
            s += " · on it" + (since(r, steps).map { " since " + ConvTodoWords.clock($0) } ?? "")
        }
        if !t.done, let due = t.due { s += " · due " + ConvTodoWords.dueWords(due) }
        return s
    }

    /// A channel's row: "Lina · working on it since 10:12", "Ben · on it", "Nobody yet", "Lina · done 9:30".
    private func channelWords(_ r: PersonTodo) -> String {
        let t = r.task
        if t.everybody {
            // CH-118: each person's own done
            if t.done { return "Everybody · " + (theirFace.map { model.firstName($0) + " did it " } ?? "you did it ") + ConvTodoWords.clock(t.doneAt) }
            return model.derive.everybodyWords(t, in: r.group) + (t.due.map { " · due " + ConvTodoWords.dueWords($0) } ?? "")
        }
        guard let a = t.assignee else { return t.done ? "done " + ConvTodoWords.clock(t.doneAt) : "Nobody yet" }
        var s = a == model.me ? "You" : model.firstName(a)
        if t.done { return s + " · done " + ConvTodoWords.clock(t.doneAt) }
        if AppModel.todoIsOn(r, now: Int.now) {
            s += " · working on it" + (t.workingSince.map { " since " + ConvTodoWords.clock($0) } ?? "")
        } else {
            s += " · on it"
        }
        if let due = t.due { s += " · due " + ConvTodoWords.dueWords(due) }
        return s
    }

    private func row(_ r: PersonTodo, steps: [String: [ConvTodos.Step]], agent: String?, recent: [String: [String]]) -> some View {
        let t = r.task
        let now = agent != nil && t.assignee == agent && t.claimed && !t.done
        let rowConv = AppModel.convOf(place: r.group)
        return TodoAssignSwipe(r: r, recent: recent[r.group] ?? [], fill: channel != nil ? Color(uiColor: .secondarySystemGroupedBackground) : Color(.systemBackground),
                               other: { hideKeyboard(); assigning = r }) { clock in
          HStack(spacing: 4) {
            TodoTick(t: t, group: r.group, readOnly: t.everybody && theirFace != nil)
            // the finger lifting at the end of a swipe is no tap on the row
            Button { if !clock.recent { open(r) } } label: {
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(model.derive.shownWords(t.title)).font(.body).foregroundStyle(t.done ? .secondary : .primary).strikethrough(t.done).lineLimit(2)
                        Text(words(r, steps: steps, agent: agent))
                            .font(.footnote).foregroundStyle(now ? Color.orange : Color.secondary).lineLimit(1)
                            // CH-115: who it is on shows at once, dimmed until it has reached the belfry
                            .opacity(t.whoPendingFrom == nil ? 1 : TodoBar.dim)
                            .accessibilityIdentifier(t.whoPendingFrom == nil ? "todo-row-who" : "todo-row-who-sending")
                    }
                    Spacer(minLength: 4)
                    if t.hasFiles {
                        // CH-111: it has pictures or files
                        TodoRowThumb(t: t)
                    }
                    if filter == nil, agent == nil, person == nil {
                        if t.everybody { Image(systemName: "person.3.fill").font(.system(size: 11)).foregroundStyle(.secondary).frame(width: 22, height: 22).accessibilityHidden(true) }
                        else if let a = t.assignee { Avatar(pubkey: a, size: 22).accessibilityHidden(true) }
                        else { Circle().strokeBorder(Color.secondary.opacity(0.5), style: StrokeStyle(lineWidth: 1, dash: [2, 2])).frame(width: 22, height: 22).accessibilityHidden(true) }
                    }
                    Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier(channel != nil ? "todo-col-open" : "todo-row-open")
        }
          .padding(.trailing, 16).padding(.leading, 6).padding(.vertical, 2)
          .background(now ? Color.orange.opacity(0.08) : Color.clear)
        }
        .contextMenu {
            if channel != nil, !t.done, !model.locked(r.group), !model.guestReading {
                Button { model.assignTodo(t, in: r.group, to: model.me) } label: { Label("Me", systemImage: "person.crop.circle.badge.checkmark") }
                Button { assigning = r } label: { Label("Assign to…", systemImage: "person.crop.circle.badge.plus") }
            }
            // a channel's to-do: Delete is on its screen
            if let rowConv {
                if !t.done { Button { assigning = r } label: { Label("Assign to…", systemImage: "person.crop.circle.badge.plus") } }
                if t.author == model.me {
                    Button(role: .destructive) { Task { await model.convTodo(t.id, conv: rowConv, "delete") } } label: { Label("Delete", systemImage: "trash") }
                }
            }
        }
        .accessibilityIdentifier(channel != nil ? "" : "dm-todo-row")
    }
}

/// One person's To-dos column as its own screen, pushed from their profile's All to-dos (board
/// todo-column/phone-one-person): ‹ back to the profile, their ring and "1 of 3 done today", Add
/// a to-do for them (in our conversation, already on them), the rows; a row pushes its to-do.
struct PersonTodosScreen: View {
    @EnvironmentObject var model: AppModel
    let pubkey: String
    @State private var opening: TodoKey?

    var body: some View {
        let _ = model.version
        let conv = model.personAddConv(pubkey)
        ScrollView {
            ConvTodosPulled(person: pubkey,
                            open: { r in opening = TodoKey(group: r.group, task: r.task.id) },
                            add: nil)
        }
        .scrollDismissesKeyboard(.interactively)
        // THE composer at the foot, as everywhere text is written (boards todo-column/add, add-person;
        // Xavier, 17 and 20 Dec): it goes in our conversation, already on them
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if let conv {
                // the one composer, with its ＋ (CH-111): the files are sealed like that conversation's own
                Composer(group: "", placeholder: "New to-do for \(model.firstName(pubkey))", threadMode: true, draftKey: "newtodo:d:\(conv)", typing: false,
                         audio: false, mentions: false, channels: false, preview: .off, fieldId: "todo-new", todoTitle: true) { text, files, _ in
                    Task { await model.addConvTodo(text, conv: conv, to: pubkey, files: files) }
                }
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                VStack(spacing: 0) {
                    Text("To-dos").font(.headline)
                    Text(model.name(pubkey)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                .accessibilityElement(children: .combine)
            }
        }
        .navigationDestination(item: $opening) { k in AnyTodoScreen(key: k).overRoot() }
        .alert("Not saved", isPresented: Binding(get: { model.personalError != nil }, set: { if !$0 { model.personalError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(model.personalError ?? "") }
        .accessibilityIdentifier("person-todos")
    }
}

/// What a To-dos column lists, flat: a section's heading, then its rows.
enum ColumnItem: Identifiable {
    /// The section's title (its identity) and the words shown ("Up next · 3").
    case heading(String, String)
    case row(PersonTodo)

    var id: String {
        switch self {
        case .heading(let title, _): return "heading:" + title
        case .row(let r): return r.id
        }
    }

    /// (title, its to-dos, whether the title carries the count): empty sections give nothing.
    static func flat(_ sections: [(String, [PersonTodo], Bool)]) -> [ColumnItem] {
        var out = [ColumnItem]()
        for (title, items, count) in sections where !items.isEmpty {
            out.append(.heading(title, count ? "\(title) · \(items.count)" : title))
            out += items.map { ColumnItem.row($0) }
        }
        return out
    }
}

/// A to-do row swiped right (CH-112, Xavier 20 Dec; boards todo-column/swipe-me, -swipe-people,
/// -swipe-other). First level: Me (blue); let go past it and the to-do is on me. Pulled further:
/// the row stays open on the faces of the people to-dos were given to lately (four at most, newest
/// first) and Other… last, which opens the list of everyone; a face tapped gives it. Already on
/// me: no Me, the faces come first. The column is a stack in a scroll view, not a List, so the
/// swipe is a sideways drag of its own (as `SwipeRow`): scrolling stays.
struct TodoAssignSwipe<Content: View>: View {
    @EnvironmentObject var model: AppModel
    let r: PersonTodo
    /// The faces it rests open on: worked out ONCE by the column, never by each row's body.
    let recent: [String]
    var fill: Color = Color(.systemBackground)
    let other: () -> Void
    @ViewBuilder var content: (SwipeClock) -> Content
    @State private var clock = SwipeClock()
    @State private var dx: CGFloat = 0
    @State private var axis: Axis?
    /// Resting open on the faces.
    @State private var open = false
    @State private var stage = 0
    /// True while a finger is in the drag; back to false by itself when the drag ends OR is
    /// cancelled (the scroll view takes the touch: `onEnded` never comes then).
    @GestureState private var dragging = false
    static var cell: CGFloat { 58 }

    private var enabled: Bool { !r.task.done && !model.locked(r.group) && !model.guestReading }
    private var offersMe: Bool { r.task.assignee != model.me }
    /// Everybody ("*") is one of them, not on a to-do that is everybody's already.
    private var people: [String] {
        Array(recent.filter { $0 == TodoTask.everybodyKey ? !r.task.everybody : $0 != r.task.assignee }.prefix(4))
    }
    /// How far the faces need: one cell each and Other….
    private var openWidth: CGFloat { CGFloat(people.count + 1) * TodoAssignSwipe.cell + 12 }
    /// Past this the faces show: after Me's level when Me is offered, else at once.
    private var facesAt: CGFloat { offersMe ? 150 : 60 }

    var body: some View {
        content(clock)
            .background(fill)
            .overlay {
                // open on the faces: a tap on the row closes it
                if open { Color.clear.contentShape(Rectangle()).onTapGesture { close() } }
            }
            .offset(x: dx)
            .background(alignment: .leading) { under }
            .clipped()
            .simultaneousGesture(drag, including: enabled ? .all : .subviews)
            .onChange(of: dragging) { _, on in
                // a drag that was cancelled left its axis behind (the next touch then moved the
                // row sideways while scrolling, or never swiped) and the row half open
                // (after `onEnded`, when there is one: it reads the axis)
                guard !on else { return }
                DispatchQueue.main.async {
                    guard !dragging else { return }
                    axis = nil
                    stage = 0
                    if dx != 0, !(open && dx == openWidth) { close() }
                }
            }
            .accessibilityActions {
                if enabled {
                    if offersMe { Button("Assign to me") { give(model.me) } }
                    ForEach(people, id: \.self) { pk in Button(pk == TodoTask.everybodyKey ? "Give to everybody" : "Give to \(model.firstName(pk))") { give(pk) } }
                    Button("Give to someone else") { other() }
                }
            }
    }

    private func close() { withAnimation(.snappy) { dx = 0; open = false } }

    private func give(_ pk: String) {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        if pk == TodoTask.everybodyKey { model.assignTodoEverybody(r.task, in: r.group) } else { model.assignTodo(r.task, in: r.group, to: pk) }
        close()
    }

    @ViewBuilder private var under: some View {
        if dx > 0 {
            if open || dx >= facesAt {
                HStack(spacing: 0) {
                    ForEach(people, id: \.self) { pk in
                        Button { give(pk) } label: {
                            VStack(spacing: 2) {
                                if pk == TodoTask.everybodyKey {
                                    Image(systemName: "person.3.fill").font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
                                        .frame(width: 30, height: 30).background(Color.secondary.opacity(0.18), in: Circle())
                                } else {
                                    Avatar(pubkey: pk, size: 30)
                                }
                                Text(pk == TodoTask.everybodyKey ? "Everybody" : model.firstName(pk)).font(.caption2).foregroundStyle(.primary).lineLimit(1).minimumScaleFactor(0.8)
                            }
                            .frame(width: TodoAssignSwipe.cell).frame(maxHeight: .infinity).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(pk == TodoTask.everybodyKey ? "Give to everybody" : "Give to \(model.firstName(pk))")
                        .accessibilityIdentifier(pk == TodoTask.everybodyKey ? "todo-swipe-everybody" : "todo-swipe-person")
                    }
                    Button { close(); other() } label: {
                        VStack(spacing: 2) {
                            Image(systemName: "ellipsis").font(.system(size: 14, weight: .semibold)).frame(width: 30, height: 30)
                                .background(Color.secondary.opacity(0.18), in: Circle())
                            Text("Other…").font(.caption2).foregroundStyle(.primary).lineLimit(1)
                        }
                        .frame(width: TodoAssignSwipe.cell).frame(maxHeight: .infinity).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("todo-swipe-other")
                    Spacer(minLength: 0)
                }
                .padding(.leading, 6)
                .frame(width: max(dx, openWidth), alignment: .leading)
                .frame(maxHeight: .infinity)
                .background(Color(uiColor: .tertiarySystemFill))
                // its buttons are their own elements (a UI test found none of them, run 51056758906)
                .accessibilityElement(children: .contain)
            } else {
                let on = dx >= SwipeRow<EmptyView>.first
                HStack {
                    Label("Me", systemImage: "person.badge.plus").labelStyle(.titleAndIcon)
                        .font(.subheadline.weight(.semibold)).foregroundStyle(.white).lineLimit(1).fixedSize()
                        .padding(.horizontal, 20)
                    Spacer(minLength: 0)
                }
                .frame(width: dx, alignment: .leading).frame(maxHeight: .infinity).clipped()
                .background(on ? Color.blue : Color(.systemGray3))
                .accessibilityHidden(true)
            }
        }
    }

    private var drag: some Gesture {
        DragGesture(minimumDistance: 16, coordinateSpace: .local)
            .updating($dragging) { _, on, _ in on = true }
            .onChanged { v in
                if axis == nil { axis = abs(v.translation.width) > abs(v.translation.height) * 1.5 ? .horizontal : .vertical }
                guard axis == .horizontal else { return }
                clock.at = Date()
                let base: CGFloat = open ? openWidth : 0
                dx = max(0, min(base + v.translation.width, openWidth + 40))
                let s = dx >= facesAt ? 2 : offersMe && dx >= SwipeRow<EmptyView>.first ? 1 : 0
                if s != stage { stage = s; if s > 0 { UIImpactFeedbackGenerator(style: .light).impactOccurred() } }
            }
            .onEnded { _ in
                let sideways = axis == .horizontal
                axis = nil
                stage = 0
                guard sideways else { return }
                if dx >= facesAt {
                    withAnimation(.snappy) { dx = openWidth; open = true }
                } else if offersMe, !open, dx >= SwipeRow<EmptyView>.first {
                    give(model.me)
                } else {
                    close()
                }
            }
    }
}

extension AppModel {
    /// The people a to-do of PLACE is likely given to (CH-112), newest first, without me: in a
    /// conversation its people, the ones given to-dos there first; in a channel or group the
    /// people of it that to-dos were given to lately anywhere (the 2101 assigns this phone holds).
    func todoRecentPeople(_ place: String) -> [String] {
        if let conv = AppModel.convOf(place: place) {
            let given = convSteps(conv).filter { $0.verb == "assign" }.reversed().compactMap(\.to)
            var out = [String]()
            for pk in given + convPeople(conv) where pk != me && !out.contains(pk) { out.append(pk) }
            return out
        }
        let g = group(place)
        // everybody is a choice like a person (CH-112; channels and groups only, never "Just me")
        let each = !PersonalTodos.isPlace(place)
        return derive.recentGiven().filter { $0 == TodoTask.everybodyKey ? each : derive.inChannel(g, $0) }
    }
}

/// The files of a conversation's to-do or comment (CH-111): sealed ones opened as that
/// conversation's message files (pictures, then file rows); plain ones as a message's.
struct TodoFilesBlock: View {
    let files: [DmFile]
    var media: [Media] = []
    var body: some View {
        let pictures = files.filter(\.isPicture)
        VStack(alignment: .leading, spacing: 6) {
            if pictures.count == 1 { DmPicture(file: pictures[0], width: 240, all: pictures, index: 0) }
            else if pictures.count > 1 { DmPictureGrid(files: pictures, mine: false) }
            ForEach(Array(files.filter { !$0.isPicture }.enumerated()), id: \.offset) { _, f in DmFileRow(file: f, mine: false) }
            if !media.isEmpty { MediaBlock(media: media) }
        }
    }
}

/// What a row shows of a to-do's files (CH-111, board todo-column/phone-all): its first picture
/// as a 36 pt thumb, or a tile with the first file's type ("PDF"). Never tappable: the row opens.
struct TodoRowThumb: View {
    let t: TodoTask
    static let side: CGFloat = 36

    /// The tile's word: the name's or address's extension, at most four letters; "FILE" without one.
    static func word(name: String?, url: String) -> String {
        let ext = [name, URL(string: url)?.path].compactMap { $0 }
            .map { ($0 as NSString).pathExtension }.first { !$0.isEmpty && $0.count <= 4 && $0.allSatisfy { $0.isLetter || $0.isNumber } }
        return (ext ?? "file").uppercased()
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        Group {
            if let f = t.files.first(where: \.isPicture) {
                DmPicture(file: f, width: Self.side, height: Self.side, radius: 8).allowsHitTesting(false)
            } else if let m = t.media.first(where: \.isImage) {
                CachedImage(url: URL(string: m.url)) { phase in
                    if case .success(let img) = phase { img.resizable().scaledToFill() } else { Color(uiColor: .tertiarySystemFill) }
                }
            } else {
                let w = t.files.first.map { Self.word(name: $0.name, url: $0.url) } ?? t.media.first.map { Self.word(name: $0.name, url: $0.url) } ?? "FILE"
                Text(w).font(.system(size: 10, weight: .bold)).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.7)
                    .frame(maxWidth: .infinity, maxHeight: .infinity).background(Color(uiColor: .tertiarySystemFill))
            }
        }
        .frame(width: Self.side, height: Self.side)
        .clipShape(shape)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Has files")
        .accessibilityIdentifier("todo-row-thumb")
    }
}

/// A to-do from a list that mixes channels and conversations: a conversation's ("dm:<conv>")
/// opens its own screen, a channel's the channel to-do's.
struct AnyTodoScreen: View {
    let key: TodoKey
    var body: some View {
        if let c = AppModel.convOf(place: key.group) { ConvTodoScreen(conv: c, task: key.task, comment: key.comment) } else { TodoScreen(key: key) }
    }
}

/// The card where a to-do was made: the ring, the title, who is on it; a tap opens the to-do.
struct ConvTodoCard: View {
    @EnvironmentObject var model: AppModel
    let conv: String
    let t: TodoTask
    let open: () -> Void

    var body: some View {
        HStack(alignment: .center, spacing: 4) {
            TodoTick(t: t, group: AppModel.convPlace(conv), size: 40)
            Button(action: open) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(MarkdownText.plainLinks(t.title, model)).font(.body).strikethrough(t.done)
                            .foregroundStyle(t.done ? .secondary : .primary)
                        HStack(spacing: 4) {
                            Text(ConvTodoWords.state(model, t, agent: model.convAgent(conv)))
                            if t.pending { SendMarkGlyph(mark: .clock) }
                        }
                        .font(.footnote).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.vertical, 6).padding(.trailing, 12)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("dm-todo-card")
    }
}

/// CH-85: four or more similar steps in a row, as in a channel: a caret at the start opens and folds
/// the run; it folds again when the conversation is left.
struct ConvTodoRunLine: View {
    @EnvironmentObject var model: AppModel
    let steps: [ConvTodos.Step]
    let isOpen: Bool
    let toggle: () -> Void

    var body: some View {
        let s = steps[0], icon = ConvTodoStepLine.stateIcon(s.verb)
        let who = s.who == model.me ? "You" : model.derive.isAgent(s.who) ? model.name(s.who) : model.firstName(s.who)
        Button(action: toggle) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    .rotationEffect(.degrees(isOpen ? 90 : 0))
                Image(systemName: icon.0).font(.footnote).foregroundStyle(icon.1).accessibilityHidden(true)
                (Text(who).fontWeight(.semibold).foregroundStyle(.primary) + Text(" " + ConvTodos.runWords(s.verb, steps.count)))
                    .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.leading)
                Spacer(minLength: 8)
                Text(ConvTodoWords.clock(steps.last?.at)).font(.caption2).foregroundStyle(.tertiary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint(isOpen ? "Folds these lines" : "Shows the lines")
        .accessibilityIdentifier("dm-todo-run")
    }
}

/// A quiet line for a step: "Lina is on Book the hall", "Lina marked Print the poster done",
/// "Minutes helper made 5 to-dos ›" (several made in a row by one person, folded).
struct ConvTodoStepLine: View {
    @EnvironmentObject var model: AppModel
    let conv: String
    let steps: [ConvTodos.Step]
    var now = false
    let tap: () -> Void

    var body: some View {
        let s = steps[0]
        Button(action: tap) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                // channels/activity-folded (belfry-canvas, Messages v1797452782-1943): the to-do's state
                // in front, no chevron: an empty ring (made, open), a green tick (done), orange (is on)
                let icon = ConvTodoStepLine.stateIcon(s.verb)
                Image(systemName: icon.0).font(.footnote).foregroundStyle(icon.1)
                    .accessibilityHidden(true)
                Text(words(s)).font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.leading)
                if now {
                    Text("NOW").font(.caption2.weight(.bold)).foregroundStyle(.white)
                        .padding(.horizontal, 5).padding(.vertical, 1).background(Color.blue, in: Capsule())
                }
                Spacer(minLength: 8)
                Text(ConvTodoWords.clock(steps.last?.at)).font(.caption2).foregroundStyle(.tertiary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("dm-todo-step")
    }

    static func stateIcon(_ verb: String) -> (String, Color) {
        switch verb {
        case "done": return ("checkmark.circle.fill", .green)
        case "claim", "assign": return ("circle.dotted.circle", .orange)
        default: return ("circle", .secondary)
        }
    }

    private func words(_ s: ConvTodos.Step) -> AttributedString {
        func b(_ x: String) -> AttributedString { var a = AttributedString(x); a.swiftUI.font = .footnote.weight(.semibold); a.swiftUI.foregroundColor = .primary; return a }
        func p(_ x: String) -> AttributedString { AttributedString(x) }
        // first names, as the boards: "Lina is on Book the hall" (an agent keeps its whole name)
        let who = b(s.who == model.me ? "You" : model.derive.isAgent(s.who) ? model.name(s.who) : model.firstName(s.who))
        let title = b(model.derive.shownWords(s.title))
        switch s.verb {
        case "made": return who + p(" made a to-do")
        case "claim": return who + p(s.who == model.me ? " are on " : " is on ") + title
        case "unclaim": return who + p(" let go of ") + title
        case "assign": return who + p(" gave ") + title + p(" to ") + b(s.to.map { $0 == model.me ? "you" : model.firstName($0) } ?? "")
        case "unassign": return who + p(" took ") + title + p(" off ") + b(s.to.map { $0 == model.me ? "you" : model.firstName($0) } ?? "")
        case "done": return who + p(" marked ") + title + p(" done")
        case "undone": return who + p(" reopened ") + title
        default: return who + p(" worked on ") + title
        }
    }
}

/// New to-do from the ＋: the title, Who's on it (a segmented choice while everyone fits: up to
/// four with Nobody; more people: a menu), Add.
struct NewConvTodoSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let conv: String
    /// Who it is for when opened from a face of the To-dos column ("" = nobody).
    var preset = ""
    @State private var title = ""
    @State private var who = ""   // "" = nobody
    @FocusState private var focused: Bool

    var body: some View {
        let people = model.convPeople(conv)
        NavigationStack {
            Form {
                Section {
                    TextField("What needs doing", text: $title, axis: .vertical)
                        .font(.body).focused($focused)
                        .accessibilityIdentifier("dm-todo-title")
                }
                Section("Who’s on it") {
                    if people.count <= 3 {
                        Picker("Who’s on it", selection: $who) {
                            ForEach(people, id: \.self) { pk in Text(pk == model.me ? "Me" : model.firstName(pk)).tag(pk) }
                            Text("Nobody").tag("")
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                    } else {
                        Picker("Who’s on it", selection: $who) {
                            ForEach(people, id: \.self) { pk in Text(pk == model.me ? "Me" : model.name(pk)).tag(pk) }
                            Text("Nobody").tag("")
                        }
                        .pickerStyle(.menu)
                    }
                }
                // no Due here yet (the lead, 2026-12-16): a due date is read and shown, written by
                // no DM until a board draws the picker
            }
            .navigationTitle("New to-do")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    BusyButton {
                        await model.addConvTodo(title, conv: conv, to: who.isEmpty ? nil : who)
                        dismiss()
                    } label: { Text("Add").bold() }
                    .disabled(title.jsTrim().isEmpty || Actions.taskOver(title.jsTrim()) > 0)
                    .accessibilityIdentifier("dm-todo-save")
                }
            }
            .onAppear {
                focused = true
                who = preset
                if let d = model.launch.screen, d.hasPrefix("dmtodos"), d.hasSuffix("add") {
                    title = d.contains("group") ? "Ask the hall about keys" : "Buy tea lights"
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

/// Assign to: the conversation's people (me first) and Nobody; the row picked shows progress.
struct ConvAssignSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let conv: String
    let t: TodoTask
    @State private var busy: String?

    var body: some View {
        // CH-117: Unassigned, Me, then the others, each with "<done> of <assigned> done" here.
        // No Everybody in a conversation: its to-dos are sealed rumors with their own rules (CH-118 is a place's).
        let all = model.convTodos(conv)
        let people = model.convPeople(conv)
        NavigationStack {
            List {
                row("", title: "Unassigned", sub: "Anyone of you can take it") {
                    Image(systemName: "person.slash").font(.system(size: 14)).foregroundStyle(.secondary)
                        .frame(width: 32, height: 32).background(Color.secondary.opacity(0.15), in: Circle())
                }
                ForEach(people.filter { $0 == model.me } + people.filter { $0 != model.me }, id: \.self) { pk in
                    let theirs = all.filter { $0.assignee == pk }
                    let count = TodoDoneCount(done: theirs.filter(\.done).count, all: theirs.count).words
                    row(pk, title: pk == model.me ? "Me" : model.name(pk),
                        sub: model.derive.isAgent(pk) ? "Agent" : count ?? (pk == model.me ? model.name(pk) : nil)) {
                        Avatar(pubkey: pk, size: 32)
                    }
                }
            }
            .listStyle(.insetGrouped)
            .disabled(busy != nil)
            .leftTitle("Assign to", subtitle: model.derive.shownWords(t.title))
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { Button("Cancel") { dismiss() }.disabled(busy != nil) }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func row<Icon: View>(_ pk: String, title: String, sub: String?, @ViewBuilder icon: () -> Icon) -> some View {
        let current = (t.assignee ?? "") == pk
        return Button {
            guard busy == nil, !current else { dismiss(); return }
            busy = pk
            Task {
                await model.assignConvTodo(t, conv: conv, to: pk.isEmpty ? nil : pk)
                busy = nil
                dismiss()
            }
        } label: {
            HStack(spacing: 12) {
                icon()
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).foregroundStyle(.primary)
                    if let sub { Text(sub).font(.footnote).foregroundStyle(.secondary) }
                }
                Spacer()
                if busy == pk { ProgressView() } else if current { Image(systemName: "checkmark").foregroundStyle(Color.accentColor) }
            }
        }
        .accessibilityIdentifier("dm-assign-row")
    }
}

/// One to-do of a conversation: the tick and the title, who is on it (a tap: Assign to), the
/// comments and a field for one; Delete (its author) and Reopen in ⋯.
struct ConvTodoScreen: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let conv: String
    let task: String
    /// A link's comment: scrolled to it.
    var comment: String? = nil
    @State private var assigning = false
    @State private var askDelete = false
    @State private var moreEmoji: TaskComment?

    var body: some View {
        let _ = model.version
        if let t = model.convTodos(conv).first(where: { $0.id == task }) {
            content(t)
        } else {
            ContentUnavailableView("This to-do is gone", systemImage: "checklist",
                                   description: Text("It was deleted, or it is not on this phone yet."))
                .navigationTitle("To-do").navigationBarTitleDisplayMode(.inline)
        }
    }

    /// One line of the feed: a step ("took it", "gave it to Ben") or a comment.
    struct Entry: Identifiable {
        let id: String
        let who: String
        let at: Int
        var comment: String? = nil
        var said: TaskComment? = nil
        var words = ""
        var icon = "circle"
        var files: [DmFile] = []
        var media: [Media] = []
    }

    /// The to-do's steps and its comments, by time.
    private func entries(_ t: TodoTask, _ steps: [ConvTodos.Step]) -> [Entry] {
        func name(_ pk: String?) -> String { pk.map { $0 == model.me ? "you" : model.firstName($0) } ?? "someone" }
        var out = [Entry]()
        var onIt = Set<String>()
        for s in steps where s.task == t.id {
            let w: (String, String)?
            switch s.verb {
            case "made": w = ("made this to-do", "plus.circle")
            case "claim": w = ("took it", "person.crop.circle.badge.checkmark")
            case "unclaim": w = ("let it go", "person.crop.circle.badge.minus")
            case "assign": w = ("gave it to " + name(s.to), "person.crop.circle.badge.plus")
            case "unassign": w = ("took it off " + name(s.to), "person.crop.circle.badge.minus")
            case "done": w = ("marked it done", "checkmark.circle")
            case "undone": w = ("reopened it", "arrow.uturn.backward.circle")
            // CH-130: one line per start and per stop, none per heartbeat
            case "working": w = onIt.insert(s.who).inserted ? ("started it", "play.circle") : nil
            case "idle": w = onIt.remove(s.who) != nil ? ("stopped working on it", "pause.circle") : nil
            default: w = nil
            }
            if let w { out.append(Entry(id: s.id, who: s.who, at: s.at, words: w.0, icon: w.1)) }
        }
        for (i, c) in t.comments.enumerated() { out.append(Entry(id: c.id.isEmpty ? "c\(i)-\(c.at)" : c.id, who: c.author, at: c.at, comment: c.text, said: c, files: c.files, media: c.media)) }
        return out.enumerated().sorted { ($0.element.at, $0.offset) < ($1.element.at, $1.offset) }.map(\.element)
    }

    private func react(_ emoji: String, _ c: TaskComment) {
        EmojiUsage.used(emoji)
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        let conv = conv
        Task {
            do { try await model.dms?.react(emoji, onComment: c, conv: conv) } catch {
                model.showToast((error as? EncEngine.Held)?.errorDescription ?? "Your reaction could not be sent. Try again.")
            }
            model.version += 1
        }
    }

    /// Held, a comment opens the same short menu as in a channel (CH-134, CH-135).
    @ViewBuilder private func commentMenu(_ c: TaskComment, _ t: TodoTask) -> some View {
        if !model.guestReading {
            ControlGroup {
                ForEach(EmojiUsage.top(4), id: \.self) { x in
                    Button { DispatchQueue.main.asyncAfter(deadline: .now() + MessageMenu.closeDelay) { react(x, c) } } label: { Text(x) }
                        .accessibilityLabel("React with \(x)")
                }
                Button { moreEmoji = c } label: { Label("More reactions", systemImage: "face.smiling") }
            }
            .controlGroupStyle(.compactMenu)
        }
        Section {
            if !c.text.isEmpty {
                Button {
                    UIPasteboard.general.string = c.text
                    UINotificationFeedbackGenerator().notificationOccurred(.success)
                } label: { Label("Copy text", systemImage: "doc.on.doc") }
            }
            Button {
                UIPasteboard.general.string = model.derive.privateTodoURL(t.id, comment: c.id)
                UINotificationFeedbackGenerator().notificationOccurred(.success)
            } label: { Label("Copy link", systemImage: "link") }
        }
    }

    @ViewBuilder private func content(_ t: TodoTask) -> some View {
        let steps = model.convSteps(conv)
        let agent = model.convAgent(conv)
        // CH-113 (Xavier, 20 Dec): ONE feed, the steps and the comments by time; no big header:
        // the top bar says who is on it and offers Assign to me / Give to someone…
        let feed = entries(t, steps)
        ScrollViewReader { proxy in
        List {
            if t.pending {
                Label("Not sent yet", systemImage: "clock").font(.footnote).foregroundStyle(.secondary).listRowSeparator(.hidden)
            }
            if !t.done, t.assignee == model.me {
                // CH-130: mine: Start, or Pause and Done, as buttons
                TodoMineButtons(t: t, me: model.me, working: t.claimed) { a in await model.convTodo(t.id, conv: conv, a) }
                    .listRowSeparator(.hidden)
            }
            if t.hasFiles {
                // CH-111: the to-do's own pictures and files
                TodoFilesBlock(files: t.files, media: t.media).listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
            }
            ForEach(feed) { e in
                SwiftUI.Group {
                    if let text = e.comment {
                        HStack(alignment: .top, spacing: 10) {
                            Avatar(pubkey: e.who, size: 32)
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(e.who == model.me ? "You" : model.name(e.who)).font(.subheadline.weight(.semibold))
                                    Text(ConvTodoWords.clock(e.at)).font(.caption).foregroundStyle(.secondary)
                                }
                                if !text.isEmpty { Text(model.derive.shownWords(text)) }
                                TodoFilesBlock(files: e.files, media: e.media)
                                let chips = model.dms?.chips(e.id) ?? []
                                if !chips.isEmpty {
                                    ReactionBar(reactions: chips.map { Reaction(emoji: $0.emoji, who: $0.who, mine: $0.mine ? e.id : nil, at: $0.at) }) { x in
                                        if let c = e.said { react(x, c) }
                                    }
                                    .padding(.top, 2)
                                }
                            }
                            Spacer(minLength: 0)
                        }
                        .contentShape(Rectangle())
                        .contextMenu { if let c = e.said { commentMenu(c, t) } }
                        .accessibilityElement(children: .contain)
                        .accessibilityIdentifier("dm-todo-comment-row")
                    } else {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Image(systemName: e.icon).font(.footnote).frame(width: 20)
                            (Text(e.who == model.me ? "You" : model.name(e.who)).fontWeight(.semibold) + Text(" " + e.words)
                                + Text("  " + ConvTodoWords.clock(e.at)).foregroundColor(.secondary)).font(.footnote)
                        }
                        .foregroundStyle(.secondary)
                        .accessibilityElement(children: .combine)
                    }
                }
                .id(e.id)
                .listRowSeparator(.hidden)
                .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
            }
        }
        .listStyle(.plain)
        .environment(\.defaultMinListRowHeight, 10)
        .scrollDismissesKeyboard(.interactively)
        .task {
            guard let c = comment else { return }
            try? await Task.sleep(nanoseconds: 500_000_000)
            withAnimation { proxy.scrollTo(c, anchor: .center) }
        }
        }
        .sheet(item: $moreEmoji) { c in
            ReactionPicker { x in
                moreEmoji = nil
                react(x, c)
            }
        }
        // CH-125: who it is on is the bar's second line, not a line under the title
        .safeAreaInset(edge: .top, spacing: 0) { TodoTitleBlock(t: t, group: AppModel.convPlace(conv)) }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            // the one composer with its ＋ (CH-111; no audio: as a channel's to-do comment)
            Composer(group: "", placeholder: "Comment", threadMode: true, draftKey: "todo:d:\(conv):\(t.id)", typing: false,
                     audio: false, mentions: false, channels: false, preview: .off, fieldId: "dm-todo-comment") { text, files, _ in
                Task { await model.commentConvTodo(t, conv: conv, text: text, files: files) }
            }
        }
        .navigationTitle(model.derive.shownWords(t.title))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            // CH-116: "To-do: <the beginning of the title>", then who it is on; left aligned; no menu
            // behind it. The tick is under the bar.
            ToolbarItem(placement: .principal) {
                TodoBarTitle(title: TodoBar.title(AttributedString(model.derive.shownWords(t.title))), sub: ConvTodoWords.state(model, t, agent: agent, since: ConvTodoWords.since(steps, t)),
                             id: "dm-todo-who")
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    TodoWhoRows(t: t, me: model.me, working: t.claimed,
                                assign: { to in Task { await model.assignConvTodo(t, conv: conv, to: to) } },
                                pick: { hideKeyboard(); assigning = true },
                                act: { a in Task { await model.convTodo(t.id, conv: conv, a) } })
                    Button {
                        UIPasteboard.general.string = model.derive.privateTodoURL(t.id)
                        UINotificationFeedbackGenerator().notificationOccurred(.success)
                    } label: { Label("Copy link", systemImage: "link") }
                    if t.author == model.me {
                        Divider()
                        Button(role: .destructive) { askDelete = true } label: { Label("Delete the to-do", systemImage: "trash") }
                    }
                } label: { Image(systemName: "ellipsis.circle") }
                .menuOrder(.fixed)
                .accessibilityLabel("More")
                .accessibilityIdentifier("dm-todo-more")
            }
        }
        .confirmationDialog("Delete this to-do?", isPresented: $askDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) { Task { await model.convTodo(t.id, conv: conv, "delete"); dismiss() } }
        } message: { Text("It goes for everyone in this conversation.") }
        .sheet(isPresented: $assigning) { ConvAssignSheet(conv: conv, t: t) }
    }
}
