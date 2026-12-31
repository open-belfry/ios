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

        /// Seconds before a write is answered (it is there at once).
        private var _slow = 0.0
        var slow: Double { get { lock.withLock { _slow } } set { lock.withLock { _slow = newValue } } }

        /// Another device's, written right before this phone's next write.
        private var _between: NostrEvent?
        /// What the relay says then.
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
                    if what == "EVENT", let b = self.between {
                        self.between = nil
                        self.held.append(b)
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
                DispatchQueue.global().asyncAfter(deadline: .now() + (what == "EVENT" ? self.slow : 0)) { for o in out { r?.receiveForTest(o) } }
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
        // there is a name, and there are tags: asked, nothing is written
        let asked = try await pushing(e, 20) { e.outboxItems().allSatisfy { $0.status == .failed } }
        XCTAssertTrue(asked, "\(e.outboxItems().map(\.error))")
        XCTAssertEqual(e.outboxItems().map(\.error), [SyncEngine.changed, SyncEngine.changed])
        XCTAssertTrue(wire.got.isEmpty)
        for i in e.outboxItems() { e.retry(i.localId, anyway: true) }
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
        XCTAssertEqual(x["tags"] as? [String], ["honey"])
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
        XCTAssertEqual(wire.asked, 2, "read before and after")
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
        for words in ["duplicate: have a newer event", "replaced: have newer event"] { try await readAgain(words) }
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

    /// The same field changed on another device: not saved, nothing written, both are said; "Keep mine" changes only mine.
    func testTheSameFieldChangedElsewhereIsAsked() async throws {
        let wire = Wire(), e = try fresh(wire)
        defer { e.stop() }
        wire.held = [try mine(0, #"{"name":"Sam","about":"Theirs","picture":"b"}"#, at: 2000)]
        let id = e.enqueue(Draft(.main, kind: 0, content: #"{"name":"Sam","about":"Mine","picture":"a"}"#, tags: []), over: #"{"name":"Sam","about":"Old","picture":"a"}"#)
        e.setOnline(true)
        let asked = try await pushing(e, 10) { e.outboxItems().first?.status == .failed }
        XCTAssertTrue(asked)
        XCTAssertTrue(wire.got.isEmpty)
        let item = try XCTUnwrap(e.outboxItems().first)
        XCTAssertEqual(Refusal.words(item.error), "Somebody changed this meanwhile.")
        let said = await e.conflict(item), c = try XCTUnwrap(said)
        XCTAssertEqual(c.by, me)
        XCTAssertEqual(c.at, 2000)
        XCTAssertEqual(c.keys, ["about"])
        XCTAssertEqual(c.theirs["about"] as? String, "Theirs")
        XCTAssertEqual(c.mine["about"] as? String, "Mine")
        e.retry(id, anyway: true)
        let went = try await pushing(e, 10) { e.outboxItems().isEmpty }
        XCTAssertTrue(went, "\(e.outboxItems().map(\.error))")
        let o = Rebase.object(wire.got.last?.content ?? "")
        XCTAssertEqual(o["about"] as? String, "Mine")
        XCTAssertEqual(o["picture"] as? String, "b")
    }

    /// The relay says yes and keeps a newer one that came in the same moment: seen by the read after, asked.
    func testAYesThatKeptAnotherOneIsAsked() async throws {
        let wire = Wire(), e = try fresh(wire)
        defer { e.stop() }
        wire.held = [try mine(0, #"{"about":"Old"}"#)]
        wire.newer = ""
        wire.between = try mine(0, #"{"about":"Theirs"}"#, at: Int.now + 100)
        _ = e.enqueue(Draft(.main, kind: 0, content: #"{"about":"Mine"}"#, tags: []), over: #"{"about":"Old"}"#)
        e.setOnline(true)
        let asked = try await pushing(e, 10) { e.outboxItems().first?.error == SyncEngine.changed }
        XCTAssertTrue(asked, "\(e.outboxItems().map(\.error))")
    }

    /// My pins, encrypted to myself: added on two devices, asked; one after the other here, both go.
    func testMyPinsOfTwoDevices() async throws {
        let wire = Wire(), e = try fresh(wire), signer = try LocalSigner(secret: secret)
        defer { e.stop() }
        wire.held = [try mine(30078, try await signer.nip44Encrypt(peer: me, plaintext: Pins.serialize(["garden"])), [["d", Pins.d]])]
        e.setOnline(false) // both wait: else the first may be on its way before the second is there
        func pin(_ was: [String], _ now: [String]) { _ = e.enqueueEncryptedToMe(Draft(.main, kind: 30078, content: Pins.serialize(now), tags: [["d", Pins.d]]), over: Pins.serialize(was)) }
        pin(["garden"], ["garden", "bikes"])
        pin(["garden", "bikes"], ["garden", "bikes", "library"])
        XCTAssertEqual(e.outboxItems().count, 1, "the newer one replaces the one that waits")
        e.setOnline(true)
        let went = try await pushing(e, 10) { e.outboxItems().isEmpty }
        XCTAssertTrue(went, "\(e.outboxItems().map(\.error))")
        let plain = try await signer.nip44Decrypt(peer: me, payload: try XCTUnwrap(wire.got.first).content)
        XCTAssertEqual(Pins.parse(plain), ["garden", "bikes", "library"])
        pin(["garden"], ["garden", "kitchen"])
        let asked = try await pushing(e, 10) { e.outboxItems().first?.error == SyncEngine.changed }
        XCTAssertTrue(asked)
        let said = await e.conflict(try XCTUnwrap(e.outboxItems().first)), c = try XCTUnwrap(said)
        XCTAssertEqual(c.theirs["c"] as? [String], ["garden", "bikes", "library"])
    }

    /// A second tap while the first one is on its way: both go, and nobody is asked about my own.
    func testASecondPinWhileTheFirstIsOnItsWay() async throws {
        let wire = Wire(), e = try fresh(wire), signer = try LocalSigner(secret: secret)
        defer { e.stop() }
        wire.held = [try mine(30078, try await signer.nip44Encrypt(peer: me, plaintext: Pins.serialize(["garden"])), [["d", Pins.d]])]
        wire.slow = 1
        func pin(_ was: [String], _ now: [String]) { _ = e.enqueueEncryptedToMe(Draft(.main, kind: 30078, content: Pins.serialize(now), tags: [["d", Pins.d]]), over: Pins.serialize(was)) }
        e.setOnline(true)
        pin(["garden"], ["garden", "bikes"])
        for _ in 0..<500 where wire.got.isEmpty { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(wire.got.count, 1, "the relay has it, its answer is on the way")
        pin(["garden", "bikes"], ["garden", "bikes", "library"])
        XCTAssertEqual(e.outboxItems().count, 2, "the one on its way is let go")
        let went = try await pushing(e, 15) { e.outboxItems().isEmpty }
        XCTAssertTrue(went, "\(e.outboxItems().map(\.error))")
        XCTAssertEqual(wire.got.count, 2)
        let plain = try await signer.nip44Decrypt(peer: me, payload: try XCTUnwrap(wire.got.last).content)
        XCTAssertEqual(Pins.parse(plain), ["garden", "bikes", "library"])
    }

    /// Refused, then changed again in the same field: one change, from what was there before; nobody is asked.
    func testAChangeOnTopOfARefusedOne() async throws {
        let wire = Wire(), e = try fresh(wire)
        defer { e.stop() }
        wire.held = [try mine(0, #"{"name":"Sam","about":"Bees"}"#)]
        wire.refuses = "Samwise"
        e.setOnline(true)
        func save(_ was: String, _ now: String) { _ = e.enqueue(Draft(.main, kind: 0, content: now, tags: []), over: was) }
        save(#"{"name":"Sam","about":"Bees"}"#, #"{"name":"Samwise","about":"Honey"}"#)
        let no = try await pushing(e, 10) { e.outboxItems().first?.status == .failed }
        XCTAssertTrue(no)
        save(#"{"name":"Samwise","about":"Honey"}"#, #"{"name":"Samira","about":"Honey"}"#)
        XCTAssertEqual(e.outboxItems().count, 1)
        let went = try await pushing(e, 10) { e.outboxItems().isEmpty }
        XCTAssertTrue(went, "\(e.outboxItems().map(\.error))")
        let o = Rebase.object(wire.got.last?.content ?? "")
        XCTAssertEqual(o["name"] as? String, "Samira")
        XCTAssertEqual(o["about"] as? String, "Honey")
    }

    /// Two changes wait: the second does not undo the first, and nobody is asked about my own.
    func testTwoWaitingChangesBothStand() async throws {
        let wire = Wire(), e = try fresh(wire)
        defer { e.stop() }
        wire.held = [try mine(0, #"{"name":"Sam","about":"Bees","lud16":"sam@pay.example.org"}"#)]
        _ = e.add(wire.held)
        func save(_ name: String, _ about: String) {
            let d = Derive(events: e.snapshot(), me: me)
            _ = e.enqueue(Actions.saveProfile(current: d.myProfileJSON, name: name, about: about), over: JSON.encode(d.myProfileJSON))
        }
        save("Samira", "Bees")
        save("Samira", "Honey, too")
        XCTAssertEqual(e.outboxItems().count, 2)
        e.setOnline(true)
        let went = try await pushing(e, 10) { e.outboxItems().isEmpty }
        XCTAssertTrue(went, "\(e.outboxItems().map(\.error))")
        XCTAssertEqual(wire.got.count, 2)
        let o = Rebase.object(wire.got.last?.content ?? "")
        XCTAssertEqual(o["name"] as? String, "Samira")
        XCTAssertEqual(o["about"] as? String, "Honey, too")
        XCTAssertEqual(o["lud16"] as? String, "sam@pay.example.org")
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
        _ = e.enqueue(Actions.saveProfile(current: ["name": "Sam"], name: "Samira", about: ""), over: #"{"name":"Sam"}"#)
        _ = e.enqueue(Actions.saveExtras(tags: ["honey"], share: .city, place: nil), over: "{}")
        _ = e.enqueue(Actions.pinForEveryone("a", previous: ["pinned": ["b"]]), over: #"{"pinned":["b"]}"#, by: [me])
        _ = e.enqueueEncryptedToMe(Draft(.main, kind: 30078, content: Pins.serialize(["a", "b"]), tags: [["d", Pins.d]]), over: Pins.serialize(["a"]))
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

    /// vectors/save.json (the web's, as it is) and rebase.json (dates).
    func testSharedCases() throws {
        func text(_ x: Any?) -> String? { (x as? [String: Any]).map { JSON.encode($0) } }
        let v = try vector("rebase"), cases = try vector("save").list("save") + v.list("merge"), dates = v.list("date")
        XCTAssertEqual([cases.count, dates.count], [38, 7])
        for c in cases {
            let got = Rebase.content(base: text(c["base"]), new: text(c["new"]) ?? "", current: text(c["current"]), fills: c["fills"] as? [String] ?? [], anyway: c["anyway"] as? Bool ?? false)
            XCTAssertEqual(got.map { Rebase.object($0) as NSDictionary }, (c["expected"] as? [String: Any]).map { $0 as NSDictionary }, c.str("name") ?? "")
        }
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
        let out = Rebase.object(try XCTUnwrap(Rebase.content(base: JSON.encode(d.webContent(g)), new: draft.content, current: there, fills: ["on", "visibility", "slug"])))
        XCTAssertEqual(out["visibility"] as? String, "public")
        XCTAssertEqual(out["slug"] as? String, "our-garden")
        XCTAssertEqual(out["on"] as? Bool, true)
        XCTAssertEqual(out["accepts"] as? [String], ["event"])
        XCTAssertTrue(d.webAuthors(g).contains(key))
    }
}
