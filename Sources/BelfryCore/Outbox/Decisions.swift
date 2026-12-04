import Foundation

/// Accept / Decline on a request to join the belfry or an agent request (UI-71, SRV-67,
/// docs/membership.md): the decision is recorded on the device and queued as an outbox API
/// call; the row leaves "Waiting for you" at once and a refreshed list doesn't put it back
/// while the decision waits to be sent or after it was sent. It comes back when the server
/// lists it again with "failed": true (the work behind the decision failed five times), or when
/// the call itself failed for good.
public enum Decisions {
    public static let applications = "/applications"
    public static let agentRequests = "/agent-requests"

    /// The call that decides request ID at PATH (POST {"decide": id, "approve": bool}).
    public static func call(base: String, path: String, id: Int, approve: Bool) -> HttpCall {
        HttpCall(url: base + path, json: ["decide": id, "approve": approve])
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
