import Foundation
import XCTest
@testable import BelfryCore

/// SPEC 19.107: only the relay's own end of stored events is an answer; time running out is not.
final class SlowRelayTests: XCTestCase {
    /// A relay without a socket: signs in, answers from EVENTS newest first, at most CAP per filter, after DELAY.
    private final class FakeRelay: @unchecked Sendable {
        let lock = NSLock()
        let events: [NostrEvent]
        var delay: TimeInterval = 0
        var challengeDelay: TimeInterval = 0
        var cap = 300
        /// Groups this reader is not in: nothing of them is given.
        var closed = Set<String>()
        /// Paged questions ("until" in them) after which the connection breaks (nil: never).
        var breakAtPage: Int?
        private var pages = 0
        var pagesSoFar: Int { pages }
        /// The "until" of every question that had one and no older than an hour's `since`.
        private(set) var untils = [Int]()
        /// The "#h" of every question that had one.
        private(set) var groupsAsked = [[String]]()
        init(_ events: [NostrEvent]) { self.events = events.sorted { $0.createdAt > $1.createdAt } }

        func relay() -> Relay {
            let r = Relay(url: "wss://relay.example.org")
            r.testSink = { [weak self, weak r] text in
                guard let self, let r, let a = JSON.parse(text) as? [Any], let what = a.first as? String else { return }
                switch what {
                case "AUTH", "EVENT":
                    guard let id = (a.last as? [String: Any])?["id"] as? String else { return }
                    self.later(0) { r.receiveForTest("[\"OK\",\"\(id)\",true,\"\"]") }
                case "REQ":
                    guard let sub = a[1] as? String else { return }
                    let fs = a.dropFirst(2).compactMap { $0 as? [String: Any] }
                    self.lock.withLock { self.groupsAsked += fs.compactMap { $0["#h"] as? [String] } }
                    if fs.contains(where: { $0["until"] != nil }) {
                        let breaks = self.lock.withLock { () -> Bool in self.pages += 1; for f in fs { if let u = f["until"] as? Int, (f["since"] as? Int ?? 0) == 0 { self.untils.append(u) } }; return self.breakAtPage.map { self.pages >= $0 } ?? false }
                        if breaks { self.later(0) { r.dropForTest() }; return }
                    }
                    self.later(self.delay) {
                        for f in fs { for e in self.found(f) { r.receiveForTest("[\"EVENT\",\"\(sub)\",\(e.json)]") } }
                        r.receiveForTest("[\"EOSE\",\"\(sub)\"]")
                    }
                default: break
                }
            }
            later(challengeDelay + 0.05) { r.receiveForTest(#"["AUTH","c1"]"#) }
            return r
        }
        private func later(_ s: TimeInterval, _ f: @escaping () -> Void) { DispatchQueue.global().asyncAfter(deadline: .now() + s, execute: f) }
        private func found(_ f: [String: Any]) -> [NostrEvent] {
            let kinds = f["kinds"] as? [Int], authors = f["authors"] as? [String]
            let since = f["since"] as? Int ?? 0, until = f["until"] as? Int ?? Int.max
            let tags = f.filter { $0.key.hasPrefix("#") }.compactMapValues { $0 as? [String] }
            let shut = lock.withLock { closed }
            let open = events.filter { e in e.tag("h").map { !shut.contains($0) } ?? true }
            let all = open.filter { e in
                (kinds?.contains(e.kind) ?? true) && (authors?.contains(e.pubkey) ?? true) && e.createdAt >= since && e.createdAt <= until
                    && tags.allSatisfy { t in t.value.contains { e.hasTag(String(t.key.dropFirst()), $0) } }
            }
            return Array(all.prefix(min(cap, f["limit"] as? Int ?? cap)))
        }
    }

    private let now = Int(Date().timeIntervalSince1970)
    private func engine(_ fake: @escaping (Target) -> FakeRelay, db: Database, _ me: LocalSigner) -> SyncEngine {
        var cfg = BelfryConfig.defaults(domain: "example.org")
        cfg.belfryKey = Enc.pub(Crypto.sha256(Data("belfry".utf8))) // else the lists are not even asked for
        let e = SyncEngine(config: cfg, db: db, signer: me, localOnly: false,
                           attachmentsDir: URL(fileURLWithPath: NSTemporaryDirectory()))
        e.makeRelay = { fake($0).relay() }
        return e
    }
    private func until(_ seconds: TimeInterval, _ ok: () -> Bool) async throws -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end { if ok() { return true }; try await Task.sleep(nanoseconds: 20_000_000) }
        return ok()
    }
    private func messages(_ n: Int, by s: LocalSigner, every: Int) throws -> [NostrEvent] {
        try (0..<n).map { try s.signNow(EventTemplate(kind: 9, content: "m\($0)", tags: [["h", "general"]], createdAt: now - 60 - $0 * every)) }
    }

    /// The relay answers after 7 s: a read that waits 5 s knows nothing; one that waits longer has it all.
    func testARelayThatAnswersAfterSevenSeconds() async throws {
        let me = try LocalSigner(secret: Keys.generateSecret())
        let fake = FakeRelay(try messages(3, by: me, every: 60))
        fake.delay = 7
        let e = engine({ _ in fake }, db: try Database.memory(), me)
        defer { e.stop() }
        final class Count: @unchecked Sendable { let lock = NSLock(); var n = 0; func up() { lock.withLock { n += 1 } } }
        let answers = Count()
        e.onEOSE = { _ in answers.up() }
        await e.connect(.groups)
        await e.connect(.main)
        let signedIn = try await until(5) { e.connection(.groups) != nil && e.connection(.main) != nil }
        XCTAssertTrue(signedIn)
        let enc = EncEngine(engine: e, deviceSecret: Crypto.sha256(Data("slow".utf8)))
        async let authed = e.queryAuthed(.groups, [["kinds": [9]]], timeout: 5)
        async let paged = e.queryPaged(.groups, [["kinds": [9]]], timeout: 5)
        async let listed = enc.stillListed(String(repeating: "a", count: 64))
        async let patient = e.queryAuthed(.groups, [["kinds": [9]]], timeout: 20)
        let a = await authed, p = await paged, l = await listed
        XCTAssertNil(a, "time ran out, taken for an answer")
        XCTAssertNil(p, "time ran out, taken for a whole read")
        XCTAssertNil(l, "time ran out, taken for a device that is gone")
        XCTAssertEqual(answers.lock.withLock { answers.n }, 0, "the live subscription counted as answered")
        XCTAssertNil(e.db.get(SyncEngine.caughtUpKey(.groups), as: Int.self), "the mark moved without an answer")
        let whole = await patient
        XCTAssertEqual(whole?.count, 3)
    }

    /// The connection breaks in the middle of the catch-up: the mark stays, and the next connection
    /// brings what lay before the newest messages. The relay gives five events per answer.
    func testAnAnswerCutOffLeavesNoHole() async throws {
        let me = try LocalSigner(secret: Keys.generateSecret()), db = try Database.memory()
        let all = try messages(24, by: me, every: 3 * 3600)
        let old = now - 5 * 86400
        db.set(SyncEngine.caughtUpKey(.groups), old)
        let cut = FakeRelay(all), whole = FakeRelay(all)
        cut.cap = 5; whole.cap = 5
        cut.breakAtPage = 2
        final class Turn: @unchecked Sendable { let lock = NSLock(); var n = 0; func next() -> Int { lock.withLock { n += 1; return n } } }
        let turn = Turn()
        let e = engine({ _ in turn.next() == 1 ? cut : whole }, db: db, me)
        defer { e.stop() }
        await e.connect(.groups)
        func held() -> Int { e.snapshot().filter { $0.kind == 9 && $0.content.hasPrefix("m") }.count }
        let broke = try await until(8) { turn.lock.withLock { turn.n } >= 2 }
        XCTAssertTrue(broke, "it never connected again")
        let got = try await until(15) { held() == all.count }
        XCTAssertTrue(got, "a hole: \(held()) of \(all.count)")
        let moved = try await until(5) { (db.get(SyncEngine.caughtUpKey(.groups), as: Int.self) ?? 0) > old }
        XCTAssertTrue(moved)
        XCTAssertLessThanOrEqual(db.get(SyncEngine.caughtUpKey(.groups), as: Int.self) ?? 0, now, "past what is held")
    }

    /// The first read from the beginning goes on where it broke off: the newest first, and no page twice.
    func testALongFirstReadGoesOnWhereItBrokeOff() async throws {
        let me = try LocalSigner(secret: Keys.generateSecret()), db = try Database.memory()
        let all = try messages(40, by: me, every: 86400)
        let cut = FakeRelay(all), whole = FakeRelay(all)
        cut.cap = 5; whole.cap = 5
        cut.breakAtPage = 5
        final class Turn: @unchecked Sendable { let lock = NSLock(); var n = 0; func next() -> Int { lock.withLock { n += 1; return n } } }
        let turn = Turn()
        let e = engine({ _ in turn.next() == 1 ? cut : whole }, db: db, me)
        defer { e.stop() }
        await e.connect(.groups)
        let got = try await until(20) { db.get(SyncEngine.caughtUpKey(.groups), as: Int.self) != nil }
        XCTAssertTrue(got, "never finished")
        XCTAssertEqual(e.snapshot().filter { $0.kind == 9 && $0.content.hasPrefix("m") }.count, all.count)
        // below where the first connection came to, never above it again (but for what is new since)
        let first = whole.lock.withLock { whole.untils }.first ?? Int.max
        XCTAssertLessThan(first, all[10].createdAt, "it started over")
    }

    /// Taken out of a group and put back later: what was written meanwhile lies before every mark, and is
    /// read each time, in a closed channel and in a private group.
    func testSomebodyWhoComesBackReadsWhatWasWrittenMeanwhile() async throws {
        let me = try LocalSigner(secret: Keys.generateSecret()), relayKey = try LocalSigner(secret: Keys.generateSecret()), db = try Database.memory()
        let meanwhile = try (1...6).map { try me.signNow(EventTemplate(kind: 9, content: "meanwhile\($0)", tags: [["h", "g"]], createdAt: now - $0 * 86400)) }
        let secret = try (1...6).map { try me.signNow(EventTemplate(kind: Enc.msg, content: "x\($0)", tags: [["h", "g"]], createdAt: now - $0 * 86400)) }
        let fake = FakeRelay(try messages(3, by: me, every: 60) + meanwhile + secret)
        fake.closed = ["g"]
        db.set("caught-up-private", ["g": now - 1000])
        let e = engine({ _ in fake }, db: db, me)
        defer { e.stop() }
        e.encFilters = { t in t == .groups ? [["kinds": [Enc.key, Enc.msg], "#h": ["g"]]] : [] }
        await e.connect(.groups)
        let marked = try await until(8) { db.get(SyncEngine.caughtUpKey(.groups), as: Int.self) != nil }
        XCTAssertTrue(marked)
        try await Task.sleep(nanoseconds: 500_000_000)
        func held() -> Int { e.snapshot().filter { $0.tag("h") == "g" && $0.kind != 9000 }.count }
        XCTAssertEqual(held(), 0)
        fake.lock.withLock { fake.closed = [] }
        e.add([try relayKey.signNow(EventTemplate(kind: 9000, content: "", tags: [["h", "g"], ["p", me.pubkey]], createdAt: now))])
        let got = try await until(10) { held() == 12 }
        XCTAssertTrue(got, "\(held()) of 12")
    }

    /// A read forgotten while it runs saves no position: the next one would go on from there and skip
    /// what it was to read again (belfry-encryption's find).
    func testAForgottenReadSavesNoPosition() async throws {
        let me = try LocalSigner(secret: Keys.generateSecret()), db = try Database.memory()
        let fake = FakeRelay(try messages(20, by: me, every: 600))
        fake.cap = 5
        let e = engine({ _ in fake }, db: db, me)
        defer { e.stop() }
        await e.connect(.main)
        let signedIn = try await until(5) { e.connection(.main) != nil }
        XCTAssertTrue(signedIn)
        let filter: (Int) -> [[String: Any]] = { [["kinds": [9], "since": $0]] }
        // breaks off after two pages: its position is kept
        fake.lock.withLock { fake.breakAtPage = fake.pagesSoFar + 2 }
        let broke = await e.readStream(.main, "t1", since: 0, filters: filter)
        XCTAssertFalse(broke)
        XCTAssertNotNil(db.get("catch-up-rest-t1", as: [String: JSONAny].self))
        // the same, forgotten meanwhile: nothing is kept
        fake.lock.withLock { fake.breakAtPage = nil }
        let back = try await until(10) { e.connection(.main) != nil }
        XCTAssertTrue(back)
        fake.lock.withLock { fake.breakAtPage = fake.pagesSoFar + 2 }
        let forgotten = await e.readStream(.main, "t2", since: 0, still: { false }, filters: filter)
        XCTAssertFalse(forgotten)
        XCTAssertNil(db.get("catch-up-rest-t2", as: [String: JSONAny].self), "the next read would go on from there")
    }
    private struct JSONAny: Decodable { init(from decoder: Decoder) throws {} }

    /// The disk is full while the history comes: it is shown from memory, but no mark moves past what is
    /// not written; with room again everything is written, though the relay's copies are known already.
    func testAFullDiskMovesNoMark() async throws {
        let was = SyncEngine.catchUpAgain
        SyncEngine.catchUpAgain = 1
        defer { SyncEngine.catchUpAgain = was }
        let me = try LocalSigner(secret: Keys.generateSecret()), db = try Database.memory()
        let long = String(repeating: "x", count: 2000)
        let all = try (0..<400).map { try me.signNow(EventTemplate(kind: 9, content: "m\($0) " + long, tags: [["h", "general"]], createdAt: now - 60 - $0 * 600)) }
        let fake = FakeRelay(all)
        let e = engine({ _ in fake }, db: db, me)
        defer { e.stop() }
        func stored() -> Int { db.allEvents().filter { $0.kind == 9 && $0.content.hasPrefix("m") }.count }
        db.full(true)
        await e.connect(.groups)
        let shown = try await until(10) { e.snapshot().filter { $0.kind == 9 && $0.content.hasPrefix("m") }.count == all.count }
        XCTAssertTrue(shown)
        try await Task.sleep(nanoseconds: 1_500_000_000)
        XCTAssertLessThan(stored(), all.count, "the disk was not full: this test says nothing")
        XCTAssertNil(db.get(SyncEngine.caughtUpKey(.groups), as: Int.self), "the mark moved past what is not written")
        db.full(false)
        let marked = try await until(20) { db.get(SyncEngine.caughtUpKey(.groups), as: Int.self) != nil }
        XCTAssertTrue(marked)
        XCTAssertEqual(stored(), all.count, "gone after a restart")
    }

    /// An older build on the same store took in that I was put in a group, and knows no marks: the next
    /// build with marks still reads that group from its beginning.
    func testWhatAnOlderBuildTookInIsCaughtUp() async throws {
        let me = try LocalSigner(secret: Keys.generateSecret()), relayKey = try LocalSigner(secret: Keys.generateSecret()), db = try Database.memory()
        let old = try (1...6).map { try me.signNow(EventTemplate(kind: 9, content: "before\($0)", tags: [["h", "g"]], createdAt: now - 86400 - $0 * 60)) }
        let fake = FakeRelay(try messages(3, by: me, every: 60) + old)
        fake.cap = 2 // the live answer alone does not bring them
        db.set(SyncEngine.caughtUpKey(.groups), now - 7200)
        db.add([try relayKey.signNow(EventTemplate(kind: 9000, content: "", tags: [["h", "g"], ["p", me.pubkey]], createdAt: now - 600))])
        let e = engine({ _ in fake }, db: db, me)
        defer { e.stop() }
        await e.connect(.groups)
        func held() -> Int { e.snapshot().filter { $0.content.hasPrefix("before") }.count }
        let got = try await until(10) { held() == 6 }
        XCTAssertTrue(got, "\(held()) of 6")
    }

    /// By the member list alone: out of it, then in it again. In it all along: nothing is read again.
    func testComingBackIsSeenInTheMemberList() async throws {
        let me = try LocalSigner(secret: Keys.generateSecret()), relayKey = try LocalSigner(secret: Keys.generateSecret()), db = try Database.memory()
        let fake = FakeRelay(try messages(3, by: me, every: 60))
        let e = engine({ _ in fake }, db: db, me)
        defer { e.stop() }
        await e.connect(.groups)
        let marked = try await until(8) { db.get(SyncEngine.caughtUpKey(.groups), as: Int.self) != nil }
        XCTAssertTrue(marked)
        func list(_ with: Bool, _ at: Int) throws -> NostrEvent {
            try relayKey.signNow(EventTemplate(kind: 39002, content: "", tags: [["d", "g"]] + (with ? [["p", me.pubkey]] : []) + [["p", relayKey.pubkey]], createdAt: at))
        }
        func asked() -> Int { fake.lock.withLock { fake.groupsAsked.filter { $0 == ["g"] }.count } }
        e.add([try list(true, now - 300)])
        e.add([try list(true, now - 200)])
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(asked(), 0, "read again though nothing changed")
        e.add([try list(false, now - 100)])
        e.add([try list(true, now)])
        let read = try await until(5) { asked() > 0 }
        XCTAssertTrue(read)
    }

    /// The groups relay cuts every answer at 1000, newest first, and still ends it as if it were whole
    /// (Open Source Village: 4662 events). A new install gets everything; so does somebody who becomes a
    /// member, whose marks were made as a guest. A relay that gives less than the page asked for, too.
    func testARelayThatCutsAtAThousand() async throws {
        let me = try LocalSigner(secret: Keys.generateSecret()), db = try Database.memory()
        let all = try messages(1300, by: me, every: 600)
        let fake = FakeRelay(all)
        fake.cap = 1000
        let e = engine({ _ in fake }, db: db, me)
        defer { e.stop() }
        func held() -> Int { e.snapshot().filter { $0.kind == 9 && $0.content.hasPrefix("m") }.count }
        await e.connect(.groups)
        let got = try await until(60) { held() == all.count && db.get(SyncEngine.caughtUpKey(.groups), as: Int.self) != nil }
        XCTAssertTrue(got, "\(held()) of \(all.count)")
        // exactly the relay's limit, and a limit below the page: never taken for the end
        fake.cap = 100
        let low = await e.queryPaged(.groups, [["kinds": [9], "since": all[499].createdAt]], timeout: 10)
        XCTAssertEqual(low?.filter { $0.content.hasPrefix("m") }.count, 500)
        // a guest becomes a member: from the beginning again
        let before = fake.lock.withLock { fake.untils.count }
        e.catchUpFromStart()
        XCTAssertNil(db.get(SyncEngine.caughtUpKey(.groups), as: Int.self), "the guest's mark stayed")
        let again = try await until(60) { db.get(SyncEngine.caughtUpKey(.groups), as: Int.self) != nil }
        XCTAssertTrue(again)
        XCTAssertTrue(fake.lock.withLock { fake.untils }.dropFirst(before).contains { $0 <= all[1200].createdAt }, "not read down to the beginning")
    }

    /// More events in one second than a page holds: the paging ends, says so, and what is older still comes.
    func testASecondLargerThanAPageEnds() async throws {
        let me = try LocalSigner(secret: Keys.generateSecret())
        let full = now - 5000
        let burst = try (0..<350).map { try me.signNow(EventTemplate(kind: 9, content: "burst\($0)", tags: [["h", "general"]], createdAt: full)) }
        let newer = try (1...2).map { try me.signNow(EventTemplate(kind: 9, content: "newer\($0)", tags: [["h", "general"]], createdAt: full + $0)) }
        let older = try (1...3).map { try me.signNow(EventTemplate(kind: 9, content: "older\($0)", tags: [["h", "general"]], createdAt: full - $0)) }
        let fake = FakeRelay(burst + newer + older)
        let e = engine({ _ in fake }, db: try Database.memory(), me)
        defer { e.stop() }
        await e.connect(.main)
        let signedIn = try await until(5) { e.connection(.main) != nil }
        XCTAssertTrue(signedIn)
        let read = await e.queryPaged(.main, [["kinds": [9]]], timeout: 10, maxPages: 20)
        let got = try XCTUnwrap(read, "it did not end")
        XCTAssertEqual(got.filter { $0.content.hasPrefix("newer") }.count, 2)
        XCTAssertEqual(got.filter { $0.content.hasPrefix("older") }.count, 3, "what is older did not come")
        XCTAssertGreaterThanOrEqual(got.filter { $0.createdAt == full }.count, 298)
        XCTAssertTrue(e.arrivals.lines().contains { $0.contains("in one second, cut") })
    }

    /// A private group known only after the channels' catch-up has its own mark: read from the beginning,
    /// not from the newest one held.
    func testAPrivateGroupHasItsOwnMark() async throws {
        let me = try LocalSigner(secret: Keys.generateSecret()), db = try Database.memory()
        let all = try (0..<12).map { try me.signNow(EventTemplate(kind: Enc.msg, content: "x\($0)", tags: [["h", "g"]], createdAt: now - 60 - $0 * 86400)) }
        let fake = FakeRelay(all)
        fake.cap = 5
        let e = engine({ _ in fake }, db: db, me)
        defer { e.stop() }
        await e.connect(.groups)
        let first = try await until(8) { e.answeredAfterAuth(.groups) }
        XCTAssertTrue(first)
        try await Task.sleep(nanoseconds: 500_000_000) // the channels' own catch-up is over
        XCTAssertTrue(e.snapshot().filter { $0.kind == Enc.msg }.isEmpty)
        e.add([all[0]]) // a live one comes first
        e.encFilters = { t in t == .groups ? [["kinds": [Enc.key, Enc.msg], "#h": ["g"], "since": all[0].createdAt - 3600]] : [] }
        e.refreshFilters(.groups)
        let got = try await until(10) { e.snapshot().filter { $0.kind == Enc.msg }.count == all.count }
        XCTAssertTrue(got, "a hole: \(e.snapshot().filter { $0.kind == Enc.msg }.count) of \(all.count)")
        let marked = try await until(3) { db.get("caught-up-private", as: [String: Int].self)?["g"] != nil }
        XCTAssertTrue(marked)
    }

    /// The challenge comes late, on a new install too: the public answer before it is shown but never counts.
    func testALateChallengeIsNotAnOpenRelay() async throws {
        let me = try LocalSigner(secret: Keys.generateSecret()), db = try Database.memory()
        let fake = FakeRelay(try messages(1, by: me, every: 60))
        fake.challengeDelay = 6
        let e = engine({ _ in fake }, db: db, me)
        defer { e.stop() }
        final class Seen: @unchecked Sendable { let lock = NSLock(); var list = [Bool]() }
        let seen = Seen()
        e.onEOSE = { [weak e] t in let signedIn = e?.connection(t) != nil; seen.lock.withLock { seen.list.append(signedIn) } }
        await e.connect(.groups)
        let shown = try await until(3) { !e.snapshot().isEmpty }
        XCTAssertTrue(shown, "what is public is not shown")
        XCTAssertNil(db.get(SyncEngine.caughtUpKey(.groups), as: Int.self), "a mark moved without the sign-in")
        let answered = try await until(15) { seen.lock.withLock { !seen.list.isEmpty } }
        XCTAssertTrue(answered, "never answered")
        XCTAssertFalse(seen.lock.withLock { seen.list }.contains(false), "the answer before the sign-in counted")
    }

    /// Connections lost before a challenge, however many: a public answer still counts for nothing.
    func testLostConnectionsNeverMakeAPublicAnswerCount() async throws {
        let was = Relay.signInTimeout
        Relay.signInTimeout = 0.3
        defer { Relay.signInTimeout = was }
        let me = try LocalSigner(secret: Keys.generateSecret()), db = try Database.memory()
        let mute = FakeRelay(try messages(1, by: me, every: 60))
        mute.challengeDelay = 3600
        final class Count: @unchecked Sendable { let lock = NSLock(); var opened = 0, answers = 0 }
        let count = Count()
        let e = engine({ _ in count.lock.withLock { count.opened += 1 }; return mute }, db: db, me)
        defer { e.stop() }
        e.onEOSE = { _ in count.lock.withLock { count.answers += 1 } }
        for _ in 0..<8 { e.signInLost(.groups) } // a bad night
        e.wake() // the app comes back: the waits start over
        let again = try await until(12) { count.lock.withLock { count.opened } >= 5 }
        XCTAssertTrue(again, "it gave up")
        XCTAssertEqual(count.lock.withLock { count.answers }, 0)
        XCTAssertNil(db.get(SyncEngine.caughtUpKey(.groups), as: Int.self))
        XCTAssertFalse(e.answeredAfterAuth(.groups))
    }
}
