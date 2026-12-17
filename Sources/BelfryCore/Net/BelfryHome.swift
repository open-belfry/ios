import Foundation

// The belfry's homepage in the chat (UI-88, SPEC 19.82; server docs/branding.md §3; Branding canvas
// boards branding/belfry-home-*). Three calls:
//   `GET /api/v1/belfry-home`: anyone; NIP-98 (GET, no body, a fresh signature each time) when
//     signed in. The answer depends on who asks (`audience`: visitor / member / steward).
//   `GET` / `POST /api/v1/privacy` `{"most_active": bool}`: NIP-98 by the member (Me › Privacy).
//   `POST /api/v1/follow` `{"email", "frequency"}`: no signature, signed out or a guest → 202.
//
// What is kept and shown: names, words, numbers, https pictures. A key or an event id is kept only
// to open a profile or a message; it is NEVER shown as text: an author without a name, or whose
// "name" is a key, reads "Somebody".

public enum HomeAudience: String, Codable, Sendable, CaseIterable {
    case visitor, member, steward
}

/// An update's author (or a most-active person): a name and a picture, never a key as text.
public struct HomePerson: Codable, Hashable, Sendable {
    public var name: String
    /// https only.
    public var picture: String?
    /// Members only (to open the profile); never shown.
    public var pubkey: String?
    public init(name: String, picture: String? = nil, pubkey: String? = nil) { self.name = name; self.picture = picture; self.pubkey = pubkey }
}

public struct HomeUpdate: Codable, Hashable, Sendable, Identifiable {
    /// The channel's id (to open it; never shown) and its name ("announcements").
    public var channel: String
    public var channelName: String
    public var at: Int
    /// At most 280 characters.
    public var text: String
    public var author: HomePerson
    /// The message's event id: members only.
    public var eventId: String?

    public var id: String { eventId ?? (channel + ":" + String(at) + ":" + String(text.prefix(40))) }

    public init(channel: String, channelName: String, at: Int, text: String, author: HomePerson, eventId: String? = nil) {
        self.channel = channel; self.channelName = channelName; self.at = at; self.text = text; self.author = author; self.eventId = eventId
    }
}

public struct HomeActive: Codable, Hashable, Sendable, Identifiable {
    public var person: HomePerson
    public var messages: Int
    public var id: String { person.pubkey ?? person.name }
    public init(person: HomePerson, messages: Int) { self.person = person; self.messages = messages }
}

public struct HomeStats: Codable, Hashable, Sendable {
    public var members: Int?
    public var membersNewMonth: Int?
    public var openChannels: Int?
    public var eventsMonth: Int?
    /// Members and stewards only.
    public var activeMonth: Int?
    public var groups: Int?
    public var channels: Int?
    public init(members: Int? = nil, membersNewMonth: Int? = nil, openChannels: Int? = nil, eventsMonth: Int? = nil,
                activeMonth: Int? = nil, groups: Int? = nil, channels: Int? = nil) {
        self.members = members; self.membersNewMonth = membersNewMonth; self.openChannels = openChannels; self.eventsMonth = eventsMonth
        self.activeMonth = activeMonth; self.groups = groups; self.channels = channels
    }
}

/// The links of the answer (https only): the chat, Apply, the public events, the console (stewards).
public struct HomeLinks: Codable, Hashable, Sendable {
    public var chat: String?
    public var apply: String?
    public var events: String?
    public var console: String?
    public init(chat: String? = nil, apply: String? = nil, events: String? = nil, console: String? = nil) {
        self.chat = chat; self.apply = apply; self.events = events; self.console = console
    }
}

public struct BelfryHome: Codable, Hashable, Sendable {
    public var audience: HomeAudience
    public var name: String
    public var description: String
    public var logo: String?
    public var cover: String?
    public var domain: String
    /// "2025-03": the month the first member came.
    public var since: String?
    public var links: HomeLinks
    public var stats: HomeStats
    public var updates: [HomeUpdate]
    /// Members and stewards: the top 5.
    public var mostActive: [HomeActive]
    /// Members: whether I may appear in "Most active lately" (`me.most_active`); nil for visitors.
    public var meMostActive: Bool?

    public init(audience: HomeAudience, name: String, description: String = "", logo: String? = nil, cover: String? = nil, domain: String = "",
                since: String? = nil, links: HomeLinks = HomeLinks(), stats: HomeStats = HomeStats(), updates: [HomeUpdate] = [],
                mostActive: [HomeActive] = [], meMostActive: Bool? = nil) {
        self.audience = audience; self.name = name; self.description = description; self.logo = logo; self.cover = cover
        self.domain = domain; self.since = since; self.links = links; self.stats = stats; self.updates = updates
        self.mostActive = mostActive; self.meMostActive = meMostActive
    }

    public var isVisitor: Bool { audience == .visitor }
    public var isSteward: Bool { audience == .steward }

    public static let somebody = "Somebody"
    public static let maxText = 280
    public static let maxActive = 5
    public static let maxUpdates = 10

    // ---- reading ---------------------------------------------------------------------------------

    /// The answer's body; nil when it has no `audience` this app knows or no name.
    public static func parse(_ b: [String: Any]?) -> BelfryHome? {
        guard let b, let audience = (b["audience"] as? String).flatMap(HomeAudience.init(rawValue:)) else { return nil }
        let name = clean(b["name"] as? String, 100)
        guard !name.isEmpty, !looksLikeKey(name) else { return nil }
        let visitor = audience == .visitor
        let l = b["links"] as? [String: Any] ?? [:]
        let links = HomeLinks(chat: https(l["chat"]), apply: https(l["apply"]), events: https(l["events"]),
                              console: audience == .steward ? https(l["console"]) : nil)
        let s = b["stats"] as? [String: Any] ?? [:]
        func n(_ k: String) -> Int? { (s[k] as? NSNumber).map { $0.intValue }.flatMap { $0 >= 0 ? $0 : nil } }
        let stats = HomeStats(members: n("members"), membersNewMonth: n("members_new_month"), openChannels: n("open_channels"),
                              eventsMonth: n("events_month"),
                              activeMonth: visitor ? nil : n("active_month"), groups: visitor ? nil : n("groups"),
                              channels: visitor ? nil : n("channels"))
        let rawUpdates: [Any] = b["updates"] as? [Any] ?? []
        let updates: [HomeUpdate] = Array(rawUpdates.compactMap { BelfryHome.update($0, keys: !visitor) }.prefix(maxUpdates))
        var active = [HomeActive]()
        if !visitor {
            for v in b["most_active"] as? [Any] ?? [] {
                guard active.count < maxActive, let o = v as? [String: Any] else { continue }
                let p = BelfryHome.person(o, keys: true)
                // a most-active row without a key opens nothing and may be anyone: left out
                guard p.pubkey != nil else { continue }
                active.append(HomeActive(person: p, messages: max(0, (o["messages"] as? NSNumber)?.intValue ?? 0)))
            }
        }
        let me = visitor ? nil : ((b["me"] as? [String: Any])?["most_active"] as? Bool)
        let since = (b["since"] as? String).flatMap { Rx("^\\d{4}-\\d{2}$").test($0) ? $0 : nil }
        let domain = (b["domain"] as? String).map { $0.lowercased() }.flatMap { Discovery.isDomain($0) ? $0 : nil } ?? ""
        return BelfryHome(audience: audience, name: name, description: clean(b["description"] as? String, 500, lines: true),
                          logo: https(b["logo"]), cover: https(b["cover"]), domain: domain, since: since, links: links, stats: stats,
                          updates: updates, mostActive: active, meMostActive: me)
    }

    static func update(_ v: Any, keys: Bool) -> HomeUpdate? {
        guard let o = v as? [String: Any], let at = (o["at"] as? NSNumber)?.intValue, at > 0 else { return nil }
        let text = clean(o["text"] as? String, maxText, lines: true)
        guard !text.isEmpty else { return nil }
        let channel = (o["channel"] as? String) ?? ""
        var cname = clean(o["channel_name"] as? String, 80)
        if cname.hasPrefix("#") { cname.removeFirst() }
        if looksLikeKey(cname) { cname = "" }
        let id = keys ? (o["id"] as? String).map { $0.lowercased() }.flatMap { isHex64($0) ? $0 : nil } : nil
        return HomeUpdate(channel: channel, channelName: cname, at: at, text: text,
                          author: person(o["author"] as? [String: Any] ?? [:], keys: keys), eventId: id)
    }

    /// A name ("Somebody" when it has none, or when what it has is a key), an https picture, and
    /// (KEYS: members) a hex key kept to open the profile.
    static func person(_ o: [String: Any], keys: Bool) -> HomePerson {
        var name = clean(o["name"] as? String, 100)
        if name.isEmpty || looksLikeKey(name) { name = somebody }
        let pk = keys ? (o["pubkey"] as? String).map { $0.lowercased() }.flatMap { isHex64($0) ? $0 : nil } : nil
        return HomePerson(name: name, picture: https(o["picture"]), pubkey: pk)
    }

    /// A 64-hex key, an npub / nprofile / note / nevent, or an address-like key: never a name.
    public static func looksLikeKey(_ s: String) -> Bool {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if Rx("^[0-9a-f]{32,}$").test(t) { return true }
        return Rx("^(npub|nprofile|nsec|note|nevent|naddr)1[0-9a-z]{20,}$").test(t)
    }

    /// Trimmed, at most MAX characters, controls left out (new lines kept when LINES).
    static func clean(_ s: String?, _ max: Int, lines: Bool = false) -> String {
        guard let s else { return "" }
        let kept = s.unicodeScalars.filter { u in
            if lines && u == "\n" { return true }
            return !CharacterSet.controlCharacters.contains(u)
        }
        let t = String(String.UnicodeScalarView(kept)).trimmingCharacters(in: .whitespacesAndNewlines)
        return t.count > max ? String(t.prefix(max)) : t
    }

    static func https(_ v: Any?) -> String? {
        guard let s = v as? String, Rx("^https://[^\\s\"<>]+$").test(s), let c = URLComponents(string: s),
              c.user == nil, c.password == nil, c.host?.isEmpty == false else { return nil }
        return s
    }

    /// The kv key of the answer kept for AUDIENCE (one copy each: a steward who signs out sees the
    /// visitor's page at once, never the steward's).
    public static func storeKey(_ a: HomeAudience) -> String { "belfry-home:" + a.rawValue }
}

/// The fixed words of the homepage.
public enum BelfryHomeWords {
    /// "since March 2025" from "2025-03".
    public static func since(_ ym: String?) -> String? {
        guard let ym, ym.count == 7, let y = Int(ym.prefix(4)), let m = Int(ym.suffix(2)), (1...12).contains(m) else { return nil }
        let months = ["January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December"]
        return "since \(months[m - 1]) \(y)"
    }

    /// The line under the name: "demo.belfry.sh · 128 members" (the phone board), the address alone
    /// without a count.
    public static func underName(domain: String, members: Int?) -> String {
        var parts = [String]()
        if !domain.isEmpty { parts.append(domain) }
        if let n = members { parts.append(n == 1 ? "1 member" : "\(n) members") }
        return parts.joined(separator: " · ")
    }

    /// "2 h", "35 min", "yesterday", "Mon", "3 Dec": when an update was written.
    public static func when(_ at: Int, now: Int, calendar: Calendar = .current) -> String {
        let s = max(0, now - at)
        let d = Date(timeIntervalSince1970: TimeInterval(at)), n = Date(timeIntervalSince1970: TimeInterval(now))
        if s < 60 { return "now" }
        if calendar.isDate(d, inSameDayAs: n) { return s < 3600 ? "\(s / 60) min" : "\(s / 3600) h" }
        if let y = calendar.date(byAdding: .day, value: -1, to: n), calendar.isDate(d, inSameDayAs: y) { return "yesterday" }
        if s < 6 * 86400 {
            let f = DateFormatter()
            f.calendar = calendar; f.timeZone = calendar.timeZone; f.locale = Locale(identifier: "en_GB"); f.dateFormat = "EEE"
            return f.string(from: d)
        }
        return SealedWords.date(at, calendar: calendar)
    }

    /// "Ana Silva · #announcements · 2 h"
    public static func updateLine(_ u: HomeUpdate, now: Int, calendar: Calendar = .current) -> String {
        var parts = [u.author.name]
        if !u.channelName.isEmpty { parts.append("#" + u.channelName) }
        parts.append(when(u.at, now: now, calendar: calendar))
        return parts.joined(separator: " · ")
    }

    /// "Ana, Lina, Ben and 2 more" (first names).
    public static func faces(_ people: [HomeActive]) -> String {
        let firsts = people.map { $0.person.name.split(separator: " ").first.map(String.init) ?? $0.person.name }
        switch firsts.count {
        case 0: return ""
        case 1: return firsts[0]
        case 2, 3: return firsts.dropLast().joined(separator: ", ") + " and " + firsts[firsts.count - 1]
        default: return firsts.prefix(3).joined(separator: ", ") + " and \(firsts.count - 3) more"
        }
    }

    /// "41 messages"
    public static func messages(_ n: Int) -> String { n == 1 ? "1 message" : "\(n) messages" }

    /// A failed refresh under a page already shown (quiet).
    public static let notFresh = "Couldn't refresh just now. This is the page as it was."
    /// Nothing kept and nothing read.
    public static let notRead = "The homepage could not be read just now."
    /// `503 relay`.
    public static let relay = "The belfry can't read its messages just now. Try again in a moment."

    // ---- follow updates by e-mail (§3.3) ---------------------------------------------------------

    public static let frequencies = ["asap", "weekly", "monthly"]

    /// A plausible e-mail address (the server checks it again): one @, a dot after it, no spaces.
    public static func isEmail(_ s: String) -> Bool {
        Rx("^[^\\s@]+@[^\\s@]+\\.[^\\s@]{2,}$").test(s.trimmingCharacters(in: .whitespacesAndNewlines)) && s.count <= 254
    }

    /// `POST /api/v1/follow`'s body (trimmed, the frequency one of the three, weekly by default).
    public static func followBody(email: String, frequency: String = "weekly") -> [String: Any] {
        ["email": email.trimmingCharacters(in: .whitespacesAndNewlines),
         "frequency": frequencies.contains(frequency) ? frequency : "weekly"]
    }

    public static let followErrors = [
        "invalid_email": "That doesn't look like an e-mail address.",
        "invalid_json": "That did not work. Try again.",
        "rate_limited": "Too many tries from here. Try again in an hour.",
        "not_recorded": "That could not be recorded just now. Try again later.",
    ]

    /// The error for a follow answer that is not a 2xx (STATUS, the `error` CODE).
    public static func followError(status: Int, code: String) -> ApiError {
        if let m = followErrors[code] { return ApiError(code, status, m) }
        if status == 429 { return ApiError("rate_limited", status, followErrors["rate_limited"]!) }
        if status == 422 { return ApiError("invalid_email", status, followErrors["invalid_email"]!) }
        return ApiError(code.isEmpty ? "http" : code, status, BelfryAPI.generic)
    }

    /// The green line after Follow (board branding/belfry-home-visitor-followed).
    public static let checkTitle = "Check your e-mail"
    public static func checkLine(_ email: String) -> String {
        "We sent a link to \(email.trimmingCharacters(in: .whitespacesAndNewlines)). Once you click it, the open updates come by e-mail, about once a week. Every e-mail has Unfollow."
    }

    // ---- privacy (§3.2) --------------------------------------------------------------------------

    /// `POST /api/v1/privacy`'s body.
    public static func privacyBody(mostActive: Bool, clientId: String?) -> [String: Any] {
        var b: [String: Any] = ["most_active": mostActive]
        if let clientId { b["client_id"] = clientId }
        return b
    }

    public static let privacyErrors = [
        "invalid": "That did not work. Try again.",
        "unauthorized": "Your session was not accepted. Sign in again.",
        "not_here": "Only members of this belfry have this setting.",
    ]

    /// The toggle's words (Me › Privacy).
    public static let privacyToggle = "Show me in Most active lately"
    public static let privacyFooter = "The belfry's homepage shows the five members who wrote most in open channels in the last 30 days. Turn this off and you are never among them."
}

extension BelfryAPI {
    var belfryHomeURL: String { base + "/belfry-home" }
    var privacyURL: String { base + "/privacy" }

    /// The homepage as the belfry shows it to me: signed (a fresh NIP-98 each time) when there is a
    /// signer, plain otherwise.
    public func belfryHome() async throws -> BelfryHome {
        let a: Answer
        if signer != nil { a = try await signed(belfryHomeURL) } else { a = try await plain(belfryHomeURL) }
        if a.status == 503 { throw ApiError(a.error.isEmpty ? "relay" : a.error, 503, BelfryHomeWords.relay) }
        guard a.ok, let h = BelfryHome.parse(a.body) else { throw BelfryAPI.fail(a, [:], BelfryHomeWords.notRead) }
        return h
    }

    /// `POST /api/v1/follow` (no signature): a confirmation link goes to EMAIL. Nothing to learn
    /// from the answer (the same for a new or a known address).
    public func followUpdates(email: String, frequency: String = "weekly") async throws {
        guard BelfryHomeWords.isEmail(email) else { throw BelfryHomeWords.followError(status: 422, code: "invalid_email") }
        let body = try JSONSerialization.data(withJSONObject: BelfryHomeWords.followBody(email: email, frequency: frequency))
        let a = try await send(base + "/follow", method: "POST", body: body, authorization: nil)
        if !a.ok { throw BelfryHomeWords.followError(status: a.status, code: a.error) }
    }

    /// `GET /api/v1/privacy`: may I appear in "Most active lately" (true by default).
    public func mostActivePrivacy() async throws -> Bool {
        let a = try await signed(privacyURL)
        guard a.ok, let b = a.body else { throw BelfryAPI.fail(a, BelfryHomeWords.privacyErrors, BelfryAPI.generic) }
        return b["most_active"] as? Bool ?? true
    }

    /// `POST /api/v1/privacy` with a client_id; answers the value the belfry keeps.
    public func setMostActivePrivacy(_ on: Bool, clientId: String) async throws -> Bool {
        let a = try await signed(privacyURL, method: "POST", json: BelfryHomeWords.privacyBody(mostActive: on, clientId: clientId))
        guard a.ok else { throw BelfryAPI.fail(a, BelfryHomeWords.privacyErrors, BelfryAPI.generic) }
        return a.body?["most_active"] as? Bool ?? on
    }
}
