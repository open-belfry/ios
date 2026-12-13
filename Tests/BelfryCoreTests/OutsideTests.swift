import Foundation
import XCTest
@testable import BelfryCore

/// Outside messages (server docs/outside-messages.md, MSG-95…103): message requests as
/// vectors/outside-requests.json (the web's chat vectors, copied unchanged), and which outside copy
/// is believed: only a format-3 copy whose rumor is by the belfry key (§3).
final class OutsideTests: XCTestCase {
    // ---- vectors/outside-requests.json ----

    private func people(_ v: Any?, _ keys: [String: String]) -> OutsidePeople {
        var o = [String: Any]()
        for (name, e) in v as? [String: Any] ?? [:] { o[keys[name] ?? name] = e }
        return OutsideRequests.read(o)
    }

    func testVectorsPlace() throws {
        let v = try vector("outside-requests")
        let keys = try XCTUnwrap(v["keys"] as? [String: String])
        for c in try XCTUnwrap(v["place"] as? [[String: Any]]) {
            let p = people(c["people"], keys)
            let got = OutsideRequests.place(p, key: keys[c["key"] as! String]!, at: c["at"] as! Int, iWrote: c["i_wrote"] as! Bool)
            XCTAssertEqual(got.rawValue, c["place"] as? String, c["name"] as? String ?? "")
        }
    }

    func testVectorsRead() throws {
        let v = try vector("outside-requests")
        let keys = try XCTUnwrap(v["keys"] as? [String: String])
        for c in try XCTUnwrap(v["read"] as? [[String: Any]]) {
            var stored: Any? = c["stored"]
            if let o = stored as? [String: Any] { var m = [String: Any](); for (k, e) in o { m[keys[k] ?? k] = e }; stored = m }
            XCTAssertEqual(OutsideRequests.read(stored), people(c["people"], keys), c["name"] as? String ?? "")
        }
    }

    func testVectorsMerge() throws {
        let v = try vector("outside-requests")
        let keys = try XCTUnwrap(v["keys"] as? [String: String])
        for c in try XCTUnwrap(v["merge"] as? [[String: Any]]) {
            let got = OutsideRequests.merge(people(c["a"], keys), people(c["b"], keys))
            XCTAssertEqual(got, people(c["people"], keys), c["name"] as? String ?? "")
            // the other order gives the same (two devices agree)
            XCTAssertEqual(OutsideRequests.merge(people(c["b"], keys), people(c["a"], keys)), got, c["name"] as? String ?? "")
        }
    }

    func testVectorsDecide() throws {
        let v = try vector("outside-requests")
        let keys = try XCTUnwrap(v["keys"] as? [String: String])
        for c in try XCTUnwrap(v["decide"] as? [[String: Any]]) {
            let s = try XCTUnwrap(OutsideEntry.State(rawValue: c["s"] as! String))
            let got = OutsideRequests.decide(people(c["people"], keys), key: keys[c["key"] as! String]!, s, now: c["now"] as! Int, upto: c["upto"] as? Int)
            XCTAssertEqual(got, people(c["people_after"], keys), c["name"] as? String ?? "")
        }
    }

    func testLimitsPruneOldestDeletedThenAcceptedNeverBlocked() throws {
        let v = try vector("outside-requests")
        let limits = try XCTUnwrap(v["limits"] as? [String: Any])
        XCTAssertEqual(limits["max_entries"] as? Int, OutsideRequests.maxEntries)
        var p = OutsidePeople()
        func k(_ i: Int) -> String { String(format: "%064x", i) }
        for i in 0..<1000 { p[k(i)] = OutsideEntry(s: .blocked, at: i) }
        for i in 1000..<1600 { p[k(i)] = OutsideEntry(s: .accepted, at: i) }
        for i in 1600..<2003 { p[k(i)] = OutsideEntry(s: .deleted, at: i, upto: i) }
        let out = OutsideRequests.prune(p)
        XCTAssertEqual(out.count, 2000)
        XCTAssertNil(out[k(1600)]); XCTAssertNil(out[k(1602)]); XCTAssertNotNil(out[k(1603)])
        XCTAssertEqual(out.values.filter { $0.s == .blocked }.count, 1000)
    }

    func testKeptInSettingsWithUnknownKeys() throws {
        var s = try XCTUnwrap(MySettings.parse(#"{"v":1,"read_receipts":false,"future":{"x":1}}"#))
        let k = String(repeating: "1", count: 64)
        s.outsidePeople = OutsideRequests.decide(s.outsidePeople, key: k, .deleted, now: 100, upto: 95)
        let again = try XCTUnwrap(MySettings.parse(s.serialize()))
        XCTAssertEqual(again.outsidePeople[k], OutsideEntry(s: .deleted, at: 100, upto: 95))
        XCTAssertEqual(again.extra["future"], #"{"x":1}"#)
        XCTAssertFalse(again.readReceipts)
    }

    // ---- §3 / §4: whose message it is ----

    let me = String(repeating: "a", count: 64)
    let belfry = String(repeating: "b", count: 64)
    let them = String(repeating: "c", count: 64)
    let stranger = String(repeating: "d", count: 64)

    private func rumor(_ pubkey: String, _ tags: [Tag], kind: Int = 14) -> NostrEvent {
        GiftWrap.rumor(kind: kind, pubkey: pubkey, tags: tags, content: "Hi Sam!", createdAt: 1000)
    }

    func testABelfryCopyIsTheirMessageInTheirConversation() throws {
        let r = rumor(belfry, [["p", me], ["outside", "nip04"], ["outside-from", them], ["outside-id", "x1"]])
        let d = try XCTUnwrap(DmReader.dm(from: r, me: me, bridge: nil, known: [], belfryKey: belfry, trusted: true))
        XCTAssertEqual(d.conv, "x:" + them)
        XCTAssertEqual(d.from, them)
        XCTAssertFalse(d.mine)
        XCTAssertEqual(d.outsideId, "x1")
        XCTAssertEqual(d.outside, "nip04")
    }

    func testAForgedOutsideFromIsDropped() {
        // by somebody else than the belfry key: nothing shown (not even as their own message)
        let forged = rumor(stranger, [["p", me], ["outside-from", them], ["outside-id", "x1"]])
        XCTAssertNil(DmReader.dm(from: forged, me: me, bridge: nil, known: [], belfryKey: belfry, trusted: true))
        // the belfry key's rumor, but not opened as format 3 (an old-style gift wrap, shared history)
        let copy = rumor(belfry, [["p", me], ["outside-from", them]])
        XCTAssertNil(DmReader.dm(from: copy, me: me, bridge: nil, known: [], belfryKey: belfry, trusted: false))
        // no belfry key known: never believed
        XCTAssertNil(DmReader.dm(from: copy, me: me, bridge: nil, known: [], belfryKey: nil, trusted: true))
        // a file from outside (kind 15): not in v1
        XCTAssertNil(DmReader.dm(from: rumor(belfry, [["p", me], ["outside-from", them]], kind: DmFiles.kind), me: me, bridge: nil, known: [], belfryKey: belfry, trusted: true))
        // a key that is not a key
        XCTAssertNil(DmReader.dm(from: rumor(belfry, [["p", me], ["outside-from", "npub1xyz"]]), me: me, bridge: nil, known: [], belfryKey: belfry, trusted: true))
    }

    func testMyAnswerIsInTheirConversation() throws {
        let r = rumor(me, [["p", belfry], ["outside-to", them], ["e", "x1", "", "reply"]])
        let d = try XCTUnwrap(DmReader.dm(from: r, me: me, bridge: nil, known: [], belfryKey: belfry, trusted: true))
        XCTAssertEqual(d.conv, "x:" + them)
        XCTAssertTrue(d.mine)
        XCTAssertEqual(d.outside, "nip17")
        // outside-to by somebody else: dropped
        XCTAssertNil(DmReader.dm(from: rumor(stranger, [["p", me], ["outside-to", them]]), me: me, bridge: nil, known: [], belfryKey: belfry, trusted: true))
    }

    func testAnOrdinaryMessageIsUnchanged() throws {
        let d = try XCTUnwrap(DmReader.dm(from: rumor(stranger, [["p", me]]), me: me, bridge: nil, known: [], belfryKey: belfry, trusted: false))
        XCTAssertEqual(d.conv, "n:" + stranger)
    }

    func testAnswerTags() {
        var theirs = Dm(rid: "r", conv: "x:" + them, from: them, mine: false, at: 1, kind: 14, text: "")
        theirs.outsideId = "x9"; theirs.outside = "nip17"
        XCTAssertEqual(Outside.answerTags(belfryKey: belfry, to: them, lastTheirs: theirs), [["p", belfry], ["outside-to", them], ["e", "x9", "", "reply"]])
        theirs.outside = "nip04"
        XCTAssertEqual(Outside.answerTags(belfryKey: belfry, to: them, lastTheirs: theirs), [["p", belfry], ["outside-to", them], ["outside", "nip04"], ["e", "x9", "", "reply"]])
        // never their key as a p (§4)
        XCTAssertFalse(Outside.answerTags(belfryKey: belfry, to: them, lastTheirs: nil).contains(["p", them]))
    }

    func testPictureOnlyFromTheBelfrysProxy() {
        let api = "https://belfry.example.org/api/v1"
        XCTAssertEqual(OutsideProfile.ownPicture("https://belfry.example.org/api/v1/link-preview/image/abc", api: api), "https://belfry.example.org/api/v1/link-preview/image/abc")
        XCTAssertNil(OutsideProfile.ownPicture("https://cdn.nostr.example/me.jpg", api: api))
        XCTAssertNil(OutsideProfile.ownPicture("http://belfry.example.org/api/v1/link-preview/image/abc", api: api))
        XCTAssertNil(OutsideProfile.ownPicture("https://belfry.example.org/elsewhere.jpg", api: api))
        XCTAssertEqual(Outside.name(nil), "Someone on Nostr")
    }

    func testFailWordsAreFixed() {
        for c in ["refused", "timeout", "no_relays", "off", "not_member", "inside", "rate", "nip04", "too_big", "invalid"] {
            XCTAssertNotEqual(Outside.failWords(c), "Not sent.", c)
        }
        XCTAssertEqual(Outside.failWords("<script>"), "Not sent.")
    }

    // ---- what Messages shows ----

    func engine(_ db: Database, _ signer: LocalSigner, belfry: String) -> SyncEngine {
        var c = BelfryConfig.defaults(domain: "example.org")
        c.belfryKey = belfry
        return SyncEngine(config: c, db: db, signer: signer, localOnly: true, attachmentsDir: URL(fileURLWithPath: NSTemporaryDirectory()))
    }

    func testRequestsAcceptDeleteBlockAndOff() throws {
        let db = try Database(path: NSTemporaryDirectory() + "belfry-outside-\(UUID().uuidString).sqlite")
        let meS = try LocalSigner(secret: Keys.generateSecret())
        let b = try LocalSigner(secret: Keys.generateSecret())
        let dms = DirectMessages(engine: engine(db, meS, belfry: b.pubkey))
        dms.setOutside(on: true, people: [:])
        dms.demoOutside(belfry: b, from: them, text: "Hi Sam!", at: 1000)
        let conv = "x:" + them
        XCTAssertTrue(dms.isRequest(conv))
        XCTAssertEqual(dms.requests().map(\.conv), [conv])
        XCTAssertFalse(dms.threads().contains { $0.conv == conv })
        XCTAssertEqual(dms.unreadTotal, 0)
        // accepted: a conversation
        dms.setOutside(on: true, people: OutsideRequests.decide([:], key: them, .accepted, now: 1100))
        XCTAssertTrue(dms.threads().contains { $0.conv == conv })
        XCTAssertTrue(dms.requests().isEmpty)
        // deleted up to 1000: gone; a later message is a request again
        dms.setOutside(on: true, people: OutsideRequests.decide([:], key: them, .deleted, now: 1200, upto: 1000))
        XCTAssertTrue(dms.thread(conv).isEmpty)
        XCTAssertTrue(dms.requests().isEmpty)
        dms.demoOutside(belfry: b, from: them, text: "Still there?", at: 1300)
        XCTAssertEqual(dms.thread(conv).map(\.text), ["Still there?"])
        XCTAssertTrue(dms.isRequest(conv))
        // blocked: nothing, ever
        dms.setOutside(on: true, people: OutsideRequests.decide([:], key: them, .blocked, now: 1400))
        XCTAssertTrue(dms.thread(conv).isEmpty)
        XCTAssertTrue(dms.requests().isEmpty && !dms.threads().contains { $0.conv == conv })
        // the belfry without outside messages: nothing shows
        dms.setOutside(on: false, people: [:])
        XCTAssertTrue(dms.thread(conv).isEmpty && dms.requests().isEmpty)
    }

    func testAnEarlierVersionsBelfryKeyMessageIsFiledAgain() throws {
        let db = try Database(path: NSTemporaryDirectory() + "belfry-outside-\(UUID().uuidString).sqlite")
        let meS = try LocalSigner(secret: Keys.generateSecret())
        let b = try LocalSigner(secret: Keys.generateSecret())
        let r = GiftWrap.rumor(kind: 14, pubkey: b.pubkey, tags: [["p", meS.pubkey], ["outside-from", them], ["outside-id", "x1"]], content: "Hi", createdAt: 1000)
        var old = Dm(rid: r.id, conv: "n:" + b.pubkey, from: b.pubkey, mine: false, at: 1000, kind: 14, text: "Hi")
        old.rumor = Sealed.json(r)
        let f = GiftWrap.rumor(kind: 14, pubkey: stranger, tags: [["p", meS.pubkey], ["outside-from", them]], content: "Forged", createdAt: 1001)
        var forged = Dm(rid: f.id, conv: "n:" + stranger, from: stranger, mine: false, at: 1001, kind: 14, text: "Forged")
        forged.rumor = Sealed.json(f)
        db.set("dm-items", [old, forged])
        let dms = DirectMessages(engine: engine(db, meS, belfry: b.pubkey))
        XCTAssertEqual(dms.item(r.id)?.conv, "x:" + them)
        XCTAssertEqual(dms.item(r.id)?.from, them)
        XCTAssertNil(dms.item(f.id))
    }
}
