import XCTest
@testable import BelfryCore

/// Whom a group's key is made for and given to: the member list the relay gives when it is asked, also when
/// two lists carry the same second.
final class GroupListTests: XCTestCase {
    private func sk(_ n: String) -> Data { Crypto.sha256(Data("group-list-\(n)".utf8)) }
    private func pk(_ n: String) -> String { Enc.pub(sk(n)) }
    private let g = "pod-garden-1a2b"

    /// Both relays: ask for the sign-in; the groups relay answers a question about members with LIST.
    private final class Wire: @unchecked Sendable {
        private let lock = NSLock(), line = DispatchQueue(label: "group-list-wire")
        private var _list = [NostrEvent](), _silent = false, _asked = 0, _sub = "", _relay: Relay?, _onAsk: ((Int) -> Void)?
        var list: [NostrEvent] { get { lock.withLock { _list } } set { lock.withLock { _list = newValue } } }
        var silent: Bool { get { lock.withLock { _silent } } set { lock.withLock { _silent = newValue } } }
        var asked: Int { lock.withLock { _asked } }
        /// The question came, its answer is made up; it goes out after this.
        var onAsk: ((Int) -> Void)? { get { lock.withLock { _onAsk } } set { lock.withLock { _onAsk = newValue } } }
        private func event(_ sub: String, _ e: NostrEvent) -> String { "[\"EVENT\",\"\(sub)\",\(e.json)]" }
        /// The relay says EV by itself; it is there when this returns.
        func say(_ e: NostrEvent) { let (r, s) = lock.withLock { (_relay, _sub) }; line.sync { r?.receiveForTest(event(s, e)) } }

        func relay(groups: Bool) -> Relay {
            let r = Relay(url: groups ? "wss://groups.example.org" : "wss://relay.example.org")
            if groups { lock.withLock { _relay = r } }
            r.testSink = { [weak self, weak r] text in
                guard let self, let a = JSON.parse(text) as? [Any], let what = a.first as? String else { return }
                var out = [String]()
                switch what {
                case "AUTH", "EVENT":
                    guard let id = (a.last as? [String: Any])?["id"] as? String else { return }
                    out = ["[\"OK\",\"\(id)\",true,\"\"]"]
                case "REQ":
                    guard let sub = a[1] as? String, let f = a.last as? [String: Any] else { return }
                    if groups, sub.hasPrefix("live-groups") { self.lock.withLock { self._sub = sub } }
                    if groups, sub.hasPrefix("q"), (f["kinds"] as? [Int] ?? []).contains(39002), let ids = f["#d"] as? [String] {
                        let n = self.lock.withLock { () -> Int in self._asked += 1; return self._asked }
                        if self.silent { // no answer: it closes the question
                            self.line.async { r?.receiveForTest("[\"CLOSED\",\"\(sub)\",\"error: not now\"]") }
                            return
                        }
                        let until = f["until"] as? Int ?? Int.max
                        out = self.list.filter { ids.contains($0.tag("d") ?? "") && $0.createdAt <= until }.map { self.event(sub, $0) }
                        self.onAsk?(n)
                    }
                    out.append("[\"EOSE\",\"\(sub)\"]")
                default: break
                }
                self.line.async { for o in out { r?.receiveForTest(o) } }
            }
            line.asyncAfter(deadline: .now() + 0.05) { r.receiveForTest(#"["AUTH","c1"]"#) }
            return r
        }
    }

    private func members(_ at: Int, _ people: [String], _ more: [Tag] = []) throws -> NostrEvent {
        try Enc.signWith(sk("relay"), kind: 39002, createdAt: at, tags: [["d", g]] + people.map { ["p", pk($0)] } + more, content: "")
    }
    /// Two lists of the second AT, the first with the lower id or with the higher one.
    private func two(_ at: Int, _ a: [String], _ b: [String], firstLower: Bool) throws -> (NostrEvent, NostrEvent) {
        let first = try members(at, a)
        for n in 0..<200 {
            let second = try members(at, b, [["n", String(n)]])
            if (first.id < second.id) == firstLower { return (first, second) }
        }
        throw BelfryError.invalid("no such pair")
    }

    /// Sam's phone in a private group; Sam, Ana and Lina have one device each; signed in at both relays.
    /// DB: the store of an earlier run.
    private func sam(_ wire: Wire, _ db: Database? = nil) async throws -> (SyncEngine, EncEngine) {
        var cfg = BelfryConfig.defaults(domain: "example.org")
        cfg.belfryKey = pk("belfry")
        cfg.groupsKeyHex = pk("groups")
        cfg.encryptedFormat = 3
        let e = SyncEngine(config: cfg, db: try db ?? Database.memory(), signer: try LocalSigner(secret: sk("sam")), localOnly: false,
                           attachmentsDir: FileManager.default.temporaryDirectory)
        e.setGroupsRelayKey(pk("relay"))
        e.setOnline(false)
        _ = e.add(try ["sam", "ana", "lina"].map { try Enc.signWith(sk("belfry"), kind: Enc.list, createdAt: 900, tags: [["p", pk($0)], ["n", "1"], ["device", pk($0 + "-phone")]], content: "") })
        let meta = try Enc.signWith(sk("relay"), kind: 39000, createdAt: 1000, tags: [["d", g], ["name", "Garden"], ["private"], ["closed"]], content: "")
        _ = e.add([meta])
        let enc = EncEngine(engine: e, deviceSecret: sk("sam-phone"))
        enc.assumeRead = true
        enc.formatRead(3, at: Date())
        enc.setWorld(from: Derive(events: e.snapshot(), context: WorldContext(me: e.me, groupsKey: pk("groups"))), data: e.dataVersion, answered: [])
        e.makeRelay = { t in wire.relay(groups: t == .groups) }
        e.setOnline(true)
        await e.connect(.groups)
        await e.connect(.main)
        for _ in 0..<200 where e.connection(.groups) == nil || e.connection(.main) == nil { try await Task.sleep(nanoseconds: 10_000_000) }
        // the end of the live subscription: what comes now is news
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(enc.listedHere(), .yes, "the control")
        return (e, enc)
    }
    private var words: EventTemplate { EventTemplate(kind: 9, content: "seeds", tags: [["h", g]], createdAt: .now) }
    private func typing(_ e: SyncEngine) -> NostrEvent { NostrEvent(pubkey: e.me, createdAt: .now, kind: Typing.kind, tags: [["h", g]], content: "") }
    /// Who of the three can open the key's envelopes.
    private func given(_ before: [EventTemplate]) throws -> [String] {
        let signed = try before.map { try Enc.signWith(sk("sam"), kind: $0.kind, createdAt: $0.createdAt, tags: $0.tags, content: $0.content) }
        return ["ana", "lina", "sam"].filter { who in signed.contains { ((try? Enc.openGroupEnvelope(device: sk(who + "-phone"), $0, group: g)) ?? nil) != nil } }
    }
    private func waits(_ enc: EncEngine, _ why: String) async {
        do { _ = try await enc.wrapForGroup(words); XCTFail("it went: \(why)") } catch {}
    }

    /// No key yet: none is made before the relay's answer, then for exactly its list.
    func testAKeyIsMadeForTheListTheRelayGives() async throws {
        for lower in [true, false] {
            for shorter in [true, false] {
                let why = "\(lower) \(shorter)", wire = Wire(), (e, enc) = try await sam(wire)
                defer { e.stop() }
                let (all, less) = try two(2000, ["sam", "ana", "lina"], ["sam", "ana"], firstLower: lower)
                for x in shorter ? [all, less] : [less, all] { wire.say(x) }
                e.flushIncoming()
                XCTAssertFalse(e.membersSettled(g), why)
                wire.silent = true
                await waits(enc, why)
                XCTAssertEqual(enc.keyCount, 0, why)
                wire.silent = false
                wire.list = [shorter ? less : all]
                let made = try await enc.wrapForGroup(words)
                XCTAssertEqual(try given(try XCTUnwrap(made).before), shorter ? ["ana", "sam"] : ["ana", "lina", "sam"], why)
                XCTAssertTrue(e.membersSettled(g), why)
                XCTAssertEqual(e.newestMembers(g, by: pk("relay"))?.id, wire.list[0].id, why)
            }
        }
    }

    /// The other list comes while the question is under way: its answer settles nothing, the relay is asked again.
    func testAListThatComesMeanwhileIsAskedAbout() async throws {
        for at in [2000, 2001] {
            let wire = Wire(), (e, enc) = try await sam(wire)
            defer { e.stop() }
            let old = try members(2000, ["sam", "ana", "lina"]), new = try members(at, ["sam", "ana"], [["n", "1"]])
            wire.list = [old]
            wire.onAsk = { [weak wire] n in
                guard n == 1, let wire else { return }
                wire.list = [new]
                DispatchQueue.global().async { wire.say(new) }
                Thread.sleep(forTimeInterval: 0.2)
            }
            let made = try await enc.wrapForGroup(words)
            XCTAssertEqual(try given(try XCTUnwrap(made).before), ["ana", "sam"], "\(at)")
            XCTAssertGreaterThan(wire.asked, 1, "\(at)")
            XCTAssertEqual(enc.keyCount, 1, "\(at)")
        }
    }

    /// The relay gives an older list than one held by its own key: the newest counts, asked once.
    func testAnOlderListGivenChangesNothing() async throws {
        let wire = Wire(), (e, enc) = try await sam(wire)
        defer { e.stop() }
        wire.say(try members(3000, ["sam", "ana"]))
        e.flushIncoming()
        wire.list = [try members(2000, ["sam", "ana", "lina"])]
        let made = try await enc.wrapForGroup(words)
        XCTAssertEqual(try given(try XCTUnwrap(made).before), ["ana", "sam"])
        XCTAssertEqual(wire.asked, 1)
        let groups = await enc.groupsToGive()
        XCTAssertEqual(groups, [g])
        // one that no longer names me
        wire.say(try members(4000, ["ana"]))
        e.flushIncoming()
        let none = await enc.groupsToGive()
        XCTAssertEqual(none, [])
        await waits(enc, "taken out")
        // by another key: nothing
        _ = e.add([try Enc.signWith(sk("someone"), kind: 39002, createdAt: 5000, tags: [["d", g], ["p", pk("sam")]], content: "")])
        let still = await enc.groupsToGive()
        XCTAssertEqual(still, [])
    }

    /// A key is there. One left in the second another came: nothing goes on the old key before the answer, then
    /// a new key for the list it gives.
    func testNothingGoesOnTheOldKeyMeanwhile() async throws {
        for lower in [true, false] {
            for leftLast in [true, false] {
                let why = "\(lower) \(leftLast)", wire = Wire(), (e, enc) = try await sam(wire)
                defer { e.stop() }
                let before = try members(2000, ["sam", "ana"])
                wire.say(before)
                wire.list = [before]
                let first = try await enc.wrapForGroup(words), K = try XCTUnwrap(try XCTUnwrap(first).event.tags.first { $0[0] == "d" }?[1])
                XCTAssertEqual(try given(try XCTUnwrap(first).before), ["ana", "sam"], why)
                enc.groupBeforeOut(K)
                XCTAssertNotNil(enc.typingForGroup(g, rumor: typing(e)), "the control: typing goes (\(why))")
                let (left, came) = try two(3000, ["sam"], ["sam", "ana", "lina"], firstLower: lower)
                for x in leftLast ? [came, left] : [left, came] { wire.say(x) }
                e.flushIncoming()
                XCTAssertNil(enc.typingForGroup(g, rumor: typing(e)), why)
                wire.silent = true
                await waits(enc, why)
                XCTAssertEqual(enc.keyCount, 1, why)
                wire.silent = false
                wire.list = [left]
                let next = try await enc.wrapForGroup(words)
                XCTAssertNotEqual(next?.event.tags.first { $0[0] == "d" }?[1], K, why)
                XCTAssertEqual(try given(try XCTUnwrap(next).before), ["sam"], why)
            }
        }
    }

    /// The app is started again while two lists stand open: they still do.
    func testARestartSettlesNothing() async throws {
        for lower in [true, false] {
            for leftLast in [true, false] {
                let why = "\(lower) \(leftLast)", wire = Wire(), (e, enc) = try await sam(wire)
                let before = try members(2000, ["sam", "ana"])
                wire.say(before)
                wire.list = [before]
                let first = try await enc.wrapForGroup(words), K = try XCTUnwrap(try XCTUnwrap(first).event.tags.first { $0[0] == "d" }?[1])
                enc.groupBeforeOut(K)
                let (left, came) = try two(3000, ["sam"], ["sam", "ana", "lina"], firstLower: lower)
                for x in leftLast ? [came, left] : [left, came] { wire.say(x) }
                e.flushIncoming()
                XCTAssertFalse(e.membersSettled(g), why)
                e.stop()
                XCTAssertEqual(Set(e.db.allEvents().filter { $0.createdAt == 3000 }.map(\.id)), [left.id, came.id], why)

                let (n, again) = try await sam(wire, e.db)
                defer { n.stop() }
                XCTAssertEqual(n.snapshot().filter { $0.createdAt == 3000 }.count, 1, "one of them is shown (\(why))")
                XCTAssertFalse(n.membersSettled(g), why)
                XCTAssertNil(again.typingForGroup(g, rumor: typing(n)), why)
                // the relay gives an older one only: that says nothing of the two
                await waits(again, why)
                XCTAssertEqual(again.keyCount, 1, why)
                let none = await again.groupsToGive()
                XCTAssertNil(none, why)
                wire.list = [left]
                let next = try await again.wrapForGroup(words)
                XCTAssertEqual(try given(try XCTUnwrap(next).before), ["sam"], why)
                XCTAssertEqual(n.db.allEvents().filter { $0.createdAt == 3000 }.map(\.id), [left.id], "the other one stays on the disk (\(why))")
                // settled is settled at the next start too, and a newer one ends a tie as well
                let third = SyncEngine(config: n.config, db: n.db, signer: n.signer, localOnly: false, attachmentsDir: FileManager.default.temporaryDirectory)
                defer { third.stop() }
                third.setOnline(false)
                XCTAssertTrue(third.membersSettled(g), why)
                _ = third.add([came])
                XCTAssertFalse(third.membersSettled(g), why)
                let later = try members(4000, ["sam"])
                _ = third.add([later])
                XCTAssertTrue(third.membersSettled(g), why)
                XCTAssertEqual(third.db.allEvents().filter { $0.kind == 39002 && $0.createdAt >= 3000 }.count, 2, why)
            }
        }
    }

    /// What a new device is given: by the list the relay gives, never by one of two.
    func testKeysAreGivenOnByTheListTheRelayGives() async throws {
        for lower in [true, false] {
            for inIt in [true, false] {
                let why = "\(lower) \(inIt)", wire = Wire(), (e, enc) = try await sam(wire)
                defer { e.stop() }
                let before = try members(2000, ["sam", "ana"])
                wire.list = [before]
                _ = try await enc.wrapForGroup(words)
                XCTAssertEqual(enc.keyCount, 1, why)
                let (with, without) = try two(3000, ["sam", "ana", "lina"], ["ana"], firstLower: lower)
                for x in inIt ? [with, without] : [without, with] { wire.say(x) }
                wire.silent = true
                let none = await enc.groupsToGive()
                XCTAssertNil(none, why)
                wire.silent = false
                wire.list = [inIt ? with : without]
                let groups = await enc.groupsToGive()
                XCTAssertEqual(groups, inIt ? [g] : [], why)
            }
        }
    }

    /// Of two answers the one to the later question stands until the relay was asked once more.
    func testOfTwoAnswersTheLaterQuestion() throws {
        for lower in [true, false] {
            let (a, b) = try two(2000, ["sam"], ["sam", "ana"], firstLower: lower)
            var t = GroupTies(a, GroupTies.Came(at: 10, asked: 8))
            t.hear(b, GroupTies.Came(at: 20, asked: 5))
            XCTAssertEqual(t.id, a.id, "an older question's answer, received later")
            XCTAssertFalse(t.settled)
            t.hear(b, GroupTies.Came(at: 30, asked: 25))
            XCTAssertEqual(t.id, b.id)
            XCTAssertTrue(t.settled)
        }
    }
}
