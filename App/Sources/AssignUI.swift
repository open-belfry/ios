import BelfryCore
import SwiftUI

// Assigning, one component for to-dos (IOS-31, To-dos canvas v6: todos/todo-screen-iphone,
// -assigned, list-swipe-iphone, -me, -else, -picker) and inbound e-mails (CH-92, One shape v6:
// one-shape/mail-assign-*). "Who is on it" / "Who has it" at the top; nobody: Assign to me ·
// Assign to…; someone: Take it over · Reassign…; me: Mark done (a to-do) · Reassign…. Unassign
// and Delete live in ⋯. A row swiped right: Me; further: Someone else… (the people list). The
// list: Me first, the channel's people and agents, a search; a tap locks it with "Assigning…".

/// Who an item is on and since when, and who put it there.
struct AssignState: Equatable {
    var who: String?
    var since: Int?
    var by: String?
}

extension Derive {
    /// A to-do's assignment from its lines: the last claim or assignment that put it on its assignee.
    func todoAssignState(_ group: String, _ t: TodoTask) -> AssignState {
        guard let who = t.assignee else { return AssignState() }
        for l in todoLines(group, t.id).reversed() {
            switch l.what {
            case .claimed where l.author == who: return AssignState(who: who, since: l.at, by: nil)
            case .assigned(let to) where to == who: return AssignState(who: who, since: l.at, by: l.author == who ? nil : l.author)
            default: continue
            }
        }
        return AssignState(who: who)
    }
}

struct WhoIsOnItCard: View {
    @EnvironmentObject var model: AppModel
    /// "WHO IS ON IT" / "WHO HAS IT"
    let title: String
    let state: AssignState
    /// "Nobody on it yet" / "Nobody has it yet"
    let nobody: String
    /// "On it since" / "Has it since"
    let sinceWord: String
    let assignMe: () async -> Void
    let pick: () -> Void
    /// A to-do on me: Mark done; nil for an e-mail.
    var markDone: (() async -> Void)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.footnote.weight(.semibold)).foregroundStyle(.secondary).textCase(.uppercase)
            HStack(spacing: 12) {
                if let who = state.who {
                    Avatar(pubkey: who, size: 48)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(who == model.me ? "You" : model.name(who)).font(.headline).lineLimit(1)
                        Text(line(who)).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                    }
                } else {
                    Image(systemName: "person.2").foregroundStyle(.secondary).frame(width: 48, height: 48)
                        .overlay(Circle().strokeBorder(Color.secondary.opacity(0.5), style: StrokeStyle(lineWidth: 1.5, dash: [4, 3])))
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(nobody).font(.headline)
                        Text("Take it, or ask someone").font(.subheadline).foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
            }
            .accessibilityElement(children: .combine)
            HStack(spacing: 10) {
                if state.who == nil {
                    BusyButton(action: assignMe) { Label("Assign to me", systemImage: "checkmark").lineLimit(1).minimumScaleFactor(0.8).frame(maxWidth: .infinity) }
                        .buttonStyle(.brand).accessibilityIdentifier("assign-me")
                    Button(action: pick) { Label("Assign to…", systemImage: "person.2").lineLimit(1).minimumScaleFactor(0.8).frame(maxWidth: .infinity) }
                        .buttonStyle(.bordered).accessibilityIdentifier("assign-to")
                } else if state.who == model.me {
                    if let markDone {
                        BusyButton(action: markDone) { Label("Mark done", systemImage: "checkmark.circle").lineLimit(1).minimumScaleFactor(0.8).frame(maxWidth: .infinity) }
                            .buttonStyle(.brand).accessibilityIdentifier("assign-done")
                    }
                    Button(action: pick) { Label("Reassign…", systemImage: "person.2").lineLimit(1).minimumScaleFactor(0.8).frame(maxWidth: .infinity) }
                        .buttonStyle(.bordered).accessibilityIdentifier("assign-to")
                } else {
                    BusyButton(action: assignMe) { Label("Take it over", systemImage: "person.badge.plus").lineLimit(1).minimumScaleFactor(0.8).frame(maxWidth: .infinity) }
                        .buttonStyle(.brand).accessibilityIdentifier("assign-me")
                    Button(action: pick) { Label("Reassign…", systemImage: "person.2").lineLimit(1).minimumScaleFactor(0.8).frame(maxWidth: .infinity) }
                        .buttonStyle(.bordered).accessibilityIdentifier("assign-to")
                }
            }
            .controlSize(.large)
        }
        .padding(16)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .accessibilityIdentifier("who-is-on-it")
    }

    /// "On it since Tuesday · assigned by Ana"
    private func line(_ who: String) -> String {
        var s = sinceWord
        if let at = state.since { s += " " + AssignWords.since(at) }
        if let by = state.by { s += " · assigned by " + (by == model.me ? "you" : model.firstName(by)) }
        return s
    }
}

enum AssignWords {
    /// "9:20 AM" today, "Tuesday" this week, else "Nov 20".
    static func since(_ at: Int, now: Date = Date()) -> String {
        let d = Date(timeIntervalSince1970: TimeInterval(at))
        let cal = Calendar.current
        if cal.isDateInToday(d) { return d.formatted(date: .omitted, time: .shortened) }
        if now.timeIntervalSince(d) < 6 * 86400 { return d.formatted(.dateTime.weekday(.wide)) }
        return d.formatted(.dateTime.month(.abbreviated).day())
    }
}

/// The people list as a sheet: Cancel, "Assign to" over the item's title, a search, Me first, then
/// the channel's people and agents; a tap locks the list and shows "Assigning…" on that row.
struct AssignPickerSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let subtitle: String
    let group: String
    let current: String?
    /// "On 2 to-dos here" / "Has 1 e-mail here"
    let secondary: (String) -> String?
    let assign: (String) async -> Void
    @State private var query = ""
    @State private var busy: String?

    var body: some View {
        let d = model.derive
        let g = model.group(group)
        let q = query.jsTrim().lowercased()
        let people = d.people.filter { p in p.pubkey != model.me && (d.inChannel(g, p.pubkey) || p.pubkey == current) }
            .filter { p in q.isEmpty || p.name.lowercased().split(separator: " ").contains { $0.hasPrefix(q) } }
        NavigationStack {
            List {
                if q.isEmpty || "me".hasPrefix(q) || model.name(model.me).lowercased().contains(q) {
                    row(model.me, title: "Me", sub: model.name(model.me))
                }
                ForEach(people, id: \.pubkey) { p in
                    row(p.pubkey, title: p.name, sub: d.isAgent(p.pubkey) ? "Agent" : secondary(p.pubkey))
                }
                if people.isEmpty && !q.isEmpty { Text("Nobody by that name here.").foregroundStyle(.secondary) }
            }
            .listStyle(.insetGrouped)
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search people in \(model.derive.label(group))")
            .disabled(busy != nil)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(busy != nil) }
                ToolbarItem(placement: .principal) {
                    VStack(spacing: 0) {
                        Text("Assign to").font(.headline)
                        Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        }
        .presentationDragIndicator(.visible)
        .accessibilityIdentifier("assign-picker")
    }

    private func row(_ pk: String, title: String, sub: String?) -> some View {
        Button {
            guard busy == nil else { return }
            busy = pk
            Task {
                await assign(pk)
                try? await Task.sleep(nanoseconds: 300_000_000)
                dismiss()
            }
        } label: {
            HStack(spacing: 12) {
                Avatar(pubkey: pk, size: 36)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).foregroundStyle(.primary).lineLimit(1)
                    if busy == pk { Text("Assigning…").font(.footnote).foregroundStyle(.secondary) }
                    else if let sub { Text(sub).font(.footnote).foregroundStyle(.secondary).lineLimit(1) }
                }
                Spacer()
                if busy == pk { ProgressView() }
                else if current == pk { Image(systemName: "checkmark").foregroundStyle(Color.brand).accessibilityLabel("Has it now") }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("assign-person")
    }
}

/// A row swiped right: Me (blue), and Someone else… (indigo), which a full swipe takes and which
/// opens the people list. The left swipe stays the row's own.
struct AssignSwipe: ViewModifier {
    let enabled: Bool
    let me: () -> Void
    let someoneElse: () -> Void

    func body(content: Content) -> some View {
        if enabled {
            content.swipeActions(edge: .leading, allowsFullSwipe: true) {
                Button(action: someoneElse) { Label("Someone else…", systemImage: "person.2") }.tint(.indigo)
                Button(action: me) { Label("Me", systemImage: "person.badge.plus") }.tint(.blue)
            }
        } else {
            content
        }
    }
}

extension View {
    func assignSwipe(_ enabled: Bool, me: @escaping () -> Void, someoneElse: @escaping () -> Void) -> some View {
        modifier(AssignSwipe(enabled: enabled, me: me, someoneElse: someoneElse))
    }
}
