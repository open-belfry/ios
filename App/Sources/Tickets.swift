import AVFoundation
import BelfryCore
import SwiftUI
import VisionKit

// Tickets and check-in (SPEC 19.29, the belfry's contract of 2026-11-15):
// - my ticket: a full-screen QR (crisp, a white quiet zone in dark mode too) with my name, the
//   ticket, the event and its time, "Checked in at …"; the screen's brightness goes up while it
//   shows and back after. The code and its address are kept on the phone (offline first).
// - the check-in screen (hosts, co-hosts, stewards): the camera on top scanning without a tap
//   (the same code is ignored for 3 s), a result card for 2 s with a haptic, the counter, the
//   ticket holders to search and tap; list only when the camera is refused.
// - the card a scanned ticket link opens on the event screen for those who may check in.
// Nothing of a scanned text is shown: only a code shaped like a ticket's is sent.

enum Brightness {
    @MainActor static var screen: UIScreen? {
        (UIApplication.shared.connectedScenes.first { $0 is UIWindowScene } as? UIWindowScene)?.screen
    }
}

struct MyTicketView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    let e: CalEvent
    @State private var saved: CGFloat?

    var body: some View {
        let d = model.derive
        let v = model.viewer(e)
        let url = v?.ticketURL ?? v?.ticketCode.map { model.ticketURL(e, code: $0) }
        let checked = v?.checkedIn ?? d.checkIns(e.groupId)[model.me]
        NavigationStack {
            ScrollView {
                VStack(spacing: 24) {
                    if let url {
                        QRCodeImage(text: url, size: nil, maxWidth: 280, padding: 28, cornerRadius: 22, accessibilityLabel: "Your ticket's QR code")
                            .accessibilityIdentifier("ticket-qr")
                    }
                    if url != nil, let pass = model.walletURL(e) { AddToWallet(url: pass) }
                    VStack(spacing: 4) {
                        Text(myName).font(.title2.bold())
                        Text(ticketTitle(d, v)).font(.headline).foregroundStyle(.secondary)
                    }
                    .multilineTextAlignment(.center)
                    VStack(spacing: 4) {
                        Text(e.title).font(.headline)
                        Text(d.lineDay(e.start, now: .now) + " · " + d.lineWhen(e)).font(.subheadline).foregroundStyle(.secondary)
                        if let l = e.location, !l.isEmpty { Text(l).font(.subheadline).foregroundStyle(.secondary) }
                    }
                    .multilineTextAlignment(.center)
                    if let at = checked {
                        Label("Checked in at \(Format.time(at))", systemImage: "checkmark.circle.fill")
                            .font(.headline).foregroundStyle(.green)
                    } else {
                        Text("Show this at the door.").font(.subheadline).foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 32)
                .frame(maxWidth: .infinity)
            }
            .navigationTitle("Your ticket")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .onAppear(perform: brighten)
        .onDisappear(perform: restore)
        .onChange(of: phase) { _, p in if p == .active { brighten() } else { restore() } }
    }

    private var myName: String {
        let n = model.realName(model.me)
        return n.isEmpty ? model.name(model.me) : n
    }

    private func ticketTitle(_ d: Derive, _ v: EventViewer?) -> String {
        let held = v?.ticket ?? d.eventPeople(e).holders[model.me]
        return d.tickets(e).first { $0.d == held }?.title ?? "Ticket"
    }

    private func brighten() {
        guard let s = Brightness.screen else { return }
        if saved == nil { saved = s.brightness }
        s.brightness = 1
    }

    private func restore() {
        guard let s = Brightness.screen, let b = saved else { return }
        s.brightness = b
        saved = nil
    }
}

/// What a scan or a tap gave, shown for 2 s.
struct ScanCard: Equatable, Identifiable {
    enum Kind { case ok, already, bad }
    let id = UUID()
    let kind: Kind
    let title: String
    var detail: String? = nil

    var color: Color {
        switch kind {
        case .ok: return Color(red: 0.12, green: 0.48, blue: 0.2)
        case .already: return Color(red: 0.68, green: 0.36, blue: 0.0)
        case .bad: return Color(red: 0.7, green: 0.15, blue: 0.12)
        }
    }

    var symbol: String {
        switch kind {
        case .ok: return "checkmark.circle.fill"
        case .already: return "exclamationmark.triangle.fill"
        case .bad: return "xmark.octagon.fill"
        }
    }

    static func == (a: ScanCard, b: ScanCard) -> Bool { a.id == b.id }

    static func of(_ r: CheckInResult, undo: Bool = false) -> ScanCard {
        let p = r.person
        let who = p.name.isEmpty ? "Someone" : p.name
        if undo { return ScanCard(kind: .already, title: "\(who) · not checked in any more") }
        if r.already, let at = p.checkedIn { return ScanCard(kind: .already, title: "Already checked in at \(Format.time(at))", detail: who + (p.ticketTitle.isEmpty ? "" : " · " + p.ticketTitle)) }
        if r.signedUp { return ScanCard(kind: .ok, title: "\(who) · checked in", detail: "Signed up" + (p.ticketTitle.isEmpty ? "" : " · " + p.ticketTitle)) }
        let ticket = p.ticketTitle.isEmpty ? "" : " · " + p.ticketTitle
        return ScanCard(kind: .ok, title: "\(who)\(ticket) · checked in")
    }
}

struct ScanCardView: View {
    let card: ScanCard
    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: card.symbol).font(.title2)
            VStack(alignment: .leading, spacing: 2) {
                Text(card.title).font(.headline).fixedSize(horizontal: false, vertical: true)
                if let d = card.detail { Text(d).font(.subheadline).opacity(0.9) }
            }
            Spacer(minLength: 0)
        }
        .foregroundStyle(.white)
        .padding(14)
        .background(card.color, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.updatesFrequently)
    }
}

struct CheckInScreen: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let e: CalEvent
    @State private var query = ""
    @State private var card: ScanCard?
    @State private var lastText = ""
    @State private var lastAt = Date.distantPast
    @State private var camera: AVAuthorizationStatus = AVCaptureDevice.authorizationStatus(for: .video)
    @State private var busy = Set<String>()
    @State private var undo: Attendee?
    @State private var loadError: String?
    @State private var hideTask: Task<Void, Never>?
    /// A ticket of the parent event was shown: the question stands until it is answered.
    @State private var question: SignUpQuestion?

    var body: some View {
        let _ = model.version
        let list = model.attendees(e)
        let shown = filtered(list.people)
        NavigationStack {
            GeometryReader { geo in
                VStack(spacing: 0) {
                    if showsCamera {
                        cameraArea.frame(height: geo.size.height * 0.45).clipped()
                    }
                    counter(list)
                    Divider()
                    List {
                        if !showsCamera { cameraNote }
                        if let loadError {
                            Label(loadError, systemImage: "exclamationmark.circle").foregroundStyle(.red)
                        }
                        if list.people.isEmpty {
                            Text("Nobody holds a ticket yet.").foregroundStyle(.secondary)
                        }
                        ForEach(shown) { p in row(p) }
                    }
                    .listStyle(.plain)
                    .refreshable { loadError = await model.loadAttendees(e) }
                    // without the camera the result card shows over the list
                    .overlay(alignment: .top) {
                        if !showsCamera, let card { ScanCardView(card: card).padding(12).transition(.move(edge: .top).combined(with: .opacity)) }
                    }
                }
            }
            .navigationTitle("Check people in")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .searchable(text: $query, prompt: "Search ticket holders")
            .sheet(item: $question) { q in
                SignUpSheet(e: e, question: q) { x in
                    question = nil
                    UINotificationFeedbackGenerator().notificationOccurred(.success)
                    show(.signedUp(x, with: q.ask, model.lineDay(of: e)))
                }
            }
            .confirmationDialog("Undo check-in?", isPresented: Binding(get: { undo != nil }, set: { if !$0 { undo = nil } }), titleVisibility: .visible, presenting: undo) { p in
                Button("Undo check-in", role: .destructive) { run(p.pubkey, undo: true) }
            } message: { p in Text("\(displayName(p)) shows as not checked in.") }
        }
        .task {
            // the demo never asks (the system's question would stand over every later screenshot)
            if camera == .notDetermined && !model.isDemo {
                _ = await AVCaptureDevice.requestAccess(for: .video)
                camera = AVCaptureDevice.authorizationStatus(for: .video)
            }
            loadError = await model.loadAttendees(e)
        }
        .onAppear {
            if let a = model.demoAsk(model.launch.screen ?? "", e), model.isDemo {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { question = SignUpQuestion(ask: a, code: "demo") }
            }
            if model.launch.screen == "checkin" {
                let first = model.attendees(e).people.first { $0.checkedIn == nil } ?? model.attendees(e).people.first
                if let p = first { DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { run(p.pubkey, undo: false, keepCard: true) } }
            }
        }
    }

    // ---- the camera ----------------------------------------------------------------------------

    /// The camera, when the phone has one and Belfry may use it (the demo shows the place).
    private var showsCamera: Bool {
        if model.isDemo { return true }
        return camera == .authorized && DataScannerViewController.isSupported
    }

    private var cameraArea: some View {
        ZStack(alignment: .bottom) {
            if DataScannerViewController.isSupported && DataScannerViewController.isAvailable && camera == .authorized {
                QRScannerView { text in Task { @MainActor in scanned(text) } }
            } else {
                // the simulator / the demo: where the camera shows
                Color.black
                    .overlay {
                        VStack(spacing: 10) {
                            Image(systemName: "qrcode.viewfinder").font(.system(size: 56, weight: .light))
                            Text("Point the camera at a ticket").font(.subheadline)
                        }
                        .foregroundStyle(.white.opacity(0.7))
                    }
            }
            if let card {
                ScanCardView(card: card)
                    .padding(12)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .id(card.id)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Camera: scans tickets without a tap")
    }

    @ViewBuilder private var cameraNote: some View {
        if camera == .denied || camera == .restricted {
            Button {
                if let u = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(u) }
            } label: {
                Label("Turn on the camera in Settings to scan tickets", systemImage: "camera")
            }
        } else if !DataScannerViewController.isSupported {
            Label("This phone can’t scan here: check people in from the list.", systemImage: "camera")
                .foregroundStyle(.secondary)
        }
    }

    private func counter(_ list: AttendeeList) -> some View {
        let total = list.people.count
        let done = list.people.filter { $0.checkedIn != nil }.count
        return HStack(spacing: 12) {
            Text("\(done) of \(total) checked in").font(.headline).monospacedDigit()
            Spacer()
            ProgressView(value: Double(done), total: Double(max(1, total))).frame(width: 90)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .accessibilityElement(children: .combine)
    }

    private func row(_ p: Attendee) -> some View {
        Button {
            if p.checkedIn != nil { undo = p } else { run(p.pubkey, undo: false) }
        } label: {
            HStack(spacing: 12) {
                ApplicantFace(pubkey: p.pubkey, name: displayName(p), size: 36)
                VStack(alignment: .leading, spacing: 1) {
                    Text(displayName(p)).font(.body).foregroundStyle(.primary)
                    if !p.ticketTitle.isEmpty { Text(p.ticketTitle).font(.subheadline).foregroundStyle(.secondary) }
                }
                Spacer(minLength: 8)
                if busy.contains(p.pubkey) {
                    ProgressView()
                } else if let at = p.checkedIn {
                    HStack(spacing: 6) {
                        Text(Format.time(at)).font(.subheadline).foregroundStyle(.secondary).monospacedDigit()
                        Image(systemName: "checkmark.circle.fill").font(.title3).foregroundStyle(.green)
                    }
                } else {
                    Image(systemName: "circle").font(.title3).foregroundStyle(.tertiary)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(busy.contains(p.pubkey))
        .accessibilityLabel(displayName(p) + (p.checkedIn != nil ? ", checked in" : ", not checked in"))
        .accessibilityHint(p.checkedIn != nil ? "Undo the check-in" : "Check in")
    }

    private func displayName(_ p: Attendee) -> String { p.name.isEmpty ? model.name(p.pubkey) : p.name }

    private func filtered(_ people: [Attendee]) -> [Attendee] {
        let q = query.jsTrim().folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
        guard !q.isEmpty else { return people }
        return people.filter { p in
            let n = (displayName(p) + " " + p.ticketTitle).folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
            return n.contains(q)
        }
    }

    // ---- checking in ---------------------------------------------------------------------------

    private func scanned(_ text: String) {
        // the question about a ticket stands: the camera waits for its answer
        guard question == nil else { return }
        let now = Date()
        if text == lastText && now.timeIntervalSince(lastAt) < 3 { return }
        lastText = text
        lastAt = now
        guard let code = TicketScan.code(text) else {
            UINotificationFeedbackGenerator().notificationOccurred(.error)
            show(ScanCard(kind: .bad, title: "Not a ticket for this event"))
            return
        }
        Task {
            let r = await model.checkIn(e, code: code)
            if case .success(let x) = r, let ask = x.ask {
                UINotificationFeedbackGenerator().notificationOccurred(.warning)
                if question == nil { question = SignUpQuestion(ask: ask, code: code) }
                return
            }
            finish(r, undo: false)
        }
    }

    private func run(_ pk: String, undo: Bool, keepCard: Bool = false) {
        guard !busy.contains(pk) else { return }
        busy.insert(pk)
        Task {
            let r = await model.checkIn(e, pubkey: pk, undo: undo)
            busy.remove(pk)
            finish(r, undo: undo, keep: keepCard)
        }
    }

    private func finish(_ r: Result<CheckInResult, ApiError>, undo: Bool, keep: Bool = false) {
        switch r {
        case .success(let x):
            UINotificationFeedbackGenerator().notificationOccurred(x.already || undo ? .warning : .success)
            show(ScanCard.of(x, undo: undo), keep: keep)
        case .failure(let x):
            UINotificationFeedbackGenerator().notificationOccurred(.error)
            show(ScanCard(kind: .bad, title: x.code == "no_ticket" ? "Not a ticket for this event" : x.message), keep: keep)
        }
    }

    private func show(_ c: ScanCard, keep: Bool = false) {
        hideTask?.cancel()
        withAnimation(.snappy(duration: 0.2)) { card = c }
        guard !keep else { return }
        hideTask = Task {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            if !Task.isCancelled { withAnimation(.easeOut(duration: 0.25)) { if card?.id == c.id { card = nil } } }
        }
    }
}

/// A ticket link opened by someone who may check people in: a card on the event screen with who
/// it is and their state (asked with `peek`: nothing is recorded by opening a link), then Check in.
struct CheckInCard: View {
    @EnvironmentObject var model: AppModel
    let e: CalEvent
    let code: String
    let close: () -> Void
    @State private var result: CheckInResult?
    @State private var error: String?
    /// The answer to the peek: who and whether they are in, before anything is recorded.
    @State private var peeked = false
    /// The yes to signing up: one id for every try of it, never the peek's.
    @State private var yesId = UUID().uuidString.lowercased()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Label("A ticket for this event", systemImage: "ticket").font(.headline)
                Spacer()
                Button(action: close) { Image(systemName: "xmark").font(.body.weight(.semibold)) }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("Close")
            }
            if let ask = result?.ask {
                // a ticket of the parent event: which one, and the yes (EV-118)
                SignUpFacts(e: e, ask: ask, scannedAt: nil)
                if !ask.usedUp {
                    BusyButton { await signUp() } label: { Text("Sign up and check in").frame(maxWidth: .infinity) }
                        .buttonStyle(.brand).controlSize(.large)
                        .accessibilityIdentifier("signup-yes")
                }
            } else if let r = result {
                VStack(alignment: .leading, spacing: 2) {
                    Text(r.person.name.isEmpty ? model.name(r.person.pubkey) : r.person.name).font(.title3.bold())
                    if !r.person.ticketTitle.isEmpty { Text(r.person.ticketTitle).font(.subheadline).foregroundStyle(.secondary) }
                }
                if let at = r.person.checkedIn {
                    HStack {
                        Label(r.already ? "Already checked in at \(Format.time(at))" : "Checked in at \(Format.time(at))", systemImage: "checkmark.circle.fill")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(r.already ? Color.orange : Color.green)
                        Spacer()
                        BusyButton("Undo") { await go(undo: true) }.buttonStyle(.bordered).controlSize(.small)
                    }
                } else {
                    BusyButton { await go(undo: false) } label: { Text("Check in").frame(maxWidth: .infinity) }
                        .buttonStyle(.brand).controlSize(.large)
                }
            } else {
                if !peeked && error == nil { ProgressView().frame(maxWidth: .infinity) }
                BusyButton { await go(undo: false) } label: { Text("Check in").frame(maxWidth: .infinity) }
                    .buttonStyle(.brand).controlSize(.large)
                    .accessibilityIdentifier("checkin-card-button")
            }
            if let error { Label(error, systemImage: "exclamationmark.circle").font(.subheadline).foregroundStyle(.red) }
        }
        .padding(16)
        .glass(in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .padding(.horizontal, 12)
        .task(id: code) {
            // who it is, nothing recorded; an older belfry has no peek: the plain Check in stays
            switch await model.checkIn(e, code: code, peek: true) {
            case .success(let x): result = x
            case .failure(let x): if x.code == "no_ticket" { error = x.message }
            }
            peeked = true
        }
    }

    private func signUp() async {
        error = nil
        switch await model.checkIn(e, code: code, signUp: yesId) {
        case .success(let x):
            result = x
            UINotificationFeedbackGenerator().notificationOccurred(x.ask == nil ? .success : .warning)
        case .failure(let x):
            UINotificationFeedbackGenerator().notificationOccurred(.error)
            error = x.message
        }
    }

    private func go(undo: Bool) async {
        error = nil
        let r: Result<CheckInResult, ApiError>
        if undo, let pk = result?.person.pubkey {
            r = await model.checkIn(e, pubkey: pk, undo: true)
        } else {
            r = await model.checkIn(e, code: code)
        }
        switch r {
        case .success(let x):
            UINotificationFeedbackGenerator().notificationOccurred(x.already || undo ? .warning : .success)
            result = x
        case .failure(let x):
            UINotificationFeedbackGenerator().notificationOccurred(.error)
            error = x.message
        }
    }
}

// ---- a ticket of the parent event at the door (EV-118; boards events/checkin-parent, -pass-count,
// -used-up, -done; docs/checkin.md) ----------------------------------------------------------------

struct SignUpQuestion: Identifiable {
    let id = UUID()
    let ask: SignUpAsk
    let code: String
    let at = Int.now
    /// The yes: one id for every try of it.
    let yesId = UUID().uuidString.lowercased()
}

extension AppModel {
    /// "today", or the event's day, in the event's time zone.
    func lineDay(of e: CalEvent) -> String {
        var c = Calendar.current
        c.timeZone = e.saleZone
        let at = Date(timeIntervalSince1970: TimeInterval(e.start))
        if c.isDate(at, inSameDayAs: Date()) { return "today" }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_GB"); f.timeZone = e.saleZone; f.dateFormat = "EEE d MMM"
        return f.string(from: at)
    }
}

extension ScanCard {
    /// "Noor Haddad · checked in", "Signed up for today · 2-week pass"
    static func signedUp(_ r: CheckInResult, with ask: SignUpAsk, _ day: String) -> ScanCard {
        let who = r.person.name.isEmpty ? ask.person.name.isEmpty ? "Someone" : ask.person.name : r.person.name
        return ScanCard(kind: .ok, title: "\(who) · checked in", detail: "Signed up for \(day)" + (ask.ticketTitle.isEmpty ? "" : " · " + ask.ticketTitle))
    }
}

/// Who it is, which ticket they showed, what is left of it, and that they are not signed up here.
struct SignUpFacts: View {
    @EnvironmentObject var model: AppModel
    let e: CalEvent
    let ask: SignUpAsk
    /// When it was scanned; nil: opened from a link.
    let scannedAt: Int?

    var body: some View {
        let name = ask.person.name.isEmpty ? model.name(ask.person.pubkey) : ask.person.name
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                ApplicantFace(pubkey: ask.person.pubkey, name: name, size: 48)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 8) {
                        Text(name).font(.title3.bold())
                        if ask.test { Chip(text: "Test ticket", tint: .orange).accessibilityIdentifier("signup-test") }
                    }
                    if let scannedAt { Text("Ticket scanned \(Format.time(scannedAt))").font(.subheadline).foregroundStyle(.secondary) }
                }
            }
            .accessibilityElement(children: .combine)
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "ticket").font(.title3)
                VStack(alignment: .leading, spacing: 2) {
                    Text(ask.ticketTitle.isEmpty ? "A ticket" : ask.ticketTitle).font(.headline)
                    Text(from).font(.subheadline).foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("signup-ticket")
            if !chips.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(Array(chips.enumerated()), id: \.offset) { _, c in
                            HStack(spacing: 4) {
                                if c.used { Image(systemName: "checkmark").font(.caption.weight(.bold)) }
                                Text(c.day).font(.subheadline.weight(.semibold))
                            }
                            .padding(.horizontal, 10).frame(height: 30)
                            .foregroundStyle(c.used ? Color(uiColor: .systemBackground) : Color.primary)
                            .background(c.used ? Color.primary : Color(uiColor: .tertiarySystemFill), in: Capsule())
                            .accessibilityLabel(c.day + (c.used ? ", used" : ", this event"))
                        }
                    }
                }
            }
            Label(state, systemImage: ask.usedUp ? "xmark" : "clock").font(.subheadline).foregroundStyle(Color.doorWarning)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("signup-state")
            if ask.full && !ask.usedUp {
                Label("No places left. You can still let them in.", systemImage: "person.2.slash").font(.subheadline).foregroundStyle(Color.doorWarning)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// "Mill festival 2027 · 2 of 3 days used"
    private var from: String {
        [ask.eventTitle, ask.limit.map { "\(min(ask.used ?? 0, $0)) of \($0) \($0 == 1 ? "day" : "days") used" } ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private var state: String {
        if ask.usedUp {
            guard let n = ask.limit else { return "Nothing is left on this ticket. Ask them for another one." }
            return n == 1 ? "Its day is used. Ask them for another ticket." : "All \(n) days are used. Ask them for another ticket."
        }
        let day = model.lineDay(of: e)
        guard ask.limit != nil else { return "Not signed up for \(e.title) \(day == "today" ? "today" : "on " + day) yet." }
        return "Not signed up for \(day) yet." + (ask.lastDay ? " This uses the last day." : "")
    }

    /// The days it was used for, then this one.
    private var chips: [(day: String, used: Bool)] {
        guard ask.limit != nil else { return [] }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_GB"); f.timeZone = e.saleZone; f.dateFormat = "EEE d"
        func day(_ at: Int) -> String { f.string(from: Date(timeIntervalSince1970: TimeInterval(at))) }
        let used = ask.days.compactMap(\.start).sorted().map { (day($0), true) }
        return used + (ask.usedUp ? [] : [(day(e.start), false)])
    }
}

/// The question at the door: "Sign up and check in" or Cancel. Nothing is recorded before the yes.
struct SignUpSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let e: CalEvent
    let question: SignUpQuestion
    let done: (CheckInResult) -> Void
    /// The belfry's newer word, when the last day went meanwhile.
    @State private var newer: SignUpAsk?
    @State private var error: String?

    var body: some View {
        let ask = newer ?? question.ask
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                SignUpFacts(e: e, ask: ask, scannedAt: question.at)
                if let error { Label(error, systemImage: "exclamationmark.circle").font(.subheadline).foregroundStyle(.red).accessibilityIdentifier("signup-error") }
                VStack(spacing: 10) {
                    if !ask.usedUp {
                        BusyButton { await yes() } label: { Text("Sign up and check in").frame(maxWidth: .infinity) }
                            .buttonStyle(.brand).controlSize(.large)
                            .accessibilityIdentifier("signup-yes")
                    }
                    Button { dismiss() } label: { Text(ask.usedUp ? "Close" : "Cancel").frame(maxWidth: .infinity) }
                        .buttonStyle(.bordered).buttonBorderShape(.capsule).controlSize(.large).tint(.secondary).foregroundStyle(.primary)
                        .accessibilityIdentifier("signup-cancel")
                }
            }
            .padding(20).padding(.top, 12)
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .solidSheet()
    }

    private func yes() async {
        error = nil
        switch await model.checkIn(e, code: question.code, signUp: question.yesId) {
        case .success(let x):
            if let a = x.ask { newer = a; UINotificationFeedbackGenerator().notificationOccurred(.warning) } else { done(x) }
        case .failure(let x):
            UINotificationFeedbackGenerator().notificationOccurred(.error)
            error = x.message
        }
    }
}

private extension Color {
    /// The board's brown on a light sheet (orange was hard to read there), orange on a dark one.
    static let doorWarning = Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? .systemOrange : UIColor(red: 0.54, green: 0.29, blue: 0, alpha: 1) })
}
