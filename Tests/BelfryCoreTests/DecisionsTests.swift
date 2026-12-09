import XCTest
@testable import BelfryCore

final class DecisionsTests: XCTestCase {
    private func item(_ path: String, _ id: Int, _ status: OutboxItem.Status = .queued) -> OutboxItem {
        OutboxItem(target: .api, kind: 27235, content: "", tags: [], createdAt: 1, status: status,
                   http: Decisions.call(base: "https://chat.example.org/api", path: path, id: id, approve: true))
    }

    func testCallBody() {
        let c = Decisions.call(base: "https://x/api", path: Decisions.applications, id: 12, approve: false)
        XCTAssertEqual(c.url, "https://x/api/applications")
        XCTAssertEqual(c.json["decide"] as? Int, 12)
        XCTAssertEqual(c.json["approve"] as? Bool, false)
    }

    func testQueuedDecisionStaysHiddenAndFailedComesBack() {
        let items = [item(Decisions.applications, 1), item(Decisions.applications, 2, .failed), item(Decisions.agentRequests, 3)]
        // 1 queued, 2's call failed for good (shows again), 4 sent earlier on this device
        XCTAssertEqual(Decisions.hidden(decided: [1, 2, 4], items: items, path: Decisions.applications), [1, 4])
        // an agent request's queued decision doesn't hide an application with the same number
        XCTAssertEqual(Decisions.hidden(decided: [], items: items, path: Decisions.agentRequests), [3])
        // queued from an earlier launch (nothing in memory): still hidden
        XCTAssertEqual(Decisions.hidden(decided: [], items: items, path: Decisions.applications), [1])
    }

    func testDecidedAlreadyIsDoneAndServerErrorsRetry() {
        let decide = Decisions.call(base: "https://x/api", path: Decisions.applications, id: 1, approve: true)
        let ev = Decisions.eventCall(base: "https://x/api", d: "abc", pubkey: "p", approve: false, ticket: nil)
        let decided = Data("{\"error\":\"decided\"}".utf8), gone = Data("{\"error\":\"not_found\"}".utf8)
        for c in [decide, ev] {
            XCTAssertTrue(Decisions.isDecision(c))
            XCTAssertNil(c.outcome(status: 409, body: decided))
            XCTAssertNil(c.outcome(status: 404, body: gone))
            XCTAssertEqual(Outbox.classify(c.outcome(status: 503, body: Data())!), .retry)
        }
        XCTAssertEqual(ev.url, "https://x/api/events/abc/decide")
        XCTAssertEqual(ev.json["action"] as? String, "decline")
        // other calls keep the old rules: a vouch or a channel setting refused stays refused
        let vouch = HttpCall(url: "https://x/api/applications", json: ["vouch": 1, "on": true])
        let meta = HttpCall(url: "https://x/api/group-meta", json: ["channel": "g"])
        XCTAssertFalse(Decisions.isDecision(vouch))
        XCTAssertEqual(Outbox.classify(vouch.outcome(status: 409, body: decided)!), .failed)
        XCTAssertEqual(Outbox.classify(meta.outcome(status: 404, body: gone)!), .failed)
        XCTAssertEqual(Outbox.classify(HttpCall.outcome(status: 503, body: Data())!), .retry)
        XCTAssertEqual(Outbox.classify(HttpCall.outcome(status: 0, body: Data())!), .retry)
        XCTAssertEqual(Outbox.classify(HttpCall.outcome(status: 409, body: Data("{\"error\":\"archived\"}".utf8))!), .failed)
    }

    func testFailedMarkParsed() {
        let r = BelfryAPI.parseRequests([["id": 5, "name": "Nora", "failed": true], ["id": 6, "name": "Lou"]])
        XCTAssertEqual(r.map(\.failed), [true, false])
        let a = BelfryAPI.parseAgentRequests([["id": 7, "pubkey": String(repeating: "b", count: 64), "failed": true]])
        XCTAssertEqual(a.first?.failed, true)
    }

    func testQueuedVouchesOverlay() {
        let base = "https://x/api"
        func q(_ id: Int, _ on: Bool, at: Int, _ st: OutboxItem.Status = .queued) -> OutboxItem {
            OutboxItem(target: .api, kind: 27235, content: "", tags: [], createdAt: at, status: st, http: Decisions.vouchCall(base: base, id: id, on: on))
        }
        let v = Decisions.queuedVouches([q(1, true, at: 1), q(1, false, at: 2), q(2, true, at: 1, .failed), q(3, true, at: 1)])
        XCTAssertEqual(v, [1: false, 3: true])
        let r = BelfryRequest(id: 1, name: "N", motivation: "", created: "", vouches: 1, vouched: false, email: nil)
        XCTAssertEqual(r.vouching(true).vouches, 2)
        XCTAssertEqual(r.vouching(true).vouching(true).vouches, 2)
        XCTAssertEqual(r.vouching(false).vouches, 1)
        XCTAssertFalse(Decisions.isDecision(Decisions.vouchCall(base: base, id: 1, on: true)))
    }

    func testVouchesByAndDecisionKeys() {
        let pk = String(repeating: "a", count: 64)
        let r = BelfryAPI.parseRequests([["id": 1, "name": "Nora", "vouches": 1, "vouches_by": [["pubkey": pk, "name": "Ana", "at": 1700], ["pubkey": "bad"], ["pubkey": pk, "at": -3]]], ["id": 2, "name": "Omar"]])
        XCTAssertEqual(r[0].vouchesBy, [Voucher(pubkey: pk, name: "Ana", at: 1700), Voucher(pubkey: pk, name: "", at: 0)])
        XCTAssertNil(r[1].vouchesBy)
        let me = String(repeating: "c", count: 64)
        let on = r[0].vouching(true, me: me, at: 1800)
        XCTAssertEqual(on.vouches, 2)
        XCTAssertEqual(on.vouchesBy?.last, Voucher(pubkey: me, name: "", at: 1800))
        XCTAssertEqual(on.vouching(false, me: me, at: 1900).vouchesBy?.contains { $0.pubkey == me }, false)

        let base = "https://x/api"
        func item(_ c: HttpCall) -> OutboxItem { OutboxItem(target: .api, kind: 27235, content: "", tags: [], createdAt: 1, status: .queued, http: c) }
        XCTAssertEqual(Decisions.key(item(Decisions.call(base: base, path: Decisions.applications, id: 4, approve: true)))?.key, "p:4")
        XCTAssertEqual(Decisions.key(item(Decisions.call(base: base, path: Decisions.agentRequests, id: 7, approve: false)))?.approve, false)
        let g = Decisions.key(item(HttpCall(url: base + "/group-requests/decide", json: ["channel": "tools", "pubkey": pk, "action": "approve"])))
        XCTAssertEqual(g?.key, "g:tools:\(pk)"); XCTAssertEqual(g?.approve, true)
        let ev = OutboxItem(target: .groups, kind: 9001, content: "", tags: [["h", "tools"], ["p", pk]], createdAt: 1, status: .queued)
        XCTAssertEqual(Decisions.key(ev)?.key, "g:tools:\(pk)"); XCTAssertEqual(Decisions.key(ev)?.approve, false)
        XCTAssertNil(Decisions.key(item(Decisions.vouchCall(base: base, id: 1, on: true))))
    }
}
