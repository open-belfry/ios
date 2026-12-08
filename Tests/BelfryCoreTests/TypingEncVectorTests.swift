import XCTest
@testable import BelfryCore

// docs/typing.md §7 (kind 28572): vectors/typing-encrypted.json from the web chat (open-belfry/chat
// f70f79d, sha256 44deb3b1…929b), copied byte for byte. Same accounts, devices and lists as
// vectors/encrypted.json.

final class TypingEncVectorTests: XCTestCase {
    func testTypingEncryptedVectors() throws {
        let v = try vector("typing-encrypted")
        let keys = (v["keys"] as? [String: String]) ?? [:]
        let belfry = v.str("belfry")!
        let lists = try events(v["lists"])
        let devices: (String) -> Enc.Devices = { a in Enc.chainOf(lists, belfry: belfry, account: a).map { .chain($0) } ?? .unknown }
        let skew = v["skew"] as? Int
        XCTAssertEqual(skew, Int(Typing.skew))
        XCTAssertNotNil(keys["sam"])

        // people: send = one copy per OTHER person, tags p then d = alias(K, person)
        let p = v.dict("people")
        let K = p.str("K")!, k = p.str("k")!
        let send = p.dict("send")
        let sent = try events(send["events"])
        XCTAssertEqual(sent.count, send["expect_count"] as? Int)
        XCTAssertEqual(sent.map(\.tags), (send["expect_tags"] as? [[[String]]]) ?? [])
        for a in send.list("expect_aliases") { XCTAssertEqual(Enc.alias(K, a.str("account")!), a.str("alias")) }
        let rumor = try event(send["rumor"])
        for e in sent {
            XCTAssertEqual(e.kind, Enc.typing)
            XCTAssertEqual(try Enc.openPeopleMessage(k: k, e).rumor.id, rumor.id)
        }
        // what this app makes for the same rumor and key: the same tags, opening the same way
        let mine = try Enc.peopleMessage(device: Crypto.sha256(Data("belfry-vector:d2".utf8)), rumor: rumor, K: K,
                                         people: rumor.tagValues("p"), me: rumor.pubkey, kind: Enc.typing)
        XCTAssertEqual(mine.map(\.tags), sent.map(\.tags))
        XCTAssertTrue(mine.allSatisfy { (try? Enc.openPeopleMessage(k: k, $0).rumor.id) == rumor.id })
        for c in p.list("read") {
            let got = Enc.readTyping(try event(c["message"]), k: c.str("k")!, keyPeople: p.str("key_people")!, devices: devices,
                                     me: c.str("me")!, now: c["now"] as! Int)
            check(got, c["expect"], c.str("name")!)
        }

        // group: one 28572 by the account, tags h then d = K, content the seal
        let g = v.dict("group")
        let gs = try event(g.dict("send")["event"])
        XCTAssertEqual(gs.kind, Enc.typing)
        XCTAssertEqual(gs.tags, [["h", g.str("group")!], ["d", g.str("K")!]])
        XCTAssertEqual(gs.tags, (g.dict("send")["expect_tags"] as? [[String]]) ?? [])
        for c in g.list("read") {
            let got = Enc.readTyping(try event(c["message"]), k: c.str("k")!, group: g.str("group")!, devices: devices,
                                     me: c.str("me")!, now: c["now"] as! Int)
            check(got, c["expect"], c.str("name")!)
        }
    }

    private func check(_ got: Enc.TypingSeen?, _ want: Any?, _ name: String) {
        guard let w = want as? [String: Any] else { return XCTAssertNil(got, name) }
        guard let got else { return XCTFail("dropped: \(name)") }
        XCTAssertEqual(got.from, w["from"] as? String, name)
        XCTAssertEqual(got.at, w["at"] as? Int, name)
        XCTAssertEqual(got.stop, w["stop"] as? Bool, name)
        XCTAssertEqual(got.peers, (w["peers"] as? [String])?.sorted(), name)
        XCTAssertEqual(got.h, w["h"] as? String, name)
        XCTAssertEqual(got.root, w["root"] as? String, name)
    }
}
