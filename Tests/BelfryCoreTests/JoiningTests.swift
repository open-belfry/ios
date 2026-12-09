import XCTest
@testable import BelfryCore

/// A request to join is a message (ONB-85, ONB-86; collective-belfry docs/join-requests.md; ported
/// from Android's JoiningTest at 322c12b4 and the web's joining.ts).
final class JoiningTests: XCTestCase {
    let me = String(repeating: "a", count: 64), ana = String(repeating: "b", count: 64), lina = String(repeating: "c", count: 64)
    let guest = String(repeating: "d", count: 64), gk = String(repeating: "f", count: 64), other = String(repeating: "e", count: 64)
    var n = 0
    func ev(_ pk: String, _ kind: Int, _ at: Int, _ tags: [Tag], _ c: String = "") -> NostrEvent {
        n += 1
        return NostrEvent(id: String(format: "%064x", 5000 + n), pubkey: pk, createdAt: at, kind: kind, tags: tags, content: c)
    }

    func testRequestThread() {
        let j = Derive.joiningId
        let ask = ev(lina, 9, 100, [["h", j], ["request", "join"], ["application", "13"], ["name", "Lina"]], "I teach pottery")
        func react(_ who: String, _ e: String, _ at: Int) -> NostrEvent { ev(who, 7, at, Actions.react(j, messageId: ask.id, author: lina, emoji: e).tags, e) }
        let mineThumb = react(me, "+", 210)
        let gone = react(other, "👍", 220)
        let events = [
            ev(gk, 9007, 10, [["h", j]]), ev(gk, 9002, 11, [["h", j], ["name", "Requests to join"], ["open"]]),
            ev(gk, 9000, 12, [["h", j], ["p", me]]), ev(gk, 9000, 12, [["h", j], ["p", ana]]), ev(gk, 9000, 12, [["h", j], ["p", other]]),
            ev(gk, 9000, 13, [["h", "general"], ["p", guest, "member"], ["guest", "2026-12-31"]]),
            ask,
            react(ana, "👍🏽", 200), mineThumb, react(lina, "👍", 205), react(guest, "👍", 206), gone,
            ev(other, 5, 230, [["h", j], ["e", gone.id], ["k", "7"]]),
            react(ana, "☕", 240), react(me, "☕", 241), react(ana, "❤️", 242),
            ev(ana, 1111, 300, Actions.postThreadReply(j, rootId: ask.id, rootPubkey: lina, text: "Kiln too?").tags, "Kiln too?"),
            ev(other, 1985, 400, [["h", j], ["L", Derive.requestOutcomeNS], ["l", "accepted", Derive.requestOutcomeNS], ["e", ask.id], ["p", lina]]),
            ev(gk, 1985, 401, [["h", j], ["L", Derive.requestOutcomeNS], ["l", "declined", Derive.requestOutcomeNS], ["e", ask.id], ["p", lina], ["by", ana]]),
        ]
        let d = Derive(events: events, context: WorldContext(me: me, groupsKey: gk, kinds: [guest: "guest"]))
        guard let t = d.requestThread(ask.id) else { return XCTFail("no thread") }
        XCTAssertEqual(Set(t.vouchers.keys), [ana, me], "members' 👍 (a skin tone, a +) count; the asker's, a guest's and a deleted one don't")
        XCTAssertEqual(t.vouchers[ana], 200)
        XCTAssertEqual(t.mineThumb, mineThumb.id)
        XCTAssertEqual(t.others.map(\.emoji), ["☕", "❤️"], "every emoji but 👍, most first")
        XCTAssertNotNil(t.others[0].mine)
        XCTAssertEqual(t.replies.map(\.text), ["Kiln too?"])
        XCTAssertEqual(t.outcome, "declined", "only the groups key writes the outcome")
        // a group that asks no vouches (ONB-89, as Android's requestThreadOf): 👍 is a reaction chip
        let plain = d.requestThread(ask.id, thumbIsVouch: false)
        XCTAssertEqual(plain?.vouchers.count, 0)
        XCTAssertNil(plain?.mineThumb)
        XCTAssertEqual(Set(plain?.others.map(\.emoji) ?? []), ["👍", "☕", "❤️"])
        XCTAssertEqual(d.requestMessage(application: 13), ask.id)
        XCTAssertNil(d.requestThread(String(repeating: "9", count: 64)))
        XCTAssertTrue(Derive.hiddenPlace(j))
        XCTAssertEqual(Derive.requestEmoji(""), "👍")
        XCTAssertEqual(Derive.requestEmoji("👍🏿"), "👍")
    }

    func testListEventAndApplicantSide() {
        let rows = BelfryAPI.parseRequests([["id": 13, "name": "Lina", "motivation": "x", "created": "", "vouches": 0, "vouched": false,
                                                         "event": String(repeating: "1", count: 64)],
                                                        ["id": 14, "name": "Old", "motivation": "", "created": "", "vouches": 0, "vouched": false, "event": "nope"]])
        XCTAssertEqual(rows.map(\.event), [String(repeating: "1", count: 64), nil])

        let a = WayIn.answer(.applyStatus, status: 200, body: ["state": "pending", "name": "Lina", "motivation": "x",
            "thread": ["id": "t1", "comments": [["id": "c1", "name": "", "text": "Welcome", "at": 50, "mine": false],
                                               ["id": "c2", "name": "Lina", "text": "Thanks", "at": 60, "mine": true], ["nope": 1]],
                       "reactions": [["emoji": "👍", "count": 2], ["emoji": "", "count": 1]]]], domain: "x.org")
        XCTAssertEqual(a.screen, .pending)
        XCTAssertEqual(a.thread?.comments.map(\.name), ["Somebody", "Lina"], "a name it has none for is Somebody")
        XCTAssertEqual(a.thread?.comments.last?.mine, true)
        XCTAssertEqual(a.thread?.reactions.map(\.emoji), ["👍"])
        XCTAssertNil(WayIn.answer(.applyStatus, status: 200, body: ["state": "pending"], domain: "x.org").thread)
        XCTAssertNotNil(WayIn.answer(.applyStatus, status: 200, body: ["state": "declined", "thread": ["id": "t1", "comments": []]], domain: "x.org").thread)

        let ok = WayIn.answer(.applyComment, status: 200, body: ["comment": ["id": "c3", "name": "Lina", "text": "Sure", "at": 70, "mine": true]], domain: "x.org")
        XCTAssertEqual(ok.comment?.text, "Sure"); XCTAssertNil(ok.message)
        XCTAssertEqual(WayIn.answer(.applyComment, status: 409, body: ["error": "decided"], domain: "x.org").message, "Your request has been answered.")
        XCTAssertEqual(WayIn.answer(.applyComment, status: 429, body: ["error": "too_many"], domain: "x.org").message, "Too many replies for now. Try again in an hour.")
        XCTAssertEqual(WayIn.answer(.applyComment, status: 500, body: ["error": "boom"], domain: "x.org").message, WayIn.words["other"])
        XCTAssertEqual(WayIn.commentBody(text: "  hi  ", clientId: "k")["text"] as? String, "hi")
    }
}
