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
