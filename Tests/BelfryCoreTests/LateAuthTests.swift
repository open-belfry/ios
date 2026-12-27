import Foundation
import XCTest
@testable import BelfryCore

/// The groups relay answered the first REQ before NIP-42 AUTH (public events only), then asked
/// for AUTH (the web's missing agreement and channels, chat 458704e; the lead, 2026-11-18).
final class LateAuthTests: XCTestCase {
    private final class Frames: @unchecked Sendable {
        let lock = NSLock()
        var list = [String]()
        func add(_ s: String) { lock.lock(); list.append(s); lock.unlock() }
        var all: [String] { lock.lock(); defer { lock.unlock() }; return list }
    }

    /// A channel the store already holds, older than the message. Without one the engine opens
    /// #general after the relay's answer (`firstChannel`): its 9007 is dated one second after my
    /// newest event and stored by a task of its own, so `since` was sometimes one second later.
    private func channel(_ by: LocalSigner) throws -> NostrEvent {
        try by.signNow(EventTemplate(kind: 39000, content: "", tags: [["d", "general"], ["name", "general"]], createdAt: 1_799_990_000))
    }

    func testFirstAnswerBeforeAuthIsAskedAgainFromZero() async throws {
        let r = Relay(url: "wss://groups-relay.example.org")
        r.authSigner = try LocalSigner(secret: Keys.generateSecret())
        let frames = Frames()
        r.testSink = { frames.add($0) }
        r.refilter = { id in id == "live-groups" ? [["kinds": [9, 39000, 2100], "limit": 2000]] : nil }
        r.subscribe("live-groups", filters: [["kinds": [9, 39000, 2100], "since": 1_800_000_000, "limit": 2000]])
        // the public answer ends before any AUTH
        r.receiveForTest(#"["EOSE","live-groups"]"#)
        XCTAssertFalse(r.challenged)
        XCTAssertFalse(r.authed)
        // the challenge comes late; the app signs and sends AUTH
        r.receiveForTest(#"["AUTH","challenge-1"]"#)
        XCTAssertTrue(r.challenged)
        var authId: String?
        for _ in 0..<100 where authId == nil {
            if let f = frames.all.first(where: { $0.hasPrefix("[\"AUTH\"") }),
               let arr = JSON.parse(f) as? [Any], let ev = arr.last as? [String: Any] { authId = ev["id"] as? String }
            else { try await Task.sleep(nanoseconds: 20_000_000) }
        }
        let id = try XCTUnwrap(authId, "no AUTH sent")
        r.receiveForTest("[\"OK\",\"\(id)\",true,\"\"]")
        XCTAssertTrue(r.authed)
        // the subscription is sent again, from 0: older members-only events come too
        let reqs = frames.all.filter { $0.hasPrefix("[\"REQ\",\"live-groups") }
        XCTAssertEqual(reqs.count, 2)
        XCTAssertTrue(reqs[0].contains("\"since\""))
        XCTAssertFalse(reqs[1].contains("\"since\""), "after AUTH: no since")
    }

    func testAnEndBeforeAuthIsNotTheRelaysAnswer() throws {
        let path = NSTemporaryDirectory() + "belfry-test-\(UUID().uuidString).sqlite"
        let db = try Database(path: path)
        let me = try LocalSigner(secret: Keys.generateSecret())
        let e = SyncEngine(config: .defaults(domain: "example.org"), db: db, signer: me, localOnly: true,
                           attachmentsDir: URL(fileURLWithPath: NSTemporaryDirectory()))
        // a recent public message is stored: `since` would move past older members-only events
        let pub = try me.signNow(EventTemplate(kind: 9, content: "hi", tags: [["h", "general"]], createdAt: 1_800_000_000))
        _ = e.add([try channel(me), pub], verify: false)
        XCTAssertEqual(e.filters(.groups)[0]["since"] as? Int, pub.createdAt - 3600)
        XCTAssertEqual(e.filters(.groups, fromStart: true)[0]["since"] as? Int, 0, "the first subscription after AUTH")
        // a catch-up from the start is pending; the relay answers, then asks for AUTH
        db.set("full-sync", ["groups"])
        let e2 = SyncEngine(config: .defaults(domain: "example.org"), db: try Database(path: path), signer: me, localOnly: true,
                            attachmentsDir: URL(fileURLWithPath: NSTemporaryDirectory()))
        var answered = 0
        e2.onEOSE = { _ in answered += 1 }
        let r = Relay(url: "wss://groups-relay.example.org")
        r.authSigner = me
        r.testSink = { _ in }
        r.receiveForTest(#"["AUTH","challenge-2"]"#)
        e2.eose(.groups, "live-groups", relay: r)
        XCTAssertEqual(answered, 0, "an answer before AUTH is not the relay's answer")
        XCTAssertEqual(e2.filters(.groups)[0]["since"] as? Int, 0, "the catch-up is still pending")
        // without a signer (no AUTH), the answer counts at once
        let open = Relay(url: "wss://open.example.org")
        e2.eose(.groups, "live-groups", relay: open)
        XCTAssertEqual(answered, 1)
        // not 0 any more: an hour before the newest stored event
        XCTAssertEqual(e2.filters(.groups)[0]["since"] as? Int, pub.createdAt - 3600)
    }

    /// Android auth-since 3ad9280's case: the app starts again (or reconnects) with a recent public
    /// message stored from a pre-AUTH answer. Through the engine's own wiring: the first REQ asks
    /// from that message, the end before AUTH starts no absence check, and after AUTH the live
    /// subscription asks again from 0; only that answer is the relay's.
    func testNextLaunchAfterAPublicOnlyAnswer() async throws {
        let path = NSTemporaryDirectory() + "belfry-test-\(UUID().uuidString).sqlite"
        let me = try LocalSigner(secret: Keys.generateSecret())
        let first = SyncEngine(config: .defaults(domain: "example.org"), db: try Database(path: path), signer: me, localOnly: true,
                               attachmentsDir: URL(fileURLWithPath: NSTemporaryDirectory()))
        _ = first.add([try channel(me), try me.signNow(EventTemplate(kind: 9, content: "public", tags: [["h", "general"]], createdAt: 1_800_000_000))], verify: false)
        // the next launch: a new engine on the same store
        let e = SyncEngine(config: .defaults(domain: "example.org"), db: try Database(path: path), signer: me, localOnly: true,
                           attachmentsDir: URL(fileURLWithPath: NSTemporaryDirectory()))
        var answers = 0
        e.onEOSE = { t in if t == .groups { answers += 1 } } // the app's deleted-by-absence check starts here
        let r = Relay(url: "wss://groups-relay.example.org")
        let frames = Frames()
        r.testSink = { frames.add($0) }
        e.wireAnswers(r, .groups)
        e.subscribe(.groups, r)
        XCTAssertTrue(frames.all[0].contains("\"since\":\(1_800_000_000 - 3600)"))
        r.receiveForTest(#"["EOSE","live-groups"]"#)
        r.receiveForTest(#"["AUTH","challenge-3"]"#)
        XCTAssertEqual(answers, 0, "a public-only answer starts no absence check")
        var authId: String?
        for _ in 0..<100 where authId == nil {
            if let f = frames.all.first(where: { $0.hasPrefix("[\"AUTH\"") }),
               let arr = JSON.parse(f) as? [Any], let ev = arr.last as? [String: Any] { authId = ev["id"] as? String }
            else { try await Task.sleep(nanoseconds: 20_000_000) }
        }
        r.receiveForTest("[\"OK\",\"\(try XCTUnwrap(authId))\",true,\"\"]")
        let reqs = frames.all.filter { $0.hasPrefix("[\"REQ\",\"live-groups") }
        XCTAssertEqual(reqs.count, 2)
        // the main filter of the REQ after AUTH asks from 0
        let again = try XCTUnwrap(JSON.parse(reqs[1]) as? [Any])
        XCTAssertEqual((again[2] as? [String: Any])?["since"] as? Int, 0)
        r.receiveForTest(#"["EOSE","live-groups"]"#)
        XCTAssertEqual(answers, 0, "the end of the question asked before the sign-in, come late")
        r.receiveForTest(#"["EOSE","live-groups~1"]"#)
        XCTAssertEqual(answers, 1, "the answer after AUTH is the relay's")
        // a reconnect later in the same run: that answer made `since` safe, nothing is replayed from 0
        let r2 = Relay(url: "wss://groups-relay.example.org")
        e.wireAnswers(r2, .groups)
        XCTAssertEqual(r2.refilter?("live-groups")?[0]["since"] as? Int, 1_800_000_000 - 3600)
    }

    /// SPEC 19.106: connected, answering pings, never signed in: the socket is dropped.
    private func silentRelay(_ frames: Frames) throws -> (Relay, () -> Int) {
        let r = Relay(url: "wss://groups-relay.example.org")
        r.authSigner = try LocalSigner(secret: Keys.generateSecret())
        r.testSink = { frames.add($0) }
        let drops = Frames()
        r.onDisconnect = { drops.add("drop") }
        return (r, { drops.all.count })
    }
    private func authIds(_ frames: Frames, count: Int) async throws -> [String] {
        var ids = [String]()
        for _ in 0..<250 {
            ids = frames.all.filter { $0.hasPrefix("[\"AUTH\"") }.compactMap { ((JSON.parse($0) as? [Any])?.last as? [String: Any])?["id"] as? String }
            if ids.count >= count { break }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        return ids
    }

    func testNoAnswerToTheSignedChallengeDropsTheSocket() async throws {
        let was = Relay.signInTimeout
        Relay.signInTimeout = 2
        defer { Relay.signInTimeout = was }
        // no OK at all
        let f1 = Frames(), (silent, silentDrops) = try silentRelay(f1)
        silent.receiveForTest(#"["AUTH","c1"]"#)
        // "sign in first", and no challenge
        let f2 = Frames(), (mute, muteDrops) = try silentRelay(f2)
        mute.subscribe("live-groups", filters: [["kinds": [9]]])
        mute.receiveForTest(#"["CLOSED","live-groups","auth-required: sign in first"]"#)
        mute.receiveForTest(#"["CLOSED","live-groups","auth-required: sign in first"]"#)
        // answered in time: kept, whatever else is refused later
        let f3 = Frames(), (good, goodDrops) = try silentRelay(f3)
        good.receiveForTest(#"["CLOSED","live-groups","auth-required: sign in first"]"#)
        good.receiveForTest(#"["AUTH","c1"]"#)
        let first = try await authIds(f3, count: 1)
        good.receiveForTest("[\"OK\",\"\(try XCTUnwrap(first.first))\",true,\"\"]")
        // refused: an answer too, the socket stays
        let f4 = Frames(), (refused, refusedDrops) = try silentRelay(f4)
        refused.receiveForTest(#"["AUTH","c1"]"#)
        let no = try await authIds(f4, count: 1)
        refused.receiveForTest("[\"OK\",\"\(try XCTUnwrap(no.first))\",false,\"restricted: not a member\"]")
        let sent = try await authIds(f1, count: 1)
        XCTAssertEqual(sent.count, 1)
        XCTAssertEqual(silentDrops(), 0, "dropped before its time")
        try await Task.sleep(nanoseconds: 4_000_000_000)
        XCTAssertEqual(silentDrops(), 1)
        XCTAssertEqual(silent.state, .down)
        XCTAssertEqual(muteDrops(), 1, "once, however often it says so")
        XCTAssertEqual(goodDrops(), 0)
        XCTAssertTrue(good.authed)
        XCTAssertEqual(refusedDrops(), 0)
    }

    /// The signer's time is its own: nothing is dropped while it signs.
    func testASlowSignerIsNotTheRelaysSilence() async throws {
        final class Slow: Signer, @unchecked Sendable {
            let inner: LocalSigner
            init(_ s: LocalSigner) { inner = s }
            var pubkey: String { inner.pubkey }
            func sign(_ t: EventTemplate) async throws -> NostrEvent {
                try await Task.sleep(nanoseconds: 2_500_000_000)
                return try await inner.sign(t)
            }
            func nip44Encrypt(peer: String, plaintext: String) async throws -> String { try await inner.nip44Encrypt(peer: peer, plaintext: plaintext) }
            func nip44Decrypt(peer: String, payload: String) async throws -> String { try await inner.nip44Decrypt(peer: peer, payload: payload) }
        }
        let was = Relay.signInTimeout
        Relay.signInTimeout = 1
        defer { Relay.signInTimeout = was }
        let frames = Frames(), (r, drops) = try silentRelay(frames)
        r.authSigner = Slow(try LocalSigner(secret: Keys.generateSecret()))
        r.receiveForTest(#"["CLOSED","live-groups","auth-required: sign in first"]"#)
        r.receiveForTest(#"["AUTH","c1"]"#)
        let ids = try await authIds(frames, count: 1)
        XCTAssertEqual(ids.count, 1, "the signed answer never went out")
        XCTAssertEqual(drops(), 0, "dropped while the signer was at work")
        r.receiveForTest("[\"OK\",\"\(try XCTUnwrap(ids.first))\",true,\"\"]")
        XCTAssertTrue(r.authed)
    }

    /// The waits grow while no connection is signed in; signing in starts them over.
    func testTheWaitsGrowUntilSignedIn() throws {
        let e = SyncEngine(config: .defaults(domain: "example.org"), db: try Database.memory(), signer: try LocalSigner(secret: Keys.generateSecret()),
                           localOnly: true, attachmentsDir: URL(fileURLWithPath: NSTemporaryDirectory()))
        var waits = [TimeInterval]()
        for _ in 0..<4 {
            e.opened(.groups)
            e.signInLost(.groups)
            waits.append(e.backoff(.groups))
        }
        XCTAssertEqual(waits, (0..<4).map(SyncEngine.step))
        XCTAssertGreaterThan(waits[3], waits[0])
        e.opened(.groups)
        e.signInLost(.groups)
        e.retryLater(.groups)
        XCTAssertFalse(e.mayConnect(.groups), "the watchdog does not wait")
        XCTAssertTrue(e.mayConnect(.groups, now: Date().addingTimeInterval(600)))
        XCTAssertTrue(e.mayConnect(.main))
        e.opened(.groups)
        e.signedIn(.groups)
        XCTAssertTrue(e.mayConnect(.groups))
        e.opened(.groups)
        XCTAssertEqual(e.backoff(.groups), SyncEngine.step(0))
    }

    /// The relay says "no" to the sign-in: asked again after 30 s, 2 min, then every 5 min; signing in
    /// starts over; the reason's first words go to Diagnostics, and nobody is told they have no access.
    func testARefusedSignInIsTriedAgainSlowly() async throws {
        let e = SyncEngine(config: .defaults(domain: "example.org"), db: try Database.memory(), signer: try LocalSigner(secret: Keys.generateSecret()),
                           localOnly: true, attachmentsDir: URL(fileURLWithPath: NSTemporaryDirectory()))
        let before = e.access
        let frames = Frames(), r = Relay(url: "wss://groups-relay.example.org")
        r.testSink = { frames.add($0) }
        e.wireAnswers(r, .groups)
        r.receiveForTest(#"["AUTH","c1"]"#)
        let ids = try await authIds(frames, count: 1)
        r.receiveForTest("[\"OK\",\"\(try XCTUnwrap(ids.first))\",false,\"restricted: Sam is not a member\"]")
        let line = try XCTUnwrap(e.arrivals.lines().last)
        XCTAssertTrue(line.contains("sign-in refused · restricted · again in 30s"), line)
        XCTAssertFalse(line.contains("Sam"))
        XCTAssertEqual(e.access, before)
        XCTAssertEqual((0..<3).map { _ in e.signInRefused(.groups, "", nil) }, [120, 300, 300])
        XCTAssertEqual(e.signInRefused(.main, "", nil), 30)
        e.signedIn(.groups)
        XCTAssertEqual(e.signInRefused(.groups, "", nil), 30)
    }

    /// A group first learned of asks its own history from 0, by its id.
    func testHistoryFiltersOfANewGroup() {
        let f = SyncEngine.historyFilters(["garden-3f2a"])
        XCTAssertEqual(f.count, 1)
        XCTAssertEqual(f[0]["#h"] as? [String], ["garden-3f2a"])
        XCTAssertNil(f[0]["since"])
        XCTAssertEqual(f[0]["kinds"] as? [Int], SyncEngine.kindsGroups)
    }

    /// A subscription replayed after a reconnect: events already held cost nothing and are not new.
    func testKnownEventsAreNotAddedTwice() throws {
        let me = try LocalSigner(secret: Keys.generateSecret())
        let e = SyncEngine(config: .defaults(domain: "example.org"), db: try Database(path: NSTemporaryDirectory() + "belfry-test-\(UUID().uuidString).sqlite"),
                           signer: me, localOnly: true, attachmentsDir: URL(fileURLWithPath: NSTemporaryDirectory()))
        let root = try me.signNow(EventTemplate(kind: 9, content: "root", tags: [["h", "general"]], createdAt: 1_800_000_000))
        let reply = try me.signNow(EventTemplate(kind: 1111, content: "a reply", tags: [["h", "general"], ["E", root.id], ["e", root.id]], createdAt: 1_800_000_010))
        XCTAssertEqual(e.add([root]).count, 1)
        var changes = 0
        e.onChange = { changes += 1 }
        XCTAssertEqual(e.add([root]).count, 0)
        XCTAssertEqual(changes, 0)
        // a live reply in a thread is new, and the snapshot holds it at once
        XCTAssertEqual(e.add([root, reply]).map(\.id), [reply.id])
        XCTAssertEqual(changes, 1)
        XCTAssertTrue(e.snapshot().contains { $0.id == reply.id })
    }
}
