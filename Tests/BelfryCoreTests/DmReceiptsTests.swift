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

    func testTheGateIsOpenAndNothingLeavesWhereNothingMay() async throws {
        XCTAssertTrue(Receipts.privateSending, "open since 2026-12-04 (the owner)")
        let ana = try LocalSigner(secret: Keys.generateSecret())
        let e = try engine(ana)
        let dms = DirectMessages(engine: e)
        let r = Receipt(delivered: 10, read: .at(10))
        // a local-only engine (the demo), Notes and e-mail never send one
        let demo = await dms.sendReceipt(r, in: "n:" + String(repeating: "b", count: 64))
        XCTAssertFalse(demo)
        let notes = await dms.sendReceipt(r, in: Notes.conv(ana.pubkey))
        XCTAssertFalse(notes)
        let mail = await dms.sendReceipt(r, in: "m:lou@example.org")
        XCTAssertFalse(mail)
        XCTAssertTrue(e.outboxItems().isEmpty)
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

    /// vectors/receipt-copies.json (ours, 2026-12-04): the outer tags of a receipt's copy, its rumor.
    func testReceiptCopiesVector() throws {
        let v = try vector("receipt-copies")
        func tags(_ x: Any?) -> [Tag] { (x as? [[String]]) ?? [] }
        let outer = v.list("outer")
        XCTAssertEqual(outer.count, 7)
        for c in outer {
            XCTAssertEqual(Receipts.outerTags(tags(c["message"])), tags(c["receipt"]), c.str("name") ?? "")
            XCTAssertTrue(Enc.silent(tags: tags(c["receipt"])), c.str("name") ?? "")
        }
        let rumors = v.list("rumor")
        XCTAssertEqual(rumors.count, 3)
        for c in rumors {
            let d = c.dict("receipt")
            let read: Receipt.Read = (d["read"] as? String) == "off" ? .off : .at((d["read"] as? NSNumber)?.intValue ?? 0)
            let r = Receipt(delivered: (d["delivered"] as? NSNumber)?.intValue ?? 0, read: read)
            XCTAssertEqual(Receipts.rumorTags(place: tags(c["place"]), r), tags(c["tags"]), c.str("name") ?? "")
            XCTAssertEqual((c["kind"] as? NSNumber)?.intValue, Receipts.privateKind)
        }
    }

    func testTheWrapsOfAReceiptDifferOnlyByTheirTags() async throws {
        let ana = try LocalSigner(secret: Keys.generateSecret())
        let sam = try LocalSigner(secret: Keys.generateSecret())
        let r = receiptRumor(ana.pubkey, to: [sam.pubkey], delivered: 5, read: .at(5))
        for to in [sam.pubkey, ana.pubkey] {
            let m = try await GiftWrap.wrap(r, to: to, signer: ana)
            let c = try await GiftWrap.wrap(r, to: to, signer: ana, receipt: true)
            XCTAssertEqual(c.kind, 1059)
            XCTAssertEqual(c.tags, Receipts.outerTags(m.tags))
            XCTAssertTrue(c.isValid)
        }
    }

    /// receipts.md §2 "a failure is silent" (§3 the same): refused or out of tries, a receipt
    /// leaves the outbox; it is in no count meanwhile.
    func testAFailedReceiptIsSilent() async throws {
        let ana = try LocalSigner(secret: Keys.generateSecret())
        let sam = try LocalSigner(secret: Keys.generateSecret())
        let wrap = try await GiftWrap.wrap(receiptRumor(ana.pubkey, to: [sam.pubkey], delivered: 5, read: .at(5)), to: sam.pubkey, signer: ana, receipt: true)
        let copy = OutboxItem(target: .main, kind: wrap.kind, content: wrap.content, tags: wrap.tags, createdAt: wrap.createdAt, signed: wrap, dm: nil)
        let group = OutboxItem(target: .groups, kind: Receipts.groupKind, content: "", tags: Receipts.groupTags("general", Receipt(delivered: 5)), createdAt: 5)
        let priv = OutboxItem(target: .groups, kind: Receipts.privateKind, content: "", tags: Receipts.rumorTags(place: [["h", "board-5d1e"]], Receipt(delivered: 5)), createdAt: 5)
        let message = OutboxItem(target: .groups, kind: 9, content: "Hello", tags: [["h", "general"]], createdAt: 5)
        let mine = try await GiftWrap.wrap(GiftWrap.rumor(kind: 14, pubkey: ana.pubkey, tags: [["p", sam.pubkey]], content: "Hi"), to: ana.pubkey, signer: ana)
        let silentMessage = OutboxItem(target: .main, kind: 1059, content: mine.content, tags: mine.tags, createdAt: mine.createdAt, signed: mine, dm: "x")
        XCTAssertTrue(copy.isReceipt); XCTAssertTrue(group.isReceipt); XCTAssertTrue(priv.isReceipt)
        XCTAssertFalse(message.isReceipt)
        XCTAssertFalse(silentMessage.isReceipt, "my own copy of a real message is silent, not a receipt")
        XCTAssertEqual([copy, group, priv, message, silentMessage].shown.map(\.localId), [message.localId, silentMessage.localId])
        // refused: gives up at once; a message that fails stays, with its mark
        var updates = [OutboxItem]()
        _ = await OutboxPass.run([copy, group, priv, message], onUpdate: { updates.append($0) }) { _ in .error("blocked: no") }
        XCTAssertEqual(updates.count, 4)
        for u in updates { XCTAssertEqual(u.status, .failed); XCTAssertEqual(u.receiptGivesUp, u.localId != message.localId) }
        // waiting: kept until its tries are used up
        var waiting = copy
        waiting.tries = OutboxItem.receiptTries - 1
        XCTAssertFalse(waiting.receiptGivesUp)
        waiting.tries += 1
        XCTAssertTrue(waiting.receiptGivesUp)
        var old = message
        old.tries = 500
        XCTAssertFalse(old.receiptGivesUp)
    }

    /// The engine forgets a refused receipt: nothing of it is left in the outbox.
    func testTheEngineDropsARefusedReceipt() async throws {
        let ana = try LocalSigner(secret: Keys.generateSecret())
        let e = try engine(ana)
        XCTAssertFalse(Outbox.classify("blocked: no") == .retry)
        var item = OutboxItem(target: .groups, kind: Receipts.groupKind, content: "", tags: Receipts.groupTags("general", Receipt(delivered: 5)), createdAt: 5)
        e.demoPut(item)
        XCTAssertEqual(e.outboxItems().count, 1)
        XCTAssertTrue(e.outboxItems().shown.isEmpty)
        item.status = .failed
        e.receiptUpdate(item)
        XCTAssertTrue(e.outboxItems().isEmpty)
    }

    /// An 8576 receipt that arrives BEFORE its conversation's message (e.g. newest-first paging or
    /// cold start) waits and applies as soon as the message arrives, without creating a conversation
    /// before then.
    func testEarlyReceiptWaitsUntilConversationArrives() async throws {
        let ana = try LocalSigner(secret: Keys.generateSecret())
        let sam = try LocalSigner(secret: Keys.generateSecret())
        let e = try engine(ana)
        let dms = DirectMessages(engine: e)
        let got = Got()
        dms.onReceipt = { c, a, r, at in got.list.append((c, a, r, at)) }
        let t = Int.now - 60
        // 1. Receipt arrives first (no message in this conversation yet)
        let r = receiptRumor(sam.pubkey, to: [ana.pubkey], delivered: t, read: .at(t), at: t + 10)
        _ = e.add([try await GiftWrap.wrap(r, to: ana.pubkey, signer: sam, receipt: true)], verify: false)
        await dms.process()
        XCTAssertTrue(got.list.isEmpty, "must not fire before conversation exists")
        XCTAssertTrue(dms.threads().isEmpty, "must not create a conversation")
        // 2. Message arrives later: the waiting receipt is replayed and delivered
        let msg = GiftWrap.rumor(kind: 14, pubkey: ana.pubkey, tags: [["p", sam.pubkey]], content: "Hello", createdAt: t)
        _ = e.add([try await GiftWrap.wrap(msg, to: ana.pubkey, signer: ana)], verify: false)
        await dms.process()
        XCTAssertEqual(got.list.count, 1)
        XCTAssertEqual(got.list.first?.conv, "n:" + sam.pubkey)
        XCTAssertEqual(got.list.first?.r, Receipt(delivered: t, read: .at(t)))
        // 3. Re-running process does not replay it twice
        await dms.process()
        XCTAssertEqual(got.list.count, 1)
    }
}

/// Notes to myself (MSG-106, receipts.md §3): receipts count per device, the seal's signer; the
/// sending device never counts; vectors/receipt-copies.json `notes`.
final class NoteReceiptsTests: XCTestCase {
    private let marks: [String: SendMark] = ["clock": .clock, "one": .one, "two": .two, "half": .someRead, "blue": .read, "failed": .failed]

    func testNotesVector() throws {
        let v = try vector("receipt-copies").dict("notes")
        let cases = v.list("marks")
        XCTAssertEqual(cases.count, 14)
        for c in cases {
            let i = c.dict("input")
            var m = ReceiptMarkInput(where: .note, sent: try XCTUnwrap(ReceiptMarkInput.Sent(rawValue: i.str("sent") ?? "")), at: i.int("at") ?? 0, others: [])
            m.sentBy = i.str("sent_by")
            m.myReceiptsOff = i["my_receipts_off"] as? Bool ?? false
            m.myDevices = (i["my_devices"] as? [String]).map(Set.init)
            for (k, x) in i.dict("receipts") {
                let d = x as? [String: Any] ?? [:]
                let read: Receipt.Read = (d["read"] as? String) == "off" ? .off : .at((d["read"] as? NSNumber)?.intValue ?? 0)
                m.receipts[k] = Receipt(delivered: (d["delivered"] as? NSNumber)?.intValue ?? 0, read: read)
            }
            XCTAssertEqual(Receipts.mark(m), marks[c.str("expect") ?? ""], c.str("name") ?? "")
        }
        // what a device answers: read only from its own mark, never the synced read state
        let send = v.list("send")
        XCTAssertEqual(send.count, 5)
        for c in send {
            let notes = c.list("notes").map { (at: $0.int("at") ?? 0, device: $0.str("device")) }
            let got = Receipts.noteReceipt(notes: notes, myDevice: c.str("my_device") ?? "", shown: c.int("shown") ?? 0)
            if let e = c["expect"] as? [String: Any] {
                XCTAssertEqual(got, Receipt(delivered: (e["delivered"] as? NSNumber)?.intValue ?? -1, read: .at((e["read"] as? NSNumber)?.intValue ?? -1)), c.str("name") ?? "")
            } else {
                XCTAssertNil(got, c.str("name") ?? "")
            }
        }
        let rumors = v.list("rumor")
        XCTAssertEqual(rumors.count, 5)
        let me = String(repeating: "a", count: 64)
        for c in rumors {
            let r = GiftWrap.rumor(kind: Receipts.privateKind, pubkey: c.str("pubkey") ?? "", tags: (c["tags"] as? [[String]]) ?? [], content: "", createdAt: 1)
            XCTAssertEqual(Receipts.isNoteReceipt(r, me: me), c["note"] as? Bool, c.str("name") ?? "")
        }
    }

    /// A note and a receipt opened from format 3: the note keeps the device that sealed it, the
    /// receipt lands in Notes under the device that sealed it (never under my account).
    func testANotesReceiptLandsPerDevice() async throws {
        let ana = try LocalSigner(secret: Keys.generateSecret())
        let db = try Database(path: NSTemporaryDirectory() + "belfry-notercpt-\(UUID().uuidString).sqlite")
        let e = SyncEngine(config: .defaults(domain: "example.org"), db: db, signer: ana, localOnly: true,
                           attachmentsDir: URL(fileURLWithPath: NSTemporaryDirectory()))
        let dms = DirectMessages(engine: e)
        let got = DmReceiptsTests.Got()
        dms.onReceipt = { c, a, r, at in got.list.append((c, a, r, at)) }
        let phone = String(repeating: "5", count: 64), pad = String(repeating: "6", count: 64)
        let t = Int.now - 100
        let note = GiftWrap.rumor(kind: 14, pubkey: ana.pubkey, tags: [["p", ana.pubkey]], content: "Milk", createdAt: t)
        _ = dms.take(note, sharedBy: nil, trusted: true, device: phone)
        XCTAssertEqual(dms.thread(Notes.conv(ana.pubkey)).first?.device, phone)
        let r = GiftWrap.rumor(kind: Receipts.privateKind, pubkey: ana.pubkey,
                               tags: [["p", ana.pubkey]] + Receipts.valueTags(Receipt(delivered: t, read: .at(t))), content: "", createdAt: t + 5)
        _ = dms.take(r, sharedBy: nil, trusted: true, device: pad)
        await dms.process()
        XCTAssertEqual(got.list.count, 1)
        XCTAssertEqual(got.list.first?.conv, Notes.conv(ana.pubkey))
        XCTAssertEqual(got.list.first?.author, pad)
        XCTAssertEqual(dms.thread(Notes.conv(ana.pubkey)).count, 1, "a receipt is never a note")
        // the mark: the pad showed it, the phone sent it
        var m = ReceiptMarkInput(where: .note, sent: .ok, at: t, others: [])
        m.sentBy = phone
        m.receipts = [pad: Receipt(delivered: t, read: .at(t))]
        XCTAssertEqual(Receipts.mark(m), .read)
        m.receipts = [phone: Receipt(delivered: t, read: .at(t))]
        XCTAssertEqual(Receipts.mark(m), .one)
    }
}
