@testable import BelfryCore
import XCTest

/// GET /me/cohost-invites (docs/checkin.md, 2026-12-15): what the list keeps of the answer.
final class CohostInvitesTests: XCTestCase {
    func row(_ id: String, d: String = "ab12cd", link: String = "repair-cafe", start: Any? = "2026-12-17T18:00:00Z", title: String = "Repair café",
             picture: String? = "https://chat.example.org/p.jpg") -> [String: Any] {
        var by: [String: Any] = ["name": "Lina Moreau", "slug": "lina"]
        if let picture { by["picture"] = picture }
        var o: [String: Any] = ["id": id, "d": d, "link": link, "title": title, "url": "https://chat.example.org/#/events/" + link, "by": by, "at": 1_765_900_000]
        if let start { o["start"] = start }
        return o
    }

    func testParsesTheServersShape() {
        let l = CohostInviteItem.list(["invites": [row("a1b2c3d4e5f60718")]])
        XCTAssertEqual(l.count, 1)
        let i = l[0]
        XCTAssertEqual(i.id, "a1b2c3d4e5f60718")
        XCTAssertEqual(i.d, "ab12cd")
        XCTAssertEqual(i.link, "repair-cafe")
        XCTAssertEqual(i.title, "Repair café")
        XCTAssertEqual(i.by, "Lina Moreau")
        XCTAssertEqual(i.picture, "https://chat.example.org/p.jpg")
        XCTAssertEqual(i.at, 1_765_900_000)
        XCTAssertEqual(i.start, 1_797_530_400)
    }

    func testStartForms() {
        XCTAssertEqual(CohostInviteItem.when("2026-12-17T18:00:00Z"), 1_797_530_400)
        XCTAssertEqual(CohostInviteItem.when("2026-12-17T19:00:00+01:00"), 1_797_530_400)
        XCTAssertEqual(CohostInviteItem.when("2026-12-17T18:00:00"), 1_797_530_400)
        XCTAssertEqual(CohostInviteItem.when("2026-12-17T18:00:00.250000Z"), 1_797_530_400)
        XCTAssertEqual(CohostInviteItem.when("2026-12-17"), 1_797_465_600)
        XCTAssertEqual(CohostInviteItem.when(1_797_530_400), 1_797_530_400)
        XCTAssertNil(CohostInviteItem.when("soon"))
        XCTAssertNil(CohostInviteItem.when(nil))
    }

    func testRefusesWhatItCannotCheck() {
        let l = CohostInviteItem.list(["invites": [
            row("x1", link: "a/b"), row("x2", d: "../x"), row("", link: "ok"), row("x4", link: String(repeating: "a", count: 81)),
            ["id": 7, "d": "ab", "link": "ok"],
        ]])
        XCTAssertTrue(l.isEmpty)
        // a picture that is not https is dropped, the row stays
        let p = CohostInviteItem.list(["invites": [row("y1", picture: "http://x/p.jpg"), row("y2", picture: "javascript:x")]])
        XCTAssertEqual(p.map(\.picture), [nil, nil])
        XCTAssertTrue(CohostInviteItem.list([:]).isEmpty)
    }

    func testSoonestFirstOnePerId() {
        let l = CohostInviteItem.list(["invites": [
            row("late", start: "2027-01-28T10:00:00Z"), row("none", start: nil), row("soon", start: "2026-12-17T18:00:00Z"), row("soon", start: "2026-12-01T00:00:00Z"),
        ]])
        XCTAssertEqual(l.map(\.id), ["soon", "late", "none"])
    }

    func testTitleAndNameAreCut() {
        var o = row("z1", title: String(repeating: "t", count: 300))
        o["by"] = ["name": "  "]
        let i = CohostInviteItem.parse(o)
        XCTAssertEqual(i?.title.count, 120)
        XCTAssertEqual(i?.by, "A host")
        XCTAssertNil(i?.picture)
    }
}
