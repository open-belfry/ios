import BelfryCore
import Foundation
import Security
import SwiftUI
import UIKit

// People and joining (SPEC 19.4, 19.5, 19.15, 19.16): guest links (join as someone new, join
// with an account, save the account), profiles (name, about, picture, username, tags, place),
// the admin switch, a member's own agents, signed-in devices, sign-out that ends the session,
// follows, drop box links. Every server error comes back as a fixed message.

private final class Flag { var on = false }

extension AppModel {
    // ---- guest links ----------------------------------------------------------------------------

    /// A guest link opened (https://chat.<domain>/join/<token>): only its domain and token are kept.
    func handle(url: URL) {
        leavePlus += 1
        if handleLive(url) { return }
        if handleTicketURL(url) { return }
        if let c = CardLink.parse(url) { openCard(PendingCard(domain: c.domain, id: c.id, confirm: CardLink.confirmToken(url))); return }
        if let a = LoginLink.parse(url) { pendingLinkSecret = LoginLink.linkSecret(url); Task { await logIn(with: a) }; return }
        if let p = ProfileLink.parse(url) { openProfileLink(p); return }
        if let d = CommunityLink.parse(url) { openCommunityLink(d); return }
        guard let (domain, token) = InviteLink.parse(url) else { return }
        pendingInvite = PendingInvite(domain: domain, token: token)
        // signed out: straight to the channel in guest mode (one loading screen, no name asked)
        if phase == .signedOut, pendingCode == nil, !inviteSignInFirst { inviteProblem = nil; openInvite(pendingInvite!) }
    }

    /// A community's QR code (its homepage, `https://chat.<domain>/`): its belfry.json read as for a
    /// typed domain, then signed out: its Welcome; an account there: that account; else Add an
    /// account at its Welcome. Nothing of the scanned text but the domain is used or shown.
    func openCommunityLink(_ domain: String) {
        Task { @MainActor in
            guard let c = try? await Discovery.fetch(domain: domain) else { showToast(NoLink.notFound); return }
            if phase == .signedOut {
                pendingWelcome = c
                return
            }
            if let a = accounts.anyIn(c.domain, names: c.ownDomains) {
                if a.slot != accounts.current { switchAccount(a.slot) }
                return
            }
            startAddingAccount()
            pendingWelcome = c
        }
    }

    /// A profile link (UI-68): the person's profile, found by their username on this belfry
    /// (NIP-05). Another belfry, or signed out: nothing opens (a toast says why).
    func openProfileLink(_ p: (domain: String, username: String)) {
        guard phase == .ready, p.domain == config.domain else {
            showToast("This profile is on \(p.domain). Open it with an account there.")
            return
        }
        if let pk = derive.profiles().first(where: { ProfileLink.username(address: $0.value.nip05, domain: config.domain) == p.username })?.key {
            openProfile = pk
            return
        }
        Task { @MainActor in
            if let pk = await Discovery.nip05(name: p.username, domain: config.domain) { openProfile = pk }
            else { showToast("No one here goes by \(p.username).") }
        }
    }

    /// Someone signed in uses a guest link: their account gets the channel (no second account).
    func joinWithAccount(_ token: String) async -> String? {
        if engine?.localOnly == true { pendingInvite = nil; joinedChannel = generalId; return nil }
        do {
            let j = try await api.joinWithAccount(token: token)
            pendingInvite = nil
            // a saved guest who used a member link: a member now (SPEC 19.43)
            if j.member && derive.maybeGuest { becameMember() }
            joinedChannel = j.channel
            await refresh()
            return nil
        } catch let e as ApiError {
            return e.message
        } catch {
            return BelfryAPI.generic
        }
    }

    /// Am I a guest whose account has no e-mail yet ("save your account").
    var unsavedGuest: Bool {
        let joins = derive.guestJoinsOf(me)
        return !guestReading && !joins.isEmpty && joins.allSatisfy(\.unsaved)
    }

    // ---- guest links I make ---------------------------------------------------------------------

    func makeGuestLink(_ channel: String, people: Int, linkDays: Int, agent: Bool = false, role: String? = nil) async -> Result<GuestLink, ApiError> {
        if engine?.localOnly == true {
            let url = "https://chat.\(config.domain)/join/demo\(agent ? "agent" : "guest")link0123456789abcd"
            return .success(GuestLink(url: url, agentURL: agent ? "https://belfry.\(config.domain)/invite/demoagentlink0123456789.md" : nil,
                                      days: agent ? 0 : 30, people: people, linkDays: linkDays, expiresAt: nil, ownAgent: agent))
        }
        do { return .success(try await api.createGuestLink(channel: channel, people: people, linkDays: linkDays, agent: agent, role: role)) }
        catch let e as ApiError { return .failure(e) }
        catch { return .failure(ApiError("network", 0, BelfryAPI.network)) }
    }

    /// A link for CHANNEL that brings in WHO (invite sheet option C, docs/roles.md).
    func makeInvite(_ channel: String, who: JoinsAs, people: Int, linkDays: Int) async -> Result<GuestLink, ApiError> {
        if engine?.localOnly == true {
            try? await Task.sleep(nanoseconds: 250_000_000)
            let kind: String
            switch who { case .guest: kind = "guest"; case .agent: kind = "agent"; case .member: kind = "member" }
            let token = "demo\(kind)\(people)x\(linkDays)" + String(repeating: "0", count: 12)
            return .success(GuestLink(url: "https://chat.\(config.domain)/join/\(token)", agentURL: "https://belfry.\(config.domain)/invite/\(token).md",
                                      days: 0, people: who.people(people), linkDays: linkDays, expiresAt: nil, ownAgent: who.isAgent))
        }
        do { return .success(try await api.createInvite(channel: channel, joinsAs: who, people: people, linkDays: linkDays)) }
        catch let e as ApiError { return .failure(e) }
        catch { return .failure(ApiError("network", 0, BelfryAPI.network)) }
    }

    /// The belfry's roles (who has which, the default), read again at most every 30 s.
    func loadRoles(force: Bool = false) async {
        if !force, let at = rolesAt, Date().timeIntervalSince(at) < 30 { return }
        rolesAt = Date()
        if engine?.localOnly == true {
            roles = RolesInfo(roles: [Role.builtins[0], Role(id: "host", label: "Host", description: "Opens the door on event days"), Role.builtins[1]],
                              defaultRole: Role.member, members: [Demo.signer("ana").pubkey: Role.admin, Demo.signer("dev").pubkey: "host"])
            return
        }
        if let r = try? await api.roles() { roles = r; engine?.db.set("roles", r) }
    }

    /// The belfry's membership settings (who invites members, how requests are accepted).
    func loadMembership() async {
        if engine?.localOnly == true { membership = MembershipSettings(admin: derive.isCommunityAdmin); return }
        if let m = try? await api.membership() { membership = m; engine?.db.set("membership", m) }
    }

    /// What the belfry has waiting for me: people asking to join (admins; members while vouching)
    /// and agents asking to join (admins). Group requests come from the relay (Derive).
    func loadRequests(force: Bool = false) async {
        if !force, let at = requestsAt, Date().timeIntervalSince(at) < 60 { return }
        requestsAt = Date()
        await loadMembership()
        let admin = derive.isCommunityAdmin
        if engine?.localOnly == true {
            if admin && !demoRequestsSeeded {
                demoRequestsSeeded = true
                // when they asked, the belfry's "2026-12-05 09:40:00" (UTC), so every row ends with its time
                let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = TimeZone(identifier: "UTC")
                f.dateFormat = "yyyy-MM-dd HH:mm:ss"
                let askedAgo = { (h: Double) in f.string(from: Date().addingTimeInterval(-h * 3600)) }
                var lou = BelfryRequest(id: 2, name: "Lou (neighbour)", motivation: "I live on Mill Street and I fix sewing machines and bikes.", created: askedAgo(4), vouches: 1, vouched: false, email: "lou@example.org")
                lou.kind = "guest"; lou.channels = ["general"]; lou.inviter = "Ana Silva"; lou.pubkey = Demo.signer("guest").pubkey; lou.since = "2026-11-15"
                var nora = BelfryRequest(id: 1, name: "Nora Lindqvist", motivation: "I run the repair café on Thursdays and would like to bring it here. <b>not bold</b>", created: askedAgo(5), vouches: 1, vouched: false, email: "nora@example.org")
                nora.vouchesBy = [Voucher(pubkey: Demo.signer("ana").pubkey, name: "Ana Silva", at: Int(Date().timeIntervalSince1970) - 3 * 3600)]
                belfryRequests = [lou, nora]
                agentRequests = [AgentRequest(id: 7, pubkey: String(repeating: "b", count: 64), name: "Scout", about: "Sorts the bug reports in #issues.", created: askedAgo(1), forMe: true)]
            }
            return
        }
        // any member sees who asks to join and vouches (web 8f0ccb8), whatever the setting
        if admin || (!derive.amGuest && derive.agentOwner(me) == nil && !derive.isAgent(me)) {
            if let p = try? await api.applications() {
                decidedApplications.subtract(p.filter(\.failed).map(\.id))
                let items = engine?.outboxItems() ?? []
                let hide = Decisions.hidden(decided: decidedApplications, items: items, path: Decisions.applications)
                let vouches = Decisions.queuedVouches(items)
                belfryRequests = p.filter { $0.failed || !hide.contains($0.id) }.map { r in vouches[r.id].map { r.vouching($0) } ?? r }
                engine?.db.set("requests", p)
            }
        } else { belfryRequests = []; engine?.db.set("requests", [BelfryRequest]()) }
        if admin {
            if let a = try? await api.agentRequests() {
                decidedAgentRequests.subtract(a.filter(\.failed).map(\.id))
                let hide = Decisions.hidden(decided: decidedAgentRequests, items: engine?.outboxItems() ?? [], path: Decisions.agentRequests)
                agentRequests = a.filter { $0.failed || !hide.contains($0.id) }
                engine?.db.set("agent-requests", a)
            }
        } else { agentRequests = []; engine?.db.set("agent-requests", [AgentRequest]()) }
    }

    /// How many things wait for me (Requests' count, also on ☰).
    var requestCount: Int {
        let admin = derive.isCommunityAdmin
        let held = { (k: String) in self.heldDecisions[k] != nil }
        return (admin ? agentRequests.filter { !held("a:\($0.id)") }.count : 0)
            + belfryRequests.filter { (admin || !$0.vouched) && !held("p:\($0.id)") }.count
            + max(0, derive.groupRequestCount() - heldDecisions.keys.filter { $0.hasPrefix("g:") }.count)
    }

    /// Accept / Decline at once (UI-71): recorded here, the row leaves the list, the call waits in
    /// the outbox (signed when sent, works offline; 5xx / no answer are tried again, 409 decided is
    /// done). Nil = queued.
    func decideApplication(_ id: Int, approve: Bool) async -> String? {
        decidedApplications.insert(id)
        belfryRequests.removeAll { $0.id == id }
        queueDecision(Decisions.applications, id: id, approve: approve)
        return nil
    }

    /// The outbox item for a decision; its display is a NIP-98 kind nobody shows.
    private func queueDecision(_ path: String, id: Int, approve: Bool) {
        guard let engine, !engine.localOnly else { return }
        engine.enqueueCall(Decisions.call(base: config.apiBase, path: path, id: id, approve: approve), display: callDisplay(path))
    }

    /// Vouch at once (UI-73): shown here, the call waits in the outbox; the list is read again
    /// when the belfry has it (it may have let them in).
    func vouchApplication(_ id: Int, on: Bool) async -> String? {
        belfryRequests = belfryRequests.map { $0.id == id ? $0.vouching(on) : $0 }
        guard let engine, !engine.localOnly else { return nil }
        engine.enqueueCall(Decisions.vouchCall(base: config.apiBase, id: id, on: on), display: callDisplay(Decisions.applications))
        return nil
    }

    /// The display of a belfry call that changes no relay event: a NIP-98 kind nobody shows.
    func callDisplay(_ path: String) -> Draft { Draft(.groups, kind: 27235, tags: [["u", config.apiBase + path], ["method", "POST"]]) }

    /// What the belfry answered for a call from the outbox: read again what it changed.
    func callDone(_ call: HttpCall) {
        let path = URL(string: call.url)?.path ?? ""
        let base = URL(string: config.apiBase)?.path ?? ""
        let rel = path.hasPrefix(base) ? String(path.dropFirst(base.count)) : path
        Task { @MainActor in
            switch rel {
            case Decisions.applications, Decisions.agentRequests: await loadRequests(force: true)
            case "/group-delete", "/meeting-guests/transfer": await refresh()
            default: if rel.hasPrefix("/events/") { await refresh() }
            }
        }
    }

    func decideAgentRequest(_ id: Int, approve: Bool) async -> String? {
        decidedAgentRequests.insert(id)
        agentRequests.removeAll { $0.id == id }
        queueDecision(Decisions.agentRequests, id: id, approve: approve)
        return nil
    }

    /// Vouch in a group, then ask Belfry to count at once.
    func vouch(_ g: Channel, _ a: Application, on: Bool) {
        engine?.enqueue(Actions.vouch(g.id, requestId: a.id, applicant: a.pubkey, on: on))
        guard engine?.localOnly != true else { return }
        let api = self.api
        Task { try? await Task.sleep(nanoseconds: 2_500_000_000); await api.checkGroupRequests(g.id) }
    }

    /// May I make member links? (belfry admins; any member when the settings say so)
    var mayInviteMembers: Bool {
        let d = derive
        return d.isCommunityAdmin || (membership.mayInviteMembers && !d.amGuest && !d.isAgent(me))
    }

    // ---- profiles -------------------------------------------------------------------------------

    /// Name and about in my kind 0 (its other fields kept), and a new picture when given.
    /// Offline-first: the avatar file is saved locally and uploaded inside the outbox when online.
    func saveProfile(name: String, about: String, picture: Data?) async -> String? {
        guard let engine else { return "Not signed in." }
        var url: String?
        var attachments = [Attachment]()
        if let picture {
            if engine.localOnly {
                url = "https://demo.belfry.sh/avatar-\(Crypto.sha256(picture).hex.prefix(16)).jpg"
            } else if let att = saveAttachment(picture, name: "avatar.jpg", mime: "image/jpeg", width: nil, height: nil) {
                attachments = [att]
                url = AppModel.attachmentsDir.appendingPathComponent(att.file).absoluteString
            } else {
                return "The picture could not be saved. Try again."
            }
            // the new picture is on this phone already: every face shows it at once, no download
            if let url, let img = UIImage(data: picture) { ImageCache.shared.put(url, img) }
        }
        let made = Actions.saveProfile(current: derive.myProfileJSON, name: name, about: about, nip05: derive.profiles()[me]?.nip05, picture: url)
        queue(made, shown: profileShown, held: derive.myProfileJSON.isEmpty ? nil : JSON.encode(derive.myProfileJSON), attachments)
        return nil
    }

    /// My address here (username@domain); the belfry changes it and its nip05 in my profile.
    func setUsername(_ username: String) async -> String? {
        let u = username.jsTrim().lowercased()
        if u.isEmpty { return "A username is 1 to 30 lowercase letters, digits, dots, dashes or underscores." }
        do {
            let was = derive.myProfileJSON
            let n = engine?.localOnly == true ? u + "@" + config.domain : try await api.setUsername(u)
            engine?.enqueue(Draft(.main, kind: 0, content: JSON.encode(was.merging(["nip05": n]) { $1 }), tags: []), over: JSON.encode(was))
            return nil
        } catch let e as ApiError { return e.message } catch { return BelfryAPI.generic }
    }

    /// Only what D changes against what the form SHOWED, on the copy HELD here: a form trims and rounds, which is
    /// nobody's change.
    private func queue(_ d: Draft, shown: String, held: String?, _ files: [Attachment] = []) {
        var d = d
        d.content = Rebase.content(base: shown, new: d.content, current: held, anyway: true) ?? d.content
        engine?.enqueue(d, attachments: files, over: held ?? "{}")
    }
    /// What the form shows of my profile, written the way a save writes it: what differs from it was changed.
    private var profileShown: String {
        derive.myProfileJSON.isEmpty ? "{}" : Actions.saveProfile(current: derive.myProfileJSON, name: realName(me), about: derive.aboutOf(me)).content
    }
    private var extrasShown: String {
        guard let held = derive.myExtrasContent, let x = derive.extras[me] else { return "{}" }
        return Actions.saveExtras(tags: x.tags, share: x.share, place: x.place, current: held).content
    }

    func saveExtras(tags: [String], share: Share, place: Place?) {
        queue(Actions.saveExtras(tags: tags, share: share, place: place, current: derive.myExtrasContent), shown: extrasShown, held: derive.myExtrasContent)
    }

    func searchPlaces(_ q: String) async -> [Place] {
        if engine?.localOnly != false { return People.demoPlaces(q) }
        return (try? await api.searchPlaces(q))?.places ?? []
    }

    func addPlace(name: String, country: String, near: String) async -> Result<Place, ApiError> {
        if engine?.localOnly != false {
            let n = People.demoPlaces.first { $0.placeId == near }
            return .success(Place(country: country, id: "b:demo", name: name, lat: n?.lat, lon: n?.lon))
        }
        do { return .success(try await api.addPlace(name: name, country: country, nearId: near)) }
        catch let e as ApiError { return .failure(e) }
        catch { return .failure(ApiError("network", 0, BelfryAPI.network)) }
    }

    /// "Admin of the belfry" (belfry admins only); belfry.json is read again after.
    func setAdmin(_ pk: String, _ on: Bool) async -> String? {
        if let reason = derive.noAdminReason(pk), on { return reason }
        if engine?.localOnly != false {
            var c = config
            if on { if !c.admins.contains(pk) { c.admins.append(pk) } } else { c.admins.removeAll { $0 == pk } }
            config = c
            version += 1
            return nil
        }
        do {
            try await api.setAdmin(pk, admin: on)
            await revalidateConfig(force: true)
            return nil
        } catch let e as ApiError { return e.message } catch { return BelfryAPI.generic }
    }

    // ---- a member's own agents ------------------------------------------------------------------

    func myAgents() async -> MyAgents? {
        if engine?.localOnly != false { return MyAgents(agents: [], limit: 1) }
        guard let a = try? await api.myAgents() else { return kept("my-agents", as: MyAgents.self) }
        keep("my-agents", a)
        return a
    }

    func setMyAgent(_ pk: String, mine: Bool) async -> String? {
        if engine?.localOnly != false {
            var c = config
            var a = c.agents
            if mine { a[pk] = me } else { a[pk] = nil }
            c.agentsMap = a
            config = c
            version += 1
            return nil
        }
        do {
            _ = try await api.setMyAgent(pk, mine: mine)
            await revalidateConfig(force: true)
            await askWhois([pk])
            return nil
        } catch let e as ApiError { return e.message } catch { return BelfryAPI.generic }
    }

    /// UI-65: rename my agent (its owner only); nil when done, else the message to show.
    func renameAgent(_ pk: String, name: String) async -> String? {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...60).contains(n.count) else { return "A name is 1 to 60 characters." }
        if engine?.localOnly != false { agentNames[pk] = n; version += 1; return nil }
        do {
            let got = try await api.renameAgent(pk, name: n)
            let back = got.agents.first { $0.pubkey == pk }?.name ?? ""
            agentNames[pk] = back.isEmpty ? n : back
            version += 1
            await revalidateConfig(force: true)
            return nil
        } catch let e as ApiError { return e.message } catch { return BelfryAPI.generic }
    }

    /// "Make it my agent": a guest agent, I am a member (not a guest or an agent), I invited it or am an admin.
    func mayMakeMine(_ pk: String) -> Bool {
        let d = derive
        guard d.agentOwner(pk) == nil, d.isAgent(pk), d.isGuest(pk), !d.isGuest(me), !d.isAgent(me) else { return false }
        return d.isCommunityAdmin || d.guestJoinsOf(pk).contains { $0.by == me }
    }

    // ---- sessions and sign-out ------------------------------------------------------------------

    func sessions() async -> Result<[SessionInfo], ApiError> {
        if engine?.localOnly != false {
            let iso = ISO8601DateFormatter()
            func at(_ days: Int) -> String { iso.string(from: Date().addingTimeInterval(TimeInterval(-days * 86400))) }
            func ago(_ s: Int) -> String { iso.string(from: Date().addingTimeInterval(TimeInterval(-s))) }
            // the demo's devices: this iPhone, Safari on the Mac (Who can read this lists them as "this" and "mac")
            let all = [SessionInfo(applicationName: "Belfry for iPhone", device: "iPhone 15 Pro", redirectOrigin: "sh.belfry.app://connect",
                                   bunkerPubkey: AppModel.demoSessionKey, createdAt: at(100), lastActivity: at(0), clientPubkey: "this", chat: true),
                       SessionInfo(applicationName: "Chat", device: "Safari on Mac", redirectOrigin: "https://chat.demo.belfry.sh",
                                   bunkerPubkey: String(repeating: "1", count: 64), createdAt: at(49), lastActivity: ago(3 * 86400 + 5000), clientPubkey: "mac", chat: true),
                       SessionInfo(applicationName: "Belfry for Android", device: nil, redirectOrigin: "sh.belfry.app://connect",
                                   bunkerPubkey: String(repeating: "2", count: 64), createdAt: at(20), lastActivity: ago(2 * 3600 + 300), chat: true)]
            return .success(all.filter { !sealed.removed.contains($0.bunkerPubkey) })
        }
        do {
            let e = engine
            let got = try await api.mySessions()
            if engine === e { takeNames(got) }
            return .success(got.sessions)
        }
        catch let e as ApiError { return .failure(e) }
        catch { return .failure(ApiError("network", 0, BelfryAPI.network)) }
    }

    /// This device's session: the bunker URL's key.
    var mySessionKey: String? { isDemo ? AppModel.demoSessionKey : session?.bunkerURL.flatMap(BunkerURL.init)?.remotePubkey }
    static let demoSessionKey = String(repeating: "0", count: 64)

    /// What my devices are called, and which keys are only my sign-ins on the website (ENC-112).
    private func takeNames(_ got: MySessions) {
        for s in got.sessions { if let pk = s.clientPubkey { freshDeviceNames[pk] = String(s.displayName.prefix(60)) } }
        if let w = got.websites {
            websitesRead = w
            let all = got.websiteKeys(known: websiteKeys)
            if all != websiteKeys { websiteKeys = all; engine?.db.set("my-website-keys", all) }
            for x in w { freshDeviceNames[x.clientPubkey] = x.name }
        }
        encEngine?.setWebsites(websiteKeys)
    }

    func endSession(_ pk: String) async -> String? {
        if engine?.localOnly != false {
            try? await Task.sleep(nanoseconds: 700_000_000)
            sealed.removed.insert(pk)
            sealed.myDevices.removeAll { !$0.this }
            return nil
        }
        // one of my devices leaves its roster too (sealed.md 5.6): the letterbox changes
        if let se = sealedEngine, se.mine == .inside, let client = (try? await api.sessions())?.first(where: { $0.bunkerPubkey == pk })?.clientPubkey {
            return await se.remove(client) ? nil : BelfryAPI.generic
        }
        do { try await api.revokeSession(pk); return nil } catch let e as ApiError { return e.message } catch { return BelfryAPI.generic }
    }

    /// Sign out: end this device's session on the belfry (best effort, 3 s), then wipe the phone.
    func signOutEverywhere() async {
        await removePushDevice()
        if let s = session, !s.demo, let pk = mySessionKey {
            let api = self.api
            let f = Flag()
            Task { try? await api.revokeSession(pk); await MainActor.run { f.on = true } }
            var waited = 0
            while !f.on && waited < 30 {
                try? await Task.sleep(nanoseconds: 100_000_000)
                waited += 1
            }
        }
        signOut()
    }

    // ---- follows (e-mails of a channel's announcements) -----------------------------------------

    func cachedFollow(_ channel: String) -> String? {
        if engine?.localOnly != false { return demoFollows[channel] }
        return engine?.db.get("follows", as: [String: String].self)?[channel]
    }

    func follow(_ channel: String) async -> String? {
        if engine?.localOnly != false { return demoFollows[channel] }
        let e = engine
        if let got = try? await api.follows() {
            if self.engine === e { e?.db.set("follows", got.byChannel) }
            return got.byChannel[channel]
        }
        return cachedFollow(channel)
    }

    /// CHOICE: asap | weekly | monthly | stop. Returns the frequency now in force (nil: not following) or an error.
    func setFollow(_ channel: String, _ choice: String) async -> Result<String?, ApiError> {
        if engine?.localOnly != false {
            demoFollows[channel] = choice == "stop" ? nil : choice
            return .success(demoFollows[channel])
        }
        let e = engine
        do {
            let f = try await api.setFollow(channel: channel, choice: choice)
            if self.engine === e, let db = e?.db {
                var map = db.get("follows", as: [String: String].self) ?? [:]
                map[channel] = f
                db.set("follows", map)
            }
            return .success(f)
        }
        catch let e as ApiError { return .failure(e) }
        catch { return .failure(ApiError("network", 0, BelfryAPI.network)) }
    }

    // ---- drop box links -------------------------------------------------------------------------

    @discardableResult
    func createDropLink(_ group: String, days: Int, login: Bool) -> String {
        let (token, d) = Actions.createDropLink(group, days: days, login: login, now: .now)
        engine?.enqueue(d)
        return token
    }

    func endDropLink(_ l: DropLink) { engine?.enqueue(Actions.endDropLink(l)) }
}

/// A guest link waiting to be used (kept through sign-in; only its domain and token).
struct PendingInvite: Codable, Equatable, Identifiable {
    let domain: String
    let token: String
    var id: String { token }
}

extension Keychain {
    static func setString(_ value: String, _ account: String) {
        removeString(account)
        let q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service + ".keys",
            kSecAttrAccount as String: account,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
            kSecValueData as String: Data(value.utf8),
        ]
        SecItemAdd(q as CFDictionary, nil)
    }

    static func string(_ account: String) -> String? {
        let q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service + ".keys",
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func removeString(_ account: String) {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service + ".keys", kSecAttrAccount as String: account]
        SecItemDelete(q as CFDictionary)
    }
}

enum Images {
    /// A picture as JPEG, at most MAX pixels on its longer side.
    static func jpeg(_ data: Data, max: CGFloat) -> Data? {
        guard let img = UIImage(data: data) else { return nil }
        let w = img.size.width * img.scale, h = img.size.height * img.scale
        let k = min(1, max / Swift.max(w, h))
        let size = CGSize(width: (w * k).rounded(), height: (h * k).rounded())
        let fmt = UIGraphicsImageRendererFormat()
        fmt.scale = 1
        let out = UIGraphicsImageRenderer(size: size, format: fmt).image { _ in img.draw(in: CGRect(origin: .zero, size: size)) }
        return out.jpegData(compressionQuality: 0.85)
    }
}
