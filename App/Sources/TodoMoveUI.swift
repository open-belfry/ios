import SwiftUI
import BelfryCore

// CH-109: moving a to-do to another place ("Move to…" in a to-do's ⋯; the web's TodoMove.tsx and
// todomove.ts, vectors/todo-move.json). This build: from a channel or group to another channel
// or group I write in. (From and to a conversation or Just me: not yet on iPhone.)

extension AppModel {
    /// Where a channel's to-do can go: the channels, then the groups, I write in (not archived,
    /// not an event's, not locked), by name.
    func movePlaces(from: String) -> (channels: [BelfryCore.Group], groups: [BelfryCore.Group]) {
        guard !derive.amGuest else { return ([], []) }
        let mine = groups.filter {
            $0.id != from && $0.members.contains(me) && !$0.archived && !$0.isEvent
                && !$0.id.hasPrefix("pod-apply-") && !$0.id.hasPrefix("pod-hosts-") && !locked($0.id)
        }.sorted { $0.label.lowercased() < $1.label.lowercased() }
        return (mine.filter { !$0.isPod && !$0.closed }, mine.filter { $0.isPod || $0.closed })
    }

    /// A channel or group as the other place may name it: only when everyone may know it exists.
    func movePlace(_ id: String) -> TodoMove.Place {
        .group(id: id, open: derive.group(id).map { !$0.isPrivate && !$0.closed } ?? false)
    }

    /// Leaving an encrypted group for a place with other readers asks first.
    func moveAsks(from: String) -> Bool { derive.group(from)?.isPrivate == true }

    /// Moves T from the channel or group FROM to TO: the new place's 2100, its state, then the old
    /// place's "moved", each through the outbox and in that order.
    @discardableResult func moveTodo(_ t: TodoTask, from: String, to: String) -> Bool {
        guard let engine, from != to, t.moved == nil, movingTodos[t.id] == nil, !t.pending, let g = derive.group(to) else { return false }
        let files = derive.todoCurrentTags(t.id).filter { $0.first == "imeta" }
        let p = TodoMove.parts(id: t.id, title: t.title, due: t.due, description: t.about, files: files, assignee: t.assignee,
                               done: !t.everybody && t.done, everybody: t.everybody, movedFrom: t.movedFrom,
                               from: movePlace(from), to: movePlace(to)) { g.members.contains($0) }
        let new = engine.enqueue(Actions.movedIn(p, to: to))
        guard !new.isEmpty else { return false }
        for s in p.state { engine.enqueue(Actions.carried(s, to: to, task: new)) }
        engine.enqueue(Actions.movedAway(p, from: from, new: new))
        movingTodos[t.id] = to
        objectWillChange.send()
        return true
    }
}

/// "Move to": where it is now, then the channels and the groups, searchable. A tap moves it.
struct TodoMoveScreen: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let key: TodoKey
    @State private var q = ""
    @State private var ask: String?

    var body: some View {
        let _ = model.version
        let p = model.movePlaces(from: key.group)
        let s = q.jsTrim()
        let channels = p.channels.filter { s.isEmpty || $0.label.localizedCaseInsensitiveContains(s) }
        let groups = p.groups.filter { s.isEmpty || $0.label.localizedCaseInsensitiveContains(s) }
        List {
            if s.isEmpty, let now = model.derive.group(key.group) {
                Section("Now in") { row(now, now.isPod || now.closed ? "Group" : "Channel", current: true) }
            }
            if !channels.isEmpty {
                Section("Channels") { ForEach(channels, id: \.id) { row($0, "Channel") } }
            }
            if !groups.isEmpty {
                Section("Groups") { ForEach(groups, id: \.id) { row($0, "Group") } }
            }
            if channels.isEmpty && groups.isEmpty {
                Text(s.isEmpty ? "There is no other channel or group you can write in." : "Nothing matches “\(s)”.")
                    .foregroundStyle(.secondary)
            }
            Section {} footer: {
                Text("It stays the same to-do: who is on it, its files and due date come along. Its comments stay here; new ones go to the new place.")
            }
        }
        .searchable(text: $q, prompt: "Search channels and groups")
        .navigationTitle("Move to")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("Move to \(ask.map { model.derive.label($0) } ?? "")?",
                            isPresented: Binding(get: { ask != nil }, set: { if !$0 { ask = nil } }), titleVisibility: .visible) {
            Button("Move") { if let to = ask { move(to) } }
        } message: {
            Text("This to-do will leave this encrypted group. People in \(ask.map { model.derive.label($0) } ?? "the new place") will be able to read it.")
        }
    }

    private func row(_ g: BelfryCore.Group, _ kind: String, current: Bool = false) -> some View {
        Button {
            if model.moveAsks(from: key.group) { ask = g.id } else { move(g.id) }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: kind == "Channel" ? "number" : "person.2").foregroundStyle(.secondary).frame(width: 28)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(g.label).foregroundStyle(.primary)
                    Text("\(kind) · \(g.members.count) \(g.members.count == 1 ? "person" : "people")").font(.footnote).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                if current { Image(systemName: "checkmark").font(.footnote.weight(.semibold)).foregroundStyle(.secondary) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(current)
        .accessibilityIdentifier(current ? "move-now" : "move-to")
    }

    private func move(_ to: String) {
        guard let t = model.derive.tasksWithMoved(key.group).first(where: { $0.id == key.task }) else { return }
        if model.moveTodo(t, from: key.group, to: to) {
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            dismiss()
        }
    }
}

/// The old place's bar under the to-do: "Moved to #garden by Lina · Fri 25 Dec, 11:02 AM" with
/// Open (when the new place is named and I am in it), "Moved by Lina" when it is not everyone's
/// to know, or "Moving to #garden…" while it is on its way.
struct TodoMovedBar: View {
    @EnvironmentObject var model: AppModel
    let t: TodoTask
    let movingTo: String?
    let open: (TodoKey) -> Void

    var body: some View {
        if let m = t.moved {
            let gid = m.place.hasPrefix("h:") ? String(m.place.dropFirst(2)) : ""
            let g = gid.isEmpty ? nil : model.derive.group(gid)
            let by = m.by == model.me ? "you" : model.firstName(m.by)
            HStack(spacing: 10) {
                Image(systemName: "arrow.right").foregroundStyle(.secondary).accessibilityHidden(true)
                Text((g.map { "Moved to \($0.label)" } ?? "Moved") + " by \(by) · " + TodoFormat.due(m.at))
                    .font(.subheadline).foregroundStyle(.secondary)
                    .accessibilityIdentifier("todo-moved")
                Spacer(minLength: 0)
                if let g, g.members.contains(model.me), !m.id.isEmpty {
                    Button("Open") { open(TodoKey(group: gid, task: m.id)) }
                        .font(.subheadline.weight(.semibold)).buttonStyle(.borderless)
                        .accessibilityIdentifier("todo-moved-open")
                }
            }
        } else if let movingTo {
            HStack(spacing: 10) {
                ProgressView().controlSize(.small)
                Text("Moving to \(model.derive.label(movingTo))…").font(.subheadline).foregroundStyle(.secondary)
                Spacer(minLength: 0)
            }
            .accessibilityIdentifier("todo-moving")
        }
    }
}

enum TodoMoveWords {
    /// The new place's first line: "moved this here from #garden" / "a private conversation" /
    /// "your own to-dos" (the web's MovedHere).
    @MainActor static func here(_ from: TodoMovedFrom, author: String, _ model: AppModel) -> String {
        if from.place.isEmpty { return "moved this here from " + (author == model.me ? "your own to-dos" : "their own to-dos") }
        let g = from.place.hasPrefix("h:") ? model.derive.group(String(from.place.dropFirst(2))) : nil
        return "moved this here from " + (g?.label ?? "a private conversation")
    }
}
