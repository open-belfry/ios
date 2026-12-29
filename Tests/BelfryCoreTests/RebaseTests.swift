import XCTest
@testable import BelfryCore

/// What is replaced whole is never written on a copy this phone does not hold: the newest is read first, and
/// only what the person changed is put on it.
final class RebaseTests: XCTestCase {
    private let secret = Crypto.sha256(Data("rebase-sam".utf8))
    private var me: String { Enc.pub(secret) }

    /// The community relay: asks for the sign-in, answers a question about my own things only when it may.
    private final class Wire: @unchecked Sendable {
        private let lock = NSLock()
        private var _held = [NostrEvent](), _silent = false, _asked = 0
        var held: [NostrEvent] { get { lock.withLock { _held } } set { lock.withLock { _held = newValue } } }
        var silent: Bool { get { lock.withLock { _silent } } set { lock.withLock { _silent = newValue } } }
        /// The questions about what is about to be replaced.
        var asked: Int { lock.withLock { _asked } }
        private var _got = [NostrEvent]()
        var got: [NostrEvent] { lock.withLock { _got } }
        /// Closes the question with these words.
        private var _closes = ""
        var closes: String { get { lock.withLock { _closes } } set { lock.withLock { _closes = newValue } } }
        /// Refuses for good what holds this.
        private var _refuses = ""
        var refuses: String { get { lock.withLock { _refuses } } set { lock.withLock { _refuses = newValue } } }

        /// Another device's, written right before this phone's next write.
        private var _between: NostrEvent?
        private var _loses = false
        /// The next write gets no answer, the connection breaks; ARRIVES: the relay has it all the same.
        var loses: Bool { get { lock.withLock { _loses } } set { lock.withLock { _loses = newValue } } }
        var arrives = false
        /// The relay keeps this phone's write beside another person's later one (`between`).
        var keepsBoth = false
        /// What the relay says then; empty: OK, as the groups relay does.
        var newer = "duplicate: have a newer event"
        var between: NostrEvent? { get { lock.withLock { _between } } set { lock.withLock { _between = newValue } } }

        func relay() -> Relay {
            let r = Relay(url: "wss://relay.example.org")
            r.testSink = { [weak self, weak r] text in
                guard let self, let a = JSON.parse(text) as? [Any], let what = a.first as? String else { return }
                var out = [String]()
                switch what {
                case "AUTH", "EVENT":
                    guard let o = a.last as? [String: Any], let e = NostrEvent.from(object: o) else { return }
                    if what == "EVENT", !self.refuses.isEmpty, e.content.contains(self.refuses) {
                        out = ["[\"OK\",\"\(e.id)\",false,\"blocked: not this\"]"]
                        break
                    }
                    if what == "EVENT", self.loses { // it came, the answer never does
                        self.loses = false
                        if self.arrives { self.held.append(e) }
                        if let b = self.between { self.between = nil; self.held.append(b) }
                        DispatchQueue.global().async { r?.dropForTest() }
                        return
                    }
                    if what == "EVENT", let b = self.between {
                        self.between = nil
                        self.held.append(b)
                        if self.keepsBoth { self.held.append(e); self.lock.withLock { self._got.append(e) } }
                        out = ["[\"OK\",\"\(e.id)\",\(self.newer.isEmpty),\"\(self.newer)\"]"]
                        break
                    }
                    if what == "EVENT" { self.lock.withLock { self._got.append(e); self._held.append(e) } }
                    out = ["[\"OK\",\"\(e.id)\",true,\"\"]"]
                case "REQ":
                    guard let sub = a[1] as? String else { return }
                    if sub.hasPrefix("q"), let f = a.last as? [String: Any], f["authors"] != nil, let kinds = f["kinds"] as? [Int], kinds == [0] || kinds == [30078] {
                        self.lock.withLock { self._asked += 1 }
                        if self.silent { return }
                        if !self.closes.isEmpty {
                            let no = "[\"CLOSED\",\"\(sub)\",\"\(self.closes)\"]"
                            DispatchQueue.global().async { r?.receiveForTest(no) }
                            return
                        }
                        let d = f["#d"] as? [String]
                        out = self.held.filter { e in kinds.contains(e.kind) && (d == nil || d!.contains(e.tag("d") ?? "")) }.map { "[\"EVENT\",\"\(sub)\",\($0.json)]" }
                    }
                    out.append("[\"EOSE\",\"\(sub)\"]")
                default: break
                }
                DispatchQueue.global().async { for o in out { r?.receiveForTest(o) } }
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.05) { r.receiveForTest(#"["AUTH","c1"]"#) }
            return r
        }
    }

    private func fresh(_ wire: Wire) throws -> SyncEngine {
        let e = SyncEngine(config: .defaults(domain: "example.org"), db: try Database.memory(), signer: try LocalSigner(secret: secret), localOnly: false,
                           attachmentsDir: FileManager.default.temporaryDirectory)
        e.makeRelay = { _ in wire.relay() }
        return e
    }
    private func mine(_ kind: Int, _ content: String, _ tags: [Tag] = [], at: Int = 1000) throws -> NostrEvent {
        try Enc.signWith(secret, kind: kind, createdAt: at, tags: tags, content: content)
    }
    private func pushing(_ e: SyncEngine, _ seconds: Int, _ ok: () -> Bool) async throws -> Bool {
        for _ in 0..<seconds {
            await e.flush()
            for _ in 0..<20 { if ok() { return true }; try await Task.sleep(nanoseconds: 50_000_000) }
        }
        return ok()
    }

    /// A member with a full profile, a phone that holds nothing of it, the answer held back.
    func testAFreshPhoneNeverEmptiesMyProfile() async throws {
        let before = SyncEngine.groupReadTimeout
        SyncEngine.groupReadTimeout = 0.5
        defer { SyncEngine.groupReadTimeout = before }
        let wire = Wire(), e = try fresh(wire)
        defer { e.stop() }
        wire.held = [try mine(0, #"{"name":"Sam","display_name":"Sam","about":"I keep the bees","picture":"https://files.example.org/sam.jpg","nip05":"sam@example.org","lud16":"sam@pay.example.org","bot":false}"#),
                     try mine(30078, #"{"tags":["bees","bread"],"share":"country","place":{"country":"BE"},"later":{"x":1}}"#, [["d", Derive.profileD]])]
        wire.silent = true
        // the form showed nothing: a name is typed, a tag is added
        let d = Derive(events: e.snapshot(), me: me)
        XCTAssertTrue(d.myProfileJSON.isEmpty)
        _ = e.enqueue(Actions.saveProfile(current: d.myProfileJSON, name: "Samira", about: "", nip05: nil), over: JSON.encode(d.myProfileJSON))
        _ = e.enqueue(Actions.saveExtras(tags: ["honey"], share: .city, place: nil, current: d.myExtrasContent), over: d.myExtrasContent ?? "{}")
        e.setOnline(true)
        let waits = try await pushing(e, 10) { wire.asked > 1 && e.outboxItems().allSatisfy { $0.error != nil } }
        XCTAssertTrue(waits, "\(e.outboxItems().map(\.error))")
        XCTAssertTrue(wire.got.isEmpty, "written without knowing what is there")
        XCTAssertEqual(e.outboxItems().map(\.status), [.queued, .queued])

        wire.silent = false
        let went = try await pushing(e, 20) { e.outboxItems().isEmpty }
        XCTAssertTrue(went, "\(e.outboxItems().map(\.error))")
        let profile = try XCTUnwrap(wire.got.first { $0.kind == 0 }), o = Rebase.object(profile.content)
        XCTAssertGreaterThan(profile.createdAt, 1000)
        XCTAssertEqual(o["name"] as? String, "Samira")
        XCTAssertEqual(o["display_name"] as? String, "Samira")
        XCTAssertEqual(o["about"] as? String, "I keep the bees")
        XCTAssertEqual(o["picture"] as? String, "https://files.example.org/sam.jpg")
        XCTAssertEqual(o["nip05"] as? String, "sam@example.org")
        XCTAssertEqual(o["lud16"] as? String, "sam@pay.example.org")
        let x = Rebase.object(try XCTUnwrap(wire.got.first { $0.kind == 30078 }).content)
        XCTAssertEqual(x["tags"] as? [String], ["bees", "bread", "honey"])
        XCTAssertEqual(x["share"] as? String, "country")
        XCTAssertNotNil(x["place"])
        XCTAssertNotNil(x["later"])
    }

    /// The relay refuses the question: as a refused write. Not on its list yet: ten minutes of tries; else "Not sent".
    func testARefusedQuestionIsARefusal() async throws {
        for (words, status) in [("restricted: you are not on the whitelist", OutboxItem.Status.queued), ("blocked: not for you", .failed)] {
            let wire = Wire(), e = try fresh(wire)
            defer { e.stop() }
            wire.closes = words
            _ = e.enqueue(Actions.saveProfile(current: [:], name: "Sam", about: ""), over: "{}")
            e.setOnline(true)
            let said = try await pushing(e, 10) { e.outboxItems().first?.error != nil }
            XCTAssertTrue(said)
            let i = try XCTUnwrap(e.outboxItems().first)
            XCTAssertEqual(i.status, status, words)
            XCTAssertEqual(i.notListedAt != nil, status == .queued, words)
            XCTAssertTrue(wire.got.isEmpty)
        }
    }

    /// "None" is an answer: a new member's first profile goes as it is.
    func testAFirstProfile() async throws {
        let wire = Wire(), e = try fresh(wire)
        defer { e.stop() }
        _ = e.enqueue(Actions.saveProfile(current: [:], name: "Sam", about: "Hello"), over: "{}")
        e.setOnline(true)
        let went = try await pushing(e, 10) { e.outboxItems().isEmpty }
        XCTAssertTrue(went)
        XCTAssertEqual(Rebase.object(wire.got.first?.content ?? "")["about"] as? String, "Hello")
        XCTAssertEqual(wire.asked, 2, "before it, and once more after it")
    }

    /// Changed on another device while this one was offline, with a clock ahead: both changes stand, and it is newer.
    func testAChangeMadeElsewhereMeanwhile() async throws {
        let wire = Wire(), e = try fresh(wire)
        defer { e.stop() }
        _ = e.add([try mine(0, #"{"name":"Sam","about":"Old words","picture":"https://files.example.org/a.jpg"}"#)])
        let d = Derive(events: e.snapshot(), me: me), ahead = Int.now + 200
        wire.held = [try mine(0, #"{"name":"Sam","about":"Old words","picture":"https://files.example.org/b.jpg"}"#, at: ahead)]
        _ = e.enqueue(Actions.saveProfile(current: d.myProfileJSON, name: "Sam", about: "New words"), over: JSON.encode(d.myProfileJSON))
        e.setOnline(true)
        let went = try await pushing(e, 10) { e.outboxItems().isEmpty }
        XCTAssertTrue(went)
        let got = try XCTUnwrap(wire.got.first), o = Rebase.object(got.content)
        XCTAssertEqual(got.createdAt, ahead + 1)
        XCTAssertEqual(o["about"] as? String, "New words")
        XCTAssertEqual(o["picture"] as? String, "https://files.example.org/b.jpg")
    }

    /// Another device writes between the question and this write, the relay says so: not taken for sent.
    func testADuplicateMeansReadAgain() async throws {
        for words in ["duplicate: have a newer event", "replaced: have newer event", ""] { try await readAgain(words) }
    }
    private func readAgain(_ words: String) async throws {
        let wire = Wire(), e = try fresh(wire)
        defer { e.stop() }
        wire.newer = words
        wire.held = [try mine(0, #"{"name":"Sam","about":"Old words"}"#)]
        let ahead = Int.now + 100
        wire.between = try mine(0, #"{"name":"Sam","about":"Old words","picture":"https://files.example.org/b.jpg"}"#, at: ahead)
        _ = e.enqueue(Actions.saveProfile(current: ["name": "Sam", "about": "Old words"], name: "Sam", about: "New words"), over: #"{"name":"Sam","about":"Old words"}"#)
        e.setOnline(true)
        let went = try await pushing(e, 10) { e.outboxItems().isEmpty }
        XCTAssertTrue(went, "\(e.outboxItems().map(\.error))")
        let got = wire.got.filter { $0.kind == 0 }
        XCTAssertEqual(got.count, 1, "taken for sent")
        let o = Rebase.object(got.first?.content ?? "")
        XCTAssertEqual(o["about"] as? String, "New words")
        XCTAssertEqual(o["picture"] as? String, "https://files.example.org/b.jpg")
        XCTAssertEqual(got.first?.createdAt, ahead + 1)
    }

    /// The same field changed there meanwhile: theirs stands, nothing more is written.
    func testTheirLaterChangeOfTheSameFieldStands() async throws {
        for words in ["replaced: have newer event", ""] {
            let wire = Wire(), e = try fresh(wire), old = #"{"name":"Sam","display_name":"Sam","about":"Bees"}"#
            defer { e.stop() }
            wire.held = [try mine(0, old)]
            wire.newer = words
            wire.between = try mine(0, #"{"name":"Sam","display_name":"Sam","about":"Bread"}"#, at: Int.now + 50)
            e.setOnline(false)
            _ = e.enqueue(Actions.saveProfile(current: Rebase.object(old), name: "Sam", about: "Honey"), over: old)
            e.setOnline(true)
            let went = try await pushing(e, 10) { e.outboxItems().isEmpty }
            XCTAssertTrue(went, "\(e.outboxItems().map(\.error))")
            XCTAssertTrue(wire.got.isEmpty, "written over it")
            XCTAssertEqual(Derive(events: e.snapshot(), me: me).myProfileJSON["about"] as? String, "Bread")
        }
    }

    /// No answer to the write. Next time: it arrived; it never did; or another device's is there: then it waits
    /// for the person, and Try again writes only what is left. Over a restart too.
    func testNoAnswerToTheWrite() async throws {
        let old = #"{"name":"Sam","display_name":"Sam","about":"Bees"}"#
        for how in ["arrived", "lost", "another", "another, nothing left"] {
            let wire = Wire()
            var e = try fresh(wire)
            wire.held = [try mine(0, old)]
            wire.loses = true
            wire.arrives = how == "arrived"
            if how.hasPrefix("another") { wire.between = try mine(0, how == "another" ? #"{"name":"Sam","display_name":"Sam","about":"Bread"}"# : #"{"name":"Ana","display_name":"Ana","about":"Bread"}"#, at: Int.now + 50) }
            e.setOnline(false)
            _ = e.enqueue(Actions.saveProfile(current: Rebase.object(old), name: "Samira", about: "Honey"), over: old)
            e.setOnline(true)
            let lost = try await pushing(e, 10) { !wire.loses }
            XCTAssertTrue(lost, how)
            for _ in 0..<100 where e.outboxItems().first?.error == nil { try await Task.sleep(nanoseconds: 10_000_000) }
            // the app is started again
            e.stop()
            if how == "arrived" || how == "lost" { XCTAssertNotNil(e.db.outbox().first?.sent, how) }
            e = SyncEngine(config: e.config, db: e.db, signer: e.signer, localOnly: false, attachmentsDir: FileManager.default.temporaryDirectory)
            e.makeRelay = { _ in wire.relay() }
            defer { e.stop() }
            let over = try await pushing(e, 20) { e.outboxItems().isEmpty || e.outboxItems().first?.status == .failed }
            XCTAssertTrue(over, "\(how): \(e.outboxItems().map(\.error))")
            switch how {
            case "arrived":
                XCTAssertTrue(e.outboxItems().isEmpty)
                XCTAssertTrue(wire.got.isEmpty, "sent twice")
            case "lost":
                XCTAssertTrue(e.outboxItems().isEmpty)
                XCTAssertEqual(Rebase.object(wire.got.first?.content ?? "")["name"] as? String, "Samira")
            case "another":
                let i = try XCTUnwrap(e.outboxItems().first)
                XCTAssertEqual(i.error, SyncEngine.changedElsewhere)
                XCTAssertTrue(wire.got.isEmpty, "sent by itself")
                XCTAssertEqual(Refusal.shown(SyncEngine.changedElsewhere), "This was changed elsewhere meanwhile. Try again puts your change on it.")
                e.retry(i.localId)
                let went = try await pushing(e, 10) { e.outboxItems().isEmpty }
                XCTAssertTrue(went)
                let o = Rebase.object(wire.got.last?.content ?? "")
                XCTAssertEqual(o["name"] as? String, "Samira")
                XCTAssertEqual(o["about"] as? String, "Bread", "the whole first change went")
            default:
                XCTAssertTrue(e.outboxItems().isEmpty)
                XCTAssertTrue(wire.got.isEmpty)
            }
        }
    }

    /// The channels' order: each admin has their own, the latest counts. Mine is stored, but Ana's came later.
    func testAnotherAdminsLaterOneIsTheOneThatCounts() async throws {
        let ana = Crypto.sha256(Data("rebase-ana".utf8)), wire = Wire(), e = try fresh(wire)
        defer { e.stop() }
        wire.newer = ""
        wire.keepsBoth = true
        wire.between = try Enc.signWith(ana, kind: 30078, createdAt: Int.now + 50, tags: [["d", Derive.orderD]], content: #"{"order":["x","y"]}"#)
        e.setOnline(false)
        _ = e.enqueue(Actions.pinForEveryone("a", previous: [:]), over: "{}", by: [me, Enc.pub(ana)])
        e.setOnline(true)
        let went = try await pushing(e, 10) { e.outboxItems().isEmpty }
        XCTAssertTrue(went, "\(e.outboxItems().map(\.error))")
        XCTAssertEqual(wire.got.count, 2, "mine was taken for read")
        let o = Rebase.object(wire.got.last?.content ?? "")
        XCTAssertEqual(o["order"] as? [String], ["x", "y"])
        XCTAssertEqual(o["pinned"] as? [String], ["a"])
    }

    /// A newer copy held here that the relay does not have: the write goes on the relay's, and is dated after both.
    func testTheRelaysCopyIsTheOneItIsPutOn() async throws {
        let wire = Wire(), e = try fresh(wire), old = #"{"name":"Sam","display_name":"Sam","about":"Bees"}"#, ahead = Int.now + 60
        defer { e.stop() }
        wire.held = [try mine(0, old)]
        _ = e.add([try mine(0, #"{"name":"Sam","display_name":"Sam","about":"Bees","website":"https://never.example.org"}"#, at: ahead)])
        e.setOnline(false)
        _ = e.enqueue(Actions.saveProfile(current: Rebase.object(old), name: "Sam", about: "Honey"), over: old)
        e.setOnline(true)
        let went = try await pushing(e, 10) { e.outboxItems().isEmpty }
        XCTAssertTrue(went, "\(e.outboxItems().map(\.error))")
        let got = try XCTUnwrap(wire.got.last), o = Rebase.object(got.content)
        XCTAssertEqual(o["about"] as? String, "Honey")
        XCTAssertNil(o["website"])
        XCTAssertGreaterThan(got.createdAt, ahead)
    }

    /// A tag this app does not write survives.
    func testTagsOfTheCopyThereAreKept() async throws {
        let wire = Wire(), e = try fresh(wire)
        defer { e.stop() }
        wire.held = [try mine(0, #"{"name":"Sam"}"#, [["client", "other"], ["zap", "x", "1"]])]
        _ = e.enqueue(Actions.saveProfile(current: ["name": "Sam"], name: "Samira", about: ""), over: #"{"name":"Sam"}"#)
        let went = try await pushing(e, 10) { e.outboxItems().isEmpty }
        XCTAssertTrue(went)
        let tags = try XCTUnwrap(wire.got.last).tags
        XCTAssertTrue(tags.contains(["zap", "x", "1"]))
        XCTAssertFalse(tags.contains(["client", "other"]))
    }

    /// What is sent as it was made, the read state: a newer one is there, so it is out, and holds nothing up.
    func testANewerReadStateEndsTheWait() async throws {
        XCTAssertEqual(Outbox.classify("replaced: have newer event"), .duplicate)
        let wire = Wire(), e = try fresh(wire), read: [Tag] = [["d", ReadState.readD]]
        defer { e.stop() }
        wire.newer = "replaced: have newer event"
        wire.between = try mine(ReadState.kind, "newer", read, at: Int.now + 50)
        e.setOnline(false)
        _ = e.enqueueEncryptedToMe(Draft(.main, kind: ReadState.kind, content: "{}", tags: read))
        e.setOnline(true)
        let out = try await pushing(e, 5) { e.outboxItems().isEmpty }
        XCTAssertTrue(out, "\(e.outboxItems().map(\.error))")
        for _ in 0..<2 { await e.flush() }
        XCTAssertTrue(wire.got.isEmpty, "sent again")
    }

    /// My pins, encrypted to myself: two taps on a phone that held none, the pins of the other device stay.
    func testMyPinsOfAnotherDeviceStay() async throws {
        let wire = Wire(), e = try fresh(wire), signer = try LocalSigner(secret: secret)
        defer { e.stop() }
        let there = try await signer.nip44Encrypt(peer: me, plaintext: Pins.serialize(["garden", "kitchen"]))
        wire.held = [try mine(30078, there, [["d", Pins.d]])]
        e.setOnline(false) // both wait: else the first may be on its way before the second is there
        func pin(_ was: [String], _ now: [String]) { _ = e.enqueueEncryptedToMe(Draft(.main, kind: 30078, content: Pins.serialize(now), tags: [["d", Pins.d]]), over: Pins.serialize(was)) }
        pin([], ["bikes"])
        pin(["bikes"], ["bikes", "library"])
        XCTAssertEqual(e.outboxItems().count, 1, "the newer one replaces the one that waits")
        e.setOnline(true)
        let went = try await pushing(e, 10) { e.outboxItems().isEmpty }
        XCTAssertTrue(went, "\(e.outboxItems().map(\.error))")
        let plain = try await signer.nip44Decrypt(peer: me, payload: try XCTUnwrap(wire.got.first).content)
        XCTAssertEqual(Pins.parse(plain), ["garden", "kitchen", "bikes", "library"])
    }

    /// Two changes wait: the second does not undo the first, whichever fields they touch.
    func testTwoWaitingChangesBothStand() async throws {
        let wire = Wire(), e = try fresh(wire)
        defer { e.stop() }
        wire.held = [try mine(0, #"{"name":"Sam","about":"Bees","lud16":"sam@pay.example.org"}"#)]
        func save(_ name: String, _ about: String) {
            let d = Derive(events: e.snapshot(), me: me)
            _ = e.enqueue(Actions.saveProfile(current: d.myProfileJSON, name: name, about: about), over: JSON.encode(d.myProfileJSON))
        }
        save("Samira", "")            // the form was empty
        save("Samira", "Honey, too")  // the form showed the first change
        XCTAssertEqual(e.outboxItems().count, 2)
        e.setOnline(true)
        let went = try await pushing(e, 10) { e.outboxItems().isEmpty }
        XCTAssertTrue(went, "\(e.outboxItems().map(\.error))")
        XCTAssertEqual(wire.got.count, 2)
        XCTAssertGreaterThan(wire.got[1].createdAt, wire.got[0].createdAt)
        let o = Rebase.object(wire.got[1].content)
        XCTAssertEqual(o["name"] as? String, "Samira")
        XCTAssertEqual(o["about"] as? String, "Honey, too")
        XCTAssertEqual(o["lud16"] as? String, "sam@pay.example.org")
    }

    /// Refused for good, then a newer change of one of its fields goes out: Try again brings back the other only.
    func testTryAgainOnAnOlderChangeUndoesNothingNewer() async throws {
        let wire = Wire(), e = try fresh(wire)
        defer { e.stop() }
        wire.held = [try mine(0, #"{"name":"Sam","about":"Bees"}"#)]
        _ = e.add(wire.held)
        func save(_ name: String, _ about: String) -> String {
            let d = Derive(events: e.snapshot(), me: me)
            return e.enqueue(Actions.saveProfile(current: d.myProfileJSON, name: name, about: about), over: JSON.encode(d.myProfileJSON))
        }
        wire.refuses = "Samwise"
        e.setOnline(true)
        let first = save("Samwise", "Honey")
        let refused = try await pushing(e, 10) { e.outboxItems().first?.status == .failed }
        XCTAssertTrue(refused, "\(e.outboxItems().map(\.error))")
        _ = save("Samira", "Honey")
        let went = try await pushing(e, 10) { e.outboxItems().count == 1 }
        XCTAssertTrue(went)
        XCTAssertEqual(Rebase.object(wire.got.last?.content ?? "")["name"] as? String, "Samira")
        wire.refuses = ""
        e.retry(first)
        let again = try await pushing(e, 10) { e.outboxItems().isEmpty }
        XCTAssertTrue(again)
        let o = Rebase.object(wire.got.last?.content ?? "")
        XCTAssertEqual(wire.got.count, 2)
        XCTAssertEqual(o["name"] as? String, "Samira")
        XCTAssertEqual(o["about"] as? String, "Honey")
        // nothing left of it: gone by itself
        wire.refuses = "Samuel"
        _ = save("Samuel", "Honey")
        let no = try await pushing(e, 10) { e.outboxItems().first?.status == .failed }
        XCTAssertTrue(no)
        _ = save("Sam", "Honey")
        let empty = try await pushing(e, 10) { e.outboxItems().isEmpty }
        XCTAssertTrue(empty, "\(e.outboxItems().map(\.content))")
    }

    /// Something this app does not know survives in every one of them.
    func testWhatThisAppDoesNotKnowSurvives() async throws {
        let wire = Wire(), e = try fresh(wire), signer = try LocalSigner(secret: secret)
        defer { e.stop() }
        func sealed(_ s: String) async throws -> String { try await signer.nip44Encrypt(peer: me, plaintext: s) }
        wire.held = [
            try mine(0, #"{"name":"Sam","new_thing":[1]}"#),
            try mine(30078, #"{"tags":[],"new_thing":[1]}"#, [["d", Derive.profileD]]),
            try mine(30078, #"{"order":["a","b"],"categories":[{"name":"Food","channels":["a"]}],"pinned":["b"],"new_thing":[1]}"#, [["d", Derive.orderD]]),
            try mine(30078, try await sealed(#"{"v":1,"c":["a"],"new_thing":[1]}"#), [["d", Pins.d]]),
            try mine(30078, try await sealed(#"{"v":1,"read_receipts":true,"outside_people":{"p1":{"s":"accepted","at":5}},"new_thing":[1]}"#), [["d", MySettings.d]]),
        ]
        _ = e.enqueue(Actions.saveProfile(current: [:], name: "Samira", about: ""), over: "{}")
        _ = e.enqueue(Actions.saveExtras(tags: ["honey"], share: .city, place: nil), over: "{}")
        _ = e.enqueue(Actions.pinForEveryone("a", previous: [:]), over: "{}", by: [me])
        _ = e.enqueueEncryptedToMe(Draft(.main, kind: 30078, content: Pins.serialize(["b"]), tags: [["d", Pins.d]]), over: Pins.serialize([]))
        _ = e.enqueueEncryptedToMe(Draft(.main, kind: 30078, content: MySettings(readReceipts: false).serialize(), tags: [["d", MySettings.d]]), over: MySettings().serialize())
        XCTAssertEqual(Set(e.outboxItems().compactMap(Rebase.name)).count, 5, "each has a name while it waits")
        e.setOnline(true)
        let went = try await pushing(e, 20) { e.outboxItems().isEmpty }
        XCTAssertTrue(went, "\(e.outboxItems().map(\.error))")
        XCTAssertEqual(wire.got.count, 5)
        for x in wire.got {
            let d = x.tag("d"), hidden = d == Pins.d || d == MySettings.d
            let o = Rebase.object(hidden ? try await signer.nip44Decrypt(peer: me, payload: x.content) : x.content)
            XCTAssertNotNil(o["new_thing"], d ?? "profile")
            switch d {
            case Derive.orderD:
                XCTAssertEqual(o["pinned"] as? [String], ["b", "a"])
                XCTAssertEqual(o["order"] as? [String], ["a", "b"])
                XCTAssertEqual((o["categories"] as? [Any])?.count, 1)
            case Pins.d: XCTAssertEqual(o["c"] as? [String], ["a", "b"])
            case MySettings.d:
                XCTAssertEqual(o["read_receipts"] as? Bool, false)
                XCTAssertNotNil((o["outside_people"] as? [String: Any])?["p1"])
            default: break
            }
        }
    }

    /// vectors/rebase.json, shared with the web and Android.
    func testSharedCases() throws {
        let v = try vector("rebase")
        func text(_ x: Any?) -> String? { (x as? [String: Any]).map { JSON.encode($0) } }
        func check(_ got: String?, _ want: Any?, _ name: String) { XCTAssertEqual(Rebase.object(got ?? "") as NSDictionary, (want as? [String: Any] ?? [:]) as NSDictionary, name) }
        let merges = v.list("merge"), chains = v.list("chain"), dates = v.list("date"), lefts = v.list("left")
        XCTAssertEqual([merges.count, chains.count, dates.count, lefts.count], [36, 8, 7, 8])
        for c in merges {
            check(Rebase.content(base: text(c["base"]), new: text(c["new"]) ?? "", current: text(c["current"]), fills: c["fills"] as? [String] ?? []), c["expected"], c.str("name") ?? "")
        }
        for c in chains {
            var now = text(c["current"])
            var refused = [(base: String, new: String)]()
            for x in c.list("changes") {
                let base = text(x["base"]) ?? "{}", new = text(x["new"]) ?? ""
                if x["refused"] as? Bool == true { refused.append((base, new)); continue }
                now = Rebase.content(base: base, new: new, current: now)
                refused = refused.compactMap { o in
                    Rebase.left(olderBase: Rebase.object(o.base), older: Rebase.object(o.new), newerBase: Rebase.object(base), newer: Rebase.object(new)).map { (o.base, JSON.encode($0)) }
                }
            }
            for x in refused { now = Rebase.content(base: x.base, new: x.new, current: now) }
            check(now, c["expected"], c.str("name") ?? "")
        }
        for c in lefts {
            let older = c["older"] as? [String: Any] ?? [:], newer = c["newer"] as? [String: Any] ?? [:]
            func o(_ x: Any?) -> [String: Any] { x as? [String: Any] ?? [:] }
            let got = Rebase.left(olderBase: o(older["base"]), older: o(older["new"]), newerBase: o(newer["base"]), newer: o(newer["new"]))
            XCTAssertEqual(got.map { $0 as NSDictionary }, (c["expected"] as? [String: Any]).map { $0 as NSDictionary }, c.str("name") ?? "")
        }
        let again = v.list("again"), tags = v.list("tags")
        XCTAssertEqual([again.count, tags.count], [21, 3])
        for c in again {
            let name = c.str("name") ?? "", a = c["answer"] as? [String: Any]
            func yes(_ k: String) -> Bool { c[k] as? Bool == true }
            let sent = c.dict("sent")
            let got = Rebase.next(base: text(c["base"]), mine: text(c["mine"]) ?? "", on: text(c["on"]) ?? "{}", at: sent.int("at") ?? 0,
                                  answer: a.map { ($0.int("at") ?? 0, text($0["content"]) ?? "") }, given: yes("given") || (a != nil && a?.str("id") == sent.str("id")),
                                  ok: yes("ok"), later: yes("later"), own: yes("own"))
            let there = text(a?["content"])
            switch got {
            case .out: XCTAssertEqual("out", c.str("next"), name)
            case .first: XCTAssertEqual("first", c.str("next"), name)
            case .on(let l), .notSent(let l):
                if case .on = got { XCTAssertEqual("on", c.str("next"), name) } else { XCTAssertEqual("not sent", c.str("next"), name) }
                check(Rebase.content(base: text(c["base"]), new: l, current: there), c["write"], name)
            }
        }
        for c in tags { XCTAssertEqual(Rebase.tags(c["mine"] as? [Tag] ?? [], onto: c["current"] as? [Tag] ?? []), c["expected"] as? [Tag], c.str("name") ?? "") }
        for c in dates {
            XCTAssertEqual(Rebase.date(change: c.int("change") ?? 0, current: c.int("current"), now: c.int("now") ?? 0), c.int("expected"), c.str("name") ?? "")
        }
    }

    /// A channel's web settings this phone does not hold: choosing what may be posted leaves it public.
    func testTheWebSettingsKeepWhatThisPhoneDidNotKnow() throws {
        let key = String(repeating: "d", count: 64)
        let group = NostrEvent(id: String(repeating: "1", count: 64), pubkey: key, createdAt: 10, kind: 39000, tags: [["d", "garden"], ["name", "Garden"], ["public"], ["open"]], content: "")
        let d = Derive(events: [group], me: me)
        let g = try XCTUnwrap(d.group("garden")), draft = try XCTUnwrap(Actions.setAccepts(g, takes: ["event"], derive: d))
        let there = #"{"on":true,"visibility":"public","slug":"our-garden","periods":[{"from":1}]}"#
        let out = Rebase.object(Rebase.content(base: JSON.encode(d.webContent(g)), new: draft.content, current: there, fills: ["on", "visibility", "slug"]))
        XCTAssertEqual(out["visibility"] as? String, "public")
        XCTAssertEqual(out["slug"] as? String, "our-garden")
        XCTAssertEqual(out["on"] as? Bool, true)
        XCTAssertEqual(out["accepts"] as? [String], ["event"])
        XCTAssertTrue(d.webAuthors(g).contains(key))
    }
}
