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
    public static func eventCall(base: String, d: String, pubkey: String, approve: Bool, ticket: String?) -> HttpCall {
        var body: [String: Any] = ["pubkey": pubkey, "action": approve ? "approve" : "decline"]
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
}
