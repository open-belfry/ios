import XCTest
@testable import BelfryCore

/// The answer of `GET /event-details` (the server's docs/event-details.md; EV-122).
final class EventDetailsTests: XCTestCase {
    let api = "https://belfry.demo.example/api/v1"
    let brussels = TimeZone(identifier: "Europe/Brussels")!
    func read(_ o: [String: Any]) -> EventDetails? { EventDetails.parse(o, asked: "https://example.org/e", api: api, here: brussels) }

    func testAddresses() {
        XCTAssertEqual(EventDetails.address(" example.org/e "), "https://example.org/e")
        XCTAssertEqual(EventDetails.address("http://example.org/e?a=1&b=2"), "https://example.org/e?a=1&b=2")
        XCTAssertEqual(EventDetails.address("HTTPS://example.org"), "HTTPS://example.org")
        for no in ["", "soup on the square", "localhost", "https://", "https://a:b@example.org", "https://example.org:8443/x"] { XCTAssertNil(EventDetails.address(no), no) }
    }

    func testTheContractsExample() throws {
        let img = "https://belfry.demo.example/api/v1/link-preview/image/" + String(repeating: "a", count: 64)
        let d = try XCTUnwrap(read(["url": "https://www.example.org/event", "title": "Open Source Village 2027", "starts_at": "2027-01-25T10:00:00+01:00",
                                    "ends_at": "2027-02-05T18:00:00+01:00", "all_day": false, "timezone": "Europe/Brussels",
                                    "place": ["name": "Commons Hub", "address": "Rue de la Loi 1, 1000 Brussels, BE"], "online": false, "image": img,
                                    "description": "Two weeks.\nBring a laptop.", "organizer": "Commons Hub", "source": "jsonld"]))
        XCTAssertEqual(d.start, 1_800_867_600)
        XCTAssertEqual(d.end, 1_801_846_800)
        XCTAssertEqual(d.place, "Commons Hub, Rue de la Loi 1, 1000 Brussels, BE")
        XCTAssertEqual(d.picture, img)
        XCTAssertEqual(d.site, "example.org")
        let f = d.form(sees: .members, here: "UTC")
        XCTAssertEqual(f.tz, "Europe/Brussels")
        XCTAssertEqual(f.website, "https://www.example.org/event")
        XCTAssertEqual(f.online, "", "the call's address never comes from a site")
        XCTAssertEqual(f.description, "Two weeks.\nBring a laptop.")
    }

    func testTimesWithoutAnOffsetAreTheZonesOwn() {
        XCTAssertEqual(read(["title": "T", "starts_at": "2027-01-25T10:00:00"])?.start, 1_800_867_600)
        XCTAssertEqual(read(["title": "T", "starts_at": "2027-01-25T10:00:00", "timezone": "UTC"])?.start, 1_800_871_200)
        XCTAssertEqual(read(["title": "T", "starts_at": "2027-01-25T09:00:00Z"])?.start, 1_800_867_600)
        XCTAssertEqual(read(["title": "T", "starts_at": "2027-01-25T10:00:00", "timezone": "Mars/Base"])?.start, 1_800_867_600)
    }

    func testAllDayAndNoDate() {
        let d = read(["title": "T", "all_day": true, "starts_at": "2027-01-25", "ends_at": "2027-01-27"])
        XCTAssertEqual(d?.startDate, "2027-01-25"); XCTAssertEqual(d?.endDate, "2027-01-27"); XCTAssertEqual(d?.dated, true)
        XCTAssertNil(read(["title": "T", "all_day": true, "starts_at": "2027-01-25", "ends_at": "2027-01-25"])?.endDate)
        XCTAssertEqual(read(["title": "T"])?.dated, false)
        XCTAssertNil(read(["title": "T", "starts_at": "2027-01-25T10:00:00Z", "ends_at": "2027-01-25T09:00:00Z"])?.end, "an end before the start")
    }

    func testWhatIsAskedAgain() {
        for c in ["none", "invalid", "not_member"] { XCTAssertTrue(EventDetails.settled(c), c) }
        for c in ["network", "timeout", "busy", "too_many", "http", "signer"] { XCTAssertFalse(EventDetails.settled(c), c) }
        XCTAssertEqual(EventDetails.site("https://www.Example.org/a?b=c"), "example.org")
    }

    func testWhatIsNotTaken() {
        XCTAssertEqual(read(["title": "T", "online": true])?.online, true)
        XCTAssertEqual(read(["title": "T", "online": true])?.form(sees: .members, here: "UTC").online, "")
        XCTAssertNil(read(["title": "  "]))
        XCTAssertNil(read(["title": "T", "image": "https://example.org/cover.jpg"])?.picture, "a picture only from the belfry")
        XCTAssertEqual(read(["title": "T", "url": "http://example.org/other"])?.url, "https://example.org/e")
        XCTAssertEqual(read(["title": "A\nB"])?.title, "A B")
        XCTAssertEqual(read(["title": "T", "place": ["name": "Hall", "address": "Hall, Main street"]])?.place, "Hall, Main street")
        XCTAssertEqual(read(["title": "T", "place": ["name": "Hall"]])?.place, "Hall")
    }
}
