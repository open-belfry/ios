import XCTest
@testable import BelfryCore

// The format-3 engine on this device (docs/encrypted.md; SPEC 19.70): what a send makes, what the
// other side opens, and the holds (never clear, never another account's key, never backdated).
// Keys and lists from vectors/encrypted.json (Sam's d2 writes to Lina's c1).

private func sk(_ name: String) -> Data { Crypto.sha256(Data(("belfry-vector:" + name).utf8)) }

final class EncEngineTests: XCTestCase {
    var v: [String: Any] = [:]
    var K: [String: String] = [:]

    override func setUpWithError() throws {
        v = try vector("encrypted")
        K = (v["keys"] as? [String: String]) ?? [:]
    }

    func list(_ name: String) throws -> NostrEvent { try event(v.dict("lists").dict("valid").dict(name)["event"]) }

    /// Sam's engine on device d2, on a format-3 belfry, with the lists of Sam (L1–L3) and Lina (LC1).
    func samOn(_ device: String = "d2", lists: [String] = ["L1", "L2", "L3", "LC1"]) throws -> (SyncEngine, EncEngine) {
        var cfg = BelfryConfig.defaults(domain: "example.org")
        cfg.belfryKey = v.str("belfry")
        cfg.encryptedFormat = 3
        let e = SyncEngine(config: cfg, db: try Database.memory(), signer: try LocalSigner(secret: sk("sam")), localOnly: true,
                           attachmentsDir: URL(fileURLWithPath: NSTemporaryDirectory()))
        _ = e.add(try lists.map(list), verify: false)
        let enc = EncEngine(engine: e, deviceSecret: sk(device))
        enc.assumeRead = true
        return (e, enc)
    }

    func testAPeopleMessageGoesEncryptedAndOpensOnTheOtherSide() async throws {
        let (_, enc) = try samOn()
        XCTAssertTrue(enc.writes3)
        XCTAssertEqual(enc.listedHere(), .yes, "d2 is on Sam's current list (L3)")
        let rumor = Enc.withId(NostrEvent(pubkey: K["sam"]!, createdAt: Int.now, kind: 14, tags: [["p", K["lina"]!]], content: "Bread on Saturday?"))
        let got = try await enc.encrypt(rumor, people: [K["lina"]!])
        let out = try XCTUnwrap(got)
        XCTAssertEqual(out.missing, [])
        let envs = out.events.filter { $0.kind == Enc.key }, msgs = out.events.filter { $0.kind == Enc.msg }
        XCTAssertEqual(envs.count, 2, "a new key: one envelope per person, before the messages")
        XCTAssertEqual(msgs.count, 2, "one copy per person, mine included")
        XCTAssertEqual(out.events.firstIndex { $0.kind == Enc.msg }, 2, "envelopes first")
        XCTAssertTrue(msgs.allSatisfy { abs($0.createdAt - Int.now) <= 2 }, "never backdated (§17.11)")
        XCTAssertTrue(msgs.first { $0.hasTag("p", K["sam"]!) }!.tags.contains(Enc.silent), "my own copy is silent")
        // Lina's device c1 opens its envelope and her copy
        let linaEnv = try XCTUnwrap(envs.first { $0.hasTag("p", K["lina"]!) })
        let o = try XCTUnwrap(try Enc.openPeopleEnvelope(device: sk("c1"), linaEnv))
        let linaMsg = try XCTUnwrap(msgs.first { $0.hasTag("p", K["lina"]!) })
        let opened = try Enc.openPeopleMessage(k: o.rumor.content, linaMsg)
        XCTAssertEqual(opened.rumor.id, rumor.id)
        XCTAssertEqual(opened.rumor.content, "Bread on Saturday?")
        // the next message uses the same key: no new envelopes
        let r2 = Enc.withId(NostrEvent(pubkey: K["sam"]!, createdAt: Int.now, kind: 14, tags: [["p", K["lina"]!]], content: "And jam?"))
        enc.confirmed(envs[0].id); enc.confirmed(envs[1].id)
        let again = try await enc.encrypt(r2, people: [K["lina"]!])
        XCTAssertEqual(again?.events.filter { $0.kind == Enc.key }.count, 0)
        XCTAssertTrue(enc.isEncrypted([K["sam"]!, K["lina"]!]))
    }

    /// docs/typing.md §7: typing goes as a 28572 framed like an 8572, one copy per OTHER person,
    /// only with a key already held whose envelopes are out; never a new key for typing.
    func testTypingGoesAs28572OnlyWithAKeyHeld() async throws {
        let (_, enc) = try samOn()
        let typing = Enc.withId(NostrEvent(pubkey: K["sam"]!, createdAt: Int.now, kind: Typing.kind, tags: [["p", K["lina"]!]], content: ""))
        XCTAssertNil(enc.typingForPeople(typing, people: [K["lina"]!]), "no key yet: no typing event, no key made")
        XCTAssertFalse(enc.isEncrypted([K["sam"]!, K["lina"]!]), "typing made no key")
        let rumor = Enc.withId(NostrEvent(pubkey: K["sam"]!, createdAt: Int.now, kind: 14, tags: [["p", K["lina"]!]], content: "Hi"))
        let sent = try await enc.encrypt(rumor, people: [K["lina"]!])
        let out = try XCTUnwrap(sent)
        let envs = out.events.filter { $0.kind == Enc.key }
        XCTAssertNil(enc.typingForPeople(typing, people: [K["lina"]!]), "its envelopes not out yet: Lina could not open it")
        envs.forEach { enc.confirmed($0.id) }
        let t = try XCTUnwrap(enc.typingForPeople(typing, people: [K["lina"]!]))
        XCTAssertEqual(t.count, 1, "one copy per other person, none to myself")
        XCTAssertEqual(t[0].kind, Enc.typing)
        XCTAssertTrue(t[0].hasTag("p", K["lina"]!))
        XCTAssertFalse(t[0].tags.contains(Enc.silent))
        XCTAssertTrue(abs(t[0].createdAt - Int.now) <= 2, "created_at = now")
        // Lina's device opens it with the key from her envelope, as a message
        let linaEnv = try XCTUnwrap(envs.first { $0.hasTag("p", K["lina"]!) })
        let k = try XCTUnwrap(try Enc.openPeopleEnvelope(device: sk("c1"), linaEnv)).rumor.content
        let opened = try Enc.openPeopleMessage(k: k, t[0])
        XCTAssertEqual(opened.rumor.kind, Typing.kind)
        XCTAssertEqual(opened.rumor.id, typing.id)
        // an 8572 (a message) is no typing event
        XCTAssertNil(enc.openTyping(out.events.first { $0.kind == Enc.msg }!))
    }

    /// §10, format 3: an e-mail out is a people message to {me, the belfry key}. The belfry is a
    /// service (its own device, no list): it gets an envelope and a copy it opens with its own
    /// key, and judges the key rumor as made by a device on my list.
    func testAnEmailOutGoesToTheBelfryKeyAsOneMorePerson() async throws {
        let (_, enc) = try samOn()
        let b = try XCTUnwrap(v.str("belfry"))
        XCTAssertEqual(enc.devices(b), .service)
        let rumor = Enc.withId(NostrEvent(pubkey: K["sam"]!, createdAt: Int.now, kind: 1301,
                                          tags: [["email-id", "e1"], ["mail-from", "sam@example.org"], ["rcpt-to", "x@example.com"], ["subject", "Hi"], ["p", b]],
                                          content: "raw mail"))
        XCTAssertEqual(Enc.peopleOf(rumor), Enc.peopleId([K["sam"]!, b]))
        let got = try await enc.encrypt(rumor, people: [b])
        let out = try XCTUnwrap(got)
        XCTAssertEqual(out.missing, [])
        let env = try XCTUnwrap(out.events.first { $0.kind == Enc.key && $0.hasTag("p", b) }, "an envelope for the belfry key")
        let msg = try XCTUnwrap(out.events.first { $0.kind == Enc.msg && $0.hasTag("p", b) }, "a copy for the belfry key")
        XCTAssertNotNil(out.events.first { $0.kind == Enc.msg && $0.hasTag("p", K["sam"]!) }, "my own copy")
        // the mail server, with the belfry's secret, opens it as an app would
        if Enc.pub(sk("belfry")) == b {
            let o = try XCTUnwrap(try Enc.openPeopleEnvelope(device: sk("belfry"), env))
            let lists = enc.devices
            XCTAssertEqual(Enc.acceptKeyRumor(o.rumor, receiver: b, devices: lists), .ok)
            let opened = try Enc.openPeopleMessage(k: o.rumor.content, msg)
            XCTAssertEqual(opened.rumor.id, rumor.id)
            XCTAssertEqual(opened.rumor.tag("rcpt-to"), "x@example.com")
        }
    }

    func testHeld() async throws {
        let (_, enc) = try samOn()
        // someone with no list known: held, never sent clear, never on their account key (§17.1)
        let toOther = Enc.withId(NostrEvent(pubkey: K["sam"]!, createdAt: Int.now, kind: 14, tags: [["p", K["other"]!]], content: "hi"))
        do { _ = try await enc.encrypt(toOther, people: [K["other"]!]); XCTFail("sent") } catch let h as EncEngine.Held {
            guard case .noList = h else { return XCTFail("\(h)") } // (named, or before: the read of the lists failed)
        }
        // a device not on its own account's list holds what it would send (§3)
        let (_, d1) = try samOn("d1")
        XCTAssertNotEqual(d1.listedHere(), .yes, "d1 left Sam's list at L3")
        let r = Enc.withId(NostrEvent(pubkey: K["sam"]!, createdAt: Int.now, kind: 14, tags: [["p", K["lina"]!]], content: "hi"))
        do { _ = try await d1.encrypt(r, people: [K["lina"]!]); XCTFail("sent") } catch let h as EncEngine.Held { XCTAssertEqual(h, .notListed) }
        // a guest in an encrypted conversation: held (§25), never clear
        _ = try await enc.encrypt(r, people: [K["lina"]!])
        enc.setWorld(EncEngine.World(guests: [K["lina"]!]))
        do { _ = try await enc.encrypt(r, people: [K["lina"]!]); XCTFail("sent") } catch let h as EncEngine.Held { XCTAssertEqual(h, .guest) }
    }

    func testNeverAnotherAccountsKey() async throws {
        let (e, enc) = try samOn()
        // Lina's key for our conversation arrives (made by her c1 for the same lists): opened, never sent with (§17.8)
        let L3 = try list("L3"), LC1 = try list("LC1")
        let theirs = Enc.newKey(sk("linas-key"))
        let kr = Enc.keyRumor(maker: K["c1"]!, k: theirs.k, people: [(K["sam"]!, L3.id), (K["lina"]!, LC1.id)])
        let envs = try Enc.peopleEnvelopes(maker: sk("c1"), rumor: kr, people: [(K["sam"]!, ["d2"].map { _ in K["d2"]! }), (K["lina"]!, [K["c1"]!])])
        _ = e.add(envs, verify: true)
        enc.takeEnvelopes()
        XCTAssertEqual(enc.keyCount, 1, "her key is held to read with")
        let r = Enc.withId(NostrEvent(pubkey: K["sam"]!, createdAt: Int.now, kind: 14, tags: [["p", K["lina"]!]], content: "hi"))
        let out = try await enc.encrypt(r, people: [K["lina"]!])
        XCTAssertEqual(out?.events.filter { $0.kind == Enc.key }.count, 2, "my own new key, not hers")
        let used = out!.events.first { $0.kind == Enc.msg }!.tag("d")
        XCTAssertNotEqual(used, Enc.alias(theirs.K, K["sam"]!))
    }

    func testAListSignedBySomeoneElseCountsForNothing() throws {
        let (e, enc) = try samOn(lists: [])
        // §3: an 8570 counts only from the belfry key of belfry.json, never from a session or anyone else
        let bad = try event(v.dict("lists").dict("valid").dict("other_signer")["event"])
        _ = e.add([bad], verify: false)
        XCTAssertEqual(enc.devices(K["sam"]!), .unknown)
        XCTAssertEqual(enc.devices(v.str("belfry")!), .service, "the belfry key is its own device")
    }

    /// ENC-111 (Xavier: "I don't think that that message should exist"): a device added and removed
    /// again while this one was away gets no card; one that is still there does.
    func testNoCardForADeviceThatCameAndWent() throws {
        let (e, enc) = try samOn("d2", lists: ["L1", "L2"])
        enc.takeEnvelopes() // this device's first list: L2
        XCTAssertEqual(enc.addedDevices(), [])
        // away meanwhile: d4 joins (L4), d3 joins (L5)
        let l5 = try list("L5")
        _ = e.add([try list("L3"), try list("L4"), l5], verify: true)
        let both = Set(enc.addedDevices().filter { !$0.reader }.map(\.device))
        XCTAssertEqual(both, [K["d3"]!, K["d4"]!], "devices that are there have their card")
        // and d3 leaves again (L6, the belfry's own list)
        let belfry = try LocalSigner(secret: sk("belfry"))
        XCTAssertEqual(belfry.pubkey, v.str("belfry"))
        let tags = l5.tags.filter { !["n", "prev"].contains($0[0]) && !($0[0] == "device" && $0[1] == K["d3"]!) }
        let l6 = try belfry.signNow(EventTemplate(kind: l5.kind, content: "", tags: [tags[0], ["n", "6"], ["prev", l5.id]] + tags.dropFirst(), createdAt: 6000))
        _ = e.add([l6], verify: true)
        let left = enc.addedDevices()
        XCTAssertFalse(left.contains { $0.device == K["d3"]! }, "a card for a device that is gone")
        XCTAssertEqual(Set(left.filter { !$0.reader }.map(\.device)), [K["d4"]!], "the card of the one still there stays")
    }

    /// §7.4, §7.7: the card goes on every device as soon as one answered: another of mine (its
    /// answer arrives), or this one (its own answer still waits to go out, and the device had asked).
    func testAnAnsweredCardGoes() throws {
        let (e, enc) = try samOn("d2", lists: ["L1", "L2"])
        let sam = K["sam"]!, d3 = K["d3"]!, d4 = K["d4"]!
        enc.takeEnvelopes()
        _ = e.add([try list("L3"), try list("L4"), try list("L5")], verify: true)
        func cards() -> Set<String> { Set(enc.addedDevices().filter { !$0.reader }.map(\.device)) }
        XCTAssertEqual(cards(), [d3, d4])
        let t = Int.now
        // d3 asks; d4, on the list before it, answers the ask
        let ask = try Enc.askEvent(device: sk("d3"), account: sam, at: t - 60)
        _ = e.add([ask], verify: true)
        XCTAssertEqual(cards(), [d3, d4])
        _ = e.add([try Enc.answerEvent(device: sk("d4"), account: sam, to: .ask(ask.id), what: "shared", at: t - 30)], verify: true)
        XCTAssertEqual(cards(), [d4], "answered on another device: the card goes here too")
        // it asks again later: the card is back
        _ = e.add([try Enc.askEvent(device: sk("d3"), account: sam, at: t - 10)], verify: true)
        XCTAssertEqual(cards(), [d3, d4])
        // d4 asked too, and this device answers without a connection
        _ = e.add([try Enc.askEvent(device: sk("d4"), account: sam, at: t - 20)], verify: true)
        e.localHold = true
        try enc.answer(try XCTUnwrap(enc.addedDevices().first { $0.device == d4 }), "shared")
        XCTAssertEqual(cards(), [d3], "my own answer counts while it waits to go out")
        // the same after a restart
        let again = EncEngine(engine: e, deviceSecret: sk("d2"))
        again.assumeRead = true
        XCTAssertFalse(again.addedDevices().contains { $0.device == d4 }, "the card came back with the app")
    }

    /// ENC-112: a sign-in on the community's website never gets a key pack.
    func testNoPackForAWebsiteSignIn() async throws {
        let (e, enc) = try samOn("d2", lists: ["L1", "L2"])
        enc.takeEnvelopes()
        _ = e.add([try list("L3"), try list("L4"), try list("L5")], verify: true)
        let d3 = try XCTUnwrap(enc.addedDevices().first { $0.device == K["d3"]! })
        // Remove on a key without a session: a read of the lists that fails is no "gone"
        let listed = await enc.stillListed(d3.device)
        XCTAssertNil(listed)
        XCTAssertTrue(enc.mayShare(with: d3), "a device of mine gets my earlier messages")
        enc.setWebsites([d3.device])
        XCTAssertFalse(enc.mayShare(with: d3), "a website sign-in gets them")
        do { try await enc.share(with: d3); XCTFail("shared with a website sign-in") } catch let h as EncEngine.Held { XCTAssertEqual(h, .noList(K["sam"]!)) }
        XCTAssertFalse(e.outboxItems().contains { $0.kind == Enc.pack || $0.kind == Enc.answer })
        XCTAssertFalse(e.snapshot().contains { $0.kind == Enc.pack })
    }

    /// A group's key from a key pack (the lead, 2026-12-26): unused and never given on until the
    /// group's members are known; dropped when this account is not one of them.
    func testAGroupKeyFromAPackWaitsForTheMembers() async throws {
        let (e, enc) = try samOn("d4", lists: ["L1", "L2", "L3", "L4"])
        let sam = K["sam"]!, all: Set<String> = ["pod-garden", "pod-shed", "pod-barn"]
        let made = all.sorted().map { g -> Enc.PackKey in let x = Enc.newKey(); return .group(k: x.k, K: x.K, group: g) }
        _ = e.add(try Enc.packs(sharer: sk("d2"), account: sam, to: K["d4"]!, keys: made), verify: true)
        enc.takeEnvelopes()
        XCTAssertEqual(enc.asideCount, 3, "the pack was not opened")
        XCTAssertEqual(enc.keyCount, 0, "used before the members were read")
        XCTAssertEqual(enc.packKeys(groups: all), [], "given on before the members were read")
        XCTAssertFalse(enc.encryptedGroup("pod-shed"))
        // the relay does not answer: nothing is decided
        enc.readMembers = { _ in nil }
        await enc.judgeAside()
        XCTAssertEqual(enc.asideCount, 3)
        XCTAssertEqual(enc.keyCount, 0)
        // the next start: in the garden, not in the shed, nothing said of the barn
        let next = EncEngine(engine: e, deviceSecret: sk("d4"))
        next.assumeRead = true
        XCTAssertEqual(next.asideCount, 3, "forgotten at the next start")
        let lina = K["lina"]!
        next.readMembers = { asked in
            XCTAssertEqual(Set(asked), all)
            return ["pod-garden": [sam, lina], "pod-shed": [lina]]
        }
        await next.judgeAside()
        XCTAssertEqual(next.keyCount, 1)
        XCTAssertEqual(next.asideCount, 1, "the barn's waits, the shed's is gone")
        XCTAssertEqual(next.packKeys(groups: all), made.filter { if case .group(_, _, let g) = $0 { return g == "pod-garden" }; return false })
        let third = EncEngine(engine: e, deviceSecret: sk("d4"))
        XCTAssertEqual(third.keyCount, 1, "a key judged once stays")
        XCTAssertEqual(third.asideCount, 1)
    }

    /// Keys an earlier version took from a pack and used at once are judged too, once; one that came
    /// from the group's own envelope is not.
    func testKeysTakenBeforeTheRuleAreJudged() async throws {
        let (e, _) = try samOn()
        func rec(_ g: String, claimed: String?) -> EncEngine.KeyRec {
            let x = Enc.newKey()
            return EncEngine.KeyRec(held: Enc.HeldKey(K: x.K, k: x.k, conv: "g:" + g, mine: false, lists: "", group: true, at: 100), claimed: claimed)
        }
        e.db.set("enc-keys", [rec("pod-shed", claimed: nil), rec("pod-garden", claimed: "a set")])
        e.db.set("enc-aside-moved", false)
        let enc = EncEngine(engine: e, deviceSecret: sk("d2"))
        XCTAssertEqual(enc.asideCount, 1)
        XCTAssertEqual(enc.keyCount, 1)
        enc.readMembers = { _ in ["pod-shed": []] }
        await enc.judgeAside()
        XCTAssertEqual(enc.asideCount, 0)
        XCTAssertEqual(EncEngine(engine: e, deviceSecret: sk("d2")).keyCount, 1)
    }

    /// A key an earlier version took from a pack first, that the group's own envelope gave this device
    /// too: it stays, also when this account has left the group.
    func testAKeyInTheGroupsOwnEnvelopeStays() async throws {
        let (e, _) = try samOn()
        let g = "pod-garden", x = Enc.newKey(), devs = [K["d2"]!, K["c1"]!]
        let maker = try LocalSigner(secret: sk("sam"))
        for t in try Enc.groupEnvelopes(maker: sk("d2"), k: x.k, group: g, devices: devs, lists: Enc.listsHash([(account: K["sam"]!, id: try list("L3").id)])) {
            _ = e.add([try maker.signNow(t)], verify: true)
        }
        e.db.set("enc-keys", [EncEngine.KeyRec(held: Enc.HeldKey(K: x.K, k: x.k, conv: "g:" + g, mine: false, lists: "", group: true, at: 100))])
        e.db.set("enc-aside-moved", false)
        let enc = EncEngine(engine: e, deviceSecret: sk("d2"))
        enc.assumeRead = true
        XCTAssertEqual(enc.asideCount, 0, "a key with an envelope of its own was set aside")
        XCTAssertEqual(enc.keyCount, 1)
        enc.readMembers = { _ in [g: []] }
        await enc.judgeAside()
        XCTAssertEqual(enc.keyCount, 1, "history read as a member is lost")
        let kept = try XCTUnwrap(e.db.get("enc-keys", as: [EncEngine.KeyRec].self)?.first)
        XCTAssertNotNil(kept.claimed, "its envelope's word was not taken up")
        XCTAssertEqual(enc.packKeys(groups: []), [], "the key of a group left was given on")
    }

    /// Only the groups relay's own word counts; a private group's 39000 without its 39002 is a no.
    func testWhatTheRelaySaysOfAGroup() throws {
        let relay = try LocalSigner(secret: sk("groups-relay")), other = try LocalSigner(secret: sk("other"))
        func ev(_ by: LocalSigner, _ kind: Int, _ d: String, _ tags: [Tag] = []) throws -> NostrEvent {
            try by.signNow(EventTemplate(kind: kind, content: "", tags: [["d", d]] + tags, createdAt: 100))
        }
        let got = [try ev(relay, 39000, "in"), try ev(relay, 39002, "in", [["p", K["sam"]!]]), try ev(relay, 39000, "out"), try ev(other, 39000, "forged")]
        XCTAssertEqual(EncEngine.saidOf(got, group: "in", relayKey: relay.pubkey), [K["sam"]!])
        XCTAssertEqual(EncEngine.saidOf(got, group: "out", relayKey: relay.pubkey), [])
        XCTAssertNil(EncEngine.saidOf(got, group: "forged", relayKey: relay.pubkey))
        XCTAssertNil(EncEngine.saidOf(got, group: "unknown", relayKey: relay.pubkey))
    }

    /// A new device is given only the keys of the groups this account is in now.
    func testAPackHoldsOnlyCurrentGroups() throws {
        let (e, _) = try samOn()
        let recs = ["pod-garden", "pod-left"].map { g -> EncEngine.KeyRec in
            let x = Enc.newKey()
            return EncEngine.KeyRec(held: Enc.HeldKey(K: x.K, k: x.k, conv: "g:" + g, mine: true, lists: "s", group: true, at: 100), claimed: "s")
        }
        e.db.set("enc-keys", recs)
        let enc = EncEngine(engine: e, deviceSecret: sk("d2"))
        XCTAssertEqual(enc.keyCount, 2)
        XCTAssertEqual(enc.packKeys(groups: ["pod-garden"]), [.group(k: recs[0].held.k, K: recs[0].held.K, group: "pod-garden")])
        XCTAssertEqual(enc.packKeys(groups: []), [])
    }

    /// The screens' snapshot comes later than the log (it is built in the background): "private" and
    /// a removal that arrived meanwhile count at the moment of a send all the same.
    func testASendNeverWaitsForTheScreens() throws {
        let (e, enc) = try samOn()
        let g = "pod-garden-1a2b", relay = String(repeating: "f", count: 64)
        let sam = K["sam"]!, lina = K["lina"]!
        var n = 0
        func ev(_ kind: Int, _ at: Int, _ tags: [Tag]) -> NostrEvent {
            n += 1
            return NostrEvent(id: String(format: "%064x", 9000 + n), pubkey: relay, createdAt: at, kind: kind, tags: tags, content: "")
        }
        _ = e.add([ev(39000, 10, [["d", g], ["name", "Garden"], ["open"]]), ev(39002, 10, [["d", g], ["p", sam], ["p", lina]])], verify: false)
        let ctx = WorldContext(me: sam), old = Derive(events: e.snapshot(), context: ctx), oldData = e.dataVersion
        enc.setWorld(from: old, data: oldData, answered: [])
        let post = EventTemplate(kind: 9, content: "x", tags: [["h", g]], createdAt: 0)
        XCTAssertEqual(enc.groupMode(post), .plain, "an open group")
        // both arrive; no screen has caught up
        _ = e.add([ev(9002, 20, [["h", g], ["name", "Garden"], ["private"], ["closed"]]), ev(9001, 21, [["h", g], ["p", lina]])], verify: false)
        // what a view reads is a lookup: the last snapshot's word, nothing built for it
        let built = Derive.builtOnMain
        XCTAssertEqual(enc.privateGroupsOnScreen(), [])
        _ = enc.previewEncrypted(g)
        XCTAssertEqual(Derive.builtOnMain, built, "a view's question built a snapshot")
        XCTAssertEqual(enc.groupMode(post), .enc, "sent in clear on an older snapshot")
        XCTAssertTrue(enc.groupEncrypts(g))
        XCTAssertEqual(enc.membersForSend(g), [sam], "the removed person still counts")
        XCTAssertEqual(enc.privateGroupsForSend(), [g])
        // the held job lands late, with the older snapshot: it takes nothing back
        enc.setWorld(from: old, data: oldData, answered: [])
        XCTAssertEqual(enc.groupMode(post), .enc, "an older snapshot made the group clear again")
        XCTAssertEqual(enc.membersForSend(g), [sam])
    }

    /// The review's P1-2 (the web's groupWriteMode): private → encrypted; known open → plain; not
    /// known yet → waits; §16.9's kinds plain; no engine with format 3 seen → waits.
    func testGroupWriteMode() throws {
        let (e, enc) = try samOn()
        enc.setWorld(EncEngine.World(privateIds: ["priv-1"], known: ["priv-1", "open-1"]))
        func t(_ h: String, _ kind: Int = 9) -> EventTemplate { EventTemplate(kind: kind, content: "x", tags: [["h", h]], createdAt: 0) }
        XCTAssertEqual(enc.groupMode(t("priv-1")), .enc)
        XCTAssertEqual(enc.groupMode(t("open-1")), .plain)
        XCTAssertEqual(enc.groupMode(t("new-1")), .hold, "a group not known yet waits")
        XCTAssertEqual(enc.groupMode(t("priv-1", 9021)), .plain, "joining stays clear (§16.9)")
        XCTAssertEqual(enc.groupMode(EventTemplate(kind: 1, content: "", tags: [], createdAt: 0)), .plain)
        // the outbox with no engine attached, on a device that saw format 3: waits, never clear
        let e2 = SyncEngine(config: e.config, db: try Database.memory(), signer: try LocalSigner(secret: sk("sam")), localOnly: false,
                            attachmentsDir: URL(fileURLWithPath: NSTemporaryDirectory()))
        e2.encExpected = EncEngine.expected(db: e2.db, config: e2.config)
        XCTAssertTrue(e2.encExpected)
        XCTAssertEqual(e2.writeMode(t("open-1")), .hold)
    }

    /// §17.2: a clear message after a conversation's first key is never taken for encrypted.
    func testClearAfterKey() {
        XCTAssertTrue(Enc.clearAfterKey(100, 101))
        XCTAssertFalse(Enc.clearAfterKey(100, 100))
        XCTAssertFalse(Enc.clearAfterKey(nil, 101))
    }

    /// Review 2's blocker: a private group's members come from the 39002 signed by the GROUPS RELAY's
    /// own key (its NIP-11 pubkey), not the groups key; the newest one counts; another signer's never.
    func testMembersFromTheRelaysList() throws {
        let relay = try LocalSigner(secret: sk("groups-relay")), groupsKey = try LocalSigner(secret: sk("groups-key"))
        func list(_ by: LocalSigner, _ at: Int, _ people: [String]) throws -> NostrEvent {
            try by.signNow(EventTemplate(kind: 39002, content: "", tags: [["d", "priv-1"]] + people.map { ["p", $0] }, createdAt: at))
        }
        let got = [try list(relay, 100, [K["sam"]!, K["lina"]!, K["other"]!]), try list(relay, 200, [K["sam"]!, K["lina"]!]),
                   try list(groupsKey, 300, [K["sam"]!, K["other"]!])]
        XCTAssertEqual(EncEngine.membersFrom(got, group: "priv-1", relayKey: relay.pubkey), [K["sam"]!, K["lina"]!], "the relay's newest; a removed member is out")
        XCTAssertNil(EncEngine.membersFrom(got, group: "priv-1", relayKey: try LocalSigner(secret: sk("nobody")).pubkey))
        XCTAssertNil(EncEngine.membersFrom(got, group: "other-2", relayKey: relay.pubkey))
        // NIP-11: the key is `self`, never `pubkey` (the operator: on belfry.sh, the groups key)
        let doc: [String: Any] = ["pubkey": groupsKey.pubkey, "self": relay.pubkey]
        let k = try XCTUnwrap(EncEngine.relaySelf(doc))
        XCTAssertEqual(EncEngine.membersFrom(got, group: "priv-1", relayKey: k), [K["sam"]!, K["lina"]!], "the self-signed list is taken")
        XCTAssertNotEqual(EncEngine.membersFrom(got, group: "priv-1", relayKey: k), [K["sam"]!, K["other"]!], "the operator-signed list is ignored")
        XCTAssertNil(EncEngine.relaySelf(["pubkey": groupsKey.pubkey]), "no self: nothing (writes wait)")
    }

    /// §17.13: version-1 key events only while a 1 was read on this run, less than five minutes ago;
    /// a format once known as 3 stays 3 on the device.
    func testVersion1WritesNeedAFormatReadOnThisRun() async throws {
        var cfg = BelfryConfig.defaults(domain: "example.org")
        cfg.belfryKey = v.str("belfry")
        cfg.encryptedFormat = 1 // the stored copy says 1: not enough
        let db = try Database.memory()
        let e = SyncEngine(config: cfg, db: db, signer: try LocalSigner(secret: sk("sam")), localOnly: true, attachmentsDir: URL(fileURLWithPath: NSTemporaryDirectory()))
        let enc = EncEngine(engine: e, deviceSecret: sk("d2"))
        enc.setConfigFormat(1)
        XCTAssertEqual(enc.v1Writes(), .hold, "the stored copy alone is unknown")
        enc.formatRead(1, at: .distantPast)
        XCTAssertEqual(enc.v1Writes(), .hold, "never read on this run")
        let t = Date()
        enc.formatRead(1, at: t)
        XCTAssertEqual(enc.v1Writes(now: t.addingTimeInterval(10)), .allowed)
        XCTAssertEqual(enc.v1Writes(now: t.addingTimeInterval(301)), .hold, "stale: read again first")
        enc.formatRead(nil, at: t)
        XCTAssertEqual(enc.v1Writes(now: t.addingTimeInterval(10)), .hold, "the object is gone on a device that saw it: it decides nothing")
        enc.formatRead(3, at: t)
        XCTAssertEqual(enc.v1Writes(now: t.addingTimeInterval(10)), .never)
        enc.formatRead(1, at: t.addingTimeInterval(20))
        XCTAssertEqual(enc.v1Writes(now: t.addingTimeInterval(30)), .never, "once 3, always 3 on this device")
        // a message's format: never a kept 1 (the read is the app's `freshFormat`)
        let plain = EncEngine(engine: SyncEngine(config: cfg, db: try Database.memory(), signer: try LocalSigner(secret: sk("sam")), localOnly: true,
                                                 attachmentsDir: URL(fileURLWithPath: NSTemporaryDirectory())), deviceSecret: sk("d2"))
        let noRead = await plain.sendFormat()
        XCTAssertNil(noRead, "a kept 1 with no read on this run: the message waits")
        let stamp = plain.changeStamp()
        plain.freshFormat = { 1 }
        plain.formatRead(1)
        XCTAssertNotEqual(plain.changeStamp(), stamp, "the read lets a held message go at once")
        let read = await plain.sendFormat()
        XCTAssertEqual(read, 1)
        // and on the next run, from the store alone
        let again = EncEngine(engine: SyncEngine(config: cfg, db: db, signer: try LocalSigner(secret: sk("sam")), localOnly: true,
                                                 attachmentsDir: URL(fileURLWithPath: NSTemporaryDirectory())), deviceSecret: sk("d2"))
        XCTAssertEqual(again.v1Writes(), .never)
    }

    /// Format-3 DM arrival clears sender typing via onMessage, and concurrent process() calls re-run
    /// rather than dropping newly arrived messages or receipts.
    /// P1-5: a belfry.json read on this run with no "encrypted" object decides nothing on a device
    /// that saw one before: no version-1 key event, and a message is held (never 1).
    func testALostEncryptedObjectNeverTurnsADeviceBackToVersion1() async throws {
        var cfg = BelfryConfig.defaults(domain: "example.org")
        cfg.belfryKey = v.str("belfry")
        func engine(_ db: Database) throws -> EncEngine {
            EncEngine(engine: SyncEngine(config: cfg, db: db, signer: try LocalSigner(secret: sk("sam")), localOnly: true,
                                         attachmentsDir: URL(fileURLWithPath: NSTemporaryDirectory())), deviceSecret: sk("d2"))
        }
        // a device that never saw the object: no object reads as 1
        let never = try engine(try Database.memory())
        let t = Date()
        never.formatRead(nil, at: t)
        XCTAssertEqual(never.readAnswer(nil), 1)
        XCTAssertEqual(never.v1Writes(now: t.addingTimeInterval(5)), .allowed)
        // a device that saw "encrypted" with format 1 once, then reads a belfry.json without it
        let db = try Database.memory()
        let seen = try engine(db)
        seen.formatRead(1, at: t)
        XCTAssertEqual(seen.v1Writes(now: t.addingTimeInterval(5)), .allowed)
        seen.formatRead(nil, at: t.addingTimeInterval(10))
        XCTAssertNil(seen.readAnswer(nil), "the message is held, not sent as version 1")
        XCTAssertEqual(seen.v1Writes(now: t.addingTimeInterval(15)), .hold, "no version-1 key event either")
        seen.freshFormat = { [weak seen] in seen?.readAnswer(nil) }
        let f = await seen.sendFormat()
        XCTAssertNil(f)
        // on the next run too (enc-seen is kept)
        let again = try engine(db)
        again.formatRead(nil, at: t)
        XCTAssertEqual(again.v1Writes(now: t.addingTimeInterval(5)), .hold)
        // an explicit 1 read again lets it go on
        again.formatRead(1, at: t.addingTimeInterval(20))
        XCTAssertEqual(again.v1Writes(now: t.addingTimeInterval(25)), .allowed)
    }

    /// Read before the encryption has started (a cold start): the message waits, is not counted as
    /// one this device can't read, and opens by itself once it runs.
    func testAMessageReadBeforeTheEncryptionStartsOpensAfterIt() async throws {
        let (samEngine, samEnc) = try samOn()
        let cfg = samEngine.config
        let engine = SyncEngine(config: cfg, db: try Database.memory(), signer: try LocalSigner(secret: sk("lina")), localOnly: true,
                                attachmentsDir: URL(fileURLWithPath: NSTemporaryDirectory()))
        _ = engine.add(try ["L1", "L2", "L3", "LC1"].map(list), verify: false)
        let rumor = Enc.withId(NostrEvent(pubkey: K["sam"]!, createdAt: Int.now, kind: 14, tags: [["p", K["lina"]!]], content: "Before the start"))
        let made = try await samEnc.encrypt(rumor, people: [K["lina"]!])
        let out = try XCTUnwrap(made).events.filter { $0.hasTag("p", K["lina"]!) }
        _ = engine.add(out, verify: false)
        let dms = DirectMessages(engine: engine), conv = "n:" + K["sam"]!
        await dms.process()
        XCTAssertTrue(dms.thread(conv).isEmpty)
        XCTAssertEqual(dms.lockedWraps, 0, "counted as unreadable before the encryption ran")
        let enc = EncEngine(engine: engine, deviceSecret: sk("c1"))
        enc.assumeRead = true
        dms.enc = enc
        await dms.process()
        XCTAssertEqual(dms.thread(conv).map(\.text), ["Before the start"])
        XCTAssertEqual(dms.lockedWraps, 0)
    }

    func testFormat3MessageFiresOnMessageAndFilterSinceIsScoped() async throws {
        let (samEngine, samEnc) = try samOn()
        // Lina on device c1
        let cfg = samEngine.config
        let linaEngine = SyncEngine(config: cfg, db: try Database.memory(), signer: try LocalSigner(secret: sk("lina")), localOnly: true,
                                    attachmentsDir: URL(fileURLWithPath: NSTemporaryDirectory()))
        _ = linaEngine.add(try ["L1", "L2", "L3", "LC1"].map(list), verify: false)
        let linaEnc = EncEngine(engine: linaEngine, deviceSecret: sk("c1"))
        linaEnc.assumeRead = true
        let linaDms = DirectMessages(engine: linaEngine)
        linaDms.enc = linaEnc
        final class Seen: @unchecked Sendable { var msgs = [(String, String)]() }
        let seen = Seen()
        linaDms.onMessage = { conv, from in seen.msgs.append((conv, from)) }

        let t = Int.now
        let rumor = Enc.withId(NostrEvent(pubkey: K["sam"]!, createdAt: t, kind: 14, tags: [["p", K["lina"]!]], content: "Fast DM"))
        let encrypted = try await samEnc.encrypt(rumor, people: [K["lina"]!])
        let out = try XCTUnwrap(encrypted)
        let forLina = out.events.filter { $0.hasTag("p", K["lina"]!) }
        _ = linaEngine.add(forLina, verify: false)
        linaEnc.takeEnvelopes()
        await linaDms.process()
        XCTAssertEqual(seen.msgs.count, 1, "format-3 DM must fire onMessage to clear typing")
        XCTAssertEqual(seen.msgs.first?.0, "n:" + K["sam"]!)
        XCTAssertEqual(seen.msgs.first?.1, K["sam"]!)

        // Private-group 8572 with #h must NOT contaminate latestEncForMe()
        let groupMsg = NostrEvent(id: String(repeating: "f", count: 64), pubkey: K["sam"]!, createdAt: t + 9999, kind: Enc.msg,
                                  tags: [["h", "priv-1"], ["d", K["sam"]!], ["p", K["lina"]!]], content: "x")
        _ = linaEngine.add([groupMsg], verify: false)
        XCTAssertLessThan(linaEngine.latestEncForMe(), t + 9999, "group #h 8572 must not advance people #p since")
        XCTAssertEqual(linaEngine.latestEncForGroups(), t + 9999)

        // Once enc-caught-up is recorded, mainFilters scopes 8571/8572/8573 by since
        linaEngine.db.set("enc-caught-up", t)
        let mf = linaEnc.mainFilters()
        let msgF = mf.first { ($0["kinds"] as? [Int])?.contains(Enc.msg) == true }
        XCTAssertNotNil(msgF?["since"] as? Int, "live 8571/8572/8573 filter should use since after catch-up")
    }

    // ---- §16.6: a device that was removed ------------------------------------------------------

    /// d1 is named by L1 and L2; L3 (n 3) no longer names it.
    func testOnlyANewerSignedListProvesARemoval() throws {
        let b = try XCTUnwrap(v.str("belfry"))
        func proved(_ names: [String], _ device: String = "d1", account: String = "sam") throws -> Bool {
            Enc.removalProof(try names.map(list), belfry: b, account: K[account]!, device: Enc.pub(sk(device))) != nil
        }
        XCTAssertTrue(try proved(["L1", "L2", "L3"]))
        XCTAssertTrue(try proved(["L1", "L3"]), "a list between them may be missing")
        XCTAssertTrue(try proved(["L3", "L2"]), "in any order")
        XCTAssertFalse(try proved(["L1", "L2"]), "named by the newest")
        XCTAssertFalse(try proved(["L3"]), "no list held ever named it")
        XCTAssertFalse(try proved([]))
        XCTAssertFalse(try proved(["L1", "L3"], "d2"), "d2 is on the newest")
        XCTAssertFalse(try proved(["L1", "L2", "L3"], account: "lina"), "another account's lists")
        XCTAssertFalse(try proved(["L1", "other_signer"]), "not signed by the belfry")
        XCTAssertFalse(try proved(["L2", "wrong_prev_fork"]), "the same n is not newer")
        XCTAssertFalse(try proved(["L1", "L2", "wrong_prev_fork", "L3"]), "a fork below the newest: nothing is cleared")
        XCTAssertFalse(try proved(["L1", "content_not_empty"]), "a list that can't be read proves nothing")
        XCTAssertFalse(try proved(["L1", "bad_reader_tag"]), "named with a marker not known here is named")
        var forged = try list("L3"); forged.content = "x"
        XCTAssertNil(Enc.removalProof([try list("L1"), forged], belfry: b, account: K["sam"]!, device: Enc.pub(sk("d1"))), "changed after signing")
    }

    /// No relay at all, as for a session that ended while the app was closed.
    func testARemovedDeviceLearnsItWithoutTheRelay() async throws {
        let http = StubBelfry.session()
        func answer(_ o: [String: Any], _ status: Int = 200) throws { StubBelfry.enqueue(status, String(decoding: try JSONSerialization.data(withJSONObject: o), as: UTF8.self)) }
        let l3 = v.dict("lists").dict("valid").dict("L3").dict("event"), l2 = v.dict("lists").dict("valid").dict("L2").dict("event")
        let (_, d1) = try samOn("d1", lists: ["L1", "L2"])
        StubBelfry.reset()
        try answer(["removed": true, "why": "you", "at": 1_800_000_000, "by_name": " Sam's Mac ", "list": l3])
        var said = await d1.checkRemoved(http)
        XCTAssertEqual(said, .removed(at: 1_800_000_000, by: "Sam's Mac", others: true), "the list in the answer is the proof")
        let asked = try XCTUnwrap(StubBelfry.take())
        XCTAssertTrue(asked.url.hasSuffix("/sessions/removed"))
        XCTAssertTrue(asked.authorization.hasPrefix("Nostr "))
        try answer(["removed": true, "why": "you", "at": 1_800_000_000])
        said = await d1.checkRemoved(http)
        XCTAssertEqual(said, .closed(why: .you, at: 1_800_000_000), "the answer alone clears nothing")
        try answer(["removed": true, "why": "you", "at": 1_800_000_000, "list": l2])
        said = await d1.checkRemoved(http)
        XCTAssertEqual(said, .closed(why: .you, at: 1_800_000_000), "a list that names it")
        for why in ["app_off", "belfry", nil] as [String?] {
            var o: [String: Any] = ["removed": true, "at": 1_800_000_000, "list": l3]
            o["why"] = why
            try answer(o)
            said = await d1.checkRemoved(http)
            XCTAssertEqual(said, .closed(why: why == "app_off" ? .appOff : .belfry, at: 1_800_000_000), "not the person's own request (\(why ?? "not said")): nothing is cleared")
        }
        try answer(["removed": false, "list": l3])
        said = await d1.checkRemoved(http)
        XCTAssertEqual(said, .no, "a list alone clears nothing")
        try answer(["error": "signer"], 503)
        said = await d1.checkRemoved(http)
        XCTAssertEqual(said, .unknown)
        said = await d1.checkRemoved(http)
        XCTAssertEqual(said, .unknown, "no network")
        // removed while it was open: the newer list came by the relay, the answer needs none
        let (_, open) = try samOn("d1", lists: ["L1", "L2", "L3"])
        XCTAssertTrue(open.droppedByLists())
        try answer(["removed": true, "why": "you", "at": 5])
        said = await open.checkRemoved(http)
        XCTAssertEqual(said, .removed(at: 5, by: nil, others: true))
        // a device on the newest list, told it was removed by mistake
        let (_, d2) = try samOn("d2", lists: ["L1", "L2", "L3"])
        try answer(["removed": true, "why": "you", "at": 5, "list": l3])
        said = await d2.checkRemoved(http)
        XCTAssertEqual(said, .closed(why: .you, at: 5))
        StubBelfry.reset()
    }

    /// Signed in again with a new device key (d3) on the store d2 left: nothing d2 sealed is sent.
    func testWhatWaitedIsSealedByTheNewDevice() async throws {
        let (old, d2) = try samOn("d2", lists: ["L1", "L2", "L3", "LC1"])
        let db = old.db, sam = K["sam"]!, lina = K["lina"]!
        old.localHold = true // nothing leaves
        XCTAssertFalse(RemovedDevice.renew(db, device: d2.devicePub), "a store of an earlier version is only marked")
        db.set("enc-first-n", 2); db.set("session-device", "iPhone")
        func rumor(_ kind: Int, _ text: String) -> NostrEvent {
            Enc.withId(NostrEvent(pubkey: sam, createdAt: Int.now, kind: kind, tags: [["p", lina]], content: text))
        }
        func row(_ r: NostrEvent) -> Dm { var d = Dm(rid: r.id, conv: "n:" + lina, from: sam, mine: true, at: r.createdAt, kind: 14, text: r.content); d.pending = true; return d }
        let message = rumor(14, "Bread on Saturday?"), reaction = rumor(7, "👍"), bare = rumor(14, "Nothing kept of this")
        var kept = row(message); kept.rumor = Sealed.json(message)
        db.set("dm-items", [kept, row(bare)])
        db.set("dm-queued", [reaction.id: Sealed.json(reaction)])
        for r in [message, reaction, bare] {
            let made = try await d2.encrypt(r, people: [lina])
            for e in try XCTUnwrap(made).events { old.enqueueSigned(e, target: .main, dm: r.id) }
        }
        let note = old.enqueue(Draft(.groups, kind: 9, content: "In a group", tags: [["h", "g1"]]))

        let e = SyncEngine(config: old.config, db: db, signer: try LocalSigner(secret: sk("sam")), localOnly: true, attachmentsDir: URL(fileURLWithPath: NSTemporaryDirectory()))
        e.localHold = true
        let d = DirectMessages(engine: e)
        XCTAssertTrue(RemovedDevice.renew(db, device: Enc.pub(sk("d3"))))
        XCTAssertFalse(RemovedDevice.renew(db, device: Enc.pub(sk("d3"))), "once")
        XCTAssertNil(db.get("enc-first-n", as: Int.self))
        XCTAssertNil(db.get("session-device", as: String.self), "the new session is named again")
        let n = d.sealAnew()
        XCTAssertEqual(n.lost, 1, "the one of which nothing was kept")
        XCTAssertEqual(n.late, 2, "the message and the one in the group: written before, sent now, said")
        XCTAssertEqual(e.outboxItems().map(\.localId), [note], "nothing sealed by the old key is left; what is sealed when it goes stays")
        XCTAssertEqual(d.item(message.id)?.failed, DirectMessages.sealAgain)
        XCTAssertTrue(d.item(message.id).map(d.heldByEncryption) == true, "held: tried again like any held message")
        XCTAssertEqual(d.item(bare.id)?.failed, DirectMessages.noCopy)
        XCTAssertEqual(d.waitingAnew, [reaction.id])
        XCTAssertEqual(DirectMessages(engine: e).waitingAnew, [reaction.id], "kept over a start")

        // on the list (L5 names d3): the same message, with a new key made by d3, opens at Lina's
        _ = e.add([try list("L4"), try list("L5")], verify: false)
        let d3 = EncEngine(engine: e, deviceSecret: sk("d3"))
        d3.assumeRead = true
        let again = try await d3.encrypt(message, people: [lina])
        let out = try XCTUnwrap(again)
        let env = try XCTUnwrap(out.events.first { $0.kind == Enc.key && $0.hasTag("p", lina) })
        let k = try XCTUnwrap(try Enc.openPeopleEnvelope(device: sk("c1"), env)).rumor
        XCTAssertEqual(k.pubkey, Enc.pub(sk("d3")), "never a key the old device made")
        // a group: a key made for a set with the old device is not picked for the set that names the new one
        let l = Enc.pub(sk("c1")), oldSet = Enc.deviceSet([Enc.pub(sk("d2")), l]), nk = Enc.newKey()
        let held = [Enc.HeldKey(K: nk.K, k: nk.k, conv: "g:garden", mine: true, lists: oldSet, group: true, at: Int.now),
                    Enc.HeldKey(K: Enc.newKey().K, k: nk.k, conv: "g:garden", mine: false, lists: "", group: true, at: Int.now)]
        XCTAssertNotNil(Enc.pickKey(held, conv: "g:garden", lists: oldSet, now: Int.now), "the control")
        XCTAssertNil(Enc.pickKey(held, conv: "g:garden", lists: Enc.deviceSet([Enc.pub(sk("d3")), l]), now: Int.now))
        XCTAssertEqual(try Enc.openPeopleMessage(k: k.content, try XCTUnwrap(out.events.first { $0.kind == Enc.msg && $0.hasTag("p", lina) })).rumor.id, message.id)
    }

    /// Only what was written less than a day before goes by itself (the lead, 2026-12-26).
    func testWhatIsOlderThanADayWaitsForTryAgain() async throws {
        let (old, d2) = try samOn("d2", lists: ["L1", "L2", "L3", "LC1"])
        let db = old.db, sam = K["sam"]!, lina = K["lina"]!, now = Int.now
        old.localHold = true
        _ = RemovedDevice.renew(db, device: d2.devicePub)
        var rows = [Dm](), ids = [String: String]()
        for (name, age) in [("new", 3600), ("old", 3 * 86400)] {
            let r = Enc.withId(NostrEvent(pubkey: sam, createdAt: now - age, kind: 14, tags: [["p", lina]], content: name))
            var d = Dm(rid: r.id, conv: "n:" + lina, from: sam, mine: true, at: r.createdAt, kind: 14, text: name)
            d.pending = true; d.rumor = Sealed.json(r)
            rows.append(d); ids[name] = r.id
            let made = try await d2.encrypt(r, people: [lina])
            for e in try XCTUnwrap(made).events { old.enqueueSigned(e, target: .main, dm: r.id) }
            old.put(OutboxItem(localId: "local-" + name, target: .groups, kind: 9, content: name, tags: [["h", "g1"]], createdAt: now - age))
        }
        // a to-do step and a reaction in the conversation, an answer to an event and a reaction in a group
        for (name, kind, age) in [("step", 2101, 3 * 86400), ("fresh step", 2101, 3600), ("reaction", 7, 3 * 86400)] {
            let r = Enc.withId(NostrEvent(pubkey: sam, createdAt: now - age, kind: kind, tags: [["p", lina]], content: name))
            ids[name] = r.id
            let made = try await d2.encrypt(r, people: [lina])
            for e in try XCTUnwrap(made).events { old.enqueueSigned(e, target: .main, dm: r.id) }
        }
        var waiting = [String: String]()
        for (name, kind, age) in [("step", 2101, 3 * 86400), ("fresh step", 2101, 3600), ("reaction", 7, 3 * 86400)] {
            let r = Enc.withId(NostrEvent(pubkey: sam, createdAt: now - age, kind: kind, tags: [["p", lina]], content: name))
            waiting[r.id] = Sealed.json(r)
        }
        // edits in the conversation: of my own message, and of a to-do there
        for (name, target) in [("edit mine", ids["old"]!), ("edit step", String(repeating: "8", count: 64))] {
            let r = Enc.withId(NostrEvent(pubkey: sam, createdAt: now - 3 * 86400, kind: 1010, tags: [["p", lina], ["e", target]], content: name))
            ids[name] = r.id
            waiting[r.id] = Sealed.json(r)
            let made = try await d2.encrypt(r, people: [lina])
            for e in try XCTUnwrap(made).events { old.enqueueSigned(e, target: .main, dm: r.id) }
        }
        db.set("dm-queued", waiting)
        for (name, kind, age) in [("answer", 31925, 3 * 86400), ("fresh answer", 31925, 3600), ("group reaction", 7, 3 * 86400), ("expense", 2110, 3 * 86400)] {
            old.put(OutboxItem(localId: "local-" + name, target: .groups, kind: kind, content: "", tags: [["h", "g1"]], createdAt: now - age))
        }
        // edits: of my own message and thread reply, of one still waiting; of my own and Lina's to-do, of
        // Lina's message, of something this phone does not hold
        func there(_ kind: Int, _ by: String, _ text: String) -> NostrEvent {
            Enc.withId(NostrEvent(pubkey: by, createdAt: now - 4 * 86400, kind: kind, tags: [["h", "g1"]], content: text))
        }
        let posts = [("edit", there(9, sam, "a")), ("edit reply", there(1111, sam, "b")), ("edit todo", there(2100, sam, "c")),
                     ("edit her todo", there(2100, lina, "d")), ("edit hers", there(9, lina, "e")), ("edit expense", there(2110, sam, "f"))]
        XCTAssertTrue(db.write(posts.map { $0.1 }))
        for (name, id) in posts.map({ ($0.0, $0.1.id) }) + [("edit waiting", "local-new"), ("edit unknown", String(repeating: "9", count: 64))] {
            old.put(OutboxItem(localId: "local-" + name, target: .groups, kind: 1010, content: "x", tags: [["h", "g1"], ["e", id]], createdAt: now - 3 * 86400))
        }
        old.put(OutboxItem(localId: "local-fresh edit todo", target: .groups, kind: 1010, content: "x", tags: [["h", "g1"], ["e", posts[2].1.id]], createdAt: now - 3600))
        // a group made on this phone, waiting too; and changes to one that is there
        for (i, x) in [("made", 9007, "g2"), ("name", 9002, "g2"), ("person", 9000, "g2"), ("closed", 9002, "g2"), ("person out", 9001, "g2"), ("other name", 9002, "g1"), ("other person", 9000, "g1")].enumerated() {
            old.put(OutboxItem(localId: "local-" + x.0, target: .groups, kind: x.1, content: "", tags: [["h", x.2]], createdAt: now - 3 * 86400 + i))
        }
        // out to Lina long ago, only this account's own copy was left
        var sent = Dm(rid: String(repeating: "c", count: 64), conv: "n:" + lina, from: sam, mine: true, at: now - 5 * 86400, kind: 14, text: "sent")
        sent.pending = false
        rows.append(sent)
        db.set("dm-items", rows)

        let e = SyncEngine(config: old.config, db: db, signer: try LocalSigner(secret: sk("sam")), localOnly: true, attachmentsDir: URL(fileURLWithPath: NSTemporaryDirectory()))
        e.localHold = true
        let d = DirectMessages(engine: e)
        XCTAssertTrue(RemovedDevice.renew(db, device: Enc.pub(sk("d3"))))
        let n = d.sealAnew()
        XCTAssertEqual(n.lost, 2, "the old one in the conversation and the old one in the group")
        XCTAssertEqual(n.late, 2)
        XCTAssertEqual(d.item(ids["new"]!)?.failed, DirectMessages.sealAgain)
        XCTAssertEqual(d.item(ids["old"]!)?.failed, DirectMessages.tooOld)
        XCTAssertNotNil(d.item(ids["old"]!)?.rumor, "Try again has what it needs")
        XCTAssertNil(d.item(sent.rid)?.failed, "what the others have is not marked")
        XCTAssertEqual(e.pending("local-new")?.status, .queued)
        XCTAssertEqual(e.pending("local-old")?.status, .failed)
        XCTAssertEqual(Set(e.outboxItems().map(\.localId)), ["local-new", "local-old", "local-fresh answer", "local-group reaction", "local-expense",
                                                             "local-edit", "local-edit reply", "local-edit waiting", "local-fresh edit todo",
                                                             "local-made", "local-name", "local-person", "local-closed", "local-person out"],
                       "nothing the old key sealed, and no answer that could beat a newer one")
        XCTAssertEqual(d.waitingAnew, [ids["fresh step"]!, ids["reaction"]!, ids["edit mine"]!], "an old step is dropped, a reaction and an edit of my own message go")
        d.retryHeld()
        XCTAssertEqual(d.item(ids["old"]!)?.failed, DirectMessages.tooOld, "never by itself")
        d.retry(try XCTUnwrap(d.item(ids["old"]!)))
        XCTAssertNil(d.item(ids["old"]!)?.failed, "Try again sends it")
    }

    /// An account that is not open: judged from its store alone.
    func testAnAccountThatIsNotOpenIsJudgedFromItsStore() throws {
        let db = try Database.memory()
        _ = db.add([try list("L1"), try list("L2"), try list("LC1")])
        let lists = db.events(kind: Enc.list), b = v.str("belfry"), d1 = Enc.pub(sk("d1"))
        XCTAssertEqual(lists.count, 3)
        func said(_ o: [String: Any]) throws -> RemovedDevice.Verdict {
            RemovedDevice.judge(RemovedDevice.read(try JSONSerialization.data(withJSONObject: o)), lists: lists, belfry: b, listedBy: b, account: K["sam"]!, device: d1)
        }
        let l3 = v.dict("lists").dict("valid").dict("L3").dict("event")
        XCTAssertEqual(try said(["removed": true, "why": "you", "at": 7, "list": l3]), .removed(at: 7, by: nil, others: true))
        XCTAssertEqual(try said(["removed": true, "why": "app_off", "at": 7, "list": l3]), .closed(why: .appOff, at: 7))
        XCTAssertEqual(try said(["removed": true, "why": "you", "at": 7]), .closed(why: .you, at: 7))
        XCTAssertEqual(try said(["removed": false]), .no)
        XCTAssertEqual(try said(["error": "signer"]), .unknown)
        // never listed: closed, not cleared
        XCTAssertEqual(RemovedDevice.judge(RemovedDevice.read(try JSONSerialization.data(withJSONObject: ["removed": true, "why": "you", "list": l3])),
                                           lists: [], belfry: b, listedBy: b, account: K["sam"]!, device: d1), .closed(why: .you, at: 0))
    }

    /// The key in belfry.json was swapped: its owner signs a list with this device and one without it, and
    /// the answer says "you". Nothing is cleared (docs/encrypted.md §16.6, by which key the lists are judged).
    func testASwappedBelfryKeyClearsNothing() async throws {
        let sam = K["sam"]!, d1 = Enc.pub(sk("d1")), old = try XCTUnwrap(v.str("belfry")), new = Enc.pub(sk("swapped"))
        let one = try Enc.signWith(sk("swapped"), kind: Enc.list, createdAt: 1_900_000_000, tags: [["p", sam], ["n", "1"], ["device", d1]], content: "")
        let two = try Enc.signWith(sk("swapped"), kind: Enc.list, createdAt: 1_900_000_001, tags: [["p", sam], ["n", "2"], ["prev", one.id], ["device", Enc.pub(sk("d2"))]], content: "")
        XCTAssertNotNil(Enc.removalProof([one, two], belfry: new, account: sam, device: d1), "the control: by themselves they would prove it")
        let you: [String: Any] = ["removed": true, "why": "you", "at": 7, "list": try JSONSerialization.jsonObject(with: Data(two.json.utf8))]
        let answer = String(decoding: try JSONSerialization.data(withJSONObject: you), as: UTF8.self)
        func opened(_ db: Database, _ key: String) throws -> EncEngine {
            var cfg = BelfryConfig.defaults(domain: "example.org")
            cfg.belfryKey = key; cfg.encryptedFormat = 3
            db.set("config", cfg)
            return EncEngine(engine: SyncEngine(config: cfg, db: db, signer: try LocalSigner(secret: sk("sam")), localOnly: true,
                                                attachmentsDir: URL(fileURLWithPath: NSTemporaryDirectory())), deviceSecret: sk("d1"))
        }
        StubBelfry.reset()
        defer { StubBelfry.reset() }
        let db = try Database.memory()
        let first = try opened(db, old)
        _ = first.engine.add([try list("L1"), try list("L2")])
        StubBelfry.enqueue(200, #"{"removed": false}"#)
        var said = await first.checkRemoved(StubBelfry.session())
        XCTAssertEqual(said, .no)
        XCTAssertEqual(db.get("enc-listed-by", as: String.self), old)

        // swapped while the app runs: belfry.json is read again, the lists come
        var swapped = first.engine.config; swapped.belfryKey = new
        db.set("config", swapped)
        _ = first.engine.add([one, two])
        StubBelfry.enqueue(200, answer)
        said = await first.checkRemoved(StubBelfry.session())
        XCTAssertEqual(said, .closed(why: .you, at: 7))
        // and at the next start, which takes the new key for everything else
        let next = try opened(db, new)
        // a changed key ALONE closes nothing (belfry, 2026-12-26): not removed, no answer, not known there
        for (status, body, want) in [(200, #"{"removed": false}"#, RemovedDevice.Verdict.no), (503, #"{"error": "signer"}"#, .unknown), (404, #"{"error": "unknown"}"#, .unknown)] {
            StubBelfry.enqueue(status, body)
            said = await next.checkRemoved(StubBelfry.session())
            XCTAssertEqual(said, want, "the key changed, the session goes on as before")
        }
        said = await next.checkRemoved(StubBelfry.session())
        XCTAssertEqual(said, .unknown, "no network")
        XCTAssertNotNil(Enc.removalProof(next.engine.snapshot().filter { $0.kind == Enc.list }, belfry: new, account: sam, device: d1))
        StubBelfry.enqueue(200, answer)
        said = await next.checkRemoved(StubBelfry.session())
        XCTAssertEqual(said, .closed(why: .you, at: 7))
        XCTAssertEqual(db.get("enc-listed-by", as: String.self), old, "never replaced by a later one")
        // the old key's own proof doesn't count either once the belfry goes by another key
        _ = next.engine.add([try list("L3")])
        StubBelfry.enqueue(200, answer)
        said = await next.checkRemoved(StubBelfry.session())
        XCTAssertEqual(said, .closed(why: .you, at: 7))
        // an account that is not open: its store alone
        let store = try Database.memory()
        _ = store.add([try list("L1"), try list("LC1")])
        func by() -> String? { RemovedDevice.listedBy(store, lists: store.events(kind: Enc.list), account: sam, device: d1) }
        XCTAssertEqual(by(), old)
        _ = store.add([one, two])
        XCTAssertEqual(by(), old, "never replaced by a later one")
        XCTAssertEqual(RemovedDevice.judge(RemovedDevice.read(Data(answer.utf8)), lists: store.events(kind: Enc.list), belfry: new, listedBy: old, account: sam, device: d1),
                       .closed(why: .you, at: 7))
    }

    /// The key was swapped before this version came: lists by two keys name this phone. Neither is believed
    /// (belfry-encryption, 2026-12-26).
    func testListsByTwoKeysClearNothing() async throws {
        let sam = K["sam"]!, d1 = Enc.pub(sk("d1")), new = Enc.pub(sk("swapped")), db = try Database.memory()
        let one = try Enc.signWith(sk("swapped"), kind: Enc.list, createdAt: 1_900_000_000, tags: [["p", sam], ["n", "1"], ["device", d1]], content: "")
        let two = try Enc.signWith(sk("swapped"), kind: Enc.list, createdAt: 1_900_000_001, tags: [["p", sam], ["n", "2"], ["prev", one.id], ["device", Enc.pub(sk("d2"))]], content: "")
        var cfg = BelfryConfig.defaults(domain: "example.org")
        cfg.belfryKey = new; cfg.encryptedFormat = 3
        db.set("config", cfg)
        let e = SyncEngine(config: cfg, db: db, signer: try LocalSigner(secret: sk("sam")), localOnly: true, attachmentsDir: URL(fileURLWithPath: NSTemporaryDirectory()))
        _ = e.add([try list("L1"), one])
        StubBelfry.reset()
        defer { StubBelfry.reset() }
        StubBelfry.enqueue(200, #"{"removed": true, "why": "you", "at": 7, "list": \#(two.json)}"#)
        let said = await RemovedDevice.check(e, device: sk("d1"), StubBelfry.session())
        XCTAssertEqual(said, .closed(why: .you, at: 7))
        XCTAssertNotNil(Enc.removalProof([one, two], belfry: new, account: sam, device: d1), "the control: the new key's lists alone would prove it")
        // for good, also if the old key's list is gone later; a new sign-in starts afresh
        XCTAssertNil(RemovedDevice.listedBy(db, lists: [one], account: sam, device: d1))
        _ = RemovedDevice.renew(db, device: d1); _ = RemovedDevice.renew(db, device: Enc.pub(sk("d3")))
        XCTAssertNil(db.get("enc-listed-by", as: String.self))
    }

    /// A closed account lies where no earlier version looks, and comes back whole into another place.
    func testAClosedAccountIsPutAwayAndComesBack() throws {
        let fm = FileManager.default, support = fm.temporaryDirectory.appendingPathComponent("closed-" + Crypto.random(4).hex)
        defer { try? fm.removeItem(at: support) }
        let files = support.appendingPathComponent("attachments/dm")
        try fm.createDirectory(at: files, withIntermediateDirectories: true)
        let mine = String(repeating: "a", count: 64), other = String(repeating: "b", count: 64)
        for n in [mine, other] { try Data(n.utf8).write(to: files.appendingPathComponent(n)) }
        try fm.createDirectory(at: support.appendingPathComponent("recordings@a2"), withIntermediateDirectories: true)
        try Data("sound".utf8).write(to: support.appendingPathComponent("recordings@a2/recording-1.caf"))
        let db = try Database(path: support.appendingPathComponent("belfry-example.org@a2.sqlite").path)
        db.set("kept", [mine])
        var waits = Dm(rid: "r1", conv: "n:x", from: "me", mine: true, at: 1, kind: 14, text: "Hi"), out = waits
        waits.pending = true; out.rid = "r2"
        db.set("dm-items", [waits, out])
        db.putOutbox(OutboxItem(target: .groups, kind: 9, content: "Hi all", tags: [["h", "g"]], createdAt: 1))
        db.putOutbox(OutboxItem(target: .groups, kind: 7, content: "+", tags: [["h", "g"]], createdAt: 1))
        db.close()
        db.set("late", 1) // after the close: nothing happens
        XCTAssertNil(db.get("kept", as: [String].self))
        let settings: [String: Any] = ["belfry-draft@a2:c:garden": "A draft", "belfry-last-tab@a2": "town", "belfry-push-token-registered@a2": "t",
                                       "belfry-draft:c:garden": "another's", "belfry-last-tab": "home"]
        XCTAssertEqual(try ClosedPlace.putAway("p1", slot: "a2", domain: "example.org", support: support, settings: settings), 2, "messages only, those that have not gone")
        let inside = try fm.subpathsOfDirectory(atPath: support.appendingPathComponent("closed").path)
        XCTAssertTrue(inside.contains("p1/attachments/dm/" + mine)); XCTAssertFalse(inside.contains("p1/attachments/dm/" + other), "another account's file")
        XCTAssertNil(AccountPlace.slot(ofFile: "closed"), "no version's emptying touches it")
        // the place was emptied; another belfry name, another slot
        for f in ["belfry-example.org@a2.sqlite", "attachments/dm/" + mine, "recordings@a2"] { try fm.removeItem(at: support.appendingPathComponent(f)) }
        let back = try ClosedPlace.bringBack("p1", slot: "", domain: "example.net", support: support)
        XCTAssertEqual(back as? [String: String], ["belfry-draft:c:garden": "A draft", "belfry-last-tab": "town"], "not what belonged to the old session")
        XCTAssertEqual(try Database(path: support.appendingPathComponent("belfry-example.net.sqlite").path).get("kept", as: [String].self), [mine])
        XCTAssertTrue(fm.fileExists(atPath: files.appendingPathComponent(mine).path))
        XCTAssertTrue(fm.fileExists(atPath: support.appendingPathComponent("recordings@first/recording-1.caf").path))
        XCTAssertThrowsError(try ClosedPlace.putAway("p2", slot: "a9", domain: "x", support: URL(fileURLWithPath: "/dev/null/x"), settings: [:]), "no room: said, nothing removed")

        var e = AccountEntry(slot: "a2", domain: "example.org", pubkey: K["sam"])
        e.names = ["example.org", "example.net"]
        let p = ClosedPlace(entry: e, why: .belfry)
        XCTAssertEqual(try JSONDecoder().decode(ClosedPlace.self, from: JSONEncoder().encode(p)), p)
        XCTAssertTrue(p.opens(for: K["sam"], domain: "example.net", names: []))
        XCTAssertFalse(p.opens(for: K["lina"], domain: "example.org", names: []), "another person never opens it")
        XCTAssertFalse(p.opens(for: nil, domain: "example.org", names: []))
    }
}
