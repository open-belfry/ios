import Foundation
import XCTest
@testable import BelfryCore

// E-mail threads in a channel (SPEC 19.33, vectors/mailthreads.json) and the channel's address.

final class MailInboxTests: XCTestCase {
    func testThreadsVector() throws {
        let v = try vector("mailthreads")
        let group = try XCTUnwrap(v.str("group"))
        let d = Derive(events: try events(v["events"]), context: WorldContext(me: v.str("me") ?? "", groupsKey: v.str("groups_key")))
        let got = d.mailThreads(group).list
        let want = v.list("threads")
        XCTAssertEqual(got.map(\.id), want.map { $0.str("id") ?? "" })
        for (g, w) in zip(got, want) {
            XCTAssertEqual(g.ids, w.strs("ids"))
            XCTAssertEqual(g.address, w.str("address"))
            XCTAssertEqual(g.name, w.str("name"))
            XCTAssertEqual(g.subject, w.str("subject"))
            XCTAssertEqual(g.state.status.rawValue, w.str("status"))
            XCTAssertEqual(g.state.answered, w.int("answered"))
            XCTAssertEqual(g.state.assignee, w.str("assignee"))
            XCTAssertEqual(g.replies, w.int("replies"))
            XCTAssertEqual(g.who, w.strs("who"))
            XCTAssertEqual(g.last, w.int("last"))
            XCTAssertEqual(g.refs, w.strs("refs"))
            XCTAssertEqual(g.lastIn?.m.id, w.str("lastIn"))
        }
        XCTAssertEqual(d.feed(group).map(\.id), v.strs("feed"))
        // without the groups key nothing is an e-mail from outside
        let none = Derive(events: try events(v["events"]), context: WorldContext(me: v.str("me") ?? ""))
        XCTAssertTrue(none.mailThreads(group).list.isEmpty)
    }

    /// CH-96: a thread nothing proves (no e-mail in it passed, the channel never answered) is out
    /// of the channel's feed and counts, and in "Unverified senders"; off by default (the vectors).
    func testUnverifiedOutOfTheChannel() throws {
        let v = try vector("mailthreads")
        let group = try XCTUnwrap(v.str("group"))
        var ctx = WorldContext(me: v.str("me") ?? "", groupsKey: v.str("groups_key"))
        let off = Derive(events: try events(v["events"]), context: ctx)
        XCTAssertEqual(off.shownMailThreads(group).map(\.id), off.mailThreads(group).list.map(\.id))
        XCTAssertTrue(off.unverifiedMail(group).isEmpty)
        ctx.hideUnverifiedMail = true
        let d = Derive(events: try events(v["events"]), context: ctx)
        let all = d.mailThreads(group).list
        for t in all {
            let proven = t.mails.contains { $0.dir == .outgoing || $0.verified }
            XCTAssertEqual(t.unverified, !proven, t.subject)
        }
        let hidden = Set(d.unverifiedMail(group).map(\.id))
        XCTAssertEqual(hidden, Set(all.filter(\.unverified).map(\.id)))
        XCTAssertEqual(d.shownMailThreads(group).map(\.id), all.filter { !$0.unverified }.map(\.id))
        let feed = Set(d.feed(group).map(\.id))
        for t in all {
            XCTAssertEqual(feed.contains("mail:" + t.id), !t.unverified, t.subject)
            // never as plain messages either
            for id in t.ids { XCTAssertFalse(feed.contains(id)) }
        }
        // an opened one still resolves (its own screen)
        for id in hidden { XCTAssertNotNil(d.mailThread(group, of: id)) }
    }

    /// CH-96: the senders cases (accepted by a steward, an admin or the groups key; others ignored;
    /// taken back; ties; a new thread from the same address).
    func testUnverifiedSendersVector() throws {
        let v = try vector("mailthreads")
        let group = try XCTUnwrap(v.str("group"))
        let sec = try XCTUnwrap(v["senders"] as? [String: Any])
        let base = try events(v["events"]) + (try events(sec["base"]))
        let steward = try XCTUnwrap(sec["steward"] as? String)
        let cases = try XCTUnwrap(sec["cases"] as? [[String: Any]])
        XCTAssertGreaterThan(cases.count, 5)
        for c in cases {
            let name = c["name"] as? String ?? "?"
            let admins = Set(c["admins"] as? [String] ?? [])
            var ctx = WorldContext(me: v.str("me") ?? "", communityAdmins: admins, groupsKey: v.str("groups_key"))
            ctx.hideUnverifiedMail = true
            let evs = base + (try events(c["events"]))
            let d = Derive(events: evs, context: ctx)
            XCTAssertEqual(d.mailThreads(group).list.filter(\.unverified).map(\.id), c["unverified"] as? [String] ?? [], name)
            // a plain member never sees them; the steward does
            XCTAssertTrue(d.unverifiedMail(group).isEmpty, name)
            var sctx = ctx
            sctx.me = steward
            let ds = Derive(events: evs, context: sctx)
            XCTAssertEqual(Set(ds.unverifiedMail(group).map(\.id)), Set(c["unverified"] as? [String] ?? []), name)
            // out of the feed, the unread count and search
            let feed = Set(d.feed(group).map(\.id))
            for t in d.mailThreads(group).list { XCTAssertEqual(feed.contains("mail:" + t.id), !t.unverified, name + " " + t.subject) }
            XCTAssertTrue(d.search("Click", channel: group).isEmpty == (c["unverified"] as? [String] ?? []).contains(where: { $0.hasSuffix("d001") }), name)
        }
    }

    func testMailLocal() {
        let admin = String(repeating: "a", count: 64), other = String(repeating: "c", count: 64), relay = String(repeating: "d", count: 64)
        var n = 0
        func ev(_ pk: String, _ kind: Int, _ tags: [Tag]) -> NostrEvent {
            n += 1
            return NostrEvent(id: String(format: "%064x", 60000 + n), pubkey: pk, createdAt: n, kind: kind, tags: tags, content: "")
        }
        let evs = [
            ev(relay, 39000, [["d", "hello-79f0"], ["name", "Hello"]]), ev(admin, 9007, [["h", "hello-79f0"]]),
            ev(relay, 39000, [["d", "bugs-c3e5"], ["name", "Bugs"]]), ev(other, 9007, [["h", "bugs-c3e5"]]),
            ev(relay, 39000, [["d", "team-aaaa"], ["name", "Team"]]), ev(admin, 9007, [["h", "team-aaaa"]]),
            ev(relay, 39000, [["d", "team-bbbb"], ["name", "Team"]]), ev(admin, 9007, [["h", "team-bbbb"]]),
            ev(relay, 39000, [["d", "general"], ["name", "general"]]),
        ]
        var ctx = WorldContext(me: admin, domain: "x.org", communityAdmins: [admin])
        ctx.placeNames = true
        let d = Derive(events: evs, context: ctx)
        XCTAssertEqual(d.mailLocal("hello-79f0"), "hello")
        XCTAssertEqual(d.channelAddress("hello-79f0"), "hello@x.org")
        XCTAssertEqual(d.mailLocal("bugs-c3e5"), "bugs-c3e5") // not made by an admin
        XCTAssertEqual(d.mailLocal("team-aaaa"), "team-aaaa") // two answer to "team"
        XCTAssertEqual(d.mailLocal("general"), "general")
        XCTAssertEqual(Derive.slugify("Café Été!"), "cafe-ete")
    }

    func testApplyStatus() {
        let s = ApplyStatus.parse(["application": ["id": 3, "state": "new", "vouches": 1, "needed": 2, "vouched_by": [["pubkey": "x", "name": "Dev"]]],
                                   "until": 1700000000, "accept": "vouches"])
        XCTAssertEqual(s.line, "1 of 2 vouches")
        XCTAssertEqual(s.application?.vouchedBy.first?.name, "Dev")
        XCTAssertEqual(s.until, 1700000000)
        XCTAssertEqual(ApplyStatus.parse(["application": ["state": "declined"]]).line, "Not this time")
        XCTAssertNil(ApplyStatus.parse(["application": NSNull()]).application)
        let list = PublicAgreement.parseList(["agreements": [["id": String(repeating: "1", count: 64), "title": "Be kind", "about": "", "order": NSNull(), "added": 5, "text_at": 7],
                                                             ["id": "bad", "title": "x"]]])
        XCTAssertEqual(list.count, 1)
        XCTAssertNil(list[0].order)
        XCTAssertEqual(list[0].agreement.textAt, 7)
    }
}
