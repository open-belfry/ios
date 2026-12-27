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
        XCTAssertEqual(Links.shown("https://"), "https://")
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

    /// SPEC 19.117: which lines are a reason to ask whether I am a member now.
    func testLinesThatSayMember() {
        let me = String(repeating: "a", count: 64)
        func ev(_ k: Int, _ tags: [Tag]) -> NostrEvent { NostrEvent(pubkey: "", createdAt: 1, kind: k, tags: tags, content: "") }
        XCTAssertTrue(Derive.saysMember(ev(1985, [["h", "garden"], ["L", "belfry/guest"], ["l", "member", "belfry/guest"], ["p", me]]), me))
        XCTAssertTrue(Derive.saysMember(ev(9000, [["h", "general"], ["p", me, "member"], ["name", "Sam"], ["joined", "belfry"]]), me))
        // my guest pass, its saving, my request's answer, somebody else
        XCTAssertFalse(Derive.saysMember(ev(9000, [["h", "general"], ["p", me, "member"], ["guest", "2099-12-31"], ["invited-by", "x"]]), me))
        XCTAssertFalse(Derive.saysMember(ev(1985, [["h", "general"], ["L", "belfry/guest"], ["l", "saved", "belfry/guest"], ["p", me]]), me))
        XCTAssertFalse(Derive.saysMember(ev(1985, [["h", "joining"], ["L", "belfry/request"], ["l", "accepted", "belfry/request"], ["p", me]]), me))
        XCTAssertFalse(Derive.saysMember(ev(9000, [["h", "general"], ["p", "b", "member"], ["joined", "belfry"]]), me))
    }

    /// ENC-114: whatever is changed, a private group's 9002 says private and closed, never public;
    /// also from a form opened while the group was open. Public → private stays possible.
    func testAPrivateGroupStaysPrivate() {
        var g = Group(id: "pod-a-1234", name: "Crew", about: "", createdAt: 0, lastActivity: 0)
        g.isPrivate = true
        for extra in [[["private"]], [], [["public"]]] as [[Tag]] {
            g.metaExtra = extra
            for d in [Actions.groupMeta(g, name: "New"), Actions.groupMeta(g, picture: "https://belfry.example.org/p.jpg"), Actions.archive(g, true),
                      Actions.groupMeta(g, name: "New", closed: false, isPrivate: false), Actions.groupMeta(g, isPrivate: true)] {
                XCTAssertEqual(d.tags.filter { $0 == ["private"] }.count, 1, "\(extra) \(d.tags)")
                XCTAssertFalse(d.tags.contains(["public"]) || d.tags.contains(["open"]), "\(extra) \(d.tags)")
                XCTAssertTrue(d.tags.contains(["closed"]))
            }
        }
        g.isPrivate = false
        g.metaExtra = [["public"]]
        let turned = Actions.groupMeta(g, closed: true, isPrivate: true).tags
        XCTAssertTrue(turned.contains(["private"]) && !turned.contains(["public"]))
        XCTAssertTrue(Actions.groupMeta(g, name: "New").tags.contains(["public"]))
        var item = OutboxItem(target: .groups, kind: 9002, content: "", tags: [["h", g.id], ["name", "New"]], createdAt: 1)
        item.error = "restricted: a private group stays private"
        XCTAssertEqual(SettingsQueue.message(item), "The new name and description weren't saved: a private group stays private.")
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

    /// A steward of the belfry decides any proposal, whatever its parent (the lead, 21 Dec; web
    /// chat b0a9601): their status label counts for every reader, and they are offered the decision.
    func testBelfryStewardDecidesAnyProposal() {
        let author = String(repeating: "a", count: 64), steward = String(repeating: "c", count: 64), other = String(repeating: "d", count: 64)
        func e(_ pk: String, _ kind: Int, _ at: Int, _ tags: [Tag]) -> NostrEvent {
            NostrEvent(id: Crypto.sha256("\(pk)\(kind)\(at)\(tags)").hex, pubkey: pk, createdAt: at, kind: kind, tags: tags, content: "")
        }
        let prop = "prop-sundays-1a2b"
        let evs = [e(author, 30023, 100, [["d", "sundays"], ["h", prop], ["t", "proposal"], ["title", "Open on Sundays"], ["status", "voting"]]),
                   e(other, 1985, 110, [["h", prop], ["L", Derive.proposalNS], ["l", "rejected", Derive.proposalNS]]),
                   e(steward, 1985, 120, [["h", prop], ["L", Derive.proposalNS], ["l", "passed", Derive.proposalNS]])]
        let reader = Derive(events: evs, me: other, communityAdmins: [steward])
        XCTAssertEqual(reader.proposals.first?.status, .passed, "the steward's label counts, a stranger's does not")
        XCTAssertFalse(reader.canDecide(reader.proposals[0]))
        let asSteward = Derive(events: evs, me: steward, communityAdmins: [steward])
        XCTAssertTrue(asSteward.canDecide(asSteward.proposals[0]))
        // before the admin list is known the label does not count yet
        XCTAssertEqual(Derive(events: evs, me: other).proposals.first?.status, .voting)
    }
}
