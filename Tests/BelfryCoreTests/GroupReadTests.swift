import XCTest
@testable import BelfryCore

/// How a group is now is read at the moment a write leaves, on the connection it leaves on.
final class GroupReadTests: XCTestCase {
    private func sk(_ n: String) -> Data { Crypto.sha256(Data("group-read-\(n)".utf8)) }
    private func pk(_ n: String) -> String { Enc.pub(sk(n)) }
    private var g = "pod-garden-1a2b"
    private let square = "general"

    /// A groups relay: keeps what it is given, asks for the sign-in, says how a group is only to a question
    /// of its own (its live subscriptions say nothing: the news is always late).
    private final class Wire: @unchecked Sendable {
        private let lock = NSLock()
        private var _meta = [NostrEvent](), _silent = false, _frames = [String](), _asked = 0
        var meta: [NostrEvent] { get { lock.withLock { _meta } } set { lock.withLock { _meta = newValue } } }
        var silent: Bool { get { lock.withLock { _silent } } set { lock.withLock { _silent = newValue } } }
        /// "AUTH", "read", "EVENT <kind>", in the order they came.
        var frames: [String] { lock.withLock { _frames } }
        enum Live { case nothing, beforeSignIn, always }
        /// What the live subscriptions say of the groups.
        var live = Live.nothing
        /// The first question is answered, then the socket is lost.
        private var _cut = false
        var cut: Bool { get { lock.withLock { _cut } } set { lock.withLock { _cut = newValue } } }
        /// What the relay says once the socket was lost.
        var afterCut: [NostrEvent]?
        /// A 9007 came.
        var made: (() -> Void)?
        private var _most = 0
        /// The most groups one question named.
        var most: Int { lock.withLock { _most } }
        /// What the relay says comes in the order it said it.
        private let line = DispatchQueue(label: "group-read-wire")
        private var _sub = "", _relay: Relay?
        /// The newest connection.
        var last: Relay? { lock.withLock { _relay } }
        /// The relay says EV on the live subscription as it was last asked; it is there when this returns.
        func say(_ ev: NostrEvent) { let (r, s) = lock.withLock { (_relay, _sub) }; line.sync { r?.receiveForTest("[\"EVENT\",\"\(s)\",\(ev.json)]") } }
        /// The relay closes the live subscription; the engine asks again after two minutes.
        func closeLive() { let (r, s) = lock.withLock { (_relay, _sub) }; line.sync { r?.receiveForTest("[\"CLOSED\",\"\(s)\",\"rate-limited: slow down\"]") } }
        var reads: Int { frames.filter { $0 == "read" }.count }
        private var _texts = ""
        func heard(_ text: String) -> Bool { lock.withLock { _texts.contains(text) } }

        func relay() -> Relay {
            let r = Relay(url: "wss://groups.example.org")
            lock.withLock { _relay = r }
            r.testSink = { [weak self, weak r] text in
                guard let self, let a = JSON.parse(text) as? [Any], let what = a.first as? String else { return }
                self.lock.withLock { self._texts += text }
                var out = [String]()
                switch what {
                case "AUTH", "EVENT":
                    guard let ev = a.last as? [String: Any], let id = ev["id"] as? String else { return }
                    self.lock.withLock { self._frames.append(what == "AUTH" ? what : "EVENT \(ev["kind"] as? Int ?? -1)") }
                    out = ["[\"OK\",\"\(id)\",true,\"\"]"]
                    if what == "EVENT", ev["kind"] as? Int == 9007 { self.made?() }
                case "REQ":
                    guard let sub = a[1] as? String else { return }
                    if sub.hasPrefix("live-groups") { self.lock.withLock { self._sub = sub } }
                    if sub.hasPrefix("q"), let f = a.last as? [String: Any], (f["kinds"] as? [Int]) == [39000] {
                        self.lock.withLock { self._frames.append("read") }
                        if self.silent { return }
                        let ids = f["#d"] as? [String] ?? []
                        self.lock.withLock { self._most = max(self._most, ids.count) }
                        out = self.meta.filter { ids.contains($0.tag("d") ?? "") }.map { "[\"EVENT\",\"\(sub)\",\($0.json)]" }
                    }
                    if !sub.hasPrefix("q"), self.live == .always || (self.live == .beforeSignIn && !self.frames.contains("AUTH")) {
                        out = self.meta.map { "[\"EVENT\",\"\(sub)\",\($0.json)]" }
                    }
                    out.append("[\"EOSE\",\"\(sub)\"]")
                    if sub.hasPrefix("q"), (a.last as? [String: Any])?["kinds"] as? [Int] == [39000], self.cut {
                        self.cut = false
                        if let m = self.afterCut { self.meta = m }
                        self.line.async { for o in out { r?.receiveForTest(o) }; r?.dropForTest() }
                        return
                    }
                default: break
                }
                self.line.async { for o in out { r?.receiveForTest(o) } }
            }
            line.asyncAfter(deadline: .now() + 0.05) { r.receiveForTest(#"["AUTH","c1"]"#) }
            return r
        }
    }

    private func meta(_ group: String, _ at: Int, isPrivate: Bool) throws -> NostrEvent {
        try Enc.signWith(sk("relay"), kind: 39000, createdAt: at, tags: [["d", group], ["name", "Garden"]] + (isPrivate ? [["private"], ["closed"]] : [["public"], ["open"]]), content: "")
    }

    /// Sam's phone, offline, on a belfry that encrypts; it holds both groups, open, and the screens' snapshot of them.
    private func sam(guest: Bool, relayKey: Bool = true) throws -> SyncEngine {
        var cfg = BelfryConfig.defaults(domain: "example.org")
        cfg.belfryKey = pk("belfry")
        cfg.groupsKeyHex = pk("relay")
        cfg.encryptedFormat = 3
        let e = SyncEngine(config: cfg, db: try Database.memory(), signer: try LocalSigner(secret: sk("sam")), localOnly: false,
                           attachmentsDir: FileManager.default.temporaryDirectory)
        if relayKey { e.setGroupsRelayKey(pk("relay")) }
        e.setOnline(false)
        _ = e.add([try meta(g, 1000, isPrivate: false), try meta(square, 1000, isPrivate: false)])
        let d = Derive(events: e.snapshot(), context: WorldContext(me: e.me, groupsKey: pk("relay"))), data = e.dataVersion
        if guest { e.setGuestSession(true, from: d, data: data) } else {
            let enc = EncEngine(engine: e, deviceSecret: sk("sam-phone"))
            enc.assumeRead = true
            enc.formatRead(3, at: Date())
            enc.setWorld(from: d, data: data, answered: [])
            // no way to encrypt here: what must not go plain waits, its file too
            e.groupMode = { enc.groupMode($0) == .plain ? .plain : .hold }
        }
        return e
    }
    private func post(_ e: SyncEngine, _ text: String, in group: String, files: [Attachment] = []) {
        _ = e.enqueue(Draft(.groups, kind: 9, content: text, tags: [["h", group]]), attachments: files)
    }
    private func pushing(_ e: SyncEngine, _ seconds: Int, _ ok: () -> Bool) async throws -> Bool {
        for _ in 0..<seconds {
            await e.flush()
            for _ in 0..<20 { if ok() { return true }; try await Task.sleep(nanoseconds: 50_000_000) }
        }
        return ok()
    }

    private final class Files: URLProtocol, @unchecked Sendable {
        nonisolated(unsafe) static var uploads = 0
        override class func canInit(with request: URLRequest) -> Bool { request.httpMethod == "PUT" }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func stopLoading() {}
        override func startLoading() {
            Files.uploads += 1
            guard let u = request.url, let r = HTTPURLResponse(url: u, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil) else { return }
            client?.urlProtocol(self, didReceive: r, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(#"{"url":"https://blossom.example.org/f1"}"#.utf8))
            client?.urlProtocolDidFinishLoading(self)
        }
    }

    /// INLOG: how the news comes: already in the log, or only on the relay.
    private func turnsPrivate(guest: Bool, inLog: Bool) async throws {
        URLProtocol.registerClass(Files.self)
        Files.uploads = 0
        defer { URLProtocol.unregisterClass(Files.self) }
        let e = try sam(guest: guest), wire = Wire(), who = "\(guest ? "guest" : "member"), \(inLog ? "in the log" : "on the relay")"
        defer { e.stop() }
        let name = "group-read-\(guest)-\(inLog).txt"
        try Data("the plan".utf8).write(to: FileManager.default.temporaryDirectory.appendingPathComponent(name))
        post(e, "for the garden only", in: g)
        post(e, "with a file", in: g, files: [Attachment(file: name, name: name, mime: "text/plain", size: 8)])
        post(e, "hello square", in: square)
        let turned = try meta(g, 2000, isPrivate: true)
        wire.meta = [turned, try meta(square, 1000, isPrivate: false)]
        if inLog { _ = e.add([turned]) }
        e.makeRelay = { _ in wire.relay() }
        e.setOnline(true)
        let went = try await pushing(e, 10) { wire.frames.contains("EVENT 9") }
        XCTAssertTrue(went, "the open group's message waits too (\(who)): \(e.outboxItems().map(\.error))")
        for _ in 0..<3 { await e.flush() }
        XCTAssertEqual(wire.frames.filter { $0 == "EVENT 9" }.count, 1, who)
        XCTAssertTrue(wire.heard("hello square"), who)
        XCTAssertFalse(wire.heard("for the garden only"), who)
        XCTAssertFalse(wire.heard("with a file"), who)
        XCTAssertEqual(Files.uploads, 0, "the file left before its message was looked at (\(who))")
        XCTAssertEqual(e.outboxItems().map(\.status), [.queued, .queued], who)
        XCTAssertTrue(e.outboxItems().allSatisfy { $0.error == SyncEngine.encHold }, "\(who): \(e.outboxItems().map(\.error))")
    }
    func testAGuestsWriteReadsTheLogAsItIsNow() async throws { try await turnsPrivate(guest: true, inLog: true) }
    func testAGuestsWriteWaitsForTheGroupOnThisConnection() async throws { try await turnsPrivate(guest: true, inLog: false) }
    func testAMembersWriteReadsTheLogAsItIsNow() async throws { try await turnsPrivate(guest: false, inLog: true) }
    func testAMembersWriteWaitsForTheGroupOnThisConnection() async throws { try await turnsPrivate(guest: false, inLog: false) }

    /// A channel, not a group by its id, that is private: the same.
    func testAPrivateChannelGetsNothingReadable() async throws {
        g = "board-5d1e"
        for guest in [true, false] { for inLog in [true, false] { try await turnsPrivate(guest: guest, inLog: inLog) } }
        // and the engine itself: encrypted from its own look at the log, its members known
        let e = try sam(guest: false)
        defer { e.stop() }
        _ = e.add([try meta(g, 2000, isPrivate: true), try Enc.signWith(sk("relay"), kind: 39002, createdAt: 2000, tags: [["d", g], ["p", e.me], ["p", pk("lina")]], content: "")])
        let world = EncEngine.World.of(Derive(events: e.snapshot(), context: WorldContext(me: e.me, groupsKey: pk("relay"))), answered: [])
        XCTAssertEqual(world.privateIds, [g])
        XCTAssertEqual(world.members[g], [e.me, pk("lina")])
    }

    /// An application's thread, a hosts' group and an event's chat, all private: nothing leaves, and no
    /// ordinary group key is made, not by the outbox, a button, typing, a receipt or a seen mark.
    func testGroupsWithRulesOfTheirOwnGetNoOrdinaryKey() async throws {
        for (h, own) in [("pod-hosts-demo-4b7a", true), ("pod-apply-demo-7c2e", true), ("ev-gwday1", false)] {
            let e = try sam(guest: false), wire = Wire()
            defer { e.stop() }
            let turned = try meta(h, 2000, isPrivate: true)
            wire.meta = [turned, try meta(square, 1000, isPrivate: false)]
            _ = e.add([turned, try Enc.signWith(sk("relay"), kind: 39002, createdAt: 2000, tags: [["d", h], ["p", e.me], ["p", pk("lina")]], content: "")])
            let enc = EncEngine(engine: e, deviceSecret: sk("sam-phone"))
            enc.assumeRead = true
            enc.formatRead(3, at: Date())
            enc.setWorld(from: Derive(events: e.snapshot(), context: WorldContext(me: e.me, groupsKey: pk("relay"))), data: e.dataVersion, answered: [])
            e.groupMode = { enc.groupMode($0) }
            e.groupWrap = { try await enc.wrapForGroup($0) }
            XCTAssertTrue(enc.isPrivateForSend(h), "the control: it is private")
            let words = EventTemplate(kind: 9, content: "between us", tags: [["h", h]], createdAt: .now)
            XCTAssertEqual(e.writeMode(words), .hold, h)
            do { _ = try await enc.wrapForGroup(words); XCTFail("a key was made for \(h)") } catch {}
            XCTAssertNil(enc.typingForGroup(h, rumor: NostrEvent(pubkey: e.me, createdAt: .now, kind: Typing.kind, tags: [["h", h]], content: "")))

            post(e, "between us", in: h)
            _ = e.enqueue(Draft(kind: Receipts.privateKind, tags: [["h", h]]))
            if own { _ = e.enqueue(Actions.seen(h)); XCTAssertTrue(e.outboxItems().isEmpty, "queued in \(h)") }
            post(e, "hello square", in: square)
            e.makeRelay = { _ in wire.relay() }
            e.setOnline(true)
            let went = try await pushing(e, 10) { wire.heard("hello square") }
            XCTAssertTrue(went)
            do { _ = try await e.publishNow(Draft(kind: 7, content: "pressed", tags: [["h", h]])); XCTFail("a button's press left in \(h)") } catch {}
            await e.flush()
            XCTAssertEqual(wire.frames.filter { $0.hasPrefix("EVENT") }, ["EVENT 9"], h)
            XCTAssertFalse(wire.heard("between us"))
            XCTAssertFalse(wire.heard("pressed"))
            XCTAssertEqual(enc.keyCount, 0, h)
            XCTAssertEqual(e.outboxItems().count, own ? 0 : 2, "what a person wrote in an event's chat waits")
        }
    }

    /// Signed in, then one question for all groups that wait, then the messages; asked again on a new connection only.
    func testOneQuestionPerConnection() async throws {
        let e = try sam(guest: false), wire = Wire()
        defer { e.stop() }
        wire.meta = [try meta(g, 1000, isPrivate: false), try meta(square, 1000, isPrivate: false)]
        e.makeRelay = { _ in wire.relay() }
        e.setOnline(true)
        await e.connect(.groups)
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(wire.reads, 0, "asked with nothing to send")
        e.setOnline(false)
        post(e, "one", in: g)
        post(e, "two", in: square)
        e.setOnline(true)
        let went = try await pushing(e, 10) { e.outboxItems().isEmpty }
        XCTAssertTrue(went, "\(e.outboxItems().map(\.error))")
        post(e, "three", in: g)
        let again = try await pushing(e, 10) { e.outboxItems().isEmpty }
        XCTAssertTrue(again)
        XCTAssertEqual(wire.frames.filter { $0 != "AUTH" }, ["read", "EVENT 9", "EVENT 9", "EVENT 9"])
        XCTAssertEqual(wire.frames.first, "AUTH", "asked before the sign-in")
    }

    /// No answer: it waits, and goes once there is one.
    func testNoAnswerItWaits() async throws {
        let before = SyncEngine.groupReadTimeout
        SyncEngine.groupReadTimeout = 0.5
        defer { SyncEngine.groupReadTimeout = before }
        for guest in [true, false] {
            let e = try sam(guest: guest), wire = Wire()
            defer { e.stop() }
            wire.meta = [try meta(g, 1000, isPrivate: false)]
            wire.silent = true
            post(e, "is it open?", in: g)
            e.makeRelay = { _ in wire.relay() }
            e.setOnline(true)
            let waits = try await pushing(e, 10) { e.outboxItems().first?.error == SyncEngine.groupUnread }
            XCTAssertTrue(waits)
            XCTAssertFalse(wire.heard("is it open?"))
            wire.silent = false
            let went = try await pushing(e, 20) { e.outboxItems().isEmpty }
            XCTAssertTrue(went)
            XCTAssertEqual(wire.frames.filter { $0 == "EVENT 9" }.count, 1)
        }
    }

    /// A group the relay no longer gives to this account gets nothing.
    func testAGroupThatIsNotThereAnyMore() async throws {
        let e = try sam(guest: true), wire = Wire()
        defer { e.stop() }
        wire.meta = [try meta(square, 1000, isPrivate: false)]
        post(e, "still here?", in: g)
        e.makeRelay = { _ in wire.relay() }
        e.setOnline(true)
        let failed = try await pushing(e, 10) { e.outboxItems().first?.status == .failed }
        XCTAssertTrue(failed)
        XCTAssertEqual(e.outboxItems().first?.error, SyncEngine.groupGone)
        XCTAssertFalse(wire.heard("still here?"))
    }

    /// A group made offline with a message in it: the relay's own word of it comes some seconds late. Both
    /// arrive, in order, and nothing reads "Not sent".
    func testAGroupMadeOfflineWithAMessageInIt() async throws {
        do {
            let e = try sam(guest: false), wire = Wire(), new = "pod-choir-7c7c"
            defer { e.stop() }
            let failed = Failed()
            e.onFailed = { failed.add($0.localId) }
            _ = e.enqueue(Draft(.groups, kind: 9007, tags: [["h", new]]))
            _ = e.enqueue(Draft(.groups, kind: 9002, tags: [["h", new], ["name", "Choir"], ["public"], ["open"]]))
            post(e, "first song", in: new)
            let word = try meta(new, 3000, isPrivate: false)
            wire.made = { DispatchQueue.global().asyncAfter(deadline: .now() + 2) { wire.meta = [word] } }
            e.makeRelay = { _ in wire.relay() }
            e.setOnline(true)
            let waits = try await pushing(e, 10) { e.outboxItems().first?.error == SyncEngine.groupNotYet }
            XCTAssertTrue(waits, "\(e.outboxItems().map(\.error))")
            XCTAssertFalse(wire.heard("first song"))
            let went = try await pushing(e, 20) { e.outboxItems().isEmpty }
            XCTAssertTrue(went, "\(e.outboxItems().map(\.error))")
            XCTAssertEqual(wire.frames.filter { $0.hasPrefix("EVENT") }, ["EVENT 9007", "EVENT 9002", "EVENT 9"])
            XCTAssertEqual(failed.ids, [], "something read Not sent")
        }
    }
    private final class Failed: @unchecked Sendable {
        private let lock = NSLock()
        private var _ids = [String]()
        var ids: [String] { lock.withLock { _ids } }
        func add(_ id: String) { lock.withLock { _ids.append(id) } }
    }

    /// Set up more than two minutes ago, over a restart, and still not there: "Not sent".
    func testAGroupThatNeverCame() async throws {
        let e = try sam(guest: false), wire = Wire(), new = "pod-choir-7c7c", start = Int.now
        defer { e.stop() }
        final class Clock: @unchecked Sendable { var now = 0 }
        let clock = Clock()
        clock.now = start
        e.outboxNow = { clock.now }
        _ = e.enqueue(Draft(.groups, kind: 9007, tags: [["h", new]]))
        _ = e.enqueue(Draft(.groups, kind: 9002, tags: [["h", new], ["name", "Choir"], ["public"], ["open"]]))
        post(e, "first song", in: new)
        e.makeRelay = { _ in wire.relay() }
        e.setOnline(true)
        let waits = try await pushing(e, 10) { e.outboxItems().first?.error == SyncEngine.groupNotYet }
        XCTAssertTrue(waits)
        XCTAssertNotNil(e.db.get("groups-set-up", as: [String: Int].self)?[new], "forgotten at a restart")
        clock.now += 119
        for _ in 0..<2 { await e.flush() }
        XCTAssertEqual(e.outboxItems().first?.status, .queued)
        clock.now += 60
        let failed = try await pushing(e, 10) { e.outboxItems().first?.status == .failed }
        XCTAssertTrue(failed)
        XCTAssertEqual(e.outboxItems().first?.error, SyncEngine.groupGone)
        XCTAssertFalse(wire.heard("first song"))
    }

    /// More groups wait than one question names: the others are asked about when their turn comes, never sent unasked.
    func testMoreGroupsThanOneQuestionNames() async throws {
        let e = try sam(guest: false), wire = Wire()
        defer { e.stop() }
        let ids = (0..<60).map { String(format: "pod-many-%04d", $0) }
        _ = e.add(try ids.map { try meta($0, 1000, isPrivate: false) })
        // the last one turned private meanwhile
        wire.meta = try ids.map { try meta($0, 2000, isPrivate: $0 == ids[59]) }
        for id in ids { post(e, "to \(id).", in: id) }
        e.makeRelay = { _ in wire.relay() }
        e.setOnline(true)
        let went = try await pushing(e, 40) { e.outboxItems().count == 1 }
        XCTAssertTrue(went, "\(e.outboxItems().count) left")
        await e.flush()
        // the private one, once known, has the live subscription asked again: one question more
        XCTAssertLessThanOrEqual(wire.reads, 4)
        XCTAssertEqual(wire.most, 50)
        XCTAssertEqual(wire.frames.filter { $0 == "EVENT 9" }.count, 59)
        XCTAssertTrue(wire.heard("to \(ids[50])."))
        XCTAssertFalse(wire.heard("to \(ids[59])."))
    }

    /// Another key's word of the group is not the relay's: nothing goes on it, and the key is asked for again.
    func testOnlyTheRelaysOwnWordCounts() async throws {
        for guest in [true, false] {
            let e = try sam(guest: guest), wire = Wire()
            defer { e.stop() }
            let other = try Enc.signWith(sk("someone"), kind: 39000, createdAt: 3000, tags: [["d", g], ["name", "Garden"], ["public"], ["open"]], content: "")
            final class Asked: @unchecked Sendable { let lock = NSLock(); private var n = 0; func one() { lock.withLock { n += 1 } }; var count: Int { lock.withLock { n } } }
            let asked = Asked(), key = pk("relay")
            e.askRelayKey = { _ in asked.one(); return key }
            wire.meta = [other]
            post(e, "is it open?", in: g)
            e.makeRelay = { _ in wire.relay() }
            e.setOnline(true)
            let waits = try await pushing(e, 10) { e.outboxItems().first?.error == SyncEngine.groupUnread && asked.count > 0 }
            XCTAssertTrue(waits, "\(e.outboxItems().map(\.error)), asked \(asked.count)")
            XCTAssertFalse(wire.heard("is it open?"))
            XCTAssertFalse(e.snapshot().contains { $0.id == other.id }, "taken in")
            wire.meta = [other, try meta(g, 2000, isPrivate: true)]
            let held = try await pushing(e, 10) { e.outboxItems().first?.error == SyncEngine.encHold }
            XCTAssertTrue(held, "\(e.outboxItems().map(\.error))")
            XCTAssertFalse(wire.heard("is it open?"))
        }
    }

    /// The relay's key is not known yet: nothing counts as read; it goes once the key is there.
    func testTheRelaysKeyIsNotKnownYet() async throws {
        let e = try sam(guest: false, relayKey: false), wire = Wire(), key = pk("relay")
        defer { e.stop() }
        final class Known: @unchecked Sendable { let lock = NSLock(); private var k: String?; var key: String? { get { lock.withLock { k } } set { lock.withLock { k = newValue } } } }
        let known = Known()
        e.setGroupsRelayKey("") // forgotten below
        e.askRelayKey = { _ in known.key }
        wire.meta = [try meta(g, 1000, isPrivate: false)]
        post(e, "is it open?", in: g)
        e.makeRelay = { _ in wire.relay() }
        e.setOnline(true)
        let waits = try await pushing(e, 10) { e.outboxItems().first?.error == SyncEngine.groupUnread && wire.reads > 1 }
        XCTAssertTrue(waits)
        XCTAssertFalse(wire.heard("is it open?"))
        known.key = key
        let went = try await pushing(e, 20) { e.outboxItems().isEmpty }
        XCTAssertTrue(went, "\(e.outboxItems().map(\.error))")
    }

    /// The socket is lost between the answer and the send; the group turned private meanwhile.
    func testAnAnswerCountsForItsOwnSocketOnly() async throws {
        for guest in [true, false] {
            let e = try sam(guest: guest), wire = Wire()
            defer { e.stop() }
            wire.meta = [try meta(g, 1000, isPrivate: false)]
            wire.afterCut = [try meta(g, 2000, isPrivate: true)]
            wire.cut = true
            post(e, "for the garden only", in: g)
            e.makeRelay = { _ in wire.relay() }
            e.setOnline(true)
            let held = try await pushing(e, 20) { e.outboxItems().first?.error == SyncEngine.encHold }
            XCTAssertTrue(held, "\(e.outboxItems().map(\.error)), \(wire.reads) reads")
            XCTAssertFalse(wire.heard("for the garden only"))
        }
    }

    /// The same on one connection object that is opened again: the old answer is not noted, and an event
    /// that was allowed on the old socket is looked at again before it goes on the new one.
    func testTheConnectionItself() async throws {
        final class Seen: @unchecked Sendable { let lock = NSLock(); private var l = [String](); func add(_ s: String) { lock.withLock { l.append(s) } }; var all: [String] { lock.withLock { l } } }
        let seen = Seen(), r = Relay(url: "wss://groups.example.org")
        r.testSink = { [weak r] text in
            guard let a = JSON.parse(text) as? [Any], a.first as? String == "EVENT", let id = (a.last as? [String: Any])?["id"] as? String else { return }
            seen.add("EVENT")
            DispatchQueue.global().async { r?.receiveForTest("[\"OK\",\"\(id)\",true,\"\"]") }
        }
        try await r.connect()
        XCTAssertFalse(r.noteRead([g], asking: r.groupsAsking, answer: true), "nothing would bring its next change")
        r.subscribe("live-groups", filters: [SyncEngine.metadataFilter])
        let first = r.groupsAsking
        XCTAssertFalse(r.noteRead([g], asking: first, answer: true), "the relay did not take it yet")
        r.receiveForTest(#"["EOSE","live-groups"]"#)
        XCTAssertTrue(r.noteRead([g], asking: first, answer: true))
        XCTAssertTrue(r.hasRead(g))
        r.dropForTest()
        XCTAssertFalse(r.hasRead(g))
        try await r.connect()
        XCTAssertFalse(r.noteRead([g], asking: first, answer: true), "an answer of the lost socket")
        XCTAssertFalse(r.hasRead(g))

        let ev = try meta(g, 1000, isPrivate: false)
        try await r.publish(ev, before: {
            seen.add("before")
            if seen.all.count == 1 { r.dropForTest(); try await r.connect() }
        })
        XCTAssertEqual(seen.all, ["before", "before", "EVENT"])
    }

    /// Readable typing goes only where the group was read on this connection; it never asks, and nothing waits.
    func testTypingWaitsForNothing() async throws {
        let e = try sam(guest: false), wire = Wire()
        defer { e.stop() }
        wire.meta = [try meta(g, 1000, isPrivate: false), try meta(square, 1000, isPrivate: false)]
        e.makeRelay = { _ in wire.relay() }
        e.setOnline(true)
        await e.connect(.groups)
        try await Task.sleep(nanoseconds: 300_000_000)
        func typing(_ h: String) throws -> NostrEvent { try Enc.signWith(sk("sam"), kind: Typing.kind, createdAt: .now, tags: Typing.tags(group: h, root: nil, stop: false), content: "") }
        await e.publishTyping(try typing(g), to: .groups)
        XCTAssertEqual(wire.reads, 0)
        XCTAssertFalse(wire.frames.contains("EVENT \(Typing.kind)"))
        XCTAssertTrue(e.outboxItems().isEmpty)
        post(e, "hello", in: g)
        let went = try await pushing(e, 10) { e.outboxItems().isEmpty }
        XCTAssertTrue(went)
        await e.publishTyping(try typing(g), to: .groups)
        await e.publishTyping(try typing(square), to: .groups)
        XCTAssertEqual(wire.frames.filter { $0 == "EVENT \(Typing.kind)" }.count, 1, "in the group that was read, not in the other")
        // it turns private: no more
        _ = e.add([try meta(g, 2000, isPrivate: true)])
        await e.publishTyping(try typing(g), to: .groups)
        XCTAssertEqual(wire.frames.filter { $0 == "EVENT \(Typing.kind)" }.count, 1)
    }

    /// The live subscription says how the groups are at the start of every connection: typing goes at once, and
    /// the first message needs no question of its own. Not what came before the sign-in, nor by another key.
    func testWhatTheLiveSubscriptionSaysCounts() async throws {
        func typing(_ h: String) throws -> NostrEvent { try Enc.signWith(sk("sam"), kind: Typing.kind, createdAt: .now, tags: Typing.tags(group: h, root: nil, stop: false), content: "") }
        func start(_ live: Wire.Live, _ meta: [NostrEvent]) async throws -> (SyncEngine, Wire) {
            let e = try sam(guest: false), wire = Wire()
            wire.live = live
            wire.meta = meta
            e.makeRelay = { _ in wire.relay() }
            e.setOnline(true)
            await e.connect(.groups)
            try await Task.sleep(nanoseconds: 1_000_000_000)
            return (e, wire)
        }
        let typed = "EVENT \(Typing.kind)", open = try meta(g, 1000, isPrivate: false)
        let (e, wire) = try await start(.always, [open])
        defer { e.stop() }
        await e.publishTyping(try typing(g), to: .groups)
        XCTAssertEqual(wire.frames.filter { $0 == typed }.count, 1)
        post(e, "hello", in: g)
        let went = try await pushing(e, 10) { e.outboxItems().isEmpty }
        XCTAssertTrue(went)
        XCTAssertEqual(wire.reads, 0, "asked although it was said")

        let other = try Enc.signWith(sk("someone"), kind: 39000, createdAt: 3000, tags: [["d", g], ["name", "Garden"], ["public"], ["open"]], content: "")
        let cases: [(Wire.Live, [NostrEvent], String)] = [
            (.always, [try meta(g, 2000, isPrivate: true)], "it is private"),
            (.beforeSignIn, [open], "said before the sign-in"),
            (.always, [other], "by another key"),
        ]
        for (live, meta, why) in cases {
            let (e, wire) = try await start(live, meta)
            defer { e.stop() }
            await e.publishTyping(try typing(g), to: .groups)
            XCTAssertFalse(wire.frames.contains(typed), why)
        }
    }

    /// Signed in, the group read, a first message out.
    private func reading(_ wire: Wire, relayKey: Bool = true) async throws -> SyncEngine {
        let e = try sam(guest: false, relayKey: relayKey)
        wire.meta = [try meta(g, 1000, isPrivate: false), try meta(square, 1000, isPrivate: false)]
        e.makeRelay = { _ in wire.relay() }
        e.setOnline(true)
        return e
    }
    private func sent(_ e: SyncEngine, _ text: String) async throws {
        post(e, text, in: g)
        let went = try await pushing(e, 10) { e.outboxItems().isEmpty }
        XCTAssertTrue(went, "\(text): \(e.outboxItems().map(\.error))")
    }
    private func held(_ e: SyncEngine, _ wire: Wire, _ text: String) async throws {
        post(e, text, in: g)
        let waits = try await pushing(e, 10) { e.outboxItems().first?.error == SyncEngine.encHold }
        XCTAssertTrue(waits, "\(e.outboxItems().map(\.error))")
        XCTAssertFalse(wire.heard(text))
    }
    private func pressed(_ e: SyncEngine, _ wire: Wire, _ text: String) async {
        do { _ = try await e.publishNow(Draft(.groups, kind: 9, content: text, tags: [["h", g]])); XCTFail("\(text): it left") } catch {}
        XCTAssertFalse(wire.heard(text))
    }
    private func types(_ e: SyncEngine) async throws {
        await e.publishTyping(try Enc.signWith(sk("sam"), kind: Typing.kind, createdAt: .now, tags: Typing.tags(group: g, root: nil, stop: false), content: ""), to: .groups)
    }

    /// The relay ended the live subscription, the socket stays: nothing would bring a change, so each write asks
    /// for itself, and what one was told does not serve the next.
    func testWithoutTheLiveSubscriptionAReadServesOneWrite() async throws {
        let wire = Wire(), e = try await reading(wire)
        defer { e.stop() }
        try await sent(e, "one")
        XCTAssertTrue(wire.last?.hasRead(g) == true, "the control: it is marked")
        let before = wire.reads
        wire.closeLive()
        XCTAssertFalse(wire.last?.hasRead(g) == true, "the mark outlived the subscription")
        try await types(e)
        XCTAssertFalse(wire.frames.contains("EVENT \(Typing.kind)"))
        try await sent(e, "two")
        XCTAssertGreaterThan(wire.reads, before)
        XCTAssertFalse(wire.last?.hasRead(g) == true, "a lasting mark with no subscription")
        wire.meta = [try meta(g, 2000, isPrivate: true)]
        try await held(e, wire, "for the garden only")
    }

    /// The live subscription asked again on the same socket: the marks go at that moment, and what still comes
    /// from the asking before marks nothing.
    func testAskedAgainTheMarksGo() async throws {
        let wire = Wire(), e = try await reading(wire)
        defer { e.stop() }
        try await sent(e, "one")
        XCTAssertTrue(wire.last?.hasRead(g) == true, "the control: it is marked")
        wire.meta = [try meta(g, 2000, isPrivate: true)]
        e.refreshFilters(.groups)
        XCTAssertFalse(wire.last?.hasRead(g) == true)
        try await types(e)
        XCTAssertFalse(wire.frames.contains("EVENT \(Typing.kind)"))
        try await held(e, wire, "for the garden only")

        final class Said: @unchecked Sendable { let lock = NSLock(); private var l = [Int](); func add(_ n: Int) { lock.withLock { l.append(n) } }; var all: [Int] { lock.withLock { l } } }
        let r = Relay(url: "wss://groups.example.org"), said = Said(), signer = try LocalSigner(secret: sk("sam"))
        let ids = Said()
        r.authSigner = signer
        r.onGroup = { _, n, _ in said.add(n) }
        r.testSink = { [weak r] text in
            guard let a = JSON.parse(text) as? [Any], a.first as? String == "AUTH", let id = (a.last as? [String: Any])?["id"] as? String else { return }
            DispatchQueue.global().async { r?.receiveForTest("[\"OK\",\"\(id)\",true,\"\"]"); ids.add(1) }
        }
        try await r.connect()
        r.subscribe("live-groups", filters: [SyncEngine.metadataFilter])
        r.receiveForTest(#"["AUTH","c1"]"#)
        try await r.untilSignedIn()
        for _ in 0..<100 where ids.all.isEmpty { try await Task.sleep(nanoseconds: 10_000_000) }
        let ev = try meta(g, 1000, isPrivate: false), first = r.groupsAsking
        r.receiveForTest("[\"EVENT\",\"live-groups~1\",\(ev.json)]")
        XCTAssertEqual(said.all, [first])
        r.subscribe("live-groups", filters: [SyncEngine.metadataFilter])
        r.receiveForTest("[\"EVENT\",\"live-groups~1\",\(ev.json)]")
        r.receiveForTest(#"["EOSE","live-groups~1"]"#)
        XCTAssertEqual(said.all, [first], "from the asking before")
        XCTAssertFalse(r.noteRead([g], asking: first, answer: false))
        XCTAssertFalse(r.noteRead([g], asking: r.groupsAsking, answer: true), "ended by the asking before")
        r.receiveForTest(#"["EOSE","live-groups~2"]"#)
        XCTAssertTrue(r.noteRead([g], asking: r.groupsAsking, answer: true))
        // one that leaves groups out brings no news of them
        r.subscribe("live-groups", filters: [["kinds": [39000], "#d": [square]]])
        r.receiveForTest(#"["EOSE","live-groups~3"]"#)
        XCTAssertFalse(r.noteRead([g], asking: r.groupsAsking, answer: true))
    }

    /// The group is marked, and the news that it is private just came: it is not in the log yet.
    func testNewsOnItsWayIsWaitedFor() async throws {
        for how in ["a press", "typing", "a message"] {
            let wire = Wire(), e = try await reading(wire)
            defer { e.stop() }
            try await sent(e, "one")
            XCTAssertTrue(wire.last?.hasRead(g) == true, "the control: it is marked")
            let typed = "EVENT \(Typing.kind)"
            wire.say(try meta(g, 2000, isPrivate: true))
            switch how {
            case "a press": await pressed(e, wire, "for the garden only")
            case "typing": try await types(e); XCTAssertFalse(wire.frames.contains(typed))
            default: try await held(e, wire, "for the garden only")
            }
        }
    }

    /// The same while its signature is checked or it is written: longer than the buffer.
    func testNewsBeingStoredIsWaitedFor() async throws {
        let wire = Wire(), e = try await reading(wire), gate = DispatchSemaphore(value: 0)
        defer { e.stop() }
        try await sent(e, "one")
        let news = try meta(g, 2000, isPrivate: true)
        e.encRefuse = { ev in if ev.id == news.id { gate.wait() }; return false }
        DispatchQueue.global().async { _ = e.add([news]) }
        try await Task.sleep(nanoseconds: 200_000_000)
        try await types(e)
        XCTAssertFalse(wire.frames.contains("EVENT \(Typing.kind)"))
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.5) { gate.signal() }
        await pressed(e, wire, "for the garden only")
    }

    /// An older word of the relay said again: no mark, the newest held is another one.
    func testAnOlderWordSaidAgainMarksNothing() async throws {
        let wire = Wire(), e = try await reading(wire)
        defer { e.stop() }
        await e.connect(.groups)
        try await Task.sleep(nanoseconds: 500_000_000)
        XCTAssertFalse(wire.last?.hasRead(g) == true)
        _ = e.add([try meta(g, 2000, isPrivate: true)])
        wire.say(try meta(g, 1000, isPrivate: false))
        try await Task.sleep(nanoseconds: 500_000_000)
        XCTAssertFalse(wire.last?.hasRead(g) == true)
        wire.say(try meta(square, 1000, isPrivate: false))
        try await Task.sleep(nanoseconds: 500_000_000)
        XCTAssertTrue(wire.last?.hasRead(square) == true, "the control")
    }

    /// The phone is full: the news is not on the disk, but every decision is taken from what is in memory.
    func testNewsThatCannotBeWrittenCounts() async throws {
        let wire = Wire(), e = try await reading(wire)
        defer { e.stop() }
        try await sent(e, "one")
        e.db.close()
        wire.say(try meta(g, 2000, isPrivate: true))
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertFalse(e.writeOwed(), "the control: it can't be written")
        await pressed(e, wire, "for the garden only")
        try await types(e)
        XCTAssertFalse(wire.frames.contains("EVENT \(Typing.kind)"))
    }

    // ---- two copies of one second ----

    /// Two 39000s of the second 2000, the first with the lower id or with the higher one.
    private func two(_ a: [Tag], _ b: [Tag], firstLower: Bool, key: String = "relay") throws -> (NostrEvent, NostrEvent) {
        let first = try Enc.signWith(sk(key), kind: 39000, createdAt: 2000, tags: [["d", g]] + a, content: "")
        for n in 0..<200 {
            let second = try Enc.signWith(sk(key), kind: 39000, createdAt: 2000, tags: [["d", g]] + b + [["n", String(n)]], content: "")
            if (first.id < second.id) == firstLower { return (first, second) }
        }
        throw BelfryError.invalid("no such pair")
    }
    private func shown(_ e: SyncEngine) -> Group? { Derive(events: e.snapshot(), context: WorldContext(me: e.me, groupsKey: pk("relay"))).group(g) }
    /// The same store, the app started again.
    private func again(_ e: SyncEngine) throws -> SyncEngine {
        let n = SyncEngine(config: e.config, db: e.db, signer: e.signer, localOnly: false, attachmentsDir: FileManager.default.temporaryDirectory)
        n.setGroupsRelayKey(pk("relay"))
        n.setOnline(false)
        return n
    }
    private let open: [Tag] = [["name", "Garden"], ["public"], ["open"]], closed: [Tag] = [["name", "Garden"], ["private"], ["closed"]]

    func testOfOneSecondThePrivateOneStands() async throws {
        for lower in [true, false] {
            for privateFirst in [true, false] {
                let why = "\(lower) \(privateFirst)", (p, o) = try two(closed, open, firstLower: lower), e = try sam(guest: false)
                defer { e.stop() }
                for x in privateFirst ? [p, o] : [o, p] { _ = e.add([x]) }
                XCTAssertEqual(shown(e)?.isPrivate, true, why)
                XCTAssertEqual(e.newest39000(g, by: pk("relay"))?.id, p.id, why)
                XCTAssertEqual(e.writeMode(EventTemplate(kind: 9, content: "x", tags: [["h", g]], createdAt: 0)), .hold, why)
                // the relay kept the other one, asked after both were here
                _ = e.add([o], came: [:], asked: GroupTies.Came.tick)
                XCTAssertEqual(shown(e)?.isPrivate, true, why)
                let n = try again(e)
                defer { n.stop() }
                XCTAssertEqual(shown(n)?.isPrivate, true, "after a restart: \(why)")
                XCTAssertEqual(n.snapshot().filter { $0.kind == 39000 && $0.createdAt == 2000 }.map(\.id), [p.id], why)
                // the act it was made from, of the same second
                for lowerAct in 0..<4 {
                    let act = NostrEvent(id: String(repeating: ["0", "5", "a", "f"][lowerAct], count: 64), pubkey: e.me, createdAt: 2000, kind: 9007, tags: [["h", g], ["public"], ["open"]], content: "")
                    XCTAssertEqual(Derive(events: [act, p], context: WorldContext(me: e.me)).group(g)?.isPrivate, true, why)
                }
            }
        }
    }

    /// Both on the disk, from an earlier version.
    func testOfOneSecondBothFromTheDisk() throws {
        for lower in [true, false] {
            for privateFirst in [true, false] {
                let (p, o) = try two(closed, open, firstLower: lower), old = try sam(guest: false)
                defer { old.stop() }
                for x in privateFirst ? [p, o] : [o, p] { XCTAssertTrue(old.db.write([x])) }
                XCTAssertEqual(old.db.allEvents().filter { $0.createdAt == 2000 }.count, 2, "the control: both are there")
                for start in 1...2 {
                    let e = try again(old)
                    defer { e.stop() }
                    XCTAssertEqual(shown(e)?.isPrivate, true, "\(lower) \(privateFirst), start \(start)")
                    XCTAssertEqual(e.snapshot().filter { $0.createdAt == 2000 }.map(\.id), [p.id])
                    XCTAssertEqual(e.newest39000(g, by: pk("relay"))?.id, p.id)
                }
            }
        }
    }

    /// The same as they arrive from the relay, one right behind the other.
    func testOfOneSecondAsTheyArrive() async throws {
        for lower in [true, false] {
            for privateFirst in [true, false] {
                let wire = Wire(), e = try await reading(wire), (p, o) = try two(closed, open, firstLower: lower)
                defer { e.stop() }
                try await sent(e, "one")
                for x in privateFirst ? [p, o] : [o, p] { wire.say(x) }
                await pressed(e, wire, "for the garden only")
            }
        }
    }

    /// Two alike: news over an answer; then what the relay gives to a question asked once both were here.
    func testOfOneSecondTheRelaysAnswerSettles() throws {
        for lower in [true, false] {
            let (a, b) = try two([["name", "Garden"], ["public"], ["open"]], [["name", "Orchard"], ["public"], ["open"]], firstLower: lower), key = pk("relay")
            func came(_ x: NostrEvent, _ at: UInt64, live: Bool = false, asked: UInt64 = 0) -> [String: GroupTies.Came] { [x.id: GroupTies.Came(at: at, live: live, asked: asked)] }
            let e = try sam(guest: false)
            defer { e.stop() }
            _ = e.add([b], came: came(b, 10, live: true))
            XCTAssertEqual(e.newest39000(g, by: key)?.settled, true, "one copy only")
            // asked before the news, answered after it
            _ = e.add([a], came: came(a, 20, asked: 5))
            XCTAssertEqual(shown(e)?.name, "Orchard")
            XCTAssertEqual(e.newest39000(g, by: key)?.settled, false)
            _ = e.add([a], came: came(a, 30, asked: 15))
            XCTAssertEqual(shown(e)?.name, "Orchard", "asked before both were here")
            _ = e.add([a], came: came(a, 40, asked: 25))
            XCTAssertEqual(shown(e)?.name, "Garden")
            XCTAssertEqual(e.newest39000(g, by: key)?.settled, true)
            _ = e.add([b], came: came(b, 50, asked: 12))
            XCTAssertEqual(shown(e)?.name, "Garden", "an older answer undoes it")
            let n = try again(e)
            defer { n.stop() }
            XCTAssertEqual(shown(n)?.name, "Garden", "after a restart")

            // the one that is held, said again, settles it too
            let f = try sam(guest: false)
            defer { f.stop() }
            _ = f.add([a], came: came(a, 10))
            _ = f.add([b], came: came(b, 20))
            XCTAssertEqual(shown(f)?.name, "Orchard", "the later one")
            XCTAssertEqual(f.newest39000(g, by: key)?.settled, false)
            _ = f.add([b], came: came(b, 40, asked: 30))
            XCTAssertEqual(f.newest39000(g, by: key)?.settled, true)
            XCTAssertEqual(shown(f)?.name, "Orchard")
        }
    }

    /// A change of settings of mine, written while the group read open, waits or was refused; the relay's word
    /// is from before it.
    func testAWaitingChangeOfMineDecidesNothing() async throws {
        let e = try sam(guest: false)
        defer { e.stop() }
        _ = e.enqueue(Draft(.groups, kind: 9002, tags: [["h", g], ["name", "Our garden"], ["public"], ["open"]]))
        XCTAssertEqual(shown(e)?.name, "Our garden", "the control: it is shown while it waits")
        XCTAssertGreaterThan(try XCTUnwrap(e.outboxItems().first).createdAt, 2000)
        _ = e.add([try meta(g, 2000, isPrivate: true)])
        XCTAssertEqual(shown(e)?.isPrivate, true)
        XCTAssertEqual(e.writeMode(EventTemplate(kind: 9, content: "x", tags: [["h", g]], createdAt: 0)), .hold)
        // the relay's own later word does count, and an act before the relay said anything too
        func act(_ at: Int, _ how: String) -> NostrEvent { NostrEvent(id: String(repeating: "c", count: 60) + String(at), pubkey: e.me, createdAt: at, kind: 9002, tags: [["h", g], [how]], content: "") }
        func isPrivate(_ l: [NostrEvent]) -> Bool? { Derive(events: l, context: WorldContext(me: e.me)).group(g)?.isPrivate }
        XCTAssertEqual(isPrivate([try meta(g, 2000, isPrivate: true), act(3000, "public"), try meta(g, 3000, isPrivate: false)]), false)
        XCTAssertEqual(isPrivate([act(2000, "private"), act(3000, "public")]), false)
        XCTAssertEqual(isPrivate([try meta(g, 2000, isPrivate: false), act(3000, "private")]), true)
    }

    /// Another key's copy counts for nothing beside the relay's, of the same second or a later one.
    func testAnotherKeysCopyIsNotShown() throws {
        for at in [2000, 3000] {
            for isPrivate in [true, false] {
                let e = try sam(guest: false)
                defer { e.stop() }
                let own = try Enc.signWith(sk("relay"), kind: 39000, createdAt: 2000, tags: [["d", g]] + (isPrivate ? closed : open), content: "")
                let other = try Enc.signWith(sk("someone"), kind: 39000, createdAt: at, tags: [["d", g], ["name", "Not this"]] + [isPrivate ? ["public"] : ["private"]], content: "")
                _ = e.add([own, other])
                XCTAssertEqual(shown(e)?.isPrivate, isPrivate)
                XCTAssertEqual(shown(e)?.name, "Garden")
            }
        }
    }

    /// belfry.json was never read: a group that says it is private waits, any other goes.
    func testTheBelfrysDocumentWasNeverRead() throws {
        func engine(_ cfg: BelfryConfig) throws -> SyncEngine {
            let e = SyncEngine(config: cfg, db: try Database.memory(), signer: try LocalSigner(secret: sk("sam")), localOnly: false,
                               attachmentsDir: FileManager.default.temporaryDirectory)
            e.setOnline(false)
            _ = e.add([try meta(g, 1000, isPrivate: true), try meta(square, 1000, isPrivate: false)])
            return e
        }
        func t(_ h: String, _ kind: Int = 9) -> EventTemplate { EventTemplate(kind: kind, content: "x", tags: [["h", h]], createdAt: 0) }
        let e = try engine(.defaults(domain: "example.org"))
        defer { e.stop() }
        XCTAssertFalse(e.configRead)
        XCTAssertEqual(e.writeMode(t(g)), .hold)
        XCTAssertEqual(e.writeMode(t(square)), .plain)
        XCTAssertEqual(e.writeMode(t(g, 9021)), .plain, "asking to join")
        e.configRead = true // it says nothing about encryption
        XCTAssertEqual(e.writeMode(t(g)), .plain)
        let kept = try engine(.from(domain: "example.org", document: ["name": "Riverside"]))
        defer { kept.stop() }
        XCTAssertTrue(kept.configRead)
    }

    /// Before anything was read from the phone: nobody says how the group is, so it waits, a group not known too.
    func testNothingKnownYetItWaits() throws {
        let e = try sam(guest: false)
        defer { e.stop() }
        func t(_ h: String, _ kind: Int = 9) -> EventTemplate { EventTemplate(kind: kind, content: "x", tags: [["h", h]], createdAt: 0) }
        e.groupMode = nil
        XCTAssertEqual(e.writeMode(t(g)), .hold)
        let guest = try sam(guest: true)
        defer { guest.stop() }
        XCTAssertEqual(guest.writeMode(t(g)), .plain)
        XCTAssertEqual(guest.writeMode(t("pod-new-9z9z")), .hold)
        XCTAssertEqual(guest.writeMode(t("pod-new-9z9z", 9021)), .plain, "asking to join")
        // a snapshot from before takes nothing back
        let old = Derive(events: guest.snapshot(), context: WorldContext(me: guest.me, groupsKey: pk("relay"))), data = guest.dataVersion
        _ = guest.add([try meta(g, 2000, isPrivate: true)])
        XCTAssertEqual(guest.writeMode(t(g)), .hold)
        guest.setGuestSession(true, from: old, data: data)
        XCTAssertEqual(guest.writeMode(t(g)), .hold)
    }
}
