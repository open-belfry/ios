import Foundation
import XCTest
@testable import BelfryCore

// The channel list (web order.ts, webPage / isPublicChannel), @Mentions and branding.

private let ME = String(repeating: "a", count: 64)
private let ADMIN = String(repeating: "b", count: 64)
private let OTHER = String(repeating: "c", count: 64)
private let RELAY = String(repeating: "d", count: 64)
private var n = 0

private func ev(_ pubkey: String, _ kind: Int, _ at: Int, _ tags: [Tag], _ content: String = "") -> NostrEvent {
    n += 1
    return NostrEvent(id: String(format: "%064x", 9000 + n), pubkey: pubkey, createdAt: at, kind: kind, tags: tags, content: content)
}

private func meta(_ id: String, _ name: String) -> NostrEvent { ev(RELAY, 39000, 100, [["d", id], ["name", name]]) }

final class ChannelListTests: XCTestCase {
    func testPublicMembersAndAdminOrder() {
        let events = [
            meta("general", "general"), meta("events", "events"), meta("garden", "garden"), meta("bugs", "bugs"),
            // events: public page set up by the relay's key; garden: page on but members only
            ev(RELAY, 30078, 110, [["d", "belfry:web:events"], ["h", "events"]], #"{"on":true,"slug":"events","visibility":"public","posts":"event"}"#),
            ev(RELAY, 30078, 110, [["d", "belfry:web:garden"], ["h", "garden"]], #"{"on":true,"visibility":"members"}"#),
            // someone who isn't an admin can't make bugs public
            ev(OTHER, 30078, 120, [["d", "belfry:web:bugs"], ["h", "bugs"]], #"{"on":true,"visibility":"public"}"#),
            // the admins' order; a non-admin's later order doesn't count
            ev(ADMIN, 30078, 130, [["d", "belfry:channel-order"]], #"{"order":["garden","bugs","general"]}"#),
            ev(OTHER, 30078, 140, [["d", "belfry:channel-order"]], #"{"order":["general","garden"]}"#),
        ]
        let d = Derive(events: events, me: ME, communityAdmins: [ADMIN])
        let s = d.channelSections()
        XCTAssertEqual(s.pub.map(\.id), ["events"])
        XCTAssertEqual(s.members.map(\.id), ["garden", "bugs", "general"])
        XCTAssertEqual(d.webPage(d.group("events"))?.posts, "event")
        XCTAssertNil(d.webPage(d.group("bugs")))
        XCTAssertEqual(d.visibilityLine(d.group("general")), "Members only")
        XCTAssertTrue(d.visibilityLine(d.group("events")).hasPrefix("Public · "))
    }

    /// CH-124: no group in the menu's list; a channel lists the groups created from it or shared in it.
    func testGroupsAreInNoMenuListAndInTheirChannels() {
        let d = Derive(events: [
            meta("general", "general"), meta("garden", "garden"),
            meta("pod-known-1a2b", "Garden crew"), ev(RELAY, 39002, 100, [["d", "pod-known-1a2b"], ["p", ME]]),
            ev(OTHER, 9, 200, [["h", "garden"], ["pod", "pod-known-1a2b"]], "⬡ New pod: Garden crew"),
            // shared later in the Townsquare
            ev(OTHER, 9, 300, [["h", "general"], ["pod", "pod-known-1a2b"]], "Join the garden crew"),
            // nothing says where this one belongs
            meta("pod-lost-3c4d", "Kitchen"), ev(RELAY, 39002, 100, [["d", "pod-lost-3c4d"], ["p", ME]]),
            // a proposal stays where it was
            meta("prop-roof-5e6f", "Roof"), ev(RELAY, 39002, 100, [["d", "prop-roof-5e6f"], ["p", ME]]),
            ev(OTHER, 9, 200, [["h", "garden"], ["proposal", "prop-roof-5e6f"]], "Proposal: Roof"),
        ], me: ME)
        XCTAssertNil(d.group("pod-lost-3c4d")?.knownParent)
        XCTAssertEqual(d.group("pod-known-1a2b")?.knownParent, "garden")
        let s = d.channelSections()
        XCTAssertEqual(s.nested["garden"]?.map(\.id), ["prop-roof-5e6f"])
        XCTAssertNil(s.nested["general"])
        XCTAssertTrue(s.orphans.isEmpty)
        // in its channels: where it was created and where it was shared; the lost one in none
        XCTAssertEqual(d.pods("garden").map(\.id), ["pod-known-1a2b"])
        XCTAssertEqual(d.pods("general").map(\.id), ["pod-known-1a2b"])
        // every group I am in is in the list the Groups screen reads
        XCTAssertEqual(Set(d.groups().filter(\.isPod).map(\.id)), ["pod-known-1a2b", "pod-lost-3c4d"])
    }

    func testInOrderIsStable() {
        let d = Derive(events: [meta("x", "x"), meta("y", "y"), meta("z", "z")], me: ME)
        let list = ["x", "y", "z"].compactMap { d.group($0) }
        XCTAssertEqual(d.inOrder(list, order: ["z"]).map(\.id), ["z", "x", "y"])
        XCTAssertEqual(d.inOrder(list, order: []).map(\.id), ["x", "y", "z"])
    }

    func testMentionsOfMe() {
        let npub = Bech32.npub(ME)!
        let events = [
            meta("general", "general"),
            ev(OTHER, 9, 200, [["h", "general"], ["p", ME]], "hi"),
            ev(OTHER, 1111, 300, [["h", "general"], ["E", "x"]], "see nostr:\(npub)"),
            ev(ME, 9, 400, [["h", "general"], ["p", ME]], "me myself"),
            ev(OTHER, 9, 500, [["h", "general"]], "nothing"),
        ]
        let d = Derive(events: events, me: ME)
        XCTAssertEqual(d.mentionsOfMe().map(\.createdAt), [300, 200])
    }

    func testBrandingIsCleaned() {
        let doc: [String: Any] = ["name": "X", "branding": ["primary": "#1E40AF", "secondary": "red", "logo": "http://x/y.png", "cover": "https://x.org/c.jpg"]]
        let c = BelfryConfig.from(domain: "x.org", document: doc)
        XCTAssertEqual(c.branding?.primary, "#1e40af")
        XCTAssertEqual(c.branding?.secondary, "")
        XCTAssertEqual(c.branding?.logo, "")
        XCTAssertEqual(c.branding?.cover, "https://x.org/c.jpg")
        XCTAssertNil(BelfryConfig.from(domain: "x.org", document: ["branding": ["primary": "nope"]]).branding)
        XCTAssertTrue(Branding.darkText(on: "#fde047"))
        XCTAssertFalse(Branding.darkText(on: "#1e40af"))
    }
}

/// The shared inbox switch per channel (docs/mail.md @73a414f): d = belfry:inbox:<group> + h.
final class InboxSwitchTests: XCTestCase {
    private func admins(_ id: String) -> NostrEvent { ev(RELAY, 39001, 100, [["d", id], ["p", ADMIN, "admin"]]) }
    private func sw(_ who: String, _ at: Int, d: String, h: String, on: Bool) -> NostrEvent {
        ev(who, 30078, at, [["d", d], ["h", h]], on ? #"{"on":true}"# : #"{"on":false}"#)
    }

    func testInboxSettingPerChannel() {
        let base = [meta("general", "general"), meta("hello", "hello"), admins("general"), admins("hello")]
        // one admin, two channels: each keeps its own switch; turning one off leaves the other on
        var d = Derive(events: base + [sw(ADMIN, 200, d: Derive.inboxD("hello"), h: "hello", on: true),
                                       sw(ADMIN, 210, d: Derive.inboxD("general"), h: "general", on: true),
                                       sw(ADMIN, 220, d: Derive.inboxD("general"), h: "general", on: false)], me: ME)
        XCTAssertTrue(d.isInbox(d.group("hello")))
        XCTAssertFalse(d.isInbox(d.group("general")))
        // the old d is read by its h; old against new, the latest wins
        d = Derive(events: base + [sw(ADMIN, 200, d: Derive.inboxD, h: "hello", on: true)], me: ME)
        XCTAssertTrue(d.isInbox(d.group("hello")))
        XCTAssertFalse(d.isInbox(d.group("general")))
        d = Derive(events: base + [sw(ADMIN, 200, d: Derive.inboxD, h: "hello", on: true), sw(ADMIN, 210, d: Derive.inboxD("hello"), h: "hello", on: false)], me: ME)
        XCTAssertFalse(d.isInbox(d.group("hello")))
        // a d naming another channel than its h counts for neither
        d = Derive(events: base + [sw(ADMIN, 200, d: Derive.inboxD("general"), h: "hello", on: true)], me: ME)
        XCTAssertFalse(d.isInbox(d.group("hello")))
        XCTAssertFalse(d.isInbox(d.group("general")))
        // a non-admin's never counts
        d = Derive(events: base + [sw(OTHER, 200, d: Derive.inboxD("hello"), h: "hello", on: true)], me: ME)
        XCTAssertFalse(d.isInbox(d.group("hello")))
        // what the app writes
        XCTAssertEqual(Actions.setInbox("general", on: true).tags, [["d", "belfry:inbox:general"], ["h", "general"]])
    }

    /// OSV, 2026-11-22: the log keeps every copy of a 30078. An old-d copy for #hello (on), replaced
    /// by the same admin's old-d copy for #sponsors, counts no more: #hello reads off (it opened ON,
    /// so Save saw no change and published nothing).
    func testAReplacedOldSwitchCountsNoMore() {
        let base = [meta("hello", "hello"), meta("sponsors", "sponsors"), admins("hello"), admins("sponsors")]
        var d = Derive(events: base + [sw(ADMIN, 200, d: Derive.inboxD, h: "hello", on: true),
                                       sw(ADMIN, 300, d: Derive.inboxD, h: "sponsors", on: true)], me: ME)
        XCTAssertFalse(d.isInbox(d.group("hello")))
        XCTAssertTrue(d.isInbox(d.group("sponsors")))
        // only the sponsors copy on the relay: viewing #hello → off
        d = Derive(events: base + [sw(ADMIN, 300, d: Derive.inboxD, h: "sponsors", on: true)], me: ME)
        XCTAssertFalse(d.isInbox(d.group("hello")))
        // the new d for #hello still decides, newer than the old copy
        d = Derive(events: base + [sw(ADMIN, 300, d: Derive.inboxD, h: "sponsors", on: true),
                                   sw(ADMIN, 310, d: Derive.inboxD("hello"), h: "hello", on: true)], me: ME)
        XCTAssertTrue(d.isInbox(d.group("hello")))
        // a replaced new-d copy: the newest of that d wins, even when an older copy said on
        d = Derive(events: base + [sw(ADMIN, 200, d: Derive.inboxD("hello"), h: "hello", on: true),
                                   sw(ADMIN, 250, d: Derive.inboxD("hello"), h: "hello", on: false)], me: ME)
        XCTAssertFalse(d.isInbox(d.group("hello")))
    }

    /// The forward row reads the server's answer as it is (mailforward.py `public`): on and confirmed.
    func testForwardStateFromTheServersAnswer() {
        let on: [String: Any] = ["forward": ["address": "team@example.org", "state": "on", "set_by": "ab", "since": 1763337600, "same_domain_skipped": false]]
        XCTAssertEqual(MailForward.parse(on), MailForward(address: "team@example.org", on: true, sameDomainSkipped: false))
        XCTAssertEqual(MailForward.line(MailForward.parse(on)), "team@example.org")
        let pending: [String: Any] = ["forward": ["address": "team@gmail.com", "state": "pending", "same_domain_skipped": true]]
        XCTAssertEqual(MailForward.parse(pending)?.on, false)
        XCTAssertNil(MailForward.parse(["forward": NSNull()]))
    }

    /// Save publishes the switch whenever it was touched or differs from what the channel reads, so
    /// a stale reading can never swallow a Save; a refused one shows the channel's error mark.
    func testSaveSendsTheSwitchAndAFailureShows() {
        XCTAssertTrue(Actions.inboxToSend(chosen: true, reads: true, touched: true))
        XCTAssertTrue(Actions.inboxToSend(chosen: true, reads: false, touched: false))
        XCTAssertFalse(Actions.inboxToSend(chosen: false, reads: false, touched: false))
        let d = Actions.setInbox("hello", on: true)
        var item = OutboxItem(target: d.target, kind: d.kind, content: d.content, tags: d.tags, createdAt: 1)
        XCTAssertEqual(SettingsQueue.part(item), .inbox)
        XCTAssertEqual(d.target, .groups)
        item.status = .failed
        item.error = "restricted: not an admin"
        XCTAssertEqual(SettingsQueue.failed([item], channel: "hello").count, 1)
        XCTAssertEqual(SettingsQueue.message(item), "The e-mail setting wasn't saved: you're not allowed to change this channel.")
    }
}

/// The log keeps every copy it was given; readers see only the newest copy per author + kind (+ d)
/// of a replaceable / addressable event (NIP-01, the server's rule; Xavier, 2026-11-22: settings
/// for different channels never conflict or override each other).
final class ReplaceableTests: XCTestCase {
    func testOnlyTheNewestCopyPerAuthorKindAndD() {
        let p1 = ev(ME, 0, 100, [], #"{"name":"Old"}"#), p2 = ev(ME, 0, 200, [], #"{"name":"New"}"#)
        let w1 = ev(ADMIN, 30078, 100, [["d", "belfry:web:hello"], ["h", "hello"]], #"{"visibility":"public"}"#)
        let w2 = ev(ADMIN, 30078, 200, [["d", "belfry:web:hello"], ["h", "hello"]], #"{"visibility":"members"}"#)
        let wOther = ev(OTHER, 30078, 50, [["d", "belfry:web:hello"], ["h", "hello"]])
        let s1 = ev(ME, 30078, 100, [["d", "seen:hello"], ["h", "hello"]]), s2 = ev(ME, 30078, 300, [["d", "seen:hello"], ["h", "hello"]])
        let sG = ev(ME, 30078, 150, [["d", "seen:general"], ["h", "general"]])
        let m1 = ev(RELAY, 39000, 100, [["d", "hello"], ["name", "hello"]]), m2 = ev(RELAY, 39000, 200, [["d", "hello"], ["name", "Hello!"]])
        let msg1 = ev(ME, 9, 100, [["h", "hello"]], "a"), msg2 = ev(ME, 9, 100, [["h", "hello"]], "b")
        let kept = Set(Derive.current([p1, p2, w1, w2, wOther, s1, s2, sG, m1, m2, msg1, msg2]).map(\.id))
        XCTAssertEqual(kept, Set([p2, w2, wOther, s2, sG, m2, msg1, msg2].map(\.id)))
        // the snapshot reads the newest: the channel's name, my profile
        let d = Derive(events: [m1, m2, p1, p2], me: ME)
        XCTAssertEqual(d.group("hello")?.name, "Hello!")
        XCTAssertEqual(d.events.count, 2)
    }

    func testTiesGoToTheLowerIdAndVersionsStay() {
        let a = NostrEvent(id: String(repeating: "1", count: 64), pubkey: ME, createdAt: 100, kind: 30078, tags: [["d", "x"]], content: "a")
        let b = NostrEvent(id: String(repeating: "2", count: 64), pubkey: ME, createdAt: 100, kind: 30078, tags: [["d", "x"]], content: "b")
        XCTAssertEqual(Derive.current([b, a]).map(\.content), ["a"])
        // a proposal's versions and calendar events keep their older copies (their readers pick)
        let v1 = ev(ME, 30023, 100, [["d", "p"], ["t", "proposal"]]), v2 = ev(ME, 30023, 200, [["d", "p"], ["t", "proposal"]])
        let e1 = ev(ME, 31923, 100, [["d", "e"]]), e2 = ev(ME, 31923, 200, [["d", "e"]])
        XCTAssertEqual(Derive.current([v1, v2, e1, e2]).count, 4)
    }

    /// A drop box link renewed under the same token shows once, with its newest expiry.
    func testADropLinkShowsOnce() {
        let base = [meta("hello", "hello")]
        let d1 = ev(ME, 30078, 100, [["d", "drop:tok"], ["h", "hello"], ["expiration", "5000"]])
        let d2 = ev(ME, 30078, 200, [["d", "drop:tok"], ["h", "hello"], ["expiration", "9000"]])
        let d = Derive(events: base + [d1, d2], me: ME)
        XCTAssertEqual(d.dropLinks("hello", now: 1000).map(\.expires), [9000])
    }

    /// Two channels' settings never touch each other: every per-channel setting the app writes
    /// carries the channel in its d.
    func testPerChannelSettingsCarryTheChannelInD() {
        XCTAssertEqual(Actions.setInbox("hello", on: true).tags.first, ["d", "belfry:inbox:hello"])
        XCTAssertEqual(Actions.seen("hello").tags.first, ["d", "seen:hello"])
        XCTAssertEqual(Actions.webPage("hello", content: [:]).tags.first, ["d", "belfry:web:hello"])
        XCTAssertEqual(Actions.createDropLink("hello", days: 1, login: false, now: 0, token: "t").1.tags.first, ["d", "drop:t"])
    }
}
