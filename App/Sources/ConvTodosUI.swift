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
        steps.last { $0.task == t.id && $0.verb == "claim" && $0.who == t.assignee }?.at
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
    /// The face picked: a pubkey, "" for Nobody yet, nil for everyone.
    @State private var filter: String? = nil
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

    /// A channel's faces: me (when I have some), then everyone a to-do here is on, most open first.
    private func channelPeople(_ shown: [TodoTask]) -> [String] {
        var open = [String: Int]()
        var order = [String]()
        for t in shown {
            guard let a = t.assignee else { continue }
            if open[a] == nil { order.append(a) }
            open[a, default: 0] += t.done ? 0 : 1
        }
        let rest = order.filter { $0 != model.me }.sorted { (open[$0] ?? 0) > (open[$1] ?? 0) }
        return (order.contains(model.me) ? [model.me] : []) + rest
    }

    var body: some View {
        let shown = items
        let now = Int.now
        let steps = stepsByConv(shown)
        let agent = conv.flatMap { model.convAgent($0) }
        let list = filter.map { f in shown.filter { f.isEmpty ? $0.task.assignee == nil && !$0.task.done : $0.task.assignee == f } } ?? shown
        VStack(alignment: .leading, spacing: 0) {
            // no title row on a phone (board todo-column/phone-group): the faces come first,
            // the conversation's header above already shows the count
            if let person {
                personHead(person, shown.map(\.task))
            } else if let conv, !shown.isEmpty {
                if let agent { agentHead(agent, shown.map(\.task)) } else { faces(model.convPeople(conv), shown.map(\.task)) }
            } else if channel != nil, !shown.isEmpty {
                faces(channelPeople(shown.map(\.task)), shown.map(\.task))
            }
            if let f = filter { filterLine(f, list.map(\.task)) }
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
            if shown.isEmpty {
                Text(person != nil || channel != nil ? "No to-dos yet." : "No to-dos yet. Write one below.")
                    .font(.subheadline).foregroundStyle(.secondary).padding(.horizontal, 16).padding(.vertical, 8)
            }
            let working = list.filter { AppModel.todoIsOn($0, now: now) }
            let next = list.filter { !$0.task.done && $0.task.assignee != nil && !AppModel.todoIsOn($0, now: now) }
            let nobody = list.filter { !$0.task.done && $0.task.assignee == nil }
            let done = list.filter(\.task.done)
            section("Working on now", working, steps: steps, agent: agent, count: false)
            section("Up next", next, steps: steps, agent: agent)
            section("Open", nobody, steps: steps, agent: agent)
            section("Done today", done, steps: steps, agent: agent)
        }
        .padding(.bottom, 8)
        .accessibilityIdentifier(person != nil ? "person-todos-column" : channel != nil ? "channel-todos-column" : "dm-todos-pulled")
        .onChange(of: filter) { _, f in onFilter(f) }
        .sheet(item: $assigning) { r in
            if let c = AppModel.convOf(place: r.group) { ConvAssignSheet(conv: c, t: r.task) }
            else {
                AssignPickerSheet(subtitle: r.task.title, group: r.group, current: r.task.assignee,
                                  secondary: { pk in TodoAssign.onWords(model.derive, r.group, pk) },
                                  assign: { pk in if r.task.assignee != pk { model.assignTodo(r.task, in: r.group, to: pk) } })
            }
        }
        .task {
            guard let conv else { return }
            if autoFilter {
                try? await Task.sleep(nanoseconds: 500_000_000)
                filter = model.convPeople(conv).first { $0 != model.me }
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

    /// The people's faces (me first), each with its ring and done/all today; Nobody yet last.
    private func faces(_ people: [String], _ shown: [TodoTask]) -> some View {
        let nobody = shown.filter { !$0.done && $0.assignee == nil }.count
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                ForEach(people, id: \.self) { pk in
                    let theirs = shown.filter { $0.assignee == pk }
                    let done = theirs.filter(\.done).count
                    face(key: pk, name: pk == model.me ? "You" : model.firstName(pk), count: "\(done)/\(theirs.count)",
                         label: "\(pk == model.me ? "You" : model.firstName(pk)): \(done) of \(theirs.count) done today") {
                        ZStack {
                            TodoProgressRing(fraction: theirs.isEmpty ? 0 : Double(done) / Double(theirs.count))
                            Avatar(pubkey: pk, size: 36)
                        }
                    }
                }
                if nobody > 0 {
                    face(key: "", name: "Nobody", count: "\(nobody)", label: "Nobody yet: \(nobody) open") {
                        ZStack {
                            Circle().strokeBorder(Color.secondary.opacity(0.5), style: StrokeStyle(lineWidth: 1.5, dash: [3, 3]))
                                .frame(width: 36, height: 36)
                            Image(systemName: "person").font(.system(size: 15)).foregroundStyle(.secondary)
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
            filter = sel ? nil : key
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

    private func filterLine(_ f: String, _ list: [TodoTask]) -> some View {
        let words: String = f.isEmpty
            ? "Showing Nobody yet · \(list.count) open"
            : "Showing \(f == model.me ? "your" : model.firstName(f) + "’s") to-dos · \(list.filter(\.done).count) of \(list.count) done"
        return HStack {
            Text(words).font(.subheadline).lineLimit(1)
            Spacer()
            Button("Show all") { filter = nil }.font(.subheadline.weight(.semibold))
        }
        .padding(.horizontal, 16).padding(.vertical, 9)
        .background(Color.accentColor.opacity(0.1))
    }

    @ViewBuilder
    private func section(_ title: String, _ items: [PersonTodo], steps: [String: [ConvTodos.Step]], agent: String?, count: Bool = true) -> some View {
        if !items.isEmpty {
            Text(count ? "\(title) · \(items.count)" : title).font(.caption.weight(.semibold)).textCase(.uppercase)
                .foregroundStyle(.secondary).padding(.horizontal, 16).padding(.top, 10).padding(.bottom, 2)
            ForEach(items) { r in row(r, steps: steps, agent: agent) }
        }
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

    private func row(_ r: PersonTodo, steps: [String: [ConvTodos.Step]], agent: String?) -> some View {
        let t = r.task
        let now = agent != nil && t.assignee == agent && t.claimed && !t.done
        let rowConv = AppModel.convOf(place: r.group)
        return HStack(spacing: 4) {
            TodoTick(t: t, group: r.group)
            Button { open(r) } label: {
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(t.title).font(.body).foregroundStyle(t.done ? .secondary : .primary).strikethrough(t.done).lineLimit(2)
                        Text(words(r, steps: steps, agent: agent))
                            .font(.footnote).foregroundStyle(now ? Color.orange : Color.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    if filter == nil, agent == nil, person == nil {
                        if let a = t.assignee { Avatar(pubkey: a, size: 22).accessibilityHidden(true) }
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
                TodoFootComposer(placeholder: "New to-do for \(model.firstName(pubkey))",
                                 note: "It goes in your DM with \(model.firstName(pubkey)), already on them.") { text in
                    await model.addConvTodo(text, conv: conv, to: pubkey)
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

/// THE composer at the foot of a To-dos screen (boards todo-column/add, add-channel, add-person,
/// add-count, add-too-long): one field, Send; from 250 characters "268 of 300" under it, over 300
/// a red line and Send off (nothing is ever cut). No ＋ for files yet.
struct TodoFootComposer: View {
    let placeholder: String
    var note: String? = nil
    let send: (String) async -> Void
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        let over = Actions.taskOver(text) > 0
        VStack(alignment: .trailing, spacing: 4) {
            HStack(alignment: .bottom, spacing: 6) {
                TextField(placeholder, text: $text, axis: .vertical).lineLimit(1...6).font(.body)
                    .focused($focused)
                    .padding(.leading, 14).padding(.vertical, 8)
                    .accessibilityIdentifier("todo-new")
                BusyButton {
                    let t = text
                    text = ""
                    await send(t)
                } label: {
                    Image(systemName: "arrow.up.circle.fill").font(.system(size: 28))
                }
                .buttonStyle(.borderless)
                .disabled(text.jsTrim().isEmpty || over)
                .padding(.trailing, 5).padding(.bottom, 4)
                .accessibilityLabel("Add the to-do")
                .accessibilityIdentifier("todo-new-send")
            }
            .frame(minHeight: Composer.height)
            .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 19, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 19, style: .continuous).stroke(Color.secondary.opacity(0.25), lineWidth: 0.5))
            if let line = Actions.taskLimitLine(text) {
                Text(line).font(.footnote).foregroundStyle(over ? Color.red : Color.secondary)
                    .frame(maxWidth: .infinity, alignment: over ? .leading : .trailing).padding(.horizontal, 6)
            } else if focused, let note {
                Text(note).font(.footnote).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 6)
            }
        }
        .padding(.horizontal, 12).padding(.top, 8).padding(.bottom, 8)
        .background(.bar)
    }
}

/// A to-do from a list that mixes channels and conversations: a conversation's ("dm:<conv>")
/// opens its own screen, a channel's the channel to-do's.
struct AnyTodoScreen: View {
    let key: TodoKey
    var body: some View {
        if let c = AppModel.convOf(place: key.group) { ConvTodoScreen(conv: c, task: key.task) } else { TodoScreen(key: key) }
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
                        Text(MarkdownText.plainLinks(t.title)).font(.body).strikethrough(t.done)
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
                let icon = stateIcon(steps.count > 1 ? "made" : s.verb)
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

    private func stateIcon(_ verb: String) -> (String, Color) {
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
        if steps.count > 1 { return who + p(" made \(steps.count) to-dos") }
        let title = b(s.title)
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
        let open = model.convTodos(conv).filter { !$0.done }
        NavigationStack {
            List {
                ForEach(model.convPeople(conv), id: \.self) { pk in
                    let n = open.filter { $0.assignee == pk }.count
                    row(pk, title: pk == model.me ? "Me" : model.name(pk),
                        sub: model.derive.isAgent(pk) ? "Agent" : n > 0 ? "On \(n) to-do\(n == 1 ? "" : "s") here" : (pk == model.me ? model.name(pk) : nil)) {
                        Avatar(pubkey: pk, size: 32)
                    }
                }
                row("", title: "Nobody", sub: "Anyone of you can take it") {
                    Image(systemName: "minus").frame(width: 32, height: 32).background(Color.secondary.opacity(0.15), in: Circle())
                }
            }
            .listStyle(.insetGrouped)
            .disabled(busy != nil)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(busy != nil) }
                ToolbarItem(placement: .principal) {
                    VStack(spacing: 0) {
                        Text("Assign to").font(.headline)
                        Text(t.title).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    .accessibilityElement(children: .combine)
                }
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
    @State private var assigning = false
    @State private var askDelete = false
    @State private var comment = ""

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

    @ViewBuilder private func content(_ t: TodoTask) -> some View {
        let steps = model.convSteps(conv)
        let agent = model.convAgent(conv)
        List {
            Section {
                HStack(spacing: 4) {
                    TodoTick(t: t, group: AppModel.convPlace(conv))
                    Text(t.title).font(.title3.weight(.semibold)).strikethrough(t.done)
                }
                .listRowInsets(EdgeInsets(top: 4, leading: 6, bottom: 4, trailing: 16))
            }
            Section("Who’s on it") {
                Button { hideKeyboard(); assigning = true } label: {
                    HStack(spacing: 12) {
                        if let a = t.assignee { Avatar(pubkey: a, size: 28) } else { Image(systemName: "person.crop.circle.badge.questionmark").font(.title2).foregroundStyle(.secondary) }
                        VStack(alignment: .leading, spacing: 1) {
                            Text(t.assignee.map { $0 == model.me ? "You" : model.name($0) } ?? "Nobody yet").foregroundStyle(.primary)
                            Text(ConvTodoWords.state(model, t, agent: agent, since: ConvTodoWords.since(steps, t))).font(.footnote).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if !t.done { Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary) }
                    }
                }
                .disabled(t.done)
                .accessibilityIdentifier("dm-todo-who")
            }
            Section("Comments") {
                if t.comments.isEmpty { Text("No comments yet.").foregroundStyle(.secondary) }
                ForEach(Array(t.comments.enumerated()), id: \.offset) { _, c in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(c.author == model.me ? "You" : model.name(c.author)).font(.footnote.weight(.semibold))
                        Text(c.text)
                    }
                }
                HStack {
                    TextField("Comment", text: $comment, axis: .vertical).font(.body)
                    BusyButton {
                        let s = comment
                        comment = ""
                        await model.commentConvTodo(t, conv: conv, text: s)
                    } label: { Image(systemName: "arrow.up.circle.fill").font(.title2) }
                    .disabled(comment.jsTrim().isEmpty)
                    .accessibilityLabel("Send")
                }
            }
        }
        .navigationTitle("To-do")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    if t.done {
                        Button { Task { await model.convTodo(t.id, conv: conv, "undone") } } label: { Label("Reopen", systemImage: "arrow.uturn.backward.circle") }
                    }
                    if t.author == model.me {
                        Button(role: .destructive) { askDelete = true } label: { Label("Delete", systemImage: "trash") }
                    }
                } label: { Image(systemName: "ellipsis.circle") }
                .accessibilityLabel("More")
            }
        }
        .confirmationDialog("Delete this to-do?", isPresented: $askDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) { Task { await model.convTodo(t.id, conv: conv, "delete"); dismiss() } }
        } message: { Text("It goes for everyone in this conversation.") }
        .sheet(isPresented: $assigning) { ConvAssignSheet(conv: conv, t: t) }
    }
}
