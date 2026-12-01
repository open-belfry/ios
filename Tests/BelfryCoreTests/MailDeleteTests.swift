import Foundation
import XCTest
@testable import BelfryCore

// Deleting an e-mail thread from the inbox swipe (the lead's CH-94; server docs/moderation.md,
// verified live 2026-12-01): a call made at once; the row goes only on 2xx (also "already");
// 403 and 503 / no answer leave it. A label naming a deleted card draws nothing.

final class MailDeleteTests: XCTestCase {
    let group = "inbox-1a2b"
    let card = String(repeating: "c", count: 64)
    let other = String(repeating: "e", count: 64)

    func cardEvent() -> NostrEvent {
        NostrEvent(id: card, pubkey: other, createdAt: 100, kind: 9, tags: [["h", group]], content: "Hello")
    }

    func label(_ v: String, at: Int, id: String) -> NostrEvent {
        NostrEvent(id: id, pubkey: other, createdAt: at, kind: 1985,
                   tags: [["h", group], ["L", Derive.inboxNS], ["l", v, Derive.inboxNS], ["e", card]] + (v == "assigned" ? [["p", other]] : []), content: "")
    }

    func testNowResult() {
        XCTAssertEqual(HttpCall.now(status: 200), .done)
        XCTAssertEqual(HttpCall.now(status: 204), .done)
        XCTAssertEqual(HttpCall.now(status: 403), .notAllowed)
        XCTAssertEqual(HttpCall.now(status: 503), .tryAgain)
        XCTAssertEqual(HttpCall.now(status: 0), .tryAgain)
        XCTAssertEqual(HttpCall.now(status: 401), .tryAgain)
    }

    func testCallNowShowsTheDeleteOnlyWhenDone() async throws {
        let me = try LocalSigner(secret: Keys.generateSecret())
        var answers: [(String, Int)] = [("{\"error\":\"not_allowed\"}", 403), ("{\"error\":\"relay\"}", 503), ("{\"already\":true}", 200)]
        var bodies = [String]()
        let e = SyncEngine(config: .defaults(domain: "example.org"), db: try Database(path: NSTemporaryDirectory() + "belfry-test-\(UUID().uuidString).sqlite"),
                           signer: me, localOnly: true, attachmentsDir: URL(fileURLWithPath: NSTemporaryDirectory()))
        e.transport = { req in
            bodies.append(String(decoding: req.httpBody ?? Data(), as: UTF8.self))
            XCTAssertTrue(req.value(forHTTPHeaderField: "Authorization")?.hasPrefix("Nostr ") == true)
            let a = answers.removeFirst()
            return (Data(a.0.utf8), a.1)
        }
        e.add([cardEvent()], verify: false)
        let call = HttpCall(url: "https://belfry.example.org/api/v1/message-delete", json: ["channel": group, "id": card, "thread": true])
        let display = Draft(kind: 9005, tags: [["h", group], ["e", card], ["thread", "1"]])
        func gone() -> Bool { Derive(events: e.snapshot(), me: me.pubkey).deleted().contains(card) }

        let a1 = try await e.callNow(call, display: display)
        XCTAssertEqual(HttpCall.now(status: a1.status), .notAllowed)
        XCTAssertFalse(gone(), "403: the row stays")
        let a2 = try await e.callNow(call, display: display)
        XCTAssertEqual(HttpCall.now(status: a2.status), .tryAgain)
        XCTAssertFalse(gone(), "503: the row stays")
        let a3 = try await e.callNow(call, display: display)
        XCTAssertEqual(HttpCall.now(status: a3.status), .done)
        XCTAssertTrue(gone(), "200 already: gone")
        XCTAssertEqual(bodies.count, 3)
        XCTAssertTrue(bodies[0].contains("\"thread\":true"))
        // never through the outbox
        XCTAssertTrue(e.outboxItems().isEmpty)
    }

    func testNoAnswerThrows() async throws {
        let me = try LocalSigner(secret: Keys.generateSecret())
        let e = SyncEngine(config: .defaults(domain: "example.org"), db: try Database(path: NSTemporaryDirectory() + "belfry-test-\(UUID().uuidString).sqlite"),
                           signer: me, localOnly: true, attachmentsDir: URL(fileURLWithPath: NSTemporaryDirectory()))
        e.transport = { _ in throw URLError(.notConnectedToInternet) }
        do {
            _ = try await e.callNow(HttpCall(url: "https://belfry.example.org/api/v1/message-delete", json: [:]), display: Draft(kind: 9005, tags: [["e", card]]))
            XCTFail("no answer must throw")
        } catch {}
        XCTAssertTrue(e.outboxItems().isEmpty)
    }

    func testLabelOfADeletedCardDrawsNothing() {
        let mod = String(repeating: "a", count: 64)
        let del = NostrEvent(id: String(repeating: "d", count: 64), pubkey: mod, createdAt: 300, kind: 9005,
                             tags: [["h", group], ["e", card], ["thread", "1"]], content: "")
        let labels = [label("closed", at: 200, id: String(repeating: "1", count: 64)), label("assigned", at: 201, id: String(repeating: "2", count: 64))]
        let live = Derive(events: [cardEvent()] + labels, me: mod)
        XCTAssertEqual(live.inboxStates(group)[card]?.status, .closed)
        XCTAssertEqual(live.channelLog(group).filter { $0.ev.kind == 1985 }.count, 2)
        let after = Derive(events: [cardEvent()] + labels + [del], me: mod)
        XCTAssertTrue(after.inboxStates(group).isEmpty, "no count from a label of a deleted card")
        XCTAssertFalse(after.channelLog(group).contains { $0.ev.kind == 1985 }, "no ghost line")
        // a label whose card never came
        let never = Derive(events: labels, me: mod)
        XCTAssertTrue(never.inboxStates(group).isEmpty)
        XCTAssertFalse(never.channelLog(group).contains { $0.ev.kind == 1985 })
    }
}
