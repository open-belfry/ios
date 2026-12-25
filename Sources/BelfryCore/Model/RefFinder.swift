import Foundation

// A link to a message or a to-do this phone does not hold (the lead, 2026-12-25): the groups relay
// is asked for it by id, on a signed-in connection, before anything is said about it.

public struct RefFinder {
    public enum Found: Equatable, Sendable {
        case found
        /// A complete answer without it: it is not there.
        case missing
        /// No complete answer (offline, not signed in there yet, silence): nothing can be said.
        case unknown
    }

    /// One question to the groups relay: the events up to a complete answer, nil without one
    /// (`SyncEngine.queryPaged`, which asks only after sign-in).
    let ask: ([[String: Any]]) async -> [NostrEvent]?
    public init(ask: @escaping ([[String: Any]]) async -> [NostrEvent]?) { self.ask = ask }

    /// The thing itself with its group's `h`; its replies; what was done to it (edits, deletions,
    /// a to-do's steps).
    static func filters(group: String, id: String) -> [[String: Any]] {
        [["ids": [id], "#h": [group]],
         ["kinds": [1111], "#E": [id], "#h": [group]],
         ["kinds": [5, 9005, 1010, 2101], "#e": [id], "#h": [group]]]
    }

    /// ID in GROUP, and everything needed to show it: a reply comes with its thread.
    public func find(group: String, id: String) async -> (found: Found, events: [NostrEvent]) {
        guard isHex64(id) else { return (.missing, []) }
        guard var got = await ask(RefFinder.filters(group: group, id: id)) else { return (.unknown, []) }
        got = got.filter { $0.tag("h") == group }
        guard let it = got.first(where: { $0.id == id }) else { return (.missing, got) }
        if it.kind == 1111, let root = it.tag("E"), isHex64(root), root != id {
            // without its thread a reply can't be shown: half an answer is no answer
            guard let thread = await ask(RefFinder.filters(group: group, id: root)) else { return (.unknown, got) }
            got += thread.filter { $0.tag("h") == group }
        }
        return (.found, got)
    }
}
