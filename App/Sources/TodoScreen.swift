import BelfryCore
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

// A to-do's own screen (2026-11-18, the owner: "a way to claim, assign and unassign a todo. Put a >
// on the right to open a todo to discuss it"). Every list of to-dos shows rows whose tick box is
// its own tap target and whose rest opens this screen (a chevron at the end); comments, delete,
// claiming and assigning live here. Assigning is SPEC 19.41 (2101 `assign` with `p`).

/// Which to-do to open: its channel and its 2100's id.
struct TodoKey: Hashable, Identifiable {
    let group: String
    let task: String
    /// Scrolled to this comment (a link to it); not found: the to-do as usual.
    var comment: String? = nil
    var id: String { group + "|" + task }
}

/// A row of a to-do list: the tick box (its own button), then the title and who is on it, a
/// chevron; a tap on anything but the box opens the to-do (OPEN).
struct TodoRow: View {
    @EnvironmentObject var model: AppModel
    let t: TodoTask
    let group: String
    /// Under the title instead of who is on it (My to-dos: the channel's name).
    var subtitle: String? = nil
    /// The subtitle is the whole line (a profile's to-dos: whose they are is the profile's).
    var subtitleOnly = false
    let open: () -> Void

    var body: some View {
        HStack(alignment: .center, spacing: 6) {
            TodoTick(t: t, group: group)
            Button(action: open) {
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(MarkdownText.plainLinks(t.title, model)).font(.body).foregroundStyle(.primary).strikethrough(t.done).lineLimit(3)
                        HStack(spacing: 6) {
                            if t.isWorking(now: Int.now), let since = t.workingSince { WorkingRing(since: since) }
                            Text(line).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                    Spacer(minLength: 4)
                    if !t.comments.isEmpty {
                        Label("\(t.comments.count)", systemImage: "bubble.left").labelStyle(.titleAndIcon)
                            .font(.footnote).foregroundStyle(.secondary)
                            .accessibilityLabel(t.comments.count == 1 ? "1 comment" : "\(t.comments.count) comments")
                    }
                    Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                        .accessibilityHidden(true)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("Opens the to-do")
            .accessibilityIdentifier("todo-open")
        }
    }

    private var line: String {
        let who = model.derive.todoWho(t)
        guard let subtitle else {
            // Done today (CH-104, board todos/channel-todos): who ticked it and when, "Emma Lind · 10:15"
            if t.done, let at = t.doneAt {
                let by = model.derive.todoDoneBy(group, t)?.by ?? t.assignee
                return (by.map { $0 == model.me ? "You" : model.name($0) }.map { $0 + " · " } ?? "") + Format.time(at)
            }
            return who
        }
        if subtitleOnly { return subtitle }
        return t.assignee == nil ? subtitle : subtitle + " · " + who
    }
}

/// The box that ticks a to-do off (or back on): a 44 pt target of its own, locked while it goes.
struct TodoTick: View {
    @EnvironmentObject var model: AppModel
    let t: TodoTask
    let group: String
    /// The tap target (the header's tick is smaller: the navigation bar is 44 pt high).
    var size: CGFloat = 44
    /// Someone else's mark on everybody's to-do (their face picked in a column): shown, not mine to change.
    var readOnly = false
    var body: some View {
        BusyButton {
            if readOnly { return }
            model.todo(t, in: group, t.done ? "undone" : "done")
        } label: {
            Image(systemName: t.done ? "checkmark.circle.fill" : t.assignee != nil ? "circle.dotted.circle" : "circle")
                .font(size < 44 ? .title3 : .title2)
                .foregroundStyle(t.done ? Color.green : t.assignee != nil ? Color.orange : Color.secondary)
                .frame(width: size, height: size)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(model.locked(group) || model.guestReading || readOnly || model.readsOnly(group))
        .accessibilityLabel(readOnly ? (t.done ? "Done by them" : "Not done by them") : t.done ? "Done. Mark as not done" : "Mark as done")
        .accessibilityIdentifier("todo-tick")
    }
}

/// One to-do in one shape (canvas one-shape/todo-mid, todo-conversation, todo-pulled, todo-done,
/// 2026-11-22). The header is the tick and the title, then one icon row: who is on it (a person
/// icon and a name, or "Unassigned"), comments, files, photos; no due date. Three levels: folded
/// (the header, then the conversation), mid (the default while it needs me, i.e. open and on me
/// or on nobody: the due line and two lines of the description + More) and pulled (tap the
/// header or More: the due line, the whole description, the message it came from). The
/// conversation weaves the quiet lines (made, took it, assigned, done, set the due date) into the
/// comments; "Comment" is at the bottom. Done = the tick, no Done button. Claim, assign, the due
/// date and delete are in •••.
struct TodoScreen: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let key: TodoKey
    /// Back to the channel at its message's thread (from a channel's To-dos); nil elsewhere.
    var go: ((LogGo) -> Void)? = nil
    @State private var askDelete = false
    @State private var picking = false
    @State private var dueOpen = false
    @State private var editOpen = false
    /// A line of an edit, tapped: the to-do as that version said it.
    @State private var version: TodoVersionRoute?
    /// The message it was made from, pushed from ⋯ outside a channel's To-dos.
    @State private var fromMessage: ChatRoute?
    /// "Show more" was tapped: the whole text, where it came from, Edit and the due date (CH-125).
    @State private var open = false
    /// CH-109: "Move to…" in ⋯, and the moved to-do opened in its new place.
    @State private var moveOpen = false
    @State private var movedOpen: TodoKey?

    var body: some View {
        let _ = model.version
        let d = model.derive
        if let t = d.tasksWithMoved(key.group).first(where: { $0.id == key.task }) {
            content(t, d)
        } else {
            ContentUnavailableView("This to-do is gone", systemImage: "checklist",
                                   description: Text("It was deleted, or it is not on this phone yet."))
                .navigationTitle("To-do")
                .navigationBarTitleDisplayMode(.inline)
        }
    }

    @ViewBuilder private func content(_ t: TodoTask, _ d: Derive) -> some View {
        // CH-109: moved away, or on its way: read-only here from then on
        let gone = t.moved != nil || model.movingTodos[t.id] != nil
        let outside = model.readsOnly(key.group)
        let locked = model.locked(key.group) || model.guestReading || gone || outside
        let lines = d.todoLines(key.group, t.id)
        let about = d.todoDescription(key.group, t)
        let place: String? = PersonalTodos.isPlace(key.group) ? nil : channelName
        ScrollViewReader { proxy in
            List {
                // CH-125 (Xavier, 22 Dec, after Android's screen): ONE scrolling list, no levels: the
                // to-do itself (the tick, the title, its date, its text and files, "Show more"), then
                // what happened and what was said, by time
                TodoItself(t: t, group: key.group, about: about, open: open, mayEdit: !locked, go: go,
                           toggle: { withAnimation(.snappy) { open.toggle() } },
                           due: { hideKeyboard(); dueOpen = true }, edit: { hideKeyboard(); editOpen = true })
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets())
                if gone {
                    TodoMovedBar(t: t, movingTo: model.movingTodos[t.id]) { movedOpen = $0 }
                        .listRowSeparator(.hidden)
                        .listRowInsets(EdgeInsets(top: 10, leading: 16, bottom: 6, trailing: 16))
                }
                if t.movedFrom != nil {
                    Text("Its earlier comments stay where they were.").font(.footnote).foregroundStyle(.secondary)
                        .listRowSeparator(.hidden)
                        .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 0, trailing: 16))
                }
                if t.pending {
                    Label("Not sent yet", systemImage: "clock").font(.footnote).foregroundStyle(.secondary).listRowSeparator(.hidden)
                }
                ForEach(Array(TodoDay.group(lines).enumerated()), id: \.offset) { _, day in
                    Text(day.title).font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity).listRowSeparator(.hidden)
                        .listRowInsets(EdgeInsets(top: 12, leading: 16, bottom: 4, trailing: 16))
                    ForEach(day.lines) { l in
                        TodoLineRow(line: l, group: key.group, task: t.id, locked: locked, movedFrom: l.id == t.id ? t.movedFrom : nil, openVersion: { version = TodoVersionRoute(id: $0) }, openSource: sourceOpener(t)).listRowSeparator(.hidden).id(l.id)
                            .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
                    }
                }
                if !locked, !lines.contains(where: { if case .comment = $0.what { return true }; return false }) {
                    Text("No comments yet. Say something about it below.").font(.subheadline).foregroundStyle(.secondary)
                        .listRowSeparator(.hidden)
                        .listRowInsets(EdgeInsets(top: 10, leading: 16, bottom: 10, trailing: 16))
                }
            }
            .listStyle(.plain)
            .environment(\.defaultMinListRowHeight, 10)
            .scrollDismissesKeyboard(.interactively)
            // it opens at its top (the to-do itself), or at the comment a link names; a new line shows itself
            .task {
                guard let c = key.comment else { return }
                try? await Task.sleep(nanoseconds: 500_000_000)
                withAnimation { proxy.scrollTo(c, anchor: .center) }
            }
            .onChange(of: lines.count) { _, _ in if let last = lines.last { withAnimation { proxy.scrollTo(last.id, anchor: .bottom) } } }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if gone {
                Text("Moved: no new comments here.").font(.footnote).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity).padding(.vertical, 12).background(.bar)
                    .accessibilityIdentifier("todo-moved-foot")
            } else if outside, let g = model.group(key.group) {
                AskToJoinFoot(group: g)
            } else if !locked { commentBar(t) }
        }
        .navigationTitle(model.derive.shownWords(t.title))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                TodoBarTitle(title: TodoBar.title(MarkdownText.plainLinks(t.title, model)), line: TodoHeader.barLine(t, model, in: key.group, place: place),
                             dimmed: t.whoPendingFrom != nil,
                             attached: TodoAttached.of(t.media, lines: lines), id: "todo-header")
            }
            if !locked { ToolbarItem(placement: .topBarTrailing) { moreMenu(t) } }
        }
        .confirmationDialog("Delete this to-do?", isPresented: $askDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                model.deleteTodo(t, in: key.group)
                dismiss()
            }
        } message: { Text("It goes for everyone in \(channelName).") }
        .sheet(isPresented: $picking) {
            TodoAssignSheet(group: key.group, t: t)
        }
        .navigationDestination(item: $fromMessage) { r in ChannelScreen(id: r.id, focus: r.focus, pushed: true) }
        .navigationDestination(isPresented: $dueOpen) { TodoDueScreen(key: key).overRoot() }
        .navigationDestination(isPresented: $editOpen) { TodoEditScreen(key: key).overRoot() }
        .navigationDestination(isPresented: $moveOpen) { TodoMoveScreen(key: key).overRoot() }
        .navigationDestination(item: $movedOpen) { k in TodoScreen(key: k).overRoot() }
        .navigationDestination(item: $version) { v in TodoVersionScreen(key: key, version: v.id).overRoot() }
        .onAppear {
            if model.launch.screen == "todoassign" { DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { picking = true } }
            // screenshots: -todo pulled (after "Show more"; also <name>-open)
            let args = ProcessInfo.processInfo.arguments
            if let i = args.firstIndex(of: "-todo"), i + 1 < args.count, args[i + 1] == "pulled" || args[i + 1].hasSuffix("-open") { open = true }
        }
    }

    /// What a tap on "made this to-do from X's message" does; nil when it came from no message.
    private func sourceOpener(_ t: TodoTask) -> (() -> Void)? {
        guard let src = t.source else { return nil }
        let group = key.group
        return {
            hideKeyboard()
            if let go { go(.thread(src)) } else { fromMessage = ChatRoute(id: group, focus: src) }
        }
    }

    /// ⋯ (CH-116): who it is on and how far, then Edit, the link, delete
    /// (its author and the place's stewards). No "Show details" (CH-125: it is under the text), and
    /// the due date is the line under the title and a row behind "Show more".
    private func moreMenu(_ t: TodoTask) -> some View {
        Menu {
            TodoWhoRows(t: t, me: model.me, working: PersonalTodos.isPlace(key.group) ? nil : t.isWorking(now: Int.now),
                        assign: { to in model.assignTodo(t, in: key.group, to: to) },
                        pick: { hideKeyboard(); picking = true },
                        act: { model.todo(t, in: key.group, $0) })
            Divider()
            // CH-106: who may do it may edit it (⋯ is not there when the place is locked)
            Button { hideKeyboard(); editOpen = true } label: { Label("Edit", systemImage: "pencil") }
            // CH-109: a channel's or a group's to-do can go to another one
            if AppModel.convOf(place: key.group) == nil, !PersonalTodos.isPlace(key.group), !t.pending {
                Button { hideKeyboard(); moveOpen = true } label: { Label("Move to…", systemImage: "arrow.right") }
            }
            // Xavier: "the ... menu top right should also allow me to get the link to the todo"
            Button {
                UIPasteboard.general.string = model.derive.todoURL(key.group, t.id)
                UINotificationFeedbackGenerator().notificationOccurred(.success)
            } label: { Label("Copy link", systemImage: "link") }
            // CH-107: its author, and the place's stewards
            if t.author == model.me || model.derive.mayDeleteTodo(t, in: key.group) {
                Divider()
                Button(role: .destructive) { askDelete = true } label: { Label("Delete the to-do", systemImage: "trash") }
            }
        } label: { Image(systemName: "ellipsis.circle") }
        .menuOrder(.fixed)
        .accessibilityLabel("More")
        .accessibilityIdentifier("todo-more")
    }

    /// The one composer (UI-84), as in a thread: photos, files, audio, @ people, # channels, a draft
    /// per to-do. A comment is a 2103 carrying them as a 9 does (CH-101). No typing: no place for it.
    private func commentBar(_ t: TodoTask) -> some View {
        Composer(group: key.group, placeholder: "Comment", threadMode: true, draftKey: "todo:\(key.group):\(t.id)", typing: false,
                 audio: false, fieldId: "todo-comment") { text, files, _ in
            model.commentTodo(t, in: key.group, text: text, attachments: files)
        }
    }

    private var channelName: String {
        model.derive.label(key.group)
    }
}

/// A done to-do's box: the green tick, "Done", who did it and the day (CH-87).
struct DoneBox: View {
    @EnvironmentObject var model: AppModel
    let step: TodoStep?
    let doneAt: Int?

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "checkmark.circle.fill").font(.title).foregroundStyle(.green).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text("Done").font(.headline)
                Text(line).font(.subheadline).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(16)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("todo-done-box")
    }

    private var line: String {
        let at = step?.at ?? doneAt
        let who = step.map { $0.by == model.me ? "you" : model.name($0.by) }
        return [who.map { "By " + $0 }, at.map { TodoFormat.day($0) }].compactMap { $0 }.joined(separator: " · ")
    }
}

/// The timeline, newest first, each with its date and time (CH-87).
struct TodoTimelineSection: View {
    @EnvironmentObject var model: AppModel
    let steps: [TodoStep]

    var body: some View {
        Text("Timeline").font(.footnote.weight(.semibold)).foregroundStyle(.secondary).textCase(.uppercase)
            .listRowSeparator(.hidden).listRowInsets(EdgeInsets(top: 16, leading: 16, bottom: 4, trailing: 16))
        ForEach(Array(steps.enumerated()), id: \.offset) { _, s in
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: icon(s.kind)).foregroundStyle(s.kind == .done ? Color.green : Color.secondary).frame(width: 20)
                    .accessibilityHidden(true)
                Text(words(s)).font(.subheadline)
                Spacer(minLength: 8)
                Text(TodoFormat.day(s.at) + ", " + TodoFormat.time(s.at)).font(.footnote).foregroundStyle(.secondary).monospacedDigit()
            }
            .accessibilityElement(children: .combine)
            .listRowSeparator(.hidden)
            .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
        }
    }

    private func name(_ pk: String) -> String { pk == model.me ? "you" : model.name(pk) }

    private func words(_ s: TodoStep) -> String {
        switch s.kind {
        case .done: return "Done by " + name(s.by)
        case .reopened: return "Reopened by " + name(s.by)
        case .taken: return "Taken by " + name(s.by)
        case .assigned(let to): return "Assigned to \(name(to)) by \(name(s.by))"
        case .unassigned: return "Unassigned by " + name(s.by)
        case .edited: return "Edited by " + name(s.by)
        case .made: return "Made by " + name(s.by)
        }
    }

    private func icon(_ k: TodoStep.Kind) -> String {
        switch k {
        case .done: return "checkmark.circle.fill"
        case .reopened: return "arrow.uturn.backward.circle"
        case .taken, .assigned: return "person.crop.circle"
        case .unassigned: return "person.crop.circle.badge.minus"
        case .edited: return "pencil"
        case .made: return "plus.circle"
        }
    }
}

extension TodoTask {
    /// Due is hidden once it's done (CH-87).
    var withoutDue: TodoTask { var c = self; c.due = nil; return c }
}

extension TodoEntry {
    var isComment: Bool { if case .comment = what { return true } else { return false } }
}

enum TodoAssign {
    /// "On 2 to-dos here" (open ones in GROUP), nil for none.
    static func onWords(_ d: Derive, _ group: String, _ pk: String) -> String? {
        let n = d.tasks(group).filter { !$0.done && $0.assignee == pk }.count
        return n == 0 ? nil : n == 1 ? "On 1 to-do here" : "On \(n) to-dos here"
    }
}

/// "Due Sat 28 Nov, 9 AM", "Done Sat 28 Nov", the feed's day titles.
enum TodoFormat {
    private static let dayFmt: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_GB")
        f.setLocalizedDateFormatFromTemplate("EEEdMMM")
        return f
    }()

    static func day(_ at: Int) -> String {
        dayFmt.string(from: Date(timeIntervalSince1970: TimeInterval(at))).replacingOccurrences(of: ",", with: "")
    }

    static func time(_ at: Int) -> String {
        let date = Date(timeIntervalSince1970: TimeInterval(at))
        let min = Calendar.current.component(.minute, from: date)
        return date.formatted(min == 0 ? .dateTime.hour() : .dateTime.hour().minute())
    }

    static func due(_ at: Int) -> String { day(at) + ", " + time(at) }

    /// The spoken date: "Saturday 28 November, 9 AM".
    static func spoken(_ at: Int) -> String {
        Date(timeIntervalSince1970: TimeInterval(at)).formatted(.dateTime.weekday(.wide).day().month(.wide).hour().minute())
    }
}

/// The lines of one day.
struct TodoDay {
    let title: String
    let lines: [TodoEntry]

    static func group(_ lines: [TodoEntry]) -> [TodoDay] {
        var out = [TodoDay]()
        let cal = Calendar.current
        for l in lines {
            let date = Date(timeIntervalSince1970: TimeInterval(l.at))
            let title = cal.isDateInToday(date) ? "Today" : cal.isDateInYesterday(date) ? "Yesterday" : TodoFormat.day(l.at)
            if let last = out.last, last.title == title { out[out.count - 1] = TodoDay(title: title, lines: last.lines + [l]) }
            else { out.append(TodoDay(title: title, lines: [l])) }
        }
        return out
    }
}

/// The top bar of an open to-do (CH-116, Xavier 21 Dec): "To-do: <the beginning of the title>" and,
/// on a line of its own, who it is on and how far; left aligned like everything under it. No
/// menu behind it: what can be done is in ⋯ (`TodoWhoRows`). Never the tick (it is on the full
/// title under the bar, `TodoTitleBlock`), so every to-do's bar looks the same.
struct TodoHeader: View {
    @EnvironmentObject var model: AppModel
    let t: TodoTask

    var body: some View {
        TodoBarTitle(title: TodoBar.title(MarkdownText.plainLinks(t.title, model)), line: TodoBarLine(who: ""), dimmed: false, attached: TodoAttached.of(t.media), id: "todo-header")
    }

    /// Who it is on and how far (board todo-column/phone-todo, 21 Dec; Android's `TodoWho`):
    /// "Ben Okafor · Working on it", "You · Up next", "Nobody yet", "Ben Okafor · Done".
    /// The top bar's words (CH-125, the same as Android's `TodoWho.whoLine`): lower case in the
    /// middle of the line: "You · up next", "Ben Okafor · working on it", "Lena · done", "Nobody yet".
    /// CH-130 (Xavier, 22 Dec): who · due · where ("You · due Fri 25 Dec · in #garden"); how far it
    /// is shows in the tick and the buttons, not here. Everybody's: its count after the name, which
    /// stays once I did mine (the tick says that). A done one: "Lena · done · in #garden", no due.
    @MainActor static func barLine(_ t: TodoTask, _ model: AppModel, in group: String, place: String?) -> TodoBarLine {
        let due = t.done ? nil : t.due.map { TodoFormat.day($0) }
        if t.everybody { return TodoBarLine.everybody(model.derive.everybodyWords(t, in: group), due: t.due.map { TodoFormat.day($0) }, place: place) }
        guard let a = t.assignee else { return TodoBarLine(who: t.done ? "Done" : "Nobody yet", due: due, place: place) }
        let who = a == model.me ? "You" : model.name(a)
        return TodoBarLine(who: t.done ? who + " · done" : who, due: due, place: place)
    }

    @MainActor static func whoLine(_ t: TodoTask, _ model: AppModel, in group: String) -> String {
        if t.everybody { return model.derive.everybodyWords(t, in: group) }
        guard let a = t.assignee else { return t.done ? "Done" : "Nobody yet" }
        let who = a == model.me ? "You" : model.name(a)
        return who + " · " + (t.done ? "Done" : t.isWorking(now: Int.now) ? "Working on it" : "Up next")
    }
}

/// An open to-do's top bar (CH-125, Xavier 22 Dec: "Like for Android the assigned to and place
/// should be in subtext of the top bar"): "To-do: <the beginning of the title>" over who · how far ·
/// where and what is attached (a picture icon and a count, a document icon and "1 PDF"). No face
/// and no tick: the tick under the bar is the only disc. SUB is dimmed while a change of who is on
/// its way (CH-115).
struct TodoBarTitle: View {
    let title: AttributedString
    /// who · due · where (CH-130). What gives way, in this order: what is attached, Everybody's
    /// count (as a whole), then the name is cut; due and the place stay readable.
    let line: TodoBarLine
    var dimmed = false
    var attached: TodoAttached = TodoAttached.of([])
    let id: String

    /// A conversation's to-do: its own words, cut at the end.
    init(title: AttributedString, sub: String, dimmed: Bool = false, attached: TodoAttached = TodoAttached.of([]), id: String) {
        self.init(title: title, line: TodoBarLine(who: sub), dimmed: dimmed, attached: attached, id: id)
    }
    init(title: AttributedString, line: TodoBarLine, dimmed: Bool = false, attached: TodoAttached = TodoAttached.of([]), id: String) {
        self.title = title; self.line = line; self.dimmed = dimmed; self.attached = attached; self.id = id
    }

    @ViewBuilder private func row(counts: Bool, count: Bool = true) -> some View {
        let tail = line.tail(count: count)
        HStack(spacing: 8) {
            HStack(spacing: 0) {
                if !line.who.isEmpty {
                    Text(line.who).lineLimit(1).truncationMode(.tail)
                        .accessibilityIdentifier("todo-who-line")
                }
                if !tail.isEmpty {
                    Text(line.who.isEmpty ? String(tail.dropFirst(3)) : tail).lineLimit(1).fixedSize().layoutPriority(1)
                        .accessibilityIdentifier("todo-place")
                }
            }
            .opacity(dimmed ? TodoBar.dim : 1)
            if counts, attached.pictures > 0 {
                HStack(spacing: 3) { Image(systemName: "photo"); Text("\(attached.pictures)") }
                    .fixedSize()
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(attached.pictures == 1 ? "1 picture" : "\(attached.pictures) pictures")
            }
            if counts, let files = attached.fileText {
                HStack(spacing: 3) { Image(systemName: "doc"); Text(files) }
                    .fixedSize()
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(files + " attached")
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title).font(.headline).foregroundStyle(.primary).lineLimit(1).truncationMode(.tail)
            if !line.who.isEmpty || line.rest != nil || !attached.none {
                ViewThatFits(in: .horizontal) {
                    row(counts: true).fixedSize()
                    row(counts: false).fixedSize()
                    if line.count != nil { row(counts: false, count: false).fixedSize() }
                    row(counts: false, count: false)
                }
                .font(.caption).foregroundStyle(.secondary)
            }
        }
        .frame(width: TodoBar.width, alignment: .leading)
        .clipped()
        .accessibilityIdentifier(id)
    }
}

/// Who a to-do is on and how far, as rows of its ⋯ menu (CH-116; boards todo-column/todo-who,
/// -todo-who-mine, -todo-who-mine-done): one wording per action, here and nowhere else.
struct TodoWhoRows: View {
    let t: TodoTask
    let me: String
    /// Am I working on it now; nil where a to-do has no such step (my own to-dos).
    var working: Bool? = nil
    /// Me, or nil to put it back to Nobody.
    let assign: (String?) -> Void
    /// The list of everyone.
    let pick: () -> Void
    /// working | idle | done | undone
    let act: (String) -> Void

    var body: some View {
        let mine = t.assignee == me
        if t.done {
            // done (everybody's: done by me): it opens again; mine can also change hands
            Button { act("undone") } label: { Label("Open it again", systemImage: "arrow.uturn.backward.circle") }
        } else {
            if mine, let working {
                Button { act(working ? "idle" : "working") } label: {
                    Label(working ? "Stop working on it" : "Start working on it", systemImage: working ? "pause.circle" : "play.circle")
                }
            }
            if mine || t.everybody {
                Button { act("done") } label: { Label("Mark as done", systemImage: "checkmark.circle") }
            }
        }
        if !t.done || mine || t.everybody {
            if !mine {
                Button { assign(me) } label: { Label("Assign to me", systemImage: "person.crop.circle.badge.checkmark") }
            }
            Button(action: pick) { Label("Give to someone…", systemImage: "person.crop.circle.badge.plus") }
            if t.assignee != nil || t.everybody {
                Button { assign(nil) } label: { Label("Put it back to Nobody", systemImage: "person.crop.circle.badge.minus") }
            }
        }
    }
}

/// An open to-do that is on me (CH-130, Xavier 22 Dec; boards todocol/phone-todo, -start,
/// -everybody): Start, or Pause and Done, as buttons under its text and files. Everybody's: one Done
/// for my part while I have not done mine, no Start or Pause. Someone else's, a done one: nothing.
/// Each locks while it works (BusyButton).
struct TodoMineButtons: View {
    let t: TodoTask
    let me: String
    /// Am I working on it now; nil where a to-do has no such step (my own to-dos): Done only.
    let working: Bool?
    /// working | idle | done
    let act: (String) async -> Void

    var body: some View {
        if !t.done, t.everybody || t.assignee == me {
            HStack(spacing: 10) {
                if !t.everybody, let working {
                    BusyButton { await act(working ? "idle" : "working") } label: {
                        Label(working ? "Pause" : "Start", systemImage: working ? "pause.fill" : "play.fill")
                    }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier(working ? "todo-pause" : "todo-start")
                }
                if t.everybody || working != false {
                    BusyButton { await act("done") } label: { Label("Done", systemImage: "checkmark") }
                        .buttonStyle(.brand)
                        .accessibilityIdentifier("todo-done")
                }
                Spacer(minLength: 0)
            }
            .controlSize(.small)
            .buttonBorderShape(.capsule)
        }
    }
}

/// The room a to-do's top bar leaves between the back button and ⋯: a FIXED width, so a long
/// title is cut with … and can never run under the buttons (a Menu's label takes what it asks).
enum TodoBar {
    @MainActor static var width: CGFloat { max(120, min(UIScreen.main.bounds.width, 440) - 172) }
    /// "To-do: <title>" (CH-116).
    static func title(_ t: AttributedString) -> AttributedString { var a = AttributedString("To-do: "); a.append(t); return a }
    /// How far a line fades while its change is on its way (CH-115).
    static let dim = 0.45
}

/// Under the top bar, always there: the tick and the WHOLE title (Xavier, 20 Dec).
struct TodoTitleBlock: View {
    @EnvironmentObject var model: AppModel
    let t: TodoTask
    let group: String
    /// A line under the title (a conversation's to-do has none since CH-125: who is in the bar).
    var who: String? = nil
    /// "Due Thu 24 Dec, 9 AM · in Townsquare" (the lead, 21 Dec): one line under who; nil: none.
    var info: String? = nil
    static func info(due: Int?, place: String?) -> String? {
        let parts = [due.map { "Due " + TodoFormat.due($0) }, place.map { "in " + $0 }].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
    var body: some View {
        HStack(alignment: .top, spacing: 4) {
            TodoTick(t: t, group: group)
            VStack(alignment: .leading, spacing: 2) {
                Text(MarkdownText.plainLinks(t.title, model)).font(.body.weight(.semibold)).strikethrough(t.done)
                    .foregroundStyle(t.done ? .secondary : .primary)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                    .accessibilityIdentifier("todo-full-title")
                // CH-115: dimmed until the change of who has reached the belfry
                if let who {
                    Text(who).font(.subheadline).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
                        .opacity(t.whoPendingFrom == nil ? 1 : TodoBar.dim)
                }
                if let info {
                    Text(info).font(.subheadline).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
                        .accessibilityIdentifier("todo-info-line")
                }
            }
            .padding(.vertical, 9)
            Spacer(minLength: 0)
        }
        .padding(.leading, 6).padding(.trailing, 16)
        .background(Color(uiColor: .systemBackground))
        .overlay(alignment: .bottom) { Divider() }
    }
}

/// The to-do at the top of its one list (CH-125; Android TodoItself): the tick, level with the
/// title's first line, and the whole title; under the title its date ("Due …", a tap changes it;
/// "Done <day>" once done); its text (a long one folded to about four lines) and its pictures and
/// files; then "Show more", always there, which opens in place: the rest of the text, the message
/// it came from, "Edit the to-do" and the due date as two rows, and "Show less".
struct TodoItself: View {
    @EnvironmentObject var model: AppModel
    let t: TodoTask
    let group: String
    let about: String?
    let open: Bool
    let mayEdit: Bool
    var go: ((LogGo) -> Void)?
    let toggle: () -> Void
    let due: () -> Void
    let edit: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 4) {
                TodoTick(t: t, group: group).disabled(!mayEdit)
                VStack(alignment: .leading, spacing: 2) {
                    Text(MarkdownText.plainLinks(t.title, model)).font(.body.weight(.semibold)).strikethrough(t.done)
                        .foregroundStyle(t.done ? .secondary : .primary)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                        .accessibilityIdentifier("todo-full-title")
                    dateLine
                }
                .padding(.vertical, 9)
                Spacer(minLength: 0)
            }
            .padding(.leading, 6).padding(.trailing, 16)
            if let about {
                SwiftUI.Group {
                    if !open && TodoDue.isLong(about) {
                        MarkdownText(text: TodoDue.folded(about))
                    } else {
                        MarkdownText(text: about)
                    }
                }
                .padding(.horizontal, 16).padding(.top, 2)
                .accessibilityIdentifier("todo-description")
            }
            if !t.media.isEmpty {
                // CH-111: the to-do's own pictures and files, shown folded or not
                MediaBlock(media: t.media).padding(.horizontal, 16).padding(.top, 8)
                    .accessibilityIdentifier("todo-files")
            }
            if mayEdit {
                // CH-130: mine: Start, or Pause and Done, as buttons (not only in ⋯)
                TodoMineButtons(t: t, me: model.me, working: PersonalTodos.isPlace(group) ? nil : t.isWorking(now: Int.now)) { model.todo(t, in: group, $0) }
                    .padding(.horizontal, 16).padding(.top, 10)
            }
            if open { more }
            if mayEdit || t.source != nil || about.map(TodoDue.isLong) == true {
                Button(open ? "Show less" : "Show more", action: toggle)
                    .font(.subheadline.weight(.semibold)).buttonStyle(.borderless)
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    .accessibilityIdentifier("todo-show-more")
            } else {
                Spacer().frame(height: 10)
            }
            Divider()
        }
    }

    @ViewBuilder private var dateLine: some View {
        if t.done {
            Text(t.doneAt.map { "Done " + TodoFormat.day($0) } ?? "Done").font(.subheadline).foregroundStyle(.secondary)
                .accessibilityIdentifier("todo-done-day")
        }
        // CH-130: an open one's due date is in the bar ("who · due · where"); it changes behind "Show more"
    }

    /// Behind "Show more": where it came from, then Edit and the due date as two rows.
    @ViewBuilder private var more: some View {
        if let src = t.source {
            let who = model.derive.message(group, src).map { $0.ev.pubkey == model.me ? "your" : model.name($0.ev.pubkey) + "'s" }
            let title = who.map { "From \($0) message" } ?? "From a message"
            SwiftUI.Group {
                if let go {
                    Button { go(.thread(src)) } label: { sourceLabel(title) }.buttonStyle(.plain)
                } else {
                    NavigationLink(value: ChatRoute(id: group, focus: src)) { sourceLabel(title) }
                }
            }
            .padding(.horizontal, 16).padding(.top, 10)
            .accessibilityIdentifier("todo-thread")
        }
        if mayEdit {
            VStack(spacing: 0) {
                Button(action: edit) { row("Edit the to-do", "pencil") }.buttonStyle(.plain)
                    .accessibilityIdentifier("todo-edit")
                if !t.done {
                    Divider().padding(.leading, 48)
                    Button(action: due) { row(t.due == nil ? "Set a due date" : "Change the due date", "calendar") }.buttonStyle(.plain)
                        .accessibilityIdentifier("todo-due-row")
                }
                // a channel's to-do (a conversation's has its own screen and files)
                if AppModel.convOf(place: group) == nil, !PersonalTodos.isPlace(group) {
                    Divider().padding(.leading, 48)
                    TodoAddFiles(t: t, group: group) { adding in
                        // the board's "Adding…" while it is prepared, uploaded and sent
                        HStack(spacing: 12) {
                            if adding { ProgressView().frame(width: 24) } else { Image(systemName: "plus").foregroundStyle(.secondary).frame(width: 24) }
                            Text(adding ? "Adding…" : "Add a picture or a file").foregroundStyle(adding ? .secondary : .primary)
                            Spacer(minLength: 0)
                            if !adding { Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary) }
                        }
                        .padding(.horizontal, 12).frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                }
            }
            .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .padding(.horizontal, 16).padding(.top, 12)
        }
    }

    private func row(_ title: String, _ icon: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon).foregroundStyle(.secondary).frame(width: 24)
            Text(title).foregroundStyle(.primary)
            Spacer(minLength: 0)
            Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 12).frame(minHeight: 44)
        .contentShape(Rectangle())
    }

    private func sourceLabel(_ title: String) -> some View {
        HStack(spacing: 6) {
            Text(title)
            Image(systemName: "chevron.right").font(.caption2.weight(.semibold))
        }
        .font(.subheadline).foregroundStyle(.secondary)
        .contentShape(Rectangle())
    }
}

/// A comment (face, name, time, text, reactions) or a quiet line (icon, bold name, what happened, time).
/// Held, a comment opens the message menu's short form (Xavier, 2026-11-30: "I should be able to long
/// press on any message even comments on a todo to react or to get the link to it").
struct TodoLineRow: View {
    @EnvironmentObject var model: AppModel
    let line: TodoEntry
    let group: String
    var task: String = ""
    var locked = false
    /// CH-109: the to-do's first line in the place it was moved to ("moved this here from …").
    var movedFrom: TodoMovedFrom? = nil
    /// A line of an edit opens that version (CH-106); nil: it is a plain line.
    var openVersion: ((String) -> Void)? = nil
    /// "made this to-do from X's message" opens that message (CH-125, as Android); nil: a plain line.
    var openSource: (() -> Void)? = nil
    @State private var moreEmoji = false

    private var madeFromMessage: Bool {
        if case .made(let from) = line.what { return from != nil }
        return false
    }

    var body: some View {
        if case .comment(let text) = line.what {
            let m = model.derive.todoComment(line.id)
            let reactions = model.derive.reactions(group)[line.id] ?? []
            commentBody(text, reactions: reactions, m: m)
                .padding(.horizontal, 8).padding(.vertical, 4)
                .background(Color(.systemBackground))
                .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: 14, style: .continuous))
                .contextMenu { if let m { commentMenu(m, text: text) } }
                .padding(.horizontal, -8).padding(.vertical, -4)
                .sheet(isPresented: $moreEmoji) {
                    EmojiPicker { e in
                        if let m { model.toggleReaction(e, on: m, in: group) }
                        moreEmoji = false
                    }
                }
        } else if isVersion, let openVersion {
            Button { openVersion(line.id) } label: {
                HStack(spacing: 6) {
                    quietLine
                    Image(systemName: "chevron.right").font(.caption2.weight(.semibold)).foregroundStyle(.tertiary)
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("Shows the to-do as it was then")
            .accessibilityIdentifier("todo-version-line")
        } else if madeFromMessage, let openSource {
            Button { openSource() } label: {
                HStack(spacing: 6) {
                    quietLine
                    Image(systemName: "chevron.right").font(.caption2.weight(.semibold)).foregroundStyle(.tertiary)
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("Opens the message")
            .accessibilityIdentifier("todo-source-line")
        } else {
            quietLine
        }
    }

    private var isVersion: Bool {
        switch line.what {
        case .due, .edited: return true
        default: return false
        }
    }

    @ViewBuilder private func commentMenu(_ m: Message, text: String) -> some View {
        let pending = model.pending(m.id) != nil
        if !pending && !locked && !model.derive.amGuest {
            ControlGroup {
                ForEach(EmojiUsage.top(4), id: \.self) { e in
                    Button { DispatchQueue.main.asyncAfter(deadline: .now() + MessageMenu.closeDelay) { model.toggleReaction(e, on: m, in: group) } } label: { Text(e) }
                        .accessibilityLabel("React with \(e)")
                }
                Button { moreEmoji = true } label: { Label("More reactions", systemImage: "face.smiling") }
            }
            .controlGroupStyle(.compactMenu)
        }
        Section {
            if !text.isEmpty {
                Button {
                    UIPasteboard.general.string = model.derive.plainRefs(text, npub: "@…", links: false)
                    UINotificationFeedbackGenerator().notificationOccurred(.success)
                } label: { Label("Copy text", systemImage: "doc.on.doc") }
            }
            Button {
                UIPasteboard.general.string = m.id.hasPrefix("local-") ? model.derive.todoURL(group, task) : model.derive.commentURL(group, task, m.id)
                UINotificationFeedbackGenerator().notificationOccurred(.success)
            } label: { Label("Copy link", systemImage: "link") }
        }
    }

    private func commentBody(_ text: String, reactions: [Reaction], m: Message?) -> some View {
            HStack(alignment: .top, spacing: 10) {
                Avatar(pubkey: line.author, size: 32).faceOpens(line.author)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(who(line.author)).font(.subheadline.weight(.semibold))
                        Text(TodoFormat.time(line.at)).font(.caption).foregroundStyle(.secondary)
                    }
                    // only attachments: "added a picture", then the picture itself (canvas v180)
                    if text.isEmpty, let added = TodoEntry.addedLine(line.media) {
                        Text(added).font(.footnote).foregroundStyle(.secondary)
                    } else {
                        // names for nostr:npub, # channels, references: a message's own text view
                        MessageText(text: text)
                    }
                    MediaBlock(media: line.media)
                    if !reactions.isEmpty {
                        ReactionBar(reactions: reactions) { e in
                            if locked { return }
                            if let m { model.toggleReaction(e, on: m, in: group) }
                        }
                        .padding(.top, 2)
                    }
                }
                Spacer(minLength: 0)
            }
            .accessibilityElement(children: .contain)
    }

    private var quietLine: some View {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: icon).font(.footnote).foregroundStyle(tint).frame(width: 20)
                (Text(who(line.author)).fontWeight(.semibold) + Text(" " + words) + Text("  " + TodoFormat.time(line.at)).foregroundColor(.secondary))
                    .font(.footnote)
            }
            .foregroundStyle(.secondary)
            .accessibilityElement(children: .combine)
    }

    private func who(_ pk: String) -> String { pk == model.me ? "You" : model.name(pk) }

    private var icon: String {
        switch line.what {
        case .made: return "checklist"
        case .claimed, .assigned: return "person"
        case .unassigned, .letGo, .notEverybody: return "person.crop.circle.badge.minus"
        case .everybody: return "person.3"
        case .done: return "checkmark.circle.fill"
        case .reopened: return "arrow.uturn.backward.circle"
        case .started: return "play.circle"
        case .stopped: return "pause.circle"
        case .due: return "calendar"
        case .edited: return "pencil"
        case .comment: return "bubble.left"
        }
    }

    private var tint: Color { if case .done = line.what { return .green }; return .secondary }

    private var words: String {
        switch line.what {
        case .made where movedFrom != nil: return movedFrom.map { TodoMoveWords.here($0, author: line.author, model) } ?? ""
        case .made(let from): return from.map { "made this to-do from " + ($0 == model.me ? "your" : model.name($0) + "'s") + " message" } ?? "made this to-do"
        case .claimed: return "took it"
        case .assigned(let to): return "assigned it to " + (to == model.me ? "you" : model.name(to))
        case .unassigned(let p): return "took it off " + (p == model.me ? "you" : model.name(p))
        case .letGo: return "let it go"
        case .everybody: return "gave it to everybody"
        case .notEverybody: return "took it off everybody"
        case .done: return "marked it done"
        case .reopened: return "reopened it"
        case .started: return "started it"
        case .stopped: return "stopped working on it"
        case .due(let at): return at.map { "set the due date to " + TodoFormat.due($0) } ?? "removed the due date"
        case .edited(let c): return c.words { TodoFormat.due($0) }
        case .comment: return ""
        }
    }
}

/// The title and the description (anyone who may do it, CH-106): Markdown, up to 2000 characters; empty removes it.
struct TodoEditScreen: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let key: TodoKey
    @State private var title = ""
    @State private var text = ""
    @State private var loaded = false
    @FocusState private var focused: Bool

    var body: some View {
        let t = model.derive.tasksWithMoved(key.group).first { $0.id == key.task }
        let over = text.jsTrim().utf16.count - TodoDue.descriptionLimit
        let titleOver = title.jsTrim().utf16.count - 300
        Form {
            Section {
                TextField("Title", text: $title, axis: .vertical)
                    .font(.body).lineLimit(1...4)
                    .accessibilityIdentifier("todo-edit-title")
            } header: { Text("Title") } footer: {
                if titleOver > 0 { Text("\(titleOver) character\(titleOver == 1 ? "" : "s") too long.").foregroundStyle(Color.red) }
            }
            Section {
                TextField("What needs doing, where, with what", text: $text, axis: .vertical)
                    .font(.body).lineLimit(6...20)
                    .focused($focused)
                    .accessibilityIdentifier("todo-edit-field")
            } header: { Text("Description") } footer: {
                Text(over > 0 ? "\(over) character\(over == 1 ? "" : "s") too long." : "Markdown works: **bold**, lists, links.")
                    .foregroundStyle(over > 0 ? Color.red : Color.secondary)
            }
            Section {
                BusyButton {
                    if let t { model.editTodo(t, in: key.group, title: title, description: text) }
                    dismiss()
                } label: { Text("Save").frame(maxWidth: .infinity) }
                .buttonStyle(.brand)
                .disabled(over > 0 || titleOver > 0 || title.jsTrim().isEmpty || t == nil)
                .listRowBackground(Color.clear)
                .accessibilityIdentifier("todo-edit-save")
            }
        }
        .navigationTitle(t?.title ?? "To-do")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            guard !loaded else { return }
            loaded = true
            title = t?.title ?? ""
            text = t?.about ?? ""
            focusSoon(model) { focused = true }
        }
    }
}

struct TodoVersionRoute: Hashable { let id: String }

/// The to-do as one of its versions said it (CH-106): a tap on an edit's line in the feed.
struct TodoVersionScreen: View {
    @EnvironmentObject var model: AppModel
    let key: TodoKey
    let version: String

    var body: some View {
        let versions = model.derive.todoVersions(key.task)
        let v = versions.first { $0.id == version }
        List {
            if let v {
                Section {
                    Text(model.derive.shownWords(v.title)).font(.headline).accessibilityIdentifier("todo-version-title")
                    Label(v.due.map { "Due " + TodoFormat.due($0) } ?? "No due date", systemImage: "calendar")
                        .font(.subheadline).foregroundStyle(v.due == nil ? .secondary : .primary)
                    if let about = v.about { MarkdownText(text: about) } else { Text("No description").font(.subheadline).foregroundStyle(.secondary) }
                    if !v.media.isEmpty { MediaBlock(media: v.media) }
                } header: {
                    Text(byLine(v, first: versions.first?.id == v.id))
                } footer: {
                    Text(versions.last?.id == v.id ? "This is the to-do as it stands." : "It was changed again after this.")
                }
            } else {
                Text("This version is not on this phone.").foregroundStyle(.secondary)
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Version")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func byLine(_ v: TodoVersion, first: Bool) -> String {
        let who = v.by == model.me ? "you" : model.name(v.by)
        return (first ? "As made by " : "As changed by ") + who + " · " + TodoFormat.day(v.at) + " " + TodoFormat.time(v.at)
    }
}

/// The due date (its author): a date and time, Save, Remove.
struct TodoDueScreen: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let key: TodoKey
    @State private var date = Date()
    @State private var loaded = false

    var body: some View {
        let t = model.derive.tasksWithMoved(key.group).first { $0.id == key.task }
        Form {
            Section {
                DatePicker("Due", selection: $date, displayedComponents: [.date, .hourAndMinute])
                    .datePickerStyle(.graphical)
                    .accessibilityIdentifier("todo-due-picker")
            }
            Section {
                BusyButton {
                    if let t { model.setTodoDue(t, in: key.group, due: Int(date.timeIntervalSince1970)) }
                    dismiss()
                } label: { Text("Save").frame(maxWidth: .infinity) }
                .buttonStyle(.brand)
                .listRowBackground(Color.clear)
                .accessibilityIdentifier("todo-due-save")
                if t?.due != nil {
                    BusyButton(role: .destructive) {
                        if let t { model.setTodoDue(t, in: key.group, due: nil) }
                        dismiss()
                    } label: { Text("Remove the due date").frame(maxWidth: .infinity) }
                    .accessibilityIdentifier("todo-due-remove")
                }
            }
        }
        .navigationTitle("Due date")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            guard !loaded else { return }
            loaded = true
            if let at = t?.due { date = Date(timeIntervalSince1970: TimeInterval(at)) }
            else {
                // tomorrow at 9
                let cal = Calendar.current
                let tomorrow = cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: Date())) ?? Date()
                date = cal.date(bySettingHour: 9, minute: 0, second: 0, of: tomorrow) ?? tomorrow
            }
        }
    }
}


/// "Add a picture or a file" on the open to-do (boards todo-column/todo-no-files, todo-add-file):
/// the system's menu with Take a picture first (where there is a camera), Photos, File. What is
/// picked goes on the to-do as a new version through the outbox (`addTodoFiles`).
struct TodoAddFiles<Row: View>: View {
    @EnvironmentObject var model: AppModel
    let t: TodoTask
    let group: String
    /// The row; true while something picked here is on its way (being prepared, or its new
    /// version still in the outbox with its files).
    @ViewBuilder var label: (Bool) -> Row
    @State private var preparing = false
    @State private var camera = false
    @State private var photoPicker = false
    @State private var filePicker = false
    @State private var photos: [PhotosPickerItem] = []

    private var sending: Bool {
        model.engine?.outboxItems().contains { o in
            o.kind == Derive.editKind && !o.attachments.isEmpty && o.status == .queued && o.tags.contains { $0.count > 1 && $0[0] == "e" && $0[1] == t.id }
        } ?? false
    }

    var body: some View {
        let _ = model.version
        let adding = preparing || sending
        Menu {
            if UIImagePickerController.isSourceTypeAvailable(.camera) {
                Button { hideKeyboard(); camera = true } label: { Label("Take a picture", systemImage: "camera") }
            }
            Button { hideKeyboard(); photoPicker = true } label: { Label("Photos", systemImage: "photo.on.rectangle") }
            Button { hideKeyboard(); filePicker = true } label: { Label("File", systemImage: "doc") }
        } label: { label(adding) }
        .menuOrder(.fixed)
        .buttonStyle(.plain)
        .disabled(adding)
        .accessibilityIdentifier("todo-add-file")
        .photosPicker(isPresented: $photoPicker, selection: $photos, maxSelectionCount: 6, matching: .images)
        .onChange(of: photos) { _, items in load(items) }
        .fileImporter(isPresented: $filePicker, allowedContentTypes: [.item]) { r in loadFile(r) }
        .fullScreenCover(isPresented: $camera) {
            CameraPicker { img in
                camera = false
                if let img { add([img]) }
            }
            .ignoresSafeArea()
        }
    }

    private func load(_ items: [PhotosPickerItem]) {
        guard !items.isEmpty else { return }
        photos = []
        preparing = true
        Task {
            var images = [UIImage]()
            for item in items {
                if let data = try? await item.loadTransferable(type: Data.self), let img = UIImage(data: data) { images.append(img) }
            }
            add(images)
        }
    }

    /// Pictures as JPEG (as a message's are), encoded off the main thread, then one new version.
    private func add(_ images: [UIImage]) {
        guard !images.isEmpty else { preparing = false; return }
        preparing = true
        Task {
            var files = [Attachment]()
            for (i, img) in images.enumerated() {
                let encoded: (Data, Int, Int)? = await Task.detached(priority: .userInitiated) {
                    guard let jpeg = img.jpegData(compressionQuality: 0.85) else { return nil }
                    return (jpeg, Int(img.size.width * img.scale), Int(img.size.height * img.scale))
                }.value
                guard let (jpeg, w, h) = encoded else { continue }
                if let a = model.saveAttachment(jpeg, name: "photo-\(Int.now)-\(i).jpg", mime: "image/jpeg", width: w, height: h) { files.append(a) }
            }
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            model.addTodoFiles(t, in: group, files: files)
            preparing = false
        }
    }

    private func loadFile(_ r: Result<URL, Error>) {
        guard case .success(let url) = r else { return }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url) else { return }
        let mime = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
        if let a = model.saveAttachment(data, name: url.lastPathComponent, mime: mime, width: nil, height: nil) {
            model.addTodoFiles(t, in: group, files: [a])
        }
    }
}

/// The system camera, for one picture.
struct CameraPicker: UIViewControllerRepresentable {
    let done: (UIImage?) -> Void
    func makeCoordinator() -> Coordinator { Coordinator(done) }
    func makeUIViewController(context: Context) -> UIImagePickerController {
        let p = UIImagePickerController()
        p.sourceType = .camera
        p.delegate = context.coordinator
        return p
    }
    func updateUIViewController(_ controller: UIImagePickerController, context: Context) {}
    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let done: (UIImage?) -> Void
        init(_ done: @escaping (UIImage?) -> Void) { self.done = done }
        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            done(info[.originalImage] as? UIImage)
        }
        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { done(nil) }
    }
}
