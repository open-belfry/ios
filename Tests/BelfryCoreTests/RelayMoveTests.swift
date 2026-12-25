import Foundation
import XCTest
@testable import BelfryCore

/// SRV-78: the members-only relay moves to relay.members.<domain>. belfry.json's
/// relays.community is taken only on the belfry's own hosts; a moved relay is used at once,
/// with the same store and outbox.
final class RelayMoveTests: XCTestCase {
    func testTheFallbackIsTheMembersName() {
        XCTAssertEqual(BelfryConfig.defaults(domain: "Riverside.example").mainRelay, "wss://relay.members.riverside.example")
        XCTAssertEqual(BelfryConfig.from(domain: "x.org", document: [:]).mainRelay, "wss://relay.members.x.org")
        // the old name belfry.sh answers only relay.belfry.sh
        XCTAssertEqual(BelfryConfig.defaults(domain: "belfry.sh").mainRelay, "wss://relay.belfry.sh")
    }

    func testOwnHostsOnly() {
        let doc: (String) -> [String: Any] = { ["relays": ["community": $0, "groups": $0], "domains": ["primary": "new.org", "also": ["x.org"], "redirects": ["old.org"]]] }
        let ok = ["wss://relay.members.x.org": "wss://relay.members.x.org", "wss://relay.x.org/": "wss://relay.x.org", "wss://x.org": "wss://x.org",
                  "wss://relay.new.org": "wss://relay.new.org", "wss://relay.old.org": "wss://relay.old.org",
                  "WSS://Relay.Members.X.org": "wss://relay.members.x.org", "wss://relay.x.org:4443/": "wss://relay.x.org:4443",
                  " wss://relay.x.org ": "wss://relay.x.org"]
        for (given, kept) in ok {
            let c = BelfryConfig.from(domain: "x.org", document: doc(given))
            XCTAssertEqual(c.mainRelay, kept, given)
            XCTAssertEqual(c.groupsRelay, kept, given)
        }
        var held = BelfryConfig.defaults(domain: "x.org")
        held.mainRelay = "wss://relay.x.org"; held.groupsRelay = "wss://groups.x.org"
        for bad in ["ws://relay.x.org", "https://relay.x.org", "wss://evil.org", "wss://x.org.evil.org", "wss://evilx.org",
                    "wss://user@relay.x.org", "relay.x.org", "wss://", "wss://relay.x.org/path", "wss://relay.x.org//",
                    "wss://relay.x.org/?a=1", "wss://relay.x.org?a=1", "wss://relay.x.org#f", "wss://relay.x.org/#"] {
            // ignored: the relays held stay, or the defaults at a first reading
            let kept = BelfryConfig.from(domain: "x.org", document: doc(bad), current: held)
            XCTAssertEqual(kept.mainRelay, "wss://relay.x.org", bad)
            XCTAssertEqual(kept.groupsRelay, "wss://groups.x.org", bad)
            let first = BelfryConfig.from(domain: "x.org", document: doc(bad))
            XCTAssertEqual(first.mainRelay, "wss://relay.members.x.org", bad)
            XCTAssertEqual(first.groupsRelay, "wss://groups-relay.x.org", bad)
        }
    }

    func testATrailingSlashIsNoMove() {
        var a = BelfryConfig.defaults(domain: "x.org"); a.mainRelay = "wss://relay.x.org/"; a.groupsRelay = "wss://Groups-Relay.x.org"
        let b = BelfryConfig.from(domain: "x.org", document: ["relays": ["community": "wss://relay.x.org", "groups": "wss://groups-relay.x.org/"]], current: a)
        XCTAssertTrue(b.sameRelays(a))
        XCTAssertEqual(b.mainRelay, "wss://relay.x.org")
        XCTAssertEqual(BelfryConfig.normalRelay("wss://R.x.org:443/"), "wss://r.x.org:443")
        XCTAssertNil(BelfryConfig.normalRelay("wss://r.x.org/a"))
    }

    func testReopenedOncePerAccountPerRun() {
        var moves = RelayMoves()
        XCTAssertTrue(moves.mayReopen("slot1|x.org"))
        // values that keep alternating, or a copy that failed to save: no second reopen
        XCTAssertFalse(moves.mayReopen("slot1|x.org"))
        XCTAssertFalse(moves.mayReopen("slot1|x.org"))
        XCTAssertTrue(moves.mayReopen("slot2|y.org"))
        var nextRun = RelayMoves() // a new run of the app
        XCTAssertTrue(nextRun.mayReopen("slot1|x.org"))
    }

    func testAChangedRelayIsSeen() {
        let a = BelfryConfig.from(domain: "x.org", document: ["relays": ["community": "wss://relay.x.org"]])
        let b = BelfryConfig.from(domain: "x.org", document: ["relays": ["community": "wss://relay.members.x.org"]])
        var c = a; c.name = "Renamed"; c.etag = "\"2\""
        XCTAssertFalse(a.sameRelays(b))
        XCTAssertTrue(a.sameRelays(c))
        var g = a; g.groupsRelay = "wss://groups.x.org"
        XCTAssertFalse(a.sameRelays(g))
        // a copy stored by an older reading is read again in full (no ETag): the new fallback applies
        XCTAssertEqual(BelfryConfig.reading, 7) // 7: belfry.json `agents_run`; 6: belfry.json `branding.backdrop` (SPEC 19.81)
    }

    /// The session opened again on the moved relay: what was queued for the members-only relay
    /// is still there and goes to the new address.
    func testTheOutboxFollowsTheRelay() throws {
        let path = NSTemporaryDirectory() + "belfry-test-\(UUID().uuidString).sqlite"
        defer { try? FileManager.default.removeItem(atPath: path) }
        let me = try LocalSigner(secret: Keys.generateSecret())
        let dir = URL(fileURLWithPath: NSTemporaryDirectory())
        let old = BelfryConfig.defaults(domain: "x.org").with(mainRelay: "wss://relay.x.org")
        let e1 = SyncEngine(config: old, db: try Database(path: path), signer: me, localOnly: true, attachmentsDir: dir)
        e1.db.putOutbox(OutboxItem(target: .main, kind: 30078, content: "{}", tags: [["d", Derive.profileD]], createdAt: 1_800_000_000))
        XCTAssertEqual(e1.url(.main), "wss://relay.x.org")
        e1.stop()
        let moved = BelfryConfig.from(domain: "x.org", document: ["relays": ["community": "wss://relay.members.x.org"]], current: old)
        XCTAssertFalse(moved.sameRelays(old))
        let e2 = SyncEngine(config: moved, db: try Database(path: path), signer: me, localOnly: true, attachmentsDir: dir)
        XCTAssertEqual(e2.url(.main), "wss://relay.members.x.org")
        XCTAssertEqual(e2.outboxItems().map(\.target), [.main])
    }
}

private extension BelfryConfig {
    func with(mainRelay m: String) -> BelfryConfig { var c = self; c.mainRelay = m; return c }
}
