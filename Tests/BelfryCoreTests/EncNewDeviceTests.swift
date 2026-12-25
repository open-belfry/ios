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
        XCTAssertTrue(enc.listsFollowed.isEmpty, "followed though nothing of theirs waits any more")
    }

    /// A read that ends right after the lists were looked at, and brings the new list: what was judged
    /// by the older lists waits for the next pass, never refused (belfry-android's find).
    func testAReadThatEndsWhileJudgingRefusesNothing() async throws {
        let l = try list("lina", 1, ["lina-phone"], at: now - 9000), s1 = try list("sam", 1, ["sam-old"], at: now - 8000)
        let s2 = try list("sam", 2, ["sam-old", "sam-new"], prev: s1, at: now - 100)
        let (e, enc, _) = try lina([l, s1])
        enc.setWorld(EncEngine.World(privateIds: ["g"], members: ["g": [pk("sam"), pk("lina")]]))
        func signed(_ t: EventTemplate) throws -> NostrEvent { try Enc.signWith(sk("sam"), kind: t.kind, createdAt: t.createdAt, tags: t.tags, content: t.content) }
        // a conversation: the key is held, the message is the new device's
        let key = Enc.newKey()
        _ = e.add(try envelopes(from: "sam-old", key: key, sams: s1, linas: l, at: now - 7000))
        enc.takeEnvelopes()
        let m = try message("From my new phone", from: "sam-new", key: key, at: now - 50)[0]
        _ = e.add([m])
        // a group: the same, under a key the old device made
        let gk = Enc.newKey(), hash = Enc.listsHash([(account: pk("sam"), id: s1.id), (account: pk("lina"), id: l.id)])
        _ = e.add(try Enc.groupEnvelopes(maker: sk("sam-old"), k: gk.k, group: "g", devices: [pk("lina-phone"), pk("sam-old")], lists: hash, fixed: Enc.Fixed(at: now - 7000)).map(signed))
        let r = NostrEvent(pubkey: pk("sam"), createdAt: now - 50, kind: 9, tags: [["h", "g"]], content: "To the group")
        _ = e.add([try signed(Enc.groupMessage(device: sk("sam-new"), rumor: r, K: gk.K, group: "g", fixed: Enc.Fixed(at: now - 50)))])
        if case .keep = await enc.open(m) {} else { XCTFail("not waiting") }
        XCTAssertTrue(enc.openGroupMessages().isEmpty)
        for group in [false, true] {
            enc.assumeRead = false
            var ended = false
            enc.looked = { [weak enc] _ in
                ended = true
                enc?.assumeRead = true // the read is over right now; its lists are in the log below
            }
            if group { XCTAssertTrue(enc.openGroupMessages().isEmpty) } else if case .keep = await enc.open(m) {} else { XCTFail("refused by the older lists") }
            XCTAssertTrue(ended)
            enc.looked = nil
        }
        _ = e.add([s2])
        if case .rumor(let x, _, _) = await enc.open(m) { XCTAssertEqual(x.content, "From my new phone") } else { XCTFail("lost") }
        XCTAssertEqual(enc.openGroupMessages().map(\.content), ["To the group"], "lost in the group")
    }

    /// The cases every app shares (vectors/new-device.json, by belfry-android). Not here: the two of
    /// `refused_before` (dated 1970, outside the second look's 30 days; see the test of it below).
    func testSharedCases() async throws {
        let v = try vector("new-device")
        let reader = v.dict("reader"), group = try XCTUnwrap(v.str("group"))
        func secret(_ s: String?) throws -> Data { try XCTUnwrap(Data(hex: XCTUnwrap(s))) }
        var ran = 0
        for c in v.list("cases") where c["refused_before"] == nil {
            let name = c.str("name") ?? "", inGroup = c.str("place") == "group"
            var cfg = BelfryConfig.defaults(domain: "example.org")
            cfg.belfryKey = v.str("belfry")
            cfg.encryptedFormat = 3
            let e = SyncEngine(config: cfg, db: try Database.memory(), signer: try LocalSigner(secret: secret(reader.str("secret"))), localOnly: true,
                               attachmentsDir: URL(fileURLWithPath: NSTemporaryDirectory()))
            _ = e.add(try c.list("held").map { try event($0) })
            let enc = EncEngine(engine: e, deviceSecret: try secret(reader.str("device_secret")))
            enc.testConn = 1
            enc.setWorld(EncEngine.World(privateIds: [group], members: [group: Set(v.strs("members"))]))
            var began = 0.0, shown = Set<String>(), refused = Set<String>(), msgs = [NostrEvent](), done = Set<String>()
            func judge() async {
                enc.takeEnvelopes()
                if inGroup {
                    let add = enc.openGroupMessages()
                    shown.formUnion(add.map(\.id))
                    for m in msgs where enc.judged(m.id) && !done.contains(m.id) {
                        done.insert(m.id)
                        if add.isEmpty { refused.insert(m.id) }
                    }
                } else {
                    for m in msgs where !done.contains(m.id) {
                        switch await enc.open(m) {
                        case .rumor(let r, _, _): shown.insert(r.id); done.insert(m.id)
                        case .drop: refused.insert(m.id); done.insert(m.id)
                        default: break
                        }
                    }
                }
            }
            for (i, s) in c.list("steps").enumerated() {
                let at = "\(name), step \(i + 1)"
                switch s.str("do") {
                case "arrives":
                    let evs = try s.list("events").map { try event($0) }
                    XCTAssertEqual(e.add(evs).count, evs.count, at)
                    msgs += evs.filter { $0.kind == Enc.msg }
                    await judge()
                case "read_begins": began = EncEngine.clock()
                case "read_fails": await judge()
                case "read_ends":
                    _ = e.add(try s.list("lists").map { try event($0) })
                    enc.readOver(s.strs("accounts"), began: began, on: 1)
                    await judge()
                case "expect":
                    XCTAssertEqual(shown, Set(s.strs("shown")), at)
                    XCTAssertEqual(refused, Set(s.strs("refused")), at)
                    if s["never_shown"] == nil { XCTAssertEqual(Set(msgs.map(\.id)).subtracting(done), Set(s.strs("waiting")), at) }
                    XCTAssertTrue(enc.listsFollowed.isSuperset(of: s.strs("asks")), "did not ask: " + at)
                default: XCTFail("unknown step: " + at)
                }
            }
            ran += 1
        }
        XCTAssertEqual(ran, 19)
    }

    /// Junk: a key by nobody's device naming accounts without a list. Asked for once, then refused:
    /// it holds no place, and is not asked for again.
    func testAKeyNamingAccountsWithoutAListIsRefusedAfterAFreshRead() throws {
        let l = try list("lina", 1, ["lina-phone"], at: now - 9000)
        let (e, enc, _) = try lina([l])
        let key = Enc.newKey(), fake = (0..<20).map { pk("nobody\($0)") }
        let r = Enc.keyRumor(maker: pk("stranger"), k: key.k, people: [(pk("lina"), l.id)] + fake.map { ($0, String(repeating: "a", count: 64)) }, at: now - 50)
        _ = e.add(try Enc.peopleEnvelopes(maker: sk("stranger"), rumor: r, people: [(pk("lina"), [pk("lina-phone")])]))
        enc.takeEnvelopes()
        XCTAssertEqual(enc.listsFollowed.intersection(fake).count, 20)
        enc.assumeRead = true
        enc.takeEnvelopes()
        XCTAssertTrue(enc.listsFollowed.isEmpty)
        enc.assumeRead = false
        enc.takeEnvelopes()
        XCTAssertTrue(enc.listsFollowed.isEmpty, "asked for again")
    }

    /// Lists with a gap refuse nothing, in a group either, also after a read.
    func testAGroupMessageWaitsWhileTheListsHaveGaps() throws {
        let l = try list("lina", 1, ["lina-phone"], at: now - 9000), s1 = try list("sam", 1, ["sam-old"], at: now - 8000)
        let s2 = try list("sam", 2, ["sam-old", "sam-pad"], prev: s1, at: now - 7000), s3 = try list("sam", 3, ["sam-old"], prev: s2, at: now - 6000)
        let s4 = try list("sam", 4, ["sam-old", "sam-tv"], prev: s3, at: now - 5000), s5 = try list("sam", 5, ["sam-old", "sam-new"], prev: s4, at: now - 100)
        let (e, enc, _) = try lina([l, s1, s3, s4])
        enc.setWorld(EncEngine.World(privateIds: ["g"], members: ["g": [pk("sam"), pk("lina")]]))
        let key = Enc.newKey()
        func signed(_ t: EventTemplate) throws -> NostrEvent { try Enc.signWith(sk("sam"), kind: t.kind, createdAt: t.createdAt, tags: t.tags, content: t.content) }
        let hash = Enc.listsHash([(account: pk("sam"), id: s5.id), (account: pk("lina"), id: l.id)])
        let envs = try Enc.groupEnvelopes(maker: sk("sam-new"), k: key.k, group: "g", devices: [pk("lina-phone"), pk("sam-new")], lists: hash, fixed: Enc.Fixed(at: now - 50)).map(signed)
        let r = NostrEvent(pubkey: pk("sam"), createdAt: now - 50, kind: 9, tags: [["h", "g"]], content: "To the group")
        _ = e.add(try envs + [signed(Enc.groupMessage(device: sk("sam-new"), rumor: r, K: key.K, group: "g", fixed: Enc.Fixed(at: now - 50)))])
        enc.assumeRead = true
        XCTAssertTrue(enc.openGroupMessages().isEmpty)
        XCTAssertTrue(enc.openGroupMessages().isEmpty)
        _ = e.add([s2, s5])
        XCTAssertEqual(enc.openGroupMessages().map(\.content), ["To the group"])
    }

    /// Reactions and their taking back, taken a second time, change nothing (the second look).
    func testReactionsTakenTwiceChangeNothing() {
        var x = DmReactions()
        let add = Enc.withId(NostrEvent(pubkey: pk("sam"), createdAt: 1, kind: 7, tags: [["e", "m1"]], content: "👍"))
        let back = Enc.withId(NostrEvent(pubkey: pk("sam"), createdAt: 2, kind: 5, tags: [["e", add.id]], content: ""))
        x.apply(add); x.apply(add)
        XCTAssertEqual(x.chips("m1", viewer: pk("lina")).count, 1)
        x.apply(back); x.apply(add); x.apply(back)
        XCTAssertTrue(x.chips("m1", viewer: pk("lina")).isEmpty)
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

    /// A group key by a device on no list, or taken off: one fresh read, then its lists are not asked for
    /// again, on a new connection either; a list that comes and names it still opens the message.
    func testARefusedGroupKeyIsNotAskedForWithoutEnd() throws {
        for takenOff in [false, true] {
            let l = try list("lina", 1, ["lina-phone"], at: now - 9000)
            let s1 = try list("sam", 1, takenOff ? ["sam-old", "sam-new"] : ["sam-old"], at: now - 8000)
            let s2 = try list("sam", 2, takenOff ? ["sam-old"] : ["sam-old", "sam-tv"], prev: s1, at: now - 7000)
            let s3 = try list("sam", 3, ["sam-old", "sam-new"], prev: s2, at: now - 100)
            let (e, enc, _) = try lina([l, s1, s2])
            enc.testConn = 1
            enc.setWorld(EncEngine.World(privateIds: ["g"], members: ["g": [pk("sam"), pk("lina")]]))
            let key = Enc.newKey()
            func signed(_ t: EventTemplate) throws -> NostrEvent { try Enc.signWith(sk("sam"), kind: t.kind, createdAt: t.createdAt, tags: t.tags, content: t.content) }
            let hash = Enc.listsHash([(account: pk("sam"), id: s3.id), (account: pk("lina"), id: l.id)])
            let envs = try Enc.groupEnvelopes(maker: sk("sam-new"), k: key.k, group: "g", devices: [pk("lina-phone"), pk("sam-new")], lists: hash, fixed: Enc.Fixed(at: now - 50)).map(signed)
            let r = NostrEvent(pubkey: pk("sam"), createdAt: now - 50, kind: 9, tags: [["h", "g"]], content: "To the group")
            _ = e.add(try envs + [signed(Enc.groupMessage(device: sk("sam-new"), rumor: r, K: key.K, group: "g", fixed: Enc.Fixed(at: now - 50)))])
            XCTAssertTrue(enc.openGroupMessages().isEmpty)
            XCTAssertTrue(enc.listsFollowed.contains(pk("sam")), "the phone did not ask for the lists")
            enc.readOver([pk("sam")], began: EncEngine.clock(), on: 1)
            for conn in [1, 1, 1, 2, 2] {
                enc.testConn = conn
                XCTAssertTrue(enc.openGroupMessages().isEmpty)
                XCTAssertTrue(enc.listsFollowed.isEmpty, "asked for again, connection \(conn), taken off: \(takenOff)")
            }
            _ = e.add([s3])
            XCTAssertEqual(enc.openGroupMessages().map(\.content), ["To the group"])
        }
    }

    /// §28 (b): on a list held here, taken off by the newest one held, listed again since: it waits,
    /// in a people conversation and in a group (as the maker of the key too).
    func testADeviceListedAgainWaitsForItsList() async throws {
        let l = try list("lina", 1, ["lina-phone"], at: now - 900_000), s1 = try list("sam", 1, ["sam-old", "sam-tab"], at: now - 800_000)
        let s2 = try list("sam", 2, ["sam-old"], prev: s1, at: now - 700_000), s3 = try list("sam", 3, ["sam-old", "sam-tab"], prev: s2, at: now - 100)
        let (e, enc, d) = try lina([l, s1, s2])
        enc.setWorld(EncEngine.World(privateIds: ["g"], members: ["g": [pk("sam"), pk("lina")]]))
        let key = Enc.newKey(), gkey = Enc.newKey()
        _ = e.add(try envelopes(from: "sam-old", key: key, sams: s1, linas: l, at: now - 7000) + message("Back again", from: "sam-tab", key: key, at: now - 50))
        func signed(_ t: EventTemplate) throws -> NostrEvent { try Enc.signWith(sk("sam"), kind: t.kind, createdAt: t.createdAt, tags: t.tags, content: t.content) }
        let hash = Enc.listsHash([(account: pk("sam"), id: s3.id), (account: pk("lina"), id: l.id)])
        let envs = try Enc.groupEnvelopes(maker: sk("sam-tab"), k: gkey.k, group: "g", devices: [pk("lina-phone"), pk("sam-tab")], lists: hash, fixed: Enc.Fixed(at: now - 50)).map(signed)
        let r = NostrEvent(pubkey: pk("sam"), createdAt: now - 50, kind: 9, tags: [["h", "g"]], content: "To the group")
        _ = e.add(try envs + [signed(Enc.groupMessage(device: sk("sam-tab"), rumor: r, K: gkey.K, group: "g", fixed: Enc.Fixed(at: now - 50)))])
        for _ in 0..<2 {
            await d.process()
            XCTAssertTrue(d.thread("n:" + pk("sam")).isEmpty)
            XCTAssertTrue(enc.openGroupMessages().isEmpty)
        }
        XCTAssertTrue(enc.listsFollowed.contains(pk("sam")), "the phone did not ask for the lists")
        _ = e.add([s3])
        await d.process()
        XCTAssertEqual(d.thread("n:" + pk("sam")).map(\.text), ["Back again"])
        XCTAssertEqual(enc.openGroupMessages().map(\.content), ["To the group"])
        XCTAssertTrue(enc.listsFollowed.isEmpty)
    }

    /// Taken off and not listed again: refused after a fresh read. What no list can change (other
    /// people than the key's) is refused at once, and nobody's lists are asked for.
    func testADeviceTakenOffIsRefusedAfterAFreshReadAndTheRestAtOnce() async throws {
        let l = try list("lina", 1, ["lina-phone"], at: now - 900_000), s1 = try list("sam", 1, ["sam-old", "sam-tab"], at: now - 800_000)
        let s2 = try list("sam", 2, ["sam-old"], prev: s1, at: now - 700_000), s3 = try list("sam", 3, ["sam-old", "sam-tab"], prev: s2, at: now - 100)
        let (e, enc, d) = try lina([l, s1, s2])
        let key = Enc.newKey()
        _ = e.add(try envelopes(from: "sam-old", key: key, sams: s1, linas: l, at: now - 7000))
        let other = Enc.withId(NostrEvent(pubkey: pk("sam"), createdAt: now - 50, kind: 14, tags: [["p", pk("lina")], ["p", pk("ben")]], content: "Other people"))
        _ = e.add(try Enc.peopleMessage(device: sk("sam-tab"), rumor: other, K: key.K, people: [pk("lina")], me: pk("sam"), fixed: Enc.Fixed(at: now - 50)))
        await d.process()
        XCTAssertTrue(enc.listsFollowed.isEmpty, "a list can't change it, and one was asked for")
        _ = e.add(try message("Taken off", from: "sam-tab", key: key, at: now - 50))
        await d.process()
        XCTAssertTrue(enc.listsFollowed.contains(pk("sam")))
        enc.assumeRead = true
        await d.process()
        XCTAssertTrue(enc.listsFollowed.isEmpty)
        enc.assumeRead = false
        _ = e.add([s3])
        await d.process()
        XCTAssertTrue(d.thread("n:" + pk("sam")).isEmpty, "it was not refused")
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
        var said = 0
        d.onMessage = { _, _ in said += 1 }
        let unread = d.threads().first?.unread
        await d.process()
        XCTAssertEqual(d.thread("n:" + pk("sam")).map(\.text).sorted(), ["From my new phone", "Hello"])
        XCTAssertEqual(d.threads().first?.unread, unread, "what came back counts as unread")
        XCTAssertEqual(said, 0, "what came back was announced")
    }

    /// Someone outside whose conversation I deleted, or whom I blocked: what the second look brings
    /// back stays away, theirs and my own, also when it is newer than what was shown at the deletion.
    func testTheSecondLookKeepsADeletedOrBlockedConversationAway() async throws {
        let them = pk("outside"), conv = "x:" + them
        func decided(_ s: OutsideEntry.State, at: Int, upto: Int? = nil) -> OutsidePeople { OutsideRequests.decide([:], key: them, s, now: at, upto: upto) }
        // (the decision, what shows after it)
        let cases: [(OutsidePeople, [String])] = [
            (decided(.deleted, at: now - 100, upto: now - 900), []),
            (decided(.blocked, at: now - 100), []),
            (decided(.deleted, at: now - 400, upto: now - 900), ["Theirs, later"]),
            ([:], ["My answer", "Theirs", "Theirs, later"]),
        ]
        for (i, c) in cases.enumerated() {
            let db = try Database.memory(), key = Enc.newKey()
            let l = try list("lina", 1, ["lina-phone", "lina-pad"], at: now - 9000)
            let keyRumor = Enc.keyRumor(maker: pk("belfry"), k: key.k, people: [(pk("belfry"), nil), (pk("lina"), l.id)], at: now - 5000)
            var all = [l] + (try Enc.peopleEnvelopes(maker: sk("belfry"), rumor: keyRumor, people: [(pk("lina"), [pk("lina-phone"), pk("lina-pad")])]))
            var messages = [NostrEvent]()
            for (text, at) in [("Theirs", now - 500), ("Theirs, later", now - 200)] {
                let r = Enc.withId(NostrEvent(pubkey: pk("belfry"), createdAt: at, kind: 14, tags: [["p", pk("lina")], ["outside-from", them], ["outside-id", text]], content: text))
                messages += try Enc.peopleMessage(device: sk("belfry"), rumor: r, K: key.K, people: [pk("lina")], me: pk("belfry"), fixed: Enc.Fixed(at: at))
            }
            let mine = Enc.withId(NostrEvent(pubkey: pk("lina"), createdAt: now - 450, kind: 14, tags: [["p", pk("belfry")], ["outside-to", them]], content: "My answer"))
            messages += try Enc.peopleMessage(device: sk("lina-pad"), rumor: mine, K: key.K, people: [pk("lina")], me: pk("lina"), fixed: Enc.Fixed(at: now - 450))
            all += messages
            // as an older build left them: seen, and not here
            db.set("dm-seen", messages.map(\.id))
            let (_, _, d) = try lina(all, db: db)
            d.setOutside(on: true, people: c.0)
            await d.process()
            XCTAssertEqual(d.thread(conv).map(\.text).sorted(), c.1, "case \(i)")
            XCTAssertEqual((d.threads() + d.requests()).contains { $0.conv == conv }, !c.1.isEmpty, "case \(i)")
            XCTAssertEqual(d.unreadTotal, 0, "case \(i)")
        }
    }

    /// One read answers for all that waits; the reads for one author come further apart until their
    /// list changes; whoever sends how much, the reads keep a distance.
    func testAStrangerNeverMakesThePhoneAskWithoutEnd() {
        var a = ListAsks()
        for _ in 0..<500 { a.want("sam", newest: "L1", now: 0); a.want("ben", newest: nil, now: 0) }
        XCTAssertEqual(a.next(now: 0), ["ben", "sam"])
        XCTAssertNil(a.nextAt)
        var reads = 0
        for s in 1...3600 {
            for _ in 0..<5 { a.want("sam", newest: "L1", now: Double(s)) }
            reads += a.next(now: Double(s)).count
        }
        XCTAssertLessThanOrEqual(reads, 10, "an hour of a stranger's events")
        XCTAssertGreaterThanOrEqual(reads, 5)
        // their list changed: at once again
        a.want("sam", newest: "L2", now: 3601.5)
        XCTAssertEqual(a.next(now: 3601.5), ["sam"])
        // thousands of accounts named by a stranger: bounded, and a second apart
        for i in 0..<9000 { a.want("x\(i)", newest: nil, now: 4000) }
        XCTAssertEqual(a.next(now: 4000).count, ListAsks.atOnce)
        XCTAssertTrue(a.next(now: 4000.5).isEmpty)
        // no answer: half a minute later
        var b = ListAsks()
        b.want("sam", newest: nil, now: 0)
        XCTAssertEqual(b.next(now: 0), ["sam"])
        b.failed(["sam"], now: 5)
        XCTAssertTrue(b.next(now: 34).isEmpty)
        XCTAssertEqual(b.next(now: 35), ["sam"])
    }
}
