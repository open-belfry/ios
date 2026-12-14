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
}
