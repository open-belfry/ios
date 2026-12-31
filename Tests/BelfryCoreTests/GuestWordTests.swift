import XCTest
@testable import BelfryCore

/// SPEC 19.114 (docs/encrypted.md §25): nothing private goes out unencrypted for a guest's sake
/// without the belfry's word of the last minute.
final class GuestWordTests: XCTestCase {
    private func sk(_ n: String) -> Data { Crypto.sha256(Data("guest-word-\(n)".utf8)) }
    private func pk(_ n: String) -> String { Enc.pub(sk(n)) }

    /// The belfry's answer, and how often it was asked.
    private final class Belfry: @unchecked Sendable {
        private let lock = NSLock()
        private var _says: [String: String]?, _asked = [[String]](), _now = 1000.0
        var says: [String: String]? { get { lock.withLock { _says } } set { lock.withLock { _says = newValue } } }
        var now: Double { get { lock.withLock { _now } } set { lock.withLock { _now = newValue } } }
        var asked: [[String]] { lock.withLock { _asked } }
        /// The app taking the answer in.
        var taken: (() -> Void)?
        init(_ s: [String: String]?) { _says = s }
        func word() -> GuestWord {
            GuestWord(ask: { keys in
                self.lock.withLock { self._asked.append(keys) }
                guard let s = self.says else { return nil }
                self.taken?()
                return s.filter { keys.contains($0.key) }
            }, clock: { self.now })
        }
    }

    /// One date for every list: a second passing between two phones' copies made them two lists, and
    /// a key that names the one waits for ever where only the other is.
    private static let listed = Int.now - 9000
    private func list(_ who: String, _ device: String) throws -> NostrEvent {
        try Enc.signWith(sk("belfry"), kind: Enc.list, createdAt: GuestWordTests.listed, tags: [["p", pk(who)], ["n", "1"], ["device", pk(device)]], content: "")
    }

    /// Sam's phone on a belfry that encrypts, without a connection: nothing leaves by itself.
    private func sam(encryption: Bool, format: Int? = 3, db: Database? = nil, who: String = "sam") throws -> (SyncEngine, EncEngine, DirectMessages) {
        var cfg = BelfryConfig.defaults(domain: "example.org")
        cfg.belfryKey = pk("belfry")
        cfg.encryptedFormat = format
        let e = SyncEngine(config: cfg, db: try db ?? Database.memory(), signer: try LocalSigner(secret: sk(who)), localOnly: false,
                           attachmentsDir: URL(fileURLWithPath: NSTemporaryDirectory()))
        e.setOnline(false)
        _ = e.add([try list("sam", "sam-phone"), try list("lina", "lina-phone")])
        let enc = EncEngine(engine: e, deviceSecret: sk(who + "-phone"))
        enc.assumeRead = true
        let d = DirectMessages(engine: e)
        if encryption { d.enc = enc }
        return (e, enc, d)
    }

    private func toLina(_ text: String) -> NostrEvent {
        DirectMessages.textRumor(me: pk("sam"), people: [pk("lina")], text: text, group: nil, root: nil, preview: [], createdAt: .now)
    }

    /// The first unencrypted copy still queued, about to leave: nil when it may, else why it stays.
    private func leave(_ e: SyncEngine, _ d: DirectMessages) async throws -> String? {
        let item = try XCTUnwrap(e.outboxItems().first { $0.wrapTo != nil })
        let rumor = try XCTUnwrap(NostrEvent.from(json: item.content))
        do { _ = try await d.wrapQueued(item, rumor: rumor, to: try XCTUnwrap(item.wrapTo)); return nil } catch let x as BelfryError { return x.relayMessage }
    }

    func testAnAnswerCountsForAMinute() async {
        let b = Belfry([pk("sam"): "guest"]), w = b.word()
        let first = await w.roles([pk("sam")])
        XCTAssertEqual(first, [pk("sam"): "guest"])
        b.says = nil
        b.now += 59
        let again = await w.roles([pk("sam")])
        XCTAssertEqual(again, [pk("sam"): "guest"], "59 s old: still its word")
        XCTAssertEqual(b.asked.count, 1)
        b.now += 1
        let late = await w.roles([pk("sam")])
        XCTAssertNil(late, "a minute old and no new answer: nobody's word")
        XCTAssertEqual(b.asked.count, 2)
        // left out of the answer: known, and no guest
        b.says = [:]
        let out = await w.roles([pk("sam")])
        XCTAssertEqual(out, [pk("sam"): ""])
        let none = await w.roles([pk("sam"), pk("lina")])
        XCTAssertEqual(none?.values.contains("guest"), false)
        XCTAssertEqual(b.asked.last, [pk("lina")], "only whose answer is old is asked about")
    }

    func testAGuestsMessageGoesOnlyOnAFreshWord() async throws {
        let (e, _, d) = try sam(encryption: false)
        e.setGuestSession(true, privateGroups: [])
        try await d.send("Hi", in: "n:" + pk("lina"))
        XCTAssertEqual(e.outboxItems().filter { $0.asGuest == true }.count, 2, "Lina's copy and mine")
        // nobody to ask, no answer, an answer that leaves me out: it waits, and shows as waiting
        let unset = try await leave(e, d)
        XCTAssertEqual(unset, DirectMessages.guestUnknown)
        let b = Belfry(nil)
        d.guestWord = b.word()
        let silent = try await leave(e, d)
        XCTAssertEqual(silent, DirectMessages.guestUnknown)
        b.says = [:]
        let leftOut = try await leave(e, d)
        XCTAssertEqual(leftOut, DirectMessages.notKnownHere)
        let shown = try XCTUnwrap(d.thread("n:" + pk("lina")).first)
        XCTAssertNil(shown.failed)
        XCTAssertEqual(shown.pending, true)
        // a guest indeed
        b.now += 60
        b.says = [pk("sam"): "guest"]
        let guest = try await leave(e, d)
        XCTAssertNil(guest, "a real guest's message goes as before")
    }

    /// Written while still taken for a guest; the belfry says member: encrypted, under the same id.
    func testWhoBecameAMemberWritesEncrypted() async throws {
        let (e, enc, d) = try sam(encryption: false)
        e.setGuestSession(true, privateGroups: [])
        try await d.send("Now a member", in: "n:" + pk("lina"))
        let rid = try XCTUnwrap(d.thread("n:" + pk("lina")).first?.rid)
        let b = Belfry([pk("sam"): "member"])
        d.guestWord = b.word()
        // the app has not taken it in: it waits
        let early = try await leave(e, d)
        XCTAssertEqual(early, DirectMessages.notAGuest)
        XCTAssertEqual(e.outboxItems().filter { $0.wrapTo != nil }.count, 2, "its copies stay until it is made again")
        // taken in, the encryption not running yet: it waits, its old copies stay
        b.now += 60
        b.taken = { e.setGuestSession(false, privateGroups: []) }
        let noEngine = try await leave(e, d)
        XCTAssertEqual(noEngine, DirectMessages.notAGuest)
        XCTAssertEqual(e.outboxItems().filter { $0.wrapTo != nil }.count, 2)
        d.enc = enc
        let done = try await leave(e, d)
        XCTAssertEqual(done, DirectMessages.notAGuest)
        let items = e.outboxItems()
        XCTAssertTrue(items.allSatisfy { $0.wrapTo == nil }, "an unencrypted copy is still queued")
        XCTAssertEqual(items.filter { $0.kind == Enc.msg && $0.dm == rid }.count, 2, "one encrypted copy each")
        XCTAssertEqual(d.thread("n:" + pk("lina")).map(\.text), ["Now a member"])
    }

    /// What Lina's phone sends for one message to Sam: the key's envelopes and the copies.
    private func fromLina(_ text: String) async throws -> [NostrEvent] {
        let (_, enc, _) = try sam(encryption: true, who: "lina")
        let r = DirectMessages.textRumor(me: pk("lina"), people: [pk("sam")], text: text, group: nil, root: nil, preview: [], createdAt: .now)
        let got = try await enc.encrypt(r, people: [pk("sam")])
        return try XCTUnwrap(got).events
    }

    /// SPEC 19.117: it came encrypted while I was still a guest: kept, and opened when I am a member,
    /// without a new start.
    func testWhatCameBeforeTheRoleChangedIsOpenedThen() async throws {
        let (e, enc, d) = try sam(encryption: false)
        e.setGuestSession(true, privateGroups: [])
        let sent = try await fromLina("Welcome, Sam")
        XCTAssertEqual(e.add(sent).count, sent.count)
        await d.process()
        XCTAssertEqual(d.thread("n:" + pk("lina")).map(\.text), [], "a guest's phone can't open it")
        // a member now: what the app does then (startAsMember)
        e.setGuestSession(false, privateGroups: [])
        d.enc = enc
        enc.takeEnvelopes()
        await d.process()
        XCTAssertEqual(d.thread("n:" + pk("lina")).map(\.text), ["Welcome, Sam"])
    }

    /// SPEC 19.117: the first send of an engine started a moment ago uses my account's key that is there, kept
    /// by an earlier engine or only arrived; it makes none beside it. A key made by Lina's phone is never
    /// written with (docs/encrypted.md §5, `Enc.pickKey`): beside hers, mine is made.
    func testTheFirstSendUsesTheKeyThatIsThere() async throws {
        // a copy names its key by an alias per person: the same two aliases = the same key
        func keyOf(_ evs: [NostrEvent]) -> Set<String> { Set(evs.filter { $0.kind == Enc.msg }.compactMap { $0.tag("d") }) }
        // made by a device of my account, this engine knows nothing of it
        let (_, before, _) = try sam(encryption: true)
        let made = try await before.encrypt(toLina("From before"), people: [pk("lina")])
        let sent = try XCTUnwrap(made).events
        XCTAssertEqual(keyOf(sent).count, 2)
        // arrived, nobody looked at it yet
        let (e, enc, _) = try sam(encryption: true)
        _ = e.add(sent)
        let first = try await enc.encrypt(toLina("Thanks"), people: [pk("lina")])
        let events = try XCTUnwrap(first).events
        XCTAssertEqual(events.filter { $0.kind == Enc.key }.count, 0, "a new key beside my own")
        XCTAssertEqual(keyOf(events), keyOf(sent))
        // kept by the engine before: the next one has it from its start, with no envelope in its log
        let db = try Database.memory()
        db.set("enc-keys", try XCTUnwrap(e.db.get("enc-keys", as: [EncEngine.KeyRec].self)))
        let (e2, later, _) = try sam(encryption: true, db: db)
        XCTAssertFalse(e2.snapshot().contains { $0.kind == Enc.key })
        let second = try await later.encrypt(toLina("See you"), people: [pk("lina")])
        let more = try XCTUnwrap(second).events
        XCTAssertEqual(more.filter { $0.kind == Enc.key }.count, 0)
        XCTAssertEqual(keyOf(more), keyOf(sent))
        // Lina's key alone: not used for writing
        let (e3, other, _) = try sam(encryption: true)
        let hers = try await fromLina("Welcome, Sam")
        _ = e3.add(hers)
        let third = try await other.encrypt(toLina("Thanks"), people: [pk("lina")])
        XCTAssertTrue(keyOf(try XCTUnwrap(third).events).isDisjoint(with: keyOf(hers)))
    }

    /// The other one was a guest when the app started.
    func testWhoeverBecameAMemberIsWrittenToEncrypted() async throws {
        let (e, enc, d) = try sam(encryption: true)
        enc.setWorld(EncEngine.World(guests: [pk("lina")]))
        // (never encrypted before: known only from a complete read, which this test has no relay for)
        let rumor = toLina("Welcome")
        for p in [pk("lina"), pk("sam")] { e.enqueueDmWrap(rumor, to: p, asGuest: true) }
        let b = Belfry([pk("lina"): "guest"])
        d.guestWord = b.word()
        let guest = try await leave(e, d)
        XCTAssertNil(guest)
        b.now += 60
        b.says = [pk("lina"): "member"]
        b.taken = { enc.setWorld(EncEngine.World()) }
        let member = try await leave(e, d)
        XCTAssertEqual(member, DirectMessages.notAGuest)
        XCTAssertEqual(b.asked.last, [pk("lina")])
        XCTAssertTrue(e.outboxItems().allSatisfy { $0.wrapTo == nil })
        XCTAssertEqual(e.outboxItems().filter { $0.kind == Enc.msg }.count, 2)
    }

    /// Queued unencrypted by an earlier version, and nobody here is a guest: decided again.
    func testWhatAnEarlierVersionQueuedIsDecidedAgain() async throws {
        let (e, _, d) = try sam(encryption: true)
        let rumor = toLina("From before")
        for p in [pk("lina"), pk("sam")] { e.enqueueDmWrap(rumor, to: p) }
        let old = try await leave(e, d)
        XCTAssertEqual(old, DirectMessages.notAGuest)
        XCTAssertTrue(e.outboxItems().allSatisfy { $0.wrapTo == nil })
        // for another reason than a guest: as it was
        e.enqueueDmWrap(rumor, to: pk("lina"), asGuest: false)
        let other = try await leave(e, d)
        XCTAssertNil(other)
    }

    /// A belfry that never said it encrypts: nobody is asked.
    func testABelfryWithoutEncryptionIsNotAsked() async throws {
        let (e, _, d) = try sam(encryption: false, format: nil)
        e.setGuestSession(true, privateGroups: [])
        try await d.send("Hi", in: "n:" + pk("lina"))
        let b = Belfry(nil)
        d.guestWord = b.word()
        let r = try await leave(e, d)
        XCTAssertNil(r)
        XCTAssertTrue(b.asked.isEmpty)
    }

    func testNoReceiptWithoutAFreshWord() async throws {
        let (e, _, d) = try sam(encryption: false)
        e.setGuestSession(true, privateGroups: [])
        d.guestWord = Belfry(nil).word()
        let r = await d.guestSay([pk("lina")])
        XCTAssertEqual(r, .unknown)
        d.guestWord = Belfry([:]).word()
        let out = await d.guestSay([pk("lina")])
        XCTAssertEqual(out, .leftOut)
        d.guestWord = Belfry([pk("sam"): "guest"]).word()
        let g = await d.guestSay([pk("lina")])
        XCTAssertEqual(g, .yes)
    }

    // ---- between the check and the relay (SPEC 19.116) -----------------------------------------------

    /// A relay without a socket: takes everything, and keeps the kinds of what it got.
    private final class Wire: @unchecked Sendable {
        private let lock = NSLock()
        private var _got = [Int](), _taken = [Int](), _to = [String: Int]()
        var got: [Int] { lock.withLock { _got } }
        /// What it said yes to.
        var taken: [Int] { lock.withLock { _taken } }
        /// Its no to an event for WHO, the Nth time one for them comes; nil: yes.
        var refuse: ((_ kind: Int, _ n: Int) -> String?)?
        private func answer(_ ev: [String: Any], _ kind: Int) -> String? {
            let who = (ev["tags"] as? [[String]])?.first { $0.first == "p" }?.last ?? ""
            let n = lock.withLock { () -> Int in
                _got.append(kind)
                _to["\(kind) \(who)", default: 0] += 1
                return _to["\(kind) \(who)"]!
            }
            let no = refuse?(kind, n)
            if no == nil { lock.withLock { _taken.append(kind) } }
            return no
        }
        func relay() -> Relay {
            let r = Relay(url: "wss://relay.example.org")
            r.testSink = { [weak self, weak r] text in
                guard let a = JSON.parse(text) as? [Any], let what = a.first as? String else { return }
                var answer: String?
                switch what {
                case "AUTH", "EVENT":
                    guard let ev = a.last as? [String: Any], let id = ev["id"] as? String else { return }
                    var no: String?
                    if what == "EVENT", let k = ev["kind"] as? Int, let self { no = self.answer(ev, k) }
                    answer = "[\"OK\",\"\(id)\",\(no == nil),\"\(no ?? "")\"]"
                case "REQ":
                    if let sub = a[1] as? String { answer = "[\"EOSE\",\"\(sub)\"]" }
                default: break
                }
                if let answer { DispatchQueue.global().async { r?.receiveForTest(answer) } }
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.05) { r.receiveForTest(#"["AUTH","c1"]"#) }
            return r
        }
    }
    private func until(_ seconds: TimeInterval, _ ok: () -> Bool) async throws -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end { if ok() { return true }; try await Task.sleep(nanoseconds: 20_000_000) }
        return ok()
    }
    /// The same, the outbox asked to go once a second: its own steps grow, and a test's end must not
    /// depend on where they stand.
    private func pushing(_ e: SyncEngine, _ seconds: Int, _ ok: () -> Bool) async throws -> Bool {
        for _ in 0..<seconds {
            await e.flush()
            if try await until(1, ok) { return true }
        }
        return ok()
    }
    private final class Once: @unchecked Sendable {
        private let lock = NSLock()
        private var done = false
        func first() -> Bool { lock.withLock { defer { done = true }; return !done } }
    }

    /// The check says "guest", the connection takes 91 s, and Sam became a member meanwhile.
    func testACopyIsJudgedAgainWhenTheConnectionIsThere() async throws {
        let (e, enc, d) = try sam(encryption: false)
        defer { e.stop() }
        e.setGuestSession(true, privateGroups: [])
        try await d.send("Slow line", in: "n:" + pk("lina"))
        let b = Belfry([pk("sam"): "guest"]), wire = Wire(), once = Once()
        d.guestWord = b.word()
        e.makeRelay = { _ in
            if once.first() {
                b.now += 91
                b.says = [self.pk("sam"): "member"]
                b.taken = { e.setGuestSession(false, privateGroups: []); d.enc = enc }
            }
            return wire.relay()
        }
        e.setOnline(true)
        await e.flush()
        let again = try await pushing(e, 15) { e.outboxItems().allSatisfy { $0.wrapTo == nil } }
        XCTAssertTrue(again, "never made again")
        XCTAssertFalse(wire.got.contains(1059), "left unencrypted on an answer 91 s old")
        XCTAssertEqual(b.asked.count, 2, "asked before it was wrapped, and before it left")
        let out = try await pushing(e, 15) { wire.got.filter { $0 == Enc.msg }.count == 2 }
        XCTAssertTrue(out, "one encrypted copy each: \(wire.got)")
        XCTAssertEqual(d.thread("n:" + pk("lina")).map(\.text), ["Slow line"])
    }

    /// The same without an answer the second time: it waits.
    func testNoAnswerWhenTheConnectionIsThere() async throws {
        let (e, _, d) = try sam(encryption: false)
        defer { e.stop() }
        e.setGuestSession(true, privateGroups: [])
        try await d.send("Slow line", in: "n:" + pk("lina"))
        let b = Belfry([pk("sam"): "guest"]), wire = Wire(), once = Once()
        d.guestWord = b.word()
        e.makeRelay = { _ in
            if once.first() { b.now += 91; b.says = nil }
            return wire.relay()
        }
        e.setOnline(true)
        await e.flush()
        let waits = try await until(5) { e.outboxItems().contains { $0.error == DirectMessages.guestUnknown } }
        XCTAssertTrue(waits)
        XCTAssertFalse(wire.got.contains(1059))
        XCTAssertEqual(e.outboxItems().filter { $0.wrapTo != nil }.count, 2)
        // a guest indeed: it goes
        b.says = [pk("sam"): "guest"]
        let gone = try await pushing(e, 15) { wire.got.filter { $0 == 1059 }.count == 2 }
        XCTAssertTrue(gone)
    }

    /// A file server that takes 91 s, by the belfry's clock.
    private final class SlowFiles: URLProtocol, @unchecked Sendable {
        nonisolated(unsafe) static var during: (() -> Void)?
        override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "blossom.example.org" }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func stopLoading() {}
        override func startLoading() {
            SlowFiles.during?()
            guard let u = request.url, let r = HTTPURLResponse(url: u, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"]) else { return }
            client?.urlProtocol(self, didReceive: r, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(#"{"url":"https://blossom.example.org/f1"}"#.utf8))
            client?.urlProtocolDidFinishLoading(self)
        }
    }

    /// Sam, a guest when the file was picked, became a member while it was uploaded.
    func testAFileIsJudgedAfterItsUpload() async throws {
        let (e, enc, d) = try sam(encryption: false)
        defer { e.stop(); URLProtocol.unregisterClass(SlowFiles.self); SlowFiles.during = nil }
        e.setGuestSession(true, privateGroups: [])
        let b = Belfry([pk("sam"): "guest"]), wire = Wire(), uploads = Once()
        let w = b.word()
        d.guestWord = w
        let before = await w.roles([pk("sam")]) // an answer from just before the upload
        XCTAssertEqual(before, [pk("sam"): "guest"])
        SlowFiles.during = {
            XCTAssertTrue(uploads.first(), "uploaded twice")
            b.now += 91
            b.says = [self.pk("sam"): "member"]
            b.taken = { e.setGuestSession(false, privateGroups: []); d.enc = enc }
        }
        URLProtocol.registerClass(SlowFiles.self)
        e.makeRelay = { _ in wire.relay() }
        e.setOnline(true)
        try await d.sendFiles([OutgoingFile(data: Data("a photo".utf8), mime: "image/jpeg", name: "a.jpg")], in: "n:" + pk("lina"))
        _ = try await until(5) { !e.outboxItems().isEmpty }
        let out = try await pushing(e, 15) { wire.got.filter { $0 == Enc.msg }.count == 2 }
        XCTAssertTrue(out, "one encrypted copy each: \(wire.got)")
        XCTAssertFalse(wire.got.contains(1059), "left unencrypted on an answer 91 s old")
        XCTAssertTrue(e.outboxItems().allSatisfy { $0.wrapTo == nil })
        XCTAssertEqual(d.thread("n:" + pk("lina")).count, 1)
    }

    /// A receipt is wrapped at once and may wait for a connection for long: judged again too.
    func testAWaitingReceiptIsJudgedAgain() async throws {
        for member in [true, false] {
            let (e, enc, d) = try sam(encryption: true)
            defer { e.stop() }
            enc.setWorld(EncEngine.World(guests: [pk("lina")]))
            enc.formatRead(3, at: Date())
            enc.assumeWholeRead = true
            let b = Belfry([pk("lina"): "guest"]), wire = Wire()
            d.guestWord = b.word()
            let sent = await d.sendReceipt(Receipt(delivered: 10, read: .at(10)), in: "n:" + pk("lina"))
            XCTAssertTrue(sent)
            XCTAssertEqual(e.outboxItems().compactMap(\.signed).map(\.kind), [1059, 1059])
            b.now += 3600
            if member {
                b.says = [pk("lina"): "member"]
                b.taken = { enc.setWorld(EncEngine.World()) }
            }
            e.makeRelay = { _ in wire.relay() }
            e.setOnline(true)
            await e.flush()
            if member {
                // no key in this conversation yet, and a receipt never starts one: it waits
                let waits = try await until(5) { e.outboxItems().contains { $0.error == DirectMessages.notAGuest } }
                XCTAssertTrue(waits)
                XCTAssertEqual(b.asked.count, 2)
                // the first encrypted message makes the key: the receipt goes under it
                try await d.send("Welcome", in: "n:" + pk("lina"))
                let out = try await pushing(e, 12) { wire.got.filter { $0 == Enc.msg }.count == 4 }
                XCTAssertTrue(out, "the message and the receipt, two copies each: \(wire.got)")
                XCTAssertFalse(wire.got.contains(1059), "left unencrypted on an answer an hour old")
                XCTAssertTrue(e.outboxItems().allSatisfy { $0.oldWay == nil })
            } else {
                let out = try await pushing(e, 12) { wire.got.filter { $0 == 1059 }.count == 2 }
                XCTAssertTrue(out, "\(wire.got)")
                XCTAssertEqual(b.asked.count, 2)
            }
        }
    }

    /// Two copies wait on a fresh "guest"; the app is closed for 63 s, Sam becomes a member meanwhile, and
    /// the belfry gives no answer at the next start. The outbox runs before the app knows who is what.
    func testAfterAStartNothingLeavesOnAnEarlierWord() async throws {
        let db = try Database.memory(), b = Belfry([pk("sam"): "guest"])
        let (first, _, d1) = try sam(encryption: false, db: db)
        first.setGuestSession(true, privateGroups: [])
        let w1 = b.word()
        d1.guestWord = w1
        try await d1.send("Before closing", in: "n:" + pk("lina"))
        let may = try await leave(first, d1)
        XCTAssertNil(may, "the control: a guest, asked just now")
        first.stop()
        b.now += 63
        b.says = nil

        // the next start: only what the phone kept
        let (e, enc, d) = try sam(encryption: false, db: db)
        defer { e.stop() }
        let wire = Wire()
        e.makeRelay = { _ in wire.relay() }
        d.guestWord = b.word()
        XCTAssertEqual(e.outboxItems().filter { $0.wrapTo != nil && $0.asGuest == true }.count, 2, "marked when written, and kept so")
        XCTAssertFalse(e.isGuestSession)
        // 1. nobody has said yet that Sam is taken for a guest, and no encryption runs
        e.setOnline(true)
        await e.flush()
        let held = try await until(5) { e.outboxItems().contains { $0.error == DirectMessages.notAGuest } }
        XCTAssertTrue(held)
        XCTAssertFalse(wire.got.contains(1059), "left before the app knew anything")
        // 2. taken for a guest, as the phone kept it; no answer
        e.setGuestSession(true, privateGroups: [])
        let asked = b.asked.count
        await e.flush()
        let waits = try await until(5) { b.asked.count > asked && e.outboxItems().contains { $0.error == DirectMessages.guestUnknown } }
        XCTAssertTrue(waits, "not asked afresh")
        XCTAssertFalse(wire.got.contains(1059), "left on the answer from before the app was closed")
        XCTAssertEqual(e.outboxItems().filter { $0.wrapTo != nil }.count, 2)
        // 3. the belfry answers: a member
        b.taken = { e.setGuestSession(false, privateGroups: []); d.enc = enc }
        b.says = [pk("sam"): "member"]
        let out = try await pushing(e, 15) { wire.got.filter { $0 == Enc.msg }.count == 2 }
        XCTAssertTrue(out, "\(wire.got)")
        XCTAssertFalse(wire.got.contains(1059))
        XCTAssertEqual(d.thread("n:" + pk("lina")).map(\.text), ["Before closing"])
    }

    /// Lina is a guest when it is decided that the old way it is, and a member before the copies are made.
    func testWhoStopsBeingAGuestWhileItIsMade() async throws {
        let (e, enc, d) = try sam(encryption: true, format: 1)
        enc.setWorld(EncEngine.World(guests: [pk("lina")]))
        enc.freshFormat = { enc.setWorld(EncEngine.World()); return 1 }
        d.guestWord = Belfry([pk("lina"): "member"]).word()
        let sent = await d.sendReceipt(Receipt(delivered: 10, read: .at(10)), in: "n:" + pk("lina"))
        XCTAssertFalse(sent)
        XCTAssertTrue(e.outboxItems().isEmpty, "a receipt nobody would judge again")
        enc.setWorld(EncEngine.World(guests: [pk("lina")]))
        try await d.deliver(toLina("Hi"), to: [pk("lina")], conv: "n:" + pk("lina"))
        XCTAssertEqual(e.outboxItems().map(\.asGuest), [true, true], "marked by what was true before")
    }

    /// Receipts an earlier version left waiting say nothing of a guest: dropped at the start, and only they.
    func testAnEarlierVersionsReceiptsAreDropped() async throws {
        let db = try Database.memory(), signer = try LocalSigner(secret: sk("sam"))
        let rumor = GiftWrap.rumor(kind: Receipts.privateKind, pubkey: pk("sam"), tags: Receipts.rumorTags(place: [["p", pk("lina")]], Receipt(delivered: 10, read: .at(10))), content: "")
        let receipt = try await GiftWrap.wrap(rumor, to: pk("lina"), signer: signer, receipt: true)
        let message = try await GiftWrap.wrap(toLina("Hi"), to: pk("lina"), signer: signer)
        var sealed = receipt
        sealed.tags.append(["lb", String(repeating: "a", count: 64)])
        XCTAssertNotNil(Sealed.lb(of: sealed), "the control: this is how a sealed one is told")
        func put(_ id: String, _ ev: NostrEvent, dm: String? = nil, asGuest: Bool? = nil) {
            db.putOutbox(OutboxItem(localId: id, target: .main, kind: ev.kind, content: ev.content, tags: ev.tags, createdAt: ev.createdAt, signed: ev, dm: dm, asGuest: asGuest))
        }
        put("earlier", receipt)
        put("guest", receipt, asGuest: true)
        put("no guest", receipt, asGuest: false)
        put("sealed", sealed)
        put("message", message, dm: "m1")
        put("plain", message)
        let e = SyncEngine(config: .defaults(domain: "example.org"), db: db, signer: signer, localOnly: true, attachmentsDir: URL(fileURLWithPath: NSTemporaryDirectory()))
        XCTAssertEqual(Set(e.outboxItems().map(\.localId)), ["guest", "no guest", "sealed", "message", "plain"])
        XCTAssertEqual(db.outbox().count, 5)
    }

    /// The belfry's answer leaves me out: it waits with its own reason, and goes on once I am named.
    func testLeftOutMyselfItWaitsUntilAnAnswerNamesMe() async throws {
        let (e, enc, d) = try sam(encryption: false)
        e.setGuestSession(true, privateGroups: [])
        try await d.send("Still there?", in: "n:" + pk("lina"))
        let b = Belfry([:]), w = b.word()
        d.guestWord = w
        let out = try await leave(e, d)
        XCTAssertEqual(out, DirectMessages.notKnownHere)
        XCTAssertEqual(e.outboxItems().filter { $0.wrapTo != nil }.count, 2)
        XCTAssertTrue(e.outboxItems().allSatisfy { $0.signed == nil }, "something was made to leave")
        XCTAssertEqual(d.thread("n:" + pk("lina")).first?.pending, true)
        // the app comes back to the front: asked at once, the minute not over
        let once = b.asked.count
        let had = await w.askAgain()
        XCTAssertTrue(had)
        b.says = [pk("sam"): "member"]
        b.taken = { e.setGuestSession(false, privateGroups: []); d.enc = enc }
        let named = try await leave(e, d)
        XCTAssertEqual(b.asked.count, once + 1)
        XCTAssertEqual(named, DirectMessages.notAGuest)
        XCTAssertTrue(e.outboxItems().allSatisfy { $0.wrapTo == nil })
        XCTAssertEqual(e.outboxItems().filter { $0.kind == Enc.msg }.count, 2)
        let none = await w.askAgain()
        XCTAssertFalse(none, "whoever was named is not asked about again")
    }

    /// Somebody else left out: no guest; the message goes on to encryption.
    func testSomebodyElseLeftOutIsNoGuest() async throws {
        let (e, enc, d) = try sam(encryption: true)
        enc.setWorld(EncEngine.World(guests: [pk("lina")]))
        let rumor = toLina("Hello")
        for p in [pk("lina"), pk("sam")] { e.enqueueDmWrap(rumor, to: p, asGuest: true) }
        let b = Belfry([:])
        d.guestWord = b.word()
        // answered, not taken in yet: never "the belfry to answer"
        let early = try await leave(e, d)
        XCTAssertEqual(early, DirectMessages.notAGuest)
        XCTAssertEqual(e.outboxItems().filter { $0.wrapTo != nil }.count, 2)
        b.now += 60
        b.taken = { enc.setWorld(EncEngine.World()) }
        let r = try await leave(e, d)
        XCTAssertEqual(r, DirectMessages.notAGuest)
        XCTAssertTrue(e.outboxItems().allSatisfy { $0.wrapTo == nil })
        XCTAssertEqual(e.outboxItems().filter { $0.kind == Enc.msg }.count, 2)
    }

    // ---- just let in, and the relay does not know it yet (SPEC 19.119) ----

    private static let notListed = "restricted: pubkey not in whitelist"

    /// Refused twice, then taken: it leaves by itself, and once.
    func testRefusedTwiceThenTakenItLeavesByItselfAndOnce() async throws {
        let (e, _, d) = try sam(encryption: false)
        defer { e.stop() }
        e.setGuestSession(true, privateGroups: [])
        try await d.send("My first words", in: "n:" + pk("lina"))
        let b = Belfry([pk("sam"): "guest"]), wire = Wire()
        d.guestWord = b.word()
        wire.refuse = { kind, n in kind == 1059 && n <= 2 ? GuestWordTests.notListed : nil }
        e.makeRelay = { _ in wire.relay() }
        e.setOnline(true)
        await e.flush()
        let waits = try await until(10) { e.outboxItems().contains { Outbox.waitsToBeListed($0.error) } }
        XCTAssertTrue(waits)
        XCTAssertNil(d.thread("n:" + pk("lina")).first?.failed, "it reads Not sent")
        // nobody asks the outbox to go: its own steps
        let gone = try await until(30) { e.outboxItems().allSatisfy { $0.wrapTo == nil } }
        XCTAssertTrue(gone, "\(e.outboxItems().map(\.error))")
        try await Task.sleep(nanoseconds: 1_000_000_000)
        XCTAssertEqual(wire.taken.filter { $0 == 1059 }.count, 2, "Lina's copy and mine, once each")
        XCTAssertEqual(wire.got.filter { $0 == 1059 }.count, 6)
        let m = d.thread("n:" + pk("lina"))
        XCTAssertEqual(m.map(\.text), ["My first words"])
        XCTAssertNil(m.first?.failed)
    }

    /// Written offline twenty minutes before its first try: the ten minutes begin with the refusal.
    func testWrittenOfflineLongBeforeItStillWaits() async throws {
        let (e, _, d) = try sam(encryption: false)
        defer { e.stop() }
        let clock = Clock()
        e.outboxNow = { clock.now }
        e.setGuestSession(true, privateGroups: [])
        try await d.send("From the train", in: "n:" + pk("lina"))
        clock.now += 1200
        let b = Belfry([pk("sam"): "guest"]), wire = Wire()
        d.guestWord = b.word()
        e.onFailed = { d.outboxFailed($0) }
        wire.refuse = { kind, n in kind == 1059 && n == 1 ? GuestWordTests.notListed : nil }
        e.makeRelay = { _ in wire.relay() }
        e.setOnline(true)
        let gone = try await pushing(e, 20) { e.outboxItems().allSatisfy { $0.wrapTo == nil } }
        XCTAssertTrue(gone, "\(e.outboxItems().map(\.error))")
        XCTAssertEqual(wire.taken.filter { $0 == 1059 }.count, 2)
        XCTAssertEqual(wire.got.filter { $0 == 1059 }.count, 4, "each refused once")
        XCTAssertNil(d.thread("n:" + pk("lina")).first?.failed)
    }

    /// Still refused ten minutes after the first refusal: "Not sent", as any refusal. A restart does not
    /// begin them again, nor does Try again.
    func testTenMinutesAfterTheFirstRefusalItIsNotSent() async throws {
        let db = try Database.memory(), clock = Clock(), b = Belfry([pk("sam"): "guest"]), wire = Wire()
        wire.refuse = { kind, _ in kind == 1059 ? GuestWordTests.notListed : nil }
        func start() throws -> (SyncEngine, DirectMessages) {
            let (e, _, d) = try sam(encryption: false, db: db)
            e.outboxNow = { clock.now }
            e.setGuestSession(true, privateGroups: [])
            d.guestWord = b.word()
            e.onFailed = { d.outboxFailed($0) }
            e.makeRelay = { _ in wire.relay() }
            return (e, d)
        }
        let (first, d1) = try start(), since = clock.now
        try await d1.send("Anybody?", in: "n:" + pk("lina"))
        // as an earlier build stored it: without the time
        let stored = String(decoding: try JSONEncoder().encode(try XCTUnwrap(db.outbox().first)), as: UTF8.self)
        XCTAssertFalse(stored.contains("notListedAt"))
        first.setOnline(true)
        let waits = try await pushing(first, 10) { first.outboxItems().filter { $0.notListedAt == since }.count == 2 }
        XCTAssertTrue(waits)
        clock.now += 599
        let tries = wire.got.count
        let again = try await pushing(first, 10) { wire.got.count >= tries + 4 }
        XCTAssertTrue(again)
        XCTAssertTrue(first.outboxItems().allSatisfy { $0.status == .queued && $0.notListedAt == since }, "it moved with a later refusal")
        first.stop()

        let (e, d) = try start()
        defer { e.stop() }
        XCTAssertEqual(e.outboxItems().map(\.notListedAt), [since, since], "lost with the restart")
        clock.now += 1
        e.setOnline(true)
        let failed = try await pushing(e, 10) { e.outboxItems().allSatisfy { $0.status == .failed } }
        XCTAssertTrue(failed)
        XCTAssertEqual(e.outboxItems().count, 2, "kept for Try again")
        let m = try XCTUnwrap(d.thread("n:" + pk("lina")).first)
        XCTAssertEqual(m.failed, GuestWordTests.notListed)
        // Try again, still refused: at once
        let before = wire.got.count
        d.retry(m)
        let refused = try await pushing(e, 10) { wire.got.count == before + 2 && e.outboxItems().allSatisfy { $0.status == .failed } }
        XCTAssertTrue(refused)
        // let in after all: Try again sends it
        XCTAssertFalse(wire.taken.contains(1059))
        wire.refuse = nil
        d.retry(m)
        let gone = try await pushing(e, 10) { e.outboxItems().isEmpty }
        XCTAssertTrue(gone)
        XCTAssertEqual(wire.taken.filter { $0 == 1059 }.count, 2)
    }
    private final class Clock: @unchecked Sendable {
        private let lock = NSLock()
        private var _now = 2_000_000
        var now: Int { get { lock.withLock { _now } } set { lock.withLock { _now = newValue } } }
    }

    /// A copy that waited is judged again right before it goes (docs/encrypted.md §25): Sam is a member by then.
    func testACopyThatWaitedToBeListedIsJudgedAgain() async throws {
        let (e, enc, d) = try sam(encryption: false)
        defer { e.stop() }
        e.setGuestSession(true, privateGroups: [])
        try await d.send("Waited", in: "n:" + pk("lina"))
        let b = Belfry([pk("sam"): "guest"]), wire = Wire()
        d.guestWord = b.word()
        wire.refuse = { kind, _ in kind == 1059 ? GuestWordTests.notListed : nil }
        e.makeRelay = { _ in wire.relay() }
        e.setOnline(true)
        let waits = try await pushing(e, 10) { e.outboxItems().filter { Outbox.waitsToBeListed($0.error) }.count == 2 }
        XCTAssertTrue(waits)
        b.taken = { e.setGuestSession(false, privateGroups: []); d.enc = enc }
        b.says = [pk("sam"): "member"]
        b.now += 91
        try await Task.sleep(nanoseconds: 500_000_000) // a try under way ends as it began
        wire.refuse = nil // it would take anything now
        let out = try await pushing(e, 20) { wire.taken.filter { $0 == Enc.msg }.count == 2 }
        XCTAssertTrue(out, "\(wire.taken)")
        XCTAssertFalse(wire.taken.contains(1059), "left unencrypted on an old answer")
    }

    /// A receipt waits too, silently, and after the ten minutes it is dropped as before: never "Not sent".
    func testAReceiptThatWaitedIsDroppedSilently() async throws {
        let (e, _, _) = try sam(encryption: false)
        defer { e.stop() }
        let told = Told()
        e.onFailed = { told.add($0.localId) }
        let clock = Clock()
        e.outboxNow = { clock.now }
        let r = OutboxItem(target: .main, kind: Receipts.groupKind, content: "", tags: [Receipts.outerTag], createdAt: .now)
        XCTAssertTrue(r.isReceipt)
        e.put(r, fresh: true)
        let wire = Wire()
        wire.refuse = { kind, _ in kind == Receipts.groupKind ? GuestWordTests.notListed : nil }
        e.makeRelay = { _ in wire.relay() }
        e.setOnline(true)
        let waits = try await pushing(e, 10) { Outbox.waitsToBeListed(e.pending(r.localId)?.error) }
        XCTAssertTrue(waits)
        XCTAssertTrue(e.outboxItems().shown.isEmpty, "counted as something waiting")
        clock.now += Outbox.notListedWait
        let gone = try await pushing(e, 15) { e.pending(r.localId) == nil }
        XCTAssertTrue(gone)
        XCTAssertEqual(told.ids, [], "said as not sent")
        XCTAssertFalse(wire.taken.contains(Receipts.groupKind))
    }
    private final class Told: @unchecked Sendable {
        private let lock = NSLock()
        private var _ids = [String]()
        var ids: [String] { lock.withLock { _ids } }
        func add(_ id: String) { lock.withLock { _ids.append(id) } }
    }

    func testOnlyTheCommunityRelaysWhitelistIsWaitedFor() {
        func says(_ why: String, _ target: Target = .main, age: Int? = nil) -> Outbox.ErrorClass {
            var o = OutboxItem(target: target, kind: 1059, content: "", tags: [], createdAt: 5)
            o.notListedAt = age.map { 10_000 - $0 }
            return Outbox.classify(Outbox.refusal(why, of: o, now: 10_000))
        }
        XCTAssertEqual(says(GuestWordTests.notListed), .retry)
        XCTAssertEqual(says(GuestWordTests.notListed, age: 599), .retry)
        XCTAssertEqual(says(GuestWordTests.notListed, age: 600), .failed)
        XCTAssertEqual(says(GuestWordTests.notListed, .groups), .failed)
        XCTAssertEqual(says("restricted: not a member"), .failed)
        XCTAssertEqual(says("blocked: not in whitelist"), .failed)
        XCTAssertEqual(says("rate-limited: slow down"), .retry)
    }

    func testTheReasonShownIsTheTrueOne() {
        func why(_ e: String) -> SendWhy {
            SendWhy.make(what: "A direct message", traceStep: nil, error: e, held: nil, at: nil, tries: 1, online: true, pending: true)
        }
        XCTAssertEqual(why(DirectMessages.guestUnknown).waits, "Waiting for the belfry to answer")
        XCTAssertEqual(why(DirectMessages.notAGuest).waits, "Waiting for this phone to encrypt it")
        XCTAssertEqual(why(DirectMessages.notKnownHere).waits, SendWhy.notKnownHere)
        XCTAssertEqual(why(SyncEngine.encHold).lead(), "Waiting for this phone to encrypt it.")
        XCTAssertEqual(why(SyncEngine.encHold).state, .waiting)
        XCTAssertNil(why(SyncEngine.encHold).said, "the relay said nothing")
        XCTAssertEqual(why(DirectMessages.notKnownHere).state, .waiting)
        XCTAssertEqual(why(Outbox.waitPrefix + GuestWordTests.notListed).waits, SendWhy.notListedYet)
        XCTAssertEqual(why(Outbox.waitPrefix + GuestWordTests.notListed).state, .waiting)
        XCTAssertEqual(why(Outbox.waitPrefix + GuestWordTests.notListed).lead(), "The belfry doesn't know you're a member yet. Trying again by itself.")
        XCTAssertEqual(why(DirectMessages.guestUnknown).lead(), "Waiting for the belfry to answer.")
        XCTAssertNil(why("timeout: x").waits)
    }

    /// A receipt in a conversation with a guest goes as its messages do: the old way, on a fresh word.
    func testAReceiptToAGuestGoesTheOldWay() async throws {
        let (e, enc, d) = try sam(encryption: true)
        enc.setWorld(EncEngine.World(guests: [pk("lina")]))
        enc.formatRead(3, at: Date())
        enc.assumeWholeRead = true
        let conv = "n:" + pk("lina"), receipt = Receipt(delivered: 10, read: .at(10))
        let b = Belfry(nil)
        d.guestWord = b.word()
        let silent = await d.sendReceipt(receipt, in: conv)
        XCTAssertFalse(silent, "without the belfry's word")
        XCTAssertTrue(e.outboxItems().isEmpty)
        b.says = [pk("lina"): "guest"]
        let sent = await d.sendReceipt(receipt, in: conv)
        XCTAssertTrue(sent)
        XCTAssertEqual(e.outboxItems().compactMap(\.signed).map(\.kind), [1059, 1059])
        // not known whether it was ever encrypted: never the old way
        for o in e.outboxItems() { e.cancel(o.localId) }
        enc.assumeWholeRead = false
        let unsure = await d.sendReceipt(receipt, in: conv)
        XCTAssertFalse(unsure)
        XCTAssertTrue(e.outboxItems().isEmpty)
    }

    /// Lina's copy had left unencrypted when the belfry said member.
    func testACopyThatLeftAlreadyIsNotTakenBack() async throws {
        let (e, enc, d) = try sam(encryption: true)
        try await d.send("Half gone", in: "n:" + pk("lina"))
        // as a guest would have queued it, Lina's copy out
        for o in e.outboxItems() { e.cancel(o.localId) }
        let rid = try XCTUnwrap(d.thread("n:" + pk("lina")).first?.rid)
        let rumor = try XCTUnwrap(d.thread("n:" + pk("lina")).first?.rumor.flatMap(NostrEvent.from(json:)))
        e.enqueueDmWrap(rumor, to: pk("sam"), asGuest: true)
        let r = try await leave(e, d)
        XCTAssertEqual(r, DirectMessages.notAGuest)
        let copies = e.outboxItems().compactMap(\.signed).filter { $0.kind == Enc.msg }
        XCTAssertEqual(copies.count, 2)
        XCTAssertTrue(copies.allSatisfy { $0.tags.contains(Enc.silent) }, "Lina has it: no second notification")
        XCTAssertEqual(d.thread("n:" + pk("lina")).map(\.rid), [rid])
        XCTAssertEqual(d.thread("n:" + pk("lina")).first?.clear, true, "it says it went encrypted")
        // my encrypted copy coming back changes nothing
        _ = e.add(copies)
        await d.process()
        XCTAssertEqual(d.thread("n:" + pk("lina")).map(\.clear), [true])
        _ = enc
    }

    /// The other side: unencrypted and encrypted, in either order, is one message, "Not encrypted".
    func testBothCopiesAreOneMessage() async throws {
        for clearFirst in [true, false] {
            let (_, enc, _) = try sam(encryption: true)
            let rumor = toLina("Twice on the way")
            let made = try await enc.encrypt(rumor, people: [pk("lina")])
            let sealed = try XCTUnwrap(made).events.filter { $0.hasTag("p", pk("lina")) }
            let clear = try await GiftWrap.wrap(rumor, to: pk("lina"), signer: try LocalSigner(secret: sk("sam")))
            var cfg = BelfryConfig.defaults(domain: "example.org")
            cfg.belfryKey = pk("belfry")
            cfg.encryptedFormat = 3
            let e = SyncEngine(config: cfg, db: try Database.memory(), signer: try LocalSigner(secret: sk("lina")), localOnly: true,
                               attachmentsDir: URL(fileURLWithPath: NSTemporaryDirectory()))
            _ = e.add([try list("sam", "sam-phone"), try list("lina", "lina-phone")])
            let d = DirectMessages(engine: e)
            let mine = EncEngine(engine: e, deviceSecret: sk("lina-phone"))
            d.enc = mine
            for part in clearFirst ? [[clear], sealed] : [sealed, [clear]] {
                _ = e.add(part)
                mine.takeEnvelopes()
                await d.process()
            }
            let t = d.thread("n:" + pk("sam"))
            XCTAssertEqual(t.map(\.text), ["Twice on the way"], "clear first: \(clearFirst)")
            XCTAssertEqual(t.first?.clear, true, "clear first: \(clearFirst)")
            XCTAssertNotNil(t.first?.rumor, "the encrypted copy was not taken in")
        }
    }

    /// An e-mail and a message to a key that is nobody's guest go as they always did, nobody asked.
    func testMailAndOutsideKeysAreNotHeld() async throws {
        let (e, _, d) = try sam(encryption: true)
        let b = Belfry(nil)
        d.guestWord = b.word()
        let mail = GiftWrap.rumor(kind: 1301, pubkey: pk("sam"), tags: [["email-id", "e1"], ["rcpt-to", "x@example.com"]], content: "raw")
        // from an earlier version, and from this one
        for g in [nil, false] as [Bool?] {
            e.enqueueDmWrap(mail, to: pk("bridge"), asGuest: g)
            let r = try await leave(e, d)
            XCTAssertNil(r)
            for o in e.outboxItems() { e.cancel(o.localId) }
        }
        let outside = GiftWrap.rumor(kind: 14, pubkey: pk("sam"), tags: [["p", pk("outsider")]], content: "Hello")
        e.enqueueDmWrap(outside, to: pk("outsider"), asGuest: false)
        let r = try await leave(e, d)
        XCTAssertNil(r)
        XCTAssertTrue(b.asked.isEmpty, "the belfry was asked about an outside key")
        for o in e.outboxItems() { e.cancel(o.localId) }
        // a guest's e-mail: only the guest is asked about; the belfry has it already: my copy just goes
        e.setGuestSession(true, privateGroups: [])
        e.enqueueDmWrap(mail, to: pk("sam"), asGuest: true)
        b.says = [pk("sam"): "member"]
        b.taken = { e.setGuestSession(false, privateGroups: []) }
        let own = try await leave(e, d)
        XCTAssertNil(own, "an e-mail would be sent a second time")
        XCTAssertEqual(b.asked, [[pk("sam")]])
    }
}
