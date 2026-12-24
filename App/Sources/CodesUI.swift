import BelfryCore
import SwiftUI

// Discount codes for an event (EV-73; docs/sales.md §18; SPEC 19.80; boards events/codes-* and
// events/code-* on the Events canvas). The hosts: the event's ⋯ (and its "For hosts" rows) →
// Discount codes, pushed: Active then Ended, New code (a sheet: a short task), a code's page
// pushed from its row (numbers, who used it, Pause / Resume, Delete asking first). The buyer: Buy
// on a ticket opens Your order (a sheet): how many, the code field (only when the event takes
// codes and the ticket isn't one the hosts approve), checked with /codes/check, the total before
// and after, Pay = the event's checkout page (on the belfry's own names) in the browser with
// `code=` and `count=` added; the website does the real checkout. The belfry's total is the truth; the phone shows
// what the code does.

// ---- a route to them (screenshots push the list and a code straight onto the place's stack) --------

/// The codes list (CODE nil) or one code of the event with this key (its d, coord or slug).
struct CodesRoute: Hashable {
    let event: String
    var code: String? = nil
}

struct CodesRouteView: View {
    @EnvironmentObject var model: AppModel
    let route: CodesRoute
    var body: some View {
        if let e = model.derive.eventByKey(route.event) {
            if let c = route.code { EventCodeScreen(e: e, code: c) } else { EventCodesScreen(e: e) }
        } else {
            ProgressView()
        }
    }
}

// ---- the list (boards events/codes-empty, -list) --------------------------------------------------

struct EventCodesScreen: View {
    @EnvironmentObject var model: AppModel
    let e: CalEvent
    @State private var error: String?
    @State private var creating = false
    @State private var open: String?
    @State private var loaded = false

    var body: some View {
        let list = model.codes(e)
        let active = (list ?? []).filter { !$0.ended }
        let ended = (list ?? []).filter(\.ended)
        List {
            Section {
                Label(hostsLine, systemImage: "lock")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            if let error {
                Section { Label(error, systemImage: "exclamationmark.circle").foregroundStyle(.red).font(.subheadline) }
            }
            if let list, list.isEmpty {
                Section {
                    ContentUnavailableView {
                        Label("No codes yet", systemImage: "tag")
                    } description: {
                        Text("Give a code to neighbours, volunteers or a partner group: a percentage or an amount off their tickets.")
                    } actions: {
                        Button("New code") { startNew() }.buttonStyle(.brand).accessibilityIdentifier("codes-new")
                    }
                }
            } else if list == nil && !loaded {
                Section { HStack { Spacer(); ProgressView(); Spacer() } }
            } else {
                Section {
                    ForEach(active) { c in row(c) }
                    Button { startNew() } label: { Label("New code", systemImage: "plus") }
                        .accessibilityIdentifier("codes-new")
                } header: { Text("Active · \(active.count)") }
                if !ended.isEmpty {
                    Section { ForEach(ended) { c in row(c) } } header: { Text("Ended · \(ended.count)") }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Discount codes")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                VStack(spacing: 0) {
                    Text("Discount codes").font(.headline)
                    Text(e.title).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                .accessibilityElement(children: .combine)
            }
        }
        .refreshable { error = await model.loadCodes(e) }
        .task {
            error = await model.loadCodes(e)
            loaded = true
            applyLaunch()
        }
        .navigationDestination(item: $open) { code in EventCodeScreen(e: e, code: code).overRoot() }
        .sheet(isPresented: $creating) {
            NewCodeSheet(e: e) { made in
                creating = false
                // the code opens once the sheet is down (board events/codes-new-saving)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { open = made.code }
            }
        }
    }

    /// "Only the hosts see these: Sam Rivera and Ana Silva."
    private var hostsLine: String {
        let d = model.derive
        let names = d.eventPeopleList(e).hosts.filter { d.eventRole(e, $0) != .steward }.map { model.name($0) }
        let shown = names.count <= 2 ? names.joined(separator: " and ") : names.dropLast().joined(separator: ", ") + " and " + (names.last ?? "")
        return "Only the hosts see these" + (names.isEmpty ? "." : ": " + shown + ".")
    }

    private func startNew() {
        hideKeyboard()
        creating = true
    }

    private func row(_ c: EventCode) -> some View {
        Button { open = c.code } label: {
            CodeRow(e: e, c: c)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("code-" + c.code)
    }

    private func applyLaunch() {
        let s = model.launch.screen ?? ""
        guard !model.launchCodesDone, s.hasPrefix("codes") else { return }
        model.launchCodesDone = true
        // codesdetail / codespaused / codesdelete: RootView pushes the code itself (CodesRoute)
        if s == "codesnew" || s == "codesnewtaken" { DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { creating = true } }
    }
}

/// One code: the code and its state, what it takes off and for which tickets, the limit it is
/// nearest with a bar.
struct CodeRow: View {
    @EnvironmentObject var model: AppModel
    let e: CalEvent
    let c: EventCode

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(c.code).font(.body.monospaced().weight(.semibold)).lineLimit(1).truncationMode(.middle)
                    Chip(text: c.stateWord, tint: CodeWords.tint(c))
                }
                Text(CodeWords.off(c, model.derive.tickets(e))).font(.subheadline).foregroundStyle(.secondary)
                if let limits = CodeWords.limits(c, e.saleZone) {
                    Text(limits).font(.footnote).foregroundStyle(.secondary)
                }
                if let f = c.limitFraction, !c.ended {
                    ProgressView(value: f).tint(f >= 0.8 ? Color.orange : Color.accentColor)
                        .accessibilityHidden(true)
                }
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary).padding(.top, 4)
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

/// The codes' words on the hosts' screens.
enum CodeWords {
    static func tint(_ c: EventCode) -> Color {
        switch c.closed {
        case nil: return .green
        case "paused": return .orange
        default: return .secondary
        }
    }

    /// "10% off · All tickets", "€15 off · Lunch, Supporter".
    static func off(_ c: EventCode, _ tickets: [Ticket]) -> String {
        c.offWords + " · " + which(c, tickets)
    }

    static func which(_ c: EventCode, _ tickets: [Ticket]) -> String {
        guard let chosen = c.tickets else { return "All tickets" }
        let names = chosen.map { d in tickets.first { $0.d == d }?.title ?? "another event’s ticket" }
        return names.isEmpty ? "No ticket" : names.joined(separator: ", ")
    }

    static func day(_ at: Int) -> String {
        Date(timeIntervalSince1970: TimeInterval(at)).formatted(.dateTime.day().month(.abbreviated))
    }

    static func money(_ c: EventCode, _ cents: Int) -> String { EventCodeMath.money(cents, c.currency ?? "EUR", short: true) }

    /// "7 of 30 tickets · until 10 Jan, 23:59", "€96 of €200 given", "Ended 30 Nov, 23:59".
    static func limits(_ c: EventCode, _ zone: TimeZone) -> String? {
        var parts = [String]()
        if let m = c.maxTickets { parts.append("\(c.usedTickets) of \(m) tickets") }
        if let m = c.maxValue { parts.append(money(c, c.usedValue) + " of " + money(c, m) + " given") }
        if let x = c.expiresAt { parts.append((c.closed == "expired" ? "Ended " : "until ") + SaleTime.dayTime(x, zone)) }
        if parts.isEmpty { parts.append(c.usedTickets == 1 ? "1 ticket so far" : "\(c.usedTickets) tickets so far") }
        return parts.joined(separator: " · ")
    }

    /// "24 days", "5 hours", "Ended".
    static func timeLeft(_ at: Int, now: Int) -> String {
        let s = at - now
        if s <= 0 { return "Ended" }
        if s < 86400 { let h = max(1, s / 3600); return h == 1 ? "1 hour" : "\(h) hours" }
        let d = (s + 86399) / 86400
        return d == 1 ? "1 day" : "\(d) days"
    }
}

// ---- a code (boards events/codes-detail, -paused, -delete) ---------------------------------------

struct EventCodeScreen: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let e: CalEvent
    let code: String
    @State private var error: String?
    @State private var asking = false
    /// The page's own load has ended (the uses' spinner shows only until then, and only when
    /// nothing is stored).
    @State private var loaded = false

    var body: some View {
        let detail = model.codeDetail(e, code)
        let c = detail?.code ?? model.codes(e)?.first(where: { $0.code == code })
        List {
            if let c {
                head(c)
                numbers(c)
                uses(c, detail?.uses)
                if let error { Section { Label(error, systemImage: "exclamationmark.circle").foregroundStyle(.red).font(.subheadline) } }
                if c.state != "deleted" { actions(c) }
            } else if let error {
                Section { Label(error, systemImage: "exclamationmark.circle").foregroundStyle(.red) }
            } else {
                Section { HStack { Spacer(); ProgressView(); Spacer() } }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Discount code")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { error = await model.loadCodeDetail(e, code) }
        .task {
            error = await model.loadCodeDetail(e, code)
            loaded = true
            if model.launch.screen == "codesdelete", !model.launchCodeDeleteDone {
                model.launchCodeDeleteDone = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { asking = true }
            }
        }
        .confirmationDialog("Delete \(code)?", isPresented: $asking, titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                guard let c else { return }
                Task { @MainActor in
                    if let x = await model.deleteCode(e, c) { error = x } else { dismiss() }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(deleteLine(c))
        }
    }

    private func deleteLine(_ c: EventCode?) -> String {
        let n = c?.orders ?? 0
        let kept = n == 0 ? "" : n == 1 ? " The order that used it keeps its price, and it stays in its receipt." :
            " The \(n) orders that used it keep their price, and it stays in their receipts."
        return "Nobody can use it any more." + kept + " To stop it for a while instead, pause it."
    }

    private func head(_ c: EventCode) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Text(c.code).font(.title2.monospaced().weight(.bold)).lineLimit(1).minimumScaleFactor(0.6)
                        .textSelection(.enabled)
                    Chip(text: c.stateWord, tint: CodeWords.tint(c))
                }
                Text(madeLine(c)).font(.subheadline).foregroundStyle(.secondary)
                if !c.note.isEmpty { Text(c.note).font(.subheadline) }
            }
            .padding(.vertical, 4)
            .accessibilityElement(children: .combine)
            CopyRow(text: c.code)
        }
    }

    private func madeLine(_ c: EventCode) -> String {
        let base = CodeWords.off(c, model.derive.tickets(e))
        return c.madeAt > 0 ? base + " · made " + CodeWords.day(c.madeAt) : base
    }

    /// Tickets, given, time left: rows (they grow with Dynamic Type) where the board has tiles.
    private func numbers(_ c: EventCode) -> some View {
        Section {
            LabeledContent("Tickets", value: c.maxTickets.map { "\(c.usedTickets) of \($0)" } ?? "\(c.usedTickets) · no limit")
            LabeledContent("Given", value: CodeWords.money(c, c.usedValue) + (c.maxValue.map { " of " + CodeWords.money(c, $0) } ?? " · no limit"))
            if let x = c.expiresAt {
                LabeledContent("Time left", value: CodeWords.timeLeft(x, now: .now) + " · until " + SaleTime.dayTime(x, e.saleZone))
            } else {
                LabeledContent("Time left", value: "No end")
            }
            if let f = c.limitFraction, !c.ended { ProgressView(value: f).accessibilityHidden(true) }
        }
    }

    @ViewBuilder private func uses(_ c: EventCode, _ uses: [EventCodeUse]?) -> some View {
        Section {
            if let uses, !uses.isEmpty {
                ForEach(Array(uses.enumerated()), id: \.offset) { _, u in useRow(u) }
            } else if uses != nil || c.orders == 0 {
                Text("Nobody has used it yet.").foregroundStyle(.secondary)
            } else if !loaded {
                HStack { Spacer(); ProgressView(); Spacer() }
            } else {
                // the load failed with nothing stored: its error shows under the numbers
                Text("Who used it can’t be shown just now.").foregroundStyle(.secondary)
            }
        } header: {
            Text(c.orders == 1 ? "Who used it · 1 order" : "Who used it · \(c.orders) orders")
        } footer: {
            if (uses ?? []).contains(where: \.held) || c.held > 0 {
                Text("A use waiting for payment is held, and given back if the order is cancelled or never paid.")
            }
        }
    }

    private func useRow(_ u: EventCodeUse) -> some View {
        HStack(spacing: 12) {
            Text(String(u.name.prefix(1)).uppercased())
                .font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                .frame(width: 32, height: 32)
                .background(Color.secondary.opacity(0.15), in: Circle())
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(u.name).font(.body)
                let n = u.tickets == 1 ? "1 ticket" : "\(u.tickets) tickets"
                Text(n + " · " + (u.held ? "waiting for payment" : CodeWords.day(u.at))).font(.footnote).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            if u.held { Chip(text: "held", tint: .orange) }
        }
        .accessibilityElement(children: .combine)
    }

    private func actions(_ c: EventCode) -> some View {
        Section {
            if c.state == "paused" {
                BusyButton { error = await model.setCodePaused(e, c, false) } label: { Label("Resume", systemImage: "play.circle") }
                    .accessibilityIdentifier("code-resume")
            } else if !c.ended {
                BusyButton { error = await model.setCodePaused(e, c, true) } label: { Label("Pause", systemImage: "pause.circle") }
                    .accessibilityIdentifier("code-pause")
            }
            Button(role: .destructive) { asking = true } label: { Label("Delete", systemImage: "trash") }
                .accessibilityIdentifier("code-delete")
        } footer: {
            if c.state == "paused" { Text("Buyers are told: This code is paused. Resume brings it back with its counts.") }
        }
    }
}

// ---- New code (boards events/codes-new, -new-saving) ----------------------------------------------

struct NewCodeSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let e: CalEvent
    let made: (EventCode) -> Void
    @State private var draft = EventCodeDraft()
    @State private var chosen = Set<String>()
    @State private var allTickets = true
    @State private var ends = false
    @State private var endDate = Date().addingTimeInterval(14 * 86400)
    @State private var saving = false
    @State private var codeError: String?
    @State private var error: String?
    /// One per form: a retry of the same form is the same code (docs/retries.md).
    @State private var clientId = UUID().uuidString.lowercased()
    @FocusState private var focus: Field?

    enum Field: Hashable { case code, value, maxTickets, maxValue }
    /// The event is on the phone's clock on the day the code ends.
    private var sameZone: Bool { e.saleZone.secondsFromGMT(for: endDate) == TimeZone.current.secondsFromGMT(for: endDate) }

    /// The event's tickets with a price, not by application (the code never applies to those).
    private var tickets: [Ticket] {
        model.derive.tickets(e).filter { !$0.implicit && !$0.closed && $0.price(now: .now).priced }
    }

    private var currency: String {
        tickets.first.map { $0.price(now: .now).currency }.flatMap { $0.isEmpty ? nil : $0 } ?? "EUR"
    }

    private var current: EventCodeDraft {
        var d = draft
        d.tickets = allTickets ? nil : tickets.map(\.d).filter { chosen.contains($0) }
        d.expiresAt = ends ? Int(endDate.timeIntervalSince1970) : nil
        return d
    }

    var body: some View {
        NavigationStack {
            Form {
                codeSection
                valueSection
                forSection
                limitsSection
                if let error { Section { Label(error, systemImage: "exclamationmark.circle").foregroundStyle(.red) } }
            }
            .disabled(saving)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    VStack(spacing: 0) {
                        Text("New code").font(.headline)
                        Text(e.title).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(saving) }
                ToolbarItem(placement: .confirmationAction) {
                    BusyButton { await create() } label: { Text(saving ? "Creating…" : "Create").bold() }
                        .disabled(!current.ready(now: .now))
                        .accessibilityIdentifier("code-create")
                }
            }
            .onAppear(perform: applyLaunch)
        }
        .interactiveDismissDisabled(saving || !draft.code.isEmpty || !draft.value.isEmpty)
        .solidSheet()
    }

    private var codeSection: some View {
        Section {
            HStack {
                TextField("Code", text: $draft.code)
                    .font(.body.monospaced())
                    .textInputAutocapitalization(.characters)
                    .autocorrectionDisabled()
                    .focused($focus, equals: .code)
                    .onChange(of: draft.code) { _, _ in codeError = nil }
                    .accessibilityIdentifier("code-field")
                Button("Make one") { draft.code = EventCodes.make(); codeError = nil }
                    .buttonStyle(.borderless)
            }
            if let p = codeError ?? draft.codeProblem {
                Text(p).font(.footnote).foregroundStyle(.red)
            }
        } header: { Text("Code") } footer: { Text("Buyers type it at checkout; capitals or not, it works.") }
    }

    private var valueSection: some View {
        Section {
            Picker("Off each ticket", selection: $draft.kind) {
                Text("Percentage").tag(EventCode.Kind.percent)
                Text("Amount").tag(EventCode.Kind.amount)
            }
            .pickerStyle(.segmented)
            HStack {
                if draft.kind == .amount && currency == "EUR" { Text("€").foregroundStyle(.secondary) }
                TextField(draft.kind == .percent ? "15" : "5", text: $draft.value)
                    .font(.body)
                    .keyboardType(draft.kind == .percent ? .numberPad : .decimalPad)
                    .focused($focus, equals: .value)
                    .accessibilityLabel(draft.kind == .percent ? "Percent off" : "Amount off")
                Text(draft.kind == .percent ? "%" : currency == "EUR" ? "" : currency).foregroundStyle(.secondary)
            }
        } header: { Text("Off each ticket") } footer: {
            if let p = preview { Text(p) }
        }
    }

    /// "Lunch €12 → €10.80 · Supporter €25 → €21.25" (the price as each ticket states it).
    private var preview: String? {
        guard let v = draft.parsedValue else { return nil }
        let shown = allTickets ? tickets : tickets.filter { chosen.contains($0.d) }
        let parts: [String] = shown.compactMap { t in
            let p = t.price(now: .now)
            guard let a = EventCodeMath.cents(p.amount) else { return nil }
            let after = a - EventCodeMath.off(draft.kind, v, amount: a)
            return t.title + " " + EventCodeMath.money(a, p.currency, short: true) + " → " + EventCodeMath.money(after, p.currency, short: true)
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private var forSection: some View {
        Section {
            Picker("For", selection: $allTickets) {
                Text("All tickets").tag(true)
                Text("Chosen tickets").tag(false)
            }
            .pickerStyle(.segmented)
            if !allTickets {
                ForEach(tickets) { t in
                    Toggle(isOn: Binding(get: { chosen.contains(t.d) }, set: { on in if on { chosen.insert(t.d) } else { chosen.remove(t.d) } })) {
                        LabeledContent(t.title, value: t.price(now: .now).line)
                    }
                    .tint(Theme.toggle)
                }
            }
        } header: { Text("For") }
    }

    private var limitsSection: some View {
        Section {
            LabeledContent {
                TextField("No limit", text: $draft.maxTickets).font(.body).keyboardType(.numberPad).multilineTextAlignment(.trailing)
                    .focused($focus, equals: .maxTickets)
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Tickets")
                    Text("The code stops after this many").font(.caption).foregroundStyle(.secondary)
                }
            }
            LabeledContent {
                TextField("No limit", text: $draft.maxValue).font(.body).keyboardType(.decimalPad).multilineTextAlignment(.trailing)
                    .focused($focus, equals: .maxValue)
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Total off")
                    Text("The most it gives away, all orders together").font(.caption).foregroundStyle(.secondary)
                }
            }
            Toggle(isOn: $ends) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Ends")
                    Text(sameZone ? "Date and time, your time zone" : "Date and time, the event’s time zone").font(.caption).foregroundStyle(.secondary)
                }
            }
            .tint(Theme.toggle)
            if ends {
                DatePicker("Ends", selection: $endDate, in: Date().addingTimeInterval(60)...Date().addingTimeInterval(5 * 365 * 86400),
                           displayedComponents: [.date, .hourAndMinute])
                    .labelsHidden()
                    // what is typed is what the code's row then says
                    .environment(\.timeZone, e.saleZone)
            }
        } header: { Text("Limits · optional") } footer: {
            Text("The first limit reached ends the code. One person may use it as often as they like within them.")
        }
    }

    private func create() async {
        hideKeyboard()
        saving = true
        defer { saving = false }
        error = nil
        switch await model.createCode(e, current, clientId: clientId) {
        case .success(let c):
            made(c)
        case .failure(let x):
            if x.code == "code_taken" || x.code == "invalid_code" {
                codeError = x.message
                focus = .code
            } else {
                error = x.message
            }
        }
    }

    /// Screenshots: codesnew (filled as the board), codesnewtaken (a code already used here).
    private func applyLaunch() {
        let s = model.launch.screen ?? ""
        guard ["codesnew", "codesnewtaken"].contains(s), draft.code.isEmpty else { return }
        draft.code = s == "codesnewtaken" ? "NEIGHBOUR10" : "MILLFRIENDS"
        draft.value = "15"
        draft.maxTickets = "20"
        ends = true
        // after the field's onChange has run
        if s == "codesnewtaken" { DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { codeError = EventCodes.hostErrors["code_taken"] } }
    }
}

// ---- Your order (boards events/code-checkout, -checking, -applied, -combine, -refusals) ----------

struct YourOrderSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    let e: CalEvent
    let t: Ticket
    /// The checkout page the belfry gave for this ticket (`checkout_url`); nil in the demo.
    let checkout: String?
    @State private var count = 1
    @State private var code = ""
    @State private var checking = false
    @State private var applied: CodeCheck?
    @State private var refusal: String?
    @State private var takesCodes: Bool?
    @FocusState private var codeFocused: Bool

    private var price: TicketPrice { t.price(now: .now) }
    private var currency: String { price.currency.isEmpty ? "EUR" : price.currency }
    private var stated: Int { EventCodeMath.cents(price.amount) ?? 0 }
    private var unitGross: Int { EventCodeMath.gross(stated, vat: price.vat, included: price.vatIncluded) }
    private var full: Int { unitGross * count }
    private var off: Int { applied.map { $0.offGross * $0.covered(count) } ?? 0 }
    private var total: Int { max(0, full - off) }
    private var maxCount: Int {
        // 1–20, the buyer's own ticket included (what the checkout page takes as `count`)
        let left = model.derive.eventPeople(e).placesLeft(t) ?? ApiEvent.maxCount
        return max(1, min(left, ApiEvent.maxCount))
    }
    /// No code field on a ticket the hosts approve (the lead, 16 Dec), nor while no code works.
    private var showsCode: Bool { !t.closed && takesCodes == true }

    var body: some View {
        NavigationStack {
            Form {
                ticketSection
                if showsCode { codeSection }
                totalSection
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    VStack(spacing: 0) {
                        Text("Your order").font(.headline)
                        Text(e.title).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
            .safeAreaInset(edge: .bottom) { payBar }
            .task { await loadTakesCodes() }
        }
        .presentationDetents([.large])
        .solidSheet()
    }

    private var ticketSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 2) {
                Text(t.title).font(.headline)
                Text(ticketLine).font(.subheadline).foregroundStyle(.secondary)
            }
            Stepper(value: $count, in: 1...maxCount) {
                Text(count == 1 ? "1 ticket" : "\(count) tickets").font(.body)
            }
            .sensoryFeedback(.selection, trigger: count)
            .accessibilityIdentifier("order-count")
        }
    }

    private var ticketLine: String {
        let d = model.derive
        var parts = [d.lineDay(e.start, now: .now) + " · " + d.lineWhen(e)]
        if let left = d.eventPeople(e).placesLeft(t) { parts.append("\(left) left") }
        return parts.joined(separator: " · ")
    }

    private var codeSection: some View {
        Section {
            if let a = applied {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(a.code).font(.body.monospaced().weight(.semibold))
                        Label(a.line(count: count), systemImage: "checkmark.seal.fill")
                            .font(.subheadline).foregroundStyle(.green)
                    }
                    Spacer(minLength: 0)
                    Button {
                        applied = nil
                        code = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill").font(.title3).foregroundStyle(.secondary)
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Remove the code")
                    .accessibilityIdentifier("order-code-remove")
                }
                .accessibilityElement(children: .contain)
            } else {
                HStack {
                    TextField("Discount code", text: $code)
                        .font(.body.monospaced())
                        .textInputAutocapitalization(.characters)
                        .autocorrectionDisabled()
                        .submitLabel(.done)
                        .focused($codeFocused)
                        .disabled(checking)
                        .onChange(of: code) { _, _ in refusal = nil }
                        .onSubmit { if !code.jsTrim().isEmpty { Task { await apply() } } }
                        .accessibilityIdentifier("order-code")
                    BusyButton { await apply() } label: { Text(checking ? "Checking…" : "Apply") }
                        .buttonStyle(.bordered)
                        .disabled(code.jsTrim().isEmpty)
                        .accessibilityIdentifier("order-apply")
                }
                if let refusal {
                    Label(refusal, systemImage: "exclamationmark.circle").font(.footnote).foregroundStyle(.red)
                        .accessibilityIdentifier("order-refusal")
                }
            }
        } header: { Text("Discount code") }
    }

    private var totalSection: some View {
        Section {
            LabeledContent {
                Text(money(full)).monospacedDigit()
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(t.title) × \(count)")
                    Text(eachLine).font(.caption).foregroundStyle(.secondary)
                }
            }
            if let a = applied, off > 0 {
                LabeledContent {
                    Text(money(-off)).monospacedDigit().foregroundStyle(.green)
                } label: {
                    Text(a.code + " · " + (a.kind == .percent ? "\(a.value)% off" : EventCodeMath.money(a.value, a.currency ?? currency, short: true) + " off"))
                }
            }
            LabeledContent {
                HStack(spacing: 6) {
                    if off > 0 { Text(money(full)).strikethrough().foregroundStyle(.secondary) }
                    Text(money(total)).fontWeight(.semibold)
                }
                .monospacedDigit()
            } label: { Text("Total").fontWeight(.semibold) }
        } header: { Text("Total") } footer: {
            Text("You pay on the community’s checkout page; the code goes with the order.")
        }
    }

    /// "€40 each, incl. 21% VAT".
    private var eachLine: String {
        money(unitGross) + " each" + (price.vat.isEmpty ? "" : ", incl. \(price.vat)% VAT")
    }

    private var payBar: some View {
        Button {
            hideKeyboard()
            guard let checkout, let u = ApiEvent.checkoutURL(checkout, code: applied?.code, count: count, domains: model.config.ownDomains) else { return }
            openURL(u)
        } label: {
            Label("Pay " + money(total), systemImage: "arrow.up.right")
                .labelStyle(TrailingIcon())
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.brand)
        .controlSize(.large)
        .disabled(checking)
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.bar)
        .accessibilityIdentifier("order-pay")
    }

    private func money(_ cents: Int) -> String { EventCodeMath.money(cents, currency) }

    private func loadTakesCodes() async {
        if takesCodes == nil, let cached = model.eventSales[e.d]?.codes ?? model.remoteEvents[e.link]?.event.codes { takesCodes = cached }
        takesCodes = await model.eventTakesCodes(e)
        applyLaunch()
    }

    private func apply() async {
        let typed = code.jsTrim()
        guard !typed.isEmpty, !checking else { return }
        hideKeyboard()
        checking = true
        defer { checking = false }
        refusal = nil
        switch await model.checkCode(e, t, code: typed, count: count) {
        case .success(let c):
            applied = c
            UINotificationFeedbackGenerator().notificationOccurred(.success)
        case .failure(let x):
            refusal = x.message
            UINotificationFeedbackGenerator().notificationOccurred(.error)
        }
    }

    /// Screenshots: checkoutcode (the field), checkoutcodeapplied, checkoutcodepaused (a refusal).
    private func applyLaunch() {
        let s = model.launch.screen ?? ""
        guard s.hasPrefix("checkoutcode"), code.isEmpty, applied == nil else { return }
        count = 2
        switch s {
        case "checkoutcodeapplied": code = "NEIGHBOUR10"
        case "checkoutcodepaused": code = "EARLYMILL"
        default: return
        }
        // after the field's onChange (which clears a refusal) has run
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { Task { await apply() } }
    }
}

/// "Pay €72.00 ↗": the title, then the icon.
struct TrailingIcon: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 6) { configuration.title; configuration.icon }
    }
}
