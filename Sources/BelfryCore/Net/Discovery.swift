import Foundation

// SPEC 1: everything from the domain. belfry.json with fallbacks; NIP-05 lookups.

public struct BelfryConfig: Codable, Hashable, Sendable {
    public var domain: String
    public var name: String
    public var groupsRelay: String
    public var mainRelay: String
    public var signerRelays: [String]
    public var blossom: String
    public var apiBase: String
    public var channelInvites: String
    public var authorize: String
    public var token: String
    public var revoke: String
    public var logout: String
    public var admins: [String]
    public var chatURL: String
    /// belfry.json `agents`: a member's own agent → that member (64-hex keys). Optional so older
    /// stored copies still decode.
    public var agentsMap: [String: String]?
    /// The ETag of the document this copy came from (revalidated with If-None-Match).
    public var etag: String?
    /// belfry.json `sign_in.sessions.api`: the full address of the session endpoint of the native
    /// sign-in (SPEC 19.20). Nil = an older belfry: the browser sign-in.
    public var sessionAPI: String?

    /// belfry.json `branding` (logo, cover, two colours, description), cleaned as the web does
    /// (src/core/branding.ts). Nil = none set: the neutral look.
    public var branding: Branding?
    /// belfry.json `charter` (docs/charter.md): true = at least one agreement, false = none, nil =
    /// not said (an older belfry, or its relay couldn't say).
    public var charter: Bool?
    /// belfry.json `nostr.pubkey`: the belfry's own key (it answers `belfry:` buttons, docs/actions.md).
    public var belfryKey: String?
    /// belfry.json `groups_key.pubkey`: the groups key (it posts e-mail cards, guest joins and the
    /// answers to `belfry:` buttons). Nil = an older belfry: `_groups@domain` in nostr.json instead.
    public var groupsKeyHex: String?
    /// belfry.json `encrypted.format` (docs/encrypted.md §12): 3 = write format 3; 1 (or absent) = today's.
    public var encryptedFormat: Int?
    /// belfry.json `event_applications`: "thread" = applications and answers go in an encrypted
    /// thread with the hosts (the server's docs/event-applications.md). The phones do not apply
    /// there: see `EventApply`.
    public var eventApplications: String?
    /// belfry.json `outside` (docs/outside-messages.md §2): "messages": true = people on any Nostr app
    /// can write to members; nil / false = nothing of it shows.
    public var outsideMessages: Bool?
    /// belfry.json `imap` (server docs/imap.md §4, SPEC 19.78): present only when the belfry's
    /// admins turned mail clients on; nil = off (no Mail client row anywhere).
    public var imap: MailClientConfig?

    /// belfry.json `agents_run` (docs/belfry-agents.md §13): the agents this belfry runs. It holds
    /// their device keys and sends their conversations to a model provider, so a conversation with
    /// one of them is NOT end to end, although its events are format 3. Nil = none.
    public var agentsRun: [String]?
    /// belfry.json `agents_run_models`: "<model name> through <provider>" of each, as shown.
    public var agentsRunModels: [String: String]?

    /// belfry.json `domains` (a belfry that moved or answers under several names): the name it
    /// goes by now, the other names it still answers under, and the names that only redirect.
    /// Nil = not said: `domain` is its one name.
    public var primary: String?
    public var also: [String]?
    public var redirects: [String]?
    /// Which reading of belfry.json made this copy: a stored copy of an earlier reading is read
    /// again in full (no If-None-Match), so a key this version learnt to read is not missed.
    public var reading: Int?
    public static let reading = 7

    public var agents: [String: String] { agentsMap ?? [:] }
    /// Who can read what is encrypted for some people (MSG-110).
    public enum Reads: Equatable, Sendable {
        /// Nobody but them.
        case theyAlone
        /// The belfry too: it runs these of them (agents), and holds their keys.
        case belfry(agents: [String])
        /// Can't be said: there is an agent among them and this phone never read which ones the belfry
        /// runs (its belfry.json, or a copy from before 2026-12-25). Never promised end to end.
        case unknown
    }
    /// PEOPLE: the others of a conversation, or a private group's members (an agent's device is on
    /// its list even if it doesn't answer there). ISAGENT: known to be an agent, anybody's.
    public func reads(_ people: [String], isAgent: (String) -> Bool) -> Reads {
        let run = people.filter { agentsRun?.contains($0) == true }
        if !run.isEmpty { return .belfry(agents: run) }
        if (reading ?? 0) < 7, people.contains(where: isAgent) { return .unknown }
        return .theyAlone
    }

    /// The name this belfry goes by: what an address is shown and written with. `domain` stays the
    /// name this device signed in under (its endpoints, its store).
    public var primaryDomain: String { primary ?? domain }
    /// Every name of this one belfry (lowercased): `domain`, primary, also, redirects.
    public var ownDomains: Set<String> { Set(([domain, primary].compactMap { $0 } + (also ?? []) + (redirects ?? [])).map { $0.lowercased() }) }
    /// DOMAIN is a name of this belfry.
    public func isOwn(_ d: String) -> Bool { ownDomains.contains(d.lowercased()) }
    /// An address of this belfry under the name it goes by (`name@old` → `name@primary`); an
    /// address elsewhere, or not an address, is returned as it is (lowercased).
    public func shownAddress(_ address: String) -> String {
        let a = address.lowercased()
        guard let at = a.lastIndex(of: "@") else { return a }
        let host = String(a[a.index(after: at)...])
        return isOwn(host) ? String(a[..<at]) + "@" + primaryDomain.lowercased() : a
    }

    public static func defaults(domain raw: String) -> BelfryConfig {
        let d = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let api = "https://belfry.\(d)/api/v1"
        // SRV-78: the members-only relay is relay.members.<domain>; the old name belfry.sh has only relay.belfry.sh
        let members = d == "belfry.sh" ? "wss://relay.belfry.sh" : "wss://relay.members.\(d)"
        return BelfryConfig(
            domain: d, name: d,
            groupsRelay: "wss://groups-relay.\(d)", mainRelay: members, signerRelays: ["wss://bunker.\(d)"],
            blossom: "https://blossom.\(d)", apiBase: api, channelInvites: api + "/channel-invites",
            authorize: "https://belfry.\(d)/connect/authorize", token: "https://belfry.\(d)/connect/token",
            revoke: "https://belfry.\(d)/connect/revoke", logout: "https://belfry.\(d)/connect/logout",
            admins: [], chatURL: "https://\(d)/chat/"
        )
    }

    /// The discovery document over the defaults (SPEC 1 table). CURRENT: the copy held before this
    /// reading, whose community relay stays when the document names one that isn't the belfry's own.
    public static func from(domain: String, document doc: [String: Any], current: BelfryConfig? = nil) -> BelfryConfig {
        var c = defaults(domain: domain)
        func s(_ v: Any?) -> String? { (v as? String).flatMap { $0.isEmpty ? nil : $0.trimmingCharacters(in: CharacterSet(charactersIn: "/")) } }
        if let n = s(doc["name"]) { c.name = n }
        if let d = doc["domains"] as? [String: Any] {
            func names(_ v: Any?) -> [String]? {
                let l = (v as? [String] ?? []).map { $0.lowercased() }.filter { Discovery.isDomain($0) }
                return l.isEmpty ? nil : l
            }
            if let p = (d["primary"] as? String)?.lowercased(), Discovery.isDomain(p) { c.primary = p }
            c.also = names(d["also"]); c.redirects = names(d["redirects"])
        }
        let relays = doc["relays"] as? [String: Any] ?? [:]
        // SRV-78: both relays only as wss://host[:port] on one of the belfry's own hosts (normalised);
        // any other value is ignored and the relay held stays (the default at a first reading)
        func raw(_ v: Any?) -> String? { (v as? String).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 } }
        if let g = raw(relays["groups"]) {
            if let n = c.ownRelay(g) { c.groupsRelay = n } else if let keep = current?.groupsRelay { c.groupsRelay = keep }
        }
        if let m = raw(relays["community"]) {
            if let n = c.ownRelay(m) { c.mainRelay = n } else if let keep = current?.mainRelay { c.mainRelay = keep }
        }
        if let sr = relays["signer"] as? [String], !sr.isEmpty { c.signerRelays = sr }
        if let b = s(doc["blossom"]) { c.blossom = b }
        let api = doc["api"] as? [String: Any] ?? [:]
        if let base = s(api["base"]) { c.apiBase = base; c.channelInvites = base + "/channel-invites" }
        if let ci = s(api["channel_invites"]) { c.channelInvites = ci }
        let connect = (doc["sign_in"] as? [String: Any])?["connect"] as? [String: Any] ?? [:]
        if let a = s(connect["authorize"]) { c.authorize = a }
        if let t = s(connect["token"]) { c.token = t }
        if let l = s(connect["logout"]) { c.logout = l }
        if let r = s(connect["revoke"]) { c.revoke = r }
        if let api = s(((doc["sign_in"] as? [String: Any])?["sessions"] as? [String: Any])?["api"]),
           api.hasPrefix("https://"), URL(string: api)?.host != nil { c.sessionAPI = api }
        c.admins = (doc["admins"] as? [String] ?? []).filter(isHex64)
        if let access = doc["access"] as? [String: Any], let more = access["admins"] as? [String] {
            c.admins += more.filter { isHex64($0) && !c.admins.contains($0) }
        }
        if let apps = doc["apps"] as? [[String: Any]], let chat = apps.first(where: { ($0["name"] as? String)?.lowercased() == "chat" }),
           let u = chat["url"] as? String, u.hasPrefix("https://") {
            c.chatURL = u.hasSuffix("/") ? u : u + "/"
        }
        var agents = [String: String]()
        for (k, v) in doc["agents"] as? [String: Any] ?? [:] {
            if let m = v as? String, isHex64(k), isHex64(m) { agents[k] = m }
        }
        c.agentsMap = agents
        let run = (doc["agents_run"] as? [Any] ?? []).compactMap { $0 as? String }.filter(isHex64)
        c.agentsRun = run.isEmpty ? nil : run
        var models = [String: String]()
        for (k, v) in doc["agents_run_models"] as? [String: Any] ?? [:] where run.contains(k) {
            func word(_ key: String) -> String? {
                guard let s = ((v as? [String: Any])?[key] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty, s.count <= 60,
                      !s.contains(where: \.isNewline) else { return nil }
                return s
            }
            if let name = word("model_name") { models[k] = word("provider").map { name + " through " + $0 } ?? name }
        }
        c.agentsRunModels = models.isEmpty ? nil : models
        c.charter = doc["charter"] as? Bool
        if let k = (doc["nostr"] as? [String: Any])?["pubkey"] as? String, isHex64(k) { c.belfryKey = k }
        if let k = (doc["groups_key"] as? [String: Any])?["pubkey"] as? String, isHex64(k) { c.groupsKeyHex = k }
        if let f = ((doc["encrypted"] as? [String: Any])?["format"] as? NSNumber)?.intValue, f == 1 || f == 3 { c.encryptedFormat = f }
        c.eventApplications = BelfryConfig.parseApplications(doc)
        if let o = doc["outside"] as? [String: Any], (o["messages"] as? Bool) == true { c.outsideMessages = true }
        c.imap = MailClientConfig.from(doc["imap"])
        c.reading = BelfryConfig.reading
        if let b = doc["branding"] as? [String: Any] {
            let clean = Branding.clean(b)
            c.branding = clean.isEmpty ? nil : clean
        }
        return c
    }

    /// A relay address as wss://host[:port] (host lowercased), or nil when it is anything else: another
    /// scheme, a user part, a path beyond "/", a query or a fragment (SRV-78).
    public static func normalRelay(_ url: String) -> String? {
        guard let u = URLComponents(string: url.trimmingCharacters(in: .whitespacesAndNewlines)), u.scheme?.lowercased() == "wss",
              u.user == nil, u.password == nil, u.query == nil, u.fragment == nil, u.path.isEmpty || u.path == "/",
              let host = u.host?.lowercased(), !host.isEmpty else { return nil }
        return "wss://" + host + (u.port.map { ":\($0)" } ?? "")
    }

    /// URL normalised, when it is a relay on one of this belfry's own names or their subdomains (SRV-78).
    public func ownRelay(_ url: String) -> String? {
        guard let n = BelfryConfig.normalRelay(url), let host = URLComponents(string: n)?.host else { return nil }
        return ownDomains.contains { host == $0 || host.hasSuffix("." + $0) } ? n : nil
    }

    public func ownsRelay(_ url: String) -> Bool { ownRelay(url) != nil }

    /// The relays this copy connects to are the ones OTHER connects to (compared normalised: a
    /// trailing slash or a capital is never a move).
    public func sameRelays(_ other: BelfryConfig) -> Bool {
        func n(_ u: String) -> String { BelfryConfig.normalRelay(u) ?? u }
        return n(mainRelay) == n(other.mainRelay) && n(groupsRelay) == n(other.groupsRelay)
    }
}

/// SRV-78 loop guard: the session is opened again on moved relays at most once per account per run
/// of the app (a copy that fails to save, or values that keep alternating, never reopen it again).
public struct RelayMoves: Sendable {
    private var done = Set<String>()
    public init() {}
    /// True the first time for ACCOUNT, false after.
    public mutating func mayReopen(_ account: String) -> Bool { done.insert(account).inserted }
}

extension BelfryConfig {

    /// The web chat's link to a channel (the member invite link).
    public func channelLink(_ id: String) -> String {
        chatURL + "#/c/" + MailThreads.encodeURIComponent(id)
    }
}

/// The belfry's branding (web src/core/branding.ts): https images only, colours as #rrggbb.
public struct Branding: Codable, Hashable, Sendable {
    public var logo = ""
    public var cover = ""
    public var primary = ""
    public var secondary = ""
    public var description = ""
    /// The colours to draw with, per appearance, as the belfry computed them from the primary
    /// (2026-11-20): `accent` reads on that mode's page and raised surface, `onAccent` is the
    /// label on a button filled with it. Nil: an older belfry, or no brand colour: the app's own tint.
    public var colors: Colors?
    /// `backdrop` (UI-87, SPEC 19.81): what is behind the chat. Nil = the belfry says nothing (an
    /// older one): Belfry's drawing.
    public var backdrop: Backdrop?

    public struct Mode: Codable, Hashable, Sendable {
        public var accent: String
        public var onAccent: String
        public init(accent: String, onAccent: String) { self.accent = accent; self.onAccent = onAccent }
    }

    public struct Colors: Codable, Hashable, Sendable {
        public var light: Mode
        public var dark: Mode
        public init(light: Mode, dark: Mode) { self.light = light; self.dark = dark }
    }

    public init(logo: String = "", cover: String = "", primary: String = "", secondary: String = "", description: String = "", colors: Colors? = nil, backdrop: Backdrop? = nil) {
        self.logo = logo; self.cover = cover; self.primary = primary; self.secondary = secondary; self.description = description
        self.colors = colors; self.backdrop = backdrop
    }

    public var isEmpty: Bool { logo.isEmpty && cover.isEmpty && primary.isEmpty && secondary.isEmpty && description.isEmpty && backdrop == nil }

    public static func clean(_ b: [String: Any]) -> Branding {
        func url(_ v: Any?) -> String {
            guard let s = v as? String, Rx("^https://[^\\s\"<>]+$").test(s) else { return "" }
            return s
        }
        func hex(_ v: Any?) -> String {
            guard let s = v as? String, Rx("^#[0-9a-fA-F]{6}$").test(s) else { return "" }
            return s.lowercased()
        }
        let raw = b["description"] as? String ?? ""
        let d = (raw as NSString).length > 500 ? (raw as NSString).substring(to: 500) : raw
        // `colors`: both modes whole, or none of it
        func mode(_ v: Any?) -> Mode? {
            guard let o = v as? [String: Any] else { return nil }
            let a = hex(o["accent"]), on = hex(o["on_accent"])
            return a.isEmpty || on.isEmpty ? nil : Mode(accent: a, onAccent: on)
        }
        let c = b["colors"] as? [String: Any]
        let colors = mode(c?["light"]).flatMap { l in mode(c?["dark"]).map { Colors(light: l, dark: $0) } }
        return Branding(logo: url(b["logo"]), cover: url(b["cover"]), primary: hex(b["primary"]), secondary: hex(b["secondary"]), description: d, colors: colors,
                        backdrop: Backdrop.parse(b["backdrop"]))
    }

    /// RGB 0...1 of a #rrggbb colour.
    public static func rgb(_ hex: String) -> (Double, Double, Double)? {
        guard Rx("^#[0-9a-f]{6}$").test(hex), let n = Int(hex.dropFirst(), radix: 16) else { return nil }
        return (Double(n >> 16) / 255, Double((n >> 8) & 255) / 255, Double(n & 255) / 255)
    }

    /// Text on a colour: white or near-black, whichever reads better (web onColor).
    public static func darkText(on hex: String) -> Bool {
        guard let (r, g, b) = rgb(hex) else { return false }
        func lin(_ c: Double) -> Double { c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        return 0.2126 * lin(r) + 0.7152 * lin(g) + 0.0722 * lin(b) > 0.4
    }
}

public enum Discovery {
    /// A plausible domain (letters, digits, dots, hyphens; at least one dot).
    public static func isDomain(_ s: String) -> Bool {
        Rx("^(?=.{4,253}$)([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\\.)+[a-z]{2,63}$").test(s.lowercased())
    }

    public static func fetch(domain: String, session: URLSession = .shared) async throws -> BelfryConfig {
        guard let fresh = try await revalidate(domain: domain, etag: nil, session: session) else { throw BelfryError.network("no belfry.json") }
        return fresh
    }

    /// SRV-129: a belfry also answers at `belfry.<domain>`, so it can be set up before its root
    /// domain points to it. The names to ask, in order: the root, then `belfry.<domain>`; when
    /// `belfry.<domain>` answered earlier in this launch it goes first (a cold start tries the
    /// root first again). A domain that already starts with `belfry.` has no fallback.
    public static func hosts(for domain: String) -> [String] {
        let d = domain.lowercased()
        let sub = "belfry." + d
        guard !d.hasPrefix("belfry."), isDomain(sub) else { return [d] }
        return answered.get(d) == sub ? [sub, d] : [d, sub]
    }

    /// Which name answered for each domain in this launch (memory only, never stored).
    static let answered = Answered()
    final class Answered: @unchecked Sendable {
        private let lock = NSLock()
        private var hosts = [String: String]()
        func get(_ d: String) -> String? { lock.lock(); defer { lock.unlock() }; return hosts[d] }
        func set(_ d: String, _ h: String) { lock.lock(); hosts[d] = h; lock.unlock() }
        func reset() { lock.lock(); hosts = [:]; lock.unlock() }
    }

    /// One HTTP read: the body and the response (tests give their own).
    public typealias Load = @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse?)
    static func load(_ session: URLSession) -> Load {
        { req in let (d, r) = try await session.data(for: req); return (d, r as? HTTPURLResponse) }
    }

    /// belfry.json is revalidated, never trusted from a cache (SPEC 19.15): `Cache-Control:
    /// no-cache` and `If-None-Match` with the ETag of the copy held. nil = 304, the copy is current.
    public static func revalidate(domain: String, etag: String?, current: BelfryConfig? = nil, session: URLSession = .shared) async throws -> BelfryConfig? {
        try await revalidate(domain: domain, etag: etag, current: current, load: load(session))
    }

    /// The same with LOAD. A usable answer is a 304 or a 2xx JSON object with `relays`; anything
    /// else (an error, a timeout, another status, not JSON, no `relays`) moves on to the next name
    /// (SRV-129). The config keeps DOMAIN as its domain whichever name answered. When no name gives
    /// a usable answer, a JSON answer without `relays` is still taken (as before SRV-129), else the
    /// first error is thrown.
    public static func revalidate(domain: String, etag: String?, current: BelfryConfig? = nil, load: Load) async throws -> BelfryConfig? {
        guard URL(string: "https://\(domain)/.well-known/belfry.json") != nil else { throw BelfryError.invalid("bad domain") }
        var firstError: Error?
        var partial: BelfryConfig?
        for host in hosts(for: domain) {
            guard let url = URL(string: "https://\(host)/.well-known/belfry.json") else { continue }
            var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
            req.setValue("application/json", forHTTPHeaderField: "Accept")
            req.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
            if let etag, !etag.isEmpty { req.setValue(etag, forHTTPHeaderField: "If-None-Match") }
            let data: Data, http: HTTPURLResponse?
            do { (data, http) = try await load(req) } catch {
                if error is CancellationError || (error as? URLError)?.code == .cancelled { throw error }
                firstError = firstError ?? error; continue
            }
            let status = http?.statusCode ?? 0
            if status == 304 { answered.set(domain.lowercased(), host); return nil }
            guard (200..<300).contains(status), let doc = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
                firstError = firstError ?? BelfryError.network("no belfry.json"); continue
            }
            var c = BelfryConfig.from(domain: domain, document: doc, current: current)
            c.etag = http?.value(forHTTPHeaderField: "ETag")
            guard doc["relays"] is [String: Any] else { partial = partial ?? c; continue }
            answered.set(domain.lowercased(), host)
            return c
        }
        if let partial { return partial }
        throw firstError ?? BelfryError.network("no belfry.json")
    }

    /// NIP-05: the key behind NAME@DOMAIN, or nil.
    public enum Nip05Answer: Sendable, Equatable { case key(String), none, failed }

    /// The same question, telling "no such name" (the belfry answered) from "no answer".
    public static func nip05Answer(name: String, domain: String, session: URLSession = .shared) async -> Nip05Answer {
        await nip05Answer(name: name, domain: domain, load: load(session))
    }

    /// The same with LOAD: the root first, then `belfry.<domain>` when the root gives no answer
    /// (SRV-129); a "no such name" from the root is an answer.
    public static func nip05Answer(name: String, domain: String, load: Load) async -> Nip05Answer {
        for host in hosts(for: domain) {
            var comps = URLComponents()
            comps.scheme = "https"
            comps.host = host
            comps.path = "/.well-known/nostr.json"
            comps.queryItems = [URLQueryItem(name: "name", value: name)]
            guard let url = comps.url, let (data, resp) = try? await load(URLRequest(url: url)) else { continue }
            let a = nip05Read(data, status: resp?.statusCode ?? 0, name: name)
            if a != .failed { answered.set(domain.lowercased(), host); return a }
        }
        return .failed
    }

    /// Only a 200 with a `names` object is an answer; anything else is no answer.
    public static func nip05Read(_ data: Data, status: Int, name: String) -> Nip05Answer {
        guard status == 200, let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let names = obj["names"] as? [String: Any] else { return .failed }
        guard let k = names[name] as? String else { return .none }
        return isHex64(k) ? .key(k) : .failed
    }

    public static func nip05(name: String, domain: String, session: URLSession = .shared) async -> String? {
        if case .key(let k) = await nip05Answer(name: name, domain: domain, session: session) { return k }
        return nil
    }
}

public enum PKCE {
    public static func verifier() -> String { Crypto.base64url(Crypto.random(48)) }
    public static func state() -> String { Crypto.base64url(Crypto.random(24)) }
    public static func challenge(for verifier: String) -> String { Crypto.base64url(Crypto.sha256(Data(verifier.utf8))) }
}

/// SPEC 2: the OAuth code + PKCE exchange against /connect.
public struct SignIn: Sendable {
    public static let clientId = "belfry-ios"
    public static let scope = "policy:belfry-event"

    public let config: BelfryConfig
    public let redirectURI: String
    public let state: String
    public let verifier: String

    public init(config: BelfryConfig, redirectURI: String) {
        self.config = config
        self.redirectURI = redirectURI
        self.state = PKCE.state()
        self.verifier = PKCE.verifier()
    }

    public var authorizeURL: URL {
        var c = URLComponents(string: config.authorize)!
        c.queryItems = [
            URLQueryItem(name: "client_id", value: SignIn.clientId),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
            URLQueryItem(name: "scope", value: SignIn.scope),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "code_challenge", value: PKCE.challenge(for: verifier)),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
        ]
        return c.url!
    }

    /// Fixed reasons a sign-in can stop for (never text from the URL).
    public enum Failure: Error, Equatable {
        case cancelled, wrongState, refused, notApproved, ownKey, expired, network, unknown
        public var message: String {
            switch self {
            case .cancelled: return "Sign-in was cancelled."
            case .wrongState: return "This sign-in did not start here. Please try again."
            case .refused: return "Not signed in. Please try again."
            case .notApproved: return "This app is not approved on this belfry yet. Ask an admin to approve it."
            case .ownKey: return "Your key is your own: this belfry cannot sign for you in this app."
            case .expired: return "This sign-in expired. Please start again."
            case .network: return "No connection to the belfry. Check your connection and try again."
            case .unknown: return "Not signed in. Please try again."
            }
        }
    }

    /// The code from the callback URL, after checking state.
    public func code(from callback: URL) throws -> String {
        let items = URLComponents(url: callback, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func q(_ n: String) -> String? { items.first { $0.name == n }?.value }
        guard q("state") == state else { throw Failure.wrongState }
        if let err = q("error") { throw err == "access_denied" ? Failure.cancelled : Failure.refused }
        guard let code = q("code"), !code.isEmpty else { throw Failure.refused }
        return code
    }

    public struct Token: Sendable { public let bunkerURL: String; public let pubkey: String? }

    public func exchange(code: String, session: URLSession = .shared) async throws -> Token {
        guard let url = URL(string: config.token) else { throw Failure.unknown }
        var req = URLRequest(url: url, timeoutInterval: 30)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: [
            "grant_type": "authorization_code", "code": code, "client_id": SignIn.clientId,
            "redirect_uri": redirectURI, "code_verifier": verifier,
        ])
        let data: Data, resp: URLResponse
        do { (data, resp) = try await session.data(for: req) } catch { throw Failure.network }
        let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        if let b = obj["bunker_url"] as? String, b.hasPrefix("bunker://"), (resp as? HTTPURLResponse)?.statusCode == 200 {
            return Token(bunkerURL: b, pubkey: (obj["pubkey"] as? String).flatMap { isHex64($0) ? $0 : nil })
        }
        switch obj["error"] as? String {
        case "app_not_approved": throw Failure.notApproved
        case "own_key": throw Failure.ownKey
        case "invalid_grant": throw Failure.expired
        default: throw Failure.unknown
        }
    }
}

/// bunker://<remote signer pubkey>?relay=…&secret=…
public struct BunkerURL: Hashable, Sendable {
    public let remotePubkey: String
    public let relays: [String]
    public let secret: String?

    public init?(_ s: String) {
        guard let c = URLComponents(string: s), c.scheme == "bunker", let host = c.host, isHex64(host.lowercased()) else { return nil }
        remotePubkey = host.lowercased()
        relays = (c.queryItems ?? []).filter { $0.name == "relay" }.compactMap(\.value).filter { $0.hasPrefix("wss://") || $0.hasPrefix("ws://") }
        secret = c.queryItems?.first { $0.name == "secret" }?.value
        if relays.isEmpty { return nil }
    }
}

public extension BelfryConfig {
    /// belfry.json `event_applications`: only "thread" means anything here.
    static func parseApplications(_ doc: [String: Any]) -> String? {
        (doc["event_applications"] as? String) == "thread" ? "thread" : nil
    }
}
