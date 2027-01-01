import BelfryCore
import SwiftUI

// The round plus (EV-122; web src/multi/Plus.tsx, app.openbelfry.org first, UI-132): one place to add
// anything. At the bottom left of Today (a to-do), Calendar (an event, for the day on show) and
// Messages (a message); the row on top turns it into another kind and what was typed stays. The
// iPhone's own parts: a short sheet over the keyboard, the system's date pickers and menus. What was
// typed is kept until it is made (a dot on the plus says so), per account like every draft.

enum PlusKind: String, CaseIterable, Identifiable {
    case todo, event, meeting, message
    var id: String { rawValue }
    var title: String {
        switch self {
        case .todo: return "To-do"
        case .event: return "Event"
        case .meeting: return "Meeting"
        case .message: return "Message"
        }
    }
    var words: String {
        switch self {
        case .todo: return "What needs doing?"
        case .event: return "What is on?"
        case .meeting: return "What is it about?"
        case .message: return "Message"
        }
    }
    /// What VoiceOver calls the plus where it starts with this kind.
    var newWords: String { "New " + title.lowercased() }
    var tint: Color {
        switch self {
        case .todo: return .green
        case .event: return .orange
        case .meeting: return .purple
        case .message: return .blue
        }
    }
}

/// What the plus is opened for; DAY: a day of the calendar (its midnight), 0 = none was asked for.
struct PlusStart: Identifiable {
    let kind: PlusKind
    var day = 0
    var id: String { "\(kind.rawValue) \(day)" }
}

/// What the sheet leaves to be opened once it is gone.
enum PlusNext { case conversation(String), event(String), newMessage, eventForm(PlusSeed), meetingForm(PlusSeed) }

/// Everything the plus held when More… was tapped: the form begins with it.
struct PlusSeed {
    var title: String, start: Date, minutes: Int
    var people = [String](), place = "", link = "", video = false
    var sees: BelfryCore.Visibility = .members
}

enum PlusDraft {
    static let key = "plus"
    static var text: String { Drafts.getForm(key)["text"] ?? "" }
    static func keep(_ t: String) { Drafts.setForm(key, ["text": t]) }
}

/// The plus over a place's list, and its sheet.
struct RoundPlus: ViewModifier {
    @EnvironmentObject var model: AppModel
    @Environment(\.openConversation) private var openConversation
    @Binding var open: PlusStart?
    let kind: PlusKind
    /// The day it is made for (Calendar); 0 = none.
    var day = 0
    @State private var next: PlusNext?
    @State private var waits = false
    @State private var newMessage = false
    @State private var form: Form?

    private struct Form: Identifiable { let meeting: Bool, seed: PlusSeed; let id = UUID() }

    func body(content: Content) -> some View {
        let offered = !model.derive.amGuest && !model.guestReading && !model.me.isEmpty
        content
            // the last row can be scrolled clear of the plus
            .contentMargins(.bottom, offered ? 76 : 0, for: .scrollContent)
            .overlay(alignment: .bottomLeading) {
                if offered, model.heldDecisions.isEmpty {
                    PlusButton(waits: waits) { hideKeyboard(); open = PlusStart(kind: kind, day: day) }
                    .accessibilityLabel(waits ? kind.newWords + ". Something typed is not sent yet." : kind.newWords)
                    .accessibilityIdentifier("round-plus")
                }
            }
            .sheet(item: $open, onDismiss: after) { s in PlusSheet(start: s) { next = $0 } }
            .sheet(isPresented: $newMessage) { NewConversation() }
            // (the form forgets the words once it has made it, never when it is cancelled)
            .sheet(item: $form, onDismiss: { waits = !PlusDraft.text.isEmpty }) { f in
                if f.meeting { MeetingFormSheet(channel: generalId, seed: f.seed) }
                else { EventFormSheet(editing: nil, channel: generalId, seed: f.seed) }
            }
            .onAppear { waits = !PlusDraft.text.isEmpty }
    }

    private func after() {
        waits = !PlusDraft.text.isEmpty
        guard let n = next else { return }
        next = nil
        switch n {
        case .conversation(let c): openConversation(c)
        case .event(let d): model.openEvent = d
        case .newMessage: newMessage = true
        case .eventForm(let s): form = Form(meeting: false, seed: s)
        case .meetingForm(let s): form = Form(meeting: true, seed: s)
        }
    }
}

/// The round plus itself, at the bottom left. WAITS: something typed isn't sent yet.
struct PlusButton: View {
    let waits: Bool
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: "plus").font(.title2.weight(.semibold)).foregroundStyle(Theme.onAccent)
                .frame(width: 56, height: 56)
                .background(Theme.accent, in: Circle())
                .overlay(alignment: .topTrailing) {
                    if waits { Circle().fill(.red).frame(width: 12, height: 12).offset(x: -2, y: 2) }
                }
                .shadow(color: .black.opacity(0.22), radius: 8, y: 3)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .padding(.leading, 16).padding(.bottom, 12)
    }
}

extension View {
    func roundPlus(_ kind: PlusKind, day: Int = 0, open: Binding<PlusStart?>) -> some View {
        modifier(RoundPlus(open: open, kind: kind, day: day))
    }
}

struct PlusSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    let then: (PlusNext) -> Void
    @State private var kind: PlusKind
    @State private var text = PlusDraft.text
    /// The people picked, in the order they were picked; for a message at most one.
    @State private var people = [String]()
    /// A to-do or a meeting for anybody of the community; a to-do with nobody picked is mine.
    @State private var anybody = false
    @State private var due: Date?
    @State private var start: Date
    @State private var minutes = 60
    @State private var place = ""
    @State private var video = true
    @State private var sees: BelfryCore.Visibility = .members
    @State private var known = [String]()
    @State private var picking = false
    /// On its way to being made: nothing in the sheet changes meanwhile, so what is made is what stands there.
    @State private var making = false
    @State private var error: String?
    @FocusState private var typing: Bool
    @ScaledMetric(relativeTo: .body) private var low: CGFloat = 290
    @ScaledMetric(relativeTo: .body) private var high: CGFloat = 390

    init(start s: PlusStart, then: @escaping (PlusNext) -> Void) {
        self.then = then
        _kind = State(initialValue: s.kind)
        let day = s.day == 0 ? Date.now : Date(timeIntervalSince1970: TimeInterval(s.day))
        _start = State(initialValue: MeetingFormSheet.start(on: day))
    }

    var body: some View {
        VStack(spacing: 0) {
            FilterChipRow(chips: PlusKind.allCases.map { (key: $0, title: $0.title, id: "plus-kind-" + $0.rawValue) }, picked: $kind)
                .padding(.top, 22).padding(.bottom, 10)
                .background(kind.tint.opacity(0.14))
                .disabled(making)
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    TextField(kind.words, text: $text, axis: .vertical).font(.title3).lineLimit(1...5)
                        .focused($typing)
                        .accessibilityIdentifier("plus-field")
                    if kind != .event { who }
                    when
                    if let error { Label(error, systemImage: "exclamationmark.circle").font(.footnote).foregroundStyle(.red) }
                }
                .padding(.horizontal, 16).padding(.top, 16)
            }
            .disabled(making)
            .scrollBounceBehavior(.basedOnSize)
            HStack(alignment: .center, spacing: 12) {
                Text(note).font(.footnote).foregroundStyle(.secondary).lineLimit(2)
                Spacer(minLength: 0)
                if kind == .event || kind == .meeting {
                    Button("More…") { more() }.font(.subheadline).buttonStyle(.borderless).disabled(making).accessibilityIdentifier("plus-more")
                }
                BusyButton { making = true; await make(); making = false } label: {
                    Image(systemName: "arrow.up").font(.body.weight(.bold)).foregroundStyle(ready ? Theme.onAccent : Color.secondary)
                        .frame(width: 44, height: 44)
                        .background(ready ? Theme.accent : Color(uiColor: .tertiarySystemFill), in: Circle())
                }
                .buttonStyle(.plain).disabled(!ready)
                .accessibilityLabel(kind == .message ? "Send" : "Add").accessibilityIdentifier("plus-add")
            }
            .padding(.horizontal, 16).padding(.vertical, 10)
        }
        // a card above the keyboard: with .large among them the keyboard made it fill the screen
        .presentationDetents(typeSize.isAccessibilitySize ? [.large] : [.height(kind == .event || kind == .meeting ? high : low)])
        .presentationDragIndicator(.visible)
        .interactiveDismissDisabled(making)
        .presentationBackground(Color(uiColor: .systemBackground))
        .onAppear {
            known = PlusSheet.people(model)
            focusSoon(model) { typing = true }
        }
        .onChange(of: text) { _, t in PlusDraft.keep(t); error = nil }
        .onChange(of: kind) { _, k in
            error = nil
            // a message goes to one person; what is for me or for anybody means nothing to it
            if k == .message { anybody = false; people = Array(people.prefix(1)) }
        }
        .sheet(isPresented: $picking) {
            PlusPeople(picked: people, several: kind != .message, elsewhere: { n in then(n); dismiss() }) { pick in
                people = pick
                if !pick.isEmpty { anybody = false }
            }
        }
    }

    // ---- whom it is for ----------------------------------------------------------------------------

    private var mayGive: Bool { model.mayEditTodo(in: generalId) && !model.locked(generalId) }

    private var who: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                Text(kind == .todo ? "For" : kind == .message ? "To" : "With").foregroundStyle(.secondary)
                if kind == .todo { FilterChip(title: "Me", on: !anybody && people.isEmpty, id: "plus-me") { anybody = false; people = [] } }
                if kind == .meeting || kind == .todo && mayGive {
                    FilterChip(title: "Anybody", on: anybody, id: "plus-anybody") { anybody = true; people = [] }
                }
                if kind != .todo || mayGive {
                    ForEach(people.filter { !known.contains($0) } + known, id: \.self) { k in
                        FilterChip(title: model.firstName(k), on: people.contains(k), id: "plus-person") { toggle(k) }
                    }
                    Button { picking = true } label: { Label("Somebody else", systemImage: "magnifyingglass").font(.subheadline) }
                        .buttonStyle(.bordered).buttonBorderShape(.capsule).tint(.secondary).foregroundStyle(.primary)
                        .accessibilityIdentifier("plus-somebody")
                }
            }
            .padding(.horizontal, 16)
        }
        .padding(.horizontal, -16)
    }

    private func toggle(_ k: String) {
        anybody = false
        UISelectionFeedbackGenerator().selectionChanged()
        if people.contains(k) { people.removeAll { $0 == k } } else if kind == .message { people = [k] } else { people.append(k) }
    }

    /// The people I wrote with last, then the members by name; the rest are behind Somebody else.
    private static func people(_ model: AppModel) -> [String] {
        let l = NewConversation.lists(model, directory: model.storedDirectory)
        var out = [String]()
        for p in l.recent + l.members where !out.contains(p.pubkey) { out.append(p.pubkey) }
        return Array(out.prefix(12))
    }

    // ---- when and where ----------------------------------------------------------------------------

    @ViewBuilder private var when: some View {
        switch kind {
        case .message: EmptyView()
        case .todo:
            HStack(spacing: 8) {
                if let d = due {
                    DatePicker("Due", selection: Binding(get: { d }, set: { due = $0 }), displayedComponents: .date).fixedSize()
                    Button { due = nil } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                        .buttonStyle(.plain).accessibilityLabel("No due date")
                } else {
                    Button { due = start } label: { Label("Add a due date", systemImage: "calendar").font(.subheadline) }
                        .buttonStyle(.borderless).accessibilityIdentifier("plus-due")
                }
            }
            .frame(minHeight: 36)
        case .event, .meeting:
            HStack(spacing: 4) {
                DatePicker("Starts", selection: $start, displayedComponents: [.date, .hourAndMinute]).labelsHidden()
                Spacer(minLength: 0)
                Picker("How long", selection: $minutes) {
                    ForEach([15, 30, 45, 60, 90, 120, 180, 240, 480], id: \.self) { Text(Meetings.lengthLabel($0)).tag($0) }
                }
                .tint(.primary)
                .accessibilityIdentifier("plus-length")
            }
            TextField("Where? A place or a link", text: $place).font(.body)
                .textInputAutocapitalization(.sentences)
                .accessibilityIdentifier("plus-where")
            if kind == .event {
                // under each other with an accessibility text size: side by side the value was cut
                let row = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout())
                row {
                    Text("Who sees it").frame(maxWidth: typeSize.isAccessibilitySize ? nil : .infinity, alignment: .leading)
                    Picker("Who sees it", selection: $sees) {
                        ForEach(BelfryCore.Visibility.allCases, id: \.self) { v in Text(v.label).tag(v) }
                    }
                    .labelsHidden().tint(.primary).fixedSize()
                }
            } else if !VideoLink.ok(place) {
                Toggle("Video call", isOn: $video).tint(Theme.toggle).accessibilityIdentifier("plus-video")
            }
        }
    }

    // ---- making it ---------------------------------------------------------------------------------

    private var words: String { text.jsTrim() }

    private var ready: Bool {
        guard !words.isEmpty else { return false }
        switch kind {
        case .todo: return Actions.taskOver(words) == 0
        case .event: return true
        // nobody picked is never taken for anybody
        case .meeting: return anybody || !people.isEmpty
        case .message: return people.count == 1
        }
    }

    /// Who can see it, or what is still missing.
    private var note: String {
        let all = "Every member of \(model.config.name)"
        switch kind {
        case .todo:
            if let over = Actions.taskLimitLine(text) { return over }
            return anybody || !people.isEmpty ? all + " can see it." : "Only you can see it."
        case .event: return sees.hint + "."
        case .meeting:
            return anybody ? all + " can come." : people.isEmpty ? "Choose who it is with." : "They are invited, and get its chat."
        case .message: return people.isEmpty ? "Choose who it is for." : ""
        }
    }

    private func more() {
        let link = VideoLink.ok(place) ? place.jsTrim() : ""
        let seed = PlusSeed(title: words, start: start, minutes: minutes, people: people, place: link.isEmpty ? place.jsTrim() : "",
                            link: link, video: !link.isEmpty || video, sees: sees)
        then(kind == .meeting ? .meetingForm(seed) : .eventForm(seed))
        dismiss()
    }

    private func made(_ said: String?) {
        PlusDraft.keep("")
        text = ""
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        if let said { model.showToast(said) }
        dismiss()
    }

    private func make() async {
        guard ready else { return }
        error = nil
        let at = Int(start.timeIntervalSince1970), link = VideoLink.ok(place) ? place.jsTrim() : ""
        switch kind {
        case .todo:
            // due at noon of its day, as the web has it
            let noon = due.flatMap { Calendar.current.date(bySettingHour: 12, minute: 0, second: 0, of: $0) }.map { Int($0.timeIntervalSince1970) }
            if anybody {
                guard model.addTodo(words, in: generalId, due: noon) else { error = "Not added. Try again."; return }
            } else if people.isEmpty {
                let r = PersonalTodos.create(title: words, me: model.me, at: model.dms?.personalAt(after: nil) ?? .now, due: noon)
                guard await model.sendPersonal(r) else { error = "Not added. Try again."; return }
            } else {
                // each gets a to-do of their own; who has one is taken off, so a second try makes only the missing ones
                let count = people.count
                for p in people where model.addTodo(words, in: generalId, for: p, due: noon) { people.removeAll { $0 == p } }
                guard people.isEmpty else { error = "Not added for " + people.map { model.firstName($0) }.joined(separator: ", ") + ". Try again."; return }
                made(count > 1 ? "\(count) to-dos added" : "To-do added")
                return
            }
            made("To-do added")
        case .event:
            var f = EventForm(title: words)
            f.start = at
            f.end = at + minutes * 60
            f.tz = TimeZone.current.identifier
            f.location = link.isEmpty ? place.jsTrim() : ""
            f.online = link
            f.visibility = sees
            // its address from its name while that is free; else the belfry's own
            let slug = EventLinks.slugOf(words)
            if !slug.isEmpty, await model.slugCheck(slug, event: "")?.free == true { f.slug = slug }
            let (d, x) = await model.createEvent(f)
            if let d { then(.event(d)) }
            made(x)
        case .meeting:
            var m = MeetingForm(topic: words, start: at)
            m.people = people
            m.minutes = minutes
            m.place = link.isEmpty ? place.jsTrim() : ""
            m.online = !link.isEmpty ? link : video ? Actions.jitsiLink(words) : ""
            m.tz = TimeZone.current.identifier
            let (d, x) = await model.createMeeting(m, named: [], channel: generalId)
            then(.event(d))
            made(x)
        case .message:
            guard let to = people.first, let dms = model.dms else { return }
            do {
                try await dms.send(words, in: "n:" + to)
                then(.conversation("n:" + to))
                made(nil)
            } catch { self.error = (error as? BelfryError)?.errorDescription ?? "Not sent. Try again." }
        }
    }
}

/// Somebody else: every member, with a search; one for a message, several otherwise.
struct PlusPeople: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State var picked: [String]
    let several: Bool
    /// For a message: an e-mail or somebody outside (New message has them).
    let elsewhere: (PlusNext) -> Void
    let done: ([String]) -> Void
    @State private var query = ""
    @State private var all = [NewConversation.Pick]()

    var body: some View {
        let q = query.lowercased().trimmingCharacters(in: .whitespaces)
        NavigationStack {
            List {
                ListSearchField(text: $query, prompt: "Search members", id: "plus-people-search").listRowSeparator(.hidden)
                if !several, q.isEmpty {
                    Button { dismiss(); elsewhere(.newMessage) } label: { Label("An e-mail address", systemImage: "envelope") }
                        .accessibilityIdentifier("plus-email")
                }
                ForEach(all.filter { NewConversation.hit($0, q) }) { p in
                    Button { pick(p.pubkey) } label: {
                        HStack(spacing: 12) {
                            Avatar(pubkey: p.pubkey, size: 40)
                            Text(p.name).foregroundStyle(.primary)
                            Spacer(minLength: 4)
                            if picked.contains(p.pubkey) { Image(systemName: "checkmark").fontWeight(.semibold) }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .rowLine(52)
                    .accessibilityAddTraits(picked.contains(p.pubkey) ? .isSelected : [])
                }
            }
            .listStyle(.plain)
            .navigationTitle(several ? "Choose people" : "Choose somebody")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                if several { ToolbarItem(placement: .confirmationAction) { Button("Done") { done(picked); dismiss() } } }
            }
            .onAppear {
                let l = NewConversation.lists(model, directory: model.storedDirectory)
                all = l.members + (several ? [] : l.agents)
            }
        }
    }

    private func pick(_ k: String) {
        if !several { done([k]); dismiss(); return }
        if picked.contains(k) { picked.removeAll { $0 == k } } else { picked.append(k) }
    }
}
