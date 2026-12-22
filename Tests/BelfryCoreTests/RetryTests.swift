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
        XCTAssertEqual(e.pending(id)?.tries, 1)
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
}
