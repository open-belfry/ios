import Foundation
import XCTest
@testable import BelfryCore

/// The belfry's homepage (UI-88, SPEC 19.82; server docs/branding.md §3): the answer per audience,
/// keys never kept as names, the follow body and its errors, the privacy body.
final class BelfryHomeTests: XCTestCase {
    let ana = String(repeating: "a", count: 64)
    let ben = String(repeating: "b", count: 64)
    let ev1 = String(repeating: "e", count: 64)

    func member(_ audience: String = "member") -> [String: Any] {
        [
            "audience": audience, "name": "Riverside Commons", "description": "Neighbours sharing tools.",
            "logo": "https://demo.belfry.sh/logo.png", "cover": "http://demo.belfry.sh/cover.jpg",
            "domain": "Demo.Belfry.sh", "since": "2025-03",
            "links": ["chat": "https://chat.demo.belfry.sh/", "apply": "https://chat.demo.belfry.sh/apply",
                      "events": "https://demo.belfry.sh/events", "console": "https://belfry.demo.belfry.sh/"],
            "stats": ["members": 128, "members_new_month": 5, "open_channels": 3, "events_month": 6,
                      "active_month": 46, "groups": 12, "channels": 9],
            "updates": [
                ["channel": "general", "channel_name": "announcements", "at": 1_765_900_000, "text": "The kitchen opens on Sundays.",
                 "author": ["name": "Ana Silva", "picture": "https://demo.belfry.sh/ana.jpg", "pubkey": ana], "id": ev1],
                ["channel": "garden-1a2b", "channel_name": "#garden", "at": 1_765_800_000, "text": "Seed swap.",
                 "author": ["name": "npub1qqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqq", "picture": "javascript:alert(1)"]],
                ["channel": "general", "at": 1_765_700_000, "text": "   ", "author": ["name": "Ben"]],
            ],
            "most_active": [
                ["pubkey": ana, "name": "Ana Silva", "picture": "https://demo.belfry.sh/ana.jpg", "messages": 41],
                ["pubkey": ben, "name": ben, "messages": 27],
                ["name": "No key", "messages": 3],
            ],
            "me": ["most_active": false],
        ]
    }

    func testMember() throws {
        let h = try XCTUnwrap(BelfryHome.parse(member()))
        XCTAssertEqual(h.audience, .member)
        XCTAssertEqual(h.name, "Riverside Commons")
        XCTAssertEqual(h.domain, "demo.belfry.sh")
        XCTAssertEqual(h.logo, "https://demo.belfry.sh/logo.png")
        XCTAssertNil(h.cover, "http is never kept")
        XCTAssertNil(h.links.console, "the console is a steward's")
        XCTAssertEqual(h.stats.activeMonth, 46)
        XCTAssertEqual(h.stats.groups, 12)
        XCTAssertEqual(h.updates.count, 2, "an empty text is left out")
        XCTAssertEqual(h.updates[0].eventId, ev1)
        XCTAssertEqual(h.updates[0].author.pubkey, ana)
        XCTAssertEqual(h.updates[1].channelName, "garden")
        XCTAssertEqual(h.updates[1].author.name, BelfryHome.somebody, "an npub is never a name")
        XCTAssertNil(h.updates[1].author.picture)
        XCTAssertEqual(h.mostActive.map(\.person.name), ["Ana Silva", BelfryHome.somebody], "a key is never a name; no key, no row")
        XCTAssertEqual(h.mostActive[0].messages, 41)
        XCTAssertEqual(h.meMostActive, false)
    }

    func testSteward() throws {
        let h = try XCTUnwrap(BelfryHome.parse(member("steward")))
        XCTAssertTrue(h.isSteward)
        XCTAssertEqual(h.links.console, "https://belfry.demo.belfry.sh/")
    }

    /// A visitor's answer keeps no key, no id and none of the members' numbers, whatever was sent.
    func testVisitorKeepsNoKeys() throws {
        let h = try XCTUnwrap(BelfryHome.parse(member("visitor")))
        XCTAssertTrue(h.isVisitor)
        XCTAssertNil(h.stats.activeMonth)
        XCTAssertNil(h.stats.groups)
        XCTAssertNil(h.stats.channels)
        XCTAssertEqual(h.stats.members, 128)
        XCTAssertEqual(h.stats.eventsMonth, 6)
        XCTAssertTrue(h.mostActive.isEmpty)
        XCTAssertNil(h.meMostActive)
        XCTAssertNil(h.links.console)
        XCTAssertTrue(h.updates.allSatisfy { $0.eventId == nil && $0.author.pubkey == nil })
        // nothing that looks like a key anywhere in what is kept
        let kept = String(decoding: try JSONEncoder().encode(h), as: UTF8.self)
        XCTAssertFalse(kept.contains(ana))
        XCTAssertFalse(kept.contains(ev1))
    }

    func testMissingFields() throws {
        XCTAssertNil(BelfryHome.parse(nil))
        XCTAssertNil(BelfryHome.parse(["name": "X"]), "no audience")
        XCTAssertNil(BelfryHome.parse(["audience": "admin", "name": "X"]), "an unknown audience")
        XCTAssertNil(BelfryHome.parse(["audience": "visitor"]), "no name")
        XCTAssertNil(BelfryHome.parse(["audience": "visitor", "name": ana]), "a key as the name")
        let h = try XCTUnwrap(BelfryHome.parse(["audience": "visitor", "name": "  Riverside  ", "since": "March"]))
        XCTAssertEqual(h.name, "Riverside")
        XCTAssertEqual(h.description, "")
        XCTAssertNil(h.since)
        XCTAssertNil(h.stats.members)
        XCTAssertTrue(h.updates.isEmpty)
        // an author without a name
        let u = BelfryHome.update(["at": 10, "text": "Hi", "author": ["name": "  "]], keys: true)
        XCTAssertEqual(u?.author.name, BelfryHome.somebody)
        XCTAssertNil(BelfryHome.update(["text": "Hi"], keys: true), "no time")
    }

    func testTextIsCut() throws {
        let long = String(repeating: "x", count: 400)
        let u = try XCTUnwrap(BelfryHome.update(["at": 10, "text": long, "author": ["name": "A"]], keys: false))
        XCTAssertEqual(u.text.count, BelfryHome.maxText)
    }

    func testKeyLooks() {
        XCTAssertTrue(BelfryHome.looksLikeKey(ana))
        XCTAssertTrue(BelfryHome.looksLikeKey("npub1sg6plzptd64u62a878hep2kev88swjh3tw00gjsfl8f237lmu63q0uf63m"))
        XCTAssertFalse(BelfryHome.looksLikeKey("Ana Silva"))
        XCTAssertFalse(BelfryHome.looksLikeKey("cafe"))
    }

    func testWords() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        let now = 1_765_886_400 // 2025-12-16 12:00 UTC (a Tuesday)
        XCTAssertEqual(BelfryHomeWords.since("2025-03"), "since March 2025")
        XCTAssertNil(BelfryHomeWords.since("2025-13"))
        XCTAssertEqual(BelfryHomeWords.when(now - 7200, now: now, calendar: cal), "2 h")
        XCTAssertEqual(BelfryHomeWords.when(now - 600, now: now, calendar: cal), "10 min")
        XCTAssertEqual(BelfryHomeWords.when(now - 86400, now: now, calendar: cal), "yesterday")
        XCTAssertEqual(BelfryHomeWords.when(now - 86400 * 2, now: now, calendar: cal), "Sun")
        XCTAssertEqual(BelfryHomeWords.underName(domain: "demo.belfry.sh", members: 128), "demo.belfry.sh · 128 members")
        let people = ["Ana Silva", "Lina Moreau", "Ben Okafor", "Emma Lind", "Chloé Martin"].map { HomeActive(person: HomePerson(name: $0), messages: 1) }
        XCTAssertEqual(BelfryHomeWords.faces(people), "Ana, Lina, Ben and 2 more")
        XCTAssertEqual(BelfryHomeWords.faces(Array(people.prefix(2))), "Ana and Lina")
    }

    func testFollowBodyAndErrors() {
        let b = BelfryHomeWords.followBody(email: "  you@example.org ")
        XCTAssertEqual(b["email"] as? String, "you@example.org")
        XCTAssertEqual(b["frequency"] as? String, "weekly")
        XCTAssertEqual(BelfryHomeWords.followBody(email: "a@b.org", frequency: "daily")["frequency"] as? String, "weekly")
        XCTAssertEqual(BelfryHomeWords.followBody(email: "a@b.org", frequency: "asap")["frequency"] as? String, "asap")
        XCTAssertEqual(Set(b.keys), ["email", "frequency"], "no signature, nothing else")
        XCTAssertTrue(BelfryHomeWords.isEmail("you@example.org"))
        XCTAssertFalse(BelfryHomeWords.isEmail("you@example"))
        XCTAssertFalse(BelfryHomeWords.isEmail("you example.org"))
        XCTAssertEqual(BelfryHomeWords.followError(status: 422, code: "invalid_email").message, BelfryHomeWords.followErrors["invalid_email"])
        XCTAssertEqual(BelfryHomeWords.followError(status: 429, code: "rate_limited").code, "rate_limited")
        XCTAssertEqual(BelfryHomeWords.followError(status: 429, code: "").code, "rate_limited")
        XCTAssertEqual(BelfryHomeWords.followError(status: 503, code: "not_recorded").message, BelfryHomeWords.followErrors["not_recorded"])
        XCTAssertEqual(BelfryHomeWords.followError(status: 500, code: "boom").message, BelfryAPI.generic, "the server's words are never shown")
    }

    func testPrivacyBody() {
        let b = BelfryHomeWords.privacyBody(mostActive: false, clientId: "c1")
        XCTAssertEqual(b["most_active"] as? Bool, false)
        XCTAssertEqual(b["client_id"] as? String, "c1")
        XCTAssertNil(BelfryHomeWords.privacyBody(mostActive: true, clientId: nil)["client_id"])
    }

    func testStoreKeyPerAudience() {
        XCTAssertEqual(Set(HomeAudience.allCases.map(BelfryHome.storeKey)).count, 3)
    }
}
