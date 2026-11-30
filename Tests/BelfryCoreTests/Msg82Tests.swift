import Foundation
import XCTest
@testable import BelfryCore

/// MSG-82: every try counted (Try again included); a message an earlier version left without a
/// send job gets one or is shown failed with the reason; an e-mail's times are kept.
final class Msg82Tests: XCTestCase {
    func engine(_ db: Database, _ signer: LocalSigner) -> SyncEngine {
        SyncEngine(config: .defaults(domain: "example.org"), db: db, signer: signer, localOnly: true,
                   attachmentsDir: URL(fileURLWithPath: NSTemporaryDirectory()))
    }

    func tempDB() throws -> Database { try Database(path: NSTemporaryDirectory() + "belfry-msg82-\(UUID().uuidString).sqlite") }

    /// An e-mail as 0.8 kept it on format 3: its text and MIME, no rumor, no send job.
    func inheritedMail(me: String) -> Dm {
        let (raw, mid) = MIME.build(fromName: "Sam", from: "sam@example.org", to: "ana@example.org", subject: "Hello world", text: "Hi Ana",
                                    inReplyTo: nil, references: nil, domain: "example.org")
        var d = Dm(rid: String(repeating: "a", count: 64), conv: MailThreads.thread(address: "ana@example.org", subject: "Hello world"),
                   from: me, mine: true, at: Int.now - 3600, kind: 1301, text: "Hi Ana")
        d.raw = raw; d.messageId = mid; d.subject = "Hello world"; d.emailId = "e-1"; d.failed = "not sent"
        return d
    }

    func testInheritedMailIsShownFailedWithItsReason() throws {
        let db = try tempDB()
        let me = try LocalSigner(secret: Keys.generateSecret())
        db.set("dm-items", [inheritedMail(me: me.pubkey)])
        let dms = DirectMessages(engine: engine(db, me))
        let d = try XCTUnwrap(dms.item(String(repeating: "a", count: 64)))
        XCTAssertEqual(d.failed, DirectMessages.earlierVersion)
        XCTAssertNotEqual(d.pending, true)
        XCTAssertEqual(dms.report("e-1")?.status, "failed")
    }

    func testTryAgainMakesTheInheritedMailAgainAndCountsTheTry() async throws {
        let db = try tempDB()
        let me = try LocalSigner(secret: Keys.generateSecret())
        let bridge = try LocalSigner(secret: Keys.generateSecret())
        db.set("dm-items", [inheritedMail(me: me.pubkey)])
        db.set("dm-bridge", bridge.pubkey)
        let dms = DirectMessages(engine: engine(db, me))
        let old = try XCTUnwrap(dms.item(String(repeating: "a", count: 64)))
        dms.retry(old)
        XCTAssertNil(dms.item(old.rid), "filed under the new rumor's id")
        let n = try XCTUnwrap(dms.thread(old.conv).first)
        XCTAssertEqual(n.emailId, "e-1")
        XCTAssertEqual(n.at, old.at)
        let rumor = try XCTUnwrap(n.rumor.flatMap(NostrEvent.from(json:)))
        XCTAssertEqual(rumor.id, n.rid)
        XCTAssertEqual(rumor.kind, 1301)
        XCTAssertEqual(rumor.tag("mail-from"), "sam@example.org")
        XCTAssertEqual(rumor.tag("rcpt-to"), "ana@example.org")
        XCTAssertEqual(rumor.tag("email-id"), "e-1")
        XCTAssertEqual(rumor.content, old.raw)
        XCTAssertGreaterThanOrEqual(dms.tries(n.rid), 1)
        // a second Try again is a second try
        if let again = dms.item(n.rid) { dms.retry(again) }
        XCTAssertGreaterThanOrEqual(dms.tries(n.rid), 2)
    }

    func testAMessageWithNothingToSendSaysSo() throws {
        let db = try tempDB()
        let me = try LocalSigner(secret: Keys.generateSecret())
        var d = Dm(rid: String(repeating: "b", count: 64), conv: "n:" + String(repeating: "c", count: 64), from: me.pubkey, mine: true,
                   at: Int.now - 600, kind: 14, text: "Hello")
        d.pending = true
        db.set("dm-items", [d])
        let dms = DirectMessages(engine: engine(db, me))
        XCTAssertEqual(dms.item(d.rid)?.failed, DirectMessages.noCopy)
        XCTAssertNotEqual(dms.item(d.rid)?.pending, true)
        // Try again: counted, and still says why (never "Sending…" with nothing going)
        dms.retry(try XCTUnwrap(dms.item(d.rid)))
        XCTAssertEqual(dms.item(d.rid)?.failed, DirectMessages.noCopy)
        XCTAssertEqual(dms.tries(d.rid), 1)
    }

    func testReportTimesSayWhereTheWaitWas() {
        let utc = TimeZone(identifier: "UTC")!
        var r = DeliveryReport(status: "delivered", details: "Delivered.")
        XCTAssertEqual(DeliveryReport.times(r, zone: utc), "no times")
        r.sentAt = 1_800_000_000; r.reportAt = 1_800_000_004; r.seenAt = 1_800_000_095
        XCTAssertEqual(DeliveryReport.times(r, zone: utc), "accepted 08:00:00 · written 08:00:04 (+4 s) · seen 08:01:35 (+95 s)")
        // moving on keeps the times
        let n = DeliveryReport.next(r, "failed", "Not delivered")
        XCTAssertEqual(n.sentAt, r.sentAt)
        XCTAssertEqual(n.status, "failed")
    }

    func testReportsAreAskedForOften() {
        // "Longer message" waited on four checks (3, 10, 30, 90 s): now never more than 15 s apart
        // in the first minute, and still asked after the 2 minutes that say "did not confirm"
        let c = DirectMessages.reportChecks
        XCTAssertLessThanOrEqual(c.first ?? 99, 3)
        for (a, b) in zip(c, c.dropFirst()) where b <= 60 { XCTAssertLessThanOrEqual(b - a, 15) }
        XCTAssertGreaterThan(c.last ?? 0, DirectMessages.reportTimeout)
    }
}

/// The marks from what the app already knows (Messages canvas v23 ticks-*).
final class SendMarkTests: XCTestCase {
    func testMessageMarks() {
        XCTAssertEqual(SendMark.message(pending: true, failed: false), .clock)
        XCTAssertEqual(SendMark.message(pending: false, failed: false), .one)
        XCTAssertEqual(SendMark.message(pending: true, failed: true), .failed)
    }

    func testEmailMarks() {
        func r(_ s: String) -> DeliveryReport { DeliveryReport(status: s, details: "") }
        XCTAssertEqual(SendMark.email(pending: true, failed: false, report: r("queued")), .clock)
        XCTAssertEqual(SendMark.email(pending: false, failed: false, report: r("queued")), .one)
        XCTAssertEqual(SendMark.email(pending: false, failed: false, report: r("unconfirmed")), .one)
        XCTAssertEqual(SendMark.email(pending: false, failed: false, report: r("delayed")), .one)
        XCTAssertEqual(SendMark.email(pending: false, failed: false, report: r("delivered")), .two)
        XCTAssertEqual(SendMark.email(pending: false, failed: false, report: r("failed")), .failed)
        XCTAssertEqual(SendMark.email(pending: false, failed: true, report: nil), .failed)
    }

    func testTriesLine() {
        XCTAssertEqual(SendMark.triesLine(total: 0, byYou: 0), "1")
        XCTAssertEqual(SendMark.triesLine(total: 3, byYou: 1), "3 · 2 by itself, 1 by you")
        XCTAssertEqual(SendMark.triesLine(total: 2, byYou: 0), "2")
        XCTAssertEqual(SendMark.triesLine(total: 1, byYou: 2), "2 · 0 by itself, 2 by you")
    }
}

/// receipts.md §3 (c8b006a): only a receipt's waiting copy is invisible.
final class SilentReceiptTests: XCTestCase {
    func testOnlyReceiptsAreInvisible() {
        func outer(_ tags: [Tag]) -> NostrEvent { NostrEvent(pubkey: String(repeating: "a", count: 64), createdAt: 1, kind: 8572, tags: tags, content: "") }
        XCTAssertTrue(Enc.silent(outer([["silent", "1"], ["receipt", "1"]])))
        // my own copy of a real message is silent too: still counted when it can't be opened
        XCTAssertFalse(Enc.silent(outer([["silent", "1"]])))
        XCTAssertFalse(Enc.silent(outer([["receipt", "1"]])))
        XCTAssertFalse(Enc.silent(outer([])))
    }

    /// vectors/receipts.json (open-belfry/chat d64633e) hide_waiting, byte for byte the web's.
    func testHideWaitingVectors() throws {
        for c in try vector("receipts").list("hide_waiting") {
            XCTAssertEqual(Enc.silent(tags: tags(c["tags"])), c["expect"] as? Bool, c.str("name") ?? "")
        }
    }
}
