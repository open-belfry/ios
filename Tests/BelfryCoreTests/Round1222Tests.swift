import XCTest
@testable import BelfryCore

/// Xavier's round of 2026-12-21 night (UI-98, CH-123, EV-93, EV-97; SPEC 19.86).
final class Round1222Tests: XCTestCase {
    /// UI-98: a bare address reads as its site first, on one line; the full address is what opens.
    func testShownAddress() {
        XCTAssertEqual(Links.shown("https://www.example.org/"), "example.org")
        XCTAssertEqual(Links.shown("http://example.org/a/b?c=1"), "example.org/a/b?c=1")
        XCTAssertEqual(Links.shown("https://example.org/a/"), "example.org/a/")
        XCTAssertEqual(Links.shown("mailto:ana@example.org"), "mailto:ana@example.org")
        let long = Links.shown("https://opensourcevillage.org/programme/2027/day-two/building-resilient-communities")
        XCTAssertEqual(long.count, 34)
        XCTAssertTrue(long.hasPrefix("opensourcevillage.org/"))
        XCTAssertTrue(long.hasSuffix("…"))
        XCTAssertEqual(Links.shown("https://www."), "https://www.")
    }

    /// CH-123: lower case, no #, spaces as -, 30 characters, ten at most, each once.
    func testGroupTags() {
        XCTAssertEqual(GroupTags.typed("#Garden, tool library ,garden,, Seeds"), ["garden", "tool-library", "seeds"])
        XCTAssertEqual(GroupTags.word(String(repeating: "a", count: 40)).count, 30)
        XCTAssertEqual(GroupTags.typed((1...14).map { "t\($0)" }.joined(separator: ",")).count, 10)
        XCTAssertEqual(GroupTags.field(["garden", "seeds"]), "garden, seeds")
        // chips: Applications first when there is one, then the most used
        XCTAssertEqual(GroupTags.chips([["garden"], ["seeds", "garden"], ["applications", "osv"], []]), ["applications", "garden", "osv", "seeds"])
        XCTAssertEqual(GroupTags.chips([[], []]), [])
        XCTAssertEqual(GroupTags.title("applications"), "Applications")
        XCTAssertEqual(GroupTags.title("garden"), "#garden")
    }

    /// CH-123: a 9002 keeps the group's t tags unless they are the change; with them, it replaces them.
    func testMetaKeepsTags() {
        var g = Group(id: "pod-a-1234", name: "Crew", about: "", createdAt: 0, lastActivity: 0)
        g.metaExtra = [["t", "garden"], ["t", "Seeds"], ["x", "kept"]]
        XCTAssertEqual(g.tags, ["garden", "seeds"])
        let rename = Actions.groupMeta(g, name: "Garden crew").tags
        XCTAssertTrue(rename.contains(["t", "garden"]))
        XCTAssertTrue(rename.contains(["t", "Seeds"]))
        XCTAssertTrue(rename.contains(["x", "kept"]))
        let retag = Actions.groupMeta(g, tags: ["Tool Library", "#garden"]).tags
        XCTAssertEqual(retag.filter { $0.first == "t" }, [["t", "tool-library"], ["t", "garden"]])
        XCTAssertTrue(retag.contains(["x", "kept"]))
        XCTAssertEqual(Actions.groupMeta(g, tags: []).tags.filter { $0.first == "t" }, [])
    }

    /// EV-93: any https link.
    func testVideoLink() {
        XCTAssertTrue(VideoLink.ok("https://zoom.us/j/123?pwd=abc"))
        XCTAssertTrue(VideoLink.ok(" https://meet.google.com/abc-defg-hij "))
        XCTAssertFalse(VideoLink.ok("http://zoom.us/j/123"))
        XCTAssertFalse(VideoLink.ok("zoom.us/j/123"))
        XCTAssertFalse(VideoLink.ok("https://zoom"))
        XCTAssertFalse(VideoLink.ok("https://zoom.us/a b"))
    }
}
