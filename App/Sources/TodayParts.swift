import BelfryCore
import SwiftUI

// What Xavier changed on 24 and 25 December 2026 after trying the web version (UI-111 to UI-114):
// the empty to-do of Today, Latest activity, the search that comes with a pull, what was sent.

/// The first row of Your to-dos: always an empty one, written in place, looking like the others
/// (UI-111). Return adds it and the next one can be typed at once.
struct NewTodoRow: View {
    @EnvironmentObject var model: AppModel
    @Binding var text: String
    @State private var place = PersonalTodos.place
    @FocusState private var focused: Bool

    private var places: [Channel] {
        let d = model.derive
        return d.groups().filter { !Derive.hiddenPlace($0.id) && !$0.isEvent && d.inChannel($0, model.me) && !model.locked($0.id) && model.mayEditTodo(in: $0.id) }
    }
    private var placeName: String { PersonalTodos.isPlace(place) ? PersonalTodos.label : model.derive.label(place) }

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "circle").font(.title2).foregroundStyle(.tertiary).frame(width: 44, height: 44).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                TextField("New to-do", text: $text).font(.body)
                    .focused($focused).submitLabel(.done)
                    .onSubmit(add)
                    .accessibilityIdentifier("home-todo-new")
                if let over = Actions.taskLimitLine(text) {
                    Text(over).font(.footnote).foregroundStyle(Actions.taskOver(text) > 0 ? Color.red : Color.secondary)
                } else if focused || !text.isEmpty {
                    // where it goes: a tap changes it
                    Menu {
                        Picker("Where", selection: $place) {
                            Text(PersonalTodos.label).tag(PersonalTodos.place)
                            ForEach(places) { g in Text(model.derive.label(g.id)).tag(g.id) }
                        }
                    } label: {
                        HStack(spacing: 3) { Text(placeName); Image(systemName: "chevron.up.chevron.down").imageScale(.small) }
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    .accessibilityLabel("Where it goes: \(placeName)").accessibilityIdentifier("home-todo-where")
                } else {
                    Text(placeName).font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { focused = true }
    }

    private func add() {
        let t = text.jsTrim()
        guard !t.isEmpty else { return }
        guard Actions.taskOver(t) == 0 else { focused = true; return }
        model.addTodo(t, in: place, for: PersonalTodos.isPlace(place) ? nil : model.me)
        text = ""
        focused = true
    }
}

/// "Lina added 3 to-dos" · the kind's icon, "To-do in #garden · 5 min ago". Never what was written.
struct LatestActivityRow: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.openChannel) private var openChannel
    let a: LatestActivity
    var body: some View {
        Button(action: open) {
            HStack(spacing: 12) {
                Avatar(pubkey: a.who, size: 36)
                VStack(alignment: .leading, spacing: 2) {
                    (Text(a.who == model.me ? "You" : model.firstName(a.who)).fontWeight(.semibold) + Text(" " + words))
                        .font(.body).foregroundStyle(.primary).lineLimit(1)
                    HStack(spacing: 4) {
                        Image(systemName: a.icon).accessibilityHidden(true)
                        Text(a.kind + place + " · " + ReactorsWhen.text(a.at)).lineLimit(1)
                    }
                    .font(.footnote).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("latest-activity")
    }

    private var words: String {
        let name = a.to.map { $0.isEmpty ? "everybody" : $0 == model.me ? "you" : model.firstName($0) }
        let w = a.words(to: name)
        guard a.who == model.me else { return w }
        // "You": is going → are going
        return w.hasPrefix("is ") ? "are " + String(w.dropFirst(3)) : w
    }
    private var place: String {
        guard let g = model.group(a.group), !g.isEvent, g.named else { return "" }
        return " in " + g.label
    }
    private func open() {
        hideKeyboard()
        switch a.did {
        case .posted, .replied: openChannel(a.group, a.target)
        case .addedTodo, .took, .assigned, .completed: model.openTodo = TodoKey(group: a.group, task: a.target)
        case .addedEvent, .going, .maybe: model.openEvent = a.target
        case .voted, .startedGroup: openChannel(a.group, nil)
        }
    }
}

// ---- search that comes with a pull (UI-113) -------------------------------------------------------

/// Watches a list being pulled down at its top. The field itself stays the list's first row, never
/// the bar's (its drawer stayed over the page underneath during a back swipe, 2026-12-07).
struct PullForSearch: ViewModifier {
    @Binding var shown: Bool
    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content.onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y + $0.contentInsets.top < -36 } action: { _, pulled in
                if pulled, !shown { withAnimation(.snappy) { shown = true } }
            }
            // nobody can pull with VoiceOver
            .onAppear { if UIAccessibility.isVoiceOverRunning { shown = true } }
        } else {
            content.onAppear { shown = true }
        }
    }
}
extension View {
    func pullForSearch(_ shown: Binding<Bool>) -> some View { modifier(PullForSearch(shown: shown)) }
}

// ---- what this phone sent to the belfry (UI-114) --------------------------------------------------

extension AppModel {
    /// Something of mine was refused and still waits for me: the red ! on my picture and in the settings.
    var somethingRefused: Bool {
        (isDemo && launch.screen == "sentrefused") || (engine?.outboxItems() ?? []).shown.contains { $0.status == .failed }
    }
}

struct RefusedMark: View {
    var body: some View {
        Image(systemName: "exclamationmark.circle.fill").symbolRenderingMode(.palette).foregroundStyle(.white, .red)
            .accessibilityLabel("Something was not sent")
    }
}

/// Everything this phone sent, newest first: what it was in plain words, when, and what became of
/// it. Never the text of a message. What was refused can be tried again or given up here.
struct SentScreen: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        let _ = model.version
        let items = Dictionary((model.engine?.outboxItems() ?? []).map { ($0.localId, $0) }, uniquingKeysWith: { a, _ in a })
        let sent = (model.engine?.log.all() ?? []).filter { $0.state != .received }
        List {
            ForEach(sent) { r in
                let item = r.outbox.flatMap { items[$0] }
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 10) {
                        mark(r.state)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(r.what).font(.body)
                            Text(line(r)).font(.footnote).foregroundStyle(.secondary)
                            // why, in the app's own words (`Refusal`), never the relay's
                            if r.state == .refused { Text(Refusal.words(item?.error ?? r.reason, kind: item?.kind)).font(.footnote).foregroundStyle(.secondary) }
                        }
                    }
                    if let item, item.status == .failed {
                        HStack(spacing: 20) {
                            Button("Try again") { model.engine?.retry(item.localId) }
                            Button("Discard", role: .destructive) { model.discard(item.localId) }
                        }
                        .font(.subheadline).buttonStyle(.borderless).padding(.leading, 32)
                    } else if let item, r.state == .waiting {
                        Button("Cancel") { model.discard(item.localId) }
                            .font(.subheadline).buttonStyle(.borderless).padding(.leading, 32)
                    }
                }
                .accessibilityElement(children: .contain)
            }
        }
        .listStyle(.plain)
        .overlay { if sent.isEmpty { ContentUnavailableView("Nothing sent yet", systemImage: "tray.and.arrow.up") } }
        .navigationTitle("Sent to the belfry")
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityIdentifier("sent-list")
    }

    private func line(_ r: SyncRecord) -> String {
        let when = ReactorsWhen.text(r.at)
        switch r.state {
        case .done: return "Sent · " + when
        // (the relay's own words are for Diagnostics, never here)
        case .waiting: return "Waiting to be sent · " + when
        case .refused: return "Not sent · " + when
        case .cancelled: return "Cancelled · " + when
        case .received: return when
        }
    }
    @ViewBuilder private func mark(_ s: SyncRecord.State) -> some View {
        SwiftUI.Group {
            switch s {
            case .done, .received: Image(systemName: "checkmark").foregroundStyle(.secondary)
            case .waiting: Image(systemName: "clock").foregroundStyle(.secondary)
            case .refused: RefusedMark()
            case .cancelled: Image(systemName: "xmark").foregroundStyle(.secondary)
            }
        }
        .frame(width: 22)
        .accessibilityHidden(true)
    }
}
