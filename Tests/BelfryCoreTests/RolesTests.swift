import Foundation
import XCTest
@testable import BelfryCore

// Roles, member links and the invite sheet's choices (docs/roles.md, web invite.ts / roles.ts).

final class RolesTests: XCTestCase {
    func testInviteBodies() {
        let g = JoinsAs.guest(days: 7).body(channel: "general", people: 50, linkDays: 30)
        XCTAssertEqual(g["guest_days"] as? Int, 7)
        XCTAssertEqual(g["people"] as? Int, 50)
        XCTAssertEqual(g["link_days"] as? Int, 30)
        XCTAssertNil(g["as"])
        let a = JoinsAs.agent.body(channel: "general", people: 50, linkDays: 1)
        XCTAssertEqual(a["agent"] as? Bool, true)
        XCTAssertEqual(a["people"] as? Int, 1)
        let m = JoinsAs.member(role: "host", membership: "year").body(channel: "general", people: 50, linkDays: 7)
        XCTAssertEqual(m["as"] as? String, "member")
        XCTAssertEqual(m["role"] as? String, "host")
        XCTAssertEqual(m["membership"] as? String, "year")
        XCTAssertEqual(m["people"] as? Int, 50)
        // an admin link is for one person
        XCTAssertEqual(JoinsAs.member(role: "admin", membership: "permanent").body(channel: "x", people: 50, linkDays: 1)["people"] as? Int, 1)
        XCTAssertEqual(JoinsAs.guest(days: 3).body(channel: "x", people: 2, linkDays: 5)["guest_days"] as? Int, 1)
    }

    func testLines() {
        let roles = RolesInfo(roles: Role.builtins + [Role(id: "host", label: "Host")])
        XCTAssertEqual(JoinsAs.guest(days: 1).line(channel: "#general", community: "Riverside", roles: roles).0, "Guest for a day")
        XCTAssertEqual(JoinsAs.member(role: "host", membership: "month").line(channel: "#general", community: "Riverside", roles: roles).0, "Host · one month")
        XCTAssertEqual(JoinsAs.member(role: "host", membership: "permanent").line(channel: "#general", community: "Riverside", roles: roles).1,
                       "A member of Riverside, starting in #general")
    }

    func testParseRoles() {
        let k = String(repeating: "a", count: 64)
        let b: [String: Any] = [
            "roles": [["id": "admin", "label": "Admin", "builtin": true, "powers": true],
                      ["id": "host", "label": "Host", "description": "Opens the door"],
                      ["id": "member", "label": "Neighbour", "builtin": true]],
            "default": "host", "members": [k: "host", "bad": "member"],
        ]
        let r = RolesInfo.parse(b)
        XCTAssertEqual(r.roles.map(\.id), ["member", "host", "admin"])
        XCTAssertEqual(r.defaultRole, "host")
        XCTAssertEqual(r.roles.first { $0.isDefault }?.id, "host")
        XCTAssertEqual(r.label(of: k), "Host")
        XCTAssertEqual(r.members.count, 1)
        XCTAssertEqual(RolesInfo.parse(["default": "admin"]).defaultRole, "member")
        XCTAssertEqual(RolesInfo.parse([:]).roles.map(\.id), ["member", "admin"])
    }

    func testMembership() {
        let m = MembershipSettings.parse(["invite": "members", "accept": "vouches", "vouches": 9, "may_invite_members": true])
        XCTAssertEqual(m.invite, "members")
        XCTAssertEqual(m.vouches, 5)
        XCTAssertTrue(m.mayInviteMembers)
        XCTAssertEqual(MembershipSettings.parse([:]).invite, "admins")
    }
}

final class RequestsTests: XCTestCase {
    func testParse() {
        let k = String(repeating: "b", count: 64)
        let p = BelfryAPI.parseRequests([["id": 1, "name": "Nora", "motivation": "<b>hi</b>", "vouches": 1, "vouched": true, "email": "n@x.org"], ["name": "no id"]])
        XCTAssertEqual(p.count, 1)
        XCTAssertEqual(p[0].motivation, "<b>hi</b>")
        XCTAssertTrue(p[0].vouched)
        let a = BelfryAPI.parseAgentRequests([["id": 7, "pubkey": k, "name": "Scout", "for_me": true], ["id": 8, "pubkey": "nope"]])
        XCTAssertEqual(a.map(\.id), [7])
        XCTAssertTrue(a[0].forMe)
    }

    func testGroupVouches() {
        let me = String(repeating: "a", count: 64), ben = String(repeating: "b", count: 64), lou = String(repeating: "c", count: 64)
        let admin = String(repeating: "e", count: 64)
        var n = 0
        func ev(_ pk: String, _ kind: Int, _ at: Int, _ tags: [Tag], _ c: String = "") -> NostrEvent {
            n += 1
            return NostrEvent(id: String(format: "%064x", 7000 + n), pubkey: pk, createdAt: at, kind: kind, tags: tags, content: c)
        }
        let ask = ev(lou, 9021, 300, [["h", "pod-x-1234"]], "I grow beans")
        let events = [
            ev(admin, 9007, 100, [["h", "pod-x-1234"]]),
            ev(admin, 9002, 110, [["h", "pod-x-1234"], ["closed"], ["vouches", "2"]]),
            ev(admin, 9000, 120, [["h", "pod-x-1234"], ["p", me]]),
            ev(admin, 9000, 120, [["h", "pod-x-1234"], ["p", ben]]),
            ask,
            ev(ben, 1985, 400, Actions.vouch("pod-x-1234", requestId: ask.id, applicant: lou).tags),
            ev(me, 1985, 410, Actions.vouch("pod-x-1234", requestId: ask.id, applicant: lou).tags),
            ev(me, 1985, 420, Actions.vouch("pod-x-1234", requestId: ask.id, applicant: lou, on: false).tags),
        ]
        let d = Derive(events: events, me: me)
        let g = d.group("pod-x-1234")!
        XCTAssertEqual(g.vouches, 2)
        XCTAssertEqual(d.groupRequestsFor(g).map(\.pubkey), [lou])
        XCTAssertEqual(d.vouchesFor(g, d.groupRequestsFor(g)[0]), [ben])
        XCTAssertEqual(d.groupRequestCount(), 1)
    }

    /// MOD-9…11 (Xavier, 2026-12-09): a closed group's requests belong to its own stewards only,
    /// the creator (its `by` key when the groups key signed the 9007) and admins by role; a belfry
    /// admin listed in the relay's 39001 who is neither sees and decides none of them.
    func testClosedGroupRequestsOnlyForItsOwnStewards() {
        let boss = String(repeating: "a", count: 64), maker = String(repeating: "b", count: 64), lou = String(repeating: "c", count: 64)
        let cohost = String(repeating: "d", count: 64), gk = String(repeating: "f", count: 64)
        var n = 0
        func ev(_ pk: String, _ kind: Int, _ at: Int, _ tags: [Tag], _ c: String = "") -> NostrEvent {
            n += 1
            return NostrEvent(id: String(format: "%064x", 8000 + n), pubkey: pk, createdAt: at, kind: kind, tags: tags, content: c)
        }
        let gid = "garden-crew-1234"
        let events = [
            ev(gk, 9007, 100, [["h", gid], ["by", maker]]),
            ev(gk, 9002, 110, [["h", gid], ["closed"]]),
            ev(gk, 39001, 111, [["d", gid], ["p", boss, "admin"], ["p", maker, "admin"], ["p", gk, "admin"]]),
            ev(gk, 9000, 120, [["h", gid], ["p", maker]]),
            ev(gk, 9000, 121, [["h", gid], ["p", boss]]),
            ev(gk, 9000, 122, [["h", gid], ["p", cohost, "admin"]]),
            ev(lou, 9021, 300, [["h", gid]], "I grow beans"),
        ]
        func world(_ me: String) -> Derive { Derive(events: events, context: WorldContext(me: me, communityAdmins: [boss], groupsKey: gk)) }
        let b = world(boss)
        guard let g = b.group(gid) else { return XCTFail("no group") }
        XCTAssertEqual(g.ownStewards, [maker, cohost])
        XCTAssertFalse(b.decidesRequests(g), "a belfry admin in the 39001 is not this group's steward")
        // a member like any other (ONB-89): sees the request to chat about it, never decides it
        XCTAssertEqual(b.groupRequestsFor(g).map(\.pubkey), [lou])
        for me in [maker, cohost] {
            let d = world(me)
            XCTAssertTrue(d.decidesRequests(d.group(gid)!))
            XCTAssertEqual(d.groupRequestsFor(d.group(gid)!).map(\.pubkey), [lou])
            XCTAssertEqual(d.groupRequestCount(), 1)
        }
    }

    /// Two-part stewards (docs/checkin.md "Who runs a closed group"): a belfry steward who is not
    /// one of a closed group's own stewards keeps the safety actions only; its own stewards run it;
    /// open groups are unchanged; a closed group with no steward may get one appointed.
    func testTwoPartStewards() {
        let boss = String(repeating: "a", count: 64), maker = String(repeating: "b", count: 64), lou = String(repeating: "c", count: 64)
        let gk = String(repeating: "f", count: 64)
        var n = 0
        func ev(_ pk: String, _ kind: Int, _ at: Int, _ tags: [Tag], _ c: String = "") -> NostrEvent {
            n += 1
            return NostrEvent(id: String(format: "%064x", 9000 + n), pubkey: pk, createdAt: at, kind: kind, tags: tags, content: c)
        }
        let closed = "pod-garden-crew-1234", open = "pod-open-5678", orphan = "pod-bikes-9abc", ev1 = "ev-2026-ab12cd"
        let events = [
            ev(maker, 9007, 100, [["h", closed]]), ev(gk, 9002, 101, [["h", closed], ["closed"]]),
            ev(gk, 39001, 102, [["d", closed], ["p", boss, "admin"], ["p", maker, "admin"]]),
            ev(gk, 9000, 103, [["h", closed], ["p", lou]]),
            ev(lou, 9, 104, [["h", closed]], "Bike for sale"),
            ev(maker, 9007, 110, [["h", open]]), ev(gk, 9002, 111, [["h", open], ["open"]]),
            ev(gk, 9002, 120, [["h", orphan], ["closed"]]), ev(gk, 9000, 121, [["h", orphan], ["p", lou]]),
            ev(maker, 9007, 130, [["h", ev1]]), ev(gk, 9002, 131, [["h", ev1], ["closed"]]),
        ]
        func world(_ me: String) -> Derive { Derive(events: events, context: WorldContext(me: me, communityAdmins: [boss], groupsKey: gk)) }
        let b = world(boss)
        let c = b.group(closed)!, o = b.group(open)!
        XCTAssertTrue(b.isClosedGroup(c))
        XCTAssertFalse(b.runsGroup(c), "a belfry steward does not run a closed group")
        XCTAssertTrue(b.stewardOutside(c))
        XCTAssertTrue(b.keepsSafe(c), "they keep the safety actions")
        XCTAssertTrue(b.canAdmin(c), "the 39001 still names them")
        XCTAssertTrue(b.needsJoinBar(c), "Ask to join stays as for anyone")
        XCTAssertTrue(b.readOnlyClosed(c))
        let m = b.messages(closed).first { $0.text == "Bike for sale" }!
        XCTAssertTrue(b.mayDeleteOthers(m, in: closed))
        XCTAssertFalse(b.noStewardLeft(c))
        XCTAssertTrue(b.runsGroup(o) && !b.stewardOutside(o), "an open group: unchanged")
        XCTAssertFalse(b.stewardOutside(b.group(ev1)), "events: unchanged")
        let orphanGroup = b.group(orphan)!
        XCTAssertTrue(b.noStewardLeft(orphanGroup))
        XCTAssertEqual(b.appointable(orphanGroup), [lou])
        // Remove someone never offers the creator or the last own steward; the 39001 list is not a steward
        XCTAssertEqual(c.creator, maker)
        XCTAssertEqual(c.ownStewards, [maker], "own stewards: the creator and roles, never the 39001 list")
        XCTAssertFalse(b.mayBeRemoved(maker, from: c))
        XCTAssertTrue(b.mayBeRemoved(lou, from: c))
        XCTAssertFalse(b.canPin(closed), "pins stay with those who run it")
        // its maker runs it; a member neither runs it nor deletes others' messages
        let mk = world(maker)
        XCTAssertTrue(mk.runsGroup(mk.group(closed)) && !mk.stewardOutside(mk.group(closed)))
        XCTAssertTrue(mk.mayDeleteOthers(mk.messages(closed).first { $0.text == "Bike for sale" }!, in: closed))
        let l = world(lou)
        XCTAssertFalse(l.runsGroup(l.group(closed)) || l.keepsSafe(l.group(closed)))
        XCTAssertFalse(l.mayDeleteOthers(l.messages(closed).first { $0.text == "Bike for sale" }!, in: closed), "own messages only")
    }

    /// An event's group request (Xavier's screenshot, 2026-12-09: "Somebody · Asks to join Open
    /// Source Kids Village" on Members) is listed with the group requests and decided as the
    /// event's (its d, its ticket, its 9021), and a refused /events/<d>/decide finds its row again.
    /// A belfry steward who is not in a closed group gets none of its requests; the belfry's own stay
    /// theirs (board home/members-steward-waiting, MOD-9).
    func testOutsideStewardGetsNoClosedGroupRequest() {
        let boss = String(repeating: "a", count: 64), maker = String(repeating: "b", count: 64), lina = String(repeating: "c", count: 64)
        let gk = String(repeating: "f", count: 64), gid = "pod-seed-swap-1234"
        var n = 0
        func ev(_ pk: String, _ kind: Int, _ tags: [Tag], _ c: String = "") -> NostrEvent {
            n += 1
            return NostrEvent(id: String(format: "%064x", 7000 + n), pubkey: pk, createdAt: 100 + n, kind: kind, tags: tags, content: c)
        }
        let events = [ev(maker, 9007, [["h", gid]]), ev(gk, 9002, [["h", gid], ["closed"]]),
                      ev(gk, 39001, [["d", gid], ["p", boss, "admin"], ["p", maker, "admin"]]),
                      ev(gk, 9000, [["h", gid], ["p", maker]]), ev(lina, 9021, [["h", gid]], "Tomato seeds")]
        let b = Derive(events: events, context: WorldContext(me: boss, communityAdmins: [boss], groupsKey: gk))
        let g = b.group(gid)!
        XCTAssertTrue(b.stewardOutside(g))
        XCTAssertEqual(b.groupRequestsFor(g).count, 0)
        XCTAssertEqual(b.groupRequestCount(), 0)
        let m = Derive(events: events, context: WorldContext(me: maker, communityAdmins: [boss], groupsKey: gk))
        XCTAssertEqual(m.groupRequestsFor(m.group(gid)!).map(\.pubkey), [lina], "its own steward gets it")
    }

    func testEventGroupRequestIsTheEvents() {
        let me = String(repeating: "a", count: 64), lou = String(repeating: "c", count: 64)
        var form = EventForm(title: "Open Source Kids Village")
        form.start = 2_000_000_000
        form.end = form.start + 3600
        form.applicationPrompt = "Why?"
        var n = 0
        func ev(_ pk: String, _ kind: Int, _ at: Int, _ tags: [Tag], _ c: String = "") -> NostrEvent {
            n += 1
            return NostrEvent(id: String(format: "%064x", 9000 + n), pubkey: pk, createdAt: at, kind: kind, tags: tags, content: c)
        }
        var events = EventActions.create(form, d: "kids1", me: me, groupsRelay: "wss://g", mainRelay: "wss://m", ticketId: "free").enumerated()
            .map { ev(me, $0.element.kind, 100 + $0.offset, $0.element.tags, $0.element.content) }
        let gid = "ev-kids1"
        events.append(ev(me, 9002, 150, [["h", gid], ["closed"]]))
        events.append(ev(lou, 9021, 300, [["h", gid], ["ticket", "kids1:free"]], "My two kids"))
        let d = Derive(events: events, me: me)
        guard let g = d.group(gid) else { return XCTFail("no event group") }
        XCTAssertEqual(d.groupRequestsFor(g).map(\.pubkey), [lou], "the event's request is in the group requests")
        XCTAssertTrue(d.decidesRequests(g), "its creator decides")
        // a belfry steward who doesn't host it: no row when not in it, never Accept / Decline (EV-14)
        let steward = String(repeating: "d", count: 64)
        let s = Derive(events: events,
                       context: WorldContext(me: steward, communityAdmins: [steward]))
        if let sg = s.group(gid) {
            XCTAssertFalse(s.decidesRequests(sg))
            XCTAssertEqual(s.groupRequestsFor(sg).count, 0)
        }
        let x = d.eventRequest(group: gid, applicant: lou)
        XCTAssertEqual(x?.event.d, "kids1")
        XCTAssertEqual(x?.application?.ticket, "kids1:free")
        XCTAssertNil(d.eventRequest(group: "pod-x-1234", applicant: lou))
        let call = OutboxItem(target: .api, kind: 27235, content: "", tags: [], createdAt: 1, status: .failed,
                              http: Decisions.eventCall(base: "https://x/api", d: "kids1", pubkey: lou, approve: true, ticket: "kids1:free"))
        let k = Decisions.key(call) { $0 == "kids1" ? gid : nil }
        XCTAssertEqual(k?.key, "g:\(gid):\(lou)"); XCTAssertEqual(k?.approve, true)
        XCTAssertNil(Decisions.key(call))
    }
}

final class TodoWorkingTests: XCTestCase {
    /// CH-130: the to-do's feed says "started it" and "stopped working on it" once each, never per heartbeat.
    func testOneLinePerStartAndStop() {
        let me = String(repeating: "a", count: 64)
        let list = Derive.listIdFor("general")
        var n = 0
        func ev(_ at: Int, _ action: String?, _ kind: Int = 2101, _ c: String = "") -> NostrEvent {
            n += 1
            return NostrEvent(id: String(format: "%064x", 9000 + n), pubkey: me, createdAt: at, kind: kind,
                              tags: [["t", list], ["h", "general"]] + (action.map { [["e", String(format: "%064x", 9001)], ["action", $0]] } ?? []), content: c)
        }
        let evs = [ev(100, nil, 2100, "Fix the gate"), ev(110, "claim"), ev(120, "working"), ev(300, "working"), ev(2000, "working"),
                   ev(2500, "idle"), ev(2600, "idle"), ev(3000, "working"), ev(3100, "working"), ev(3200, "done")]
        let d = Derive(events: evs, me: me)
        let kinds: [String] = d.todoLines("general", evs[0].id).map {
            switch $0.what {
            case .started: return "started"
            case .stopped: return "stopped"
            case .done: return "done"
            case .claimed: return "claimed"
            case .made: return "made"
            default: return "other"
            }
        }
        XCTAssertEqual(kinds, ["made", "claimed", "started", "stopped", "started", "done"])
    }

    /// CH-130: who · due · where; Everybody's count goes as a whole, never half of it.
    func testBarLine() {
        let mine = TodoBarLine(who: "You", due: "Fri 25 Dec", place: "#garden")
        XCTAssertEqual(mine.candidates, ["You · due Fri 25 Dec · in #garden"])
        let all = TodoBarLine.everybody("Everybody · 2 of 4 done", due: "Fri 25 Dec", place: "#garden")
        XCTAssertEqual(all.candidates, ["Everybody · 2 of 4 done · due Fri 25 Dec · in #garden", "Everybody · due Fri 25 Dec · in #garden"])
        XCTAssertEqual(all.who, "Everybody"); XCTAssertEqual(all.count, "2 of 4 done")
        XCTAssertEqual(all.tail(count: false), " · due Fri 25 Dec · in #garden")
        XCTAssertEqual(TodoBarLine.everybody("Everybody · 2 done", due: nil, place: "#garden").candidates.first, "Everybody · 2 done · in #garden")
        XCTAssertEqual(TodoBarLine.everybody("Everybody", due: nil, place: nil).candidates, ["Everybody"])
        XCTAssertEqual(TodoBarLine(who: "Nobody yet").tail(count: true), "")
    }

    func testHeartbeatAndStretch() {
        let me = String(repeating: "a", count: 64)
        let list = Derive.listIdFor("general")
        var n = 0
        func ev(_ kind: Int, _ at: Int, _ tags: [Tag], _ c: String = "") -> NostrEvent {
            n += 1
            return NostrEvent(id: String(format: "%064x", 8000 + n), pubkey: me, createdAt: at, kind: kind, tags: tags, content: c)
        }
        let t = ev(2100, 100, [["t", list], ["h", "general"]], "Fix the gate")
        let evs = [t,
                   ev(2101, 110, [["t", list], ["e", t.id], ["action", "claim"]]),
                   ev(2101, 120, [["t", list], ["e", t.id], ["action", "working"]]),
                   ev(2101, 300, [["t", list], ["e", t.id], ["action", "working"]]),
                   ev(2101, 2000, [["t", list], ["e", t.id], ["action", "working"]])]
        // a person stays on it until Pause, Done or a new assignee: no heartbeat needed (the lead,
        // 2026-12-23: Start came back by itself after 5 minutes), and the stretch keeps its start
        var d = Derive(events: evs, me: me)
        var task = d.tasks("general")[0]
        XCTAssertEqual(task.beat, 2000)
        XCTAssertEqual(task.workingSince, 120)
        XCTAssertTrue(task.isWorking(now: 2100))
        XCTAssertTrue(task.isWorking(now: 2400))
        XCTAssertTrue(task.isWorking(now: 2000 + 86400))
        d = Derive(events: evs + [ev(2101, 2500, [["t", list], ["e", t.id], ["action", "idle"]])], me: me)
        XCTAssertFalse(d.tasks("general")[0].isWorking(now: 2501), "Pause")
        d = Derive(events: evs + [ev(2101, 2500, [["t", list], ["e", t.id], ["action", "done"]])], me: me)
        XCTAssertFalse(d.tasks("general")[0].isWorking(now: 2501), "Done")
        let other = String(repeating: "b", count: 64)
        d = Derive(events: evs + [ev(2101, 2500, [["t", list], ["e", t.id], ["action", "assign"], ["p", other]])], me: me)
        XCTAssertFalse(d.tasks("general")[0].isWorking(now: 2501), "a new assignee")
        // an agent needs its heartbeat: 5 minutes without one and it is no longer working; a gap
        // over 5 minutes starts a new stretch
        var ctx = WorldContext(me: me)
        ctx.kinds = [me: "agent"]
        d = Derive(events: evs, context: ctx)
        task = d.tasks("general")[0]
        XCTAssertEqual(task.workingSince, 2000)
        XCTAssertTrue(task.isWorking(now: 2100))
        XCTAssertFalse(task.isWorking(now: 2400))
    }
}

final class WebsiteProposalTests: XCTestCase {
    func testWebsiteTagsAndPreview() {
        let me = String(repeating: "a", count: 64)
        let npub = Bech32.npub(String(repeating: "c", count: 64))!
        let ref = "nsite:\(npub)/spring"
        let (group, drafts) = Actions.createProposal(NewProposal(title: "A new version of the website", status: .feedback, website: ref),
                                                     parent: "website", me: me, groupsRelay: "wss://g", mainRelay: "wss://m", now: 100, x: "abc123")
        XCTAssertTrue(group.hasPrefix("prop-"))
        let article = drafts.first { $0.kind == 30023 }!
        XCTAssertTrue(article.tags.contains(["website", ref]))
        XCTAssertTrue(article.tags.contains(["t", "website"]))
        XCTAssertTrue(drafts.first { $0.kind == 9 }!.tags.contains(["website", ref]))
        XCTAssertEqual(websitePreviewLink(ref, domain: "x.org"), "https://preview.x.org/p/\(npub)@spring")
        XCTAssertNil(websitePreviewLink("https://evil", domain: "x.org"))
    }

    /// A scoped version (Belfry e598f3f): its `path` tags are on the article and the card, and a
    /// new version keeps them (else publishing it would replace the whole site).
    func testPathTagsKeptOnEveryVersion() {
        let me = String(repeating: "a", count: 64)
        let ref = "nsite:\(Bech32.npub(String(repeating: "c", count: 64))!)/ios-shots"
        let (group, drafts) = Actions.createProposal(NewProposal(title: "Website: /ios/screenshots/", status: .feedback, website: ref, paths: ["/ios/screenshots/"]),
                                                     parent: "website", me: me, groupsRelay: "wss://g", mainRelay: "wss://m", now: 100, x: "abc123")
        XCTAssertTrue(drafts.first { $0.kind == 30023 }!.tags.contains(["path", "/ios/screenshots/"]))
        XCTAssertTrue(drafts.first { $0.kind == 9 }!.tags.contains(["path", "/ios/screenshots/"]))
        let a = drafts.first { $0.kind == 30023 }!
        let ev = NostrEvent(id: String(repeating: "1", count: 64), pubkey: me, createdAt: 100, kind: 30023, tags: a.tags, content: a.content)
        let p = Derive(events: [ev], me: me).proposals.first!
        XCTAssertEqual(p.groupId, group)
        XCTAssertEqual(p.paths, ["/ios/screenshots/"])
        let v2 = Actions.reviseProposal(p, title: p.title, summary: "", text: "New shots", note: "", groupsRelay: "wss://g", mainRelay: "wss://m", now: 200)
        let article = v2.first { $0.kind == 30023 }!
        XCTAssertTrue(article.tags.contains(["path", "/ios/screenshots/"]))
        XCTAssertTrue(article.tags.contains(["version", "2"]))
        XCTAssertTrue(p.websiteLine(domain: "x.org").contains("/ios/screenshots/ on x.org, nothing else"))
        XCTAssertEqual(Buttons.confirmText(Buttons.websitePublish, domain: "x.org", paths: ["/ios/screenshots/"]),
                       "Publish this version of /ios/screenshots/ on https://x.org? Only that part of the website changes.")
        // a whole-site version has no path tags and keeps the old words
        let whole = Actions.createProposal(NewProposal(title: "Site", website: ref), parent: "website", me: me, groupsRelay: "wss://g", mainRelay: "wss://m", now: 100, x: "abc124").1
        XCTAssertFalse(whole.contains { $0.tags.contains { $0.first == "path" } })
    }
}

final class ChannelLogTests: XCTestCase {
    func testWords() {
        let pk = String(repeating: "b", count: 64)
        func words(_ kind: Int, _ tags: [Tag], _ c: String = "") -> String? {
            let e = NostrEvent(id: String(repeating: "1", count: 64), pubkey: pk, createdAt: 100, kind: kind, tags: [["h", "g"]] + tags, content: c)
            return ChannelLog.item(e, titles: [:], name: { _ in "X" }).map { $0.icon + " " + $0.text }
        }
        XCTAssertEqual(words(9, [], "Hello   there"), "💬 posted a message")
        XCTAssertEqual(words(9, [["pod", "pod-x"]]), "⬡ created a group")
        XCTAssertEqual(words(9, [["imeta", "url https://x/a.jpg", "m image/jpeg"], ["imeta", "url https://x/b.jpg", "m image/png"]]), "🖼 posted 2 photos")
        XCTAssertEqual(words(9, [["imeta", "url https://x/a.m4a", "m audio/mp4"]]), "🎙 posted a recording")
        XCTAssertEqual(words(7, [["e", "m1"]], "+"), "👍 reacted")
        XCTAssertEqual(words(7, [["e", "m1"]], "🎉"), "🎉 reacted")
        XCTAssertEqual(words(5, [["e", "r"], ["k", "7"]]), "🗑 took back a reaction")
        XCTAssertEqual(words(2101, [["e", "t"], ["action", "done"]]), "✅ marked a todo done")
        XCTAssertNil(words(2101, [["e", "t"], ["action", "working"]]))
        XCTAssertNil(words(30078, [["d", "seen:g"]]))
        XCTAssertEqual(words(9000, [["p", pk, "admin"]]), "👋 made someone an admin")
        XCTAssertEqual(words(1985, [["L", "#t"], ["l", "x", "#t"]]), "# changed the pinned topics")
        XCTAssertEqual(words(31923, [["t", "meeting"]]), "👥 set the meeting")
        XCTAssertEqual(words(31925, [["status", "declined"]]), "📅 answered can't go")
        // unknown kinds, receipts and a private group's encrypted events: never a line
        XCTAssertNil(words(4242, []))
        XCTAssertNil(words(8576, [["delivered", "100"]]))
        XCTAssertNil(words(38576, [["d", "g"], ["read", "100"]]))
        XCTAssertNil(words(8571, []))
        XCTAssertNil(words(8572, [["silent", "1"]]))
        XCTAssertNil(words(30078, [["d", "belfry:receipt:g"], ["read", "100"]]))
        XCTAssertEqual(words(30078, [["d", "belfry:web:g"]]), "⚙️ changed a setting")
        XCTAssertEqual(ChannelLog.short("a  b\n c", 80), "a b c")
        XCTAssertEqual(ChannelLog.short(String(repeating: "x", count: 100), 10), String(repeating: "x", count: 9) + "…")
    }
}

final class DirectoryTests: XCTestCase {
    func testParse() {
        let a = String(repeating: "a", count: 64), b = String(repeating: "b", count: 64), c = String(repeating: "c", count: 64)
        let d = BelfryAPI.parseDirectory(["members": [["pubkey": a, "name": "Ana", "role": "host"], ["pubkey": "bad"]],
                                          "agents": [b: a, c: "nope"], "names": [b: "Scout"]])
        XCTAssertEqual(d.count, 1)
        XCTAssertEqual(d[0].role, "host")
        XCTAssertEqual(d[0].agents.map(\.name), ["Scout"])
    }

    /// A failed signed call's Diagnostics line: the path only, never the host or a key.
    func testFailLine() throws {
        let me = try LocalSigner(secret: Keys.generateSecret())
        XCTAssertEqual(BelfryAPI.failLine(url: "https://belfry.example.org/api/v1/whois", method: "POST", cause: "network", secs: 20.04, signer: me),
                       "POST /whois: network after 20.0 s")
        XCTAssertEqual(BelfryAPI.failLine(url: "https://belfry.example.org/api/v1/me/follows", method: "GET", cause: "http 429 rate_limited", secs: 0.3, signer: nil),
                       "GET /me/follows: http 429 rate_limited after 0.3 s")
    }

    /// Kept on the device (kv `directory`) and drawn from there first: the same list comes back.
    func testCacheRoundTrip() throws {
        let a = String(repeating: "a", count: 64), b = String(repeating: "b", count: 64)
        let l = [DirMember(pubkey: a, name: "Ana", role: "host", agents: [(pubkey: b, name: "Scout")])]
        let db = try Database(path: NSTemporaryDirectory() + "belfry-test-\(UUID().uuidString).sqlite")
        db.set("directory", BelfryAPI.cacheRows(l))
        let back = BelfryAPI.fromCache(try XCTUnwrap(db.get("directory", as: [BelfryAPI.DirCacheRow].self)))
        XCTAssertEqual(back, l)
        XCTAssertEqual(back[0].agents.map(\.name), ["Scout"])
        XCTAssertTrue(BelfryAPI.fromCache([.init(p: "bad", n: "x", r: nil, a: [])]).isEmpty)
    }

    /// belfry.json `agents_run`: a conversation with one of them is not end to end.
    func testAgentsTheBelfryRuns() {
        let a = String(repeating: "a", count: 64), b = String(repeating: "b", count: 64), c = String(repeating: "c", count: 64)
        let cfg = BelfryConfig.from(domain: "example.org", document: ["agents_run": [a, "nope", 7, b], "agents_run_models": [
            a: ["model": "x/y", "model_name": "Claude Haiku", "provider": "OpenRouter"], b: ["model_name": "One\nTwo"], c: ["model_name": "Not run here"],
        ]])
        XCTAssertEqual(cfg.agentsRun, [a, b])
        XCTAssertEqual(cfg.agentsRunModels, [a: "Claude Haiku through OpenRouter"])
        let agent: (String) -> Bool = { $0 != c } // a and b are agents, c is a person
        XCTAssertEqual(cfg.reads([c, b], isAgent: agent), .belfry(agents: [b]), "one of them is enough: a group too")
        XCTAssertEqual(cfg.reads([b, c, a], isAgent: agent), .belfry(agents: [b, a]), "every one of them is named")
        XCTAssertEqual(cfg.reads([c], isAgent: agent), .theyAlone)
        let none = BelfryConfig.from(domain: "example.org", document: ["agents": [a: c]])
        XCTAssertNil(none.agentsRun)
        XCTAssertEqual(none.reads([a], isAgent: agent), .theyAlone, "a member's own agent is not run by the belfry")
        // belfry.json never read here, or read by a build that did not look: no promise with an agent
        let never = BelfryConfig.defaults(domain: "example.org")
        XCTAssertEqual(never.reads([a], isAgent: agent), .unknown)
        XCTAssertEqual(never.reads([c], isAgent: agent), .theyAlone, "between people nothing changes")
        var old = none
        old.reading = 6
        XCTAssertEqual(old.reads([c, a], isAgent: agent), .unknown)
    }

    /// Closed limits who joins, not who reads: only `private` hides a group.
    func testClosedIsNotPrivate() {
        func meta(_ id: String, _ tags: [Tag]) -> NostrEvent {
            NostrEvent(id: Crypto.sha256(Data(id.utf8)).hex, pubkey: String(repeating: "d", count: 64), createdAt: 1, kind: 39000, tags: [["d", id], ["name", id]] + tags, content: "")
        }
        let d = Derive(events: [meta("pod-open", []), meta("pod-closed", [["closed"]]), meta("pod-private", [["closed"], ["private"]])], me: String(repeating: "a", count: 64))
        XCTAssertEqual(WhoReads(d.group("pod-open")), .members)
        XCTAssertEqual(WhoReads(d.group("pod-closed")), .members)
        XCTAssertEqual(WhoReads(d.allGroups().first { $0.id == "pod-private" }), .itsPeople)
        XCTAssertEqual(WhoReads.members.sees("Garden crew", community: "Riverside"), "Every member of Riverside can see it.")
        XCTAssertEqual(WhoReads.itsPeople.sees("Garden crew", community: "Riverside"), "Everyone in Garden crew sees it.")
        XCTAssertEqual(WhoReads(d.group("pod-closed")).reads(community: "Riverside"), "Every member of Riverside can read it.")
        XCTAssertEqual(GroupAccess.allCases.map { WhoReads($0).choice(community: "Riverside") },
                       ["Every member of Riverside can read it.", "Every member of Riverside can read it.", "Only the people in it can read it."])
        XCTAssertFalse(WhoReads.members.draft("#hello", community: "Riverside").contains("only"))
    }
}
