import XCTest
@testable import BelfryCore

// Somebody signs in on a new device and writes from it before this phone has their new list
// (docs/encrypted.md §28, 2026-12-25): what they write waits, the phone asks for the list itself,
// and it opens when the list comes. Refused only after a read that began after it arrived.

final class EncNewDeviceTests: XCTestCase {
    private func sk(_ n: String) -> Data { Crypto.sha256(Data(("new-device-test:" + n).utf8)) }
    private func pk(_ n: String) -> String { Enc.pub(sk(n)) }
    private let now = Int(Date().timeIntervalSince1970)

    private func list(_ who: String, _ n: Int, _ devices: [String], prev: NostrEvent? = nil, at: Int) throws -> NostrEvent {
        try Enc.signWith(sk("belfry"), kind: Enc.list, createdAt: at,
                         tags: [["p", pk(who)], ["n", "\(n)"]] + (prev.map { [["prev", $0.id]] } ?? []) + devices.map(pk).sorted().map { ["device", $0] }, content: "")
    }

    /// Lina's phone, holding LISTS.
    private func lina(_ lists: [NostrEvent], db: Database? = nil) throws -> (SyncEngine, EncEngine, DirectMessages) {
        var cfg = BelfryConfig.defaults(domain: "example.org")
        cfg.belfryKey = pk("belfry")
        cfg.encryptedFormat = 3
        let e = SyncEngine(config: cfg, db: try db ?? Database.memory(), signer: try LocalSigner(secret: sk("lina")), localOnly: true,
                           attachmentsDir: URL(fileURLWithPath: NSTemporaryDirectory()))
        _ = e.add(lists)
        let enc = EncEngine(engine: e, deviceSecret: sk("lina-phone"))
        let d = DirectMessages(engine: e)
        d.enc = enc
        return (e, enc, d)
    }

    /// Sam writes TEXT to Lina from DEVICE under KEY.
    private func message(_ text: String, from device: String, key: (k: String, K: String), at: Int) throws -> [NostrEvent] {
        let r = Enc.withId(NostrEvent(pubkey: pk("sam"), createdAt: at, kind: 14, tags: [["p", pk("lina")]], content: text))
        return try Enc.peopleMessage(device: sk(device), rumor: r, K: key.K, people: [pk("lina")], me: pk("sam"), fixed: Enc.Fixed(at: at))
    }
    private func envelopes(from device: String, key: (k: String, K: String), sams: NostrEvent, linas: NostrEvent, at: Int) throws -> [NostrEvent] {
        let r = Enc.keyRumor(maker: pk(device), k: key.k, people: [(pk("sam"), sams.id), (pk("lina"), linas.id)], at: at)
        return try Enc.peopleEnvelopes(maker: sk(device), rumor: r, people: [(pk("lina"), [pk("lina-phone")])])
    }

    /// (1) the new device made the key.
    func testAKeyMadeByANewDeviceWaitsForItsList() async throws {
        let l = try list("lina", 1, ["lina-phone"], at: now - 9000), s1 = try list("sam", 1, ["sam-old"], at: now - 8000)
        let s2 = try list("sam", 2, ["sam-old", "sam-new"], prev: s1, at: now - 100)
        let (e, enc, d) = try lina([l, s1])
        let key = Enc.newKey()
        _ = e.add(try envelopes(from: "sam-new", key: key, sams: s2, linas: l, at: now - 50) + message("From my new phone", from: "sam-new", key: key, at: now - 50))
        await d.process()
        await d.process()
        XCTAssertTrue(d.thread("n:" + pk("sam")).isEmpty)
        XCTAssertEqual(d.lockedWraps, 0, "shown as unreadable while it only waits")
        XCTAssertTrue(enc.listsFollowed.contains(pk("sam")), "the phone did not ask for the lists")
        _ = e.add([s2])
        await d.process()
        XCTAssertEqual(d.thread("n:" + pk("sam")).map(\.text), ["From my new phone"])
    }

    /// (3) the new device writes under a key held here; also dated before the newest list held (its
    /// clock is behind, or two lists came close together): that was refused for good.
    func testANewDeviceUnderAKeyHeldWaitsForItsList() async throws {
        for at in [now - 50, now - 200] {
            let l = try list("lina", 1, ["lina-phone"], at: now - 9000), s1 = try list("sam", 1, ["sam-old", "sam-pad"], at: now - 8000)
            let s2 = try list("sam", 2, ["sam-old"], prev: s1, at: now - 150)
            let s3 = try list("sam", 3, ["sam-old", "sam-new"], prev: s2, at: now - 140)
            let (e, enc, d) = try lina([l, s1, s2])
            let key = Enc.newKey()
            _ = e.add(try envelopes(from: "sam-old", key: key, sams: s1, linas: l, at: now - 7000) + message("Hello", from: "sam-old", key: key, at: now - 7000))
            await d.process()
            XCTAssertEqual(d.thread("n:" + pk("sam")).map(\.text), ["Hello"])
            _ = e.add(try message("From my new phone", from: "sam-new", key: key, at: at))
            await d.process()
            await d.process()
            XCTAssertEqual(d.thread("n:" + pk("sam")).count, 1)
            XCTAssertTrue(enc.listsFollowed.contains(pk("sam")), "the phone did not ask for the lists")
            _ = e.add([s3])
            await d.process()
            XCTAssertEqual(d.thread("n:" + pk("sam")).map(\.text).sorted(), ["From my new phone", "Hello"], "dated \(now - at) s ago")
        }
    }

    /// (2) a private group: the key and the message come from a member's new device; I have no
    /// conversation with them, so nothing else asks for their lists.
    func testAGroupKeyMadeByANewDeviceWaitsForItsList() throws {
        let l = try list("lina", 1, ["lina-phone"], at: now - 9000), s1 = try list("sam", 1, ["sam-old"], at: now - 8000)
        let s2 = try list("sam", 2, ["sam-old", "sam-new"], prev: s1, at: now - 100)
        let (e, enc, _) = try lina([l, s1])
        enc.setWorld(EncEngine.World(privateIds: ["g"], members: ["g": [pk("sam"), pk("lina")]]))
        let key = Enc.newKey()
        func signed(_ t: EventTemplate) throws -> NostrEvent { try Enc.signWith(sk("sam"), kind: t.kind, createdAt: t.createdAt, tags: t.tags, content: t.content) }
        let hash = Enc.listsHash([(account: pk("sam"), id: s2.id), (account: pk("lina"), id: l.id)])
        let envs = try Enc.groupEnvelopes(maker: sk("sam-new"), k: key.k, group: "g", devices: [pk("lina-phone"), pk("sam-new")], lists: hash, fixed: Enc.Fixed(at: now - 50)).map(signed)
        let r = NostrEvent(pubkey: pk("sam"), createdAt: now - 50, kind: 9, tags: [["h", "g"]], content: "To the group")
        _ = e.add(try envs + [signed(Enc.groupMessage(device: sk("sam-new"), rumor: r, K: key.K, group: "g", fixed: Enc.Fixed(at: now - 50)))])
        XCTAssertTrue(enc.openGroupMessages().isEmpty)
        XCTAssertTrue(enc.listsFollowed.contains(pk("sam")), "the phone did not ask for the lists")
        _ = e.add([s2])
        XCTAssertEqual(enc.openGroupMessages().map(\.content), ["To the group"])
    }

    /// A device on none of the lists, read whole since the message came: refused.
    func testADeviceOnNoListIsRefusedAfterAFreshRead() async throws {
        let l = try list("lina", 1, ["lina-phone"], at: now - 9000), s1 = try list("sam", 1, ["sam-old"], at: now - 8000)
        let (e, enc, d) = try lina([l, s1])
        let key = Enc.newKey()
        _ = e.add(try envelopes(from: "sam-old", key: key, sams: s1, linas: l, at: now - 7000) + message("Not Sam", from: "stranger", key: key, at: now - 50))
        enc.assumeRead = true // every list counts as read since
        await d.process()
        enc.assumeRead = false
        _ = e.add([try list("sam", 2, ["sam-old", "stranger"], prev: s1, at: now - 100)])
        await d.process()
        XCTAssertTrue(d.thread("n:" + pk("sam")).isEmpty, "it was not refused")
    }

    /// Refused by an older build: judged again once after the update; what it had taken comes once.
    func testWhatWasRefusedBeforeGetsASecondLook() async throws {
        let l = try list("lina", 1, ["lina-phone"], at: now - 9000), s1 = try list("sam", 1, ["sam-old"], at: now - 8000)
        let s2 = try list("sam", 2, ["sam-old", "sam-new"], prev: s1, at: now - 100)
        let db = try Database.memory()
        let key = Enc.newKey()
        let hello = try message("Hello", from: "sam-old", key: key, at: now - 7000), lost = try message("From my new phone", from: "sam-new", key: key, at: now - 50)
        do {
            let (e, enc, d) = try lina([l, s1], db: db)
            _ = e.add(try envelopes(from: "sam-old", key: key, sams: s1, linas: l, at: now - 7000) + hello + lost)
            enc.assumeRead = true // as the older build judged it: an earlier read counted
            await d.process()
            XCTAssertEqual(d.thread("n:" + pk("sam")).map(\.text), ["Hello"])
            _ = e.add([s2])
            await d.process()
            XCTAssertEqual(d.thread("n:" + pk("sam")).map(\.text), ["Hello"], "refused for good, before the update")
        }
        try await Task.sleep(nanoseconds: 1_500_000_000) // what it stored is written
        db.remove("dm-second-look")
        let (_, _, d) = try lina([], db: db)
        await d.process()
        XCTAssertEqual(d.thread("n:" + pk("sam")).map(\.text).sorted(), ["From my new phone", "Hello"])
    }
}
