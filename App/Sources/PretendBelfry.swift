import BelfryCore
import Foundation

// UI tests only (simulator builds; never in what is uploaded): the real app, not the demo, against a belfry
// and a relay that live inside it. `-pretend pending`: a request of this phone waits and is approved after some
// seconds. `closed`: an account with a message still waiting; `ended` (the next start): the belfry says its
// session was ended. `role1985`, `role9000`: a guest becomes a member while
// the app is open, told by that line alone, then writes. `roleoffline`: a member whose lines read like a guest's,
// started without the belfry.
// Every start but `ended` empties the simulator's app first.

enum PretendBelfry {
    #if targetEnvironment(simulator)
    static let domain = "pretend.example"
    static let mode: String? = {
        let a = ProcessInfo.processInfo.arguments
        guard let i = a.firstIndex(of: "-pretend"), i + 1 < a.count else { return nil }
        return a[i + 1]
    }()

    static func secret(_ name: String) -> Data { Crypto.sha256(Data(("belfry-pretend:" + name).utf8)) }
    static func key(_ name: String) -> String { Enc.pub(secret(name)) }
    static var bunker: String { "bunker://\(key("signer"))?relay=wss%3A%2F%2Frelay.\(domain)" }

    static var document: [String: Any] {
        ["name": "Riverside Commons", "relays": ["groups": "wss://groups-relay.\(domain)", "community": "wss://relay.members.\(domain)"],
         "nostr": ["pubkey": key("belfry")], "groups_key": ["pubkey": key("groups")], "encrypted": ["format": 3]]
    }

    /// Before anything of the app is read from the phone.
    @MainActor static func begin() {
        guard let mode else { return }
        URLProtocol.registerClass(PretendHTTP.self)
        guard mode != "ended" else { return }
        for e in AppModel.loadAccounts()?.accounts ?? [] { Keychain.clear(slot: e.slot) }
        Keychain.clear(slot: "")
        if let id = Bundle.main.bundleIdentifier { UserDefaults.standard.removePersistentDomain(forName: id) }
        let dir = AppModel.supportDir
        for f in (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [] { try? FileManager.default.removeItem(at: f) }
        if mode == "pending" { UserDefaults.standard.set(domain, forKey: AppModel.wayInPendingKey) }
    }

    /// The account's own key on this phone, in place of the belfry's signer.
    static func signer(_ s: StoredSession) -> Signer? {
        guard mode != nil, s.domain == domain else { return nil }
        if mode == "ended" { return EndedSigner(pubkey: key("me")) }
        return try? LocalSigner(secret: secret("me"))
    }

    static func wire(_ e: SyncEngine) {
        if mode != nil { e.pretendRelays { PretendRelay.shared.connect($0) } }
    }

    @MainActor static func schedule(_ model: AppModel) {
        guard mode == "closed" || mode?.hasPrefix("role") == true else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            Task { @MainActor in
                let relay = PretendRelay.shared
                relay.begin(guest: mode != "closed")
                relay.silent = mode == "closed"
                if mode == "roleoffline" { relay.registerSaysMember(); PretendHTTP.down = true }
                let s = StoredSession(domain: domain, bunkerURL: bunker, clientSecret: secret("my-device").hex, pubkey: key("me"))
                guard model.store(s) else { model.toast = "Pretend: the session could not be stored"; return }
                model.open(s, config: .from(domain: domain, document: document))
                if mode != "closed" { await role(model) } else {
                    try? await Task.sleep(nanoseconds: 1_500_000_000)
                    model.post("Still waiting to go", in: "general")
                    try? await Task.sleep(nanoseconds: 1_500_000_000)
                    model.toast = "Pretend: ready"
                }
            }
        }
    }

    /// The lines are here, the belfry's word is not; then a start with nothing at all; then all is back; then
    /// a start with nothing again.
    @MainActor private static func offline(_ model: AppModel) async -> String {
        let relay = PretendRelay.shared, me = key("me")
        guard await until(40, { model.derive.maybeGuest }) else { return "the lines never came" }
        func shown() -> String { model.derive.amGuest || model.derive.isGuest(me) || model.guestReading ? "a guest" : "no guest" }
        guard shown() == "no guest", model.kinds[me] == nil else { return "a guest by the lines alone" }
        guard let s = model.session else { return "no session" }
        func restart() async -> Bool {
            relay.dark = true; PretendHTTP.down = true
            model.open(s, config: .from(domain: domain, document: document))
            return await until(20) { model.derive.group("general") != nil }
        }
        guard await restart() else { return "nothing was kept" }
        try? await Task.sleep(nanoseconds: 3_000_000_000)
        guard shown() == "no guest", model.derive.maybeGuest else { return "a guest after a start offline" }
        relay.dark = false; PretendHTTP.down = false
        guard await until(120, { model.kinds[me] == "member" }) else { return "not asked again once online" }
        guard await restart() else { return "nothing was kept the second time" }
        return "\(shown()), kept as \(model.kinds[me] ?? "nothing")"
    }

    @MainActor private static func until(_ seconds: Double, _ ok: () -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end { if ok() { return true }; try? await Task.sleep(nanoseconds: 100_000_000) }
        return ok()
    }

    /// Says in one line what happened, for the test to read: each part is a fact the test compares.
    @MainActor private static func role(_ model: AppModel) async {
        let relay = PretendRelay.shared, conv = "n:" + key("lina")
        func done(_ s: String) { model.toast = "Role: " + s }
        if mode == "roleoffline" { return done(await offline(model)) }
        // the relay's lines make me one, and the register is asked then
        guard await until(40, { model.engine?.isGuestSession == true && model.kinds[key("me")] == "guest" && model.online }) else {
            return done("never a guest, the register says \(model.kinds[key("me")] ?? "nothing"), \(model.derive.allGroups().count) groups, \(model.online ? "online" : "offline")")
        }
        guard model.encEngine == nil else { return done("a guest has encryption") }
        let asked = PretendHTTP.askedAboutMe
        do { try await model.dms?.send("Written as a guest", in: conv) } catch { return done("the guest's message failed") }
        guard await until(20, { relay.count(1059) >= 2 }) else { return done("the guest's message did not leave") }
        // docs/encrypted.md section 25: the register's word first, then the unencrypted copy
        guard relay.askedAtFirstCopy > asked else { return done("it left before the register was asked") }
        guard relay.count(8572) == 0 else { return done("a guest wrote encrypted") }
        // Lina writes encrypted; then the belfry makes me a member and a line about me arrives
        guard relay.linaWrites("Lina wrote this before") else { return done("Lina could not write") }
        let clear = relay.count(1059), from = relay.count(8572)
        if mode == "role9000" { relay.makeMember(9000, registerAfter: 30) } else { relay.makeMember(1985, registerAfter: 0) }
        guard await until(90, { model.encEngine != nil }) else { return done("no encryption after the change, I am \(model.kinds[key("me")] ?? "nobody")") }
        guard await until(30, { model.dms?.thread(conv).contains { $0.text == "Lina wrote this before" } == true }) else { return done("Lina's message was not opened") }
        do { try await model.dms?.send("Written as a member", in: conv) } catch { return done("the member's message failed") }
        guard await until(30, { relay.count(8572) >= from + 2 }) else { return done("the member's message did not leave") }
        try? await Task.sleep(nanoseconds: 2_000_000_000)
        done("encrypted \(relay.count(8572) - from), unencrypted \(relay.count(1059) - clear)")
    }
    #endif
}

#if targetEnvironment(simulator)
/// The belfry's signer once the session was ended: it signs nothing more for it, a relay's sign-in neither.
final class EndedSigner: Signer, @unchecked Sendable {
    let pubkey: String
    init(pubkey: String) { self.pubkey = pubkey }
    private let no = BelfryError.relay("error: this session was ended")
    func sign(_ t: EventTemplate) async throws -> NostrEvent { throw no }
    func nip44Encrypt(peer: String, plaintext: String) async throws -> String { throw no }
    func nip44Decrypt(peer: String, payload: String) async throws -> String { throw no }
}

/// The belfry's HTTP answers. Whatever it does not know is a 404.
final class PretendHTTP: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var firstAsked: Date?
    nonisolated(unsafe) private static var aboutMe = 0
    /// How often the register was asked who I am.
    static var askedAboutMe: Int { lock.withLock { aboutMe } }
    nonisolated(unsafe) private static var _down = false
    /// No answer at all, as without a connection.
    static var down: Bool { get { lock.withLock { _down } } set { lock.withLock { _down = newValue } } }

    /// The question's text (a protocol gets it as a stream).
    private var asks: String {
        if let d = request.httpBody { return String(decoding: d, as: UTF8.self) }
        guard let s = request.httpBodyStream else { return "" }
        s.open(); defer { s.close() }
        var out = Data(), part = [UInt8](repeating: 0, count: 4096)
        while true { let n = s.read(&part, maxLength: part.count); if n <= 0 { break }; out.append(contentsOf: part[0..<n]) }
        return String(decoding: out, as: UTF8.self)
    }

    override class func canInit(with request: URLRequest) -> Bool {
        guard let h = request.url?.host else { return false }
        return h == PretendBelfry.domain || h.hasSuffix("." + PretendBelfry.domain)
    }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        if PretendHTTP.down { client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet)); return }
        let path = request.url?.path ?? ""
        var status = 200, body: [String: Any] = [:]
        if path.hasSuffix("/belfry.json") { body = PretendBelfry.document }
        else if path.isEmpty || path == "/" { body = ["self": PretendBelfry.key("groups")] } // the relays' own document
        else if path.hasSuffix("/apply/status") {
            // pending for eight seconds, then approved
            let first = PretendHTTP.lock.withLock { () -> Date in
                let f = PretendHTTP.firstAsked ?? Date()
                PretendHTTP.firstAsked = f
                return f
            }
            body = Date().timeIntervalSince(first) < 8 ? ["state": "pending", "name": "Lina Moreau"]
                : ["state": "approved", "signed_in": true, "bunker_url": PretendBelfry.bunker, "pubkey": PretendBelfry.key("me"), "nip05": "lina@" + PretendBelfry.domain]
        } else if path.hasSuffix("/whois") {
            if asks.contains(PretendBelfry.key("me")) { PretendHTTP.lock.withLock { PretendHTTP.aboutMe += 1 } }
            body = ["people": [PretendBelfry.key("me"): PretendRelay.shared.guest ? "guest" : "member", PretendBelfry.key("lina"): "member"]]
        } else if path.hasSuffix("/sessions/removed") {
            body = PretendBelfry.mode == "ended" ? ["removed": true, "why": "belfry", "at": Int(Date().timeIntervalSince1970) - 60] : ["removed": false]
        } else { status = 404 }
        guard let url = request.url, let data = try? JSONSerialization.data(withJSONObject: body),
              let r = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"]) else { return }
        client?.urlProtocol(self, didReceive: r, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
}

/// One relay for both of the belfry's: keeps what it gets, answers questions from it, sends on what is new.
final class PretendRelay: @unchecked Sendable {
    static let shared = PretendRelay()
    private let lock = NSLock()
    private var events = [String: NostrEvent]()
    private var got = [Int: Int]()
    private var lines = [Line]()
    private var _guest = false, _silent = false, _dark = false, _askedAtFirstCopy = 0
    /// How often the register had been asked about me when the first unencrypted copy came.
    var askedAtFirstCopy: Int { lock.withLock { _askedAtFirstCopy } }
    var guest: Bool { lock.withLock { _guest } }
    /// Takes nothing: what is written stays on the phone.
    var silent: Bool { get { lock.withLock { _silent } } set { lock.withLock { _silent = newValue } } }

    /// Neither hears nor says anything, as without a connection.
    var dark: Bool { get { lock.withLock { _dark } } set { lock.withLock { _dark = newValue } } }
    func registerSaysMember() { lock.withLock { _guest = false } }

    private final class Line { let push: (String) -> Void; var signedIn = false; var subs = [String: [[String: Any]]](); init(_ p: @escaping (String) -> Void) { push = p } }

    /// How many events of KIND the app sent.
    func count(_ kind: Int) -> Int { lock.withLock { got[kind] ?? 0 } }

    private func made(_ who: String, _ kind: Int, _ at: Int, _ tags: [Tag], _ content: String = "") -> NostrEvent {
        try! Enc.signWith(PretendBelfry.secret(who), kind: kind, createdAt: at, tags: tags, content: content)
    }

    func begin(guest: Bool) {
        let t = Int(Date().timeIntervalSince1970) - 3600, me = PretendBelfry.key("me"), lina = PretendBelfry.key("lina")
        var list = [made("groups", 39000, t, [["d", "general"], ["name", "general"]]),
                    made("groups", 39002, t, [["d", "general"], ["p", me], ["p", lina]]),
                    made("lina", 0, t, [], #"{"name":"Lina Moreau"}"#),
                    made("lina", 9, t + 60, [["h", "general"]], "Welcome to the square")]
        for (who, device) in [("me", "my-device"), ("lina", "lina-device")] {
            list.append(made("belfry", Enc.list, t, [["p", PretendBelfry.key(who)], ["n", "1"], ["device", PretendBelfry.key(device)]]))
        }
        if guest {
            list.append(made("groups", 9000, t, [["h", "general"], ["p", me, "member"], ["guest", "2099-12-31"], ["invited-by", lina], ["name", "Sam"]]))
        }
        lock.withLock { _guest = guest; for e in list { events[e.id] = e } }
    }

    /// The belfry's own line about me arrives (server guests.became_member or joined.announce), and the register
    /// says member some seconds later.
    func makeMember(_ kind: Int, registerAfter seconds: Double) {
        let me = PretendBelfry.key("me"), at = Int(Date().timeIntervalSince1970)
        if seconds > 0 { DispatchQueue.global().asyncAfter(deadline: .now() + seconds) { self.lock.withLock { self._guest = false } } }
        else { lock.withLock { _guest = false } }
        send(kind == 9000 ? made("groups", 9000, at, [["h", "general"], ["p", me, "member"], ["name", "Sam"], ["joined", "belfry"]])
             : made("groups", 1985, at, [["h", "general"], ["L", "belfry/guest"], ["l", "member", "belfry/guest"], ["p", me]]))
    }

    /// Lina writes to me with a key of her own; kept here like anything the app did not ask for yet.
    func linaWrites(_ text: String) -> Bool {
        let me = PretendBelfry.key("me"), lina = PretendBelfry.key("lina"), device = PretendBelfry.secret("lina-device"), belfry = PretendBelfry.key("belfry")
        let lists = lock.withLock { events.values.filter { $0.kind == Enc.list } }, at = Int(Date().timeIntervalSince1970)
        guard let mine = Enc.chainOf(lists, belfry: belfry, account: me), let hers = Enc.chainOf(lists, belfry: belfry, account: lina) else { return false }
        let k = Enc.newKey()
        let rumor = Enc.keyRumor(maker: Enc.pub(device), k: k.k, people: [(lina, hers.current.id), (me, mine.current.id)], at: at)
        let said = NostrEvent(pubkey: lina, createdAt: at, kind: 14, tags: [["p", me]], content: text)
        guard let env = try? Enc.peopleEnvelopes(maker: device, rumor: rumor, people: [(me, mine.current.devices)]),
              let msg = try? Enc.peopleMessage(device: device, rumor: said, K: k.K, people: [me], me: lina) else { return false }
        for e in env + msg { send(e) }
        return true
    }

    /// A new connection of the app: what it sends comes to the closure given back.
    func connect(_ push: @escaping (String) -> Void) -> (String) -> Void {
        let line = Line(push)
        lock.withLock { lines.append(line) }
        return { [weak self] in self?.take($0, line) }
    }

    private func send(_ e: NostrEvent) {
        let to = lock.withLock { () -> [(Line, String)] in
            events[e.id] = e
            return lines.flatMap { l in l.subs.filter { s in s.value.contains { PretendRelay.fits(e, $0) } }.map { (l, $0.key) } }
        }
        for (l, sub) in to { l.push("[\"EVENT\",\"\(sub)\",\(e.json)]") }
    }

    private func take(_ text: String, _ line: Line) {
        if dark { return }
        guard let a = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [Any], let what = a.first as? String else { return }
        switch what {
        case "AUTH", "EVENT":
            guard let o = a.last as? [String: Any], let e = NostrEvent.from(object: o) else { return }
            if what == "AUTH" { lock.withLock { line.signedIn = true } }
            if what == "EVENT" {
                if silent { return }
                guard lock.withLock({ line.signedIn }) else { return line.push("[\"OK\",\"\(e.id)\",false,\"auth-required: sign in first\"]") }
                let asked = PretendHTTP.askedAboutMe
                lock.withLock {
                    if e.kind == 1059, got[1059] == nil { _askedAtFirstCopy = asked }
                    got[e.kind, default: 0] += 1
                }
                send(e)
            }
            line.push("[\"OK\",\"\(e.id)\",true,\"\"]")
        case "REQ":
            guard a.count > 2, let sub = a[1] as? String else { return }
            let filters = a.dropFirst(2).compactMap { $0 as? [String: Any] }
            let found = lock.withLock { () -> [NostrEvent] in
                line.subs[sub] = filters
                var out = [String: NostrEvent]()
                for f in filters {
                    let fit = events.values.filter { PretendRelay.fits($0, f) }.sorted { $0.createdAt > $1.createdAt }
                    for e in fit.prefix(f["limit"] as? Int ?? 500) { out[e.id] = e }
                }
                return Array(out.values)
            }
            for e in found { line.push("[\"EVENT\",\"\(sub)\",\(e.json)]") }
            line.push("[\"EOSE\",\"\(sub)\"]")
        case "CLOSE":
            if let sub = a.last as? String { lock.withLock { line.subs[sub] = nil } }
        default: break
        }
    }

    private static func fits(_ e: NostrEvent, _ f: [String: Any]) -> Bool {
        if let k = f["kinds"] as? [Int], !k.contains(e.kind) { return false }
        if let a = f["authors"] as? [String], !a.contains(e.pubkey) { return false }
        if let i = f["ids"] as? [String], !i.contains(e.id) { return false }
        if let s = f["since"] as? Int, e.createdAt < s { return false }
        if let u = f["until"] as? Int, e.createdAt > u { return false }
        for (k, v) in f where k.hasPrefix("#") {
            let name = String(k.dropFirst()), want = v as? [String] ?? []
            if !e.tags.contains(where: { $0.count > 1 && $0[0] == name && want.contains($0[1]) }) { return false }
        }
        return true
    }
}
#endif
