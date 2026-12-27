import BelfryCore
import Foundation
import UIKit

// Tickets, check-in and roles in a group (SPEC 19.29, the belfry's contract of 2026-11-15):
// what the belfry says about me per event (`viewer`, kept on the phone so my ticket's QR shows
// offline), the check-in list (seeded from the stored copy and the groups key's labels, then
// `POST /events/<d>/attendees`), checking in by code or person, and `POST /group-roles`.
// The demo does all of it on the device (the groups key is the demo's own).

extension AppModel {
    /// The demo's ticket code for PK at event D (lowercase base32 of a hash, as the belfry's shape).
    static func demoTicketCode(_ d: String, _ pk: String) -> String {
        let alphabet = Array("abcdefghijklmnopqrstuvwxyz234567")
        let bytes = [UInt8](Crypto.sha256("demo-ticket:\(d):\(pk)").prefix(10))
        var out = "", buffer = 0, bits = 0
        for b in bytes {
            buffer = (buffer << 8) | Int(b)
            bits += 8
            while bits >= 5 {
                out.append(alphabet[(buffer >> (bits - 5)) & 31])
                bits -= 5
            }
        }
        return out
    }

    func ticketURL(_ e: CalEvent, code: String) -> String { "https://chat.\(config.domain)/events/\(e.link)/t/\(code)" }

    /// The pass of my ticket at E for Apple Wallet: at this belfry's own address, on a device that
    /// has Wallet; else nil, and no button.
    func walletURL(_ e: CalEvent) -> URL? {
        guard WalletPass.available, let u = viewer(e)?.walletURL.flatMap(URL.init(string:)), u.scheme == "https",
              let host = u.host, host == URL(string: config.apiBase)?.host else { return nil }
        return u
    }

    /// What I know of myself at E: the stored answer, or (demo) worked out on the device.
    func viewer(_ e: CalEvent) -> EventViewer? { eventViewers[e.d] }

    /// May I check people in at E: the belfry's word when it gave one, else the relay's roles.
    func mayCheckIn(_ e: CalEvent) -> Bool {
        if let v = viewer(e), v.at > 0, !isDemo { return v.mayCheckIn || derive.mayCheckIn(e) }
        return derive.mayCheckIn(e)
    }

    /// The stored viewer block first (offline first), then the belfry's in the background.
    func loadViewer(_ e: CalEvent) async {
        if eventViewers[e.d] == nil, let v = engine?.db.get("event-viewer:" + e.d, as: EventViewer.self) { eventViewers[e.d] = v }
        if let l = engine?.db.get("event-attendees:" + e.d, as: AttendeeList.self), attendeeLists[e.d] == nil { attendeeLists[e.d] = l }
        loadSales(e)
        if isDemo || engine?.localOnly == true { eventViewers[e.d] = demoViewer(e); return }
        guard !guestReading else { return }
        remoteEvents[e.link] = nil
        guard case .success(let a) = await remoteEvent(e.link) else { return }
        // Buy and the code field for an event read from the relay too (SPEC 19.80)
        keepSales(e, a)
        guard let m = a.me else { return }
        let v = EventViewer(m, at: .now)
        eventViewers[e.d] = v
        engine?.db.set("event-viewer:" + e.d, v)
    }

    // ---- a co-host invitation, the invitee's side (boards events/cohost-banner, -accepted) ----

    /// The invitation the banner shows: pending, not ignored on this device, not answered here.
    func cohostInvite(_ e: CalEvent) -> CohostInvite? {
        guard !cohostAccepted.contains(e.d), let i = viewer(e)?.cohostInvite else { return nil }
        return cohostIgnored.contains(i.id) ? nil : i
    }

    /// Ignore: nothing is sent; this device stops showing that invitation.
    var cohostIgnored: Set<String> { Set(UserDefaults.standard.stringArray(forKey: AppModel.perAccount("cohost-ignored")) ?? []) }
    func ignoreCohost(_ i: CohostInvite) {
        var s = cohostIgnored; s.insert(i.id)
        UserDefaults.standard.set(Array(s.suffix(200)), forKey: AppModel.perAccount("cohost-ignored"))
        objectWillChange.send()
    }

    /// Accept or decline: the belfry answers at once (Accept makes me a host on the relay), so it is
    /// a call with its error shown, not the outbox. Nil when it went through.
    func answerCohost(_ e: CalEvent, accept: Bool) async -> String? {
        if isDemo || engine?.localOnly == true {
            // the screenshot of the accepted state is taken ~6 s after launch: no pretend wait there
            if launch.screen != "cohostaccepted" { try? await Task.sleep(nanoseconds: 600_000_000) }
        } else {
            do { _ = try await api.answerCohost(d: e.d, accept: accept) } catch let x as ApiError {
                // nothing to answer any more: the banner goes, with the reason
                if x.code == "no_invite" { eventViewers[e.d]?.cohostInvite = nil; dropCohostInvite(d: e.d) }
                return x.message
            } catch { return BelfryAPI.network }
        }
        eventViewers[e.d]?.cohostInvite = nil
        if let v = eventViewers[e.d] { engine?.db.set("event-viewer:" + e.d, v) }
        dropCohostInvite(d: e.d)
        if accept {
            cohostAccepted.insert(e.d)
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            if !isDemo && engine?.localOnly != true { Task { await loadViewer(e) } }
        }
        return nil
    }

    private func demoViewer(_ e: CalEvent) -> EventViewer {
        let d = derive
        let ticket = heldTickets(e)[me]
        let code = ticket.map { _ in AppModel.demoTicketCode(e.d, me) }
        let role = d.eventRole(e, me)
        let roles = role == .attendee ? [] : [role.rawValue]
        // screenshots: the event's host invited me to co-host (cohostbanner, cohostaccepted)
        let invited = ["cohostbanner", "cohostaccepted", "cohostopen"].contains(launch.screen ?? "") && !e.hosts.contains(me)
        var v = EventViewer(ticket: ticket, ticketCode: code, ticketURL: code.map { ticketURL(e, code: $0) },
                           checkedIn: d.checkIns(e.groupId)[me], roles: roles, mayCheckIn: d.mayCheckIn(e), at: .now,
                           cohostInvite: invited ? CohostInvite(id: "demo-" + e.d, by: d.displayName(e.creator), at: .now) : nil)
        // the button on the ticket's own screens; there is no belfry behind it, so a tap says so
        if launch.screen == "ticket" {
            v.walletURL = code.map { config.apiBase + "/events/\(e.d)/t/\($0)/ticket.pkpass" }
        }
        return v
    }

    /// The check-in list: the last answer with the relay's newer check-ins laid over it, else the
    /// ticket holders the relay knows.
    func attendees(_ e: CalEvent) -> AttendeeList {
        let d = derive
        let labels = d.ticketLabels(e.groupId)
        var people: [Attendee]
        if let stored = attendeeLists[e.d] {
            people = stored.people
        } else {
            let titles = Dictionary(d.tickets(e).map { ($0.d, $0.title) }, uniquingKeysWith: { a, _ in a })
            people = heldTickets(e).map { pk, t in
                Attendee(pubkey: pk, name: d.displayName(pk), ticket: t, ticketTitle: titles[t] ?? (t.hasSuffix(":free") ? "Going" : "Ticket"),
                         rsvp: e.rsvps[pk]?.rawValue, checkedIn: nil, role: d.eventRole(e, pk) == .attendee ? "member" : d.eventRole(e, pk).rawValue)
            }
        }
        for i in people.indices {
            guard let l = labels[people[i].pubkey], l.at >= (people[i].checkedIn ?? 0) else { continue }
            people[i].checkedIn = l.on ? l.at : nil
        }
        people.sort { $0.name.lowercased() < $1.name.lowercased() }
        return AttendeeList(people: people, going: people.count, checkedIn: people.filter { $0.checkedIn != nil }.count)
    }

    /// Who holds a ticket at E: the 9000s with `ticket`, and on an event without ticket types the
    /// members whose own RSVP says going (the free ticket `<d>:free`, as the belfry counts them).
    func heldTickets(_ e: CalEvent) -> [String: String] {
        let d = derive
        var held = d.eventPeople(e).holders
        if d.tickets(e).allSatisfy(\.implicit) {
            for (pk, r) in e.rsvps where r == .accepted && held[pk] == nil { held[pk] = e.d + ":free" }
        }
        return held
    }

    /// The belfry's list (hosts, co-hosts, stewards). Returns a fixed message on failure.
    func loadAttendees(_ e: CalEvent) async -> String? {
        if isDemo || engine?.localOnly == true { return nil }
        do {
            let l = try await api.attendees(d: e.d)
            attendeeLists[e.d] = l
            engine?.db.set("event-attendees:" + e.d, l)
            return nil
        } catch let x as ApiError { return x.message } catch { return BelfryAPI.network }
    }

    /// Check someone in by their ticket's CODE or their PUBKEY, or UNDO it.
    func checkIn(_ e: CalEvent, code: String? = nil, pubkey: String? = nil, undo: Bool = false, peek: Bool = false, signUp: String? = nil) async -> Result<CheckInResult, ApiError> {
        if isDemo || engine?.localOnly == true {
            if signUp != nil { return demoSignUp(e) }
            return demoCheckIn(e, code: code, pubkey: pubkey, undo: undo, peek: peek)
        }
        do {
            let r = try await api.checkIn(d: e.d, code: code, pubkey: pubkey, undo: undo, peek: peek, signUp: signUp)
            // a question about a ticket of the parent event: nothing was recorded
            if peek || r.ask != nil { return .success(r) }
            var list = attendeeLists[e.d] ?? attendees(e)
            if let i = list.people.firstIndex(where: { $0.pubkey == r.person.pubkey }) { list.people[i] = r.person } else { list.people.append(r.person) }
            list.checkedIn = list.people.filter { $0.checkedIn != nil }.count
            attendeeLists[e.d] = list
            engine?.db.set("event-attendees:" + e.d, list)
            if r.person.pubkey == me, var v = eventViewers[e.d] { v.checkedIn = r.person.checkedIn; eventViewers[e.d] = v }
            return .success(r)
        } catch let x as ApiError { return .failure(x) } catch { return .failure(ApiError("network", 0, BelfryAPI.network)) }
    }

    /// The demo's ticket of the parent event (boards events/checkin-parent, -pass-count, -used-up).
    func demoAsk(_ screen: String, _ e: CalEvent) -> SignUpAsk? {
        guard ["eventsignup", "eventsignuppass", "eventsignupused"].contains(screen) else { return nil }
        var a = SignUpAsk(person: Attendee(pubkey: DemoApplication.noor, name: "Noor Haddad", ticket: "", ticketTitle: "", rsvp: nil, checkedIn: nil, role: "member"))
        a.eventTitle = "Mill festival"
        a.ticketTitle = screen == "eventsignup" ? "2-week pass" : "3-day pass"
        // as on the board: both extra lines
        a.full = screen == "eventsignup"; a.test = screen == "eventsignup"
        if screen != "eventsignup" {
            let day = 86400
            a.limit = 3
            a.days = [7, 6].map { SignUpAsk.Day(title: "Day", start: e.start - $0 * day) }
            if screen == "eventsignupused" { a.days.append(SignUpAsk.Day(title: "Day", start: e.start - 3 * day)); a.usedUp = true }
            a.used = a.days.count
        }
        return a
    }

    private func demoSignUp(_ e: CalEvent) -> Result<CheckInResult, ApiError> {
        let p = Attendee(pubkey: DemoApplication.noor, name: "Noor Haddad", ticket: e.d + ":volunteer", ticketTitle: "Volunteer", rsvp: "accepted", checkedIn: .now, role: "member")
        var list = attendees(e)
        list.people.append(p)
        attendeeLists[e.d] = list
        return .success(CheckInResult(person: p, already: false, signedUp: true))
    }

    private func demoCheckIn(_ e: CalEvent, code: String?, pubkey: String?, undo: Bool, peek: Bool) -> Result<CheckInResult, ApiError> {
        let list = attendees(e)
        let who = list.people.first { p in
            if let code { return AppModel.demoTicketCode(e.d, p.pubkey) == code }
            return p.pubkey == pubkey
        }
        guard var person = who else { return .failure(ApiError("no_ticket", 404, "Not a ticket for this event")) }
        if peek { return .success(CheckInResult(person: person, already: person.checkedIn != nil)) }
        let already = !undo && person.checkedIn != nil
        if !already {
            let at = Int.now
            let v = undo ? "not-checked-in" : "checked-in"
            let tags: [Tag] = [["L", Derive.ticketNS], ["l", v, Derive.ticketNS], ["p", person.pubkey], ["h", e.groupId], ["by", me]]
            if let ev = try? Demo.signer("groups").signNow(EventTemplate(kind: 1985, tags: tags, createdAt: at)) { engine?.add([ev], verify: false) }
            person.checkedIn = undo ? nil : at
        }
        return .success(CheckInResult(person: person, already: already))
    }

    /// Change PK's role in GROUP (admin / steward / member). Returns a fixed message on failure.
    func setGroupRole(_ groupId: String, _ pk: String, _ role: GroupRole) async -> String? {
        if isDemo || engine?.localOnly == true { demoGroupRole(groupId, pk, role); return nil }
        do {
            _ = try await api.setGroupRole(channel: groupId, pubkey: pk, role: role)
            await refresh()
            return nil
        } catch let x as ApiError { return x.message } catch { return BelfryAPI.network }
    }

    /// The belfry's word on a closed group I don't run (whether a steward may be appointed now).
    func loadGroupPowers(_ groupId: String) async {
        guard !isDemo, engine?.localOnly != true else { return }
        if let p = try? await api.groupPowers(channel: groupId) { groupPowers[groupId] = p }
    }

    /// "No steward left" (MOD-11): may I appoint one of its members now. The belfry's answer when
    /// it came, else what the device sees (no own steward at all).
    func mayAppoint(_ g: Channel) -> Bool {
        guard derive.stewardOutside(g), !g.archived else { return false }
        return groupPowers[g.id]?.appoint ?? derive.noStewardLeft(g)
    }

    /// Appoint PK steward of the closed group (POST /group-roles admin). Nil when it went through.
    func appointSteward(_ groupId: String, _ pk: String) async -> String? {
        if isDemo || engine?.localOnly == true {
            if let x = try? Demo.signer("groups").signNow(EventTemplate(kind: 9000, tags: [["h", groupId], ["p", pk, "admin"], ["role", "admin"], ["by", me]], createdAt: .now)) {
                engine?.add([x], verify: false)
            }
            version += 1
            return nil
        }
        do {
            _ = try await api.setGroupRole(channel: groupId, pubkey: pk, role: .admin)
            groupPowers[groupId] = nil
            await refresh()
            return nil
        } catch let x as ApiError { return x.message } catch { return BelfryAPI.network }
    }

    /// Take PK out of GROUP: my own 9001 when the relay lets me, else POST /group-roles queued
    /// through the outbox with an optimistic 9001 display so the removal is immediate and offline-first.
    func removeFromGroup(_ groupId: String, _ pk: String) async -> String? {
        guard let engine else { return "That did not work. Try again." }
        let display = Actions.decline(groupId, pubkey: pk)
        if isDemo || engine.localOnly || (derive.mayModerate(group(groupId)) && !derive.stewardOutside(group(groupId))) {
            engine.enqueue(display)
            return nil
        }
        engine.enqueueCall(HttpCall(url: config.apiBase + "/group-roles", json: ["channel": groupId, "pubkey": pk, "role": "removed"]), display: display)
        return nil
    }

    private func demoGroupRole(_ groupId: String, _ pk: String, _ role: GroupRole) {
        guard let g = group(groupId) else { return }
        let at = Int.now
        var admins = g.admins
        if role == .admin { admins.insert(pk) } else { admins.remove(pk) }
        var evs = [NostrEvent]()
        if admins != g.admins, let x = try? Demo.signer("relay").signNow(EventTemplate(kind: 39001, tags: [["d", groupId]] + admins.sorted().map { ["p", $0, "admin"] }, createdAt: at)) {
            evs.append(x)
        }
        if Channel.typeOf(groupId) == .event {
            let v = role == .steward ? "steward" : "none"
            let tags: [Tag] = [["L", Derive.groupRoleNS], ["l", v, Derive.groupRoleNS], ["p", pk], ["h", groupId], ["by", me]]
            if let x = try? Demo.signer("groups").signNow(EventTemplate(kind: 1985, tags: tags, createdAt: at)) { evs.append(x) }
        }
        engine?.add(evs, verify: false)
    }

    /// A group's name / description / picture / access (SPEC 19.29, 19.37): my own 9002 keeping
    /// every other tag when the relay lets me (its 39001, the creator, a belfry admin); else the
    /// belfry's POST /group-meta (an admin by role). Both go through the outbox: shown at once,
    /// sent in order, a final refusal marks the channel's name (`failedSettings`).
    func editGroupMeta(_ id: String, name: String? = nil, about: String? = nil, picture: String? = nil, closed: Bool? = nil, prompt: String? = nil, vouches: Int? = nil, isPrivate: Bool? = nil, tags: [String]? = nil) {
        guard let g = group(id) else { return }
        let display = Actions.groupMeta(g, name: name, about: about, picture: picture, closed: closed, prompt: prompt, vouches: vouches, isPrivate: isPrivate, tags: tags)
        if derive.mayModerate(g) || engine?.localOnly == true {
            engine?.enqueue(display)
            return
        }
        var body: [String: Any] = ["channel": id]
        if let name { body["name"] = PlaceNames.wire(id: id, name: name) }
        if let about { body["about"] = about }
        if let picture { body["picture"] = picture }
        if let closed { body["closed"] = closed || g.isPrivate }
        if let prompt { body["prompt"] = prompt }
        if let vouches { body["vouches"] = max(0, min(5, vouches)) }
        if let isPrivate { body["private"] = isPrivate || g.isPrivate } // ENC-114
        if let tags { body["tags"] = GroupTags.clean(tags) } // CH-123
        engine?.enqueueCall(HttpCall(url: config.apiBase + "/group-meta", json: body), display: display)
    }

    /// The settings changes of channel ID that failed for good (SPEC 19.37).
    func failedSettings(_ id: String) -> [OutboxItem] {
        SettingsQueue.failed(engine?.outboxItems() ?? [], channel: id)
    }

    /// "Try again" on the error mark: every failed settings change of ID goes back in the queue.
    func retrySettings(_ id: String) { for i in failedSettings(id) { engine?.retry(i.localId) } }

    /// "Discard": drops them; the channel reads what the relay has again.
    func discardSettings(_ id: String) { for i in failedSettings(id) { engine?.cancel(i.localId) } }

    /// An event address or a ticket link opened from outside: only the domain, link and code.
    func handleTicketURL(_ url: URL) -> Bool {
        guard let x = TicketScan.eventLink(url) else { return false }
        if phase == .ready && x.domain == config.domain {
            openEventTicket = x.code
            openEvent = x.link
        } else if phase == .ready {
            website = "This event is in another community."
        } else if pendingCode == nil {
            // signed out: public, for members, or nothing (boards events/members-only-join, -login)
            openEventSignedOut(domain: x.domain, link: x.link, code: x.code)
        }
        return true
    }
}
