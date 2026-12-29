import Foundation

// One relay connection over URLSessionWebSocketTask (SPEC 4): REQ/EVENT/OK/EOSE/CLOSED/AUTH,
// NIP-42 authentication with the member's signer, publish with a timeout.

public final class Relay: NSObject, @unchecked Sendable, URLSessionWebSocketDelegate {
    public enum State: String, Sendable { case down, connecting, auth, up }

    public let url: String
    private let lock = NSLock()
    private var task: URLSessionWebSocketTask?
    private var session: URLSession?
    private var pendingOK = [String: CheckedContinuation<Void, Error>]()
    private var subs = [String: [[String: Any]]]() // sub id → filters, resent after AUTH
    private var openWaiters = [String: CheckedContinuation<Void, Error>]()
    private var authWaiters = [String: CheckedContinuation<Void, Error>]()
    private var authEventId: String?
    private(set) public var state: State = .down
    private var opened = false
    private var queries = [String: QueryBox]()

    /// The signer for NIP-42 (nil: no AUTH).
    public var authSigner: Signer?
    public var onEvent: ((String, NostrEvent) -> Void)?
    /// In place of `onEvent`: a group's 39000 (or 39001-39003) that answers a live subscription asked signed in, and the
    /// asking of the live subscription it answers (`groupsAsking`), and how it came.
    var onGroup: ((NostrEvent, Int, GroupTies.Came) -> Void)?
    public var onEOSE: ((String) -> Void)?
    public var onClosed: ((String, String) -> Void)?
    public var onState: ((State) -> Void)?
    /// Called when the socket closes or fails (not after an explicit close()).
    public var onDisconnect: (() -> Void)?
    /// After AUTH succeeds, the filters a subscription is sent again with (nil: as first sent). The
    /// engine gives its live subscriptions from 0: an answer that came before AUTH held only public
    /// events, and its newest would otherwise move `since` past every older members-only one (the
    /// web's missing agreement and channels, chat 458704e).
    public var refilter: ((String) -> [[String: Any]]?)?
    /// The relay asked for NIP-42 AUTH on this connection / it accepted ours.
    public var challenged: Bool { lock.lock(); defer { lock.unlock() }; return challengedFlag }
    public var authed: Bool { lock.lock(); defer { lock.unlock() }; return authEventId == "done" }
    private var challengedFlag = false
    /// The relay took the signed answer: signed in on this connection.
    public var onSignedIn: (() -> Void)?
    /// Connected but not signed in, and the relay said nothing for `signInTimeout`: called right
    /// before the socket is dropped (SPEC 19.106).
    public var onSignInLost: (() -> Void)?
    /// The relay answered "no" to the signed answer, with its reason. The socket stays: what is public still comes.
    public var onSignInRefused: ((String) -> Void)?
    /// How long the relay has to answer the signed AUTH event, or to send a challenge after "sign in
    /// first". The signer's own time is not in it: a signer that fails ends its wait itself.
    static var signInTimeout: TimeInterval = 10
    /// Counts the challenges: only the newest one is answered and waited for.
    private var challengeNumber = 0
    private var waitsForChallenge = false
    /// Tests: frames that would go to the socket.
    var testSink: ((String) -> Void)?

    public init(url: String) {
        self.url = url
    }

    private func set(_ s: State) {
        lock.lock(); state = s; lock.unlock()
        onState?(s)
    }

    public var isUp: Bool { lock.lock(); defer { lock.unlock() }; return state == .up || state == .auth }

    // ---- connecting ---------------------------------------------------------------------------

    public func connect(timeout: TimeInterval = 15) async throws {
        if isUp { return }
        guard let u = URL(string: url) else { throw BelfryError.relay("bad relay url") }
        if testSink != nil { // tests: no socket
            lock.lock(); connection += 1; newAsking(); lock.unlock()
            set(.up); return
        }
        set(.connecting)
        let cfg = URLSessionConfiguration.default
        // a web socket task fails with "timed out" when nothing arrives for this long: a quiet
        // channel must not drop the connection. Dead sockets are found by `ping`.
        cfg.timeoutIntervalForRequest = 86400
        let s = URLSession(configuration: cfg, delegate: self, delegateQueue: nil)
        let t = s.webSocketTask(with: u)
        lock.lock(); session = s; task = t; opened = false; authEventId = nil; challengedFlag = false; waitsForChallenge = false; signIns = 0; asked = [:]; connection += 1; let number = connection; newAsking(); lastHeard = Date(); lock.unlock()
        t.resume()
        receive(t, number)
        let key = UUID().uuidString
        do {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
                self.lock.lock()
                if self.opened { self.lock.unlock(); c.resume(); return }
                self.openWaiters[key] = c
                self.lock.unlock()
                self.expire(after: timeout) {
                    self.lock.lock(); let w = self.openWaiters.removeValue(forKey: key); self.lock.unlock()
                    w?.resume(throwing: BelfryError.relay("timeout: no connection to the relay"))
                }
            }
        } catch {
            close()
            throw error
        }
        // AUTH can arrive as soon as the socket opens, before this continuation resumes: don't clobber `.auth`
        lock.lock()
        let shouldSetUp = state == .connecting
        if shouldSetUp { state = .up }
        lock.unlock()
        if shouldSetUp { onState?(.up) }
    }

    public func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didOpenWithProtocol protocol: String?) {
        lock.lock()
        guard task === webSocketTask else { lock.unlock(); return }
        opened = true
        let w = openWaiters.values
        openWaiters = [:]
        lock.unlock()
        w.forEach { $0.resume() }
    }

    public func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didCloseWith closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?) {
        dropped(for: webSocketTask)
    }

    public func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        dropped(for: task as? URLSessionWebSocketTask)
    }

    /// Drops the current socket. When T is given, ignores callbacks belonging to a replaced/closed
    /// task so an old cancelled task can never kill a freshly opened socket (e.g. BunkerSigner retry).
    private func dropped(for t: URLSessionWebSocketTask? = nil) {
        lock.lock()
        if let t, task !== t { lock.unlock(); return }
        let wasActive = task != nil
        task = nil
        connection += 1; newAsking()
        session?.invalidateAndCancel()
        session = nil
        let oks = pendingOK
        pendingOK = [:]
        let w = Array(openWaiters.values) + Array(authWaiters.values)
        openWaiters = [:]
        authWaiters = [:]
        let qs = Array(queries.values)
        queries = [:]
        lock.unlock()
        oks.values.forEach { $0.resume(throwing: BelfryError.relay("connection closed")) }
        w.forEach { $0.resume(throwing: BelfryError.relay("connection closed")) }
        qs.forEach { $0.finish() }
        set(.down)
        if wasActive { onDisconnect?() }
    }

    public func close() {
        lock.lock()
        let t = task
        let s = session
        task = nil
        session = nil
        connection += 1; newAsking()
        let oks = pendingOK
        pendingOK = [:]
        let w = Array(openWaiters.values) + Array(authWaiters.values)
        openWaiters = [:]
        authWaiters = [:]
        let qs = Array(queries.values)
        queries = [:]
        lock.unlock()
        t?.cancel(with: .goingAway, reason: nil)
        s?.invalidateAndCancel()
        oks.values.forEach { $0.resume(throwing: BelfryError.relay("connection closed")) }
        w.forEach { $0.resume(throwing: BelfryError.relay("connection closed")) }
        qs.forEach { $0.finish() }
        set(.down)
    }

    // ---- sending ------------------------------------------------------------------------------

    private func send(_ array: [Any]) {
        lock.lock(); let t = task; let sink = testSink; lock.unlock()
        if let sink { sink(JSON.encode(array)); return }
        guard let t else { return }
        t.send(.string(JSON.encode(array))) { _ in }
    }

    /// Text frames with events need the canonical event JSON (JSONSerialization reorders and escapes).
    private func sendRaw(_ text: String) {
        lock.lock(); let t = task; let sink = testSink; lock.unlock()
        if let sink { sink(text); return }
        t?.send(.string(text)) { _ in }
    }

    /// How often this connection was signed in: part of a subscription's id on the wire ("live-main~1"),
    /// so an end that belongs to the question asked before the sign-in is never taken for the one
    /// asked again after it (MSG-115). The owner sees only its own ids.
    private var signIns = 0
    /// Which socket this is: another number once it is opened, lost or closed.
    private var connection = 0
    var connectionNumber: Int { lock.lock(); defer { lock.unlock() }; return connection }
    /// The number in a subscription's id on the wire, where it is not `signIns`.
    private var asked = [String: Int]()
    /// The live subscription that says how every group is, now and at each change: its id, how often it was
    /// asked, and whether its present asking stands (answered to its end, not closed since).
    private var groupsSub: String?
    private var asking = 0, stands = false, askedAt: UInt64 = 0
    var groupsAsking: Int { lock.lock(); defer { lock.unlock() }; return asking }
    /// Under the lock: what was read counts no more. At every new asking of that subscription, when the relay
    /// closes it, and with every other connection.
    private func newAsking() { asking += 1; stands = false; read39000 = []; askedAt = GroupTies.Came.tick }
    /// Every group's 39000, no group left out.
    private static func saysEveryGroup(_ filters: [[String: Any]]) -> Bool {
        filters.contains { f in
            (f["kinds"] as? [Int])?.contains(39000) == true && f["ids"] == nil && f["authors"] == nil && !f.keys.contains { $0.hasPrefix("#") }
        }
    }
    /// Groups whose 39000 was read, signed in, since the live subscription was last asked: it brings their
    /// next change.
    private var read39000 = Set<String>()
    func hasRead(_ group: String) -> Bool { lock.lock(); defer { lock.unlock() }; return read39000.contains(group) }
    /// NUMBER: the asking of the live subscription that said it, or (ANSWER) that stood when a question of its
    /// own was asked. False, and nothing noted: it is another one now, or none stands that would bring a change.
    @discardableResult
    func noteRead(_ groups: [String], asking number: Int, answer: Bool) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard asking == number, groupsSub != nil, stands || !answer else { return false }
        read39000.formUnion(groups)
        return true
    }

    /// Returns once this connection is signed in; throws when it is not in time, or refused.
    func untilSignedIn(timeout: TimeInterval = 15) async throws {
        guard authSigner != nil, !authed else { return }
        if !challenged { expectChallenge() }
        try await waitForAuth(timeout: timeout)
    }
    private func wire(_ id: String, _ n: Int) -> String { n == 0 ? id : "\(id)~\(n)" }
    private func wire(_ id: String) -> String { lock.lock(); defer { lock.unlock() }; return wire(id, asked[id] ?? signIns) }
    /// The owner's id of WIRE, whether it belongs to the newest question, and the asking it answers when it is
    /// the live subscription of the groups. ENDED: the relay sent all it had / closed it.
    private func owner(_ wire: String, ended: Bool = false, closed: Bool = false) -> (id: String, current: Bool, asking: Int?, came: GroupTies.Came) {
        let p = wire.split(separator: "~", maxSplits: 1).map(String.init)
        let n = p.count == 2 ? Int(p[1]) ?? -1 : 0
        lock.lock(); defer { lock.unlock() }
        let id = p.first ?? wire, current = n == (asked[id] ?? signIns), groups = current && id == groupsSub
        if groups, ended { stands = true }
        if groups, closed { newAsking() }
        // what comes before the end is the answer to the asking, what comes after it is news
        return (id, current, groups ? asking : nil, GroupTies.Came(live: groups && stands, asked: groups && !stands ? askedAt : 0))
    }

    public func subscribe(_ id: String, filters: [[String: Any]]) {
        // the groups' one is asked under another id each time: what still comes from the one before is told apart
        lock.lock()
        var old: String?
        let every = Relay.saysEveryGroup(filters)
        if every || groupsSub == id {
            newAsking()
            groupsSub = every ? id : nil
            if subs[id] != nil {
                let n = asked[id] ?? signIns
                old = wire(id, n)
                asked[id] = n + 1
            }
        }
        subs[id] = filters
        lock.unlock()
        if let old { send(["CLOSE", old]) }
        send(["REQ", wire(id)] + filters)
    }

    public func unsubscribe(_ id: String) {
        lock.lock(); subs[id] = nil; if groupsSub == id { groupsSub = nil; newAsking() }; lock.unlock()
        send(["CLOSE", wire(id)])
    }

    private func resubscribe() {
        lock.lock()
        let all = subs, before = all.keys.reduce(into: [String: Int]()) { $0[$1] = asked[$1] ?? signIns }
        signIns += 1
        for (id, n) in before { asked[id] = max(n + 1, signIns) }
        newAsking()
        lock.unlock()
        for id in all.keys.sorted() {
            guard let old = all[id] else { continue }
            send(["CLOSE", wire(id, before[id] ?? 0)])
            let f = refilter?(id) ?? old
            if f.isEmpty {
                lock.lock(); subs[id] = nil; if groupsSub == id { groupsSub = nil }; lock.unlock()
                continue
            }
            lock.lock()
            if subs[id] != nil { subs[id] = f }
            if Relay.saysEveryGroup(f) { groupsSub = id } else if groupsSub == id { groupsSub = nil }
            lock.unlock()
            send(["REQ", wire(id)] + f)
        }
    }

    /// Tests: a frame as if it came from the relay.
    func receiveForTest(_ text: String) { handle(text, on: connectionNumber) }

    // ---- is it alive ---------------------------------------------------------------------------

    private var lastHeard = Date()
    /// Seconds since the relay last sent anything (a message or a pong).
    public var quietFor: TimeInterval { lock.lock(); defer { lock.unlock() }; return Date().timeIntervalSince(lastHeard) }
    private func heard() { lock.lock(); lastHeard = Date(); lock.unlock() }

    /// SPEC 19.50: how long a socket may stay silent before a send asks it first, and how long it
    /// has to answer a ping.
    public static let probeTimeout: TimeInterval = 5
    public static let quietBeforeSend: TimeInterval = 10

    /// Asks for a pong without waiting for it (the watchdog, a wake-up).
    public func ping(timeout: TimeInterval = Relay.probeTimeout) {
        Task { _ = await probe(timeout: timeout) }
    }

    /// Asks for a pong and waits for it: true when it came. No pong within TIMEOUT (or an error):
    /// the socket is dead; it is dropped, and `onDisconnect` lets the owner connect again.
    public func probe(timeout: TimeInterval = Relay.probeTimeout) async -> Bool {
        lock.lock(); let t = task; let sink = testSink; lock.unlock()
        if sink != nil { return true }
        guard let t else { return false }
        let once = OnceFlag()
        return await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
            t.sendPing { [weak self] error in
                guard once.claim() else { return }
                if error != nil { self?.dropSocket(t) } else { self?.heard() }
                c.resume(returning: error == nil)
            }
            expire(after: timeout) { [weak self] in
                guard once.claim() else { return }
                self?.dropSocket(t)
                c.resume(returning: false)
            }
        }
    }

    /// The socket T is dead (no pong, no OK in time): closed, and its owner told (it reconnects).
    /// Nothing is sent on it again.
    func dropSocket(_ t: URLSessionWebSocketTask? = nil) {
        lock.lock()
        let cur = task
        let same = cur != nil && (t == nil || cur === t)
        lock.unlock()
        guard same else { return }
        cur?.cancel(with: .goingAway, reason: nil)
        dropped(for: cur)
    }

    /// Publishes EVENT and waits for OK (15 s). Throws the relay's reason ("restricted: …"). No
    /// OK in time drops the socket (SPEC 19.50): the next try goes on a fresh one.
    /// BEFORE: asked right before the event goes on the socket, each time; it throws when it may not. Its yes
    /// counts for the socket it was asked on only: on another one it is asked again.
    public func publish(_ event: NostrEvent, timeout: TimeInterval = 15, before: (() async throws -> Void)? = nil) async throws {
        do {
            try await publishAsked(event, timeout: timeout, before: before)
        } catch let e as BelfryError {
            guard e.relayMessage.hasPrefix("auth-required"), authSigner != nil else { throw e }
            try await waitForAuth(timeout: timeout)
            try await publishAsked(event, timeout: timeout, before: before)
        }
    }

    private func publishAsked(_ event: NostrEvent, timeout: TimeInterval, before: (() async throws -> Void)?) async throws {
        for _ in 0..<3 {
            let number = connectionNumber
            try await before?()
            if try await publishOnce(event, timeout: timeout, on: number) { return }
        }
        throw BelfryError.relay("timeout: the connection changed")
    }

    private func expire(after seconds: TimeInterval, _ f: @escaping () -> Void) {
        DispatchQueue.global().asyncAfter(deadline: .now() + seconds, execute: f)
    }

    /// False, and nothing was sent: connection NUMBER is not the one there is now. The event goes on the very
    /// socket looked at here, never on one that came since.
    private func publishOnce(_ event: NostrEvent, timeout: TimeInterval, on number: Int) async throws -> Bool {
        lock.lock(); let t = task; let sink = testSink; let same = connection == number; lock.unlock()
        guard t != nil || sink != nil else { throw BelfryError.relay("timeout: no connection to the relay") }
        guard same else { return false }
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            self.lock.lock()
            if let old = self.pendingOK[event.id] { old.resume(throwing: BelfryError.relay("timeout: replaced")) }
            self.pendingOK[event.id] = c
            self.lock.unlock()
            let text = "[\"EVENT\",\(event.json)]"
            if let sink { sink(text) } else { t?.send(.string(text)) { _ in } }
            self.expire(after: timeout) {
                self.lock.lock(); let w = self.pendingOK.removeValue(forKey: event.id); self.lock.unlock()
                guard let w else { return }
                w.resume(throwing: BelfryError.relay("timeout: the relay did not answer"))
                // a socket that took an EVENT and said nothing is not trusted with the next one
                if let t { self.dropSocket(t) }
            }
        }
        return true
    }

    private func waitForAuth(timeout: TimeInterval) async throws {
        let key = UUID().uuidString
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            self.lock.lock()
            if self.authEventId == "done" { self.lock.unlock(); c.resume(); return }
            self.authWaiters[key] = c
            self.lock.unlock()
            self.expire(after: timeout) {
                self.lock.lock(); let w = self.authWaiters.removeValue(forKey: key); self.lock.unlock()
                w?.resume(throwing: BelfryError.relay("timeout: sign-in to the relay"))
            }
        }
    }

    // ---- receiving ----------------------------------------------------------------------------

    /// NUMBER: the connection T is.
    private func receive(_ t: URLSessionWebSocketTask, _ number: Int) {
        t.receive { [weak self] result in
            guard let self else { return }
            switch result {
            case .failure:
                self.dropped(for: t)
            case .success(let msg):
                self.heard()
                switch msg {
                case .string(let s): self.handle(s, on: number)
                case .data(let d): self.handle(String(decoding: d, as: UTF8.self), on: number)
                @unknown default: break
                }
                self.lock.lock(); let same = self.task === t; self.lock.unlock()
                if same { self.receive(t, number) }
            }
        }
    }

    private func handle(_ text: String, on number: Int) {
        guard let arr = JSON.parse(text) as? [Any], let type = arr.first as? String else { return }
        switch type {
        case "EVENT":
            guard arr.count >= 3, let sub = arr[1] as? String, let obj = arr[2] as? [String: Any],
                  let ev = NostrEvent.from(object: obj) else { return }
            lock.lock(); let q = queries[sub]; lock.unlock()
            if let q { q.add(ev); return }
            let o = owner(sub)
            // the relay's word about a group, by the live subscription as it was last asked, signed in
            if (39000...39003).contains(ev.kind), let asking = o.asking, authed, let onGroup { onGroup(ev, asking, o.came) } else { onEvent?(o.id, ev) }
        case "EOSE":
            guard arr.count >= 2, let sub = arr[1] as? String else { return }
            lock.lock(); let q = queries[sub]; lock.unlock()
            if let q { q.finish(eose: true); return }
            let o = owner(sub, ended: true)
            if o.current { onEOSE?(o.id) } // the end of a question asked before the sign-in ends nothing
        case "OK":
            guard arr.count >= 3, let id = arr[1] as? String else { return }
            let ok = (arr[2] as? Bool) ?? ((arr[2] as? NSNumber)?.boolValue ?? false)
            let reason = arr.count > 3 ? (arr[3] as? String ?? "") : ""
            lock.lock()
            if id == authEventId {
                authEventId = ok ? "done" : nil
                let w = Array(authWaiters.values)
                authWaiters = [:]
                lock.unlock()
                if ok {
                    onSignedIn?()
                    set(.up)
                    resubscribe()
                    w.forEach { $0.resume() }
                } else {
                    onSignInRefused?(reason)
                    w.forEach { $0.resume(throwing: BelfryError.relay(reason.isEmpty ? "restricted: sign-in refused" : reason)) }
                }
                return
            }
            let c = pendingOK.removeValue(forKey: id)
            lock.unlock()
            if !ok { signInFirst(reason) }
            if ok { c?.resume() } else { c?.resume(throwing: BelfryError.relay(reason.isEmpty ? "error: refused" : reason)) }
        case "CLOSED":
            if arr.count >= 2, let sub = arr[1] as? String {
                // a one-off question the relay closed: over at once, and NOT a complete answer
                lock.lock(); let q = queries[sub]; lock.unlock()
                let reason = arr.count > 2 ? (arr[2] as? String ?? "") : ""
                q?.why = reason
                q?.finish()
                let o = q != nil ? (id: sub, current: true) : { let x = owner(sub, closed: true); return (id: x.id, current: x.current) }()
                guard o.current else { return } // one asked before the sign-in: it was asked again since
                signInFirst(reason)
                onClosed?(o.id, reason)
            }
        case "AUTH":
            guard arr.count >= 2, let challenge = arr[1] as? String, let signer = authSigner else { return }
            lock.lock(); challengedFlag = true; challengeNumber += 1; let number = challengeNumber; let cur = task; lock.unlock()
            set(.auth)
            Task {
                do {
                    let ev = try await signer.sign(Actions.relayAuth(relay: self.url, challenge: challenge))
                    self.lock.lock()
                    // a newer challenge replaced this one: its answer is the one that counts
                    let alive = (self.task === cur || self.testSink != nil) && self.challengeNumber == number
                    if alive { self.authEventId = ev.id }
                    self.lock.unlock()
                    guard alive else { return }
                    self.sendRaw("[\"AUTH\",\(ev.json)]")
                    self.expire(after: Relay.signInTimeout) { [weak self] in
                        guard let self else { return }
                        self.lock.lock()
                        let silent = self.authEventId == ev.id && self.challengeNumber == number
                        self.lock.unlock()
                        if silent { self.signInLost(cur) }
                    }
                } catch {
                    self.lock.lock(); let w = Array(self.authWaiters.values); self.authWaiters = [:]; lock.unlock()
                    w.forEach { $0.resume(throwing: error) }
                    // never leave a challenged, unauthenticated socket sitting `.up` forever
                    if let cur { self.dropSocket(cur) } else { self.set(.down) }
                }
            }
        case "NOTICE":
            break
        default:
            break
        }
    }

    /// The relay refused something with "auth-required": a challenge must come (it may be on its way).
    /// None in time: this socket would stay connected, answer pings and never show anything private.
    private func signInFirst(_ reason: String) {
        guard reason.hasPrefix("auth-required") else { return }
        watchForChallenge()
    }
    private func watchForChallenge() {
        guard authSigner != nil else { return }
        lock.lock()
        let watch = !challengedFlag && !waitsForChallenge
        if watch { waitsForChallenge = true }
        let cur = task
        lock.unlock()
        guard watch else { return }
        expire(after: Relay.signInTimeout) { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let silent = self.task === cur && !self.challengedFlag
            self.lock.unlock()
            if silent { self.signInLost(cur) }
        }
    }

    /// The belfry's relays always ask for the sign-in: a challenge must come on this connection too.
    func expectChallenge() { watchForChallenge() }
    /// Tests: the connection breaks.
    func dropForTest() { dropped(); onDisconnect?() }

    /// Connected but not signed in, and no answer: the socket is dropped, its owner connects again.
    private func signInLost(_ t: URLSessionWebSocketTask?) {
        lock.lock(); let same = task === t; let test = testSink != nil; lock.unlock()
        guard same, t != nil || test else { return }
        onSignInLost?()
        if let t { dropSocket(t) } else { dropped(); onDisconnect?() } // tests have no socket
    }

    /// One-off query up to EOSE (or the timeout).
    public func query(_ filters: [[String: Any]], timeout: TimeInterval = 8) async -> [NostrEvent] {
        await queryOutcome(filters, timeout: timeout).events
    }

    /// The events up to EOSE, or nil when the relay did not answer to EOSE in time (a timeout, a
    /// CLOSED, no connection): "nothing" counts only with an EOSE.
    public func queryComplete(_ filters: [[String: Any]], timeout: TimeInterval = 8) async -> [NostrEvent]? {
        let r = await queryOutcome(filters, timeout: timeout)
        return r.eose ? r.events : nil
    }

    /// WHY: the reason the relay closed the question with.
    func queryOutcome(_ filters: [[String: Any]], timeout: TimeInterval) async -> (events: [NostrEvent], eose: Bool, why: String) {
        let id = "q" + Crypto.random(4).hex
        let box = QueryBox()
        return await withCheckedContinuation { (c: CheckedContinuation<(events: [NostrEvent], eose: Bool, why: String), Never>) in
            box.cont = c
            box.onFinish = { [weak self] in
                guard let self else { return }
                self.lock.lock(); self.queries[id] = nil; self.lock.unlock()
                self.send(["CLOSE", id])
            }
            self.lock.lock(); self.queries[id] = box; let connected = self.task != nil || self.testSink != nil; self.lock.unlock()
            if !connected { box.finish(); return }
            self.send(["REQ", id] + filters)
            self.expire(after: timeout) { box.finish() }
        }
    }
}

/// True for the first caller only (a continuation resumed once).
final class OnceFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    func claim() -> Bool { lock.lock(); defer { lock.unlock() }; if done { return false }; done = true; return true }
}

final class QueryBox: @unchecked Sendable {
    private let lock = NSLock()
    private var events = [NostrEvent]()
    var cont: CheckedContinuation<(events: [NostrEvent], eose: Bool, why: String), Never>?
    var why = ""
    var onFinish: (() -> Void)?
    func add(_ e: NostrEvent) { lock.lock(); events.append(e); lock.unlock() }
    func finish(eose: Bool = false) {
        lock.lock()
        let c = cont
        cont = nil
        let list = events
        let f = onFinish
        lock.unlock()
        if let c { f?(); c.resume(returning: (list, eose, why)) }
    }
}

/// Runs OP; throws BelfryError.relay(MESSAGE) after SECONDS.
public func withTimeout<T: Sendable>(_ seconds: TimeInterval, _ message: String, _ op: @escaping @Sendable () async throws -> T) async throws -> T {
    try await withThrowingTaskGroup(of: T.self) { g in
        g.addTask { try await op() }
        g.addTask {
            try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            throw BelfryError.relay(message)
        }
        defer { g.cancelAll() }
        return try await g.next()!
    }
}
