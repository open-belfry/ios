import Foundation
import XCTest
@testable import BelfryCore

/// MSG-105: a live subscription the relay closed is asked for again (2 s doubling to 60 s; rate
/// limits and refusals 2 min); Diagnostics keeps only a CLOSED reason's prefix and a held send's case.
final class LiveSubTests: XCTestCase {
    func testWhenAClosedLiveSubIsAskedAgain() {
        XCTAssertEqual(SyncEngine.closedDelay("error: shutting down", n: 1), 2)
        XCTAssertEqual(SyncEngine.closedDelay("error: shutting down", n: 2), 4)
        XCTAssertEqual(SyncEngine.closedDelay("", n: 3), 8)
        XCTAssertEqual(SyncEngine.closedDelay("", n: 9), 60)
        for slow in ["rate-limited: slow down", "blocked: not in whitelist", "restricted: members only", "error: pubkey not in whitelist"] {
            XCTAssertEqual(SyncEngine.closedDelay(slow, n: 1), 120, slow)
            XCTAssertTrue(SyncEngine.slowClose(slow), slow)
        }
        XCTAssertFalse(SyncEngine.slowClose("error: too many filters"))
    }

    func testAClosedReasonKeepsOnlyItsPrefix() {
        let key = String(repeating: "a", count: 64)
        XCTAssertEqual(SyncEngine.reasonPrefix("blocked: \(key) is not allowed"), "blocked")
        XCTAssertEqual(SyncEngine.reasonPrefix("error: filter for \(key) too large"), "error")
        XCTAssertEqual(SyncEngine.reasonPrefix(""), "(no reason)")
        XCTAssertEqual(SyncEngine.reasonPrefix(String(repeating: "x", count: 90)).count, 40)
    }

    func testAHeldSendIsNamedByItsCaseOnly() {
        let key = String(repeating: "b", count: 64)
        XCTAssertEqual(EncEngine.Held.noList(key).code, "no list")
        XCTAssertEqual(EncEngine.Held.noDevice(key).code, "no device")
        XCTAssertEqual(EncEngine.Held.fork(key).code, "list fork")
        XCTAssertFalse(EncEngine.Held.noDevice(key).code.contains(key))
    }

    func testLiveSubscriptionChunksStayWithinMaxFiltersPerReq() {
        let fs: [[String: Any]] = (0..<15).map { ["kinds": [$0]] }
        let chunks = SyncEngine.chunkFilters(fs)
        XCTAssertEqual(chunks.count, 2)
        XCTAssertEqual(chunks[0].count, SyncEngine.maxFiltersPerReq)
        XCTAssertEqual(chunks[1].count, 5)
        XCTAssertEqual(SyncEngine.liveSubId(.main, part: 0), "live-main")
        XCTAssertEqual(SyncEngine.liveSubId(.main, part: 1), "live-main-2")
        XCTAssertEqual(SyncEngine.livePartIndex("live-main", for: .main), 0)
        XCTAssertEqual(SyncEngine.livePartIndex("live-main-2", for: .main), 1)
        XCTAssertNil(SyncEngine.livePartIndex("live-groups", for: .main))
    }

    func testOutboxSendsKeyEnvelopesBeforeMessagesAndPacksBeforeAnswersOnTie() async {
        // Deliberately invert localId order so localId alone would send 8572 before 8571 and 8575 before 8573
        let items = [
            OutboxItem(localId: "a-msg", target: .main, kind: Enc.msg, tags: [], content: "", createdAt: 1000, status: .queued, dm: "r1"),
            OutboxItem(localId: "z-key", target: .main, kind: Enc.key, tags: [], content: "", createdAt: 1000, status: .queued, dm: "r1"),
            OutboxItem(localId: "a-ans", target: .main, kind: Enc.answer, tags: [], content: "", createdAt: 1000, status: .queued, dm: nil),
            OutboxItem(localId: "z-pack", target: .main, kind: Enc.pack, tags: [], content: "", createdAt: 1000, status: .queued, dm: nil),
        ]
        var order = [Int]()
        _ = await OutboxPass.run(items) { item in
            order.append(item.kind)
            return .sent(nil)
        }
        XCTAssertEqual(order, [Enc.key, Enc.msg, Enc.pack, Enc.answer])
    }

    func testTransientSignerErrorsAreNotPermanent() {
        XCTAssertTrue(DirectMessages.isTransientSignerError(BelfryError.signer("connection closed")))
        XCTAssertTrue(DirectMessages.isTransientSignerError(BelfryError.signer("timeout: signer")))
        XCTAssertFalse(DirectMessages.isTransientSignerError(BelfryError.invalid("bad mac")))
        let me = String(repeating: "c", count: 64)
        XCTAssertEqual(DmReactions.removeTags(reaction: "rx1", participants: [me], me: me), [["e", "rx1"], ["k", "7"], ["p", me]])
    }
}
