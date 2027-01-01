import BelfryCore
import PhotosUI
import SwiftUI

// Belfry events (SPEC 19.18) and the older sessions (19.8): pieces of the event screen (the
// one line, RSVP, tickets, applications, decide), the event form (make / edit, cover, all day, where, online + Jitsi, who sees it, who can
// come, the URL checked as typed), tickets, co-host link, All events.

// The event's screen is EventScreen.swift (SPEC 19.29); it replaced the event page sheet.

struct TicketRow: View {
    @EnvironmentObject var model: AppModel
    let e: CalEvent
    let t: Ticket
    let people: EventPeople
    let held: Bool
    let apply: () -> Void
    @State private var error: String?
    /// Buy opens Your order (board events/code-checkout): how many, a discount code, then the checkout.
    @State private var ordering = false
    var body: some View {
        let left = people.placesLeft(t)
        let guestBlocked = t.members && model.derive.amGuest
        // a priced ticket is asked for, never taken (board events/get-tickets)
        let price = t.price(now: .now)
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.derive.shownWords(t.title)).font(.subheadline.weight(.semibold))
                    let bits = [t.summary.isEmpty ? nil : t.summary, price.priced ? price.line : (t.closed || t.implicit ? nil : "Free"),
                                left.map { $0 == 0 ? "Full" : "\($0) left" }, t.members ? "Members only" : nil,
                                t.closed && !price.priced ? "By application" : nil].compactMap { $0 }
                    if !bits.isEmpty { Text(bits.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary) }
                    if price.priced, price.onSale, let until = price.lastMoment {
                        Text("This price until " + SaleTime.day(until, e.saleZone))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                if held {
                    Chip(text: "Yours", tint: .green)
                } else if guestBlocked {
                    Text("Members only").font(.caption).foregroundStyle(.secondary)
                } else if price.priced && (left ?? 1) > 0, let buy = model.checkoutPage(e, t) {
                    // sold through the belfry's checkout (can_pay + checkout_url on the belfry's own names, for
                    // members' events too: AppModel+Codes): its page in the system browser, never a web view here
                    // "Your order" stays as the step between Buy and the community's checkout page
                    // (the lead, 16 Dec), which then opens in the system browser
                    Button("Buy") { hideKeyboard(); ordering = true }.buttonStyle(.brand).controlSize(.small)
                        .accessibilityLabel("Buy \(t.title)")
                        .sheet(isPresented: $ordering) { YourOrderSheet(e: e, t: t, checkout: buy) }
                } else if price.priced && (left ?? 1) > 0 {
                    Button("Ask", action: apply).buttonStyle(.bordered).controlSize(.small).disabled(!price.onSale)
                        .accessibilityLabel(price.onSale ? "Ask for \(t.title)" : "\(t.title) is not on sale now")
                } else if t.closed || (left ?? 1) <= 0 {
                    Button((left ?? 1) <= 0 ? "Waitlist" : "Apply", action: apply).buttonStyle(.bordered).controlSize(.small)
                } else {
                    BusyButton("Take it") { error = await model.takeTicket(e, t) }.buttonStyle(.brand).controlSize(.small)
                }
            }
            if let error { Text(error).font(.caption).foregroundStyle(.red) }
        }
    }
}

/// An application (or a place on the waitlist), with the ticket's question.
struct ApplySheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let e: CalEvent
    let t: Ticket
    let full: Bool
    @State private var answer = ""
    @State private var error: String?
    @FocusState private var focused: Bool
    /// A priced ticket: asked for, paid to the hosts, theirs once the hosts confirm.
    private var price: TicketPrice { t.price(now: .now) }
    private var paying: Bool { price.priced && !full }
    var body: some View {
        NavigationStack {
            Form {
                if paying { Section { LabeledContent(t.title, value: price.line) } }
                Section {
                    Text(t.prompt.isEmpty ? (paying ? "A word for the hosts (optional)" : "Why would you like to come?") : t.prompt).font(.headline)
                    TextField("Your answer", text: $answer, axis: .vertical).lineLimit(3...8).font(.body)
                        .focused($focused)
                } footer: {
                    Text(full ? "This ticket is full: you join the waitlist and the hosts tell you."
                         : paying ? "You ask, you pay the hosts, and once they confirm your payment the place is yours."
                         : "The hosts read your answer and give you a place.")
                }
                if let error { Section { Label(error, systemImage: "exclamationmark.circle").foregroundStyle(.red) } }
            }
            .onAppear { focusSoon(model) { focused = true } }
            .navigationTitle(full ? "Join the waitlist" : paying ? "Ask for \(t.title)" : "Apply for \(t.title)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    BusyButton("Send") {
                        if let x = await model.applyTicket(e, t, answer: answer.jsTrim(), waitlist: full) { error = x } else { dismiss() }
                    }
                    // a priced ticket without a question: nothing has to be written
                    .disabled(answer.jsTrim().isEmpty && !(paying && !t.closed && t.prompt.isEmpty))
                }
            }
        }
        .presentationDetents([.medium])
        .solidSheet()
    }
}

/// One application: Approve and Decline share one lock.
struct DecideRow: View {
    @EnvironmentObject var model: AppModel
    let e: CalEvent
    let a: EventApplication
    let report: (String?) -> Void
    @State private var busy = false
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack { Avatar(pubkey: a.pubkey, size: 26); Text(model.name(a.pubkey)).font(.subheadline.weight(.semibold)); if busy { ProgressView().controlSize(.small) } }
            if !a.answer.isEmpty { Text(a.answer).font(.subheadline).foregroundStyle(.secondary) }
            HStack {
                Button("Approve") { go(true) }.buttonStyle(.brand)
                Button("Decline", role: .destructive) { go(false) }.buttonStyle(.bordered)
            }
            .controlSize(.small)
            .disabled(busy)
        }
    }
    func go(_ approve: Bool) {
        guard !busy else { return }
        busy = true
        Task {
            report(await model.decide(e, a.pubkey, approve: approve, ticket: a.ticket, application: a.ev))
            busy = false
        }
    }
}

struct CancelEventSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let e: CalEvent
    @State private var reason = ""
    @FocusState private var focused: Bool
    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("A line for the guests (optional)", text: $reason, axis: .vertical).lineLimit(2...5).font(.body)
                        .focused($focused)
                } footer: { Text("Everyone who answered sees that it is cancelled. You can reopen it.") }
            }
            .onAppear { focusSoon(model) { focused = true } }
            .navigationTitle("Cancel \(e.title)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Back") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    BusyButton("Cancel the event", role: .destructive) { model.setEventStatus(e, .cancelled, reason: reason.jsTrim()); dismiss() }
                }
            }
        }
        .presentationDetents([.medium])
        .solidSheet()
    }
}

/// Make or edit an event (SPEC 19.18): the URL is checked as it is typed.
struct EventFormSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let editing: CalEvent?
    let channel: String?
    let seed: PlusSeed?
    @State private var title = ""
    @State private var description = ""
    @State private var allDay = false
    @State private var start = Date().addingTimeInterval(86400)
    @State private var end = Date().addingTimeInterval(86400 + 7200)
    @State private var hasEnd = true
    @State private var location = ""
    @State private var online = ""
    @State private var website = ""
    @State private var visibility: BelfryCore.Visibility = .members
    @State private var byApplication = false
    @State private var prompt = ""
    @State private var slug = ""
    @State private var slugEdited = false
    @State private var slugState: SlugCheck?
    @State private var cover: String?
    @State private var coverItem: PhotosPickerItem?
    @State private var coverBusy = false
    @State private var error: String?
    @State private var loaded = false
    @State private var done = false
    /// The event as the form first showed it, and what would change (Save asks first: EV-65).
    @State private var before: EventForm?
    @State private var asking: EventSaveQuestion?
    @FocusState private var titleFocused: Bool
    /// The event's own page (EV-61): the one read already, and the one being read.
    @State private var readPage = ""
    @State private var reading = false
    @State private var pageSaid: String?
    /// The page's picture, until it is the event's cover.
    @State private var picture: String?
    /// The page's zone, while the times are the page's.
    @State private var zone: String?
    @State private var pageTimes: EventDetails?
    /// The page says the event is online (its link is never taken from there).
    @State private var pageOnline = false
    /// The page could not be asked: another try.
    @State private var again = false
    @State private var tries = 0

    /// DAY: a day of the calendar it is made for (its midnight).
    /// SEED: what the round plus held (More…).
    init(editing: CalEvent?, channel: String?, day: Date? = nil, seed: PlusSeed? = nil) {
        self.editing = editing; self.channel = channel; self.seed = seed
        if editing == nil, let s = seed {
            _title = State(initialValue: s.title)
            _slug = State(initialValue: EventLinks.slugOf(s.title))
            _start = State(initialValue: s.start)
            _end = State(initialValue: s.start.addingTimeInterval(TimeInterval(s.minutes * 60)))
            _location = State(initialValue: s.place)
            _online = State(initialValue: s.link)
            _visibility = State(initialValue: s.sees)
            _website = State(initialValue: s.website)
            _readPage = State(initialValue: s.website)
            if let d = s.details {
                _description = State(initialValue: d.description)
                _picture = State(initialValue: d.picture)
                _pageOnline = State(initialValue: d.online)
                if d.dated { fill(d) }
            }
        }
        if editing == nil, let day {
            let at = MeetingFormSheet.start(on: day)
            _start = State(initialValue: at)
            _end = State(initialValue: at.addingTimeInterval(7200))
        }
        // an event's times from the first frame: filled in later, its start read as moved by the
        // host and took the end with it ("the end follows the start" below)
        guard let e = editing else { return }
        let from = Date(timeIntervalSince1970: TimeInterval(e.start))
        _allDay = State(initialValue: e.allDay)
        _start = State(initialValue: from)
        _end = State(initialValue: e.end.map { Date(timeIntervalSince1970: TimeInterval($0)) } ?? from.addingTimeInterval(3600))
        _hasEnd = State(initialValue: e.end != nil)
    }

    /// The times and the place the plus read on the page (before the first frame: see above).
    private mutating func fill(_ d: EventDetails) {
        _location = State(initialValue: d.place)
        _allDay = State(initialValue: d.allDay)
        _zone = State(initialValue: d.zone)
        let from = d.allDay ? d.firstDay : d.start.map { Date(timeIntervalSince1970: TimeInterval($0)) }
        let to = d.allDay ? d.lastDay : d.end.map { Date(timeIntervalSince1970: TimeInterval($0)) }
        guard let from else { return }
        _start = State(initialValue: from)
        _end = State(initialValue: to ?? from.addingTimeInterval(d.allDay ? 0 : 7200))
        _hasEnd = State(initialValue: to != nil)
    }

    /// The page typed in the form of a new event is read once it rests; what is filled in already stays.
    private func readTyped() async {
        pageSaid = nil
        pageTimes = nil
        again = false
        if website != readPage { pageOnline = false }
        guard editing == nil, let a = EventDetails.address(website), website != readPage else { return }
        try? await Task.sleep(nanoseconds: 800_000_000)
        guard !Task.isCancelled else { return }
        reading = true
        let answer = await model.readEventPage(a)
        reading = false
        guard !Task.isCancelled else { return }
        switch answer {
        case .failure(let e):
            pageSaid = e.message
            if EventDetails.settled(e.code) { readPage = website } else { again = true }
        case .success(let d):
            readPage = website
            pageOnline = d.online
            if title.jsTrim().isEmpty { title = d.title }
            if description.jsTrim().isEmpty { description = d.description }
            if location.jsTrim().isEmpty { location = d.place }
            if cover == nil, coverItem == nil { picture = d.picture }
            pageSaid = d.dated ? "On the page: " + d.whenLine : "The page gives no date."
            pageTimes = d.dated ? d : nil
        }
    }

    /// The page's times, taken by a tap: the form can't tell its own first times from chosen ones.
    private func take(_ d: EventDetails) {
        pageTimes = nil
        pageSaid = nil
        zone = d.zone
        allDay = d.allDay
        let from = d.allDay ? d.firstDay : d.start.map { Date(timeIntervalSince1970: TimeInterval($0)) }
        let to = d.allDay ? d.lastDay : d.end.map { Date(timeIntervalSince1970: TimeInterval($0)) }
        guard let from else { return }
        start = from
        // after the start: "the end follows the start" moves it
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { hasEnd = to != nil; end = to ?? from.addingTimeInterval(d.allDay ? 0 : 7200) }
    }

    var body: some View {
        let places = model.derive.eventPlaces(channel ?? generalId).filter { location.isEmpty || $0.lowercased().hasPrefix(location.lowercased()) && $0 != location }.prefix(4)
        NavigationStack {
            Form {
                Section {
                    TextField("Title", text: $title).font(.body)
                        .focused($titleFocused)
                        .onChange(of: title) { _, t in if !slugEdited && editing == nil { slug = EventLinks.slugOf(t) } }
                    PhotosPicker(selection: $coverItem, matching: .images) {
                        HStack { Label(cover == nil ? "Add a cover" : "Change the cover", systemImage: "photo"); if coverBusy { ProgressView().controlSize(.small) } }
                    }
                }
                Section {
                    Toggle("All day", isOn: $allDay).tint(Theme.toggle)
                    DatePicker("Starts", selection: $start, displayedComponents: allDay ? [.date] : [.date, .hourAndMinute])
                        // the end follows the start: moved by as much, so the length stays
                        // (Xavier, 2026-11-22; a whole-day event keeps its number of days)
                        .onChange(of: start) { old, new in end = end.addingTimeInterval(new.timeIntervalSince(old)) }
                    Toggle("Ends", isOn: $hasEnd).tint(Theme.toggle)
                    if hasEnd { DatePicker("Ends", selection: $end, in: start..., displayedComponents: allDay ? [.date] : [.date, .hourAndMinute]) }
                }
                // the event's own site first (canvas Event form, evform-new)
                Section {
                    TextField("Event website (https://…)", text: $website).font(.body).keyboardType(.URL)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .accessibilityIdentifier("event-website-field")
                    if reading { HStack(spacing: 8) { ProgressView(); Text("Fetching event details…").foregroundStyle(.secondary) } }
                    if let pageSaid { Text(pageSaid).font(.subheadline).foregroundStyle(.secondary) }
                    if again { Button("Try again") { tries += 1 } }
                    if let d = pageTimes { Button("Use this date") { take(d) } }
                } header: { Text("Event website") } footer: { Text(editing == nil ? "Optional: the event's own page elsewhere. What is empty here is filled in from it." : "Optional: the event's own page elsewhere.") }
                Section("Where") {
                    TextField("A place", text: $location).font(.body)
                    ForEach(Array(places), id: \.self) { p in Button(p) { location = p } }
                    TextField("Online link (https://…)", text: $online).font(.body).keyboardType(.URL).textInputAutocapitalization(.never)
                    if pageOnline, online.jsTrim().isEmpty { Text("This event is online. Add its link here.").font(.footnote).foregroundStyle(.secondary) }
                    if online.isEmpty { Button("Make a Jitsi link") { online = Actions.jitsiLink(title.isEmpty ? "meeting" : title) } }
                }
                Section("About") { TextField("What happens (Markdown)", text: $description, axis: .vertical).lineLimit(3...10).font(.body) }
                Section {
                    Picker("Who sees it", selection: $visibility) {
                        ForEach(BelfryCore.Visibility.allCases, id: \.self) { v in Text(v.label).tag(v) }
                    }
                    Text(visibility.hint).font(.caption).foregroundStyle(.secondary)
                    if editing == nil {
                        Picker("Who can come", selection: $byApplication) { Text("Anyone").tag(false); Text("By application").tag(true) }
                        if byApplication { TextField("Why would you like to come?", text: $prompt, axis: .vertical).lineLimit(1...4).font(.body) }
                    }
                }
                Section {
                    HStack(spacing: 2) {
                        Text("…/events/").foregroundStyle(.secondary)
                        TextField("name", text: $slug).font(.body).textInputAutocapitalization(.never).autocorrectionDisabled()
                            .onChange(of: slug) { _, s in
                                let c = EventLinks.cleanSlug(s)
                                if c != s { slug = c }
                                slugEdited = true
                            }
                    }
                    if let st = slugState, !slug.isEmpty {
                        Text(st.free ? "Free" : st.problem ?? "Taken").font(.caption).foregroundStyle(st.free ? .green : .red)
                    }
                } header: { Text("Its address") }
                if let error { Section { Label(error, systemImage: "exclamationmark.circle").foregroundStyle(.red) } }
            }
            .navigationTitle(editing == nil ? "New event" : "Edit the event")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    BusyButton(editing == nil ? "Make" : "Save") { await save() }
                        .disabled(title.jsTrim().isEmpty || done || coverBusy || (slugState.map { !$0.free } ?? false) && !slug.isEmpty)
                }
            }
            .task(id: slug) {
                guard !slug.isEmpty else { slugState = nil; return }
                try? await Task.sleep(nanoseconds: 400_000_000)
                slugState = await model.slugCheck(slug, event: editing?.d ?? "")
            }
            .task(id: "\(tries) \(website)") { await readTyped() }
            .task(id: picture) {
                guard let p = picture, cover == nil else { return }
                coverBusy = true
                let c = await model.eventPageCover(p)
                if cover == nil, coverItem == nil { cover = c }
                coverBusy = false
            }
            .onChange(of: coverItem) { _, item in
                guard let item else { return }
                coverBusy = true
                Task {
                    if let data = try? await item.loadTransferable(type: Data.self), let jpeg = Images.jpeg(data, max: 1600) {
                        cover = await model.uploadImage(jpeg, name: "cover.jpg")
                    }
                    coverBusy = false
                }
            }
            .onAppear(perform: load)
            .sheet(item: $asking) { q in
                SaveEventChanges(question: q, going: editing?.going ?? 0) { tell in
                    guard let e = editing else { return nil }
                    let x = await model.editEvent(e, q.form, tell: tell ? q.changes : nil)
                    if x == nil { done = true; asking = nil; dismiss() }
                    return x
                }
            }
        }
    }

    func load() {
        guard !loaded else { return }
        loaded = true
        guard let e = editing else {
            if seed?.details == nil { focusSoon(model) { titleFocused = true } }
            return
        }
        title = e.fullTitle
        description = e.description
        location = e.location ?? ""
        online = e.links.first ?? ""
        website = e.website ?? ""
        visibility = e.visibility
        slug = e.slug ?? ""
        slugEdited = true
        cover = e.cover
        before = made()
        // screenshots and tests: another place typed, and Save tapped
        if model.launch.screen == "eventsave" {
            location = "The big hall"
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { Task { await save() } }
        }
    }

    /// The form as it would be saved.
    private func made() -> EventForm {
        var f = EventForm(title: title.jsTrim())
        f.description = description.jsTrim()
        f.allDay = allDay
        if allDay {
            f.startDate = AppModel.ymdFormatter.string(from: start)
            f.endDate = hasEnd ? AppModel.ymdFormatter.string(from: end) : nil
        } else {
            f.start = Int(start.timeIntervalSince1970)
            f.end = hasEnd ? Int(end.timeIntervalSince1970) : nil
        }
        f.tz = zone ?? TimeZone.current.identifier
        f.location = location
        f.online = online
        f.website = website
        f.visibility = visibility
        f.slug = slug
        f.cover = cover
        if editing == nil && byApplication { f.applicationPrompt = prompt.jsTrim() }
        return f
    }

    func save() async {
        error = nil
        let f = made()
        if let e = editing {
            let changes = EventChanges(from: before ?? f, to: f, zone: e.saleZone, page: EventLinks.url(domain: model.config.domain, link: "").replacingOccurrences(of: "https://", with: ""))
            // nothing changed: nothing is written, nobody is told
            if changes.isEmpty { done = true; dismiss(); return }
            hideKeyboard()
            asking = EventSaveQuestion(form: f, changes: changes, zone: e.allDay && f.allDay ? nil : e.saleZone)
        } else {
            let (d, x) = await model.createEvent(f)
            done = true
            if seed != nil, d != nil { PlusDraft.keep("") }
            // (from the plus the event opens, as one made there does)
            if seed == nil, let channel, let d {
                model.composerPrefill[channel] = EventLinks.url(domain: model.config.domain, link: slug.isEmpty ? d : slug)
            }
            if let x { error = x; return }
            dismiss()
            if channel == nil || seed != nil, let d { DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { model.openEvent = d } }
        }
    }
}

/// The event's ticket types (Xavier, 2026-12-04): a list of them, a tap pushes the ticket's details,
/// Edit there opens the form; delete by swiping a row left or with "Delete Ticket" on its page.
struct TicketsSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let e: CalEvent
    /// Screenshots: the ticket pushed at once, and its form opened.
    var openTicket: String? = nil
    var openEdit = false
    @State private var path: [String] = []
    @State private var adding: TicketForm?
    @State private var deleting: Ticket?
    var body: some View {
        let list = model.derive.tickets(e).filter { !$0.implicit }
        let people = model.derive.eventPeople(e)
        NavigationStack(path: $path) {
            List {
                if list.isEmpty {
                    Text("No tickets yet: anyone answers with an RSVP.").foregroundStyle(.secondary)
                }
                Section {
                    ForEach(list) { t in
                        NavigationLink(value: t.id) { TicketListRow(t: t, taken: people.taken(t.d)) }
                            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                Button(role: .destructive) { deleting = t } label: { Label("Delete", systemImage: "trash") }
                            }
                    }
                }
            }
            .navigationTitle("Tickets")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
                ToolbarItem(placement: .primaryAction) {
                    Button { var f = TicketForm(title: ""); f.position = list.count + 1; adding = f } label: { Image(systemName: "plus") }
                        .accessibilityLabel("Add a ticket")
                }
            }
            .navigationDestination(for: String.self) { id in TicketDetailScreen(e: e, id: id, openEdit: openEdit && id == openTicket) }
            .sheet(item: Binding(get: { adding.map { TicketKey(form: $0) } }, set: { adding = $0?.form })) { k in TicketFormSheet(e: e, form: k.form) }
            .confirmationDialog(deleting.map { "Delete \($0.title)?" } ?? "", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible) {
                Button("Delete Ticket", role: .destructive) { if let t = deleting { model.deleteTicket(t) }; deleting = nil }
            } message: {
                Text(deletingMessage(people))
            }
        }
        .onAppear { if let openTicket, path.isEmpty { path = [openTicket] } }
    }

    private func deletingMessage(_ people: EventPeople) -> String {
        guard let t = deleting else { return "" }
        let n = people.taken(t.d)
        return n == 0 ? "Nobody has this ticket yet." : "\(n) \(n == 1 ? "person has" : "people have") this ticket."
    }
}

/// A ticket in the list: its name, then price · places · how to get it.
struct TicketListRow: View {
    @EnvironmentObject var model: AppModel
    let t: Ticket
    let taken: Int
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(model.derive.shownWords(t.title)).font(.body)
            Text(TicketListRow.line(t, taken: taken)).font(.subheadline).foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
    }

    static func line(_ t: Ticket, taken: Int) -> String {
        var parts = [t.price(now: .now).line]
        if let q = t.quantity { parts.append("\(taken) of \(q) taken") } else if taken > 0 { parts.append("\(taken) taken") }
        if t.closed { parts.append("By application") }
        if t.members { parts.append("Members only") }
        return parts.joined(separator: " · ")
    }
}

/// One ticket type, read only: every field with its label; Edit opens the form.
struct TicketDetailScreen: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let e: CalEvent
    let id: String
    var openEdit = false
    @State private var editing: TicketForm?
    @State private var confirmDelete = false
    @State private var opened = false
    var body: some View {
        let ticket = model.derive.tickets(e).first { $0.id == id && !$0.implicit }
        Group {
            if let t = ticket {
                let price = t.price(now: .now)
                let taken = model.derive.eventPeople(e).taken(t.d)
                List {
                    Section {
                        LabeledContent("Name", value: t.title)
                        LabeledContent("Price", value: price.line)
                        if !price.vat.isEmpty, !price.amount.isEmpty {
                            LabeledContent("VAT", value: "\(price.vat)%" + (price.vatIncluded ? " included" : " on top"))
                        }
                        LabeledContent("Places", value: t.quantity.map(String.init) ?? "No limit")
                        LabeledContent("Taken", value: String(taken))
                    }
                    if !t.summary.isEmpty {
                        Section("Description") { Text(t.summary) }
                    }
                    Section {
                        LabeledContent("Needs an application", value: t.closed ? "Yes" : "No")
                        if t.closed && !t.prompt.isEmpty {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("Question").font(.subheadline).foregroundStyle(.secondary)
                                Text(t.prompt)
                            }
                        }
                        LabeledContent("Members only", value: t.members ? "Yes" : "No")
                    } header: { Text("Who can get it") } footer: {
                        if price.priced { Text("A priced ticket is asked for: people pay the hosts, and the place is theirs once a host confirms the payment.") }
                    }
                    Section {
                        Button("Delete Ticket", role: .destructive) { confirmDelete = true }
                    }
                }
                .navigationTitle(t.title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .primaryAction) { Button("Edit") { editing = TicketForm(t) } } }
                .sheet(item: Binding(get: { editing.map { TicketKey(form: $0) } }, set: { editing = $0?.form })) { k in TicketFormSheet(e: e, form: k.form) }
                .confirmationDialog("Delete \(t.title)?", isPresented: $confirmDelete, titleVisibility: .visible) {
                    Button("Delete Ticket", role: .destructive) { model.deleteTicket(t); dismiss() }
                } message: {
                    Text(taken == 0 ? "Nobody has this ticket yet." : "\(taken) \(taken == 1 ? "person has" : "people have") this ticket.")
                }
                .onAppear {
                    if openEdit, !opened { opened = true; DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { editing = TicketForm(t) } }
                }
            } else {
                ContentUnavailableView("Ticket deleted", systemImage: "ticket")
            }
        }
    }
}

struct TicketKey: Identifiable { let form: TicketForm; var id: String { form.id ?? "new" } }

/// New / edit a ticket type: each field with its label, the price with its currency and VAT.
struct TicketFormSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let e: CalEvent
    @State var form: TicketForm
    @FocusState private var nameFocused: Bool
    static let currencies: [(String, String)] = [("EUR", "Euro (€)"), ("USD", "US dollar"), ("GBP", "Pound (£)"), ("CHF", "Swiss franc"), ("HOUR", "Hours")]
    var body: some View {
        let check = form.priceCheck
        NavigationStack {
            Form {
                Section {
                    LabeledContent("Name") {
                        TextField("Required", text: $form.title).multilineTextAlignment(.trailing).font(.body).focused($nameFocused)
                    }
                    field("Places", "No limit", $form.quantity).keyboardType(.numberPad)
                }
                Section("Description") {
                    TextField("What the ticket gives", text: $form.summary, axis: .vertical).lineLimit(2...5).font(.body)
                }
                Section {
                    field("Price", "Free", $form.price).keyboardType(.decimalPad)
                    Picker("Currency", selection: $form.currency) {
                        ForEach(currencyChoices, id: \.0) { c in Text(c.1).tag(c.0) }
                    }
                    if form.currency.count == 3, form.currency.allSatisfy(\.isUppercase) {
                        field("VAT %", "None", $form.vat).keyboardType(.decimalPad)
                        if !form.vat.jsTrim().isEmpty { Toggle("VAT included in the price", isOn: $form.vatIncluded).tint(Theme.toggle) }
                    }
                } header: { Text("Price") } footer: {
                    if check == .invalid { Text("Write the price as a number, like 50 or 15.50.").foregroundStyle(.red) }
                    else if !form.vatValid { Text("Write the VAT as a number, like 21.").foregroundStyle(.red) }
                    else if check == .free { Text("Leave the price empty for a free ticket.") }
                    else { Text("People ask for a priced ticket and pay the hosts; the place is theirs once a host confirms the payment.") }
                }
                Section("Who can get it") {
                    Toggle("Needs an application", isOn: $form.closed).tint(Theme.toggle)
                    if form.closed {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Question").font(.subheadline).foregroundStyle(.secondary)
                            TextField("Why would you like to come?", text: $form.prompt, axis: .vertical).lineLimit(1...4).font(.body)
                        }
                    }
                    Toggle("Members only", isOn: $form.members).tint(Theme.toggle)
                }
            }
            .onAppear { focusSoon(model, when: form.id == nil) { nameFocused = true } }
            .navigationTitle(form.id == nil ? "New Ticket" : "Edit Ticket")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    BusyButton("Save") { model.saveTicket(e, form); dismiss() }
                        .disabled(form.title.jsTrim().isEmpty || check == .invalid || !form.vatValid)
                }
            }
        }
        .solidSheet()
    }

    /// The currencies offered, with the ticket's own label kept when it is none of them.
    private var currencyChoices: [(String, String)] {
        Self.currencies.contains { $0.0 == form.currency } ? Self.currencies : Self.currencies + [(form.currency, form.currency)]
    }

    private func field(_ label: String, _ prompt: String, _ text: Binding<String>) -> some View {
        LabeledContent(label) {
            TextField(prompt, text: text).multilineTextAlignment(.trailing).font(.body)
        }
    }
}

/// Events of one channel, as a sheet (from a channel's pull-down).
struct EventsList: View {
    @Environment(\.dismiss) private var dismiss
    let channel: String?
    var body: some View {
        NavigationStack {
            EventsScreen(channel: channel, sheet: true)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }
}

/// Events (the drawer's Upcoming events): an open screen like a channel: ☰, "Events", ＋; the
/// Upcoming / Mine / Hosting / Past picker under the bar, then the events edge to edge; a tap
/// pushes the event's page.
struct EventsScreen: View {
    @EnvironmentObject var model: AppModel
    var channel: String? = nil
    var sheet = false
    @State private var tab: EventsTab = .upcoming
    @State private var make = false

    var body: some View {
        let _ = model.version
        let d = model.derive
        let list = d.eventsIn(tab, now: .now, channel: channel)
        List {
            if list.isEmpty {
                ContentUnavailableView(tab.label, systemImage: "calendar", description: Text(tab.empty))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            }
            ForEach(list) { e in
                NavigationLink(value: EventRoute(key: e.coord)) { EventRow(e: e) }
            }
        }
        .listStyle(.plain)
        .safeAreaInset(edge: .top, spacing: 0) {
            Picker("Show", selection: $tab) {
                ForEach(EventsTab.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 16).padding(.vertical, 8)
            .background(.bar)
        }
        // on the drawer's screen the main stack shows the event; in a sheet, its own stack
        .modifier(EventDestination(on: sheet))
        .navigationTitle(channel.flatMap { model.group($0)?.name }.map { "Events in \($0)" } ?? "Events")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !sheet { ToolbarItem(placement: .topBarLeading) { AllChannelsButton() } }
            if !d.amGuest {
                ToolbarItem(placement: .topBarTrailing) { Button { make = true } label: { Image(systemName: "plus") }.accessibilityLabel("New event") }
            }
        }
        .sheet(isPresented: $make) { EventFormSheet(editing: nil, channel: channel) }
    }
}

struct EventDestination: ViewModifier {
    let on: Bool
    func body(content: Content) -> some View {
        if on { content.navigationDestination(for: EventRoute.self) { r in EventScreen(key: r.key, ticket: r.ticket, focus: r.focus) } } else { content }
    }
}

struct EventRow: View {
    @EnvironmentObject var model: AppModel
    let e: CalEvent

    /// "Meeting · Going · 4 people" / "Going · 12 going".
    func rowLine(_ d: Derive) -> String {
        var parts = [String]()
        if e.meeting { parts.append("Meeting") }
        if let s = d.stateLabel(e) { parts.append(s) }
        if e.meeting {
            let n = d.meetingCount(e)
            parts.append(n == 1 ? "1 person" : "\(n) people")
        } else if e.going > 0 {
            parts.append("\(e.going) going")
        }
        return parts.joined(separator: " · ")
    }
    var body: some View {
        let d = model.derive
        HStack(spacing: 10) {
            if let c = e.cover, let u = URL(string: c), c.hasPrefix("https://") {
                CachedImage(url: u) { $0.resizable().scaledToFill() } placeholder: { DateChip(at: e.start) }
                    .frame(width: 44, height: 44).clipShape(RoundedRectangle(cornerRadius: 8))
            } else {
                DateChip(at: e.start)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(e.title).font(.subheadline.weight(.semibold)).lineLimit(2)
                Text(d.lineDay(e.start, now: .now) + " · " + d.lineWhen(e)).font(.caption).foregroundStyle(.secondary)
                HStack(spacing: 6) {
                    if e.status == .cancelled { Chip(text: "Cancelled", tint: .red) }
                    Text(rowLine(d)).font(.caption2).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
        }
    }
}

struct EventSaveQuestion: Identifiable {
    let id = UUID()
    let form: EventForm
    let changes: EventChanges
    /// The zone the hours are in; nil: no hours.
    let zone: TimeZone?
}

/// "Save changes?" (EV-65, Event form canvas evform-edit-confirm; the web's words): what changed,
/// and "Tell the N people going" when there are any: on when the date, the time, the place or the
/// Join online link changed, off for the rest.
struct SaveEventChanges: View {
    @Environment(\.dismiss) private var dismiss
    let question: EventSaveQuestion
    let going: Int
    /// Saves; TELL: the people going are told. What went wrong, or nil.
    let save: (Bool) async -> String?
    @State private var tell: Bool
    @State private var error: String?

    init(question: EventSaveQuestion, going: Int, save: @escaping (Bool) async -> String?) {
        self.question = question; self.going = going; self.save = save
        _tell = State(initialValue: question.changes.tell)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    ForEach(Array(question.changes.lines.enumerated()), id: \.offset) { _, l in Text(l) }
                } footer: {
                    if let z = question.zone, question.changes.changed.contains("time"), z.secondsFromGMT(for: Date()) != TimeZone.current.secondsFromGMT(for: Date()) {
                        Text("Hours are in the event’s time zone (\(z.identifier.split(separator: "/").last.map { $0.replacingOccurrences(of: "_", with: " ") } ?? z.identifier)).")
                    }
                }
                if going > 0 {
                    Section {
                        Toggle(isOn: $tell) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Tell the \(going) \(going == 1 ? "person" : "people") going")
                                Text("A line in the event’s chat and an e-mail.").font(.footnote).foregroundStyle(.secondary)
                            }
                        }
                        .tint(Theme.toggle)
                        .accessibilityIdentifier("event-tell")
                    }
                }
                if let error { Section { Label(error, systemImage: "exclamationmark.circle").foregroundStyle(.red) } }
            }
            .navigationTitle("Save changes?")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    BusyButton("Save changes") { error = await save(tell && going > 0) }
                        .accessibilityIdentifier("event-save-changes")
                }
            }
        }
        .presentationDetents([.medium, .large])
        .solidSheet() // over the form: its rows showed through
    }
}
