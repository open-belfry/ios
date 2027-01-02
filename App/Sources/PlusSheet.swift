import BelfryCore
import SwiftUI

// The round plus (EV-122; web src/multi/Plus.tsx, app.openbelfry.org first, UI-132): one place to add
// anything. At the bottom right of Today (a to-do), Calendar (an event, for the day on show) and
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
    var edge: Color {
        switch self {
        case .todo: return PlusColor.todoEdge
        case .event: return PlusColor.eventEdge
        case .meeting: return PlusColor.meetingEdge
        case .message: return PlusColor.messageEdge
        }
    }
    var tint: Color {
        switch self {
        case .todo: return PlusColor.todo
        case .event: return PlusColor.event
        case .meeting: return PlusColor.meeting
        case .message: return PlusColor.message
        }
    }
}

/// What the plus is opened for; DAY: a day of the calendar (its midnight), 0 = none was asked for.
struct PlusStart: Identifiable {
    let kind: PlusKind
    var day = 0
    /// The channel it stands in (Town): a message goes there, a to-do for anybody too.
    var place: String? = nil
    var id: String { "\(kind.rawValue) \(day) \(place ?? "")" }
}

/// What the sheet leaves to be opened once it is gone.
enum PlusNext { case conversation(String), event(String), newMessage, eventForm(PlusSeed), meetingForm(PlusSeed) }

/// Everything the plus held when More… was tapped: the form begins with it.
struct PlusSeed {
    var title: String, start: Date, minutes: Int
    var people = [String](), place = "", link = "", video = false
    var sees: BelfryCore.Visibility = .members
    /// An event read from its web page, or the page alone when nothing could be read there.
    var details: EventDetails? = nil
    var website = ""
}

enum PlusDraft {
    static let key = "plus"
    static var text: String { Drafts.getForm(key)["text"] ?? "" }
    /// The web page an event's name came from: it stays with the name.
    static var page: String { Drafts.getForm(key)["page"] ?? "" }
    static func keep(_ t: String, page: String = "") { Drafts.setForm(key, page.isEmpty || t.isEmpty ? ["text": t] : ["text": t, "page": page]) }
}

/// The plus over a place's list, and its sheet.
struct RoundPlus: ViewModifier {
    @EnvironmentObject var model: AppModel
    @Environment(\.openConversation) private var openConversation
    @Binding var open: PlusStart?
    let kind: PlusKind
    /// The day it is made for (Calendar); 0 = none.
    var day = 0
    /// The channel it stands in (Town); nil: none.
    var place: String? = nil
    @State private var next: PlusNext?
    @State private var waits = false
    @State private var newMessage = false
    @State private var form: Form?

    private struct Form: Identifiable { let meeting: Bool, seed: PlusSeed; let id = UUID() }

    func body(content: Content) -> some View {
        let member = !model.derive.amGuest && !model.guestReading && !model.me.isEmpty
        // in a channel: only who may write there
        let offered = place.map { AddHereItems.offered(model, $0) } ?? member
        content
            // the last row can be scrolled clear of the plus
            // (a feed has rows that scroll sideways, which would take the margin too: the room there is the feed's own)
            .contentMargins(.bottom, offered && place == nil ? 76 : 0, for: .scrollContent)
            .overlay(alignment: .bottomTrailing) {
                if offered, model.heldDecisions.isEmpty {
                    PlusButton(waits: waits) { hideKeyboard(); open = PlusStart(kind: kind, day: day, place: place) }
                    .accessibilityLabel(waits ? kind.newWords + ". Something typed is not sent yet." : kind.newWords)
                    .accessibilityIdentifier("round-plus")
                }
            }
            .plusCover(item: $open, above: 44, onDismiss: after) { s in PlusSheet(start: s) { next = $0 } }
            .sheet(isPresented: $newMessage) { NewConversation() }
            // (the form forgets the words once it has made it, never when it is cancelled)
            .sheet(item: $form, onDismiss: { waits = something }) { f in
                // the channel the card said, as when it is made there at once; an event names none either way
                if f.meeting { MeetingFormSheet(channel: place ?? generalId, seed: f.seed) }
                else { EventFormSheet(editing: nil, channel: generalId, seed: f.seed) }
            }
            .onAppear { waits = something }
            // screenshots and tests: a form by itself, in the town square
            .onChange(of: model.launchMeetingForm) { _, on in
                if on, place == generalId { model.launchMeetingForm = false; form = Form(meeting: true, seed: PlusSeed(title: "", start: MeetingFormSheet.start(on: .now), minutes: 60)) }
            }
            .onChange(of: model.launchEventForm) { _, on in
                if on, place == generalId { model.launchEventForm = false; form = Form(meeting: false, seed: PlusSeed(title: "", start: MeetingFormSheet.start(on: .now), minutes: 60)) }
            }
            .modifier(PlusAsks(group: place) { k in open = PlusStart(kind: k, day: day, place: place) })
    }

    /// Something typed is not sent yet, here.
    private var something: Bool { !PlusDraft.text.isEmpty || place.flatMap { Drafts.get("c:" + $0) } != nil }

    private func after() {
        waits = something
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

/// The round plus itself, at the bottom right (UI-137). WAITS: something typed isn't sent yet.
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
        .padding(.trailing, 16).padding(.bottom, 12)
    }
}

extension View {
    func roundPlus(_ kind: PlusKind, day: Int = 0, place: String? = nil, open: Binding<PlusStart?>) -> some View {
        modifier(RoundPlus(open: open, kind: kind, day: day, place: place))
    }
    /// A feed's room at its end, so that its last row can be scrolled clear of the plus.
    func plusRoom(_ on: Bool) -> some View {
        safeAreaInset(edge: .bottom, spacing: 0) { Color.clear.frame(height: on ? 76 : 0).allowsHitTesting(false) }
    }
}

/// A type's colour on its card (belfry-webapp's measures, 2027-01-01), light and dark.
enum PlusColor {
    static let message = of(0xd9e7fc, 0x17304f), todo = of(0xd5efdb, 0x173a22), expense = of(0xfbe7b8, 0x453410),
               event = of(0xfcdcd6, 0x4a2620), meeting = of(0xe6dcfa, 0x32254f)
    /// Behind another card, closed: in the dark a few points of the card's own colour are not told apart.
    static let messageEdge = of(0xd9e7fc, 0x4a80c8), todoEdge = of(0xd5efdb, 0x459a5e), expenseEdge = of(0xfbe7b8, 0xb98d2b),
               eventEdge = of(0xfcdcd6, 0xc96655), meetingEdge = of(0xe6dcfa, 0x8a68cf)
    /// A card's own ground: in the dark lifted off the black screen, as the system lifts a sheet; WELL: a field on it.
    static let body = Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? .secondarySystemBackground : .systemBackground })
    static let well = Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? .tertiarySystemBackground : .secondarySystemBackground })
    private static func of(_ light: UInt32, _ dark: UInt32) -> Color {
        func c(_ x: UInt32) -> UIColor { UIColor(red: CGFloat(x >> 16 & 255) / 255, green: CGFloat(x >> 8 & 255) / 255, blue: CGFloat(x & 255) / 255, alpha: 1) }
        return Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? c(dark) : c(light) })
    }
}

/// The head of a card of the plus (UI-137): the type of the card in front, and behind it the other types,
/// each a few points of its colour. A tap anywhere on the title or on those edges spreads them with their
/// names, and never picks; a tap on a name brings that card to the front, in exchange with the one there.
/// The room the names take is there from the start, clear: the card in front never moves, only the others
/// rise from behind it. A tap in that room closes the plus, as one outside it does.
struct PlusDeck<K: Hashable>: View {
    struct Card { let key: K; let title: String; let tint: Color; let edge: Color; let id: String }
    let cards: [Card]
    @Binding var picked: K
    let close: () -> Void
    @State private var spread = false
    /// The cards behind, from the back; the one in front is not among them.
    @State private var behind: [K] = []
    @ScaledMetric(relativeTo: .body) private var full: CGFloat = 48
    @Environment(\.cardPull) private var pull
    @Environment(\.cardTight) private var tight
    @Environment(\.keepKeyboard) private var keepKeyboard
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.verticalSizeClass) private var tallness
    /// A turned phone is low: its names are too.
    private var row: CGFloat { tallness == .compact ? min(full, 36) : full }

    static var edge: CGFloat { 6 }
    /// How tall N cards' head is, the room for their names included; ROW: a name's height.
    static func height(_ n: Int, row: CGFloat) -> CGFloat { row + 2 + CGFloat(max(0, n - 1)) * row }

    var body: some View {
        let front = cards.first { $0.key == picked } ?? cards[0]
        let known = behind.filter { k in k != front.key && cards.contains { $0.key == k } }
        let order = known + cards.map(\.key).filter { $0 != front.key && !known.contains($0) }
        ZStack(alignment: .bottom) {
            Color.clear.contentShape(Rectangle()).onTapGesture(perform: close).accessibilityHidden(true)
            ForEach(Array(order.enumerated()), id: \.element) { i, k in
                if let c = cards.first(where: { $0.key == k }) {
                    Button { tap(k, order, front.key) } label: {
                        name(c.title, chevron: false)
                            .opacity(spread ? 1 : 0)
                            .frame(height: row)
                            .frame(height: row + 2, alignment: .top)
                            // on under the card before it, whose corners are round
                            .background(alignment: .top) { top(spread ? c.tint : c.edge).frame(height: row + 30) }
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .offset(y: -CGFloat(order.count - i) * (spread ? row : PlusDeck.edge))
                    .accessibilityHidden(!spread)
                    .accessibilityIdentifier(c.id)
                }
            }
            Button { if !spread { makeRoom() }; turn { spread.toggle() } } label: {
                name(front.title, chevron: cards.count > 1)
                    .frame(height: row + 2)
                    .background(alignment: .top) { top(front.tint) }
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .allowsHitTesting(cards.count > 1)
            .accessibilityLabel(front.title)
            .accessibilityHint(cards.count < 2 ? "" : spread ? "Hides the other types" : "Shows the other types")
            .accessibilityIdentifier("plus-title")
        }
        // the names' whole room; where there is less, what is written in the card comes first and the names rise
        // over what is above it
        .frame(minHeight: row + 2 + CGFloat(max(0, cards.count - 1)) * PlusDeck.edge, maxHeight: PlusDeck.height(cards.count, row: row))
        .layoutPriority(typeSize.isAccessibilitySize && !tight ? 1 : -1)
        .highPriorityGesture(pull ?? AnyGesture(DragGesture(minimumDistance: 10_000).map { _ in () }))
    }

    /// With the largest text or on a turned phone the names and the keyboard don't fit together.
    private func makeRoom() { if typeSize.isAccessibilitySize || tallness == .compact { hideKeyboard() } }
    private func turn(_ change: () -> Void) { withAnimation(.easeOut(duration: 0.28), change) }

    private func tap(_ k: K, _ order: [K], _ front: K) {
        if spread { keepKeyboard() }
        turn {
            guard spread else { makeRoom(); spread = true; return }
            behind = order.map { $0 == k ? front : $0 }
            picked = k
            spread = false
        }
    }

    private func name(_ t: String, chevron: Bool) -> some View {
        HStack(spacing: 6) {
            Text(t).font(.subheadline.weight(.bold)).lineLimit(1)
            if chevron { Image(systemName: "chevron.down").font(.caption2.weight(.bold)).rotationEffect(.degrees(spread ? 180 : 0)).accessibilityHidden(true) }
            Spacer(minLength: 0)
        }
        .foregroundStyle(.primary)
        .padding(.horizontal, 16)
    }

    private func top(_ tint: Color) -> some View {
        let shape = UnevenRoundedRectangle(topLeadingRadius: 26, topTrailingRadius: 26, style: .continuous)
        return shape.fill(tint)
            .overlay(alignment: .top) { shape.stroke(LinearGradient(colors: [Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? UIColor(white: 1, alpha: 0.16) : .clear }), .clear], startPoint: .top, endPoint: .bottom), lineWidth: 1) }
            .compositingGroup()
            .shadow(color: .black.opacity(0.2), radius: 1.5, y: -1)
    }
}

extension View {
    /// The card under a deck's head.
    func plusCard() -> some View {
        frame(maxWidth: .infinity, alignment: .top)
            .background(PlusColor.body)
            .clipShape(UnevenRoundedRectangle(bottomLeadingRadius: 26, bottomTrailingRadius: 26, style: .continuous))
            .background {
                // one thin shadow, and in the dark a light line, as the cards behind have
                UnevenRoundedRectangle(bottomLeadingRadius: 26, bottomTrailingRadius: 26, style: .continuous)
                    .fill(PlusColor.body).shadow(color: .black.opacity(0.18), radius: 10, y: 3)
            }
    }
}

/// Where a channel has no field of its own on screen (Town, an event): what asks for its field opens the
/// plus, and is asked again once the field is there. GROUP nil: nothing is watched.
struct PlusAsks: ViewModifier {
    @EnvironmentObject var model: AppModel
    let group: String?
    let open: (PlusKind) -> Void
    /// This screen is the one in front: another one may have the same channel's field.
    @State private var front = false
    /// The field is on its way: what is asked again is the field's.
    @State private var coming = false

    func body(content: Content) -> some View {
        content
            .onAppear { front = true }
            .onDisappear { front = false }
            .onChange(of: model.addHere) { _, a in
                guard let a, a.group == group, front, !coming else { return }
                model.addHere = nil
                switch a.choice {
                case .create(.todo): open(.todo)
                case .event: open(.event)
                case .meeting: open(.meeting)
                default: open(.message); again { model.addHere = a }
                }
            }
            .onChange(of: model.recordIn) { _, id in
                guard let id, id == group, front, !coming else { return }
                model.recordIn = nil
                open(.message); again { model.recordIn = id }
            }
            .onChange(of: group.flatMap { model.composerMention[$0] }) { _, pk in
                guard let pk, let group, front, !coming else { return }
                model.composerMention[group] = nil
                open(.message); again { model.composerMention[group] = pk }
            }
            // (the field takes the keyboard, and the wish, by itself)
            .onChange(of: model.focusComposer) { _, id in
                guard let id, id == group, front, !coming else { return }
                open(.message); again {}
            }
    }

    private func again(_ ask: @escaping () -> Void) {
        coming = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { ask() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { coming = false }
    }
}

/// The app's one field for a message in GROUP, in a card of the plus: text, pictures, files, voice, @ and #,
/// and the draft its field had. UPDATE: an event's update.
struct PlaceField: View {
    @EnvironmentObject var model: AppModel
    let group: String
    var update = false
    let sent: () -> Void

    var body: some View {
        let d = model.derive, g = model.group(group)
        let takes = d.webPage(g)?.takes ?? Set(WebPage.kinds)
        if update {
            Composer(group: group, placeholder: "What is new?", autoFocus: true, topic: Derive.announcement, draftKey: "c:" + group + ":" + Derive.announcement) { text, files, announce in
                model.post(text, in: group, attachments: files, announce: announce, topic: Derive.announcement)
                sent()
            }
        } else if takes.contains("message") {
            Composer(group: group, placeholder: "Message", canAnnounce: d.runsGroup(g), autoFocus: true, draftKey: "c:" + group) { text, files, announce in
                model.post(text, in: group, attachments: files, announce: announce)
                sent()
            }
        } else {
            // threads only: the first line is the thread's title, the rest its text
            Composer(group: group, placeholder: "Start a thread", autoFocus: true, draftKey: "c:" + group) { text, files, _ in
                let lines = text.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
                model.postThread(title: lines.first ?? text, text: lines.count > 1 ? lines[1] : "", in: group, attachments: files)
                sent()
            }
        }
    }
}

struct PlusSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.closeCard) private var dismiss
    @Environment(\.cardLock) private var lock
    /// Before a field of the card goes for another one (the address, the event's words): see `KeyboardKeeper`.
    @Environment(\.keepKeyboard) private var keep
    @Environment(\.verticalSizeClass) private var tallness
    @Environment(\.dynamicTypeSize) private var typeSize
    let then: (PlusNext) -> Void
    /// The channel the plus stands in (Town); nil: none.
    let channel: String?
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
    /// An event begins with the address of its web page (EV-122): read, it is shown before it is added;
    /// without one, or when nothing can be read there, it is filled in here.
    private enum EventStep { case address, found, fresh }
    @State private var step: EventStep
    @State private var address = ""
    @State private var details: EventDetails?
    /// The page read last, kept with an event filled in by hand.
    @State private var website = PlusDraft.page
    /// The page being read; another one, or none: its answer is not waited for any more.
    @State private var reading: UUID?
    /// What the page did not give, over what is filled in by hand.
    @State private var said: String?
    @FocusState private var typing: Bool
    @ScaledMetric(relativeTo: .body) private var low: CGFloat = 212
    @ScaledMetric(relativeTo: .body) private var high: CGFloat = 300
    @ScaledMetric(relativeTo: .body) private var found: CGFloat = 420
    @ScaledMetric(relativeTo: .body) private var asks: CGFloat = 186

    init(start s: PlusStart, then: @escaping (PlusNext) -> Void) {
        self.then = then
        channel = s.place
        _kind = State(initialValue: s.kind)
        let day = s.day == 0 ? Date.now : Date(timeIntervalSince1970: TimeInterval(s.day))
        _start = State(initialValue: MeetingFormSheet.start(on: day))
        // (words typed before are an event's name)
        _step = State(initialValue: PlusDraft.text.jsTrim().isEmpty ? .address : .fresh)
    }

    private var asksAddress: Bool { kind == .event && step == .address }
    private var shows: EventDetails? { kind == .event && step == .found ? details : nil }

    var body: some View {
        VStack(spacing: 0) {
            PlusDeck(cards: kinds.map { .init(key: $0, title: $0.title, tint: $0.tint, edge: $0.edge, id: "plus-kind-" + $0.rawValue) }, picked: $kind) { if !making { dismiss() } }
                .disabled(making)
            VStack(spacing: 0) { if let channel, kind == .message { message(channel) } else { VStack(spacing: 0) { form }.frame(maxHeight: tall) } }
                .plusCard()
        }
        .modifier(SaysPull())
        .onChange(of: making) { _, m in lock.wrappedValue = m }
        .onAppear {
            known = PlusSheet.people(model)
            forAnybody()
            if channel == nil || kind != .message { write() }
        }
        .onChange(of: text) { _, t in PlusDraft.keep(t, page: website); error = nil }
        .onChange(of: kind) { _, k in
            error = nil
            reading = nil
            if k == .event, step == .address, !words.isEmpty { step = .fresh }
            // a message goes to one person; what is for me or for anybody means nothing to it
            if k == .message, channel == nil { anybody = false; people = Array(people.prefix(1)) }
            if k != .message, channel != nil { forAnybody() }
            if k != .message || channel == nil { write() }
        }
        .sheet(isPresented: $picking) {
            PlusPeople(picked: people, several: kind != .message, elsewhere: { n in then(n); dismiss() }) { pick in
                people = pick
                if !pick.isEmpty { anybody = false }
            }
        }
    }

    /// The cursor in the card's first field (UI-143), once that field is there.
    private func write() {
        if PlusSheet.deaf { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { typing = true }
    }
    /// For the test of a field that never takes the cursor.
    private static let deaf = Set(ProcessInfo.processInfo.arguments).isSuperset(of: ["-demo", "-deaffield"])

    /// A guest writes in the channels they were let into, and makes nothing else.
    private var kinds: [PlusKind] { model.derive.amGuest ? [.message] : PlusKind.allCases }

    /// In a channel a to-do is for whoever takes it, until somebody is picked; a meeting never by itself.
    private func forAnybody() {
        guard channel != nil, people.isEmpty else { return }
        anybody = kind == .todo && mayGive
    }

    /// How tall a card is under its title; less where the keyboard leaves less: what is in it then scrolls.
    private var tall: CGFloat {
        if typeSize.isAccessibilitySize { return .infinity }
        // a turned phone: as tall as leaves the other cards their names
        if tallness == .compact { return 210 }
        if let d = shows { return d.picture == nil ? high : found }
        if asksAddress, reading == nil, error == nil { return asks }
        return kind == .meeting || kind == .event && step == .fresh ? high : low
    }

    /// A message in the channel the plus stands in, as tall as its field.
    private func message(_ id: String) -> some View {
        let to = model.group(id).map { model.townName($0) } ?? AppModel.townSquare
        return VStack(spacing: 6) {
            PlaceField(group: id) {
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                model.feedToEnd += 1
                dismiss()
            }
            Text("To \(to) · \(model.config.name)").font(.footnote).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 20).padding(.bottom, 8)
                .accessibilityIdentifier("plus-to")
        }
        .padding(.top, 8)
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var form: some View {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if asksAddress {
                        page
                    } else if let d = shows {
                        preview(d)
                    } else {
                        TextField(kind.words, text: $text, axis: .vertical).font(.title3).lineLimit(1...5)
                            .focused($typing)
                            .accessibilityIdentifier("plus-field")
                        if kind == .event, let said { Text(said).font(.footnote).foregroundStyle(.secondary).accessibilityIdentifier("plus-said") }
                        if kind == .event, !website.isEmpty { from(EventDetails.site(website)) }
                        if kind != .event { who }
                        when
                    }
                    if let error { Label(error, systemImage: "exclamationmark.circle").font(.footnote).foregroundStyle(.red) }
                    // the largest text: beside More… and the button it broke inside its words
                    if typeSize.isAccessibilitySize, !asksAddress || model.showsAll(model.tab) { footnote.fixedSize(horizontal: false, vertical: true) }
                }
                .padding(.horizontal, 16).padding(.top, 16)
            }
            .disabled(making)
            .scrollBounceBehavior(.basedOnSize)
            // (the address has its arrow beside it)
            if !asksAddress || model.showsAll(model.tab) { HStack(alignment: .center, spacing: 12) {
                if !typeSize.isAccessibilitySize { footnote.lineLimit(3) }
                Spacer(minLength: 0)
                if shows != nil {
                    Button("Edit details") { more() }.font(.subheadline).buttonStyle(.borderless).disabled(making).accessibilityIdentifier("plus-more")
                } else if kind == .meeting || kind == .event && !asksAddress {
                    Button("More…") { more() }.font(.subheadline).buttonStyle(.borderless).disabled(making).accessibilityIdentifier("plus-more")
                }
                if !asksAddress { addButton }
            }
            .padding(.horizontal, 16).padding(.vertical, 10) }
    }

    /// Who sees it, or what is missing; while all are shown, what is made belongs to the open one (UI-117).
    private var footnote: some View {
        Text((model.showsAll(model.tab) ? "In " + model.config.name + ". " : "") + note).font(.footnote).foregroundStyle(.secondary)
            .accessibilityIdentifier("plus-note")
    }

    private var addButton: some View {
        // a message's button is never off (UI-138): it says what is missing
        let on = ready || kind == .message
        return BusyButton {
            if asksAddress { await read(); return }
            if kind == .message, !ready {
                if words.isEmpty { typing = true } else { error = "Choose who it is for." }
                return
            }
            making = true; await make(); making = false
        } label: {
            Image(systemName: asksAddress ? "arrow.right" : "arrow.up").font(.body.weight(.bold)).foregroundStyle(on ? Theme.onAccent : Color.secondary)
                .frame(width: 44, height: 44)
                .background(on ? Theme.accent : Color(uiColor: .tertiarySystemFill), in: Circle())
        }
        .buttonStyle(.plain).disabled(!on)
        .accessibilityLabel(asksAddress ? "Next" : kind == .message ? "Send" : "Add").accessibilityIdentifier("plus-add")
    }

    // ---- an event from its web page -------------------------------------------------------------------

    @ViewBuilder private var page: some View {
        HStack(spacing: 8) {
            TextField("Paste the event's web address", text: $address).font(.body)
                .keyboardType(.URL).textContentType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                .submitLabel(.next)
                .focused($typing)
                // (never disabled while the page is read: that took the keyboard, and the card with it, down)
                .onChange(of: address) { _, _ in error = nil; reading = nil }
                // (Return takes the cursor from the field, and the keyboard with it: it is held meanwhile)
                .onSubmit { keep(); Task { await read() } }
                .accessibilityIdentifier("plus-url")
                .padding(.horizontal, 14).frame(minHeight: 48)
                .background(PlusColor.well, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            addButton
        }
        if reading != nil {
            HStack(spacing: 8) { ProgressView(); Text("Reading the page…").foregroundStyle(.secondary) }.font(.subheadline)
        }
        // EV-128: two ways, clearly apart
        HStack(spacing: 12) {
            VStack { Divider() }
            Text("or").font(.subheadline).foregroundStyle(.secondary)
            VStack { Divider() }
        }
        .accessibilityElement(children: .combine)
        Button { keep(); reading = nil; error = nil; step = .fresh; write() } label: {
            Label("Create a new event", systemImage: "plus").font(.body.weight(.semibold))
                .frame(maxWidth: .infinity, minHeight: 48).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(PlusColor.well, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .accessibilityIdentifier("plus-new-event")
    }

    /// What the page says, before it is added.
    private func preview(_ d: EventDetails) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if let p = d.picture {
                CachedImage(url: URL(string: p)) { phase in
                    if let img = phase.image {
                        Color.clear.frame(height: 130).frame(maxWidth: .infinity)
                            .overlay { img.resizable().scaledToFill() }
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                    }
                }
                .accessibilityHidden(true)
            }
            Text(d.title).font(.title3.weight(.semibold)).accessibilityIdentifier("plus-found")
            Text(d.whenLine).font(.subheadline)
            if !d.place.isEmpty { Text(d.place).font(.subheadline) }
            if !d.description.isEmpty { Text(d.description).font(.subheadline).foregroundStyle(.secondary).lineLimit(3) }
            if d.online { Text("This event is online. Add its link with Edit details.").font(.footnote).accessibilityIdentifier("plus-online") }
            from(d.site)
            seenBy
        }
    }

    private func from(_ site: String) -> some View {
        HStack {
            Text("From " + site).font(.footnote).foregroundStyle(.secondary).accessibilityIdentifier("plus-from")
            Spacer(minLength: 8)
            Button("Another page") {
                keep()
                details = nil; website = ""; said = nil; step = .address
                PlusDraft.keep(text)
                write()
            }
            .font(.footnote).buttonStyle(.borderless).accessibilityIdentifier("plus-another")
        }
    }

    private func read() async {
        guard asksAddress, reading == nil, let a = EventDetails.address(address) else { return }
        let mine = UUID()
        reading = mine
        error = nil
        let answer = await model.readEventPage(a)
        guard reading == mine else { return }
        reading = nil
        switch answer {
        case .success(let d):
            details = d
            website = d.url
            if d.dated { hideKeyboard(); said = nil; step = .found; return }
            text = d.title
            place = d.place
            byHand("The page gives no date. Choose one.")
        case .failure(let e) where e.code == "none":
            details = nil
            website = a
            byHand("No details found on this page. Fill them in here.")
        case .failure(let e): error = e.message
        }
    }

    private func byHand(_ why: String) {
        said = why
        keep()
        step = .fresh
        write()
    }

    // ---- whom it is for ----------------------------------------------------------------------------

    private var home: String { channel ?? generalId }
    private var mayGive: Bool { model.mayEditTodo(in: home) && !model.locked(home) }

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
        error = nil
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
            // (the largest text: the length under the time; beside it it was cut at the card's edge)
            let row = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(spacing: 4))
            row {
                DatePicker("Starts", selection: $start, displayedComponents: [.date, .hourAndMinute]).labelsHidden()
                if !typeSize.isAccessibilitySize { Spacer(minLength: 0) }
                Picker("How long", selection: $minutes) {
                    ForEach([15, 30, 45, 60, 90, 120, 180, 240, 480], id: \.self) { Text(Meetings.lengthLabel($0)).tag($0) }
                }
                .tint(.primary)
                .accessibilityIdentifier("plus-length")
            }
            TextField("Where? A place or a link", text: $place).font(.body)
                .textInputAutocapitalization(.sentences)
                .accessibilityIdentifier("plus-where")
            if kind == .event { seenBy } else if !VideoLink.ok(place) {
                Toggle("Video call", isOn: $video).tint(Theme.toggle).accessibilityIdentifier("plus-video")
            }
        }
    }

    private var seenBy: some View {
        // under each other with an accessibility text size: side by side the value was cut
        let row = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout())
        return row {
            Text("Who sees it").frame(maxWidth: typeSize.isAccessibilitySize ? nil : .infinity, alignment: .leading)
            Picker("Who sees it", selection: $sees) {
                ForEach(BelfryCore.Visibility.allCases, id: \.self) { v in Text(v.label).tag(v) }
            }
            .labelsHidden().tint(.primary).fixedSize()
        }
    }

    // ---- making it ---------------------------------------------------------------------------------

    private var words: String { text.jsTrim() }

    private var ready: Bool {
        if asksAddress { return reading == nil && EventDetails.address(address) != nil }
        if shows != nil { return true }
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
        let all = home == generalId ? "Every member of \(model.config.name)" : "Everybody who reads \(model.derive.label(home))"
        switch kind {
        case .todo:
            if let over = Actions.taskLimitLine(text) { return over }
            return anybody || !people.isEmpty ? all + " can see it." : "Only you can see it."
        case .event: return asksAddress ? "" : sees.hint + "."
        case .meeting:
            return anybody ? all + " can come." : people.isEmpty ? "Choose who it is with." : "They are invited, and get its chat."
        case .message: return people.isEmpty ? "Choose who it is for." : ""
        }
    }

    private func more() {
        if let d = shows {
            then(.eventForm(PlusSeed(title: d.title, start: start, minutes: minutes, sees: sees, details: d, website: website)))
            dismiss()
            return
        }
        let link = VideoLink.ok(place) ? place.jsTrim() : ""
        let seed = PlusSeed(title: words, start: start, minutes: minutes, people: people, place: link.isEmpty ? place.jsTrim() : "",
                            link: link, video: !link.isEmpty || video, sees: sees, details: kind == .event ? details : nil, website: kind == .event ? website : "")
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
                guard model.addTodo(words, in: home, due: noon) else { error = "Not added. Try again."; return }
            } else if people.isEmpty {
                let r = PersonalTodos.create(title: words, me: model.me, at: model.dms?.personalAt(after: nil) ?? .now, due: noon)
                guard await model.sendPersonal(r) else { error = "Not added. Try again."; return }
            } else {
                // each gets a to-do of their own; who has one is taken off, so a second try makes only the missing ones
                let count = people.count
                for p in people where model.addTodo(words, in: home, for: p, due: noon) { people.removeAll { $0 == p } }
                guard people.isEmpty else { error = "Not added for " + people.map { model.firstName($0) }.joined(separator: ", ") + ". Try again."; return }
                made(count > 1 ? "\(count) to-dos added" : "To-do added")
                return
            }
            made("To-do added")
        case .event:
            var f = EventForm(title: words)
            if let d = shows {
                f = d.form(sees: sees, here: TimeZone.current.identifier)
            } else {
                f.start = at
                f.end = at + minutes * 60
                f.tz = TimeZone.current.identifier
                f.location = link.isEmpty ? place.jsTrim() : ""
                f.online = link
                f.visibility = sees
                f.website = website
                f.description = details?.description ?? ""
            }
            let picture = details?.picture
            f.cover = await model.eventPageCover(picture)
            // its address from its name while that is free; else the belfry's own
            let slug = EventLinks.slugOf(f.title)
            if !slug.isEmpty, await model.slugCheck(slug, event: "")?.free == true { f.slug = slug }
            let (d, x) = await model.createEvent(f)
            if let d { then(.event(d)) }
            made(x ?? (picture != nil && f.cover == nil ? "Added, without the page's picture" : nil))
        case .meeting:
            var m = MeetingForm(topic: words, start: at)
            m.people = people
            m.minutes = minutes
            m.place = link.isEmpty ? place.jsTrim() : ""
            m.online = !link.isEmpty ? link : video ? Actions.jitsiLink(words) : ""
            m.tz = TimeZone.current.identifier
            let (d, x) = await model.createMeeting(m, named: [], channel: home)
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
