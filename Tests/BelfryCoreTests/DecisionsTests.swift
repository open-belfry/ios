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
        XCTAssertNil(HttpCall.outcome(status: 409, body: Data("{\"error\":\"decided\"}".utf8)))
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
}
