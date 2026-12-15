import Foundation

// Applications to an event as records of the belfry, a thread between the applicant and the hosts
// (open-belfry/server docs/event-applications.md at 5c602c1, EV-73 … EV-78). Nothing of it is on a
// relay: the hosts read `GET /events/<link>/applications`, write comments and reactions on one,
// and decide it by its id (`POST /events/<d>/decide {"application"}`). Only what is checked is
// kept: names as plain text cut short (never a key or an address shown), pictures only as https
// addresses, the applicant's key only as 64 hex (for deciding, never shown), ids by pattern.

/// One emoji on an application or a comment: how many, and whether I am one of them.
public struct ApplicationReaction: Codable, Hashable, Sendable {
    public var emoji: String
    public var count: Int
    public var mine: Bool
    public init(emoji: String, count: Int, mine: Bool) { self.emoji = emoji; self.count = count; self.mine = mine }

    static func list(_ v: Any?) -> [ApplicationReaction] {
        var seen = Set<String>()
        return (v as? [Any] ?? []).compactMap { x -> ApplicationReaction? in
            guard let o = x as? [String: Any], let e = o["emoji"] as? String, !e.isEmpty, e.utf16.count <= 16,
                  let n = BelfryAPI.int(o["count"]), n > 0, seen.insert(e).inserted else { return nil }
            return ApplicationReaction(emoji: e, count: n, mine: o["mine"] as? Bool ?? false)
        }.prefix(40).map { $0 }
    }

    /// LIST after I add (or take away) EMOJI: shown at once while the call waits in the outbox.
    public static func toggled(_ list: [ApplicationReaction], _ emoji: String, on: Bool) -> [ApplicationReaction] {
        var out = list
        if let i = out.firstIndex(where: { $0.emoji == emoji }) {
            guard out[i].mine != on else { return out }
            out[i].mine = on
            out[i].count += on ? 1 : -1
            if out[i].count <= 0 { out.remove(at: i) }
        } else if on {
            out.append(ApplicationReaction(emoji: emoji, count: 1, mine: true))
        }
        return out
    }
}

/// A comment on an application, by the applicant or a host.
public struct ApplicationComment: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var picture: String?
    /// `host` or `applicant`
    public var role: String
    public var at: Int
    public var text: String
    public var mine: Bool
    public var reactions: [ApplicationReaction]
    public init(id: String, name: String, picture: String?, role: String, at: Int, text: String, mine: Bool, reactions: [ApplicationReaction]) {
        self.id = id; self.name = name; self.picture = picture; self.role = role; self.at = at; self.text = text; self.mine = mine; self.reactions = reactions
    }

    static func parse(_ v: Any?) -> ApplicationComment? {
        guard let o = v as? [String: Any], let id = o["id"] as? String, EventApplicationRecord.token.test(id),
              let text = o["text"] as? String else { return nil }
        let a = o["author"] as? [String: Any] ?? [:]
        let name = EventApplicationRecord.name(a["name"])
        let role = a["role"] as? String == "host" ? "host" : "applicant"
        return ApplicationComment(id: id, name: name, picture: EventApplicationRecord.picture(a["picture"]), role: role,
                                  at: BelfryAPI.int(o["at"]) ?? 0, text: text.sliceUnits(8000), mine: o["mine"] as? Bool ?? false,
                                  reactions: ApplicationReaction.list(o["reactions"]))
    }
}

/// An application to an event (§2), as a host or the applicant reads it.
public struct EventApplicationRecord: Codable, Hashable, Sendable, Identifiable {
    public enum State: String, Codable, Sendable { case pending, approved, paid, `in`, declined }

    public var id: String
    public var eventD: String
    public var eventLink: String
    public var eventTitle: String
    public var ticket: String
    public var ticketTitle: String
    public var priced: Bool
    public var waitlist: Bool
    public var state: State
    public var answer: String
    public var created: Int
    public var lastActivity: Int
    public var decidedAt: Int?
    public var name: String
    public var picture: String?
    /// The applicant's account key (hosts only): what `/decide` takes. Never shown.
    public var pubkey: String?
    public var emailKnown: Bool
    public var reactions: [ApplicationReaction]
    /// Oldest first; empty in a list (see `commentCount`).
    public var comments: [ApplicationComment]
    public var commentCount: Int
    public var canPay: Bool

    public init(id: String, eventD: String, eventLink: String, eventTitle: String, ticket: String, ticketTitle: String, priced: Bool,
                waitlist: Bool, state: State, answer: String, created: Int, lastActivity: Int, decidedAt: Int?, name: String,
                picture: String?, pubkey: String?, emailKnown: Bool, reactions: [ApplicationReaction], comments: [ApplicationComment],
                commentCount: Int, canPay: Bool) {
        self.id = id; self.eventD = eventD; self.eventLink = eventLink; self.eventTitle = eventTitle; self.ticket = ticket
        self.ticketTitle = ticketTitle; self.priced = priced; self.waitlist = waitlist; self.state = state; self.answer = answer
        self.created = created; self.lastActivity = lastActivity; self.decidedAt = decidedAt; self.name = name; self.picture = picture
        self.pubkey = pubkey; self.emailKnown = emailKnown; self.reactions = reactions; self.comments = comments
        self.commentCount = commentCount; self.canPay = canPay
    }

    /// An application's id: `ap_` + 12 characters (opaque; a little room is left).
    static let idRx = Rx("^ap_[A-Za-z0-9]{4,40}$")
    /// An event's d / link, a ticket's d, a comment's id.
    static let token = Rx("^[A-Za-z0-9_:.…-]{1,120}$")

    static func name(_ v: Any?) -> String {
        let n = (v as? String ?? "").jsTrim().sliceUnits(80)
        return n.isEmpty ? "Somebody" : n
    }
    static func picture(_ v: Any?) -> String? {
        (v as? String).flatMap { $0.hasPrefix("https://") && ($0 as NSString).length <= 400 ? $0 : nil }
    }

    public static func parse(_ v: Any?) -> EventApplicationRecord? {
        guard let o = v as? [String: Any], let id = o["id"] as? String, idRx.test(id) else { return nil }
        let ev = o["event"] as? [String: Any] ?? [:]
        let t = o["ticket"] as? [String: Any] ?? [:]
        let p = o["person"] as? [String: Any] ?? [:]
        let d = ev["d"] as? String ?? "", link = ev["link"] as? String ?? d
        guard token.test(d), token.test(link) else { return nil }
        let ticket = t["d"] as? String ?? ""
        let title = (t["title"] as? String ?? "").jsTrim().sliceUnits(80)
        let pk = (o["pubkey"] as? String).flatMap { isHex64($0) ? $0 : nil }
        let comments = (o["comments"] as? [Any] ?? []).compactMap(ApplicationComment.parse).prefix(1000)
        let created = BelfryAPI.int(o["created"]) ?? 0
        return EventApplicationRecord(
            id: id, eventD: d, eventLink: link, eventTitle: (ev["title"] as? String ?? "").jsTrim().sliceUnits(120),
            ticket: token.test(ticket) ? ticket : "", ticketTitle: title.isEmpty ? "Ticket" : title, priced: t["priced"] as? Bool ?? false,
            waitlist: o["waitlist"] as? Bool ?? false, state: State(rawValue: o["state"] as? String ?? "") ?? .pending,
            answer: (o["answer"] as? String ?? "").sliceUnits(2000), created: created,
            lastActivity: BelfryAPI.int(o["last_activity"]) ?? BelfryAPI.int(o["updated"]) ?? created,
            decidedAt: BelfryAPI.int(o["decided_at"]), name: name(p["name"]), picture: picture(p["picture"]), pubkey: pk,
            emailKnown: o["email_known"] as? Bool ?? false, reactions: ApplicationReaction.list(o["reactions"]),
            comments: Array(comments), commentCount: BelfryAPI.int(o["comment_count"]) ?? comments.count,
            canPay: o["can_pay"] as? Bool ?? false)
    }

    /// Waiting for a host's word.
    public var open: Bool { state == .pending }
}

/// An application of the old kind still waiting on the relay (a 9021): decided by `pubkey`.
public struct EarlierApplication: Codable, Hashable, Sendable, Identifiable {
    public var pubkey: String
    public var name: String
    public var ticket: String?
    public var waitlist: Bool
    public var answer: String
    public var created: Int
    public var id: String { pubkey }
    public init(pubkey: String, name: String, ticket: String?, waitlist: Bool, answer: String, created: Int) {
        self.pubkey = pubkey; self.name = name; self.ticket = ticket; self.waitlist = waitlist; self.answer = answer; self.created = created
    }

    static func parse(_ v: Any?) -> EarlierApplication? {
        guard let o = v as? [String: Any], let pk = o["pubkey"] as? String, isHex64(pk) else { return nil }
        let p = o["person"] as? [String: Any] ?? [:]
        let t: String? = (o["ticket"] as? String) ?? ((o["ticket"] as? [String: Any])?["d"] as? String)
        return EarlierApplication(pubkey: pk, name: EventApplicationRecord.name(p["name"]),
                                  ticket: t.flatMap { EventApplicationRecord.token.test($0) ? $0 : nil },
                                  waitlist: o["waitlist"] as? Bool ?? false, answer: (o["answer"] as? String ?? "").sliceUnits(2000),
                                  created: BelfryAPI.int(o["created"]) ?? 0)
    }
}

/// The hosts' list of an event (`GET /events/<link>/applications`), kept per event on the phone.
public struct HostApplications: Codable, Hashable, Sendable {
    public var applications: [EventApplicationRecord]
    public var earlier: [EarlierApplication]
    public var at: Int
    public init(applications: [EventApplicationRecord], earlier: [EarlierApplication], at: Int) {
        self.applications = applications; self.earlier = earlier; self.at = at
    }

    public static func parse(_ b: [String: Any], at: Int) -> HostApplications {
        var seen = Set<String>(), seenPk = Set<String>()
        let apps = (b["applications"] as? [Any] ?? []).compactMap(EventApplicationRecord.parse).filter { seen.insert($0.id).inserted }
            .sorted { $0.lastActivity > $1.lastActivity }
        let earlier = (b["earlier"] as? [Any] ?? []).compactMap(EarlierApplication.parse).filter { seenPk.insert($0.pubkey).inserted }
        return HostApplications(applications: Array(apps.prefix(500)), earlier: Array(earlier.prefix(500)), at: at)
    }

    /// Waiting for a host: pending records and the old kind.
    public var waiting: Int { applications.filter(\.open).count + earlier.count }
}

/// The calls of the hosts' side, and the applicant's `/apply` with `answer`.
public enum EventApplicationCalls {
    static func base(_ api: String, _ link: String) -> String { api + "/events/" + MailThreads.encodeURIComponent(link) }

    /// A host's comment on application ID (outbox; `client_id` added there).
    public static func comment(api: String, link: String, id: String, text: String) -> HttpCall {
        HttpCall(url: base(api, link) + "/applications/" + id + "/comments", json: ["text": text])
    }

    /// A host's reaction on application ID, or on one of its comments.
    public static func react(api: String, link: String, id: String, emoji: String, comment: String?, remove: Bool) -> HttpCall {
        var j: [String: Any] = ["emoji": emoji]
        if let comment { j["comment"] = comment }
        if remove { j["remove"] = true }
        return HttpCall(url: base(api, link) + "/applications/" + id + "/react", json: j)
    }

    /// The application id and the comment text of a queued comment call, if CALL is one.
    public static func queuedComment(_ call: HttpCall) -> (id: String, text: String)? {
        let parts = (URL(string: call.url)?.path ?? "").split(separator: "/").map(String.init)
        guard parts.count >= 3, parts[parts.count - 1] == "comments", parts[parts.count - 3] == "applications",
              let t = call.json["text"] as? String else { return nil }
        return (parts[parts.count - 2], t)
    }

    /// The application id, emoji, comment and on/off of a queued reaction call, if CALL is one.
    public static func queuedReaction(_ call: HttpCall) -> (id: String, emoji: String, comment: String?, on: Bool)? {
        let parts = (URL(string: call.url)?.path ?? "").split(separator: "/").map(String.init)
        guard parts.count >= 3, parts[parts.count - 1] == "react", parts[parts.count - 3] == "applications",
              let e = call.json["emoji"] as? String else { return nil }
        return (parts[parts.count - 2], e, call.json["comment"] as? String, !(call.json["remove"] as? Bool ?? false))
    }
}

extension BelfryAPI {
    /// The hosts' list of applications to an event (records and the old kind). Codes: `not_host`,
    /// `not_found`, `unsupported`.
    public func eventApplications(link: String) async throws -> HostApplications {
        let a = try await signed(eventsBase + "/" + MailThreads.encodeURIComponent(link) + "/applications")
        guard a.ok, let b = a.body else { throw BelfryAPI.eventFail(a, "The applications could not be read. Try again.", Self.applicationErrors) }
        return HostApplications.parse(b, at: Int(Date().timeIntervalSince1970))
    }

    /// One application with its whole thread, as a host reads it.
    public func eventApplication(link: String, id: String) async throws -> EventApplicationRecord {
        let a = try await signed(eventsBase + "/" + MailThreads.encodeURIComponent(link) + "/applications/" + id)
        guard a.ok, let b = a.body, let r = EventApplicationRecord.parse(b) else {
            throw BelfryAPI.eventFail(a, "The application could not be read. Try again.", Self.applicationErrors)
        }
        return r
    }

    /// Apply for TICKET with ANSWER (docs/event-applications.md §3): recorded at the belfry, nothing
    /// on the relay. Answers the application's id when the belfry gives one.
    @discardableResult
    func applyEvent(d: String, ticket: String, answer: String, clientId: String) async throws -> String? {
        let a = try await signed(eventsBase + "/" + d + "/apply", method: "POST", json: ["ticket": ticket, "answer": answer, "client_id": clientId])
        if !a.ok { throw BelfryAPI.eventFail(a, "Your application did not go through. Try again.") }
        return (a.body?["application"] as? String).flatMap { EventApplicationRecord.idRx.test($0) ? $0 : nil }
    }

    static let applicationErrors: [String: String] = [
        "not_host": "Only the event’s hosts see its applications.",
        "unknown": "This application is no longer there.",
        "unsupported": "This belfry can’t keep applications yet.",
        "use_app": "Decide in the app.",
        "too_many": "Too many at once. Wait a little and try again.",
    ]
}
