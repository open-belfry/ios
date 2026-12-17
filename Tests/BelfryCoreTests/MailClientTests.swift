import Foundation
import XCTest
@testable import BelfryCore

/// Mail client access (server docs/imap.md §4, SPEC 19.78): belfry.json's `imap` block, the
/// `status` answer, the words of the screens.
final class MailClientTests: XCTestCase {
    func testBelfryJsonImapOnlyWhenOn() {
        let off = BelfryConfig.from(domain: "x.org", document: [:])
        XCTAssertNil(off.imap)
        let on = BelfryConfig.from(domain: "x.org", document: ["imap": ["host": "X.org", "imap": 993, "smtp": 465, "submission": 587]])
        XCTAssertEqual(on.imap, MailClientConfig(host: "x.org", imap: 993, smtp: 465, submission: 587))
        // no host: treated as off
        XCTAssertNil(BelfryConfig.from(domain: "x.org", document: ["imap": ["imap": 993]]).imap)
        // a port out of range falls back to the default
        XCTAssertEqual(BelfryConfig.from(domain: "x.org", document: ["imap": ["host": "x.org", "smtp": 0]]).imap?.smtp, 465)
    }

    func testStatusParses() {
        let b: [String: Any] = [
            "available": true, "on": true, "address": "sam@x.org", "username": "sam@x.org",
            "server": ["host": "x.org", "imap": ["port": 993, "security": "tls"],
                       "smtp": [["port": 465, "security": "tls"], ["port": 587, "security": "starttls"]], "username": "sam@x.org"],
            "passwords": [["id": "abcde", "name": "Thunderbird", "created": 1_700_000_000, "last_used": NSNull(), "ready": true],
                          ["id": "fghjk", "name": "iPhone Mail", "created": 1_700_100_000, "last_used": 1_700_200_000, "ready": true]],
            "folders": ["garden@x.org"],
        ]
        let s = MailClientStatus.parse(b)
        XCTAssertTrue(s.on)
        XCTAssertEqual(s.address, "sam@x.org")
        XCTAssertEqual(s.passwords.map(\.name), ["Thunderbird", "iPhone Mail"])
        XCTAssertNil(s.passwords[0].lastUsed)
        XCTAssertEqual(s.passwords[1].lastUsed, 1_700_200_000)
        XCTAssertEqual(s.server?.smtp.map(\.words), ["SSL/TLS", "STARTTLS"])
        XCTAssertEqual(s.folders, ["garden@x.org"])
        XCTAssertEqual(s.since, 1_700_000_000)
        XCTAssertFalse(MailClientStatus.parse(["on": false]).on)
    }

    func testWords() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        let now = 1_765_886_400 // 2025-12-16 12:00 UTC
        XCTAssertEqual(MailClientWords.lastUsed(nil, now: now, calendar: cal), "Never used")
        XCTAssertEqual(MailClientWords.lastUsed(now - 300, now: now, calendar: cal), "Last used 5 min ago")
        XCTAssertEqual(MailClientWords.lastUsed(now - 7200, now: now, calendar: cal), "Last used 2 hours ago")
        XCTAssertEqual(MailClientWords.lastUsed(now - 86400, now: now, calendar: cal), "Last used yesterday")
        XCTAssertEqual(MailClientWords.cleanName("  Thunderbird   on  laptop "), "Thunderbird on laptop")
        XCTAssertNil(MailClientWords.cleanName("   "))
        XCTAssertNil(MailClientWords.cleanName(String(repeating: "a", count: 61)))
    }

    /// The password just made is never something the store could keep.
    func testMadeIsNotCodable() {
        XCTAssertFalse((MailClientMade(password: "p", name: "n", server: nil) as Any) is Encodable)
    }
}
