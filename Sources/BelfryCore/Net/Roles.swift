import Foundation

// Roles, member links and the belfry's membership settings (collective-belfry docs/roles.md,
// docs/membership.md, docs/guests.md; web src/core/roles.ts, invite.ts, requests.ts). Errors are
// fixed words per code, never the server's text.

public struct Role: Hashable, Sendable, Identifiable, Codable {
    public let id: String
    public var label: String
    public var description: String
    public var builtin: Bool
    public var powers: Bool
    public var isDefault: Bool
    public init(id: String, label: String, description: String = "", builtin: Bool = false, powers: Bool = false, isDefault: Bool = false) {
        self.id = id; self.label = label; self.description = description; self.builtin = builtin; self.powers = powers; self.isDefault = isDefault
    }

    public static let member = "member"
    public static let admin = "admin"
    /// What a belfry without the roles API answers (the two built-ins).
    public static let builtins = [
        Role(id: member, label: "Member", description: "Joins any open channel, invites guests, votes.", builtin: true, isDefault: true),
        Role(id: admin, label: "Steward", description: "Runs the belfry: settings, roles, the charter.", builtin: true, powers: true),
    ]
}

public struct RolesInfo: Hashable, Sendable, Codable {
    public var roles: [Role]
    public var defaultRole: String
    /// member key → role id (every member; guests and agents have none)
    public var members: [String: String]
    public init(roles: [Role] = Role.builtins, defaultRole: String = Role.member, members: [String: String] = [:]) {
        self.roles = roles; self.defaultRole = defaultRole; self.members = members
    }
    public func role(_ id: String?) -> Role? { id.flatMap { i in roles.first { $0.id == i } } }
    /// The label to show next to a member (nil = no role to show: a guest, an agent, or plain Member).
    public func label(of pubkey: String) -> String? {
        guard let id = members[pubkey], id != Role.member, let r = role(id) else { return nil }
        return r.label
    }

    /// `GET /roles`, cleaned (ids and labels as strings, the built-ins always there, member first,
    /// admin last).
    public static func parse(_ b: [String: Any]) -> RolesInfo {
        var list = [Role]()
        for o in b["roles"] as? [[String: Any]] ?? [] {
            guard let id = o["id"] as? String, !id.isEmpty, let label = o["label"] as? String, !label.isEmpty,
                  !list.contains(where: { $0.id == id }) else { continue }
            // the built-in admin reads Steward (Steward · Member · Guest), whatever the belfry calls it
            let shown = id == Role.admin && label.lowercased() == "admin" ? "Steward" : label
            list.append(Role(id: id, label: shown.sliceUnits(40), description: (o["description"] as? String ?? "").sliceUnits(200),
                             builtin: o["builtin"] as? Bool ?? (id == Role.member || id == Role.admin),
                             powers: o["powers"] as? Bool ?? (id == Role.admin), isDefault: o["default"] as? Bool ?? false))
        }
        for r in Role.builtins where !list.contains(where: { $0.id == r.id }) { list.append(r) }
        let member = list.filter { $0.id == Role.member }, admin = list.filter { $0.id == Role.admin }
        list = member + list.filter { $0.id != Role.member && $0.id != Role.admin } + admin
        var def = b["default"] as? String ?? Role.member
        if !list.contains(where: { $0.id == def }) || def == Role.admin { def = Role.member }
        for i in list.indices { list[i].isDefault = list[i].id == def }
        var members = [String: String]()
        for (k, v) in b["members"] as? [String: Any] ?? [:] { if isHex64(k), let r = v as? String { members[k] = r } }
        return RolesInfo(roles: list, defaultRole: def, members: members)
    }
}

/// Membership settings (`GET /membership`).
public struct MembershipSettings: Hashable, Sendable, Codable {
    /// admins | members
    public var invite: String
    /// admins | vouches
    public var accept: String
    public var vouches: Int
    public var mayInviteMembers: Bool
    public var admin: Bool
    public init(invite: String = "admins", accept: String = "admins", vouches: Int = 2, mayInviteMembers: Bool = false, admin: Bool = false) {
        self.invite = invite; self.accept = accept; self.vouches = vouches; self.mayInviteMembers = mayInviteMembers; self.admin = admin
    }
    public static func parse(_ b: [String: Any]) -> MembershipSettings {
        MembershipSettings(invite: b["invite"] as? String == "members" ? "members" : "admins",
                           accept: b["accept"] as? String == "vouches" ? "vouches" : "admins",
                           vouches: max(1, min(5, (b["vouches"] as? NSNumber)?.intValue ?? 2)),
                           mayInviteMembers: b["may_invite_members"] as? Bool ?? false, admin: b["admin"] as? Bool ?? false)
    }
}

/// Who a link brings in (the invite sheet's "Joins as").
public enum JoinsAs: Hashable, Sendable {
    /// a guest of the channel for 1, 7 or 30 days
    case guest(days: Int)
    /// my own agent
    case agent
    /// a member of the belfry with a role, for a month, a year or for good
    case member(role: String, membership: String)

    public static let memberships = ["month", "year", "permanent"]

    /// "Guest for a day" / "My own agent" / "<Role> · one year", and the line under it.
    public func line(channel: String, community: String, roles: RolesInfo) -> (String, String) {
        switch self {
        case .guest(let d): return ("Guest for \(JoinsAs.daysWord(d))", "\(channel) only, for \(JoinsAs.daysWord(d))")
        case .agent: return ("My own agent", "Your AI agent: a member for as long as you are one")
        case .member(let r, let m):
            return ("\(roles.role(r)?.label ?? "Member") · \(JoinsAs.membershipWord(m))", "A member of \(community), starting in \(channel)")
        }
    }

    public static func daysWord(_ d: Int) -> String { d == 7 ? "a week" : d == 30 ? "a month" : "a day" }
    public static func membershipWord(_ m: String) -> String { m == "month" ? "one month" : m == "year" ? "one year" : "permanent" }

    /// An agent's or an admin's link is for one person, whatever "Link" says.
    public func people(_ asked: Int) -> Int {
        switch self {
        case .agent: return 1
        case .member(let r, _) where r == Role.admin: return 1
        default: return asked == 50 ? 50 : 1
        }
    }

    /// The body of `POST /channel-invites` (web makeInviteLink).
    public func body(channel: String, people: Int, linkDays: Int) -> [String: Any] {
        var b: [String: Any] = ["channel": channel, "people": self.people(people), "link_days": [1, 7, 30].contains(linkDays) ? linkDays : 1]
        switch self {
        case .guest(let d): b["guest_days"] = [1, 7, 30].contains(d) ? d : 1
        case .agent: b["agent"] = true
        case .member(let r, let m):
            b["as"] = "member"; b["role"] = r; b["membership"] = JoinsAs.memberships.contains(m) ? m : "permanent"
        }
        return b
    }

    public var isAgent: Bool { if case .agent = self { return true }; return false }
}

public extension BelfryAPI {
    static let roleErrors = [
        "not_admin": "Only admins of the belfry can do this.",
        "not_here": "Only people of this belfry can see its roles.",
        "unknown_role": "That role doesn’t exist any more.",
        "invalid": "A label of 1 to 40 characters; a description of up to 200.",
        "taken": "There is a role with that label already.",
        "builtin": "Member and Admin are built in: they can’t be deleted.",
        "admin_default": "Admin can’t be the default role.",
        "not_member": "Only members have a role.",
        "guest_not_saved": "This guest has no e-mail yet. Once they save their account, you can make them a member.",
        "agent": "An agent has no role.",
        "last_admin": "A belfry needs at least one admin.",
        "too_many": "A belfry has at most 50 roles.",
        "unsupported": "This belfry can’t keep roles yet.",
    ]
    static let linkErrors = [
        "not_admin": "Only admins of the belfry invite members.",
        "not_allowed": "You can’t invite people to this channel.",
        "guest": "Guests can’t invite.",
        "agent": "Agents can’t invite.",
        "unknown_role": "That role doesn’t exist any more. Pick another.",
        "limit": "You have your agent already.",
        "unsupported": "This belfry does not take guests.",
        "no_channel": "This channel is not known to the belfry yet.",
        "invalid": "The link could not be made. Try again.",
    ]

    /// `POST /channel-invites` for WHO (a guest, my agent, a member with a role).
    func createInvite(channel: String, joinsAs who: JoinsAs, people: Int, linkDays: Int) async throws -> GuestLink {
        let a = try await signed(config.channelInvites, method: "POST", json: who.body(channel: channel, people: people, linkDays: linkDays))
        guard a.ok, let b = a.body, let url = b["url"] as? String, url.hasPrefix("https://") else {
            throw BelfryAPI.fail(a, BelfryAPI.linkErrors, "The link could not be made. Try again.")
        }
        return GuestLink(url: url, agentURL: (b["agent_url"] as? String).flatMap { $0.hasPrefix("https://") ? $0 : nil },
                         days: BelfryAPI.int(b["days"]) ?? 0, people: BelfryAPI.int(b["people"]) ?? who.people(people),
                         linkDays: BelfryAPI.int(b["link_days"]) ?? linkDays, expiresAt: b["expires_at"] as? String,
                         ownAgent: BelfryAPI.bool(b["own_agent"]) ?? who.isAgent)
    }

    /// `GET /roles`. An older belfry (404) answers the two built-ins.
    func roles() async throws -> RolesInfo {
        let a = try await signed(base + "/roles")
        if a.status == 404 && a.error.isEmpty { return RolesInfo() }
        guard a.ok, let b = a.body else { throw BelfryAPI.fail(a, BelfryAPI.roleErrors, "Could not read the roles. Try again.") }
        return RolesInfo.parse(b)
    }

    /// `POST /roles` (new) or `/roles/<id>` (change). Returns the roles after.
    func saveRole(id: String?, label: String, description: String, makeDefault: Bool?) async throws -> RolesInfo {
        var body: [String: Any] = ["label": label, "description": description]
        if let makeDefault { body["default"] = makeDefault }
        let path = id.map { "/roles/" + MailThreads.encodeURIComponent($0) } ?? "/roles"
        let a = try await signed(base + path, method: "POST", json: body)
        guard a.ok, let b = a.body else { throw BelfryAPI.fail(a, BelfryAPI.roleErrors, "That did not work. Try again.") }
        return RolesInfo.parse(b)
    }

    func deleteRole(_ id: String) async throws -> RolesInfo {
        let a = try await signed(base + "/roles/" + MailThreads.encodeURIComponent(id) + "/delete", method: "POST", json: [:])
        guard a.ok, let b = a.body else { throw BelfryAPI.fail(a, BelfryAPI.roleErrors, "That did not work. Try again.") }
        return RolesInfo.parse(b)
    }

    /// `POST /member-roles`: a member's role (a saved guest becomes a member with it).
    func setMemberRole(_ pubkey: String, role: String) async throws {
        let a = try await signed(base + "/member-roles", method: "POST", json: ["pubkey": pubkey, "role": role])
        guard a.ok else { throw BelfryAPI.fail(a, BelfryAPI.roleErrors, "That did not work. Try again.") }
    }

    /// `GET /membership`. An older belfry (404): the defaults.
    func membership() async throws -> MembershipSettings {
        let a = try await signed(base + "/membership")
        if a.status == 404 && a.error.isEmpty { return MembershipSettings() }
        guard a.ok, let b = a.body else { throw BelfryAPI.fail(a, BelfryAPI.roleErrors, "Could not read the membership settings.") }
        return MembershipSettings.parse(b)
    }

    func setMembership(invite: String? = nil, accept: String? = nil, vouches: Int? = nil) async throws -> MembershipSettings {
        var body = [String: Any]()
        if let invite { body["invite"] = invite }
        if let accept { body["accept"] = accept }
        if let vouches { body["vouches"] = vouches }
        let a = try await signed(base + "/membership", method: "POST", json: body)
        guard a.ok, let b = a.body else { throw BelfryAPI.fail(a, BelfryAPI.roleErrors, "That did not work. Try again.") }
        return MembershipSettings.parse(b)
    }
}

// ---- requests to join the belfry, agents asking to join (docs/membership.md, docs/agents.md) ---

/// One vouch on a request to join (ONB-84): who, their name as the belfry knows it, when (unix
/// seconds; 0 = before the belfry kept the time).
public struct Voucher: Hashable, Sendable, Codable {
    public let pubkey: String
    public let name: String
    public let at: Int
    public init(pubkey: String, name: String, at: Int) { self.pubkey = pubkey; self.name = name; self.at = at }
}

public struct BelfryRequest: Hashable, Sendable, Identifiable, Codable {
    public let id: Int
    public let name: String
    public let motivation: String
    public let created: String
    public var vouches: Int
    public var vouched: Bool
    public let email: String?
    /// A guest asking from inside (guestapply.py): `kind` guest, their channels, who invited them
    /// (a name), their key and their first guest day.
    public var kind = ""
    public var channels: [String] = []
    public var inviter = ""
    public var pubkey: String?
    public var since = ""
    /// The username they asked for (after the acceptance, the one they got); "" when none.
    public var username = ""
    /// The address was proven by a code (the web's way in).
    public var verified = false
    /// The work behind an earlier decision failed five times (SRV-67): it waits again, with a mark.
    public var failed = false
    /// Who vouched and when (POST /applications `vouches_by`, ONB-84; nil from an older belfry or
    /// a list kept before it said).
    public var vouchesBy: [Voucher]?
    /// The request's message in `joining` (docs/join-requests.md §5 `event`, ONB-85); nil for a
    /// request made before, or an old form's.
    public var event: String?

    /// With my vouch ON (or taken back): the count follows when my vouch changes.
    public func vouching(_ on: Bool) -> BelfryRequest {
        guard on != vouched else { return self }
        var r = self
        r.vouched = on
        r.vouches = max(0, vouches + (on ? 1 : -1))
        return r
    }

    /// The same, with ME in (or out of) who vouched, at AT.
    public func vouching(_ on: Bool, me: String, at: Int) -> BelfryRequest {
        var r = vouching(on)
        var by = (vouchesBy ?? []).filter { $0.pubkey != me }
        if on { by.append(Voucher(pubkey: me, name: "", at: at)) }
        r.vouchesBy = by
        return r
    }

    /// "@lina · lina.moreau@example.org": how a steward reads who asks (board home/members-request-name).
    public func whoLine(showEmail: Bool) -> String {
        [username.isEmpty ? nil : "@" + username, showEmail ? email.flatMap { $0.isEmpty ? nil : $0 } : nil].compactMap { $0 }.joined(separator: " · ")
    }
    public init(id: Int, name: String, motivation: String, created: String, vouches: Int, vouched: Bool, email: String?) {
        self.id = id; self.name = name; self.motivation = motivation; self.created = created; self.vouches = vouches; self.vouched = vouched; self.email = email
    }
    public var isGuest: Bool { kind == "guest" }
}

public struct AgentRequest: Hashable, Sendable, Identifiable, Codable {
    public let id: Int
    public let pubkey: String
    public let name: String
    public let about: String
    public let created: String
    public let forMe: Bool
    /// The work behind an earlier decision failed five times (SRV-67).
    public var failed = false
    public init(id: Int, pubkey: String, name: String, about: String, created: String, forMe: Bool) {
        self.id = id; self.pubkey = pubkey; self.name = name; self.about = about; self.created = created; self.forMe = forMe
    }
}

public extension BelfryAPI {
    static let requestErrors = [
        "not_admin": "Only admins of the belfry can do this.",
        "not_here": "Only members of the belfry can do this.",
        "not_vouching": "Requests here are accepted by the admins.",
        "not_found": "This request is gone.",
        "decided": "Someone answered this request already.",
        "invalid": "That did not work. Try again.",
        "unsupported": "This belfry can’t keep requests yet.",
        "limit": "You have as many agents as you can have.",
    ]

    static func parseRequests(_ x: Any?) -> [BelfryRequest] {
        (x as? [[String: Any]] ?? []).compactMap { r in
            guard let id = int(r["id"]) else { return nil }
            var b = BelfryRequest(id: id, name: (r["name"] as? String ?? "").sliceUnits(100), motivation: (r["motivation"] as? String ?? "").sliceUnits(2000),
                                  created: r["created"] as? String ?? "", vouches: int(r["vouches"]) ?? 0, vouched: r["vouched"] as? Bool ?? false,
                                  email: r["email"] as? String)
            b.kind = r["kind"] as? String ?? ""
            b.channels = (r["channels"] as? [Any] ?? []).compactMap { $0 as? String }
            b.inviter = (r["inviter"] as? String ?? "").sliceUnits(100)
            b.pubkey = (r["pubkey"] as? String).flatMap { isHex64($0) ? $0 : nil }
            b.since = r["since"] as? String ?? ""
            b.username = (r["username"] as? String).flatMap { LoginLink.isUsername($0) ? $0 : nil } ?? ""
            b.verified = r["verified"] as? Bool ?? false
            b.failed = r["failed"] as? Bool ?? false
            b.event = (r["event"] as? String).flatMap { isHex64($0) ? $0 : nil }
            if let by = r["vouches_by"] as? [[String: Any]] {
                b.vouchesBy = by.compactMap { v in
                    guard let pk = v["pubkey"] as? String, isHex64(pk) else { return nil }
                    let at = int(v["at"]) ?? 0
                    return Voucher(pubkey: pk, name: (v["name"] as? String ?? "").sliceUnits(100), at: at > 0 ? at : 0)
                }
            }
            return b
        }
    }

    static func parseAgentRequests(_ x: Any?) -> [AgentRequest] {
        (x as? [[String: Any]] ?? []).compactMap { r in
            guard let id = int(r["id"]), let pk = r["pubkey"] as? String, isHex64(pk) else { return nil }
            var a = AgentRequest(id: id, pubkey: pk, name: (r["name"] as? String ?? "").sliceUnits(100), about: (r["about"] as? String ?? "").sliceUnits(500),
                                 created: r["created"] as? String ?? "", forMe: r["for_me"] as? Bool ?? false)
            a.failed = r["failed"] as? Bool ?? false
            return a
        }
    }

    private func requestsCall(_ path: String, _ body: [String: Any]) async throws -> [String: Any] {
        let a = try await signed(base + path, method: "POST", json: body)
        guard a.ok, let b = a.body else { throw BelfryAPI.fail(a, BelfryAPI.requestErrors, "That did not work. Try again.") }
        return b
    }

    /// People asking to join the belfry (admins; members while it accepts by vouches).
    func applications() async throws -> [BelfryRequest] { BelfryAPI.parseRequests(try await requestsCall("/applications", ["list": true])["applications"]) }
    func decideApplication(_ id: Int, approve: Bool) async throws { _ = try await requestsCall("/applications", ["decide": id, "approve": approve]) }
    /// Vouch (or take it back); true when they got in by it.
    func vouchApplication(_ id: Int, on: Bool) async throws -> Bool { try await requestsCall("/applications", ["vouch": id, "on": on])["accepted"] as? Bool ?? false }
    /// Agents asking to join (belfry admins).
    func agentRequests() async throws -> [AgentRequest] { BelfryAPI.parseAgentRequests(try await requestsCall("/agent-requests", ["list": true])["requests"]) }
    func decideAgentRequest(_ id: Int, approve: Bool) async throws { _ = try await requestsCall("/agent-requests", ["decide": id, "approve": approve]) }
    static let groupRequestErrors = [
        "not_allowed": "Only this channel’s admins can answer its requests.",
        "no_request": "This request is no longer open.",
        "archived": "This channel is archived.",
        "event": "An event’s requests are answered on the event.",
        "invalid": "That did not work. Try again.",
        "relay": "The belfry could not reach its relay. Try again.",
    ]

    /// What the belfry did with a request to a closed channel or group.
    enum GroupDecision: Equatable, Sendable { case approved, declined, already }

    /// Answer someone's request to join a closed channel or group through the belfry
    /// (docs/membership.md: `POST /group-requests/decide`), as any admin of it: on the relay's
    /// list, its creator, by role, or a belfry admin. `unsupported`: an older belfry.
    func decideGroupRequest(channel: String, pubkey: String, approve: Bool) async throws -> GroupDecision {
        let a = try await signed(base + "/group-requests/decide", method: "POST",
                                 json: ["channel": channel, "pubkey": pubkey, "action": approve ? "approve" : "decline"])
        if a.status == 404 || a.status == 405, a.error.isEmpty { throw ApiError("unsupported", a.status, BelfryAPI.generic) }
        guard a.ok, let b = a.body else { throw BelfryAPI.fail(a, BelfryAPI.groupRequestErrors, "That did not work. Try again.") }
        if b["already"] as? Bool == true { return .already }
        return b["declined"] as? Bool == true ? .declined : .approved
    }

    /// Ask Belfry to count a group's vouches at once (it also does every few minutes).
    func checkGroupRequests(_ channel: String) async { _ = try? await signed(base + "/group-requests/check", method: "POST", json: ["channel": channel]) }
}

// ---- branding (web src/core/branding.ts; Android SPEC 19.21) ----------------------------------

public extension BelfryAPI {
    static let brandingErrors = [
        "not_admin": "Only admins of the belfry can change its look.",
        "invalid": "A logo or cover must be an https address; colours like #1e40af.",
        "no_key": "This belfry has no key of its own yet.",
    ]

    /// The branding as the belfry has it now (`GET /branding`, no auth).
    func branding() async throws -> Branding {
        let a = try await plain(base + "/branding")
        guard a.ok, let b = a.body else { throw BelfryAPI.fail(a, BelfryAPI.brandingErrors, "Could not read the branding.") }
        return Branding.clean(b)
    }

    /// An admin changes any of the fields ("" clears one); answers them as saved.
    func saveBranding(_ change: [String: String]) async throws -> Branding {
        let a = try await signed(base + "/branding", method: "POST", json: change)
        guard a.ok, let b = a.body else { throw BelfryAPI.fail(a, BelfryAPI.brandingErrors, "The branding could not be saved just now.") }
        return Branding.clean(b)
    }
}


// ---- the members directory (whois {"directory": true}; web Directory.tsx, 8f0ccb8) -------------

public struct DirMember: Hashable, Sendable, Identifiable {
    public let pubkey: String
    public let name: String
    public let role: String?
    public let agents: [(pubkey: String, name: String)]
    public var id: String { pubkey }
    public init(pubkey: String, name: String, role: String?, agents: [(pubkey: String, name: String)]) {
        self.pubkey = pubkey; self.name = name; self.role = role; self.agents = agents
    }
    public static func == (a: DirMember, b: DirMember) -> Bool { a.pubkey == b.pubkey && a.name == b.name && a.role == b.role && a.agents.map(\.pubkey) == b.agents.map(\.pubkey) }
    public func hash(into h: inout Hasher) { h.combine(pubkey) }
}

public extension BelfryAPI {
    static func parseDirectory(_ b: [String: Any]) -> [DirMember] {
        let agents = b["agents"] as? [String: Any] ?? [:]
        let names = b["names"] as? [String: Any] ?? [:]
        return (b["members"] as? [[String: Any]] ?? []).compactMap { m in
            guard let pk = m["pubkey"] as? String, isHex64(pk) else { return nil }
            let mine = agents.compactMap { a, o -> (String, String)? in
                guard isHex64(a), o as? String == pk else { return nil }
                return (a, ((names[a] as? String) ?? "").sliceUnits(100))
            }.sorted { $0.0 < $1.0 }
            return DirMember(pubkey: pk, name: ((m["name"] as? String) ?? "").sliceUnits(100), role: m["role"] as? String, agents: mine.map { (pubkey: $0.0, name: $0.1) })
        }
    }

    /// The directory as stored on the device (kv `directory`): drawn at once when Members opens,
    /// replaced by each answer (Xavier, 2026-12-01: "it should always load from local storage").
    struct DirCacheRow: Codable, Equatable { let p: String; let n: String; let r: String?; let a: [[String]] }

    static func cacheRows(_ l: [DirMember]) -> [DirCacheRow] {
        l.map { DirCacheRow(p: $0.pubkey, n: $0.name, r: $0.role, a: $0.agents.map { [$0.pubkey, $0.name] }) }
    }

    static func fromCache(_ rows: [DirCacheRow]) -> [DirMember] {
        rows.compactMap { r in
            guard isHex64(r.p) else { return nil }
            return DirMember(pubkey: r.p, name: r.n.sliceUnits(100), role: r.r,
                             agents: r.a.compactMap { $0.count == 2 && isHex64($0[0]) ? (pubkey: $0[0], name: $0[1].sliceUnits(100)) : nil })
        }
    }

    /// Every member of the belfry, their own agents under them (members only).
    func directory() async throws -> [DirMember] {
        let a = try await signed(base + "/whois", method: "POST", json: ["directory": true])
        // a 200 whose body is not a JSON object is its own case (Diagnostics tells it apart)
        if a.ok, a.body == nil { throw ApiError("decode", a.status, "The list could not be loaded.") } // its line: "not JSON"
        guard a.ok, let b = a.body else { throw BelfryAPI.fail(a, BelfryAPI.whoisErrors, "The list could not be loaded.") }
        return BelfryAPI.parseDirectory(b)
    }
}

// ---- a channel's "Forward e-mails" (collective-belfry docs/mail.md "Forwarding") ----------------

/// A channel's forward: the belfry's own setting, never an event (every member would read the address).
public struct MailForward: Hashable, Sendable, Codable {
    public let address: String
    /// False: waiting for the outside address to confirm; nothing is forwarded yet.
    public let on: Bool
    public let sameDomainSkipped: Bool

    /// From the answer `{"forward": {…} | null}`.
    public static func parse(_ b: [String: Any]?) -> MailForward? {
        guard let f = b?["forward"] as? [String: Any], let a = f["address"] as? String, a.contains("@"), a.count <= 200,
              !a.contains(where: { $0.isWhitespace || $0 == "<" || $0 == ">" }) else { return nil }
        return MailForward(address: a, on: f["state"] as? String == "on", sameDomainSkipped: f["same_domain_skipped"] as? Bool ?? false)
    }

    /// The row's second line: "Off", "Waiting for x to confirm", or the address.
    public static func line(_ f: MailForward?) -> String {
        guard let f else { return "Off" }
        return f.on ? f.address : "Waiting for \(f.address) to confirm"
    }
}

public extension BelfryAPI {
    static let mailForwardErrors = [
        "not_allowed": "Only the channel’s admins can change this.",
        "unknown_channel": "This channel doesn’t exist on the belfry.",
        "invalid": "That is not an e-mail address.",
        "own_domain": "Forward to an address outside this belfry.",
        "archived": "This channel is archived. Unarchive it first.",
        "not_pending": "Nothing is waiting for a confirmation.",
        "too_many": "Three confirmation e-mails were sent this hour. Try again later.",
        "no_mail": "This belfry can’t send e-mail yet: set up its mail provider first.",
        "unsupported": "This belfry can’t forward e-mails yet.",
    ]

    private func mailForwardCall(_ body: [String: Any]) async throws -> MailForward? {
        let a = try await signed(base + "/mail-forward", method: "POST", json: body)
        if a.status == 404 || a.status == 405, a.error.isEmpty { throw ApiError("unsupported", a.status, BelfryAPI.mailForwardErrors["unsupported"]!) }
        guard a.ok else { throw BelfryAPI.fail(a, BelfryAPI.mailForwardErrors, "That did not work. Try again.") }
        return MailForward.parse(a.body)
    }

    /// The channel's forward as it is now (nil: off).
    func mailForward(channel: String) async throws -> MailForward? { try await mailForwardCall(["channel": channel]) }
    /// Set it (state pending: a confirmation e-mail goes out) or, with nil, turn it off.
    func setMailForward(channel: String, address: String?) async throws -> MailForward? {
        try await mailForwardCall(["channel": channel, "address": address.map { $0 as Any } ?? NSNull()])
    }
    /// Send the confirmation e-mail again.
    func resendMailForward(channel: String) async throws -> MailForward? { try await mailForwardCall(["channel": channel, "resend": true]) }
}

// ---- a channel's e-mail address (collective-belfry docs/mail.md "A channel's address") ------------

/// The address a channel is written to and answers from: the belfry's word, never worked out on
/// the device when the belfry answers.
public struct MailAlias: Hashable, Sendable, Codable {
    public let channel: String
    /// The part before the @.
    public let alias: String
    public let address: String
    /// Somebody chose it (false: the automatic one).
    public let custom: Bool
    /// I may change it (the belfry's admins).
    public let maySet: Bool
    /// CH-128: is the channel reachable by e-mail; nil when the belfry's answer does not say
    /// (an older belfry: the settings as before).
    public let on: Bool?
    /// I may turn it on or off (never an agent).
    public let mayTurn: Bool?

    public init(channel: String, alias: String, address: String, custom: Bool, maySet: Bool, on: Bool? = nil, mayTurn: Bool? = nil) {
        self.channel = channel; self.alias = alias; self.address = address; self.custom = custom; self.maySet = maySet
        self.on = on; self.mayTurn = mayTurn
    }

    /// An answer without a good address is nothing, unless it says the channel is off (then the
    /// address may be missing: it is hidden anyway).
    public static func parse(_ b: [String: Any]?) -> MailAlias? {
        guard let b else { return nil }
        let on = b["on"] as? Bool
        var address = b["address"] as? String ?? ""
        let good = address.contains("@") && address.count <= 200 && !address.contains(where: { $0.isWhitespace || $0 == "<" || $0 == ">" })
        guard good || on == false else { return nil }
        if !good { address = "" }
        let alias = (b["alias"] as? String) ?? String(address.split(separator: "@").first ?? "")
        return MailAlias(channel: b["channel"] as? String ?? "", alias: alias, address: address,
                         custom: b["custom"] as? Bool ?? false, maySet: b["may_set"] as? Bool ?? false,
                         on: on, mayTurn: on == nil ? nil : (b["may_turn"] as? Bool ?? false))
    }

    /// What the live check says about a name, in words ("" while nothing is typed).
    public static func checkLine(_ state: String, address: String) -> String {
        switch state {
        case "available": return "\(address) is free."
        case "taken": return "Another channel or person has this address."
        case "reserved": return "This name is kept for the belfry."
        case "invalid": return "Letters, digits, dots and hyphens only."
        default: return ""
        }
    }
}

public extension BelfryAPI {
    static let mailAliasErrors = [
        "unsupported": "This belfry does not have channel addresses yet.",
        "not_allowed": "Only the belfry's stewards can change a channel's address.",
        "taken": "Another channel or person has this address.",
        "reserved": "This name is kept for the belfry.",
        "archived": "An archived channel has no address.",
        "invalid": "Letters, digits, dots and hyphens only.",
        "signer": "The belfry could not save it just now. Try again.",
    ]

    private func mailAliasCall(_ body: [String: Any]) async throws -> [String: Any] {
        let a = try await signed(base + "/mail-alias", method: "POST", json: body)
        if ((a.status == 404 || a.status == 405) && a.error.isEmpty) || a.error == "unsupported" {
            throw ApiError("unsupported", a.status, BelfryAPI.mailAliasErrors["unsupported"]!)
        }
        guard a.ok, let b = a.body else { throw BelfryAPI.fail(a, BelfryAPI.mailAliasErrors, "That did not work. Try again.") }
        return b
    }

    /// The channel's address as the belfry has it (any member).
    func mailAlias(channel: String) async throws -> MailAlias {
        guard let m = MailAlias.parse(try await mailAliasCall(["channel": channel])) else { throw ApiError("invalid", 200, BelfryAPI.generic) }
        return m
    }

    /// Is NAME free for this channel (its admins)? available | taken | invalid | reserved, and the
    /// name as the belfry would write it.
    func checkMailAlias(channel: String, name: String) async throws -> (state: String, alias: String) {
        let b = try await mailAliasCall(["channel": channel, "check": name])
        return (b["state"] as? String ?? "invalid", b["alias"] as? String ?? name)
    }

    /// CH-128: turn "Reachable by e-mail" on or off (`{"channel","on"}` alone; a repeat is harmless).
    /// 403 not_allowed, 409 archived.
    func turnMail(channel: String, on: Bool) async throws -> MailAlias {
        let a = try await signed(base + "/mail-alias", method: "POST", json: ["channel": channel, "on": on])
        var errors = BelfryAPI.mailAliasErrors
        errors["not_allowed"] = "Only its stewards can turn e-mail on or off here."
        guard a.ok, let m = MailAlias.parse(a.body) else { throw BelfryAPI.fail(a, errors, "That did not work. Try again.") }
        return m
    }

    /// Set it, or with nil go back to the automatic one (the belfry's admins).
    func setMailAlias(channel: String, alias: String?) async throws -> MailAlias {
        guard let m = MailAlias.parse(try await mailAliasCall(["channel": channel, "alias": alias.map { $0 as Any } ?? NSNull()])) else {
            throw ApiError("invalid", 200, BelfryAPI.generic)
        }
        return m
    }
}

// ---- the invite sheet's choices (SPEC 19.57; boards inviting/sheet-external, -edit, -guest) ------

/// Who an invitation can bring in, as the sheet's "Invite as" rows.
public enum InviteRole: String, Sendable, CaseIterable, Identifiable {
    case member, steward, agent
    public var id: String { rawValue }
    public var title: String { self == .member ? "Member" : self == .steward ? "Steward" : "Agent" }
    public var line: String {
        switch self {
        case .member: return "Joins open channels, invites guests, votes."
        case .steward: return "Runs the belfry: settings, roles, the charter."
        case .agent: return "Your agent, a member while you are one."
        }
    }
}

public enum InviteChoices {
    /// The roles the viewer may give, never one the server would refuse: Member for a steward or
    /// when the membership settings let members invite members (`GET /membership`
    /// `may_invite_members`); Steward for stewards; Agent for whoever may add one. Without Member
    /// the sheet makes a guest link and shows no rows; with a single role there are no rows either.
    public static func roles(steward: Bool, mayInviteMembers: Bool, mayAddAgent: Bool) -> [InviteRole] {
        guard steward || mayInviteMembers else { return [] }
        var out: [InviteRole] = [.member]
        if steward { out.append(.steward) }
        if mayAddAgent { out.append(.agent) }
        return out
    }

    /// The one line under the QR code: it always describes the current link.
    public static func line(who: JoinsAs, people: Int, linkDays: Int, channel: String) -> String {
        let n = who.people(people) == 50 ? "up to 50 people" : "one person"
        let works = linkDays == 7 ? "a week" : linkDays == 30 ? "a month" : "24 hours"
        switch who {
        case .member(_, let m):
            return "This QR code and link work for \(n) for \(works)." + (m == "permanent" ? "" : " They stay \(JoinsAs.membershipWord(m)).")
        case .guest(let d):
            return "This QR code and link let \(n) join \(channel) as a guest for \(JoinsAs.daysWord(d))." + (linkDays == 1 ? "" : " The link works for \(works).")
        case .agent:
            return "This link works once, for \(works)."
        }
    }
}
