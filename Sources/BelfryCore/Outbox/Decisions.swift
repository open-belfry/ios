import Foundation

/// Accept / Decline on a request to join the belfry or an agent request (UI-71, SRV-67,
/// docs/membership.md): the decision is recorded on the device and queued as an outbox API
/// call; the row leaves "Waiting for you" at once and a refreshed list doesn't put it back
/// while the decision waits to be sent or after it was sent. It comes back when the server
/// lists it again with "failed": true (the work behind the decision failed five times; that wins
/// over any local hide), or when the call itself failed for good.
public enum Decisions {
    public static let applications = "/applications"
    public static let agentRequests = "/agent-requests"

    /// The call that decides request ID at PATH (POST {"decide": id, "approve": bool}).
    public static func call(base: String, path: String, id: Int, approve: Bool) -> HttpCall {
        HttpCall(url: base + path, json: ["decide": id, "approve": approve])
    }

    /// A host's Accept / Decline on an event's applicant through the belfry (a guest host, a
    /// co-host by role): POST /events/<d>/decide.
    /// By APPLICATION id (an application recorded at the belfry, docs/event-applications.md) or by
    /// PUBKEY (the old kind, a 9021 in the group): every decision goes this way, members' too.
    public static func eventCall(base: String, d: String, pubkey: String?, application: String? = nil, approve: Bool, ticket: String?) -> HttpCall {
        var body: [String: Any] = ["action": approve ? "approve" : "decline"]
        if let application { body["application"] = application } else if let pubkey { body["pubkey"] = pubkey }
        if let ticket { body["ticket"] = ticket }
        return HttpCall(url: base + "/events/" + d + "/decide", json: body)
    }

    /// Whether CALL decides a request (409 decided / 404 not_found then mean done).
    public static func isDecision(_ call: HttpCall) -> Bool {
        guard call.method == "POST", let path = URL(string: call.url)?.path else { return false }
        if path.hasSuffix("/decide") && path.contains("/events/") { return true }
        return (path.hasSuffix(applications) || path.hasSuffix(agentRequests)) && call.json["decide"] != nil
    }

    /// A vouch on a request to join (POST /applications {"vouch": id, "on": bool}): set to a
    /// state, so sending it twice is safe.
    public static func vouchCall(base: String, id: Int, on: Bool) -> HttpCall {
        HttpCall(url: base + applications, json: ["vouch": id, "on": on])
    }

    /// My vouches still queued: request id → on (the latest one queued wins).
    public static func queuedVouches(_ items: [OutboxItem]) -> [Int: Bool] {
        var out = [Int: Bool]()
        for i in items.sorted(by: { $0.createdAt < $1.createdAt }) where i.status == .queued {
            guard let c = i.http, URL(string: c.url)?.path.hasSuffix(applications) == true,
                  let n = c.json["vouch"] as? NSNumber, let on = c.json["on"] as? Bool else { continue }
            out[n.intValue] = on
        }
        return out
    }

    /// The request ids decided by an outbox item at PATH, split by status.
    public static func ids(_ items: [OutboxItem], path: String) -> (queued: Set<Int>, failed: Set<Int>) {
        var q = Set<Int>(), f = Set<Int>()
        for i in items {
            guard let c = i.http, URL(string: c.url)?.path.hasSuffix(path) == true,
                  let n = c.json["decide"] as? NSNumber else { continue }
            if i.status == .failed { f.insert(n.intValue) } else { q.insert(n.intValue) }
        }
        return (q, f)
    }

    /// Which ids to hide: the queued ones, and the ones decided on this device whose call did not
    /// fail for good, unless the server says the work failed.
    public static func hidden(decided: Set<Int>, items: [OutboxItem], path: String) -> Set<Int> {
        let o = ids(items, path: path)
        return o.queued.union(decided.subtracting(o.failed))
    }

    /// The request a decision in the outbox answers, as the app keys it (UI-71 / UI-78): "p:<id>"
    /// someone asking to join the belfry, "a:<id>" an agent, "g:<group>:<pubkey>" a group's
    /// request (the belfry's /group-requests/decide, or a 9000 / 9001 a moderator signs), and
    /// whether it accepts. Nil: not a decision.
    /// An event's request (a 9021 in its ev- group) is decided as the event's: POST /events/<d>/decide
    /// gives the group back by EVENTGROUP (d → its group id).
    public static func key(_ item: OutboxItem, eventGroup: (String) -> String? = { _ in nil }) -> (key: String, approve: Bool)? {
        if let c = item.http, let path = URL(string: c.url)?.path {
            let parts = path.split(separator: "/").map(String.init)
            if parts.count >= 3, parts[parts.count - 1] == "decide", parts[parts.count - 3] == "events",
               let ap = c.json["application"] as? String {
                return ("ap:\(ap)", (c.json["action"] as? String) == "approve")
            }
            if parts.count >= 3, parts[parts.count - 1] == "decide", parts[parts.count - 3] == "events",
               let pk = c.json["pubkey"] as? String, let g = eventGroup(parts[parts.count - 2]) {
                return ("g:\(g):\(pk)", (c.json["action"] as? String) == "approve")
            }
            if path.hasSuffix("/group-requests/decide"), let g = c.json["channel"] as? String, let pk = c.json["pubkey"] as? String {
                return ("g:\(g):\(pk)", (c.json["action"] as? String) == "approve")
            }
            guard let n = c.json["decide"] as? NSNumber else { return nil }
            let approve = c.json["approve"] as? Bool ?? false
            if path.hasSuffix(applications) { return ("p:\(n.intValue)", approve) }
            if path.hasSuffix(agentRequests) { return ("a:\(n.intValue)", approve) }
            return nil
        }
        guard item.kind == 9000 || item.kind == 9001,
              let h = item.tags.first(where: { $0.first == "h" && $0.count > 1 })?[1],
              let p = item.tags.first(where: { $0.first == "p" && $0.count > 1 })?[1] else { return nil }
        return ("g:\(h):\(p)", item.kind == 9000)
    }
}
