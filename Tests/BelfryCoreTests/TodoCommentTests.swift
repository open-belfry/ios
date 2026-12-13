import XCTest
@testable import BelfryCore

// CH-101 (2026-12-14): a to-do comment (2103) carries mentions as a kind 9 does: `nostr:npub…` in
// the text and one `p` per person, after ["e", task] and the group's tags; files are added by the
// outbox (imeta) as for any message. Old comments without tags still read.
final class TodoCommentTests: XCTestCase {
    func testMentionsBecomePTags() throws {
        let a = String(repeating: "a", count: 64), b = String(repeating: "b", count: 64)
        let na = try XCTUnwrap(Bech32.npub(a)), nb = try XCTUnwrap(Bech32.npub(b))
        let d = Actions.commentTask("g", taskId: "t1", text: "ask nostr:\(na) and nostr:\(nb), then nostr:\(na) again")
        XCTAssertEqual(d.kind, 2103)
        XCTAssertEqual(d.tags, [["e", "t1"]] + Actions.taskTags("g") + [["p", a], ["p", b]])
    }

    func testPlainCommentUnchanged() {
        let d = Actions.commentTask("g", taskId: "t1", text: "Ordered: two cubic metres.")
        XCTAssertEqual(d.tags, [["e", "t1"]] + Actions.taskTags("g"))
        XCTAssertEqual(d.content, "Ordered: two cubic metres.")
    }

    func testLimitKept() {
        let d = Actions.commentTask("g", taskId: "t1", text: String(repeating: "x", count: 2500))
        XCTAssertEqual(d.content.utf16.count, 2000)
    }
}
