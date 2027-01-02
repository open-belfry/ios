import BelfryCore
import SwiftUI

// CH-85 / CH-86 (Channels canvas v30: channels/activity-folded, activity-expanded, activity-react,
// activity-react-hold, activity-react-folded): a run of four or more similar lines is one line with
// a caret at its start (› folded, ⌄ open; the line toggles too; no other control); an opened run
// shows its rows in place and folds again when the channel is left. Activity lines take reactions
// (kind 7, e = the line's event, k = its kind): chips under the line; a folded run shows its
// lines' chips added up, read-only.

extension AppModel {
    /// A reaction on an activity line: toggled like a message's (CH-86).
    func toggleReaction(_ emoji: String, onActivity a: Activity, in group: String) {
        guard let engine else { return }
        let mine = derive.reactions(group)[a.id]?.first { $0.emoji == emoji }?.mine
        if let mine {
            if engine.pending(mine) != nil { engine.cancel(mine); return }
            engine.enqueue(Actions.unreact(group, reactionId: mine))
        } else {
            EmojiUsage.used(emoji)
            engine.enqueue(Actions.react(group, messageId: a.id, author: a.who, emoji: emoji, kind: ActivityRuns.eventKind(a)))
        }
    }
}

struct ActivityRunView: View {
    @EnvironmentObject var model: AppModel
    let run: ActivityRun
    let group: String
    @Binding var openRuns: Set<String>

    private var isOpen: Bool { openRuns.contains(run.id) }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button { withAnimation(.snappy(duration: 0.2)) { if isOpen { openRuns.remove(run.id) } else { openRuns.insert(run.id) } } } label: {
                HStack(spacing: 8) {
                    Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        .rotationEffect(.degrees(isOpen ? 90 : 0))
                    lead
                    line.font(.footnote).lineLimit(1)
                    Spacer(minLength: 4)
                    Text(Format.time(run.at)).font(.caption).foregroundStyle(.secondary)
                }
                .padding(.horizontal, 12).frame(minHeight: 40)
                .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(spoken)
            .accessibilityHint(isOpen ? "Folds these lines" : "Shows the lines")
            .accessibilityIdentifier("activity-run")
            if !isOpen {
                let sum = summed()
                if !sum.isEmpty { ReadOnlyChips(reactions: sum).padding(.leading, 28) }
            } else {
                ForEach(run.rows) { r in
                    switch r.item {
                    case .action(let a): RunItemRow(a: a, group: group)
                    case .join(let j): JoinLine(join: j)
                    default: EmptyView()
                    }
                }
            }
        }
        .padding(.horizontal).padding(.vertical, 2)
        .onAppear {
            // screenshots: the to-dos' run opened
            if model.launch.screen == "activityopen", case .actions(_, let v) = run.kind, v == Activity.madeTodo { openRuns.insert(run.id) }
        }
    }

    @ViewBuilder private var lead: some View {
        switch run.kind {
        case .joins:
            HStack(spacing: -6) {
                ForEach(Array(run.rows.prefix(3).enumerated()), id: \.offset) { _, r in
                    if case .join(let j) = r.item { Avatar(pubkey: j.pubkey, size: 18).overlay(Circle().stroke(Color(uiColor: .systemBackground), lineWidth: 1.5)) }
                }
            }
        case .actions:
            Image(systemName: run.activities.first?.icon ?? "checklist").font(.footnote).foregroundStyle(.secondary).frame(width: 18)
        }
    }

    private var who: String {
        guard case .actions(let w, _) = run.kind else { return "" }
        return model.firstName(w)
    }

    private var line: Text {
        let w = ActivityRuns.words(run)
        return Text(who).fontWeight(.semibold).foregroundColor(.primary)
            + Text(w.lead).foregroundColor(.secondary)
            + Text(w.count).fontWeight(.semibold).foregroundColor(.primary)
            + Text(w.tail).foregroundColor(.secondary)
    }

    private var spoken: String {
        let w = ActivityRuns.words(run)
        return who + w.lead + w.count + w.tail
    }

    /// The run's lines' reactions added up, per emoji (mine if any of mine).
    private func summed() -> [Reaction] {
        let all = model.derive.reactions(group)
        var out = [Reaction]()
        for r in run.rows {
            guard case .action(let a) = r.item else { continue }
            for x in all[a.id] ?? [] {
                if let i = out.firstIndex(where: { $0.emoji == x.emoji }) {
                    for p in x.who where !out[i].who.contains(p) { out[i].who.append(p) }
                    if out[i].mine == nil { out[i].mine = x.mine }
                } else {
                    out.append(x)
                }
            }
        }
        return out.sorted { $0.who.count > $1.who.count }
    }
}

/// A row of an opened run: the to-do's circle (or check), its title, "for Ana" with her face,
/// ›; its own reactions under it.
struct RunItemRow: View {
    @EnvironmentObject var model: AppModel
    let a: Activity
    let group: String

    var body: some View {
        let d = model.derive
        let t: TodoTask? = { if case .todo(let id) = a.item { return d.tasksWithMoved(group).first { $0.id == id } } else { return nil } }()
        VStack(alignment: .leading, spacing: 4) {
            Button { open() } label: {
                HStack(spacing: 10) {
                    Image(systemName: (t?.done ?? (a.verb == Activity.finished)) ? "checkmark.circle.fill" : "circle").foregroundStyle(.secondary).font(.body)
                    Text(a.title).font(.subheadline).foregroundStyle(.primary).lineLimit(1)
                    if let who = t?.assignee {
                        Text(who == model.me ? "for you" : "for \(model.firstName(who))").font(.footnote).foregroundStyle(.secondary)
                        if who != model.me { Avatar(pubkey: who, size: 18) }
                    }
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.right").font(.caption2.weight(.semibold)).foregroundStyle(.tertiary)
                }
                .padding(.leading, 28).frame(minHeight: 36)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("activity-run-row")
            ActivityReactions(a: a, group: group).padding(.leading, 56)
        }
    }

    private func open() {
        if case .todo(let tid) = a.item { model.openTodo = TodoKey(group: group, task: tid) }
        else if case .event(let coord) = a.item { model.openEvent = coord }
    }
}

/// An activity line's chips (CH-86): a tap adds or removes mine, ☺+ adds another; hold a chip to
/// see who reacted (the message's own bar).
struct ActivityReactions: View {
    @EnvironmentObject var model: AppModel
    let a: Activity
    let group: String
    @State private var more = false

    var body: some View {
        let list = model.derive.reactions(group)[a.id] ?? []
        if !list.isEmpty {
            HStack(spacing: 6) {
                ReactionBar(reactions: list) { e in model.toggleReaction(e, onActivity: a, in: group) }
                Button { more = true } label: { Image(systemName: "face.smiling").font(.footnote).padding(6).background(Color.secondary.opacity(0.12), in: Capsule()) }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Add a reaction")
            }
            .sheet(isPresented: $more) {
                EmojiPicker { e in model.toggleReaction(e, onActivity: a, in: group); more = false }.noPull()
            }
        }
    }
}

/// A folded run's added-up chips: shown, not tapped (open the run to react to one line).
struct ReadOnlyChips: View {
    @EnvironmentObject var model: AppModel
    let reactions: [Reaction]
    var body: some View {
        FlowRow(spacing: 6) {
            ForEach(reactions, id: \.emoji) { r in
                HStack(spacing: 4) { Text(r.emoji); Text("\(r.who.count)").font(.footnote.weight(.semibold)) }
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(r.mine != nil ? Color.blue.opacity(0.12) : Color.secondary.opacity(0.1), in: Capsule())
                    .overlay(Capsule().strokeBorder(r.mine != nil ? Color.blue.opacity(0.6) : Color.clear))
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Reactions on these lines: " + reactions.map { "\($0.emoji) \($0.who.count)" }.joined(separator: ", "))
    }
}
