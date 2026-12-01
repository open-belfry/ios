import XCTest
@testable import BelfryCore

private func receipt(_ v: Any?) -> Receipt? {
    guard let d = v as? [String: Any] else { return nil }
    let read: Receipt.Read = (d["read"] as? String) == "off" ? .off : .at((d["read"] as? NSNumber)?.intValue ?? 0)
    var th = [String: Int]()
    for (k, x) in d["threads"] as? [String: Any] ?? [:] { th[k] = (x as? NSNumber)?.intValue ?? 0 }
    return Receipt(delivered: (d["delivered"] as? NSNumber)?.intValue ?? 0, read: read, threads: th)
}

private let markNames: [String: SendMark] = ["clock": .clock, "one": .one, "two": .two, "half": .someRead, "blue": .read, "failed": .failed]

/// vectors/receipts.json (open-belfry/chat d64633e, the web's receiptscore.ts), every section.
final class ReceiptsVectorTests: XCTestCase {
    func testMarks() throws {
        for c in try vector("receipts").list("marks") {
            let i = c.dict("input")
            var m = ReceiptMarkInput(where: try XCTUnwrap(ReceiptMarkInput.Where(rawValue: i.str("where") ?? "")),
                                     sent: try XCTUnwrap(ReceiptMarkInput.Sent(rawValue: i.str("sent") ?? "")),
                                     at: i.int("at") ?? 0, others: i.strs("others"))
            m.threadRoot = i.str("thread_root")
            m.agents = i.strs("agents")
            m.reading = i.strs("reading")
            m.members = i.int("members")
            m.myReceiptsOff = i["my_receipts_off"] as? Bool ?? false
            for (k, v) in i.dict("receipts") { m.receipts[k] = receipt(v) }
            if i["email"] != nil {
                let e = i.dict("email")
                m.email = .init(status: e.str("status"), recipients: e.strs("recipients"), opened: e.strs("opened"))
            }
            XCTAssertEqual(Receipts.mark(m), markNames[c.str("expect") ?? ""], c.str("name") ?? "")
        }
    }

    func testReceiptOf() throws {
        for c in try vector("receipts").list("receipt_of") {
            XCTAssertEqual(Receipts.receipt(of: tags(c["tags"])), receipt(c["expect"]), c.str("name") ?? "")
        }
    }

    func testMerge() throws {
        for c in try vector("receipts").list("merge") {
            XCTAssertEqual(Receipts.merge(receipt(c["had"]), try XCTUnwrap(receipt(c["next"])), nextIsNewer: c["next_is_newer"] as? Bool ?? true),
                           receipt(c["expect"]), c.str("name") ?? "")
        }
    }

    func testForward() throws {
        for c in try vector("receipts").list("forward") {
            XCTAssertEqual(Receipts.movesForward(sent: receipt(c["sent"]), now: try XCTUnwrap(receipt(c["now"]))), c["expect"] as? Bool, c.str("name") ?? "")
        }
    }

    func testTriggers() throws {
        for c in try vector("receipts").list("triggers") {
            XCTAssertEqual(Receipts.triggers(kind: c.int("kind") ?? 0, mine: c["mine"] as? Bool ?? false), c["expect"] as? Bool, "\(c)")
        }
    }

    func testConversation() throws {
        for c in try vector("receipts").list("conversation") {
            XCTAssertEqual(Receipts.conversation(p: c.strs("p"), author: c.str("author") ?? "", known: c["known"] as? [[String]] ?? []),
                           c.str("expect"), c.str("name") ?? "")
        }
    }

    /// §2 (server 164c5dc): every copy carries h; a reader ignores one whose h differs from its d.
    func testGroupReceiptNeedsH() {
        let g = String(repeating: "9", count: 64)
        let t = Receipts.groupTags(g, Receipt(delivered: 1700, read: .at(1650)))
        XCTAssertEqual(Array(t.prefix(2)), [["d", g], ["h", g]])
        func e(_ tags: [Tag]) -> NostrEvent { NostrEvent(id: "x", pubkey: g, createdAt: 1, kind: 38576, tags: tags, content: "") }
        XCTAssertEqual(Receipts.groupOf(e(t)), g)
        XCTAssertNil(Receipts.groupOf(e([["d", g], ["delivered", "1"]])), "no h")
        XCTAssertNil(Receipts.groupOf(e([["d", g], ["h", "other"], ["delivered", "1"]])), "h differs from d")
        XCTAssertEqual(Receipts.receipt(of: t), Receipt(delivered: 1700, read: .at(1650)))
        let off = Receipts.groupTags(g, Receipt(delivered: 5, read: .off))
        XCTAssertTrue(off.contains(["read", "off"]))
    }
}

final class ReceiptBookTests: XCTestCase {
    let g = String(repeating: "9", count: 64)
    let a = String(repeating: "a", count: 64)
    let me = String(repeating: "m", count: 64)

    func ev(_ pk: String, _ at: Int, _ tags: [Tag]) -> NostrEvent {
        NostrEvent(id: Crypto.sha256("\(pk)\(at)\(tags)").hex, pubkey: pk, createdAt: at, kind: 38576, tags: tags, content: "")
    }

    /// The highest values ever seen per author; a copy without h (or another h) is ignored.
    func testTakeKeepsTheHighest() {
        let b = ReceiptBook(db: nil)
        XCTAssertEqual(b.take([ev(a, 10, Receipts.groupTags(g, Receipt(delivered: 2000, read: .at(1900))))]), [g])
        // a racing device's newer but lower copy is no step back
        b.take([ev(a, 20, Receipts.groupTags(g, Receipt(delivered: 1500, read: .at(1200))))])
        XCTAssertEqual(b.receipts(g)[a], Receipt(delivered: 2000, read: .at(1900)))
        // no h, other h: nothing
        XCTAssertEqual(b.take([ev(a, 30, [["d", g], ["delivered", "9999"]]), ev(a, 31, [["d", g], ["h", "x"], ["delivered", "9999"]])]), [])
        XCTAssertEqual(b.receipts(g)[a]?.delivered, 2000)
        // off from the newer copy
        b.take([ev(a, 40, Receipts.groupTags(g, Receipt(delivered: 2100, read: .off)))])
        XCTAssertEqual(b.receipts(g)[a]?.read, .off)
        XCTAssertTrue(b.hasWritten(a))
        XCTAssertFalse(b.hasWritten(me))
    }

    /// Never an equal receipt again; another device of mine ahead is taken first.
    func testDueNeverResendsEqual() {
        let b = ReceiptBook(db: nil)
        let mine = Receipts.mine(newest: 1000, read: 900, threads: [:], off: false)
        let r1 = try! XCTUnwrap(b.due(g, me: me, local: mine))
        b.didSend(g, r1)
        XCTAssertNil(b.due(g, me: me, local: mine))
        // my other device wrote higher values: the next write carries them
        b.take([ev(me, 50, Receipts.groupTags(g, Receipt(delivered: 1500, read: .at(1400))))])
        XCTAssertEqual(b.due(g, me: me, local: mine), Receipt(delivered: 1500, read: .at(1400)))
        // off: read off, no threads
        XCTAssertEqual(Receipts.mine(newest: 5, read: 4, threads: [a: 3], off: true), Receipt(delivered: 5, read: .off))
    }

    /// The sheet's times: when a person's receipt first covered a message.
    func testReachedTimes() {
        let b = ReceiptBook(db: nil)
        b.take([ev(a, 1000, Receipts.groupTags(g, Receipt(delivered: 900, read: .at(800))))])
        b.take([ev(a, 1100, Receipts.groupTags(g, Receipt(delivered: 1050, read: .at(1050))))])
        b.take([ev(a, 1200, Receipts.groupTags(g, Receipt(delivered: 1050, read: .at(1050))))]) // nothing new
        XCTAssertEqual(b.reached(g, a, 850, read: false), 1000)
        XCTAssertEqual(b.reached(g, a, 950, read: false), 1100)
        XCTAssertEqual(b.reached(g, a, 850, read: true), 1100)
        XCTAssertNil(b.reached(g, a, 2000, read: false))
        XCTAssertNil(b.reached(g, me, 1, read: false))
    }

    func testSettingsKeepUnknownKeys() throws {
        var s = try XCTUnwrap(MySettings.parse(#"{"v":1,"read_receipts":true,"theme":{"x":[1,"y"]},"n":3}"#))
        XCTAssertTrue(s.readReceipts)
        s.readReceipts = false
        let back = try XCTUnwrap(MySettings.parse(s.serialize()))
        XCTAssertFalse(back.readReceipts)
        XCTAssertEqual(back.extra, s.extra)
        XCTAssertEqual(back.extra["n"], "3")
        XCTAssertTrue(s.serialize().hasPrefix(#"{"v":1,"read_receipts":false"#))
        XCTAssertNil(MySettings.parse("nope"))
        XCTAssertTrue(MySettings.parse("{}")!.readReceipts)
    }
}
