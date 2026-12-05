import XCTest
@testable import BelfryCore

final class SyncLogTests: XCTestCase {
    private func item(_ id: String, kind: Int = 9, http: HttpCall? = nil, dm: String? = nil) -> OutboxItem {
        OutboxItem(localId: id, target: http == nil ? .groups : .api, kind: kind, content: "secret text", tags: [["h", "g"]], createdAt: 100, dm: dm, http: http)
    }

    func testStatesTriesAndReasons() {
        var now = 1000
        let log = SyncLog(clock: { now })
        var saved = 0
        log.onChange = { _ in saved += 1 }
        let m = item("a")
        log.queued(m)
        XCTAssertEqual(log.all().first?.state, .waiting)
        now += 5
        log.attempt(m, error: "timeout: no connection")
        XCTAssertEqual(log.all().first?.state, .waiting)
        XCTAssertEqual(log.all().first?.tries, 1)
        XCTAssertEqual(log.all().first?.reason, "no connection")
        log.attempt(m, error: nil)
        XCTAssertEqual(log.all().first?.state, .done)
        XCTAssertEqual(log.all().first?.tries, 2)
        XCTAssertEqual(log.all().first?.at, 1000)
        let r = item("b", kind: 7)
        log.queued(r)
        log.attempt(r, error: "blocked: not allowed")
        XCTAssertEqual(log.all().first?.state, .refused)
        XCTAssertEqual(log.all().first?.what, "A reaction")
        let c = item("c")
        log.queued(c)
        log.cancelled("c")
        XCTAssertEqual(log.all().first?.state, .cancelled)
        XCTAssertGreaterThan(saved, 0)
        // never the content
        XCTAssertFalse(log.all().contains { $0.what.contains("secret") || ($0.reason ?? "").contains("secret") })
    }

    func testWords() {
        XCTAssertEqual(SyncLog.what(item("d", dm: "r")), "A direct message")
        let decide = Decisions.call(base: "https://x/api", path: Decisions.applications, id: 3, approve: true)
        XCTAssertEqual(SyncLog.what(item("e", kind: 27235, http: decide)), "Accepting a request to join")
        let evs = (0..<3).map { NostrEvent(id: "\($0)", pubkey: "p", createdAt: 1, kind: $0 == 0 ? 7 : 9, tags: [], content: "x") }
        XCTAssertEqual(SyncLog.receivedWords(evs), "3 events: 2 messages, 1 reactions")
    }

    func testKeepsTheNewest() {
        let log = SyncLog()
        for i in 0..<(SyncLog.keep + 20) { log.queued(item("i\(i)")) }
        XCTAssertEqual(log.all().count, SyncLog.keep)
        XCTAssertEqual(log.all().first?.id, "i\(SyncLog.keep + 19)")
    }

    func testApiLanes() {
        let a = item("x", kind: 27235, http: Decisions.call(base: "https://x/api", path: Decisions.applications, id: 1, approve: true))
        let b = item("y", kind: 27235, http: Decisions.call(base: "https://x/api", path: Decisions.applications, id: 2, approve: true))
        var a2 = a; a2.tags = []; var b2 = b; b2.tags = []
        XCTAssertNotEqual(OutboxPass.lane(a2), OutboxPass.lane(b2))
        XCTAssertEqual(OutboxPass.lane(a), "h:g") // a call about a group keeps the group's order
    }
}

final class ClientIdTests: XCTestCase {
    func testClientIdAndStaleness() {
        let c = Decisions.call(base: "https://x/api", path: Decisions.applications, id: 4, approve: true)
        let id = "local-" + String(repeating: "a", count: 16)
        XCTAssertTrue(HttpCall.isClientId(id))
        XCTAssertFalse(HttpCall.isClientId("short"))
        XCTAssertFalse(HttpCall.isClientId("has space here"))
        let w = c.withClientId(id)
        XCTAssertEqual(w.json["client_id"] as? String, id)
        XCTAssertEqual(w.json["decide"] as? Int, 4)
        XCTAssertEqual(w.withClientId("local-bbbbbbbbbbbbbbbb").json["client_id"] as? String, id) // kept on every try
        XCTAssertFalse(c.setsState)
        XCTAssertTrue(Decisions.vouchCall(base: "https://x/api", id: 1, on: true).setsState)
        XCTAssertTrue(HttpCall(url: "https://x/api/group-meta", json: ["channel": "g"]).setsState)
        XCTAssertTrue(Decisions.isDecision(w))
    }
}
