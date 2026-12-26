import XCTest
@testable import BelfryCore

private func sk(_ name: String) -> Data { Crypto.sha256(Data(("belfry-vector:" + name).utf8)) }

/// Every case of vectors/group-key-packs.json (made by Android): what is held and what is set aside
/// after each step. This device is Sam's d4; the packs come from d2, the envelopes from Lina's c1.
final class GroupKeyPacksTests: XCTestCase {
    func testSharedCases() async throws {
        let v = try vector("group-key-packs"), enc = try vector("encrypted")
        let K = try XCTUnwrap(enc["keys"] as? [String: String]), sam = K["sam"]!, d4 = K["d4"]!
        let lists = enc.dict("lists").dict("valid")
        let relay = try LocalSigner(secret: sk("groups-relay")), stranger = try LocalSigner(secret: sk("other")), lina = try LocalSigner(secret: sk("lina"))
        let cases = v.list("cases")
        XCTAssertEqual(cases.count, 21)
        for c in cases {
            let name = c.str("name")!
            var made = [String: (k: String, K: String)]()
            func key(_ n: String) -> (k: String, K: String) { if let x = made[n] { return x }; let x = Enc.newKey(); made[n] = x; return x }
            func names(_ s: Set<String>) -> [String] { s.map { K in made.first { $0.value.K == K }?.key ?? "?" }.sorted() }
            var cfg = BelfryConfig.defaults(domain: "example.org")
            cfg.belfryKey = enc.str("belfry")
            cfg.encryptedFormat = 3
            let e = SyncEngine(config: cfg, db: try Database.memory(), signer: try LocalSigner(secret: sk("sam")), localOnly: true,
                               attachmentsDir: URL(fileURLWithPath: NSTemporaryDirectory()))
            _ = e.add(try ["L1", "L2", "L3", "L4", "LC1"].map { try event(lists.dict($0)["event"]) }, verify: false)
            func envelope(_ n: String, _ g: String) throws {
                for t in try Enc.groupEnvelopes(maker: sk("c1"), k: key(n).k, group: g, devices: [K["c1"]!, d4], lists: Enc.listsHash([])) {
                    XCTAssertEqual(e.add([try lina.signNow(t)], verify: true).count, 1, name)
                }
            }
            // what an earlier version kept: a key from a pack without its envelope's claimed set
            var stored = [EncEngine.KeyRec]()
            for s in c.list("stored_before") {
                let n = s.str("key")!, g = s.str("group")!, from = s["from"] as? [String] ?? []
                let held = Enc.HeldKey(K: key(n).K, k: key(n).k, conv: "g:" + g, mine: false, lists: "", group: true, at: 5000)
                stored.append(EncEngine.KeyRec(held: held, claimed: from.contains("pack") ? nil : Enc.deviceSet([K["c1"]!, d4])))
                if from.contains("envelope") { try envelope(n, g) }
            }
            if !stored.isEmpty { e.db.set("enc-keys", stored) }

            var says = [String: String]()
            func answer(_ asked: [String]) -> [String: Set<String>]? {
                var got = [NostrEvent]()
                for g in asked {
                    let word = says[g] ?? "nothing", by = word == "signed by somebody else" ? stranger : relay
                    if ["no answer", "not complete"].contains(word) { return nil }
                    if word == "nothing" { continue }
                    if let x = try? by.signNow(EventTemplate(kind: 39000, content: "", tags: [["d", g]], createdAt: 100)) { got.append(x) }
                    let people: [String]? = word == "names me" || word == "signed by somebody else" ? [sam, K["lina"]!] : word == "without me" ? [K["lina"]!] : nil
                    if let people, let x = try? by.signNow(EventTemplate(kind: 39002, content: "", tags: [["d", g]] + people.map { ["p", $0] }, createdAt: 100)) { got.append(x) }
                }
                return Dictionary(uniqueKeysWithValues: asked.compactMap { g in EncEngine.saidOf(got, group: g, relayKey: relay.pubkey).map { (g, $0) } })
            }
            func start() -> EncEngine {
                let x = EncEngine(engine: e, deviceSecret: sk("d4"))
                x.assumeRead = true
                return x
            }
            var on = start()
            for (i, s) in c.list("steps").enumerated() {
                let what = s.str("do")!, at = "\(name), step \(i + 1) (\(what))"
                switch what {
                case "relay": says = s["groups"] as? [String: String] ?? [:]
                case "pack":
                    let keys = s.list("keys").map { x -> Enc.PackKey in let n = key(x.str("key")!); return .group(k: n.k, K: n.K, group: x.str("group")!) }
                    XCTAssertFalse(e.add(try Enc.packs(sharer: sk("d2"), account: sam, to: d4, keys: keys), verify: true).isEmpty, at)
                    on.readMembers = nil // read below, so that nothing runs beside the test
                    on.takeEnvelopes()
                    on.readMembers = { answer($0) }
                    await on.lookAgain()
                case "envelope":
                    try envelope(s.str("key")!, s.str("group")!)
                    _ = on.groupKey(s.str("group")!, key(s.str("key")!).K) // as a message under it does
                case "look":
                    on.readMembers = { answer($0) }
                    await on.lookAgain()
                case "restart":
                    on = start()
                    on.takeEnvelopes()
                    on.readMembers = { answer($0) }
                    await on.lookAgain()
                case "share":
                    on.readMembers = { answer($0) }
                    let groups = await on.groupsToGive()
                    if s["try_again"] as? Bool == true { XCTAssertNil(groups, at) } else {
                        let given = on.packKeys(groups: try XCTUnwrap(groups, at)).compactMap { p -> String? in if case .group(_, let K, _) = p { return K }; return nil }
                        XCTAssertEqual(names(Set(given)), (s["gives"] as? [String] ?? []).sorted(), at + ": given")
                    }
                default: XCTFail("a step this test does not know: " + what)
                }
                if let held = s["held"] as? [String] { XCTAssertEqual(names(on.heldKeys), held.sorted(), at + ": held") }
                if let aside = s["aside"] as? [String] { XCTAssertEqual(names(on.asideKeys), aside.sorted(), at + ": aside") }
            }
        }
    }
}
