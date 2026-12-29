import SwiftUI
import BelfryCore

// Applications to an event, with their answers, for the event's hosts (Xavier, 23 Dec, through the
// lead; the server's docs/event-applications.md; the web's HostApplication). STEP 1: reading only.
// The answers are a sealed message in the application's thread; this phone opens them with the
// hosts' key when it has an entry in it. It never makes, wraps or rotates a key here, and deciding
// (Approve / Decline) is not on this screen yet.

struct ApplicationRoute: Hashable, Identifiable { let thread: String; var id: String { thread } }

/// What is kept of one application (per account, with the rest of the cache): the belfry's record,
/// the questions, and the applicant's newest answers once this phone has opened them.
struct ApplicationRead: Codable, Equatable {
    var holder = false
    var state: String?
    var ticket: String?
    var waitlist = false
    var applicant: String?
    var hosts: String?
    var form: NostrEvent?
    var answers: NostrEvent?
    /// Sealed messages this phone could not open, at the last read.
    var locked = 0
    /// The relay answered at least once.
    var read = false
}

/// The hosts' application screens (the Asking / Earlier rows on the event, the Application
/// screen and the reading of the hosts' and thread keys behind them) are behind one switch
/// (the lead, 23 Dec; Android's HOST_APPLICATIONS): OFF in every uploaded build, on in debug
/// builds and so in the UI tests. They may not reach the public before the key part (step 3)
/// is built, and internal and public TestFlight are the same build. Off: the event page keeps
/// its Asking section with Approve and Decline, and nothing here reads a key or a thread.
/// NOT behind it, in every build: applying opens the web page, nothing is written in
/// pod-apply-… / pod-hosts-… groups, "Answer in the web chat for now", the Not sent leftovers.
enum HostApplications {
    // Before this is turned on in an uploaded build: GroupKeys.membersNow takes the newest member list by its
    // date alone; it has to go through SyncEngine.memberList first (belfry-encryption, 2026-12-29).
    #if DEBUG
    /// `-hostapps-off`: a debug build as an uploaded one is (the lead, 23 Dec: a test shows that
    /// state, testHostScreensOff).
    static let on = !ProcessInfo.processInfo.arguments.contains("-hostapps-off")
    #else
    static let on = false
    #endif
}

/// The face of an applicant: their picture and name when the profile is here, else the
/// initial of the name the belfry gave (never "?" beside a name that is known).
struct ApplicantFace: View {
    @EnvironmentObject var model: AppModel
    let pubkey: String
    let name: String
    var size: CGFloat = 36
    var body: some View {
        let known = model.profiles[pubkey] != nil
        FaceCircle(name: known ? Derive.realName(pubkey, model.profiles) : name, picture: model.profiles[pubkey]?.picture, seed: pubkey, size: size)
    }
}

enum ApplicationWords {
    static let states = ["pending": "Asking", "approved": "Approved, not paid yet", "paid": "In", "in": "In", "declined": "Declined", "withdrawn": "Withdrew"]
    /// ENC-29: nothing about keys.
    static let locked = "This phone can't read the answers yet. Open the event on another device you use, or ask a co-host to open it."
    static let notHere = "This application isn't here. Only the event's hosts can open it."
    static func missing(_ n: Int) -> String { "Hasn't answered \(n) \(n == 1 ? "question" : "questions")" }
}

extension AppModel {
    /// An event's hosts: its creator and co-hosts.
    func hostsEvent(of thread: String) -> CalEvent? {
        guard HostApplications.on else { return nil }
        guard let rec = appGroups[thread], rec.kind == .thread, let e = derive.eventByLink(rec.link) ?? derive.calendar.first(where: { $0.d == rec.d }),
              e.hosts.contains(me) else { return nil }
        return e
    }

    /// The questions asked of this participant: the event's form, and the ticket's own question.
    func applicationFields(_ r: ApplicationRead, _ e: CalEvent) -> [Forms.Field] {
        var fields = r.form.flatMap { Forms.currentForm([$0], eventId: e.d, hosts: e.hosts) }?.fields ?? []
        if let t = derive.tickets(e).first(where: { $0.d == r.ticket }), !t.prompt.jsTrim().isEmpty, !fields.contains(where: { $0.id == Forms.prompt }),
           let f = Forms.parseField(["field", Forms.prompt, "text", t.prompt, "[]", "{\"renderElement\":\"paragraph\"}"]) {
            fields.append(f)
        }
        return fields
    }

    /// Read one application again: the belfry's record, the questions, the thread. What does not
    /// answer keeps what was kept.
    @MainActor func loadApplication(_ thread: String) async -> ApplicationRead? {
        let key = "application:" + thread
        guard HostApplications.on else { return nil }
        var r = kept(key, as: ApplicationRead.self) ?? ApplicationRead()
        guard !isDemo, let e = hostsEvent(of: thread), let rec = appGroups[thread] else { return isDemo ? nil : r }
        r.applicant = r.applicant ?? rec.applicant
        let path = rec.link.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? rec.link
        if let a = try? await api.signed(config.apiBase + "/events/" + path + "/applications"), a.ok {
            for k in ["applications", "holders", "earlier"] {
                for case let x as [String: Any] in a.body?[k] as? [Any] ?? [] where x["thread"] as? String == thread {
                    r.holder = (x["kind"] as? String) == "holder" || k == "holders"
                    r.state = (x["state"] as? String).flatMap { ApplicationWords.states[$0] == nil ? nil : $0 }
                    r.ticket = (x["ticket"] as? String).map { String($0.prefix(100)) }
                    r.waitlist = x["waitlist"] as? Bool ?? false
                    if let p = x["pubkey"] as? String, isHex64(p) { r.applicant = p }
                    if let h = x["hosts"] as? String, AppGroups.isHosts(h) { r.hosts = h }
                }
            }
        }
        if let engine {
            let forms = await engine.query(.main, [["kinds": [Forms.form], "#d": [e.d], "authors": Array(e.hosts)]], timeout: 6).filter { $0.isValid }
            if let f = Forms.currentForm(forms, eventId: e.d, hosts: e.hosts), let ev = forms.first(where: { $0.id == f.id }) { r.form = ev }
        }
        if let hosts = r.hosts, let who = r.applicant, let got = await encEngine?.readThread(thread, hosts: hosts) {
            r.read = true
            r.locked = got.locked
            if let a = Forms.currentAnswers(got.rumors, author: who, eventId: e.d) { r.answers = got.rumors.first { $0.id == a.id } }
        }
        keep(key, r)
        return r
    }
}

/// One row of the event's Asking / Earlier lists: the belfry's record of a thread (an application,
/// or a holder: a ticket and no application). Never an answer.
struct ApplicationRow: Codable, Equatable, Identifiable {
    var thread: String
    var pubkey: String?
    var name: String?
    var state: String?
    var holder = false
    var sent = false
    var id: String { thread }
    var earlier: Bool { state == "declined" || state == "withdrawn" }
    /// "Asking", "Answers sent", "Approved, not paid yet · Answers sent", "Holds a ticket".
    var line: String {
        let words = [state.flatMap { $0 == "pending" ? nil : ApplicationWords.states[$0] }, sent ? "Answers sent" : nil].compactMap { $0 }
        return words.isEmpty ? (holder ? "Holds a ticket" : "Asking") : words.joined(separator: " · ")
    }
}

extension AppModel {
    /// The threads of an event I host, from the belfry (applications, holders, earlier); kept per
    /// account. Also names their groups (EV-94). Nil: no answer and nothing kept.
    @MainActor func loadApplications(_ e: CalEvent) async -> [ApplicationRow]? {
        guard HostApplications.on else { return nil }
        let key = "applications:" + e.d
        if isDemo { return DemoApplication.rows(self, e) }
        let had = kept(key, as: [ApplicationRow].self)
        guard e.hosts.contains(me), !guestReading else { return nil }
        let path = e.link.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? e.link
        guard let a = try? await api.signed(config.apiBase + "/events/" + path + "/applications"), a.ok else { return had }
        var rows = [ApplicationRow](), found = appGroups
        for k in ["applications", "holders", "earlier"] {
            for case let x as [String: Any] in a.body?[k] as? [Any] ?? [] {
                guard let t = x["thread"] as? String, AppGroups.isThread(t), !rows.contains(where: { $0.thread == t }) else { continue }
                found.merge(AppGroups.take(x, mine: false, me: me, event: (d: e.d, link: e.link, title: e.fullTitle), known: found)) { _, new in new }
                rows.append(ApplicationRow(thread: t, pubkey: (x["pubkey"] as? String).flatMap { isHex64($0) ? $0 : nil },
                                           name: ((x["person"] as? [String: Any])?["name"] as? String).map { String($0.prefix(100)) },
                                           state: (x["state"] as? String).flatMap { ApplicationWords.states[$0] == nil ? nil : $0 },
                                           holder: (x["kind"] as? String) == "holder" || k == "holders",
                                           sent: !(x["answers_sent_at"] == nil || x["answers_sent_at"] is NSNull)))
            }
        }
        keep(key, rows)
        if found != appGroups { appGroups = found; engine?.db.set(AppModel.appGroupsKey, found); version += 1 }
        return rows
    }
}

/// The event page's "Asking · N" and "Earlier" for its hosts, where the belfry keeps applications
/// as threads: each row opens that person's application (no buttons on rows, as on the web).
struct ApplicationRows: View {
    @EnvironmentObject var model: AppModel
    let e: CalEvent
    /// Requests made the earlier way (a 9021 on the event's group): one list with the threads,
    /// after them, each with Approve / Decline in a menu (no big buttons).
    var requests: [EventApplication] = []
    var report: (String?) -> Void = { _ in }
    @State private var rows: [ApplicationRow]?
    @State private var open: ApplicationRoute?

    var body: some View {
        let all = rows ?? []
        let asking = all.filter { !$0.earlier }, earlier = all.filter { $0.earlier }
        // someone with a thread is listed once, by the thread
        let old = requests.filter { a in !all.contains { $0.pubkey == a.pubkey } }
        VStack(spacing: 0) {
            if !asking.isEmpty || !old.isEmpty {
                PDHeader(text: "Asking · \(asking.count + old.count)")
                ForEach(asking) { row($0) }
                ForEach(old, id: \.pubkey) { a in RequestLine(e: e, a: a, report: report) }
            }
            if !earlier.isEmpty {
                PDHeader(text: "Earlier")
                ForEach(earlier) { row($0) }
            }
        }
        .navigationDestination(item: $open) { r in ApplicationScreen(thread: r.thread) }
        .task(id: e.d) {
            if rows == nil, !model.isDemo { rows = model.kept("applications:" + e.d, as: [ApplicationRow].self) }
            if let got = await model.loadApplications(e) { rows = got }
        }
    }

    private func row(_ r: ApplicationRow) -> some View {
        let name = r.pubkey.flatMap { model.profiles[$0] != nil ? model.name($0) : nil } ?? (r.name ?? "").jsTrim()
        return Button { open = ApplicationRoute(thread: r.thread) } label: {
            HStack(spacing: 12) {
                if let pk = r.pubkey { ApplicantFace(pubkey: pk, name: name, size: 36) }
                VStack(alignment: .leading, spacing: 2) {
                    Text(name.isEmpty ? "Someone" : name).font(.body.weight(.medium)).foregroundStyle(.primary).lineLimit(1)
                    Text(r.line).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 16).padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("application-row-" + r.thread)
    }
}

/// A request made the earlier way, in the hosts' one list: face, name, their words, and
/// Approve / Decline behind ⋯ (the header is not a List: no swipe actions here).
struct RequestLine: View {
    @EnvironmentObject var model: AppModel
    let e: CalEvent
    let a: EventApplication
    let report: (String?) -> Void
    @State private var busy = false

    var body: some View {
        HStack(spacing: 12) {
            Avatar(pubkey: a.pubkey, size: 36)
            VStack(alignment: .leading, spacing: 2) {
                Text(model.name(a.pubkey)).font(.body.weight(.medium)).lineLimit(1)
                Text(a.answer.isEmpty ? "Asks for a place" : a.answer).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer(minLength: 8)
            if busy { ProgressView().controlSize(.small) }
            Menu {
                Button { go(true) } label: { Label("Approve", systemImage: "checkmark") }
                Button(role: .destructive) { go(false) } label: { Label("Decline", systemImage: "xmark") }
            } label: {
                Image(systemName: "ellipsis").font(.body.weight(.semibold)).foregroundStyle(.secondary)
                    .frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .disabled(busy)
            .accessibilityLabel("Approve or decline \(model.name(a.pubkey))")
            .accessibilityIdentifier("request-line-menu")
        }
        .padding(.leading, 16).padding(.trailing, 4).padding(.vertical, 2)
        .accessibilityIdentifier("request-line")
    }

    private func go(_ approve: Bool) {
        guard !busy else { return }
        busy = true
        Task {
            report(await model.decide(e, a.pubkey, approve: approve, ticket: a.ticket, application: a.ev))
            busy = false
        }
    }
}

struct ApplicationScreen: View {
    @EnvironmentObject var model: AppModel
    let thread: String
    @State private var read: ApplicationRead?
    @State private var loading = true

    var body: some View {
        let rec = model.appGroups[thread]
        let e = model.hostsEvent(of: thread)
        SwiftUI.Group {
            if let e, let rec {
                list(e, rec, read ?? ApplicationRead())
            } else {
                ContentUnavailableView("Not here", systemImage: "lock", description: Text(ApplicationWords.notHere))
                    .accessibilityIdentifier("application-nothere")
            }
        }
        .navigationTitle("Application")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            if model.isDemo { read = DemoApplication.read(model, thread); loading = false; return }
            if read == nil { read = model.kept("application:" + thread, as: ApplicationRead.self) }
            if let r = await model.loadApplication(thread) { read = r }
            loading = false
        }
    }

    private func who(_ rec: AppGroup, _ r: ApplicationRead) -> String {
        if let a = r.applicant ?? rec.applicant, model.profiles[a] != nil { return model.name(a) }
        let given = (rec.person ?? "").jsTrim()
        return given.isEmpty ? "Someone" : given
    }

    @ViewBuilder private func list(_ e: CalEvent, _ rec: AppGroup, _ r: ApplicationRead) -> some View {
        let name = who(rec, r)
        let fields = model.applicationFields(r, e)
        let answers = r.answers.flatMap { a in Forms.currentAnswers([a], author: a.pubkey, eventId: e.d) }
        let ticket = model.derive.tickets(e).first { $0.d == r.ticket }?.title ?? ""
        let line = [r.holder ? "Holds a ticket" : r.state.flatMap { ApplicationWords.states[$0] } ?? "", ticket, r.waitlist ? "Waitlist" : ""].filter { !$0.isEmpty }.joined(separator: " · ")
        let missing = Forms.unanswered(fields: fields, answers).count
        List {
            Section {
                HStack(spacing: 12) {
                    if let a = r.applicant ?? rec.applicant { ApplicantFace(pubkey: a, name: name, size: 44) }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(name).font(.headline).lineLimit(1)
                        Text("\(r.holder ? "Holds a ticket for" : "Applied to") \(e.title)").font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                        if !line.isEmpty { Text(line).font(.subheadline).foregroundStyle(.secondary).lineLimit(1).accessibilityIdentifier("application-state") }
                    }
                }
            }
            Section {
                if fields.isEmpty {
                    Text(loading ? "Loading the questions…" : "This event asks no questions.").foregroundStyle(.secondary)
                } else {
                    ForEach(fields) { f in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(f.label).font(.footnote).foregroundStyle(.secondary)
                            if let a = Forms.shown(f, answers) {
                                Text(a).font(.body).textSelection(.enabled)
                            } else {
                                Text("No answer yet").font(.body).foregroundStyle(.tertiary)
                            }
                        }
                        .padding(.vertical, 2)
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("application-answer-" + f.id)
                    }
                }
            } header: { Text("Answers") } footer: {
                if !fields.isEmpty {
                    if answers == nil, r.locked > 0 {
                        Text(ApplicationWords.locked).accessibilityIdentifier("application-locked")
                    } else if answers == nil {
                        Text(loading ? "Looking for the answers…" : "Answers not received yet.").accessibilityIdentifier("application-none")
                    } else if missing > 0 {
                        Text(ApplicationWords.missing(missing)).accessibilityIdentifier("application-missing")
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .accessibilityIdentifier("application-screen")
    }
}

/// The demo's application (screenshots and UI tests): fixed questions and answers, nothing read
/// from anywhere.
enum DemoApplication {
    static let thread = "pod-apply-demo-7c2e"
    static func tag(_ id: String, _ type: String, _ label: String, _ options: String, _ render: String, _ required: Bool) -> Tag {
        ["field", id, type, label, options, "{\"renderElement\":\"\(render)\",\"required\":\(required)}"]
    }
    static let earlier = "pod-apply-demo-9d41"
    static let lena = String(repeating: "c", count: 64), noor = String(repeating: "d", count: 64)
    /// The demo's two threads on the garden work day: one asking, one declined earlier.
    @MainActor static func rows(_ model: AppModel, _ e: CalEvent) -> [ApplicationRow]? {
        guard e.hosts.contains(model.me), e.link == "2026-gwday1" || e.d == "2026-gwday1" else { return nil }
        model.appGroups[thread] = AppGroup(kind: .thread, d: e.d, link: e.link, title: e.title, applicant: lena, person: "Lena Fischer")
        model.appGroups[earlier] = AppGroup(kind: .thread, d: e.d, link: e.link, title: e.title, applicant: noor, person: "Noor Haddad")
        return [ApplicationRow(thread: thread, pubkey: lena, name: "Lena Fischer", state: "pending", sent: true),
                ApplicationRow(thread: earlier, pubkey: noor, name: "Noor Haddad", state: "declined")]
    }
    @MainActor static func read(_ model: AppModel, _ thread: String) -> ApplicationRead? {
        guard let e = model.hostsEvent(of: thread), let who = model.appGroups[thread]?.applicant else { return nil }
        if thread == earlier { return ApplicationRead(state: "declined", applicant: who, read: true) }
        let form = NostrEvent(id: String(repeating: "f", count: 64), pubkey: model.me, createdAt: 1_799_000_000, kind: Forms.form, tags: [
            ["d", e.d],
            tag("bring", "text", "What will you bring?", "[]", "shortText", true),
            tag("food", "option", "Food", "[[\"veg\",\"Vegetarian\"],[\"all\",\"Anything\"]]", "radioButton", true),
            tag("days", "option", "Which days?", "[[\"sat\",\"Saturday\"],[\"sun\",\"Sunday\"]]", "checkboxes", true),
            tag("about", "text", "Tell us about you", "[]", "paragraph", false),
        ], content: "")
        let answers = NostrEvent(id: String(repeating: "a", count: 64), pubkey: who, createdAt: 1_799_000_100, kind: Forms.answers, tags: [
            ["a", "\(Forms.form):\(model.me):\(e.d)"],
            ["response", "bring", "Seeds and two spades", "{}"], ["response", "food", "veg", "{}"],
            ["response", "about", "I keep the garden behind the library and would love to help with the beds.", "{}"],
        ], content: "")
        return ApplicationRead(state: "pending", applicant: who, form: form, answers: answers, read: true)
    }
}
