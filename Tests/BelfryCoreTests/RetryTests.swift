import Foundation
import XCTest
@testable import BelfryCore

/// "A retry never makes a new event id" (the lead, 2026-12-22): what a send makes on its first try
/// is what every later try sends.
final class RetryTests: XCTestCase {
    /// A file in a private group: the key and nonce are made once and kept on the outbox item, so a
    /// try after a lost OK encrypts to the same bytes (same sha, same address, same message).
    func testAPrivateGroupFileKeepsItsKeyAcrossTries() throws {
        let db = try Database.memory()
        let e = SyncEngine(config: .defaults(domain: "example.org"), db: db, signer: try LocalSigner(secret: Keys.generateSecret()),
                           localOnly: true, attachmentsDir: URL(fileURLWithPath: NSTemporaryDirectory()))
        e.localHold = true
        let id = e.enqueue(Actions.postMessage("g1", text: "The plan"), attachments: [Attachment(file: "plan.pdf", name: "plan.pdf", mime: "application/pdf", size: 4)])
        let queued = try XCTUnwrap(e.pending(id))
        XCTAssertNil(queued.attachments[0].key, "nothing before the first try")

        let first = e.fileKey(id, "plan.pdf")
        XCTAssertEqual(first.key.count, 32)
        XCTAssertEqual(first.nonce.count, 12)
        XCTAssertEqual(e.pending(id)?.attachments[0].key, first.key.hex, "kept on the item before the upload")
        XCTAssertEqual(db.outbox().first { $0.localId == id }?.attachments[0].nonce, first.nonce.hex, "and in the database: a restart keeps it")

        // a failed try writes the pass's older copy back (tries + 1): the key stays
        var stale = queued
        stale.tries += 1
        stale.error = "no answer"
        XCTAssertTrue(e.putIfPresent(stale))
        // (the pass enqueue started may end held just then and count its own try: run 51708619047 had 2)
        XCTAssertGreaterThanOrEqual(e.pending(id)?.tries ?? 0, 1)
        let second = e.fileKey(id, "plan.pdf")
        XCTAssertEqual(second.key, first.key)
        XCTAssertEqual(second.nonce, first.nonce)

        // the same key gives the same bytes, so the same address and the same message
        let plain = Data("a plan".utf8)
        let a = try DmFiles.prepare(plain, mime: "application/pdf", name: "plan.pdf", key: first.key, nonce: first.nonce)
        let b = try DmFiles.prepare(plain, mime: "application/pdf", name: "plan.pdf", key: second.key, nonce: second.nonce)
        XCTAssertEqual(a.cipher, b.cipher)
        XCTAssertEqual(a.file.x, b.file.x)
        XCTAssertEqual(DmFiles.decrypt(a.cipher, key: first.key, nonce: first.nonce), plain)

        // another item's file has its own key; an unknown item gets one that is not kept
        let other = e.enqueue(Actions.postMessage("g1", text: "Another"), attachments: [Attachment(file: "plan.pdf", name: "plan.pdf", mime: "application/pdf", size: 4)])
        XCTAssertNotEqual(e.fileKey(other, "plan.pdf").key, first.key)
        XCTAssertNotEqual(e.fileKey("local-gone", "plan.pdf").key, e.fileKey("local-gone", "plan.pdf").key)
    }

    /// A send, looked at after every change and all along from another thread: the message is in
    /// the snapshot exactly once at every step (queued, sent), never twice and never missing.
    func testASentItemIsShownOnceAtEveryStep() async throws {
        let db = try Database.memory()
        let e = SyncEngine(config: .defaults(domain: "example.org"), db: db, signer: try LocalSigner(secret: Keys.generateSecret()),
                           localOnly: true, attachmentsDir: URL(fileURLWithPath: NSTemporaryDirectory()))
        e.localHold = true
        let counts = Box([Int]())
        let lock = NSLock()
        let look = { lock.lock(); counts.value.append(e.snapshot().filter { $0.kind == 9 && $0.content == "Soup at seven" }.count); lock.unlock() }
        e.onChange = look
        e.onSent = { _, _ in look() }
        let id = e.enqueue(Actions.postMessage("g1", text: "Soup at seven"))
        look()
        XCTAssertNotNil(e.pending(id))
        let stop = Box(false)
        // (a look every millisecond: a watcher that never rests kept the send from running at all
        // on a slower runner, macos-26-intel, run 51188315769)
        let watcher = Task.detached { while !stop.value { look(); try? await Task.sleep(nanoseconds: 1_000_000) } }
        e.localHold = false
        // the pass that enqueue started may still be running, or have ended held ("timeout:
        // offline", tries 1) with nothing scheduled after it: one flush is then not enough (run
        // 51201300225). Ask again until it is out.
        for i in 0..<600 where e.pending(id) != nil {
            if i % 20 == 19 { e.retryNow() }
            await e.flush()
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        stop.value = true
        await watcher.value
        look()
        XCTAssertNil(e.pending(id), "sent")
        XCTAssertFalse(counts.value.isEmpty)
        XCTAssertEqual(Set(counts.value), [1], "once at every look: \(counts.value.filter { $0 != 1 }.count) of \(counts.value.count) were not")
        let sent = try XCTUnwrap(e.snapshot().first { $0.kind == 9 && $0.content == "Soup at seven" })
        XCTAssertFalse(sent.sig.isEmpty, "the signed event, not the outbox's copy")
        XCTAssertEqual(db.outbox().count, 0)
    }

    /// Stopped between the two database writes of a send (the event stored, the item not yet
    /// dropped): at the next start the item is not queued again and the message shows once.
    func testARestartBetweenStoredAndDroppedShowsItOnce() async throws {
        let db = try Database.memory()
        let signer = try LocalSigner(secret: Keys.generateSecret())
        let dir = URL(fileURLWithPath: NSTemporaryDirectory())
        // the stored outbox as the stopped app left it (no first engine kept alive: its held pass
        // would write the item back to the shared database while the second one starts)
        let draft = Actions.postMessage("g1", text: "Soup at seven")
        let item = OutboxItem(target: draft.target, kind: draft.kind, content: draft.content, tags: draft.tags, createdAt: 1_800_000_000)
        let id = item.localId
        db.putOutbox(item)
        // what a send had written when the app stopped: the signed event and which item it was
        var ev = NostrEvent(pubkey: signer.pubkey, createdAt: item.createdAt, kind: item.kind, tags: item.tags, content: item.content)
        ev.id = ev.computedId
        _ = db.add([ev])
        db.set("outbox-sent", [id: ev.id])
        XCTAssertEqual(db.outbox().count, 1, "the item was still stored")

        let second = SyncEngine(config: .defaults(domain: "example.org"), db: db, signer: signer, localOnly: true, attachmentsDir: dir)
        XCTAssertNil(second.pending(id), "not queued again")
        XCTAssertEqual(db.outbox().count, 0)
        XCTAssertEqual(second.snapshot().filter { $0.kind == 9 && $0.content == "Soup at seven" }.count, 1)

        // an item whose event is NOT in the log stays queued, whatever the memory says
        let third = SyncEngine(config: .defaults(domain: "example.org"), db: try Database.memory(), signer: signer, localOnly: true, attachmentsDir: dir)
        third.localHold = true
        let other = third.enqueue(Actions.postMessage("g1", text: "Bread too"))
        XCTAssertNotNil(third.pending(other))
    }
}
