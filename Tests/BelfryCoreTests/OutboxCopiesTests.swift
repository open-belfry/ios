import XCTest
@testable import BelfryCore

/// vectors/outbox.json "copies" (the lead, 2026-12-28): in which order a direct message's NIP-17 copies are
/// queued and leave.
/// Not run on copies that are signed when they are queued (format 1's sealed ones, and receipts): those stand
/// in line by their own made-up date and do not meet lines 4 to 8. The rule is for today's copies, wrapped only
/// when they leave (the lead, 2026-12-28: the old format stays as it is).
final class OutboxCopiesTests: XCTestCase {
    /// The two cases about a file: a file's message is queued here only after its upload, so no copy in the
    /// outbox ever waits for one.
    private func lines() throws -> [[String: Any]] {
        let all = try vector("outbox").dict("copies").list("lines")
        let mine = all.filter { !$0.list("items").contains { $0["upload"] != nil } }
        XCTAssertEqual(all.count, 10)
        XCTAssertEqual(mine.count, 8)
        return mine
    }

    /// As copies are queued today: unsigned, dated when they are queued (`SyncEngine.enqueueDmWrap`).
    private func items(_ c: [String: Any]) -> [OutboxItem] {
        var last = 0
        let made = c.list("items").sorted { ($0.int("seq") ?? 0) < ($1.int("seq") ?? 0) }.map { i -> OutboxItem in
            var at = i.int("created_at")!
            if let q = i.int("queued_at") {
                last = Outbox.nextCreatedAt(last: last, now: q / 1000)
                at = last
            }
            return OutboxItem(localId: i.str("id")!, target: .main, kind: 1059, content: "", tags: [["p", i.str("to")!]],
                              createdAt: at, dm: i.str("message")!, wrapTo: i.str("to")!)
        }
        return made.sorted { $0.createdAt < $1.createdAt } // as `SyncEngine.outboxItems`
    }

    private struct Went { var attempted: [String], sent: [String], remaining: [String] }
    private func run(_ c: [String: Any]) async -> [Went] {
        var box = items(c), out = [Went]()
        for p in c.list("passes") {
            let refused = p.strs("refused"), silent = p.strs("no_answer")
            let r = await OutboxPass.run(box) { item in
                if refused.contains(item.localId) { return .error("rate-limited: slow down") }
                if silent.contains(item.localId) { return .error("timeout: the relay did not answer") }
                return .ok(nil)
            }
            box = r.items
            out.append(Went(attempted: r.attempted, sent: r.sent.map(\.item.localId), remaining: box.map(\.localId)))
        }
        return out
    }

    func testCopiesQueuedTodayLeaveAsTheCasesSay() async throws {
        for c in try lines() {
            let went = await run(c), name = c.str("name")!
            for (p, w) in zip(c.list("passes"), went) {
                let e = p.dict("expect")
                XCTAssertEqual(w.attempted, e.strs("attempted"), name)
                XCTAssertEqual(w.sent, e.strs("sent"), name)
                XCTAssertEqual(w.remaining, e.strs("remaining"), name)
            }
        }
    }

    /// The real queueing (`DirectMessages.deliver`), its `to` as every caller gives it: without me.
    func testTheOtherPeoplesCopiesAreQueuedFirst() async throws {
        let v = try vector("outbox").dict("copies")
        XCTAssertEqual(v.list("queue").count, 3)
        for c in v.list("queue") {
            let signer = try LocalSigner(secret: Crypto.sha256(Data("copies-me".utf8)))
            let e = SyncEngine(config: .defaults(domain: "example.org"), db: try Database.memory(), signer: signer, localOnly: false,
                               attachmentsDir: URL(fileURLWithPath: NSTemporaryDirectory()))
            e.setOnline(false) // nothing leaves
            e.setGuestSession(true, privateGroups: [])
            let d = DirectMessages(engine: e), me = signer.pubkey, theirs = v.str("me")!
            let others = c.strs("made").filter { $0 != theirs }
            let rumor = GiftWrap.rumor(kind: 14, pubkey: me, tags: (others.isEmpty ? [me] : others).map { ["p", $0] }, content: "Hi")
            try await d.deliver(rumor, to: others, conv: MailThreads.nostrConv(author: me, pTags: others, me: me))
            XCTAssertEqual(e.outboxItems().map(\.wrapTo), c.strs("queued").map { $0 == theirs ? me : $0 }, c.str("name")!)
            e.stop()
        }
    }
}
