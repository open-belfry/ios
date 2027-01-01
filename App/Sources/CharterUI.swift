import BelfryCore
import SwiftUI

// The charter (SPEC 19.32, boards Charter and Join-Member 2): a short list of agreements every
// person ticks for themselves. Members: "You agreed · <date>", their own ticks, a count under each
// rule. Stewards also write, edit, reorder and remove rules, and a count opens Agreed / Not yet.
// No charter yet: stewards see "Write the first agreement"; nobody else has a Charter row.
// Also: My to-dos (Home's tile), across the channels and groups I'm in.

struct CharterView: View {
    @EnvironmentObject var model: AppModel
    @State private var writing = false
    @State private var editing: Agreement?
    @State private var ordering = false
    @State private var who: Agreement?

    var body: some View {
        let _ = model.version
        let d = model.derive
        // the group's own agreements, or the public copy for those who can't read it (guests)
        let rules = model.charterRules
        let readable = d.charterGroup != nil || !d.charter().isEmpty
        let steward = d.isCommunityAdmin
        let members = model.memberKeys
        List {
            if rules.isEmpty {
                Section {
                    ContentUnavailableView {
                        Label("No agreements yet", systemImage: "checkmark.seal")
                    } description: {
                        Text("A charter is a short list of agreements. Everyone who joins ticks each one; members see new ones on Home.")
                    } actions: {
                        if steward {
                            Button("Write the first agreement") { hideKeyboard(); writing = true }.buttonStyle(.brand)
                        }
                    }
                    .listRowBackground(Color.clear)
                }
            } else {
                Section {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Our charter").font(.title2.bold())
                        Text(header(rules)).font(.subheadline).foregroundStyle(.secondary)
                    }
                    .listRowBackground(Color.clear)
                }
                Section {
                    ForEach(rules) { r in
                        AgreementRow(rule: r, members: members, steward: steward && readable, showCount: readable,
                                     edit: { editing = r }, who: { who = r })
                    }
                } footer: {
                    if steward { Text("Changing a rule's words asks everyone to agree to that rule again.") }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Charter")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            // "add one" is an icon top right (Xavier, 2026-11-22): ＋ = New agreement; the rest in •••
            if steward {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if !rules.isEmpty {
                        Menu {
                            Button { ordering = true } label: { Label("Reorder or remove", systemImage: "arrow.up.arrow.down") }
                        } label: { Image(systemName: "ellipsis.circle") }
                        .accessibilityLabel("Edit the charter")
                    }
                    Button { writing = true } label: { Image(systemName: "plus") }
                        .accessibilityLabel("New agreement")
                        .accessibilityIdentifier("charter-add")
                }
            }
        }
        .sheet(isPresented: $writing) { AgreementForm(editing: nil) }
        .sheet(item: $editing) { AgreementForm(editing: $0) }
        .sheet(isPresented: $ordering) { CharterOrderSheet() }
        .navigationDestination(item: $who) { WhoAgreed(rule: $0).overRoot() }
        .task { await model.loadPublicCharter() }
        .onAppear {
            switch model.launch.screen {
            case "whoagreed": DispatchQueue.main.asyncAfter(deadline: .now() + 3) { who = model.derive.charter().last }
            case "agreement": DispatchQueue.main.asyncAfter(deadline: .now() + 1) { writing = true }
            default: break
            }
        }
    }

    private func header(_ rules: [Agreement]) -> String {
        let d = model.derive
        if let at = d.charterAgreedAt() {
            return "You agreed · " + Date(timeIntervalSince1970: TimeInterval(at)).formatted(.dateTime.day().month(.abbreviated))
        }
        let left = rules.filter { $0.agreed[model.me] == nil }.count
        if d.amGuest { return "\(rules.count) short agreements" }
        return left == rules.count ? "Tick each one you agree to." : (left == 1 ? "1 new since you agreed" : "\(left) to read")
    }
}

/// One rule: my tick, its title and line, how many members agreed (a steward taps it for who).
private struct AgreementRow: View {
    @EnvironmentObject var model: AppModel
    let rule: Agreement
    let members: Set<String>
    let steward: Bool
    var showCount = true
    let edit: () -> Void
    let who: () -> Void

    var body: some View {
        let mine = rule.agreed[model.me] != nil
        let isNew = !mine
        let count = rule.agreed.keys.filter { members.contains($0) }.count
        HStack(alignment: .top, spacing: 12) {
            if !model.derive.amGuest {
                Button { model.agree(rule, !mine) } label: {
                    Image(systemName: mine ? "checkmark.circle.fill" : "circle")
                        .font(.title2)
                        .foregroundStyle(mine ? Color.brand : Color.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(mine ? "Agreed: \(rule.title)" : "Agree: \(rule.title)")
            }
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(rule.title).font(.body.weight(.semibold))
                    if isNew && !model.derive.amGuest { Chip(text: rule.stale.contains(model.me) ? "CHANGED" : "NEW", tint: .orange) }
                }
                if !rule.about.isEmpty { AgreementAbout(title: rule.title, text: rule.about) }
                if showCount { Button(action: steward ? who : {}) {
                    HStack(spacing: 4) {
                        Text(countLine(count))
                        if steward { Image(systemName: "chevron.right").font(.caption2.weight(.semibold)) }
                    }
                    .font(.caption).foregroundStyle(steward ? Color.brand : Color.secondary)
                }
                .buttonStyle(.plain)
                .disabled(!steward) }
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 4)
        .listRowBackground(isNew && !model.derive.amGuest ? Color.orange.opacity(0.08) : nil)
        .contextMenu {
            if steward {
                Button { edit() } label: { Label("Edit", systemImage: "pencil") }
            }
        }
        .swipeActions(edge: .trailing) {
            if steward { Button { edit() } label: { Label("Edit", systemImage: "pencil") }.tint(.gray) }
        }
    }

    private func countLine(_ n: Int) -> String {
        var s = "\(n) of \(max(members.count, n)) agreed"
        if rule.textAt > rule.addedAt || Int.now - rule.addedAt < 14 * 86400 {
            s = (rule.textAt > rule.addedAt ? "Changed " : "Added ") + Date(timeIntervalSince1970: TimeInterval(rule.textAt)).formatted(.dateTime.day().month(.abbreviated)) + " · " + s
        }
        return s
    }
}

/// A steward writes or edits a rule: a title and an optional one-line explanation.
struct AgreementForm: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let editing: Agreement?
    @State private var title = ""
    @State private var about = ""
    @State private var loaded = false
    @FocusState private var titleFocused: Bool

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("A short rule", text: $title, axis: .vertical).lineLimit(1...3).font(.body).focused($titleFocused)
                    TextField("One line to explain it (optional)", text: $about, axis: .vertical).lineLimit(1...3).font(.body)
                } footer: {
                    Text(editing == nil ? "Everyone ticks it for themselves; members see it on Home until they do."
                                        : "Changing the words asks everyone to agree to this rule again.")
                }
                if let editing {
                    Section {
                        BusyButton(role: .destructive) { model.removeAgreement(editing); dismiss() } label: { Text("Remove this agreement") }
                    }
                }
            }
            .navigationTitle(editing == nil ? "New agreement" : "Edit agreement")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    BusyButton(editing == nil ? "Add" : "Save") {
                        model.saveAgreement(editing, title: title, about: about)
                        dismiss()
                    }
                    .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .onAppear {
                guard !loaded else { return }
                loaded = true
                title = editing?.title ?? ""
                about = editing?.about ?? ""
                focusSoon(model, when: editing == nil) { titleFocused = true }
            }
        }
        .presentationDetents([.medium, .large])
        .solidSheet()
    }
}

/// Reorder or remove the rules (stewards).
private struct CharterOrderSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var rules = [Agreement]()
    @State private var removed = [Agreement]()
    @State private var loaded = false

    var body: some View {
        NavigationStack {
            List {
                ForEach(rules) { r in Text(r.title) }
                    .onMove { rules.move(fromOffsets: $0, toOffset: $1) }
                    .onDelete { idx in removed += idx.map { rules[$0] }; rules.remove(atOffsets: idx) }
            }
            .environment(\.editMode, .constant(.active))
            .navigationTitle("Reorder or remove")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    BusyButton("Save") {
                        model.reorderCharter(rules, removed: removed)
                        dismiss()
                    }
                }
            }
            .onAppear {
                guard !loaded else { return }
                loaded = true
                rules = model.derive.charter()
            }
        }
    }
}

/// Who has and hasn't agreed to one rule (members). A tap opens their profile.
private struct WhoAgreed: View {
    @EnvironmentObject var model: AppModel
    let rule: Agreement
    @State private var tab = 0

    var body: some View {
        let members = model.memberKeys
        let yes = members.filter { rule.agreed[$0] != nil }.sorted { model.name($0) < model.name($1) }
        let not = members.filter { rule.agreed[$0] == nil }.sorted { model.name($0) < model.name($1) }
        List {
            Section {
                Picker("Who", selection: $tab) {
                    Text("Agreed · \(yes.count)").tag(0)
                    Text("Not yet · \(not.count)").tag(1)
                }
                .pickerStyle(.segmented)
                .listRowBackground(Color.clear)
            }
            Section {
                ForEach(tab == 0 ? yes : not, id: \.self) { pk in
                    ProfileRow(pubkey: pk, detail: rule.stale.contains(pk) && tab == 1 ? "before the change" : nil)
                }
            } footer: {
                if tab == 1 { Text("Members who haven't agreed see the rule on their Home. Guests aren't counted.") }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(rule.title)
        .navigationBarTitleDisplayMode(.inline)
    }
}

// ---- My to-dos --------------------------------------------------------------------------------

struct MyTodosView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.openConversation) private var openConversation
    enum Half: Hashable { case mine, open }
    /// Yours, or the ones nobody took (UI-130).
    @State var half: Half = .mine
    @State private var open: TodoKey?
    @State private var adding = false
    /// "Other…" at the end of a row's swipe: the assign sheet for that to-do.
    @State private var assigning: TodoRef?
    var body: some View {
        let _ = model.version
        let t = model.myTodos
        // the faces a swipe rests on: once per place for the screen, never by each row
        let recent = Dictionary(Set((t.onMe + t.open).map(\.group)).map { ($0, model.todoRecentPeople($0)) }, uniquingKeysWith: { a, _ in a })
        List {
            Picker("Show", selection: $half) {
                Text("Yours").tag(Half.mine)
                Text("Open").tag(Half.open)
            }
            .pickerStyle(.segmented)
            .listRowSeparator(.hidden)
            .accessibilityIdentifier("mytodos-half")
            if half == .open {
                if t.open.isEmpty { nothing("No open to-dos just now.") } else { Section { ForEach(t.open) { r in line(r, recent, claim: true) } } }
            } else {
                let others = model.otherRows(.todo, in: .home)
                if t.onMe.isEmpty, others.isEmpty { nothing(model.showsAll(.home) ? "Nothing is on you in \(model.config.name)." : "Nothing is on you just now.") } else { Section { ForEach(t.onMe) { r in line(r, recent) } } }
                if !others.isEmpty { Section { ForEach(others) { OtherLine(o: $0) } } header: { Text("In your other communities") } }
                // CH-104: done today stays until midnight
                if !t.doneToday.isEmpty { Section("Done today") { ForEach(t.doneToday) { r in TodoLine(ref: r) { go(r) } } } }
                Section {
                    VStack(spacing: 2) {
                        Text("Looking for more to-dos?").foregroundStyle(.secondary)
                        Button("View open to-dos") { withAnimation { half = .open } }.buttonStyle(.borderless).accessibilityIdentifier("mytodos-view-open")
                    }
                    .font(.subheadline).frame(maxWidth: .infinity).padding(.top, 12).listRowSeparator(.hidden)
                }
            }
        }
        .listStyle(.plain)
        .navigationTitle("To-dos")
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(item: $open) { k in TodoScreen(key: k).overRoot() }
        .toolbar {
            // CH-102: a new to-do, "Just me" first (a personal to-do in Notes to myself)
            if !model.guestReading {
                ToolbarItem(placement: .primaryAction) {
                    Button { hideKeyboard(); adding = true } label: { Image(systemName: "plus") }
                        .accessibilityLabel("New to-do")
                        .accessibilityIdentifier("mytodos-add")
                }
            }
        }
        .sheet(isPresented: $adding) { CreateSheet(kind: .todo, parent: PersonalTodos.place, choosePlace: true) }
        .sheet(item: $assigning) { r in
            if let c = AppModel.convOf(place: r.group) { ConvAssignSheet(conv: c, t: r.task) } else { TodoAssignSheet(group: r.group, t: r.task) }
        }
        .alert("Not saved", isPresented: Binding(get: { model.personalError != nil }, set: { if !$0 { model.personalError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(model.personalError ?? "") }
        .onAppear { if model.launch.screen == "mytodosadd" { DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { adding = true } } }
    }

    /// An open to-do's row with the column's assign swipe (the lead, 2026-12-22: to the right for Me,
    /// further for the people it was given to lately, Everybody among them, and Other…). A "Just me"
    /// one has nobody to go to: a plain row.
    private func nothing(_ words: String) -> some View {
        Text(words).font(.subheadline).foregroundStyle(.secondary).frame(maxWidth: .infinity).padding(.vertical, 24).listRowSeparator(.hidden)
    }

    @ViewBuilder private func line(_ r: TodoRef, _ recent: [String: [String]], claim: Bool = false) -> some View {
        if PersonalTodos.isPlace(r.group) {
            // the same insets as the rows that swipe
            TodoLine(ref: r) { go(r) }
                .padding(.horizontal, 16).padding(.vertical, 8)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .listRowInsets(EdgeInsets())
        } else {
            TodoAssignSwipe(r: PersonTodo(group: r.group, task: r.task), recent: recent[r.group] ?? [],
                            fill: Color(uiColor: .systemBackground),
                            other: { hideKeyboard(); assigning = r }) { clock in
                // the finger lifting at the end of a swipe is no tap on the row
                SwiftUI.Group {
                    if claim { ClaimRow(ref: r) { if !clock.recent { go(r) } } } else { TodoLine(ref: r) { if !clock.recent { go(r) } } }
                }
                    .padding(.horizontal, 16).padding(.vertical, 8)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            }
            .listRowInsets(EdgeInsets())
        }
    }

    /// A personal to-do opens Notes to myself (its thread is there); a channel's, its own screen.
    private func go(_ r: TodoRef) {
        if PersonalTodos.isPlace(r.group) { openConversation(Notes.conv(model.me)) } else { open = TodoKey(group: r.group, task: r.task.id) }
    }
}

/// An open to-do with Claim: from then on it is mine (UI-130).
struct ClaimRow: View {
    @EnvironmentObject var model: AppModel
    let ref: TodoRef
    let open: () -> Void
    var body: some View {
        HStack(spacing: 10) {
            TodoLine(ref: ref, open: open)
            if model.mayEditTodo(in: ref.group) {
                Button("Claim") {
                    model.todo(ref.task, in: ref.group, "claim")
                    UINotificationFeedbackGenerator().notificationOccurred(.success)
                }
                .buttonStyle(.bordered).buttonBorderShape(.capsule).controlSize(.small).tint(.primary)
                .accessibilityLabel("Claim \(ref.task.title)").accessibilityIdentifier("todo-claim")
            }
        }
    }
}

struct TodoLine: View {
    @EnvironmentObject var model: AppModel
    let ref: TodoRef
    let open: () -> Void
    var body: some View {
        // "Just me" where a channel's name goes (CH-102); it is always mine, so nothing more
        let personal = PersonalTodos.isPlace(ref.group)
        let name = personal ? PersonalTodos.label : model.derive.label(ref.group)
        TodoRow(t: ref.task, group: ref.group, subtitle: name + doneWords(personal), subtitleOnly: personal || ref.task.done, open: open)
    }

    /// Done today (CH-104, board todos/my-todos): " · you, 10:42"; personal ones only the time.
    private func doneWords(_ personal: Bool) -> String {
        guard ref.task.done, let at = ref.task.doneAt else { return "" }
        if personal { return " · " + Format.time(at) }
        let by = model.derive.todoDoneBy(ref.group, ref.task)?.by ?? ref.task.assignee
        let who = by.map { $0 == model.me ? "you" : model.firstName($0) }
        return " · " + (who.map { $0 + ", " } ?? "") + Format.time(at)
    }
}

/// An agreement's explanation: up to two lines; when it is cut, "more" opens the whole text (Xavier,
/// 2026-11-18: the charter, the first minutes, the apply sheet, the Home reminder). The full height is
/// measured once on a hidden copy (a short static list, not a hot path).
struct AgreementAbout: View {
    let title: String
    let text: String
    var font: Font = .subheadline
    @State private var shownHeight: CGFloat = 0
    @State private var fullHeight: CGFloat = 0
    @State private var reading = false

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(text).font(font).foregroundStyle(.secondary).lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { shownHeight = $0 }
                .background(alignment: .topLeading) {
                    Text(text).font(font).fixedSize(horizontal: false, vertical: true).hidden()
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { fullHeight = $0 }
                        .accessibilityHidden(true)
                }
            if fullHeight > shownHeight + 1 {
                Button("more") { reading = true }
                    .font(font.weight(.medium))
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Read all of \(title)")
            }
        }
        .sheet(isPresented: $reading) {
            NavigationStack {
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(title).font(.title3.weight(.semibold))
                        Text(text).font(.body).textSelection(.enabled)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding()
                }
                .navigationTitle("Agreement")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { reading = false } } }
            }
            .presentationDetents([.medium, .large])
        }
    }
}

/// A row of agreements to tick (the first minutes, the apply sheet): the tick, the title, two lines
/// of the explanation with "more". The row toggles the tick; "more" is its own button.
struct TickAgreementRow: View {
    let rule: Agreement
    let on: Bool
    var titleWeight: Font.Weight = .semibold
    var tickFont: Font = .title2
    let toggle: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: on ? "checkmark.circle.fill" : "circle").font(tickFont).foregroundStyle(on ? Color.brand : Color.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(rule.title).font(.body.weight(titleWeight)).foregroundStyle(.primary)
                if !rule.about.isEmpty { AgreementAbout(title: rule.title, text: rule.about) }
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
        .onTapGesture(perform: toggle)
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction(named: on ? "Untick" : "Tick", toggle)
    }
}
