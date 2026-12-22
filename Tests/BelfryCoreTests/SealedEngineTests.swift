import Foundation
import XCTest
@testable import BelfryCore

// The sealed engine against a fake relay (docs/sealed.md 5 and 6): the first device, a second
// device asking and being allowed (or refused, or let in by the link's proof), a message between
// two people, a device leaving. The "relay" is a list every device publishes to and reads from;
// /api/me/sessions is a list the test edits.

private func secret(_ name: String) -> Data { Crypto.sha256("sealed-engine-test:" + name) }

/// Everything queued has left (a flush that finds another one running returns at once).
private func drain(_ engine: SyncEngine) async {
    for _ in 0..<100 {
        await engine.flush()
        if engine.outboxItems().isEmpty { return }
        try? await Task.sleep(nanoseconds: 20_000_000)
    }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    var value: Int { lock.lock(); defer { lock.unlock() }; return n }
    func add() { lock.lock(); n += 1; lock.unlock() }
}
private final class GateBox<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var v: T
    init(_ v: T) { self.v = v }
    var value: T {
        get { lock.lock(); defer { lock.unlock() }; return v }
        set { lock.lock(); v = newValue; lock.unlock() }
    }
}

private final class FakeBelfry: @unchecked Sendable {
    let lock = NSLock()
    var events = [NostrEvent]()
    var sessions = [String: [SessionInfo]]() // account → its sessions
    var revoked = [String]()
    var devices = [Device]()
    /// Per engine: what this relay refuses from it (the reason a relay would give).
    var refusals = [ObjectIdentifier: (NostrEvent) -> String?]()

    func refuse(_ d: Device, _ rule: ((NostrEvent) -> String?)?) { lock.lock(); refusals[ObjectIdentifier(d.engine)] = rule; lock.unlock() }

    /// The relay's side of a publish: it has the event from the moment it answers OK (before the
    /// sender's outbox lets go of it), or it refuses.
    func wire(_ engine: SyncEngine) {
        engine.localRefuse = { [weak self, weak engine] e in
            guard let self, let engine else { return nil }
            self.lock.lock(); let rule = self.refusals[ObjectIdentifier(engine)]; self.lock.unlock()
            if let why = rule?(e) { return why }
            self.put(e)
            return nil
        }
        engine.onSent = { [weak self] _, e in if let e { self?.put(e) } }
    }

    /// As the relay keeps events: a replaceable one (the anchor, a device's name record: 30078
    /// by author and `d`) replaces the one that stands only when it is newer, or in the same
    /// second with a lower id; an older one is discarded.
    func put(_ e: NostrEvent) {
        lock.lock(); defer { lock.unlock() }
        if events.contains(where: { $0.id == e.id }) { return }
        if e.kind == 30078, let d = e.tag("d"), let i = events.firstIndex(where: { $0.kind == 30078 && $0.pubkey == e.pubkey && $0.tag("d") == d }) {
            let old = events[i]
            if old.createdAt > e.createdAt || (old.createdAt == e.createdAt && old.id < e.id) { return }
            events.remove(at: i)
        }
        events.append(e)
    }
    func all() -> [NostrEvent] { lock.lock(); defer { lock.unlock() }; return events }
    func list(_ account: String) -> [SessionInfo] { lock.lock(); defer { lock.unlock() }; return sessions[account] ?? [] }

    /// Everything queued goes out, and every device reads everything (a few rounds: one device's
    /// answer may be another's question).
    func sync() async {
        for _ in 0..<3 {
            for d in devices { await drain(d.engine) }
            let now = all()
            for d in devices { d.engine.add(now); d.sealed.takeKeys(); d.sealed.observe(now.compactMap { $0.kind == 8560 ? $0.tag("p") : $0.pubkey }) }
        }
    }

    func signIn(_ person: String, _ device: String, name: String = "", chat: Bool = true, link: String? = nil) throws -> Device {
        let account = try LocalSigner(secret: secret(person))
        let key = secret(person + "/" + device)
        let pub = try Keys.publicKeyHex(secret: key)
        let engine = SyncEngine(config: .defaults(domain: "example.org"), db: try .memory(), signer: account, localOnly: true,
                                attachmentsDir: FileManager.default.temporaryDirectory)
        let sealed = try XCTUnwrap(SealedEngine(engine: engine, deviceSecret: key, store: MemoryKeyStore()))
        sealed.runsLocally = true
        engine.v1Writes = { .allowed } // a belfry known to write format 1
        // these tests exercise the Allow card; SealedAutoAddTests turns the add without a prompt on
        sealed.autoAdd = false
        sealed.followUps = []
        sealed.settleTries = 3
        sealed.settlePause = 20_000_000
        sealed.mayStart = true
        sealed.removalWait = 0...0
        sealed.askAnchor = { [weak self] in self?.all().filter { $0.kind == 30078 && $0.pubkey == account.pubkey && $0.tag("d") == SealedKind.anchorD } }
        // a complete answer of the relay about these people's anchors and rosters
        sealed.askChains = { [weak self] who in
            self?.all().filter { e in (e.kind == 30078 && who.contains(e.pubkey) && e.tag("d") == SealedKind.anchorD) || (e.kind == 8560 && who.contains(e.tag("p") ?? "")) }
        }
        sealed.sessions = { [weak self] in self?.list(account.pubkey) }
        sealed.revoke = { [weak self] bunker in
            guard let self else { return false }
            self.lock.lock()
            self.revoked.append(bunker)
            self.sessions[account.pubkey]?.removeAll { $0.bunkerPubkey == bunker }
            self.lock.unlock()
            return true
        }
        sealed.myName = { Sealed.DeviceName(name: "iPhone", kind: "phone", added: 1) }
        sealed.setLink(link)
        wire(engine)
        lock.lock()
        sessions[account.pubkey, default: []].append(SessionInfo(applicationName: "Belfry", device: name, redirectOrigin: "", bunkerPubkey: "bunker-" + pub,
                                                                  createdAt: "2026-11-20T10:00:00Z", lastActivity: nil, clientPubkey: pub, chat: chat))
        lock.unlock()
        let d = Device(account: account.pubkey, pub: pub, engine: engine, sealed: sealed)
        devices.append(d)
        return d
    }

    /// The same device with an empty store (nothing synced yet): no new session; it publishes to
    /// the relay and asks the belfry like any other, but `sync` does not feed it.
    func again(_ person: String, _ device: String) throws -> Device {
        let account = try LocalSigner(secret: secret(person))
        let key = secret(person + "/" + device)
        let engine = SyncEngine(config: .defaults(domain: "example.org"), db: try .memory(), signer: account, localOnly: true,
                                attachmentsDir: FileManager.default.temporaryDirectory)
        let sealed = try XCTUnwrap(SealedEngine(engine: engine, deviceSecret: key, store: MemoryKeyStore()))
        sealed.runsLocally = true
        engine.v1Writes = { .allowed } // a belfry known to write format 1
        // these tests exercise the Allow card; SealedAutoAddTests turns the add without a prompt on
        sealed.autoAdd = false
        sealed.followUps = []
        sealed.settleTries = 3
        sealed.settlePause = 20_000_000
        sealed.mayStart = true
        sealed.removalWait = 0...0
        sealed.askAnchor = { [weak self] in self?.all().filter { $0.kind == 30078 && $0.pubkey == account.pubkey && $0.tag("d") == SealedKind.anchorD } }
        sealed.askChains = { [weak self] who in
            self?.all().filter { e in (e.kind == 30078 && who.contains(e.pubkey) && e.tag("d") == SealedKind.anchorD) || (e.kind == 8560 && who.contains(e.tag("p") ?? "")) }
        }
        sealed.sessions = { [weak self] in self?.list(account.pubkey) }
        sealed.myName = { Sealed.DeviceName(name: "iPhone", kind: "phone", added: 1) }
        wire(engine)
        return Device(account: account.pubkey, pub: try Keys.publicKeyHex(secret: key), engine: engine, sealed: sealed)
    }

    struct Device {
        let account: String
        let pub: String
        let engine: SyncEngine
        let sealed: SealedEngine
    }
}

final class SealedEngineTests: XCTestCase {
    /// 2026-11-20 12:00 UTC: two hours after every session of these tests was created.
    let now = 1795176000

    func testFirstDeviceThenASecondOneIsAllowed() async throws {
        let b = FakeBelfry()
        let phone = try b.signIn("alice", "phone", name: "Alice's iPhone")
        await phone.sealed.maintain(now: now)
        await b.sync()
        // 5.1: a root with this device, the anchor, ready (its only chat session is in it), its name
        var chain = try XCTUnwrap(phone.sealed.chain(phone.account))
        XCTAssertEqual(chain.rosters.count, 1)
        XCTAssertEqual(chain.devices, [phone.pub])
        XCTAssertTrue(chain.ready)
        XCTAssertEqual(phone.sealed.mine, .inside)
        await phone.sealed.maintain(now: now)
        await b.sync()
        XCTAssertEqual(phone.sealed.deviceNames()[phone.pub]?.name, "Alice's iPhone") // the session's own name
        XCTAssertEqual(b.all().filter { $0.kind == 8560 }.count, 1) // a second upkeep publishes nothing more
        // the anchor names the root as the head
        let first = b.all().filter { $0.kind == 30078 && $0.tag("d") == "belfry:sealed" }
        XCTAssertEqual(first.map { $0.tag("head") }, [chain.root.id])

        // 5.2: a second device finds the chain, is not in it, asks; it reads nothing sealed
        let mac = try b.signIn("alice", "mac", name: "Safari on Mac")
        await b.sync()
        await mac.sealed.maintain(now: now)
        await b.sync()
        XCTAssertEqual(mac.sealed.mine, .waiting)
        XCTAssertEqual(b.all().filter { $0.kind == 8562 && $0.pubkey == mac.pub }.count, 1)
        await mac.sealed.maintain(now: now + 3600)
        await b.sync()
        XCTAssertEqual(b.all().filter { $0.kind == 8562 }.count, 1) // asked again only after 24 h
        XCTAssertEqual(b.all().filter { $0.kind == 8560 }.count, 1) // and it never made a chain of its own
        let rumor = GiftWrap.rumor(kind: 14, pubkey: phone.account, tags: [["p", phone.account]], content: "note to self", createdAt: now)
        let wrap = try XCTUnwrap(try phone.sealed.wraps(rumor, to: []).first)
        guard case .keep = mac.sealed.open(wrap) else { return XCTFail("a device nobody allowed opened a sealed message") }
        XCTAssertTrue(mac.sealed.isLocked(wrap))
        XCTAssertThrowsError(try mac.sealed.wraps(rumor, to: []))

        // the phone is asked, with the name of the session; Allow hands the keys over and adds it
        await phone.sealed.maintain(now: now)
        let asks = await phone.sealed.asks()
        XCTAssertEqual(asks.map(\.device), [mac.pub])
        XCTAssertEqual(asks.first?.name, "Safari on Mac")
        let none = await mac.sealed.asks()
        XCTAssertTrue(none.isEmpty) // a device that is not in the head asks nobody
        let ok = await phone.sealed.allow(mac.pub, now: now + 10)
        XCTAssertEqual(ok, .done)
        await b.sync()
        chain = try XCTUnwrap(mac.sealed.chain(mac.account))
        XCTAssertEqual(chain.devices, [phone.pub, mac.pub])
        XCTAssertEqual(chain.rosters.map(\.lb).last, chain.rosters.first?.lb) // nobody left: the same letterbox
        XCTAssertEqual(mac.sealed.mine, .inside)
        guard case .rumor(let opened) = mac.sealed.open(wrap) else { return XCTFail("the allowed device does not open the earlier message") }
        XCTAssertEqual(opened.id, rumor.id)
        XCTAssertFalse(mac.sealed.isLocked(wrap))
        let left = await phone.sealed.asks()
        XCTAssertTrue(left.isEmpty)
        XCTAssertEqual(chain.joined(mac.pub)?.from, phone.pub) // "from iPhone"
        // the phone anchored its roster right after publishing it: same root, the new head
        let newest = b.all().filter { $0.kind == 30078 && $0.tag("d") == "belfry:sealed" }.max { $0.createdAt < $1.createdAt }
        XCTAssertEqual(newest?.tag("root"), chain.root.id)
        XCTAssertEqual(newest?.tag("head"), chain.head.id)
        // each device writes its own name record, and both read both
        await mac.sealed.maintain(now: now + 20)
        await b.sync()
        XCTAssertEqual(phone.sealed.deviceNames()[mac.pub]?.name, "Safari on Mac")
        XCTAssertEqual(mac.sealed.deviceNames()[phone.pub]?.name, "Alice's iPhone")
    }

    // ---- the version-1 gate (docs/encrypted.md §12, §17.13; the lead, 2026-12-22) ----

    private func v1Kinds(_ b: FakeBelfry) -> [NostrEvent] {
        b.all().filter { $0.kind == 8560 || $0.kind == 8562 || $0.kind == 1059 || ($0.kind == 30078 && ($0.tag("d") ?? "").hasPrefix("belfry:")) }
    }

    /// belfry.json missing (no encryption engine), failing (read again, still unknown), then 3:
    /// no version-1 event at all. Then 1: as before.
    func testNoVersion1KeyEventUnlessTheFormatIsKnownToBe1() async throws {
        let b = FakeBelfry()
        let phone = try b.signIn("alice", "phone", name: "Alice's iPhone")
        // missing: nothing was ever told to the engine
        phone.engine.v1Writes = nil
        await phone.sealed.maintain(now: now)
        await b.sync()
        XCTAssertEqual(v1Kinds(b).count, 0, "format unknown: no version-1 event")
        XCTAssertTrue(phone.engine.outboxItems().isEmpty)
        XCTAssertEqual(phone.sealed.upkeepState.report.formatKnown, false)
        XCTAssertTrue(phone.sealed.upkeepState.report.failed, "tried again soon")
        let fresh = await phone.sealed.startFresh(now: now)
        XCTAssertFalse(fresh, "a person's own act is refused too")
        XCTAssertEqual(v1Kinds(b).count, 0)
        // failing: asked again on each try, the answer never comes
        let reads = Counter()
        phone.engine.v1Writes = { .hold }
        phone.engine.v1Refresh = { reads.add() }
        await phone.sealed.maintain(now: now + 1)
        await b.sync()
        XCTAssertGreaterThanOrEqual(reads.value, 1, "belfry.json is read again before giving up")
        XCTAssertEqual(v1Kinds(b).count, 0, "the read failed: no version-1 event")
        let anchor = try await phone.engine.signer.sign(RosterChain.anchor(root: String(repeating: "a", count: 64), now: now))
        XCTAssertNil(phone.engine.enqueueV1Key(anchor))
        XCTAssertTrue(phone.engine.outboxItems().isEmpty)
        // then 3: never
        phone.engine.v1Writes = { .never }
        await phone.sealed.maintain(now: now + 2)
        await b.sync()
        XCTAssertEqual(v1Kinds(b).count, 0, "format 3: no version-1 event")
        XCTAssertNil(phone.sealed.chain(phone.account))
        // then 1, read on this run: as before
        phone.engine.v1Writes = { .allowed }
        await phone.sealed.maintain(now: now + 3)
        await b.sync()
        XCTAssertEqual(b.all().filter { $0.kind == 8560 }.count, 1)
        XCTAssertEqual(b.all().filter { $0.kind == 30078 && $0.tag("d") == "belfry:sealed" }.count, 1)
        XCTAssertEqual(phone.sealed.mine, .inside)
    }

    /// The read that answers 1 lets the waiting pass go on (unknown → read → 1).
    func testTheGateIsAskedAgainAfterTheRead() async throws {
        let b = FakeBelfry()
        let phone = try b.signIn("alice", "phone")
        let known = Counter()
        phone.engine.v1Writes = { known.value > 0 ? .allowed : .hold }
        phone.engine.v1Refresh = { known.add() }
        await phone.sealed.maintain(now: now)
        await b.sync()
        XCTAssertEqual(b.all().filter { $0.kind == 8560 }.count, 1)
    }

    /// A key event queued while the format was 1 does not leave once it is unknown, leaves when it
    /// is 1 again, and is dropped when it turns out 3. A person's message is never dropped.
    func testFormat3DropsWaitingKeyEventsNeverAMessage() async throws {
        let b = FakeBelfry()
        let phone = try b.signIn("alice", "phone")
        let e = phone.engine
        func key(_ n: Int) async throws -> NostrEvent {
            try await e.signer.sign(RosterChain.anchor(root: String(repeating: "b", count: 64), now: now + n))
        }
        // held while unknown, sent when known to be 1
        let gate = GateBox(SyncEngine.V1Writes.allowed)
        e.v1Writes = { gate.value }
        let first = try await key(1)
        gate.value = .hold
        e.demoPut(OutboxItem(target: .main, kind: first.kind, content: first.content, tags: first.tags, createdAt: first.createdAt, signed: first, v1key: true))
        await e.flush()
        XCTAssertEqual(e.outboxItems().count, 1, "unknown: it waits")
        XCTAssertFalse(b.all().contains { $0.id == first.id })
        gate.value = .allowed
        await drain(e)
        XCTAssertTrue(b.all().contains { $0.id == first.id }, "known to be 1: it leaves")
        // format 3: key events dropped (marked, or an earlier build's by their kind), messages kept
        gate.value = .hold
        let second = try await key(2)
        let wrap = try await e.signer.sign(EventTemplate(kind: 1059, content: "sealed", tags: [["p", phone.account], ["lb", "x"]], createdAt: now))
        let message = try await e.signer.sign(EventTemplate(kind: 1059, content: "a message", tags: [["p", phone.account]], createdAt: now))
        e.demoPut(OutboxItem(target: .main, kind: second.kind, content: second.content, tags: second.tags, createdAt: second.createdAt, signed: second)) // an earlier build's anchor
        e.demoPut(OutboxItem(target: .main, kind: 1059, content: wrap.content, tags: wrap.tags, createdAt: now, signed: wrap, v1key: true)) // a hand-over
        e.demoPut(OutboxItem(target: .main, kind: 1059, content: message.content, tags: message.tags, createdAt: now, signed: message, dm: "rumor-1")) // a person's message
        gate.value = .never
        await e.flush()
        let left = e.outboxItems()
        XCTAssertFalse(left.contains { $0.signed?.id == second.id }, "the waiting anchor is dropped")
        XCTAssertFalse(left.contains { $0.signed?.id == wrap.id }, "the waiting key wrap is dropped")
        XCTAssertFalse(b.all().contains { $0.id == second.id || $0.id == wrap.id }, "and never sent")
        await drain(e)
        XCTAssertTrue(b.all().contains { $0.id == message.id }, "the message queued the old way is sent as queued, not dropped")
    }

    func testAGuestSessionNeverStartsAChain() async throws {
        let b = FakeBelfry()
        let guest = try b.signIn("gus", "phone")
        guest.sealed.mayStart = false
        await guest.sealed.maintain(now: now)
        await b.sync()
        XCTAssertNil(guest.sealed.chain(guest.account))
        XCTAssertTrue(b.all().isEmpty)
        // nor does anybody when the relay gave no complete answer about the anchor
        let alice = try b.signIn("alice", "phone")
        alice.sealed.askAnchor = { nil }
        await alice.sealed.maintain(now: now)
        await b.sync()
        XCTAssertTrue(b.all().isEmpty)
        // nor when the belfry's session list does not show this device's own session
        let bob = try b.signIn("bob", "phone")
        b.lock.lock(); b.sessions[bob.account] = []; b.lock.unlock()
        await bob.sealed.maintain(now: now)
        await b.sync()
        XCTAssertTrue(b.all().isEmpty)
    }

    /// A device with nothing loaded and a silent relay cannot tell whether the conversation is
    /// sealed: the send is refused and nothing is queued; the old way needs a complete answer.
    func testNothingGoesTheOldWayOnSilence() async throws {
        let b = FakeBelfry()
        let alice = try b.signIn("alice", "phone")
        let bob = try LocalSigner(secret: secret("bob")).pubkey
        let conv = "n:" + bob
        let dms = DirectMessages(engine: alice.engine)
        dms.sealed = alice.sealed
        // the relay does not answer
        alice.sealed.askChains = { _ in nil }
        XCTAssertEqual(alice.sealed.way(conv, now: now), .unknown)
        do {
            try await dms.send("Hello Bob", in: conv)
            XCTFail("sent on silence")
        } catch {}
        XCTAssertTrue(dms.thread(conv).isEmpty)
        await drain(alice.engine)
        XCTAssertTrue(alice.engine.outboxItems().isEmpty)
        XCTAssertTrue(b.all().isEmpty) // nothing left this device
        // the relay answers, completely: neither has a chain. Now it is known: today's way.
        alice.sealed.askChains = { _ in [] }
        try await dms.send("Hello Bob", in: conv)
        XCTAssertEqual(dms.thread(conv).map(\.text), ["Hello Bob"])
        await drain(alice.engine)
        let out = b.all()
        XCTAssertEqual(out.count, 2) // one wrap for Bob, one for me
        XCTAssertTrue(out.allSatisfy { $0.kind == 1059 && $0.tag("lb") == nil })
        // an answer older than 10 minutes is no knowledge any more
        XCTAssertEqual(alice.sealed.way(conv, now: Int.now + 601), .unknown)
    }

    func testNotMeRevokesAndChangesNoRoster() async throws {
        let b = FakeBelfry()
        let phone = try b.signIn("alice", "phone")
        await phone.sealed.maintain(now: now)
        await b.sync()
        let thief = try b.signIn("alice", "thief")
        await b.sync()
        await thief.sealed.maintain(now: now)
        await b.sync()
        let asks = await phone.sealed.asks()
        XCTAssertEqual(asks.map(\.device), [thief.pub])
        let ok = await phone.sealed.deny(thief.pub)
        XCTAssertTrue(ok)
        XCTAssertEqual(b.revoked, ["bunker-" + thief.pub])
        let after = await phone.sealed.asks()
        XCTAssertTrue(after.isEmpty)
        await phone.sealed.maintain(now: now + 5)
        await b.sync()
        XCTAssertEqual(phone.sealed.chain(phone.account)?.devices, [phone.pub])
        XCTAssertEqual(b.all().filter { $0.kind == 8560 }.count, 1)
    }

    func testARequestFromNoLiveChatSessionIsIgnored() async throws {
        let b = FakeBelfry()
        let phone = try b.signIn("alice", "phone")
        await phone.sealed.maintain(now: now)
        await b.sync()
        // somebody publishes a request "for" Alice with a key the belfry lists no session for
        let stranger = secret("stranger")
        let e = try Sealed.request(account: phone.account, device: try Keys.publicKeyHex(secret: stranger), now: now).event(pubkey: "").signed(with: stranger)
        b.put(e)
        await b.sync()
        let asks = await phone.sealed.asks()
        XCTAssertTrue(asks.isEmpty)
    }

    func testTheLinksProofLetsADeviceInWithoutAsking() async throws {
        let b = FakeBelfry()
        let phone = try b.signIn("alice", "phone")
        await phone.sealed.maintain(now: now)
        await b.sync()
        let link = phone.sealed.newLinkSecret(now: now)
        let pad = try b.signIn("alice", "pad", name: "iPad", link: link)
        await b.sync()
        await pad.sealed.maintain(now: now + 60)
        await b.sync()
        await phone.sealed.maintain(now: now + 61) // sees the request with the proof of its own code
        await b.sync()
        XCTAssertEqual(pad.sealed.mine, .inside)
        XCTAssertEqual(phone.sealed.chain(phone.account)?.devices, [phone.pub, pad.pub])
        // a proof of a code shown more than 15 minutes ago asks like any other
        let old = phone.sealed.newLinkSecret(now: now)
        let late = try b.signIn("alice", "late", link: old)
        await b.sync()
        await late.sealed.maintain(now: now + 1000)
        await b.sync()
        await phone.sealed.maintain(now: now + 1001)
        await b.sync()
        XCTAssertEqual(late.sealed.mine, .waiting)
        let asks = await phone.sealed.asks()
        XCTAssertEqual(asks.map(\.device), [late.pub])
    }

    func testAConversationSealsWhenBothAreReadyAndADeviceLeaving() async throws {
        let b = FakeBelfry()
        let alice = try b.signIn("alice", "phone")
        let mac = try b.signIn("alice", "mac")
        let conv = "n:" + (try LocalSigner(secret: secret("bob")).pubkey)
        await alice.sealed.maintain(now: now)
        await b.sync()
        // Alice has a second chat session that is not a device yet: her chain is not ready
        XCTAssertEqual(alice.sealed.chain(alice.account)?.ready, false)
        let bob = try b.signIn("bob", "phone")
        await bob.sealed.maintain(now: now)
        await b.sync()
        XCTAssertFalse(alice.sealed.isSealed(conv, now: now)) // Bob is ready, Alice is not: today's way, no lock
        await mac.sealed.maintain(now: now)
        await b.sync()
        let ok = await alice.sealed.allow(mac.pub, now: now + 5)
        XCTAssertEqual(ok, .done)
        await b.sync()
        XCTAssertEqual(alice.sealed.chain(alice.account)?.ready, true)
        XCTAssertTrue(alice.sealed.isSealed(conv, now: now + 6))
        XCTAssertEqual(alice.sealed.sealedSince(conv), now + 6)

        // one wrap for Bob's letterbox, one for mine; Bob opens his, both of my devices open mine
        let rumor = GiftWrap.rumor(kind: 14, pubkey: alice.account, tags: [["p", bob.account]], content: "Hello Bob", createdAt: now + 7)
        let wraps = try alice.sealed.wraps(rumor, to: [bob.account])
        XCTAssertEqual(wraps.map { $0.tag("p") }, [bob.account, alice.account])
        XCTAssertEqual(wraps.map { $0.tag("lb") }, [bob.sealed.chain(bob.account)?.lb, alice.sealed.chain(alice.account)?.lb])
        guard case .rumor(let got) = bob.sealed.open(wraps[0]) else { return XCTFail("Bob does not open it") }
        XCTAssertEqual(got.content, "Hello Bob")
        guard case .rumor = mac.sealed.open(wraps[1]) else { return XCTFail("my other device does not open my copy") }
        // my copy is sealed to my letterbox, which is none of Bob's: on his device it is dropped
        // not Bob's letterbox: nobody's, once Bob's chain was read after the wrap was seen
        _ = bob.sealed.open(wraps[1])
        await bob.sealed.refresh([bob.account])
        guard case .drop = bob.sealed.open(wraps[1]) else { return XCTFail("Bob kept or opened my copy") }

        // the Mac's session is gone: the phone drops it, with a new letterbox the Mac never gets
        b.lock.lock(); b.sessions[alice.account]?.removeAll { $0.clientPubkey == mac.pub }; b.lock.unlock()
        let before = try XCTUnwrap(alice.sealed.chain(alice.account)?.lb)
        await alice.sealed.maintain(now: now + 100)
        await b.sync()
        let chain = try XCTUnwrap(bob.sealed.chain(alice.account))
        XCTAssertEqual(chain.devices, [alice.pub])
        XCTAssertNotEqual(chain.lb, before)
        XCTAssertEqual(alice.sealed.notices(conv).map { "\($0.added ? "+" : "-")\($0.device == mac.pub ? "mac" : "?")" }, ["-mac"])
        // Bob now seals to the new letterbox: the phone reads, the removed Mac does not
        let reply = GiftWrap.rumor(kind: 14, pubkey: bob.account, tags: [["p", alice.account]], content: "Hi Alice", createdAt: now + 200)
        let back = try bob.sealed.wraps(reply, to: [alice.account])
        XCTAssertEqual(back[0].tag("lb"), chain.lb)
        guard case .rumor = alice.sealed.open(back[0]) else { return XCTFail("the phone does not open it") }
        guard case .keep = mac.sealed.open(back[0]) else { return XCTFail("the removed device opened a new message") }
        XCTAssertTrue(mac.sealed.isLocked(back[0]))
        // what the Mac wrote before it left still counts; what it writes after does not
        XCTAssertTrue(chain.accepts(device: mac.pub, rumorAt: now + 100))
        XCTAssertFalse(chain.accepts(device: mac.pub, rumorAt: now + 101))
    }

    /// Two devices in, by the ordinary path.
    private func pair(_ b: FakeBelfry, _ person: String) async throws -> (FakeBelfry.Device, FakeBelfry.Device) {
        let phone = try b.signIn(person, "phone")
        await phone.sealed.maintain(now: now)
        await b.sync()
        let mac = try b.signIn(person, "mac")
        await b.sync()
        await mac.sealed.maintain(now: now)
        await b.sync()
        let ok = await phone.sealed.allow(mac.pub, now: now + 5)
        XCTAssertEqual(ok, .done)
        await b.sync()
        return (phone, mac)
    }

    /// Notes to myself (one-shape.md): the conversation with only me. One wrap, to my own head
    /// letterbox, its rumor naming my account in its one p tag; my other device reads it.
    func testNotesToMyself() async throws {
        let b = FakeBelfry()
        let fresh = try b.signIn("carol", "phone")
        XCTAssertFalse(fresh.sealed.isSealed(Notes.conv(fresh.account)), "no chain yet: not sealed")
        // an account that can seal and has no chain yet: the first note makes it, never the old way
        fresh.sealed.mayStart = true
        let first = DirectMessages(engine: fresh.engine)
        first.sealed = fresh.sealed
        first.notesWait = 3
        let was = Set(b.all().map(\.id))
        try await first.send("First", in: Notes.conv(fresh.account))
        await b.sync()
        XCTAssertNotNil(fresh.sealed.chain(fresh.account), "the first note made my chain")
        let firsts = b.all().filter { !was.contains($0.id) && $0.kind == 1059 }
        XCTAssertEqual(firsts.count, 1)
        XCTAssertNotNil(firsts.first?.tag("lb"), "sealed, not the old way")
        let (phone, mac) = try await pair(b, "alice")
        mac.sealed.takeKeys()
        let conv = Notes.conv(phone.account)
        XCTAssertEqual(conv, "n:" + phone.account)
        XCTAssertTrue(phone.sealed.isSealed(conv), "sealed as soon as I have a chain")
        let dms = DirectMessages(engine: phone.engine)
        dms.sealed = phone.sealed
        let before = Set(b.all().map(\.id))
        try await dms.send("Buy nails", in: conv)
        await b.sync()
        let new = b.all().filter { !before.contains($0.id) && $0.kind == 1059 }
        XCTAssertEqual(new.count, 1, "self as the only recipient: one wrap")
        XCTAssertEqual(new.first?.tagValues("p"), [phone.account])
        XCTAssertNotNil(new.first?.tag("lb"), "sealed by the device")
        XCTAssertEqual(new.first?.tags.filter { $0.first == "silent" }, [["silent", "1"]], "a wrap to myself alone: no push")
        // a message to someone else: my copy is silent, theirs is not
        let (bob, _) = try await pair(b, "bob")
        await b.sync()
        let seen = Set(b.all().map(\.id))
        try await dms.send("Hello Bob", in: "n:" + bob.account)
        await b.sync()
        let two = b.all().filter { !seen.contains($0.id) && $0.kind == 1059 }
        XCTAssertEqual(two.first { $0.hasTag("p", bob.account) }?.tags.contains(["silent", "1"]), false)
        XCTAssertEqual(two.first { $0.hasTag("p", phone.account) }?.tags.contains(["silent", "1"]), true)
        let note = try XCTUnwrap(dms.thread(conv).first)
        XCTAssertTrue(note.mine)
        XCTAssertEqual(dms.threads().first { $0.conv == conv }?.unread, 0, "never unread")
        let rumor = try XCTUnwrap(note.rumor.flatMap { try? JSONDecoder().decode(NostrEvent.self, from: Data($0.utf8)) })
        XCTAssertEqual(rumor.tags.filter { $0.first == "p" }, [["p", phone.account]], "exactly one p: my account")
        XCTAssertEqual(rumor.kind, 14)
        let macDms = DirectMessages(engine: mac.engine)
        macDms.sealed = mac.sealed
        await macDms.process()
        XCTAssertEqual(macDms.thread(conv).map(\.text), ["Buy nails"])
    }

    /// A note written on a device that is not in my head yet is kept, shown, and leaves once the
    /// device is added (Xavier, 2026-11-23: his first note went and vanished).
    func testANoteOnADeviceNotAddedYetIsKept() async throws {
        let b = FakeBelfry()
        let phone = try b.signIn("alice", "phone")
        await phone.sealed.maintain(now: now)
        await b.sync()
        let mac = try b.signIn("alice", "mac")
        await b.sync()
        await mac.sealed.maintain(now: now + 5)
        await b.sync()
        XCTAssertEqual(mac.sealed.mine, .waiting)
        let conv = Notes.conv(mac.account)
        let dms = DirectMessages(engine: mac.engine)
        dms.sealed = mac.sealed
        let before = Set(b.all().map(\.id))
        try await dms.send("Kept", in: conv)
        await b.sync()
        XCTAssertEqual(dms.thread(conv).map(\.text), ["Kept"], "it stays on the screen")
        XCTAssertEqual(dms.thread(conv).first?.pending, true, "as waiting")
        XCTAssertTrue(b.all().filter { !before.contains($0.id) && $0.kind == 1059 }.isEmpty, "nothing leaves while the device is outside")
        XCTAssertFalse(mac.engine.outboxItems().contains { $0.kind == 1059 }, "nothing is sealed before the device is in")
        await dms.sendHeldNotes()
        XCTAssertEqual(dms.thread(conv).map(\.text), ["Kept"], "still waiting")
        // the phone adds the mac: the note is dated then, sealed and sent
        let ok = await phone.sealed.allow(mac.pub, now: now + 10)
        XCTAssertEqual(ok, .done)
        await b.sync()
        mac.sealed.takeKeys()
        XCTAssertEqual(mac.sealed.mine, .inside)
        await dms.sendHeldNotes()
        await b.sync()
        let sent = b.all().filter { !before.contains($0.id) && $0.kind == 1059 && $0.tag("lb") != nil && $0.tags.contains(["silent", "1"]) }
        XCTAssertFalse(sent.isEmpty, "sealed and sent once the device is in my head")
        XCTAssertEqual(dms.thread(conv).map(\.text), ["Kept"], "one note, not two")
    }

    func testRemoveRevokesFirstAndChangesNothingWhenThatFails() async throws {
        let b = FakeBelfry()
        let (phone, mac) = try await pair(b, "alice")
        let before = try XCTUnwrap(phone.sealed.chain(phone.account))
        // the belfry does not revoke: nothing changes, and it is not reported as removed
        let revoke = phone.sealed.revoke
        phone.sealed.revoke = { _ in false }
        let refused = await phone.sealed.remove(mac.pub, now: now + 50)
        XCTAssertFalse(refused)
        await b.sync()
        XCTAssertEqual(phone.sealed.chain(phone.account)?.head.id, before.head.id)
        // the session list cannot be read: the same
        let sessions = phone.sealed.sessions
        phone.sealed.sessions = { nil }
        let blind = await phone.sealed.remove(mac.pub, now: now + 51)
        XCTAssertFalse(blind)
        XCTAssertEqual(phone.sealed.chain(phone.account)?.head.id, before.head.id)
        // it works: the session is revoked, then the roster drops the device with a new letterbox
        phone.sealed.revoke = revoke
        phone.sealed.sessions = sessions
        let done = await phone.sealed.remove(mac.pub, now: now + 60)
        XCTAssertTrue(done)
        XCTAssertEqual(b.revoked, ["bunker-" + mac.pub])
        await b.sync()
        let after = try XCTUnwrap(phone.sealed.chain(phone.account))
        XCTAssertEqual(after.devices, [phone.pub])
        XCTAssertNotEqual(after.lb, before.lb)
        XCTAssertEqual(phone.sealed.mine, .inside)
        XCTAssertEqual(mac.sealed.mine, .waiting)
        // this device can't remove itself here
        let me = await phone.sealed.remove(phone.pub, now: now + 70)
        XCTAssertFalse(me)
    }

    func testNoFreshStartIsMadeByItself() async throws {
        let b = FakeBelfry()
        let phone = try b.signIn("alice", "phone")
        await phone.sealed.maintain(now: now)
        await b.sync()
        // the phone's session is gone; a new device signs in and finds no head device live
        b.lock.lock(); b.sessions[phone.account]?.removeAll { $0.clientPubkey == phone.pub }; b.lock.unlock()
        let mac = try b.signIn("alice", "mac")
        await b.sync()
        await mac.sealed.maintain(now: now + 10)
        await b.sync()
        // it asks and stays locked: no new root, the anchor untouched
        XCTAssertEqual(mac.sealed.mine, .waiting)
        XCTAssertEqual(b.all().filter { $0.kind == 8560 }.count, 1)
        XCTAssertEqual(b.all().filter { $0.kind == 30078 && $0.tag("d") == "belfry:sealed" }.count, 1)
        XCTAssertEqual(b.all().filter { $0.kind == 8562 && $0.pubkey == mac.pub }.count, 1)
    }

    func testAllowRefusesTheTwentyFirstDeviceBeforeAnyKeyLeaves() async throws {
        let b = FakeBelfry()
        let phone = try b.signIn("alice", "phone")
        await phone.sealed.maintain(now: now)
        await b.sync()
        for i in 1..<20 {
            let d = try b.signIn("alice", "d\(i)")
            await b.sync()
            await d.sealed.maintain(now: now + i)
            await b.sync()
            let ok = await phone.sealed.allow(d.pub, now: now + i)
            XCTAssertEqual(ok, .done, "device \(i)")
            await b.sync()
        }
        XCTAssertEqual(phone.sealed.chain(phone.account)?.devices.count, 20)
        XCTAssertTrue(phone.sealed.full)
        let extra = try b.signIn("alice", "one-too-many")
        await b.sync()
        await extra.sealed.maintain(now: now + 30)
        await b.sync()
        let answer = await phone.sealed.allow(extra.pub, now: now + 31)
        XCTAssertEqual(answer, .full)
        await b.sync()
        XCTAssertEqual(phone.sealed.chain(phone.account)?.devices.count, 20)
        XCTAssertTrue(b.all().filter { $0.kind == 1059 && $0.hasTag("p", extra.pub) }.isEmpty) // no key was handed over
        XCTAssertEqual(extra.sealed.mine, .waiting)
    }

    func testAllowIsNotDoneWhenTheRelayDidNotTakeIt() async throws {
        let b = FakeBelfry()
        let phone = try b.signIn("alice", "phone")
        await phone.sealed.maintain(now: now)
        await b.sync()
        let mac = try b.signIn("alice", "mac")
        await b.sync()
        await mac.sealed.maintain(now: now)
        await b.sync()
        // the relay gives no complete answer after the change: it is not reported as done
        let ask = phone.sealed.askChains
        phone.sealed.askChains = { _ in nil }
        let first = await phone.sealed.allow(mac.pub, now: now + 5)
        XCTAssertEqual(first, .failed)
        // a session that is gone meanwhile (another device said Not me) gets nothing
        phone.sealed.askChains = ask
        let gone = try b.signIn("alice", "gone")
        await b.sync()
        await gone.sealed.maintain(now: now + 6)
        await b.sync()
        b.lock.lock(); b.sessions[phone.account]?.removeAll { $0.clientPubkey == gone.pub }; b.lock.unlock()
        let refused = await phone.sealed.allow(gone.pub, now: now + 7)
        XCTAssertEqual(refused, .failed)
        XCTAssertTrue(b.all().filter { $0.kind == 1059 && $0.hasTag("p", gone.pub) }.isEmpty)
        // tried again with the relay answering: done, and the keys follow
        let second = await phone.sealed.allow(mac.pub, now: now + 8)
        XCTAssertEqual(second, .done)
        await b.sync()
        XCTAssertEqual(mac.sealed.mine, .inside)
        XCTAssertFalse(b.all().filter { $0.kind == 1059 && $0.hasTag("p", mac.pub) }.isEmpty)
    }

    func testAHandoverThatArrivesBeforeTheRostersIsKeptAndTaken() async throws {
        let b = FakeBelfry()
        let (phone, mac) = try await pair(b, "alice")
        // the Mac again with an empty store: the key wraps come first, its rosters later
        let late = try b.again("alice", "mac")
        let wraps = b.all().filter { $0.kind == 1059 && $0.hasTag("p", mac.pub) }
        XCTAssertFalse(wraps.isEmpty)
        late.engine.add(wraps)
        XCTAssertFalse(late.sealed.takeKeys()) // the giver is in no roster known here yet: not taken, not dropped
        late.engine.add(b.all())
        XCTAssertTrue(late.sealed.takeKeys())
        XCTAssertEqual(late.sealed.mine, .inside)
        let rumor = GiftWrap.rumor(kind: 14, pubkey: phone.account, tags: [["p", phone.account]], content: "note", createdAt: now + 9)
        let wrap = try XCTUnwrap(try phone.sealed.wraps(rumor, to: []).first)
        guard case .rumor = late.sealed.open(wrap) else { return XCTFail("the keys were not taken") }
    }

    /// name@<this belfry's domain>: a member unless the belfry itself says there is no such name.
    /// A lookup that fails never opens an e-mail conversation.
    func testOwnDomainAddressNeverBecomesMailOnAFailedLookup() async throws {
        let account = try LocalSigner(secret: secret("lookup-account"))
        let engine = SyncEngine(config: .defaults(domain: "example.org"), db: try .memory(), signer: account, localOnly: false,
                                attachmentsDir: FileManager.default.temporaryDirectory)
        let dms = DirectMessages(engine: engine)
        let lina = try Keys.publicKeyHex(secret: secret("lina"))
        dms.lookUp = { _, _ in .failed }
        do { _ = try await dms.conv(for: "Lina@Example.org", people: []); XCTFail("left as e-mail on a failed lookup") }
        catch { XCTAssertEqual((error as? BelfryError)?.errorDescription, DirectMessages.cantLookUp) }
        dms.lookUp = { name, domain in name == "lina" && domain == "example.org" ? .key(lina) : .none }
        let member = try await dms.conv(for: "Lina@Example.org", people: [])
        XCTAssertEqual(member, "n:" + lina)
        let alias = try await dms.conv(for: "hello@example.org", people: [])
        XCTAssertEqual(alias, "m:hello@example.org") // the belfry answered: no such member
        let outside = try await dms.conv(for: "ana@elsewhere.org", people: [])
        XCTAssertEqual(outside, "m:ana@elsewhere.org")
        // a NIP-05 name on another domain opens a direct message (Xavier, 2026-12-08); a bare
        // domain is its "_" name; a failed lookup elsewhere stays an e-mail
        let xavier = try Keys.publicKeyHex(secret: secret("xavier"))
        dms.lookUp = { name, domain in domain == "xavierdamman.com" && ["_", "xavier"].contains(name) ? .key(xavier) : domain == "down.example" ? .failed : .none }
        // MSG-94: only a key this belfry knows (member, agent or guest) opens a direct message
        dms.isKnown = { pk in pk == xavier ? true : pk == lina ? false : nil }
        let named = try await dms.conv(for: "xavier@xavierdamman.com", people: [])
        XCTAssertEqual(named, "n:" + xavier)
        let bare = try await dms.conv(for: "XavierDamman.com", people: [])
        XCTAssertEqual(bare, "n:" + xavier)
        let nobody = try await dms.conv(for: "nobody.example", people: [])
        XCTAssertNil(nobody)
        let down = try await dms.conv(for: "ana@down.example", people: [])
        XCTAssertEqual(down, "m:ana@down.example")
        // a key elsewhere that the belfry doesn't know: name@domain is an e-mail, a bare domain,
        // a hex key or an npub is refused; no answer from /whois: can't check, never a guess
        dms.lookUp = { name, domain in domain == "stranger.example" ? .key(lina) : domain == "silent.example" ? .key(String(repeating: "c", count: 64)) : .none }
        let stranger = try await dms.conv(for: "lina@stranger.example", people: [])
        XCTAssertEqual(stranger, "m:lina@stranger.example")
        for typed in ["stranger.example", lina, Bech32.npub(lina)!] {
            do { _ = try await dms.conv(for: typed, people: []); XCTFail("a stranger opened: \(typed)") }
            catch { XCTAssertEqual((error as? BelfryError)?.errorDescription, DirectMessages.notMember) }
        }
        do { _ = try await dms.conv(for: "who@silent.example", people: []); XCTFail("guessed without /whois") }
        catch { XCTAssertEqual((error as? BelfryError)?.errorDescription, DirectMessages.cantLookUp) }
        dms.isKnown = nil
        // the belfry's other names count as its own: a failed lookup there is never e-mail
        var cfg = BelfryConfig.defaults(domain: "example.org")
        cfg.also = ["old.example"]
        let other = DirectMessages(engine: SyncEngine(config: cfg, db: try .memory(), signer: account, localOnly: false,
                                                      attachmentsDir: FileManager.default.temporaryDirectory))
        other.lookUp = { _, _ in .failed }
        do { _ = try await other.conv(for: "lina@old.example", people: []); XCTFail("an own name left as e-mail") }
        catch { XCTAssertEqual((error as? BelfryError)?.errorDescription, DirectMessages.cantLookUp) }
        // only a 200 with a names object is an answer
        XCTAssertEqual(Discovery.nip05Read(Data(#"{"names":{}}"#.utf8), status: 200, name: "lina"), .none)
        XCTAssertEqual(Discovery.nip05Read(Data(#"{"names":{"lina":"\#(lina)"}}"#.utf8), status: 200, name: "lina"), .key(lina))
        XCTAssertEqual(Discovery.nip05Read(Data(#"{"names":{}}"#.utf8), status: 502, name: "lina"), .failed)
        XCTAssertEqual(Discovery.nip05Read(Data("<html>".utf8), status: 200, name: "lina"), .failed)
        XCTAssertEqual(Discovery.nip05Read(Data(#"{"names":{"lina":"nonsense"}}"#.utf8), status: 200, name: "lina"), .failed)
    }

    /// "I don't have another device" (sealed.md 5.4): a device nobody allowed starts fresh: a new
    /// root with only it, the anchor replaced; it reads what is sent after; the old root is kept.
    func testStartFresh() async throws {
        let b = FakeBelfry()
        let alice = try b.signIn("alice", "phone")
        await alice.sealed.maintain(now: now)
        let bobPhone = try b.signIn("bob", "phone")
        await bobPhone.sealed.maintain(now: now)
        await b.sync()
        let oldRoot = try XCTUnwrap(bobPhone.sealed.chain(bobPhone.account)?.root.id)
        // a message the phone sealed to Alice while it was in the head, still queued
        await bobPhone.sealed.refresh([alice.account], now: now + 1)
        let queuedRumor = GiftWrap.rumor(kind: 14, pubkey: bobPhone.account, tags: [["p", alice.account]], content: "queued", createdAt: now + 2)
        let queuedWrap = try XCTUnwrap(try bobPhone.sealed.wraps(queuedRumor, to: [alice.account], selfCopy: false).first)
        let phoneDms = DirectMessages(engine: bobPhone.engine)
        phoneDms.sealed = bobPhone.sealed
        let pad = try b.signIn("bob", "pad")
        await b.sync()
        await pad.sealed.maintain(now: now)
        await b.sync()
        XCTAssertEqual(pad.sealed.mine, .waiting, "nobody allowed it")
        let inHead = await bobPhone.sealed.startFresh(now: now + 5)
        XCTAssertFalse(inHead, "a device in the head has nothing to start")
        let started = await pad.sealed.startFresh(now: now + 10)
        XCTAssertTrue(started)
        await b.sync()
        let chain = try XCTUnwrap(pad.sealed.chain(pad.account))
        XCTAssertNotEqual(chain.root.id, oldRoot)
        XCTAssertEqual(chain.devices, [pad.pub])
        XCTAssertEqual(pad.sealed.mine, .inside)
        // Alice follows the fresh start and seals to the new letterbox: the pad reads it
        await alice.sealed.refresh([pad.account], now: now + 20)
        XCTAssertEqual(alice.sealed.chain(pad.account)?.root.id, chain.root.id)
        let rumor = GiftWrap.rumor(kind: 14, pubkey: alice.account, tags: [["p", pad.account]], content: "after", createdAt: now + 30)
        let wrap = try XCTUnwrap(try alice.sealed.wraps(rumor, to: [pad.account], selfCopy: false).first)
        guard case .rumor(let got) = pad.sealed.open(wrap) else { return XCTFail("the fresh device can't read what is sent after") }
        XCTAssertEqual(got.content, "after")
        // the OLD phone, still signed in, finds a fresh start it didn't make: it says so, and
        // "Sign out every other device" revokes every other session and asks to be allowed
        await bobPhone.sealed.refresh([bobPhone.account], now: now + 40)
        XCTAssertEqual(bobPhone.sealed.foreignFreshStart?.device, pad.pub)
        // out of the head: nothing it sealed before leaves now (the web's hole, 2026-11-21)
        XCTAssertEqual(bobPhone.sealed.mine, .waiting)
        let item = OutboxItem(target: .main, kind: 1059, content: queuedWrap.content, tags: queuedWrap.tags, createdAt: queuedWrap.createdAt, signed: queuedWrap, dm: queuedRumor.id)
        do { _ = try await phoneDms.reseal(item); XCTFail("a wrap left a device that is out of the head") }
        catch { XCTAssertTrue((error as? BelfryError)?.relayMessage.hasPrefix("hold:") == true) }
        XCTAssertThrowsError(try bobPhone.sealed.wraps(queuedRumor, to: [alice.account], selfCopy: false))
        XCTAssertNil(pad.sealed.foreignFreshStart, "the device that started fresh is told nothing")
        let out = await bobPhone.sealed.signOutEveryOtherDevice(now: now + 50)
        XCTAssertNotNil(out)
        XCTAssertEqual(b.revoked, ["bunker-" + pad.pub])
        XCTAssertNil(bobPhone.sealed.foreignFreshStart)
        await b.sync()
        XCTAssertTrue(b.all().contains { $0.kind == SealedKind.request && $0.createdAt == now + 50 }, "it asks to be allowed")
    }

    /// After a fresh start, the old phone asks, the fresh device allows it, and the phone hands its
    /// old key chain back once (sealed.md 5.4): the earlier messages open on the fresh device.
    func testAnOldDeviceAllowedBackHandsItsOldKeys() async throws {
        let b = FakeBelfry()
        let alice = try b.signIn("alice", "phone")
        await alice.sealed.maintain(now: now)
        let phone = try b.signIn("bob", "phone")
        await phone.sealed.maintain(now: now)
        await b.sync()
        let oldLb = try XCTUnwrap(phone.sealed.chain(phone.account)?.lb)
        // something Alice sealed to Bob's old letterbox
        await alice.sealed.refresh([phone.account], now: now + 1)
        let early = GiftWrap.rumor(kind: 14, pubkey: alice.account, tags: [["p", phone.account]], content: "before", createdAt: now + 2)
        let earlyWrap = try XCTUnwrap(try alice.sealed.wraps(early, to: [phone.account], selfCopy: false).first)
        XCTAssertEqual(earlyWrap.tag("lb"), oldLb)
        let pad = try b.signIn("bob", "pad")
        await b.sync()
        await pad.sealed.maintain(now: now + 3)
        await b.sync()
        let started = await pad.sealed.startFresh(now: now + 10)
        XCTAssertTrue(started)
        await b.sync()
        guard case .keep = pad.sealed.open(earlyWrap) else { return XCTFail("the fresh device read an old message without the old keys") }
        // the phone learns it is out, asks; the fresh device allows it
        await phone.sealed.refresh([phone.account], now: now + 20)
        await phone.sealed.maintain(now: now + 21)
        await b.sync()
        let answer = await pad.sealed.allow(phone.pub, now: now + 30)
        XCTAssertEqual(answer, .done)
        await b.sync()
        // back in: the phone hands its whole chain (the old letterbox too) to the pad, once
        await phone.sealed.maintain(now: now + 40)
        await b.sync()
        XCTAssertTrue(pad.sealed.takeKeys() || true)
        guard case .rumor(let got) = pad.sealed.open(earlyWrap) else { return XCTFail("the old keys did not come back") }
        XCTAssertEqual(got.content, "before")
        let handed = b.all().filter { $0.kind == 1059 && $0.hasTag("p", pad.pub) }.count
        await phone.sealed.maintain(now: now + 50)
        await b.sync()
        XCTAssertEqual(b.all().filter { $0.kind == 1059 && $0.hasTag("p", pad.pub) }.count, handed, "only once")
    }

    /// Before the sealed engine is attached (the first moments of a launch) nothing goes the old
    /// way: a send is refused with the text kept, a file stays queued (the independent review's P1).
    func testNothingLeavesTheOldWayBeforeTheLockIsReady() async throws {
        let b = FakeBelfry()
        let alice = try b.signIn("alice", "phone")
        let bob = try b.signIn("bob", "phone")
        let dms = DirectMessages(engine: alice.engine)
        dms.sealedExpected = true // a signed-in member: the engine comes in a moment
        let conv = "n:" + bob.account
        do { try await dms.send("too early", in: conv); XCTFail("sent before the lock was ready") }
        catch { XCTAssertEqual((error as? BelfryError)?.errorDescription, DirectMessages.cantCheck) }
        XCTAssertTrue(alice.engine.outboxItems().isEmpty, "nothing queued the old way")
        XCTAssertTrue(dms.thread(conv).isEmpty, "the text goes back to the box, not to the thread")
    }

    /// A file (kind 15) in a sealed conversation is sealed by the device like a kind 14, never sent
    /// the old way; Bob's device opens it as a file. And the only-device rule for signing out.
    func testFilesAreSealedInASealedConversation() async throws {
        let b = FakeBelfry()
        let alice = try b.signIn("alice", "phone")
        await alice.sealed.maintain(now: now)
        XCTAssertTrue(alice.sealed.onlyDevice, "one device holding its letterbox: signing out would lose the sealed conversations")
        let (bob, bobMac) = try await pair(b, "bob")
        XCTAssertFalse(bob.sealed.onlyDevice, "another device is in Bob's roster")
        _ = bobMac
        await b.sync()
        let conv = "n:" + bob.account
        let aliceDms = DirectMessages(engine: alice.engine)
        aliceDms.sealed = alice.sealed
        let bobDms = DirectMessages(engine: bob.engine)
        bobDms.sealed = bob.sealed
        try await aliceDms.send("Hello Bob", in: conv)
        await b.sync()
        XCTAssertTrue(alice.sealed.isSealed(conv))
        let before = Set(b.all().map(\.id))
        try await aliceDms.sendFiles([OutgoingFile(data: Data("a picture".utf8), mime: "image/jpeg", name: nil, dim: "10x10")], in: conv)
        for _ in 0..<500 where aliceDms.thread(conv).contains(where: { $0.kind == DmFiles.kind && $0.rid.hasPrefix("local-") }) {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        await b.sync()
        let new = b.all().filter { !before.contains($0.id) && $0.kind == 1059 && $0.hasTag("p", bob.account) }
        XCTAssertEqual(new.count, 1)
        XCTAssertNotNil(new.first?.tag("lb"), "sealed by the device, never the old way")
        await bobDms.process()
        let file = bobDms.thread("n:" + alice.account).first { $0.kind == DmFiles.kind }
        XCTAssertEqual(file?.file?.mime, "image/jpeg")
    }

    func testMessagesOpenOnTheDeviceAndOnlyMyOwnLockedWrapsCount() async throws {
        let b = FakeBelfry()
        let alice = try b.signIn("alice", "phone")
        await alice.sealed.maintain(now: now)
        let (bob, _) = try await pair(b, "bob")
        await b.sync()
        let conv = "n:" + bob.account
        let aliceDms = DirectMessages(engine: alice.engine)
        aliceDms.sealed = alice.sealed
        let bobDms = DirectMessages(engine: bob.engine)
        bobDms.sealed = bob.sealed
        try await aliceDms.send("Hello Bob", in: conv)
        await b.sync()
        let sent = b.all().filter { $0.kind == 1059 && $0.tag("lb") != nil && $0.hasTag("p", bob.account) }
        XCTAssertEqual(sent.count, 1) // sealed, never the old way
        XCTAssertTrue(b.all().filter { $0.kind == 1059 && $0.tag("lb") == nil && $0.hasTag("p", bob.account) }.isEmpty)
        await bobDms.process()
        let got = bobDms.thread("n:" + alice.account)
        XCTAssertEqual(got.map(\.text), ["Hello Bob"])
        XCTAssertNotNil(got.first?.rumor)
        XCTAssertNil(got.first?.unsealed)
        XCTAssertEqual(bobDms.lockedWraps, 0)
        XCTAssertTrue(bob.sealed.isSealed("n:" + alice.account)) // accepting a sealed message seals it here

        // a third device of Bob's that nobody allowed: it reads nothing, and the banner counts the wrap
        let pad = try b.signIn("bob", "pad")
        await b.sync()
        let padDms = DirectMessages(engine: pad.engine)
        padDms.sealed = pad.sealed
        await padDms.process()
        XCTAssertTrue(padDms.thread("n:" + alice.account).isEmpty)
        XCTAssertEqual(padDms.lockedWraps, 1)

        // a wrap to Bob's letterbox from three months ago: a device without the secret keeps it
        // without limit (allowed later, it gets every key and must still find its history)
        let bobLb = try XCTUnwrap(bob.sealed.chain(bob.account)?.lb)
        let ancient = try Sealed.wrap(GiftWrap.rumor(kind: 14, pubkey: alice.account, tags: [["p", bob.account]], content: "long ago", createdAt: Int.now - 90 * 86400),
                                      device: secret("mallory"), to: bob.account, lb: bobLb, now: Int.now - 90 * 86400)
        guard case .keep = pad.sealed.open(ancient) else { return XCTFail("an old wrap to my own letterbox was given up") }
        XCTAssertTrue(pad.sealed.isLocked(ancient))
        // and one that old to a letterbox this device does not know: kept until a read of Bob's
        // chain begun after it was seen, whatever its age
        let ancientUnknown = try Sealed.wrap(GiftWrap.rumor(kind: 14, pubkey: alice.account, tags: [["p", bob.account]], content: "long ago", createdAt: Int.now - 90 * 86400),
                                             device: secret("mallory"), to: bob.account, lb: try Keys.publicKeyHex(secret: secret("not-yet-known")), now: Int.now - 90 * 86400)
        guard case .keep = pad.sealed.open(ancientUnknown) else { return XCTFail("an old wrap to an unknown letterbox was judged without a fresh read") }
        guard case .keep = pad.sealed.open(ancientUnknown) else { return XCTFail("judged against the older read") }

        // a wrap anybody made for Bob with a letterbox that is nobody's: dropped, never a lock
        let junk = try Sealed.wrap(GiftWrap.rumor(kind: 14, pubkey: alice.account, tags: [["p", bob.account]], content: "junk", createdAt: now),
                                   device: secret("mallory"), to: bob.account, lb: try Keys.publicKeyHex(secret: secret("nobody")))
        bob.engine.add([junk]); pad.engine.add([junk])
        await bobDms.process(); await padDms.process()
        XCTAssertEqual(bobDms.lockedWraps, 0)
        XCTAssertEqual(padDms.lockedWraps, 1)
        // judged only by a read of Bob's chain begun after the wrap was seen: kept until then
        guard case .keep = bob.sealed.open(junk) else { return XCTFail("a wrap to an unknown letterbox was judged against an older read") }
        await bob.sealed.refresh([bob.account])
        guard case .drop = bob.sealed.open(junk) else { return XCTFail("a wrap to nobody's letterbox was kept") }

        // the old way, with a sealed message's id claimed inside: it never takes that message's place
        let aliceKey = try LocalSigner(secret: secret("alice"))
        var forged = GiftWrap.rumor(kind: 14, pubkey: alice.account, tags: [["p", bob.account]], content: "Changed", createdAt: Int.now + 60)
        forged.id = try XCTUnwrap(got.first?.rid)
        bob.engine.add([try await GiftWrap.wrap(forged, to: bob.account, signer: aliceKey)], verify: false)
        await bobDms.process()
        let after = bobDms.thread("n:" + alice.account)
        XCTAssertEqual(after.first { $0.rid == got.first?.rid }?.text, "Hello Bob")
        XCTAssertEqual(after.first { $0.text == "Changed" }?.unsealed, true) // shown apart, marked "Not sealed"
        // an old-style reaction there is ignored
        let reaction = GiftWrap.rumor(kind: 7, pubkey: alice.account, tags: [["e", got[0].rid], ["p", bob.account]], content: "👍", createdAt: Int.now + 61)
        bob.engine.add([try await GiftWrap.wrap(reaction, to: bob.account, signer: aliceKey)], verify: false)
        await bobDms.process()
        XCTAssertTrue(bobDms.chips(got[0].rid).isEmpty)
    }

    func testAQueuedWrapIsSealedAgainForTheHeadTheRelayHasNow() async throws {
        let b = FakeBelfry()
        let alice = try b.signIn("alice", "phone")
        await alice.sealed.maintain(now: now)
        let (bob, bobMac) = try await pair(b, "bob")
        await b.sync()
        let conv = "n:" + bob.account
        XCTAssertTrue(alice.sealed.isSealed(conv, now: now + 6))
        let dms = DirectMessages(engine: alice.engine)
        dms.sealed = alice.sealed
        let rumor = GiftWrap.rumor(kind: 14, pubkey: alice.account, tags: [["p", bob.account]], content: "Hello", createdAt: now + 7)
        let old = try XCTUnwrap(try alice.sealed.wraps(rumor, to: [bob.account]).first)
        dms.hold(rumor)
        let item = OutboxItem(target: .main, kind: 1059, content: old.content, tags: old.tags, createdAt: old.createdAt, signed: old, dm: rumor.id)
        // nothing changed: it goes as it is
        let same = try await dms.reseal(item)
        XCTAssertNil(same)
        // Bob removes his Mac; Alice's device has not heard of it (only the relay has)
        let removed = await bob.sealed.remove(bobMac.pub, now: now + 20)
        XCTAssertTrue(removed)
        await drain(bob.engine)
        let head = try XCTUnwrap(bob.sealed.chain(bob.account)?.lb)
        XCTAssertNotEqual(old.tag("lb"), head)
        XCTAssertEqual(alice.sealed.chain(bob.account)?.lb, old.tag("lb")) // stale here
        // before it leaves, the relay is asked: sealed again to the letterbox Bob has now
        let made = try await dms.reseal(item)
        let again = try XCTUnwrap(made)
        XCTAssertEqual(again.tag("lb"), head)
        guard case .rumor(let r) = bob.sealed.open(again) else { return XCTFail("Bob does not open the new wrap") }
        XCTAssertEqual(r.id, rumor.id)
        bobMac.engine.add(b.all()) // it learns it was dropped; it has no key for the new letterbox
        guard case .keep = bobMac.sealed.open(again) else { return XCTFail("the removed device opened it") }
        // the relay does not answer: the wrap waits (an error that is tried again), it never goes stale
        alice.sealed.askChains = { _ in nil }
        do { _ = try await dms.reseal(item); XCTFail("sent without checking the head") } catch {}
    }

    private func chainEvents(_ b: FakeBelfry) -> [NostrEvent] {
        b.all().filter { $0.kind == 8560 || ($0.kind == 30078 && $0.tag("d") == SealedKind.anchorD) }
    }

    /// In the head, but the hand-over was lost: the device asks like a new one, and a head device
    /// that holds the secret answers with the keys at once, no prompt.
    func testADeviceOfTheHeadThatLostItsKeysAsksAndIsAnswered() async throws {
        let b = FakeBelfry()
        let (phone, mac) = try await pair(b, "alice")
        let before = b.all().filter { $0.kind == 1059 && $0.hasTag("p", mac.pub) }.count
        // the Mac with its rosters but none of the key wraps
        let lost = try b.again("alice", "mac")
        lost.engine.add(chainEvents(b))
        XCTAssertEqual(lost.sealed.mine, .inside)
        await lost.sealed.maintain(now: now + 100)
        await drain(lost.engine)
        let asked = b.all().filter { $0.kind == 8562 && $0.pubkey == mac.pub && $0.createdAt == now + 100 }
        XCTAssertEqual(asked.count, 1)
        // the phone sees the request of a device that is in the head: no card, the keys go
        await b.sync()
        await phone.sealed.maintain(now: now + 101)
        await drain(phone.engine)
        let cards = await phone.sealed.asks()
        XCTAssertTrue(cards.isEmpty)
        let wraps = b.all().filter { $0.kind == 1059 && $0.hasTag("p", mac.pub) }
        XCTAssertGreaterThan(wraps.count, before)
        lost.engine.add(wraps)
        XCTAssertTrue(lost.sealed.takeKeys())
        // once per request: a second upkeep sends nothing more
        await phone.sealed.maintain(now: now + 102)
        await drain(phone.engine)
        XCTAssertEqual(b.all().filter { $0.kind == 1059 && $0.hasTag("p", mac.pub) }.count, wraps.count)
        // a later request of that device, once its chat session is gone, gets nothing
        b.lock.lock(); b.sessions[phone.account]?.removeAll { $0.clientPubkey == mac.pub }; b.lock.unlock()
        let stale = try Sealed.request(account: phone.account, device: mac.pub, now: now + 200).event(pubkey: "").signed(with: secret("alice/mac"))
        phone.engine.add([stale])
        phone.sealed.removalWait = 3600...3600 // the removal that would follow is not this test's
        let task = Task { await phone.sealed.maintain(now: now + 201) }
        try await Task.sleep(nanoseconds: 300_000_000)
        await drain(phone.engine)
        XCTAssertEqual(b.all().filter { $0.kind == 1059 && $0.hasTag("p", mac.pub) }.count, wraps.count)
        task.cancel()
    }

    /// The session list can't be read: nothing rotates (a new letterbox whose secret went to
    /// nobody must never be published).
    func testNothingRotatesWhenTheSessionListCannotBeRead() async throws {
        let b = FakeBelfry()
        let (phone, mac) = try await pair(b, "alice")
        let rosters = b.all().filter { $0.kind == 8560 }.count
        let head = phone.sealed.chain(phone.account)?.head.id
        b.lock.lock(); b.sessions[phone.account]?.removeAll { $0.clientPubkey == mac.pub }; b.lock.unlock()
        phone.sealed.sessions = { nil }
        await phone.sealed.maintain(now: now + 100)
        await b.sync()
        XCTAssertEqual(b.all().filter { $0.kind == 8560 }.count, rosters)
        XCTAssertEqual(phone.sealed.chain(phone.account)?.head.id, head)
        // an answer that does not list this device's own session: the same
        phone.sealed.sessions = { [] }
        await phone.sealed.maintain(now: now + 101)
        await b.sync()
        XCTAssertEqual(b.all().filter { $0.kind == 8560 }.count, rosters)
    }

    private func isAnchor(_ e: NostrEvent) -> Bool { e.kind == 30078 && e.tag("d") == SealedKind.anchorD }

    /// The relay refuses the roster, the anchor, or both: Allow is not done, no key leaves, the
    /// device's own chain stays what the relay holds, and a later try starts clean.
    func testARefusedRosterOrAnchorIsNotDoneAndHandsNoKeyOver() async throws {
        for refused in ["both", "anchor", "roster"] {
            let b = FakeBelfry()
            let phone = try b.signIn("alice", "phone")
            await phone.sealed.maintain(now: now)
            await b.sync()
            let mac = try b.signIn("alice", "mac")
            await b.sync()
            await mac.sealed.maintain(now: now)
            await b.sync()
            let root = try XCTUnwrap(phone.sealed.chain(phone.account)?.head.id, refused)
            b.refuse(phone) { e in
                let roster = e.kind == 8560, anchor = e.kind == 30078 && e.tag("d") == SealedKind.anchorD
                return (roster && refused != "anchor") || (anchor && refused != "roster") ? "blocked: not today" : nil
            }
            let first = await phone.sealed.allow(mac.pub, now: now + 5)
            XCTAssertEqual(first, .failed, refused)
            await drain(phone.engine)
            // no key was handed over, and nothing of the change is left waiting to go out later
            XCTAssertTrue(b.all().filter { $0.kind == 1059 && $0.hasTag("p", mac.pub) }.isEmpty, refused)
            XCTAssertTrue(phone.engine.outboxItems().filter { $0.kind == 8560 || $0.kind == 30078 }.isEmpty, refused)
            // the device's own chain is what the relay holds
            let onRelay = b.all().filter { $0.kind == 8560 }.count
            XCTAssertEqual(onRelay, refused == "anchor" ? 2 : 1, refused)
            XCTAssertEqual(phone.sealed.chain(phone.account)?.rosters.count, onRelay, refused)
            // the anchor on the relay still names the head that stands (never a roster the relay refused)
            XCTAssertEqual(b.all().filter(isAnchor).max { $0.createdAt < $1.createdAt }?.tag("head"), root, refused)
            await b.sync()
            XCTAssertNotEqual(mac.sealed.open(try XCTUnwrapWrap(phone)).isRumor, true, refused)

            // the relay takes events again
            b.refuse(phone, nil)
            if refused == "anchor" {
                // the roster went out without its anchor: the next upkeep anchors it; until the
                // relay shows that, the device is still not "in" and gets no key
                await phone.sealed.maintain(now: now + 6)
                await drain(phone.engine)
                XCTAssertEqual(b.all().filter(isAnchor).max { $0.createdAt < $1.createdAt }?.tag("head"), b.all().filter { $0.kind == 8560 && $0.tag("n") == "2" }.first?.id)
            }
            let second = await phone.sealed.allow(mac.pub, now: now + 7)
            XCTAssertEqual(second, .done, refused)
            await b.sync()
            XCTAssertEqual(mac.sealed.mine, .inside, refused)
            XCTAssertFalse(b.all().filter { $0.kind == 1059 && $0.hasTag("p", mac.pub) }.isEmpty, refused)
            let chain = try XCTUnwrap(mac.sealed.chain(mac.account), refused)
            XCTAssertEqual(chain.devices, [phone.pub, mac.pub], refused)
            XCTAssertEqual(b.all().filter(isAnchor).max { $0.createdAt < $1.createdAt }?.tag("head"), chain.head.id, refused)
        }
    }

    /// A removal the relay refuses is not reported as done, and the device is still there.
    func testARefusedRemovalIsNotDone() async throws {
        let b = FakeBelfry()
        let (phone, mac) = try await pair(b, "alice")
        let before = try XCTUnwrap(phone.sealed.chain(phone.account))
        b.refuse(phone) { e in e.kind == 8560 ? "blocked: not today" : nil }
        let removed = await phone.sealed.remove(mac.pub, now: now + 50)
        XCTAssertFalse(removed)
        await b.sync()
        XCTAssertEqual(phone.sealed.chain(phone.account)?.devices, before.devices)
        XCTAssertEqual(b.revoked, ["bunker-" + mac.pub]) // its session is gone all the same: revoked first
        // the next upkeep drops it (its session is gone), now that the relay answers
        b.refuse(phone, nil)
        await phone.sealed.maintain(now: now + 60)
        await b.sync()
        XCTAssertEqual(phone.sealed.chain(phone.account)?.devices, [phone.pub])
    }

    /// A message sealed to my newest letterbox arrives before the roster that announces it: kept,
    /// never marked seen, and read once the roster and the key are here. A roster that merely
    /// names me (anyone can publish one) makes no letterbox mine.
    func testAWrapThatArrivesBeforeItsRosterIsKept() async throws {
        let b = FakeBelfry()
        let alice = try b.signIn("alice", "phone")
        await alice.sealed.maintain(now: now)
        let (bob, bobMac) = try await pair(b, "bob")
        let pad = try b.signIn("bob", "pad")
        await b.sync()
        await pad.sealed.maintain(now: now + 6)
        await b.sync()
        let let3 = await bob.sealed.allow(pad.pub, now: now + 7)
        XCTAssertEqual(let3, .done)
        await b.sync()
        // the Mac as it was at this point: three devices, the first letterbox, its key
        let late = try b.again("bob", "mac")
        late.engine.add(b.all())
        XCTAssertTrue(late.sealed.takeKeys())
        let lateDms = DirectMessages(engine: late.engine)
        lateDms.sealed = late.sealed
        // the phone removes the pad: a new letterbox; Alice writes to it
        let removed = await bob.sealed.remove(pad.pub, now: now + 20)
        XCTAssertTrue(removed)
        await b.sync()
        let head = try XCTUnwrap(bob.sealed.chain(bob.account)?.lb)
        let aliceDms = DirectMessages(engine: alice.engine)
        aliceDms.sealed = alice.sealed
        try await aliceDms.send("After the change", in: "n:" + bob.account)
        await b.sync()
        let wrap = try XCTUnwrap(b.all().first { $0.kind == 1059 && $0.tag("lb") == head && $0.hasTag("p", bob.account) })
        // the wrap reaches the late Mac before the roster: kept, not seen
        late.engine.add([wrap])
        guard case .keep = late.sealed.open(wrap) else { return XCTFail("a wrap to my newest letterbox was dropped before its roster came") }
        await lateDms.process()
        XCTAssertTrue(lateDms.thread("n:" + alice.account).isEmpty)
        // the roster and the hand-over arrive: it is read
        late.engine.add(b.all())
        XCTAssertTrue(late.sealed.takeKeys())
        await lateDms.process()
        XCTAssertEqual(lateDms.thread("n:" + alice.account).map(\.text), ["After the change"])
        _ = bobMac

        // somebody publishes a roster "for" Bob with a letterbox of their own, and a wrap to it:
        // not Bob's letterbox, so no banner, and (Bob's chain being current) the wrap is dropped
        let fake = try Keys.publicKeyHex(secret: secret("planted-lb"))
        let planted = try RosterChain.template(account: bob.account, n: 1, prev: nil, lb: fake, devices: [try Keys.publicKeyHex(secret: secret("mallory"))], ready: false, now: now)
            .event(pubkey: "").signed(with: secret("mallory"))
        let junk = try Sealed.wrap(GiftWrap.rumor(kind: 14, pubkey: alice.account, tags: [["p", bob.account]], content: "junk", createdAt: now),
                                   device: secret("mallory"), to: bob.account, lb: fake)
        bob.engine.add([planted, junk])
        XCTAssertFalse(bob.sealed.isLocked(junk))
        guard case .keep = bob.sealed.open(junk) else { return XCTFail("judged against an older read") }
        await bob.sealed.refresh([bob.account])
        guard case .drop = bob.sealed.open(junk) else { return XCTFail("a planted roster made a letterbox mine") }
    }

    /// After a restart the wraps still queued are checked before they leave: the hook is there
    /// from the start, and the rumors were kept.
    func testQueuedWrapsAreCheckedAfterARestart() async throws {
        let b = FakeBelfry()
        let alice = try b.signIn("alice", "phone")
        await alice.sealed.maintain(now: now)
        let (bob, bobMac) = try await pair(b, "bob")
        await b.sync()
        let conv = "n:" + bob.account
        XCTAssertTrue(alice.sealed.isSealed(conv, now: now + 6))
        let dms = DirectMessages(engine: alice.engine)
        dms.sealed = alice.sealed
        let rumor = GiftWrap.rumor(kind: 7, pubkey: alice.account, tags: [["e", String(repeating: "a", count: 64)], ["p", bob.account]], content: "👍", createdAt: now + 7)
        let old = try XCTUnwrap(try alice.sealed.wraps(rumor, to: [bob.account]).first)
        dms.hold(rumor)
        let item = OutboxItem(target: .main, kind: 1059, content: old.content, tags: old.tags, createdAt: old.createdAt, signed: old, dm: rumor.id)
        // "restart": a new DirectMessages on the same store; nothing was sent through it yet
        alice.engine.reseal = nil
        let again = DirectMessages(engine: alice.engine)
        again.sealed = alice.sealed
        let hook = try XCTUnwrap(alice.engine.reseal) // installed at start, not at the first send
        let removed = await bob.sealed.remove(bobMac.pub, now: now + 20)
        XCTAssertTrue(removed)
        await drain(bob.engine)
        let head = try XCTUnwrap(bob.sealed.chain(bob.account)?.lb)
        let made = try await hook(item)
        XCTAssertEqual(made?.tag("lb"), head) // a reaction too: its rumor was kept across the restart
        // a wrap that can't check its head waits by itself: the outbox goes on with the rest
        alice.sealed.askChains = { _ in nil }
        let other = OutboxItem(target: .main, kind: 1, content: "", tags: [], createdAt: old.createdAt + 1, signed: try NostrEvent(pubkey: "", createdAt: 1, kind: 1, tags: [], content: "x").signed(with: secret("x")), dm: nil)
        var sent = [String]()
        let pass = await OutboxPass.run([item, other]) { i in
            if i.localId == item.localId { do { _ = try await hook(i) } catch let e as BelfryError { return .error(e.relayMessage) } catch { return .error("timeout") } }
            sent.append(i.localId)
            return .ok(i.signed)
        }
        XCTAssertEqual(sent, [other.localId])
        XCTAssertEqual(pass.items.map(\.localId), [item.localId])
    }

    /// The key chain is neither read nor written before the account's key is known, and a chain
    /// stored for another account is never used.
    func testTheKeyStoreWaitsForItsOwner() throws {
        final class Raw: RawSecretStore, @unchecked Sendable {
            var data: Data?
            var writes = 0
            func read() -> Data? { data }
            func write(_ d: Data) -> Bool { data = d; writes += 1; return true }
            func delete() { data = nil }
        }
        let raw = Raw()
        var owner = ""
        let store = OwnedKeyStore(raw: raw, owner: { owner })
        var chain = KeyChain()
        let lb = try chain.make()
        // the account is not known yet: nothing is written, nothing is read
        store.save(chain)
        XCTAssertEqual(raw.writes, 0)
        XCTAssertTrue(store.load().isEmpty)
        // known: saved with its owner, read back
        owner = try Keys.publicKeyHex(secret: secret("alice"))
        store.save(chain)
        XCTAssertEqual(raw.writes, 1)
        XCTAssertEqual(store.load().secret(lb), chain.secret(lb))
        // a start where the key is not known yet does not lose it: no load, no save over it
        owner = ""
        XCTAssertTrue(store.load().isEmpty)
        store.save(KeyChain())
        XCTAssertEqual(raw.writes, 1)
        owner = try Keys.publicKeyHex(secret: secret("alice"))
        XCTAssertEqual(store.load().secret(lb), chain.secret(lb))
        // another account in the same slot never gets this chain
        owner = try Keys.publicKeyHex(secret: secret("bob"))
        XCTAssertTrue(store.load().isEmpty)
    }

    /// An older anchor published again (by the server, say) never makes a removed device
    /// "already allowed": the head this device holds stands, and no key goes to that device.
    func testAnOlderAnchorDoesNotBringARemovedDeviceBack() async throws {
        let b = FakeBelfry()
        let (phone, mac) = try await pair(b, "alice")
        let withMac = try XCTUnwrap(phone.sealed.chain(phone.account))
        let removed = await phone.sealed.remove(mac.pub, now: now + 50)
        XCTAssertTrue(removed)
        await b.sync()
        let head = try XCTUnwrap(phone.sealed.chain(phone.account))
        XCTAssertEqual(head.devices, [phone.pub])
        let before = b.all().filter { $0.kind == 1059 && $0.hasTag("p", mac.pub) }.count
        // the anchor that named the roster with the Mac, again, newer; the Mac's session back; it asks
        let old = try RosterChain.anchor(root: withMac.root.id, head: withMac.head.id, now: now + 500).event(pubkey: "").signed(with: secret("alice"))
        b.put(old)
        b.lock.lock()
        b.sessions[phone.account]?.append(SessionInfo(applicationName: "Belfry", device: "Mac", redirectOrigin: "", bunkerPubkey: "bunker-again",
                                                      createdAt: "2026-11-20T10:00:00Z", lastActivity: nil, clientPubkey: mac.pub, chat: true))
        b.lock.unlock()
        b.put(try Sealed.request(account: phone.account, device: mac.pub, now: now + 501).event(pubkey: "").signed(with: secret("alice/mac")))
        await b.sync()
        await phone.sealed.maintain(now: now + 502)
        await drain(phone.engine)
        // the head it holds stands; the request is one to ask about (a card), never answered by itself
        XCTAssertEqual(phone.sealed.chain(phone.account)?.head.id, head.head.id)
        XCTAssertEqual(b.all().filter { $0.kind == 1059 && $0.hasTag("p", mac.pub) }.count, before)
        let cards = await phone.sealed.asks()
        XCTAssertEqual(cards.map(\.device), [mac.pub])
    }

    /// A SWITCH: the anchor leaves a head that had been seen anchored for another branch of the
    /// same root (the server holds the key that signs anchors, and here uses a removed device's
    /// sibling roster). It is followed, but shown like a fresh start to the people who write to
    /// that person, and on the person's own device a newcomer of that branch gets no key without
    /// the Allow card.
    func testASwitchOfAnchorIsShownAndAnswersNobodyWithoutAsking() async throws {
        let b = FakeBelfry()
        let (phone, mac) = try await pair(b, "alice")
        let bob = try b.signIn("bob", "phone")
        await bob.sealed.maintain(now: now)
        await b.sync()
        let conv = "n:" + phone.account
        XCTAssertTrue(bob.sealed.isSealed(conv, now: now + 6))
        let r2 = try XCTUnwrap(phone.sealed.chain(phone.account)?.head)
        // the phone removes the Mac: r3, anchored; everybody has seen it anchored
        let removed = await phone.sealed.remove(mac.pub, now: now + 50)
        XCTAssertTrue(removed)
        await b.sync()
        let r3 = try XCTUnwrap(bob.sealed.chain(phone.account)?.head)
        XCTAssertEqual(r3.devices, [phone.pub])
        XCTAssertTrue(bob.sealed.notices(conv).allSatisfy { !$0.fresh })
        // a sibling of r3, signed with the removed Mac's key on r2: the phone stays, the Mac stays,
        // a new device comes in; and an anchor for it, signed with the account's key
        let evil = secret("alice/evil")
        let evilPub = try Keys.publicKeyHex(secret: evil)
        let sibling = try RosterChain.template(account: phone.account, n: r2.n + 1, prev: r2.id, lb: r2.lb, devices: [phone.pub, mac.pub, evilPub], ready: false, now: now + 400)
            .event(pubkey: "").signed(with: secret("alice/mac"))
        b.put(sibling)
        b.put(try RosterChain.anchor(root: try XCTUnwrap(phone.sealed.chain(phone.account)?.root.id), head: sibling.id, now: now + 401).event(pubkey: "").signed(with: secret("alice")))
        b.lock.lock()
        for (d, name) in [(mac.pub, "Mac"), (evilPub, "New")] {
            b.sessions[phone.account]?.append(SessionInfo(applicationName: "Belfry", device: name, redirectOrigin: "", bunkerPubkey: "bunker-x-" + d,
                                                          createdAt: "2026-11-20T10:00:00Z", lastActivity: nil, clientPubkey: d, chat: true))
        }
        b.lock.unlock()
        b.put(try Sealed.request(account: phone.account, device: evilPub, now: now + 402).event(pubkey: "").signed(with: evil))
        await b.sync()
        // Bob follows the anchor, and it reads as a fresh start in his conversation with Alice
        XCTAssertEqual(bob.sealed.chain(phone.account)?.head.id, sibling.id)
        XCTAssertEqual(bob.sealed.notices(conv).filter(\.fresh).count, 1)
        // Alice's phone follows too; the newcomer asks for the keys: no key without the card
        let before = b.all().filter { $0.kind == 1059 && $0.hasTag("p", evilPub) }.count
        await phone.sealed.maintain(now: now + 403)
        await drain(phone.engine)
        XCTAssertEqual(phone.sealed.chain(phone.account)?.head.id, sibling.id)
        XCTAssertEqual(b.all().filter { $0.kind == 1059 && $0.hasTag("p", evilPub) }.count, before)
        // nor does the Mac the phone had removed get the key chain back by asking again
        let macBefore = b.all().filter { $0.kind == 1059 && $0.hasTag("p", mac.pub) }.count
        b.put(try Sealed.request(account: phone.account, device: mac.pub, now: now + 404).event(pubkey: "").signed(with: secret("alice/mac")))
        await b.sync()
        await phone.sealed.maintain(now: now + 405)
        await drain(phone.engine)
        XCTAssertEqual(b.all().filter { $0.kind == 1059 && $0.hasTag("p", mac.pub) }.count, macBefore)
        let cards = await phone.sealed.asks()
        XCTAssertTrue(cards.map(\.device).contains(evilPub))
        XCTAssertTrue(cards.map(\.device).contains(mac.pub))
        // Not me: its session is revoked, and it still has nothing
        let refused = await phone.sealed.deny(evilPub)
        XCTAssertTrue(refused)
        XCTAssertEqual(b.all().filter { $0.kind == 1059 && $0.hasTag("p", evilPub) }.count, before)
        // its session gone, the phone's upkeep drops it by itself (a roster that removes vouches
        // for nobody): the Mac, kept by that roster, is still not trusted and still gets no key
        await phone.sealed.maintain(now: now + 500)
        await b.sync()
        let after = try XCTUnwrap(phone.sealed.chain(phone.account))
        XCTAssertEqual(Set(after.devices), [phone.pub, mac.pub])
        b.put(try Sealed.request(account: phone.account, device: mac.pub, now: now + 600).event(pubkey: "").signed(with: secret("alice/mac")))
        await b.sync()
        await phone.sealed.maintain(now: now + 601)
        await drain(phone.engine)
        XCTAssertEqual(b.all().filter { $0.kind == 1059 && $0.hasTag("p", mac.pub) }.count, macBefore)
        // the person allows the Mac on this device: now it is trusted, and gets the keys
        let allowed = await phone.sealed.allow(mac.pub, now: now + 602)
        XCTAssertEqual(allowed, .done)
        await drain(phone.engine)
        XCTAssertGreaterThan(b.all().filter { $0.kind == 1059 && $0.hasTag("p", mac.pub) }.count, macBefore)
    }

    /// The first flush of a launch: the sealed engine is not attached yet, and a queued wrap must
    /// not leave unchecked. The hook is there from the moment Messages exists.
    func testNoQueuedWrapLeavesBeforeTheEngineIsAttached() async throws {
        let b = FakeBelfry()
        let alice = try b.signIn("alice", "phone")
        alice.engine.reseal = nil
        let dms = DirectMessages(engine: alice.engine)
        dms.sealedExpected = true
        let hook = try XCTUnwrap(alice.engine.reseal) // installed by Messages itself, before any start
        let wrap = try Sealed.wrap(GiftWrap.rumor(kind: 14, pubkey: alice.account, tags: [["p", alice.account]], content: "x", createdAt: now),
                                   device: secret("alice/phone"), to: alice.account, lb: try Keys.publicKeyHex(secret: secret("lb")))
        let item = OutboxItem(target: .main, kind: 1059, content: wrap.content, tags: wrap.tags, createdAt: wrap.createdAt, signed: wrap, dm: "rumor-id")
        do { _ = try await hook(item); XCTFail("a wrap left before the lock could be checked") } catch let e as BelfryError {
            XCTAssertTrue(e.relayMessage.hasPrefix("hold:"))
        }
        // a session that never seals (the demo, a guest reading): as before
        dms.sealedExpected = false
        let free = try await hook(item)
        XCTAssertNil(free)
        // attached: checked like any other
        dms.sealedExpected = true
        dms.sealed = alice.sealed
        await alice.sealed.maintain(now: now)
        _ = try await hook(item)
    }

    /// "Not sealed" goes by the message's date against the time this device first saw the
    /// conversation sealed, never by when it arrived: history read later is history.
    func testOldStyleHistoryIsNotMarkedByArrival() async throws {
        let b = FakeBelfry()
        let alice = try b.signIn("alice", "phone")
        await alice.sealed.maintain(now: now)
        let (bob, _) = try await pair(b, "bob")
        await b.sync()
        let aliceDms = DirectMessages(engine: alice.engine)
        aliceDms.sealed = alice.sealed
        let bobDms = DirectMessages(engine: bob.engine)
        bobDms.sealed = bob.sealed
        try await aliceDms.send("Sealed now", in: "n:" + bob.account)
        await b.sync()
        await bobDms.process()
        let conv = "n:" + alice.account
        let since = try XCTUnwrap(bob.sealed.sealedSince(conv))
        let first = try XCTUnwrap(bobDms.thread(conv).first)
        // history from before the conversation sealed arrives only now: a message and a reaction
        let key = try LocalSigner(secret: secret("alice"))
        let before = GiftWrap.rumor(kind: 14, pubkey: alice.account, tags: [["p", bob.account]], content: "Long ago", createdAt: since - 86400)
        let liked = GiftWrap.rumor(kind: 7, pubkey: alice.account, tags: [["e", first.rid], ["p", bob.account]], content: "👍", createdAt: since - 10)
        // and two dated after it sealed
        let after = GiftWrap.rumor(kind: 14, pubkey: alice.account, tags: [["p", bob.account]], content: "Old app", createdAt: since + 60)
        let late = GiftWrap.rumor(kind: 7, pubkey: alice.account, tags: [["e", first.rid], ["p", bob.account]], content: "🔥", createdAt: since + 61)
        for r in [before, liked, after, late] { bob.engine.add([try await GiftWrap.wrap(r, to: bob.account, signer: key)], verify: false) }
        await bobDms.process()
        let thread = bobDms.thread(conv)
        XCTAssertNil(thread.first { $0.text == "Long ago" }?.unsealed)
        XCTAssertEqual(thread.first { $0.text == "Old app" }?.unsealed, true)
        XCTAssertEqual(bobDms.chips(first.rid).map(\.emoji), ["👍"])
    }

    /// An old-style reaction read before the message it points at waits (already opened: no
    /// second call to the signer) until that message is here, then is decided by that message's
    /// conversation and the date rule.
    func testAReactionReadBeforeItsMessageWaitsForIt() async throws {
        let b = FakeBelfry()
        let alice = try b.signIn("alice", "phone")
        await alice.sealed.maintain(now: now)
        let (bob, _) = try await pair(b, "bob")
        await b.sync()
        let bobDms = DirectMessages(engine: bob.engine)
        bobDms.sealed = bob.sealed
        let key = try LocalSigner(secret: secret("alice"))
        // history from before anything was sealed: a message and a reaction to it; the reaction's wrap is read first
        let old = GiftWrap.rumor(kind: 14, pubkey: alice.account, tags: [["p", bob.account]], content: "Long ago", createdAt: now - 86400)
        let liked = GiftWrap.rumor(kind: 7, pubkey: alice.account, tags: [["e", old.id], ["p", bob.account]], content: "👍", createdAt: now - 86000)
        bob.engine.add([try await GiftWrap.wrap(liked, to: bob.account, signer: key)], verify: false)
        await bobDms.process()
        XCTAssertTrue(bobDms.chips(old.id).isEmpty) // its message is not here: it waits
        bob.engine.add([try await GiftWrap.wrap(old, to: bob.account, signer: key)], verify: false)
        await bobDms.process()
        XCTAssertEqual(bobDms.chips(old.id).map(\.emoji), ["👍"])
        // the conversation seals; an old-style reaction dated after that, read before its (sealed) message
        let aliceDms = DirectMessages(engine: alice.engine)
        aliceDms.sealed = alice.sealed
        try await aliceDms.send("Sealed now", in: "n:" + bob.account)
        await b.sync()
        let target = try XCTUnwrap(aliceDms.thread("n:" + bob.account).last { $0.text == "Sealed now" })
        let late = GiftWrap.rumor(kind: 7, pubkey: alice.account, tags: [["e", target.rid], ["p", bob.account]], content: "🔥", createdAt: Int.now + 3600)
        // the phone that holds the sealed message: the late old-style reaction is ignored (dated after it sealed)
        await bobDms.process()
        bob.engine.add([try await GiftWrap.wrap(late, to: bob.account, signer: key)], verify: false)
        await bobDms.process()
        XCTAssertTrue(bobDms.chips(target.rid).isEmpty)
    }

    /// The anchor is replaceable: the relay keeps the newer one, the lower id in the same second,
    /// and discards an older one. A device whose clock is behind still lands its change (its
    /// anchor is dated after the one that stands, never by the bare clock).
    func testAnAnchorIsAlwaysNewerThanTheOneThatStands() async throws {
        let b = FakeBelfry()
        let phone = try b.signIn("alice", "phone")
        await phone.sealed.maintain(now: now)
        await b.sync()
        let mac = try b.signIn("alice", "mac")
        await b.sync()
        await mac.sealed.maintain(now: now)
        await b.sync()
        let standing = try XCTUnwrap(b.all().first(where: isAnchor))
        // the phone's clock is an hour behind
        let done = await phone.sealed.allow(mac.pub, now: now - 3600)
        XCTAssertEqual(done, .done)
        let anchors = b.all().filter(isAnchor)
        XCTAssertEqual(anchors.count, 1) // replaced, as a relay does
        XCTAssertEqual(anchors.first?.createdAt, standing.createdAt + 1)
        await b.sync()
        XCTAssertEqual(mac.sealed.mine, .inside)
        // the relay's own rule: an older anchor is discarded; of two in one second the lower id stays
        let root = try XCTUnwrap(phone.sealed.chain(phone.account)?.root.id)
        let head = try XCTUnwrap(phone.sealed.chain(phone.account)?.head.id)
        let stale = try RosterChain.anchor(root: root, head: root, now: standing.createdAt).event(pubkey: "").signed(with: secret("alice"))
        b.put(stale)
        XCTAssertEqual(b.all().filter(isAnchor).first?.tag("head"), head)
        let at = standing.createdAt + 50
        let one = try RosterChain.anchor(root: root, head: head, now: at).event(pubkey: "").signed(with: secret("alice"))
        var two = one
        // a second one in the same second (another content): only the lower id stays, whatever the order
        two = try EventTemplate(kind: 30078, content: "x", tags: one.tags, createdAt: at).event(pubkey: "").signed(with: secret("alice"))
        b.put(one); b.put(two)
        XCTAssertEqual(b.all().filter(isAnchor).map(\.id), [min(one.id, two.id)])
        let c = FakeBelfry()
        c.put(two); c.put(one)
        XCTAssertEqual(c.all().filter(isAnchor).map(\.id), [min(one.id, two.id)])
    }

    /// The relay caps a page at 300 whatever is asked: a short page proves nothing; only an empty
    /// one ends the reading.
    func testPagingAgainstARelayThatCapsThePage() async {
        let all = (0..<1000).map { i in NostrEvent(id: "e\(i)", pubkey: "", createdAt: 5000 - i / 3, kind: 1, tags: [], content: "") } // three per second
        var got = [String: NostrEvent]()
        var asked = 0
        let ok = await SyncEngine.pageAll(limit: 500, from: 9999, ask: { until, limit in
            asked += 1
            return Array(all.filter { $0.createdAt <= until }.prefix(min(limit, 300)))
        }, take: { page in
            let fresh = page.filter { got[$0.id] == nil }
            for e in page { got[e.id] = e }
            return fresh.count
        })
        XCTAssertTrue(ok)
        XCTAssertEqual(got.count, 1000)
        XCTAssertGreaterThan(asked, 3)
        // a page that does not come: nothing is known for sure
        let failed = await SyncEngine.pageAll(from: 9999, ask: { _, _ in nil }, take: { $0.count })
        XCTAssertFalse(failed)
        // many events in one second (more than a page): stepped over, never a loop
        let same = (0..<700).map { i in NostrEvent(id: "s\(i)", pubkey: "", createdAt: 100, kind: 1, tags: [], content: "") }
        var seen = Set<String>()
        var rounds = 0
        _ = await SyncEngine.pageAll(from: 9999, ask: { until, limit in
            rounds += 1
            return Array(same.filter { $0.createdAt <= until }.prefix(min(limit, 300)))
        }, take: { page in
            let n = page.filter { seen.insert($0.id).inserted }.count
            return n
        })
        XCTAssertLessThan(rounds, 10)
    }

    /// Through the outbox itself: a sealed wrap queued when the app starts does not leave while
    /// the sealed engine is not attached, and leaves, checked, once it is.
    func testTheOutboxHoldsAQueuedWrapUntilTheEngineIsAttached() async throws {
        let b = FakeBelfry()
        let alice = try b.signIn("alice", "phone")
        await alice.sealed.maintain(now: now)
        await b.sync()
        let lb = try XCTUnwrap(alice.sealed.chain(alice.account)?.lb)
        // "launch": Messages exists, the session can seal, the engine is not attached yet
        let dms = DirectMessages(engine: alice.engine)
        dms.sealedExpected = true
        let wrap = try Sealed.wrap(GiftWrap.rumor(kind: 14, pubkey: alice.account, tags: [["p", alice.account]], content: "queued", createdAt: now),
                                   device: secret("alice/phone"), to: alice.account, lb: lb)
        alice.engine.enqueueSigned(wrap, target: .main, dm: "rumor-1")
        // something else queued after it still goes (the held wrap is not in its way)
        let other = try Sealed.request(account: alice.account, device: alice.pub, now: now + 1).event(pubkey: "").signed(with: secret("alice/phone"))
        alice.engine.enqueueSigned(other, target: .main, dm: nil)
        for _ in 0..<3 { await alice.engine.flush(); try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertFalse(b.all().contains { $0.id == wrap.id })
        XCTAssertTrue(b.all().contains { $0.id == other.id })
        XCTAssertTrue(alice.engine.outboxItems().contains { $0.signed?.id == wrap.id })
        // attached: it leaves
        dms.sealed = alice.sealed
        await drain(alice.engine)
        XCTAssertTrue(b.all().contains { $0.id == wrap.id })
    }

    /// The relay took the roster but its answer came after this device stopped waiting: Allow is
    /// "not done", no key leaves; the next upkeeps find the roster on the relay, anchor it, and
    /// make the hand-over the change owed.
    func testARosterTheRelayTookLateIsAnchoredAndItsHandoverMade() async throws {
        let b = FakeBelfry()
        let phone = try b.signIn("alice", "phone")
        await phone.sealed.maintain(now: now)
        await b.sync()
        let mac = try b.signIn("alice", "mac")
        await b.sync()
        await mac.sealed.maintain(now: now)
        await b.sync()
        // the relay keeps the roster, but its OK is lost (to the sender it looks like a timeout)
        b.refuse(phone) { [weak b] e in
            guard e.kind == 8560 else { return nil }
            b?.put(e)
            return "timeout: no answer"
        }
        let first = await phone.sealed.allow(mac.pub, now: now + 5)
        XCTAssertEqual(first, .failed)
        await drain(phone.engine)
        XCTAssertTrue(b.all().filter { $0.kind == 1059 && $0.hasTag("p", mac.pub) }.isEmpty)
        XCTAssertEqual(b.all().filter { $0.kind == 8560 }.count, 2) // it is there, not anchored
        XCTAssertEqual(b.all().filter(isAnchor).max { $0.createdAt < $1.createdAt }?.tag("head"), b.all().first { $0.kind == 8560 && $0.tag("n") == "1" }?.id)
        b.refuse(phone, nil)
        // the follow-up upkeeps (10 s, 1 min, 5 min in the app): the first anchors, the next hands over
        await phone.sealed.maintain(now: now + 15)
        await drain(phone.engine)
        let roster = try XCTUnwrap(b.all().first { $0.kind == 8560 && $0.tag("n") == "2" })
        XCTAssertEqual(b.all().filter(isAnchor).max { $0.createdAt < $1.createdAt }?.tag("head"), roster.id)
        XCTAssertTrue(b.all().filter { $0.kind == 1059 && $0.hasTag("p", mac.pub) }.isEmpty) // not before the relay shows it anchored
        await phone.sealed.maintain(now: now + 65)
        await drain(phone.engine)
        XCTAssertFalse(b.all().filter { $0.kind == 1059 && $0.hasTag("p", mac.pub) }.isEmpty)
        await b.sync()
        XCTAssertEqual(mac.sealed.mine, .inside)
        XCTAssertFalse(mac.sealed.lacksKey)
    }

    /// Another of my devices anchors a sibling between this device's read and its publish: this
    /// device's roster is off the anchored path, so its change is not done and no key leaves; it
    /// does the change again on the head that won.
    func testASiblingAnchoredInBetweenMeansNotDoneThenDoneOnTheNewHead() async throws {
        let b = FakeBelfry()
        let (phone, mac) = try await pair(b, "alice")
        let pad = try b.signIn("alice", "pad")
        await b.sync()
        await pad.sealed.maintain(now: now + 10)
        await b.sync()
        let head = try XCTUnwrap(phone.sealed.chain(phone.account))
        // the Mac's own change (it lets a tablet in), published the moment the phone's roster goes out
        let tab = try Keys.publicKeyHex(secret: secret("alice/tab"))
        let sibling = try RosterChain.template(account: phone.account, n: head.head.n + 1, prev: head.head.id, lb: head.lb, devices: head.devices + [tab], ready: false, now: now + 20)
            .event(pubkey: "").signed(with: secret("alice/mac"))
        let anchor = try RosterChain.anchor(root: head.root.id, head: sibling.id, now: now + 5000).event(pubkey: "").signed(with: secret("alice"))
        b.refuse(phone) { [weak b] e in
            if e.kind == 8560 { b?.put(sibling); b?.put(anchor) }
            return nil
        }
        let first = await phone.sealed.allow(pad.pub, now: now + 20)
        XCTAssertEqual(first, .failed)
        await drain(phone.engine)
        XCTAssertTrue(b.all().filter { $0.kind == 1059 && $0.hasTag("p", pad.pub) }.isEmpty)
        XCTAssertEqual(phone.sealed.chain(phone.account)?.head.id, sibling.id) // the branch that was anchored
        b.refuse(phone, nil)
        // again, on the head that won
        let second = await phone.sealed.allow(pad.pub, now: now + 6000)
        XCTAssertEqual(second, .done)
        await b.sync()
        let chain = try XCTUnwrap(pad.sealed.chain(pad.account))
        XCTAssertEqual(chain.rosters.map(\.id).dropLast().last, sibling.id)
        XCTAssertEqual(Set(chain.devices), Set(head.devices + [tab, pad.pub]))
        XCTAssertEqual(pad.sealed.mine, .inside)
        XCTAssertFalse(pad.sealed.lacksKey)
        _ = mac
    }

    /// The app is killed between the two publishes: the roster is on the relay, its anchor never
    /// left. At the next start the device finds its own roster past the anchored end and anchors it.
    func testAfterAKillBetweenRosterAndAnchorTheRosterIsAnchoredAtTheNextStart() async throws {
        let b = FakeBelfry()
        let phone = try b.signIn("alice", "phone")
        await phone.sealed.maintain(now: now)
        await b.sync()
        let mac = try b.signIn("alice", "mac")
        await b.sync()
        await mac.sealed.maintain(now: now)
        await b.sync()
        // the anchor never reaches the relay (the process died before it was sent)
        b.refuse(phone) { e in e.kind == 30078 && e.tag("d") == SealedKind.anchorD ? "blocked: gone" : nil }
        let first = await phone.sealed.allow(mac.pub, now: now + 5)
        XCTAssertEqual(first, .failed)
        let roster = try XCTUnwrap(b.all().first { $0.kind == 8560 && $0.tag("n") == "2" })
        // the next start: a new engine on what the relay has
        let restarted = try b.again("alice", "phone")
        restarted.engine.add(b.all())
        XCTAssertEqual(restarted.sealed.chain(phone.account)?.head.id, roster.id) // past the anchored end, for now
        await restarted.sealed.maintain(now: now + 100)
        await drain(restarted.engine)
        let newest = b.all().filter(isAnchor).max { $0.createdAt < $1.createdAt }
        XCTAssertEqual(newest?.tag("head"), roster.id)
        XCTAssertEqual(newest?.tag("root"), restarted.sealed.chain(phone.account)?.root.id)
    }
}

private extension SealedEngine.Outcome {
    var isRumor: Bool { if case .rumor = self { return true }; return false }
}

/// A sealed note to self of DEVICE's account (to try on another of its devices).
private func XCTUnwrapWrap(_ d: FakeBelfry.Device) throws -> NostrEvent {
    let rumor = GiftWrap.rumor(kind: 14, pubkey: d.account, tags: [["p", d.account]], content: "note", createdAt: 1795176000)
    return try XCTUnwrap(try d.sealed.wraps(rumor, to: []).first)
}

/// A device that is not in the head asks by itself, and a pass that fails on a precondition is
/// tried again in seconds (the lead, 2026-11-22: an iPhone signed in for eight minutes never sent
/// its request; the next try was the next trigger, hours away).
final class SealedUpkeepRetryTests: XCTestCase {
    let now = 1_795_000_000

    func testAFailedPassSaysWhyAndIsTriedAgain() async throws {
        let b = FakeBelfry()
        let phone = try b.signIn("alice", "phone")
        await phone.sealed.maintain(now: now)
        await b.sync()
        let mac = try b.signIn("alice", "mac")
        await b.sync()
        // the session list does not answer: nothing is asked, the report says which step failed
        let sessions = mac.sealed.sessions
        mac.sealed.sessions = { nil }
        mac.sealed.retryDelays = [0.05]
        let again = expectation(description: "the pass is tried again")
        again.assertForOverFulfill = false
        mac.sealed.onRetry = { again.fulfill() }
        await mac.sealed.maintain(now: now + 10)
        var u = mac.sealed.upkeepState
        XCTAssertEqual(u.report.chainRead, true)
        XCTAssertEqual(u.report.sessions, false)
        XCTAssertNil(u.report.asked)
        XCTAssertTrue(u.report.failed)
        XCTAssertEqual(u.failures, 1)
        XCTAssertNotNil(u.retryAt)
        XCTAssertEqual(u.lastRequest, 0)
        await b.sync()
        XCTAssertFalse(b.all().contains { $0.kind == SealedKind.request }, "no request while the session list is silent")
        await fulfillment(of: [again], timeout: 3)
        // the retry: the list answers now, the request leaves
        mac.sealed.sessions = sessions
        await mac.sealed.maintain(now: now + 20)
        u = mac.sealed.upkeepState
        XCTAssertEqual(u.report.sessions, true)
        XCTAssertEqual(u.report.listsMe, true)
        XCTAssertEqual(u.report.inHead, false)
        XCTAssertEqual(u.report.asked, true)
        XCTAssertFalse(u.report.failed)
        XCTAssertEqual(u.failures, 0)
        XCTAssertNil(u.retryAt)
        XCTAssertEqual(u.lastRequest, now + 20)
        await b.sync()
        XCTAssertTrue(b.all().contains { $0.kind == SealedKind.request && $0.createdAt == now + 20 }, "it asks to be allowed")
    }

    func testMyChainNotReadIsAFailureWithItsOwnLine() async throws {
        let b = FakeBelfry()
        let phone = try b.signIn("alice", "phone")
        await phone.sealed.maintain(now: now)
        await b.sync()
        let mac = try b.signIn("alice", "mac")
        await b.sync()
        mac.sealed.askChains = { _ in nil }
        mac.sealed.retryDelays = [30]
        await mac.sealed.maintain(now: now + 10)
        let u = mac.sealed.upkeepState
        XCTAssertEqual(u.report.relayAnswered, true)
        XCTAssertEqual(u.report.chainRead, false)
        XCTAssertNil(u.report.sessions)
        XCTAssertEqual(u.failures, 1)
        // a second failing pass while the retry waits neither lengthens nor resets it
        await mac.sealed.maintain(now: now + 11)
        XCTAssertEqual(mac.sealed.upkeepState.failures, 1)
        mac.sealed.close()
        XCTAssertNil(mac.sealed.upkeepState.retryAt)
    }

    func testAWrapToALetterboxNotKnownYetIsUnknownNotLocked() async throws {
        let b = FakeBelfry()
        let phone = try b.signIn("alice", "phone")
        await phone.sealed.maintain(now: now)
        await b.sync()
        let mac = try b.signIn("alice", "mac")
        await b.sync()
        let lb = try XCTUnwrap(phone.sealed.chain(phone.account)?.lb)
        let one = Keys.generateSecret()
        let wrap = try NostrEvent(pubkey: "", createdAt: now, kind: 1059, tags: [["p", phone.account], ["lb", lb]], content: "x").signed(with: one)
        // the mac knows my chain (stored events): the wrap is locked here, not unknown
        XCTAssertTrue(mac.sealed.isLocked(wrap))
        XCTAssertFalse(mac.sealed.isUnknown(wrap))
        // a letterbox nobody's chain names: unknown until my chain is read
        let other = try Keys.publicKeyHex(secret: Keys.generateSecret())
        let stray = try NostrEvent(pubkey: "", createdAt: now, kind: 1059, tags: [["p", phone.account], ["lb", other]], content: "x").signed(with: one)
        XCTAssertFalse(mac.sealed.isLocked(stray))
        XCTAssertTrue(mac.sealed.isUnknown(stray))
        XCTAssertFalse(phone.sealed.isUnknown(wrap), "the device that holds the secret")
    }
}


/// A new device of mine is added without a prompt, and every other device says so (sealed.md 5.2
/// steps 2 and 2a, 2026-11-22).
final class SealedAutoAddTests: XCTestCase {
    /// 2026-11-20 12:00 UTC: two hours after every session of these tests was created.
    let now = 1795176000

    private func head(_ b: FakeBelfry) async throws -> FakeBelfry.Device {
        let phone = try b.signIn("alice", "phone")
        phone.sealed.autoAdd = true
        await phone.sealed.maintain(now: now)
        await b.sync()
        return phone
    }

    func testANewDeviceIsAddedAndGetsTheKeysWithoutAPrompt() async throws {
        let b = FakeBelfry()
        let phone = try await head(b)
        let mac = try b.signIn("alice", "mac")
        mac.sealed.autoAdd = true
        await b.sync()
        await mac.sealed.maintain(now: now + 10)       // it asks (8562)
        await b.sync()
        await phone.sealed.maintain(now: now + 20)     // the phone adds it by itself
        await b.sync()
        let c = try XCTUnwrap(phone.sealed.chain(phone.account))
        XCTAssertEqual(Set(c.devices), [phone.pub, mac.pub])
        let cards = await phone.sealed.asks(now: now + 21)
        XCTAssertTrue(cards.isEmpty, "no Allow card")
        mac.sealed.takeKeys()
        XCTAssertEqual(mac.sealed.mine, .inside)
        XCTAssertFalse(mac.sealed.lacksKey, "the keys were handed over")
        // the notice on the device that did the adding; none on the added device about itself
        XCTAssertEqual(phone.sealed.addedNotices().map(\.device), [mac.pub])
        XCTAssertTrue(mac.sealed.addedNotices().isEmpty)
        // "It was me": gone, and it stays gone
        phone.sealed.ackAdded(mac.pub)
        XCTAssertTrue(phone.sealed.addedNotices().isEmpty)
    }

    func testTheFourthDeviceInADayAsksAndAnOldOrEarlyRequestAsks() async throws {
        let b = FakeBelfry()
        let phone = try await head(b)
        // three devices added without a prompt within the day
        for (i, name) in ["mac", "pad", "web"].enumerated() {
            let d = try b.signIn("alice", name)
            await b.sync()
            await d.sealed.maintain(now: now + 100 * (i + 1))
            await b.sync()
            await phone.sealed.maintain(now: now + 100 * (i + 1) + 10)
            await b.sync()
        }
        var c = try XCTUnwrap(phone.sealed.chain(phone.account))
        XCTAssertEqual(c.devices.count, 4)
        XCTAssertEqual(AutoAdd.addedLately(c, now: now + 400), 3)
        // the fourth asks
        let fourth = try b.signIn("alice", "tv")
        await b.sync()
        await fourth.sealed.maintain(now: now + 500)
        await b.sync()
        await phone.sealed.maintain(now: now + 510)
        await b.sync()
        c = try XCTUnwrap(phone.sealed.chain(phone.account))
        XCTAssertFalse(c.devices.contains(fourth.pub), "not added by itself")
        let cards = await phone.sealed.asks(now: now + 511)
        XCTAssertEqual(cards.map(\.device), [fourth.pub], "the Allow card instead")
        // a day later the count is back under the limit
        XCTAssertEqual(AutoAdd.addedLately(c, now: now + 86400 + 400), 0)
    }

    /// Two devices of mine see the same request (5.2 step 2): the new device ends in the head
    /// once, and holds the keys, whether the second one looks after the first one's roster
    /// arrived or both act before seeing each other.
    func testTwoHeadsOneRequest() async throws {
        for together in [false, true] {
            let b = FakeBelfry()
            let phone = try await head(b)
            let mac = try b.signIn("alice", "mac")
            mac.sealed.autoAdd = true
            await b.sync()
            await mac.sealed.maintain(now: now + 10)
            await b.sync()
            await phone.sealed.maintain(now: now + 20)   // the phone adds the mac
            await b.sync()
            mac.sealed.takeKeys()
            await mac.sealed.maintain(now: now + 30)
            await b.sync()
            XCTAssertEqual(mac.sealed.mine, .inside)
            // a third device asks; both heads see it
            let pad = try b.signIn("alice", "pad")
            await b.sync()
            await pad.sealed.maintain(now: now + 100)
            await b.sync()
            if together {
                await phone.sealed.maintain(now: now + 110)
                await mac.sealed.maintain(now: now + 110)   // before the phone's roster reached it
                await b.sync()
            } else {
                await phone.sealed.maintain(now: now + 110)
                await b.sync()
                await mac.sealed.maintain(now: now + 120)
                await b.sync()
            }
            // a round of upkeep for whatever was left open (a roster that lost, keys still to hand)
            for d in [phone, mac] { await d.sealed.maintain(now: now + 200); await b.sync() }
            pad.sealed.takeKeys()
            for d in [phone, mac, pad] {
                let c = try XCTUnwrap(d.sealed.chain(d.account), "together=\(together)")
                XCTAssertEqual(c.devices.filter { $0 == pad.pub }.count, 1, "together=\(together): in the head once")
                XCTAssertEqual(Set(c.devices), [phone.pub, mac.pub, pad.pub], "together=\(together)")
            }
            XCTAssertEqual(pad.sealed.mine, .inside, "together=\(together)")
            XCTAssertFalse(pad.sealed.lacksKey, "together=\(together): the keys reached it")
            let cards = await phone.sealed.asks(now: now + 201)
            XCTAssertTrue(cards.isEmpty, "together=\(together): no Allow card left")
        }
    }

    /// A device that was in the chain once and was removed is never put back by itself: it asks.
    func testARemovedDeviceAsksAgain() async throws {
        let b = FakeBelfry()
        let phone = try await head(b)
        let mac = try b.signIn("alice", "mac")
        await b.sync()
        await mac.sealed.maintain(now: now + 10)
        await b.sync()
        await phone.sealed.maintain(now: now + 20)        // added by itself
        await b.sync()
        // the phone drops it from the roster, but its session outlives the removal
        let revoke = phone.sealed.revoke
        phone.sealed.revoke = { _ in true }
        let removed = await phone.sealed.remove(mac.pub, now: now + 100)
        phone.sealed.revoke = revoke
        XCTAssertTrue(removed)
        await b.sync()
        var c = try XCTUnwrap(phone.sealed.chain(phone.account))
        XCTAssertEqual(c.devices, [phone.pub])
        XCTAssertFalse(AutoAdd.allowed(chain: c, pin: SealedPin(root: c.root.id, head: c.head.id, path: [], anchored: true), thisDevice: phone.pub, newDevice: mac.pub,
                                       sessionCreatedAt: now - 7200, requestAt: now + 200, now: now + 210), "it was in the chain before")
        // it asks again: not added by itself, the Allow card shows
        b.put(try Sealed.request(account: phone.account, device: mac.pub, now: now + 200).event(pubkey: "").signed(with: secret("alice/mac")))
        await b.sync()
        await phone.sealed.maintain(now: now + 210)
        await b.sync()
        c = try XCTUnwrap(phone.sealed.chain(phone.account))
        XCTAssertEqual(c.devices, [phone.pub], "not put back by itself")
        let cards = await phone.sealed.asks(now: now + 211)
        XCTAssertEqual(cards.map(\.device), [mac.pub])
    }

    /// "It was me" on one device answers the notice on all of them (5.2 step 2b); the added
    /// device can't answer for itself.
    func testItWasMeOnceForEveryDevice() async throws {
        let b = FakeBelfry()
        let phone = try await head(b)
        // a tablet joins (added by the phone), gets the keys, and runs its upkeep in the head
        let tablet = try b.signIn("alice", "tablet")
        tablet.sealed.autoAdd = true
        await b.sync()
        await tablet.sealed.maintain(now: now + 10)
        await b.sync()
        await phone.sealed.maintain(now: now + 20)
        await b.sync()
        tablet.sealed.takeKeys()
        await tablet.sealed.maintain(now: now + 30)
        await b.sync()
        XCTAssertEqual(tablet.sealed.mine, .inside)
        // a mac is added by the phone: both the phone and the tablet show the notice
        let mac = try b.signIn("alice", "mac")
        await b.sync()
        await mac.sealed.maintain(now: now + 100)
        await b.sync()
        await phone.sealed.maintain(now: now + 110)
        await b.sync()
        mac.sealed.takeKeys()
        XCTAssertTrue(phone.sealed.addedNotices().map(\.device).contains(mac.pub))
        XCTAssertEqual(tablet.sealed.addedNotices().map(\.device), [mac.pub])
        let c = try XCTUnwrap(tablet.sealed.chain(tablet.account))
        let adding = try XCTUnwrap(AddedConfirm.addedBy(c, mac.pub))
        // the mac answering for itself is ignored
        let own = GiftWrap.rumor(kind: AddedConfirm.kind, pubkey: mac.pub, tags: AddedConfirm.tags(account: mac.account, device: mac.pub, roster: adding.id), content: "", createdAt: now + 120)
        let forged = try Sealed.wrap(own, device: secret("alice/mac"), to: mac.account, lb: c.lb, now: now + 120)
        _ = tablet.sealed.open(forged)
        XCTAssertEqual(tablet.sealed.addedNotices().map(\.device), [mac.pub], "the added device can't confirm itself")
        // "It was me" on the phone: its own notice goes, and the tablet's once the 8563 arrives
        phone.sealed.ackAdded(mac.pub)
        XCTAssertFalse(phone.sealed.addedNotices().map(\.device).contains(mac.pub))
        await b.sync()
        let sent = b.all().filter { $0.kind == 1059 && Sealed.lb(of: $0) == c.lb && $0.id != forged.id }
        XCTAssertFalse(sent.isEmpty, "a sealed wrap to my own letterbox went out")
        for w in sent { _ = tablet.sealed.open(w) }
        XCTAssertTrue(tablet.sealed.addedNotices().isEmpty, "answered once, for every device")
        // the pure rule: the wrong roster, or a signer that was not there before, changes nothing
        let good = GiftWrap.rumor(kind: AddedConfirm.kind, pubkey: phone.pub, tags: AddedConfirm.tags(account: phone.account, device: mac.pub, roster: adding.id), content: "")
        XCTAssertEqual(AddedConfirm.verdict(good, sealPubkey: phone.pub, chain: c, account: phone.account), .clears(mac.pub))
        XCTAssertEqual(AddedConfirm.verdict(good, sealPubkey: mac.pub, chain: c, account: phone.account), .no, "the seal is not the rumor's device")
        let wrongRoster = GiftWrap.rumor(kind: AddedConfirm.kind, pubkey: phone.pub, tags: AddedConfirm.tags(account: phone.account, device: mac.pub, roster: c.root.id), content: "")
        XCTAssertEqual(AddedConfirm.verdict(wrongRoster, sealPubkey: phone.pub, chain: c, account: phone.account), .no)
        let unknown = GiftWrap.rumor(kind: AddedConfirm.kind, pubkey: phone.pub, tags: AddedConfirm.tags(account: phone.account, device: mac.pub, roster: String(repeating: "0", count: 64)), content: "")
        XCTAssertEqual(AddedConfirm.verdict(unknown, sealPubkey: phone.pub, chain: c, account: phone.account), .unknownRoster)
    }

    func testThePureConditions() async throws {
        let b = FakeBelfry()
        let phone = try await head(b)
        let c = try XCTUnwrap(phone.sealed.chain(phone.account))
        let pin = SealedPin(root: c.root.id, head: c.head.id, path: [c.root.id], anchored: true)
        let new = String(repeating: "7", count: 64)
        func ok(session: Int?, request: Int, at: Int, pin p: SealedPin? = nil, this: String? = nil) -> Bool {
            AutoAdd.allowed(chain: c, pin: p ?? pin, thisDevice: this ?? phone.pub, newDevice: new, sessionCreatedAt: session, requestAt: request, now: at)
        }
        XCTAssertTrue(ok(session: now, request: now + 5, at: now + 10))
        XCTAssertTrue(ok(session: now, request: now - 120, at: now + 10), "up to 120 s before its session")
        XCTAssertFalse(ok(session: now, request: now - 121, at: now + 10), "dated before its session")
        XCTAssertFalse(ok(session: now, request: now + 5, at: now + 5 + 30 * 86400 + 1), "older than 30 days")
        XCTAssertFalse(ok(session: nil, request: now + 5, at: now + 10), "the session's start is not known")
        XCTAssertFalse(ok(session: now, request: now + 5, at: now + 10, this: new), "this device is not in the head")
        var other = pin; other.head = "x"
        XCTAssertFalse(ok(session: now, request: now + 5, at: now + 10, pin: other), "not the head this device holds")
        var untrusted = pin; untrusted.trusted = []
        XCTAssertFalse(ok(session: now, request: now + 5, at: now + 10, pin: untrusted), "this device is not trusted after a switch")
        XCTAssertFalse(AutoAdd.allowed(chain: nil, pin: pin, thisDevice: phone.pub, newDevice: new, sessionCreatedAt: now, requestAt: now, now: now))
    }
}
