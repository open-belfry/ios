import Foundation
import XCTest
@testable import BelfryCore

/// Receipts in people conversations (open-belfry/server docs/receipts.md §3): an opened 8576 lands
/// in the conversation whose people are its p tags plus its author, never creates one, is never a
/// message; every copy is silent + receipt; sending stays behind the lead's gate.
final class DmReceiptsTests: XCTestCase {
    func engine(_ signer: LocalSigner) throws -> SyncEngine {
        let db = try Database(path: NSTemporaryDirectory() + "belfry-dmrcpt-\(UUID().uuidString).sqlite")
        return SyncEngine(config: .defaults(domain: "example.org"), db: db, signer: signer, localOnly: true,
                          attachmentsDir: URL(fileURLWithPath: NSTemporaryDirectory()))
    }

    final class Got: @unchecked Sendable {
        var list = [(conv: String, author: String, r: Receipt, at: Int)]()
    }

    func receiptRumor(_ from: String, to: [String], delivered: Int, read: Receipt.Read, at: Int = Int.now) -> NostrEvent {
        GiftWrap.rumor(kind: Receipts.privateKind, pubkey: from, tags: to.map { ["p", $0] } + Receipts.valueTags(Receipt(delivered: delivered, read: read)), content: "", createdAt: at)
    }

    func testTheGateIsClosed() async throws {
        XCTAssertFalse(Receipts.privateSending, "no app sends 8576 until the lead says so")
        let ana = try LocalSigner(secret: Keys.generateSecret())
        let dms = DirectMessages(engine: try engine(ana))
        let sent = await dms.sendReceipt(Receipt(delivered: 10, read: .at(10)), in: "n:" + String(repeating: "b", count: 64))
        XCTAssertFalse(sent)
    }

    func testAnOpenedReceiptLandsInItsConversationAndIsNeverAMessage() async throws {
        let ana = try LocalSigner(secret: Keys.generateSecret())
        let sam = try LocalSigner(secret: Keys.generateSecret())
        let e = try engine(ana)
        let dms = DirectMessages(engine: e)
        let got = Got()
        dms.onReceipt = { c, a, r, at in got.list.append((c, a, r, at)) }
        let t = Int.now - 100
        // Ana's message to Sam (her own copy), then Sam's receipt for it
        let msg = GiftWrap.rumor(kind: 14, pubkey: ana.pubkey, tags: [["p", sam.pubkey]], content: "Hello", createdAt: t)
        _ = e.add([try await GiftWrap.wrap(msg, to: ana.pubkey, signer: ana)], verify: false)
        let r = receiptRumor(sam.pubkey, to: [ana.pubkey], delivered: t, read: .at(t), at: t + 30)
        let wrap = try await GiftWrap.wrap(r, to: ana.pubkey, signer: sam, receipt: true)
        XCTAssertTrue(Enc.silent(wrap), "silent + receipt: a waiting copy is invisible")
        _ = e.add([wrap], verify: false)
        await dms.process()
        let conv = "n:" + sam.pubkey
        XCTAssertEqual(got.list.count, 1)
        XCTAssertEqual(got.list.first?.conv, conv)
        XCTAssertEqual(got.list.first?.author, sam.pubkey)
        XCTAssertEqual(got.list.first?.r, Receipt(delivered: t, read: .at(t)))
        XCTAssertEqual(got.list.first?.at, t + 30)
        XCTAssertEqual(dms.thread(conv).count, 1, "the receipt is not a message")
        XCTAssertEqual(dms.threads().first?.unread ?? 0, 0)
        // read once: a second pass asks nobody again and tells nothing twice
        await dms.process()
        XCTAssertEqual(got.list.count, 1)
    }

    func testAReceiptNeverCreatesAConversation() async throws {
        let ana = try LocalSigner(secret: Keys.generateSecret())
        let carl = try LocalSigner(secret: Keys.generateSecret())
        let e = try engine(ana)
        let dms = DirectMessages(engine: e)
        let got = Got()
        dms.onReceipt = { c, a, r, at in got.list.append((c, a, r, at)) }
        let r = receiptRumor(carl.pubkey, to: [ana.pubkey], delivered: 5, read: .at(5))
        _ = e.add([try await GiftWrap.wrap(r, to: ana.pubkey, signer: carl, receipt: true)], verify: false)
        await dms.process()
        XCTAssertTrue(got.list.isEmpty)
        XCTAssertTrue(dms.threads().isEmpty)
    }

    func testWhichConversationAReceiptBelongsTo() {
        let a = String(repeating: "a", count: 64), b = String(repeating: "b", count: 64), c = String(repeating: "c", count: 64)
        let two = "n:" + b, three = "n:" + b + "," + c
        let have: Set<String> = [two, three, "n:" + a]
        XCTAssertEqual(Receipts.peopleConv(receiptRumor(b, to: [a], delivered: 1, read: .off), me: a, have: have), two)
        XCTAssertEqual(Receipts.peopleConv(receiptRumor(b, to: [a, c], delivered: 1, read: .off), me: a, have: have), three)
        // my other device's copy: the same conversation
        XCTAssertEqual(Receipts.peopleConv(receiptRumor(a, to: [b], delivered: 1, read: .off), me: a, have: have), two)
        // not for me, a set I have no conversation for, Notes, a group's (h): none
        XCTAssertNil(Receipts.peopleConv(receiptRumor(b, to: [c], delivered: 1, read: .off), me: a, have: have))
        XCTAssertNil(Receipts.peopleConv(receiptRumor(c, to: [a], delivered: 1, read: .off), me: a, have: have))
        XCTAssertNil(Receipts.peopleConv(receiptRumor(a, to: [a], delivered: 1, read: .off), me: a, have: have))
        var g = receiptRumor(b, to: [a], delivered: 1, read: .off)
        g.tags.append(["h", "board-5d1e"])
        XCTAssertNil(Receipts.peopleConv(g, me: a, have: have))
        // not a receipt
        XCTAssertNil(Receipts.peopleConv(GiftWrap.rumor(kind: 14, pubkey: b, tags: [["p", a]], content: ""), me: a, have: have))
    }

    func testValueTagsReadBack() {
        XCTAssertEqual(Receipts.valueTags(Receipt(delivered: 7, read: .at(5))), [["delivered", "7"], ["read", "5"]])
        XCTAssertEqual(Receipts.valueTags(Receipt(delivered: 7, read: .off)), [["delivered", "7"], ["read", "off"]])
        XCTAssertEqual(Receipts.receipt(of: Receipts.valueTags(Receipt(delivered: 7, read: .off))), Receipt(delivered: 7, read: .off))
    }

    func testTheBookKeepsAConversationsReceipts() {
        let b = ReceiptBook(db: nil)
        let sam = String(repeating: "b", count: 64), me = String(repeating: "a", count: 64)
        let conv = "n:" + sam, key = ReceiptBook.conv("n:" + sam)
        XCTAssertTrue(b.take(conv: conv, author: sam, receipt: Receipt(delivered: 100, read: .at(0)), at: 110))
        XCTAssertTrue(b.take(conv: conv, author: sam, receipt: Receipt(delivered: 100, read: .at(100)), at: 150))
        // a later copy with lower values (another device of Sam's): never a step back
        b.take(conv: conv, author: sam, receipt: Receipt(delivered: 90, read: .at(80)), at: 160)
        XCTAssertEqual(b.receipts(key)[sam], Receipt(delivered: 100, read: .at(100)))
        XCTAssertEqual(b.reached(key, sam, 100, read: false), 110)
        XCTAssertEqual(b.reached(key, sam, 100, read: true), 150)
        XCTAssertTrue(b.hasWritten(sam))
        XCTAssertTrue(b.receipts(conv).isEmpty, "never under a group's id")
        // mine: due once, never an equal one again
        let mine = Receipt(delivered: 200, read: .at(200))
        XCTAssertEqual(b.due(key, me: me, local: mine), mine)
        b.didSend(key, mine)
        XCTAssertNil(b.due(key, me: me, local: mine))
    }

    func testAPrivateGroupsReceiptCountsOnlyOpened() throws {
        let b = ReceiptBook(db: nil)
        let sam = try LocalSigner(secret: Keys.generateSecret())
        let tags: [Tag] = [["h", "board-5d1e"]] + Receipts.valueTags(Receipt(delivered: 50, read: .at(40)))
        // the relay's own (signed, in the clear): ignored
        let clear = try NostrEvent(pubkey: "", createdAt: 60, kind: Receipts.privateKind, tags: tags, content: "").signed(with: Keys.generateSecret())
        XCTAssertTrue(b.take([clear]).isEmpty)
        // the rumor opened from the group's 8572
        let rumor = GiftWrap.rumor(kind: Receipts.privateKind, pubkey: sam.pubkey, tags: tags, content: "", createdAt: 60)
        XCTAssertEqual(b.take([rumor]), ["board-5d1e"])
        XCTAssertEqual(b.receipts("board-5d1e")[sam.pubkey], Receipt(delivered: 50, read: .at(40)))
    }
}
