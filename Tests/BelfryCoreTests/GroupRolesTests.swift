import Foundation
import XCTest
@testable import BelfryCore

// Roles in a group, check-ins, ticket codes in scans, the viewer block and the check-in API
// (SPEC 19.29, the belfry's contract of 2026-11-15).

private let ME = String(repeating: "a", count: 64)
private let ANA = String(repeating: "b", count: 64)
private let BEN = String(repeating: "c", count: 64)
private let GROUPS = String(repeating: "d", count: 64)
private let MALLORY = String(repeating: "e", count: 64)
private var n = 0

private func ev(_ pk: String, _ kind: Int, _ at: Int, _ tags: [Tag], _ c: String = "") -> NostrEvent {
    n += 1
    return NostrEvent(id: String(format: "%064x", 90000 + n), pubkey: pk, createdAt: at, kind: kind, tags: tags, content: c)
}

private func role(_ by: String, _ group: String, _ p: String, _ v: String, _ at: Int) -> NostrEvent {
    ev(by, 1985, at, [["L", Derive.groupRoleNS], ["l", v, Derive.groupRoleNS], ["p", p], ["h", group], ["by", ME]])
}

private func checkin(_ by: String, _ group: String, _ p: String, _ v: String, _ at: Int) -> NostrEvent {
    ev(by, 1985, at, [["L", Derive.ticketNS], ["l", v, Derive.ticketNS], ["p", p], ["h", group], ["by", ME]])
}

final class GroupRolesTests: XCTestCase {
    let d = "2026-abc123"
    var group: String { "ev-" + d }

    func world(_ extra: [NostrEvent]) -> Derive {
        var f = EventForm(title: "Picnic")
        f.start = 1_900_000_000
        f.end = f.start + 3 * 3600
        let made = EventActions.create(f, d: d, me: ME, groupsRelay: "wss://g", mainRelay: "wss://m").enumerated().map { i, dr in
            ev(ME, dr.kind, 1000 + i, dr.tags, dr.content)
        }
        let admins = ev(GROUPS, 39001, 1100, [["d", group], ["p", ME, "admin"]])
        return Derive(events: made + [admins] + extra, context: WorldContext(me: ME, groupsKey: GROUPS, timeZone: TimeZone(identifier: "UTC")!))
    }

    func testStewardsOnlyFromTheGroupsKeyLatestWins() {
        let dv = world([
            role(GROUPS, group, ANA, "steward", 2000),
            role(MALLORY, group, BEN, "steward", 2000),
            role(GROUPS, group, BEN, "steward", 2001),
            role(GROUPS, group, BEN, "none", 2002),
            // an admin's role stays admin whatever the label
            role(GROUPS, group, ME, "steward", 2003),
        ])
        XCTAssertEqual(dv.stewards(group), [ANA, ME])
        XCTAssertEqual(dv.groupRole(group, ANA), .steward)
        XCTAssertEqual(dv.groupRole(group, BEN), .member)
        XCTAssertEqual(dv.groupRole(group, ME), .admin)
        // a steward label outside an event counts for nothing
        let ch = Derive(events: [role(GROUPS, "garden", ANA, "steward", 1)], context: WorldContext(me: ME, groupsKey: GROUPS))
        XCTAssertEqual(ch.groupRole("garden", ANA), .member)
        // without a known groups key nothing counts
        let unknown = Derive(events: [role(GROUPS, group, ANA, "steward", 1)], context: WorldContext(me: ME))
        XCTAssertTrue(unknown.stewards(group).isEmpty)
    }

    func testEventRolesAndWhoMayCheckIn() throws {
        let dv = world([role(GROUPS, group, ANA, "steward", 2000)])
        let e = try XCTUnwrap(dv.calendar.first)
        XCTAssertEqual(dv.eventRole(e, ME), .host)
        XCTAssertEqual(dv.eventRole(e, ANA), .steward)
        XCTAssertEqual(dv.eventRole(e, BEN), .attendee)
        XCTAssertTrue(dv.mayCheckIn(e))
        let ana = Derive(events: dv.events, context: WorldContext(me: ANA, groupsKey: GROUPS))
        XCTAssertTrue(ana.mayCheckIn(try XCTUnwrap(ana.calendar.first)))
        let ben = Derive(events: dv.events, context: WorldContext(me: BEN, groupsKey: GROUPS))
        XCTAssertFalse(ben.mayCheckIn(try XCTUnwrap(ben.calendar.first)))
        XCTAssertEqual(EventRole.cohost.groupRole, .admin)
        XCTAssertEqual(EventRole.attendee.groupRole, .member)
    }

    func testTheLatestAdminListWins() throws {
        // Ana made co-host, then made an attendee again: the relay's newer 39001 lists only me
        let dv = world([ev(GROUPS, 39001, 1200, [["d", group], ["p", ME, "admin"], ["p", ANA, "admin"]]),
                        ev(GROUPS, 39001, 1300, [["d", group], ["p", BEN, "admin"]])])
        let g = try XCTUnwrap(dv.group(group))
        // the creator (9007) stays an admin whatever the list says
        XCTAssertEqual(g.admins, [ME, BEN])
        let e = try XCTUnwrap(dv.calendar.first)
        XCTAssertEqual(dv.eventRole(e, ANA), .attendee)
        XCTAssertEqual(dv.eventRole(e, BEN), .cohost)
    }

    func testAdminsByRoleCoHostsAndWhoAdministersEverything() throws {
        let RELAY = String(repeating: "f", count: 64)
        let BOSS = String(repeating: "9", count: 64)
        let base = world([
            ev(RELAY, 39000, 1050, [["d", group], ["name", "Picnic"]]),
            ev(RELAY, 39001, 1300, [["d", group], ["p", ME, "admin"], ["p", BOSS, "admin"], ["p", RELAY, "admin"]]),
            // Ana made co-host, then a ticket (no role: does not demote)
            ev(GROUPS, 9000, 1400, [["h", group], ["p", ANA, "admin"]]),
            ev(GROUPS, 9000, 1500, [["h", group], ["p", ANA, "member"], ["ticket", d + ":free"]]),
            // Ben made co-host, then made an attendee again
            ev(GROUPS, 9000, 1400, [["h", group], ["p", BEN, "admin"]]),
            ev(GROUPS, 9000, 1600, [["h", group], ["p", BEN, "member"], ["role", "member"]]),
        ])
        let dv = Derive(events: base.events, context: WorldContext(me: ME, communityAdmins: [BOSS], groupsKey: GROUPS, timeZone: TimeZone(identifier: "UTC")!))
        let g = try XCTUnwrap(dv.group(group))
        XCTAssertTrue(g.admins.contains(ANA))
        XCTAssertFalse(g.admins.contains(BEN))
        let e = try XCTUnwrap(dv.calendar.first)
        XCTAssertEqual(dv.eventRole(e, ANA), .cohost)
        XCTAssertEqual(dv.eventRole(e, BEN), .attendee)
        // the belfry's admins and the relay administer every group: never "Co-host" / "Admin"
        XCTAssertEqual(dv.eventRole(e, BOSS), .attendee)
        XCTAssertEqual(dv.eventRole(e, RELAY), .attendee)
        XCTAssertNil(dv.adminWord(group, BOSS))
        XCTAssertEqual(dv.adminWord(group, ANA), "Admin")
        XCTAssertEqual(dv.eventPeopleList(e).hosts, [ME, ANA])
        // a belfry admin may check people in
        let boss = Derive(events: base.events, context: WorldContext(me: BOSS, communityAdmins: [BOSS], groupsKey: GROUPS))
        XCTAssertTrue(boss.mayCheckIn(try XCTUnwrap(boss.calendar.first)))
        // only the 39001 and the creator moderate on the relay; Ana (by role) goes through the belfry
        XCTAssertEqual(g.relayAdmins, [ME, BOSS, RELAY])
        let ana = Derive(events: base.events, context: WorldContext(me: ANA, groupsKey: GROUPS))
        XCTAssertFalse(ana.mayModerate(ana.group(group)))
        XCTAssertTrue(dv.mayModerate(g))
        // a 9001 also ends it
        let out = Derive(events: base.events + [ev(GROUPS, 9001, 1700, [["h", group], ["p", ANA]])], context: WorldContext(me: ME, groupsKey: GROUPS))
        XCTAssertFalse(try XCTUnwrap(out.group(group)).admins.contains(ANA))
    }

    func testA9002KeepsTheRestOfTheMetadata() throws {
        let dv = Derive(events: [ev(GROUPS, 39000, 1, [["d", "pod-x"], ["name", "Seeds"], ["about", "a"], ["picture", "https://x.org/p.jpg"], ["closed"], ["prompt", "Why?"]]),
                                 ev(ME, 9002, 2, [["h", "pod-x"], ["vouches", "2"], ["closed"]])], context: WorldContext(me: ME))
        let g = try XCTUnwrap(dv.group("pod-x"))
        let t = Actions.groupMeta(g, name: "Seed swap").tags
        XCTAssertTrue(t.contains(["name", "Seed swap"]))
        XCTAssertTrue(t.contains(["about", "a"]))
        XCTAssertTrue(t.contains(["picture", "https://x.org/p.jpg"]))
        XCTAssertTrue(t.contains(["closed"]))
        XCTAssertTrue(t.contains(["prompt", "Why?"]))
        XCTAssertTrue(t.contains(["vouches", "2"]))
        XCTAssertTrue(Actions.groupMeta(g, closed: false).tags.contains(["open"]))
    }

    func testCheckInsLatestPerPersonByTheGroupsKey() {
        let dv = world([
            checkin(GROUPS, group, ANA, "checked-in", 3000),
            checkin(GROUPS, group, BEN, "checked-in", 3001),
            checkin(GROUPS, group, BEN, "not-checked-in", 3005),
            checkin(MALLORY, group, ME, "checked-in", 3010),
        ])
        XCTAssertEqual(dv.checkIns(group), [ANA: 3000])
    }

    func testOnEventDays() throws {
        let dv = world([])
        let e = try XCTUnwrap(dv.calendar.first)
        let day = dv.startOfDay(e.start)
        XCTAssertFalse(dv.onEventDays(e, now: day - 1))
        XCTAssertTrue(dv.onEventDays(e, now: day))
        XCTAssertTrue(dv.onEventDays(e, now: day + 86399))
        XCTAssertFalse(dv.onEventDays(e, now: day + 86400))
    }

    func testTicketCodeInAScan() {
        let code = "abcdefghijklmn23"
        XCTAssertEqual(TicketScan.code("https://chat.x.org/events/picnic/t/\(code)"), code)
        XCTAssertEqual(TicketScan.code("  https://chat.x.org/#/events/picnic/t/\(code)\n"), code)
        XCTAssertNil(TicketScan.code("https://chat.x.org/events/picnic/t/ABCDEFGHIJKLMN23"))
        XCTAssertNil(TicketScan.code("https://chat.x.org/events/picnic/t/abcdefghijklmn1"))
        XCTAssertNil(TicketScan.code("https://chat.x.org/join/\(code)"))
        XCTAssertNil(TicketScan.code(code))
        XCTAssertNil(TicketScan.code("javascript:/t/\(code)"))
        let u = TicketScan.eventLink(URL(string: "https://chat.x.org/events/picnic/t/\(code)")!)
        XCTAssertEqual(u?.domain, "x.org")
        XCTAssertEqual(u?.link, "picnic")
        XCTAssertEqual(u?.code, code)
        XCTAssertEqual(TicketScan.eventLink(URL(string: "https://chat.x.org/events/2026-abc123")!)?.code, nil)
        XCTAssertNil(TicketScan.eventLink(URL(string: "https://chat.x.org/events/picnic/x/\(code)")!))
        XCTAssertNil(TicketScan.eventLink(URL(string: "https://x.org/events/picnic")!))
    }

    func testViewerBlock() throws {
        let code = "abcdefghijklmn23"
        let json = """
        {"d":"2026-ab12cd","coord":"31923:\(ME):2026-ab12cd","kind":31923,"group":"ev-2026-ab12cd","link":"picnic","title":"Picnic","start":"2026-12-01T10:00:00Z",
         "me":{"host":false,"ticket":"2026-ab12cd:t1","applied":false,"waitlist":false,"declined":false,"rsvp":"accepted","member":true},
         "viewer":{"ticket_code":"\(code)","ticket_url":"https://chat.x.org/events/picnic/t/\(code)","checked_in":1800000000,"roles":["steward","admin"],"may_check_in":true}}
        """
        let a = try XCTUnwrap(BelfryAPI.parseEvent(try XCTUnwrap(JSON.parse(json) as? [String: Any])))
        let m = try XCTUnwrap(a.me)
        XCTAssertEqual(m.ticket, "2026-ab12cd:t1")
        XCTAssertEqual(m.ticketCode, code)
        XCTAssertEqual(m.ticketURL, "https://chat.x.org/events/picnic/t/\(code)")
        XCTAssertEqual(m.checkedIn, 1_800_000_000)
        XCTAssertEqual(m.roles, ["steward"])
        XCTAssertTrue(m.mayCheckIn)
        // a URL that does not end with the code is not used; a bad code drops both
        let bad = json.replacingOccurrences(of: "/t/\(code)\"", with: "/t/other\"")
        XCTAssertNil(BelfryAPI.parseEvent(try XCTUnwrap(JSON.parse(bad) as? [String: Any]))?.me?.ticketURL)
        // an older belfry: no viewer fields, nothing to show
        let old = """
        {"d":"2026-ab12cd","coord":"31923:\(ME):2026-ab12cd","group":"ev-2026-ab12cd","me":{"host":false,"ticket":null,"rsvp":null}}
        """
        let o = try XCTUnwrap(BelfryAPI.parseEvent(try XCTUnwrap(JSON.parse(old) as? [String: Any]))?.me)
        XCTAssertNil(o.ticketCode)
        XCTAssertFalse(o.mayCheckIn)
        XCTAssertNil(o.cohostInvite)
    }

    /// The invitee's pending co-host invitation (docs/checkin.md): the inviter's name, never a key;
    /// stored with the viewer block; an older stored block has none.
    func testCohostInviteInMe() throws {
        let json = """
        {"d":"2026-ab12cd","coord":"31923:\(ME):2026-ab12cd","group":"ev-2026-ab12cd",
         "me":{"host":false,"cohost_invite":{"id":"ci-7","by":{"name":"Sam Rivera","slug":"sam","picture":null},"at":1800000000}}}
        """
        let m = try XCTUnwrap(BelfryAPI.parseEvent(try XCTUnwrap(JSON.parse(json) as? [String: Any]))?.me)
        XCTAssertEqual(m.cohostInvite, CohostInvite(id: "ci-7", by: "Sam Rivera", at: 1_800_000_000))
        let v = EventViewer(m, at: 1)
        let back = try JSONDecoder().decode(EventViewer.self, from: try JSONEncoder().encode(v))
        XCTAssertEqual(back.cohostInvite?.by, "Sam Rivera")
        let older = #"{"roles":[],"mayCheckIn":false,"at":1}"#
        XCTAssertNil(try JSONDecoder().decode(EventViewer.self, from: Data(older.utf8)).cohostInvite)
        let none = json.replacingOccurrences(of: #""cohost_invite":{"id":"ci-7","#, with: #""cohost_invite":null,"x":{"id":"ci-7","#)
        XCTAssertNil(BelfryAPI.parseEvent(try XCTUnwrap(JSON.parse(none) as? [String: Any]))?.me?.cohostInvite)
    }

    func testCheckInCalls() async throws {
        let api = BelfryAPI(config: .defaults(domain: "example.org"), signer: try LocalSigner(secret: Keys.generateSecret()), session: StubBelfry.session())
        StubBelfry.reset()
        StubBelfry.enqueue(200, #"{"people":[{"pubkey":"\#(ANA)","name":"Ana","ticket":"x:t1","ticket_title":"Seat","rsvp":"accepted","checked_in":null,"role":"member"},{"pubkey":"nope"}],"going":3,"checked_in":1}"#)
        let list = try await api.attendees(d: d)
        XCTAssertEqual(list.people.map(\.name), ["Ana"])
        XCTAssertEqual(list.going, 3)
        XCTAssertEqual(list.checkedIn, 1)
        let asked = try XCTUnwrap(StubBelfry.take())
        XCTAssertEqual(asked.url, "https://belfry.example.org/api/v1/events/\(d)/attendees")
        XCTAssertEqual(asked.method, "POST")

        StubBelfry.enqueue(200, #"{"person":{"pubkey":"\#(ANA)","name":"Ana","ticket":"x:t1","ticket_title":"Seat","checked_in":1800000000,"role":"member"},"already":true}"#)
        let r = try await api.checkIn(d: d, code: "abcdefghijklmn23")
        XCTAssertTrue(r.already)
        XCTAssertEqual(r.person.checkedIn, 1_800_000_000)
        let body = try XCTUnwrap(JSON.parse(try XCTUnwrap(StubBelfry.take()).body) as? [String: Any])
        XCTAssertEqual(body["code"] as? String, "abcdefghijklmn23")
        XCTAssertNil(body["undo"])
        XCTAssertNil(body["peek"])
        StubBelfry.enqueue(200, #"{"person":{"pubkey":"\#(ANA)","name":"Ana","ticket":"x:t1","ticket_title":"Seat","checked_in":null,"role":"member"},"already":false}"#)
        let peeked = try await api.checkIn(d: d, code: "abcdefghijklmn23", peek: true)
        XCTAssertNil(peeked.person.checkedIn)
        XCTAssertEqual(try XCTUnwrap(JSON.parse(try XCTUnwrap(StubBelfry.take()).body) as? [String: Any])["peek"] as? Bool, true)

        // fixed messages per code; an older belfry (404 without its codes) needs an update
        StubBelfry.enqueue(404, #"{"error":"no_ticket"}"#)
        do { _ = try await api.checkIn(d: d, pubkey: BEN, undo: true); XCTFail() } catch let e as ApiError {
            XCTAssertEqual(e.code, "no_ticket"); XCTAssertEqual(e.message, "Not a ticket for this event")
        }
        let undoBody = try XCTUnwrap(JSON.parse(try XCTUnwrap(StubBelfry.take()).body) as? [String: Any])
        XCTAssertEqual(undoBody["undo"] as? Bool, true)
        XCTAssertEqual(undoBody["pubkey"] as? String, BEN)
        StubBelfry.enqueue(404, #"{"error":"not_found"}"#)
        do { _ = try await api.attendees(d: d); XCTFail() } catch let e as ApiError { XCTAssertEqual(e.message, "This belfry needs an update.") }
        _ = StubBelfry.take()
        StubBelfry.enqueue(404, "")
        do { _ = try await api.setGroupRole(channel: group, pubkey: ANA, role: .steward); XCTFail() } catch let e as ApiError { XCTAssertEqual(e.code, "update_needed") }
        _ = StubBelfry.take()
        StubBelfry.enqueue(409, #"{"error":"last_admin"}"#)
        do { _ = try await api.setGroupRole(channel: group, pubkey: ME, role: .member); XCTFail() } catch let e as ApiError {
            XCTAssertEqual(e.message, "A group keeps at least one admin.")
        }
        let roleBody = try XCTUnwrap(JSON.parse(try XCTUnwrap(StubBelfry.take()).body) as? [String: Any])
        XCTAssertEqual(roleBody["role"] as? String, "member")
        XCTAssertEqual(roleBody["channel"] as? String, group)
        StubBelfry.enqueue(409, #"{"error":"always_admin"}"#)
        do { _ = try await api.setGroupRole(channel: group, pubkey: ME, role: .steward); XCTFail() } catch let e as ApiError {
            XCTAssertEqual(e.message, "The host and the belfry’s admins stay admins.")
        }
        _ = StubBelfry.take()
        StubBelfry.enqueue(404, #"{"error":"not_found"}"#)
        do { try await api.removeFromGroup(channel: group, pubkey: ANA); XCTFail() } catch let e as ApiError { XCTAssertEqual(e.code, "update_needed") }
        let removeBody = try XCTUnwrap(JSON.parse(try XCTUnwrap(StubBelfry.take()).body) as? [String: Any])
        XCTAssertEqual(removeBody["role"] as? String, "removed")
        StubBelfry.enqueue(200, #"{"role":"steward"}"#)
        let now = try await api.setGroupRole(channel: group, pubkey: ANA, role: .steward)
        XCTAssertEqual(now, .steward)
        XCTAssertEqual(try XCTUnwrap(StubBelfry.take()).url, "https://belfry.example.org/api/v1/group-roles")
    }
}

/// `wallet.apple` (the server's docs/wallet.md): the pass of my own ticket, or no button.
final class WalletTests: XCTestCase {
    private let code = "abcdefghijklmn23"
    private func me(_ viewer: String) throws -> ApiMe? {
        let json = """
        {"d":"picnic","coord":"31923:\(String(repeating: "a", count: 64)):picnic","group":"ev-picnic","title":"Picnic","me":{"member":true},"viewer":\(viewer)}
        """
        return BelfryAPI.parseEvent(try XCTUnwrap(JSON.parse(json) as? [String: Any]))?.me
    }
    private func viewer(_ wallet: String) -> String {
        "{\"ticket\":\"picnic:free\",\"ticket_code\":\"\(code)\",\"ticket_url\":\"https://chat.x.org/events/picnic/t/\(code)\",\"wallet\":\(wallet)}"
    }

    func testTheAddressOfMyPass() throws {
        XCTAssertTrue(TicketScan.isCode(code), "a ticket code's shape changed")
        let url = "https://belfry.x.org/api/v1/events/picnic/t/\(code)/ticket.pkpass"
        let m = try XCTUnwrap(try me(viewer("{\"apple\":\"\(url)\",\"google\":null}")))
        XCTAssertEqual(m.walletURL, url)
        // kept with the ticket on the phone; what an older app stored still reads
        let v = EventViewer(m, at: 1)
        XCTAssertEqual(v.walletURL, url)
        XCTAssertEqual(try JSONDecoder().decode(EventViewer.self, from: JSONEncoder().encode(v)).walletURL, url)
        let old = "{\"roles\":[],\"mayCheckIn\":false,\"at\":1,\"ticketCode\":\"\(code)\"}"
        XCTAssertNil(try JSONDecoder().decode(EventViewer.self, from: Data(old.utf8)).walletURL)
    }

    func testNoButton() throws {
        for w in ["null", "{\"apple\":null,\"google\":null}", "{}", "\"x\"",
                  // another ticket's, not https, another file
                  "{\"apple\":\"https://belfry.x.org/api/v1/events/picnic/t/another/ticket.pkpass\"}",
                  "{\"apple\":\"http://belfry.x.org/api/v1/events/picnic/t/\(code)/ticket.pkpass\"}",
                  "{\"apple\":\"https://belfry.x.org/api/v1/events/picnic/t/\(code)/google\"}"] {
            XCTAssertNil(try XCTUnwrap(try me(viewer(w))).walletURL, w)
        }
        XCTAssertNil(try XCTUnwrap(try me("{\"ticket\":null,\"wallet\":{\"apple\":\"https://belfry.x.org/t/x/ticket.pkpass\"}}")).walletURL, "no ticket, no pass")
    }
}

/// EV-118: a ticket of the parent event at the door, from the contract's own examples.
final class ParentTicketTests: XCTestCase {
    private let lina = String(repeating: "c", count: 64)
    private func body(_ s: String) throws -> [String: Any] { try XCTUnwrap(JSON.parse(s.replacingOccurrences(of: "<hex>", with: lina)) as? [String: Any]) }
    private let person = #""person": {"pubkey": "<hex>", "name": "Lina Moreau", "ticket": "", "ticket_title": "", "rsvp": null, "checked_in": null, "role": "member"}"#

    func testTheQuestion() throws {
        let b = try body(#"{"error": "sign_up", "message": "Lina Moreau has a 3-day pass…", \#(person), "from": {"event_link": "osv2027", "event_title": "Open Source Village 2027", "ticket_title": "3-day pass", "limit": 3, "used": 1, "days": [{"event_link": "2027-day001", "event_title": "Day 1", "start": "2027-01-25T09:00:00Z"}]}, "full": false}"#)
        var a = try XCTUnwrap(SignUpAsk.parse(b, usedUp: false))
        XCTAssertEqual(a.person.name, "Lina Moreau")
        XCTAssertEqual([a.eventTitle, a.ticketTitle], ["Open Source Village 2027", "3-day pass"])
        XCTAssertEqual(a.limit, 3); XCTAssertEqual(a.used, 1)
        XCTAssertEqual(a.days, [SignUpAsk.Day(title: "Day 1", start: 1_800_867_600)])
        XCTAssertFalse(a.full); XCTAssertFalse(a.test); XCTAssertFalse(a.usedUp)
        XCTAssertFalse(a.lastDay)
        a.used = 2
        XCTAssertTrue(a.lastDay, "a yes takes the last of its three days")
        // a pass for the whole event: nothing is counted
        let whole = try XCTUnwrap(SignUpAsk.parse(try body(#"{\#(person), "from": {"event_title": "Mill festival", "ticket_title": "2-week pass", "test": true}, "full": true}"#), usedUp: false))
        XCTAssertNil(whole.limit); XCTAssertFalse(whole.lastDay); XCTAssertTrue(whole.full); XCTAssertTrue(whole.test)
        // nobody named: not a question
        XCTAssertNil(SignUpAsk.parse(["from": [String: Any]()], usedUp: false))
    }

    func testNothingLeft() throws {
        let b = try body(#"{"error": "requires_used_up", \#(person), "event_title": "Open Source Village 2027", "ticket_title": "3-day pass", "limit": 3, "used": 3, "days": [{"start": "2027-01-25T09:00:00Z"}, {"start": "x"}]}"#)
        let a = try XCTUnwrap(SignUpAsk.parse(b, usedUp: true))
        XCTAssertTrue(a.usedUp); XCTAssertFalse(a.lastDay)
        XCTAssertEqual(a.ticketTitle, "3-day pass")
        XCTAssertEqual(a.days.map(\.start), [1_800_867_600, nil])
    }

    /// A code this app has no words for: the belfry's own sentence, never an address or markup.
    func testTheBelfrysOwnWords() throws {
        func fail(_ json: String, _ status: Int = 409) throws -> ApiError {
            BelfryAPI.checkinFail(BelfryAPI.Answer(status: status, body: try body(json)), "That did not work. Try again.", known: ["no_ticket"])
        }
        XCTAssertEqual(try fail(#"{"error": "door_closed", "message": "The door opens\n at 10:00."}"#).message, "The door opens at 10:00.")
        // ours come first for a code we know
        XCTAssertEqual(try fail(#"{"error": "no_ticket", "message": "Something else entirely."}"#, 404).message, "Not a ticket for this event")
        // an address, markup, a key, one word, or nothing: our own fallback
        for m in ["Go to https://evil.example now", "Click <a>here</a> now", "Ask npub1abc about it", "nope", ""] {
            XCTAssertEqual(try fail(#"{"error": "door_closed", "message": "\#(m)"}"#).message, "That did not work. Try again.", m)
        }
        // a broken server's words are never shown
        XCTAssertEqual(try fail(#"{"error": "door_closed", "message": "The door opens at 10:00."}"#, 500).message, "That did not work. Try again.")
        // an endpoint an older belfry doesn't have still says so
        XCTAssertEqual(try fail(#"{"error": "nope"}"#, 404).code, "update_needed")
        XCTAssertLessThanOrEqual(try fail(#"{"error": "x", "message": "\#(String(repeating: "word ", count: 200))"}"#).message.count, 300)
    }
}
