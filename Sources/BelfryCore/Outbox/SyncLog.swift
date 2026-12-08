import Foundation

// UI-75: the log of what this app sent and received, with each one's sync state, for the
// log screen (About → Diagnostics, built when its board is ready). Plain words only: never a
// key, a secret, or the text of a message.

public struct SyncRecord: Codable, Hashable, Sendable, Identifiable {
    public enum State: String, Codable, Sendable {
        /// Not out yet (queued, or tried and waiting to be tried again).
        case waiting
        /// The relay or the belfry took it.
        case done
        /// Refused for good (REASON says why).
        case refused
        /// Cancelled on this device before it went out.
        case cancelled
        /// Events that came in.
        case received
    }
    /// The outbox item's local id, or "in-<n>" for a received batch.
    public var id: String
    public var what: String
    public var at: Int
    public var updated: Int
    public var state: State
    public var tries: Int
    public var reason: String?
    /// The outbox item it follows (retry / cancel act on it); nil for received batches.
    public var outbox: String?

    public init(id: String, what: String, at: Int, updated: Int, state: State, tries: Int = 0, reason: String? = nil, outbox: String? = nil) {
        self.id = id; self.what = what; self.at = at; self.updated = updated; self.state = state
        self.tries = tries; self.reason = reason; self.outbox = outbox
    }
}

public final class SyncLog: @unchecked Sendable {
    /// How many records are kept (the oldest go first).
    public static let keep = 500
    private let lock = NSLock()
    private var records: [SyncRecord] = []
    private var seq = 0
    private let clock: () -> Int
    /// Called (on any thread) after a change, with every record, to store them.
    public var onChange: (([SyncRecord]) -> Void)?

    public init(_ kept: [SyncRecord] = [], clock: @escaping () -> Int = { Int(Date().timeIntervalSince1970) }) {
        records = Array(kept.suffix(SyncLog.keep))
        self.clock = clock
    }

    /// Every record, newest first.
    public func all() -> [SyncRecord] { lock.lock(); defer { lock.unlock() }; return records.reversed() }

    public func queued(_ item: OutboxItem) {
        let now = clock()
        upsert(item.localId) { r in
            r = r ?? SyncRecord(id: item.localId, what: SyncLog.what(item), at: now, updated: now, state: .waiting, outbox: item.localId)
            r?.state = .waiting; r?.reason = nil; r?.updated = now
        }
    }

    /// One attempt's end: nil = taken; else the outbox's error message.
    public func attempt(_ item: OutboxItem, error: String?) {
        let now = clock()
        upsert(item.localId) { r in
            if r == nil { r = SyncRecord(id: item.localId, what: SyncLog.what(item), at: item.createdAt, updated: now, state: .waiting, outbox: item.localId) }
            r?.tries += 1
            r?.updated = now
            // taken out while it was being sent: sent if it went (the lead: it reads as sent), else it stays cancelled
            guard let m = error else { r?.state = .done; r?.reason = nil; return }
            if r?.state == .cancelled { return }
            switch Outbox.classify(m) {
            case .duplicate: r?.state = .done; r?.reason = nil
            case .failed: r?.state = .refused; r?.reason = SyncLog.plain(m)
            case .retry: r?.state = .waiting; r?.reason = SyncLog.plain(m)
            }
        }
    }

    public func cancelled(_ localId: String) {
        let now = clock()
        upsert(localId) { r in
            guard r != nil, r?.state != .done else { return }
            r?.state = .cancelled; r?.updated = now
        }
    }

    /// Taken out of the outbox without being sent (too old to send safely).
    public func dropped(_ item: OutboxItem, reason: String) {
        let now = clock()
        upsert(item.localId) { r in
            if r == nil { r = SyncRecord(id: item.localId, what: SyncLog.what(item), at: item.createdAt, updated: now, state: .cancelled, outbox: item.localId) }
            r?.state = .cancelled; r?.reason = reason; r?.updated = now
        }
    }

    /// A batch of events that came in (only their kinds are named).
    public func received(_ events: [NostrEvent]) {
        guard !events.isEmpty else { return }
        let now = clock()
        lock.lock(); seq += 1; let id = "in-\(now)-\(seq)"; lock.unlock()
        upsert(id) { r in r = SyncRecord(id: id, what: SyncLog.receivedWords(events), at: now, updated: now, state: .received) }
    }

    private func upsert(_ id: String, _ change: (inout SyncRecord?) -> Void) {
        lock.lock()
        let i = records.lastIndex { $0.id == id }
        var r = i.map { records[$0] }
        let before = r
        change(&r)
        if let r, r != before {
            if let i { records.remove(at: i) }
            records.append(r)
            if records.count > SyncLog.keep { records.removeFirst(records.count - SyncLog.keep) }
        }
        let copy = records
        let changed = r != before
        lock.unlock()
        if changed { onChange?(copy) }
    }

    // ---- words ----------------------------------------------------------------------------------

    /// What an outbox item is, in plain words (never its content).
    public static func what(_ item: OutboxItem) -> String {
        if item.dm != nil || item.wrapTo != nil { return "A direct message" }
        if let c = item.http { return apiWords(c) }
        return kindWords(item.kind, many: false)
    }

    static func apiWords(_ c: HttpCall) -> String {
        let path = URL(string: c.url)?.path ?? ""
        let j = c.json
        if path.hasSuffix("/applications") {
            if let a = j["approve"] as? Bool, j["decide"] != nil { return a ? "Accepting a request to join" : "Declining a request to join" }
            if j["vouch"] != nil { return "A vouch for a request to join" }
        }
        if path.hasSuffix("/agent-requests") { return (j["approve"] as? Bool ?? false) ? "Letting an agent in" : "Declining an agent" }
        if path.hasSuffix("/group-requests/decide") { return (j["action"] as? String) == "approve" ? "Accepting a request to a group" : "Declining a request to a group" }
        if path.contains("/events/") && path.hasSuffix("/decide") { return (j["action"] as? String) == "approve" ? "Accepting someone for an event" : "Declining someone for an event" }
        if path.hasSuffix("/group-meta") { return "A channel’s settings" }
        if path.hasSuffix("/group-roles") { return "A role in a group" }
        return "A change on the belfry"
    }

    static func kindWords(_ k: Int, many: Bool) -> String {
        switch k {
        case 9, 11, 1111, 14: return many ? "messages" : "A message"
        case 7: return many ? "reactions" : "A reaction"
        case 5, 9005: return many ? "deletions" : "A deletion"
        case 0: return many ? "profiles" : "My profile"
        case 30078: return many ? "settings and read marks" : "Read marks or a setting"
        case 9000: return many ? "people added" : "Adding someone"
        case 9001: return many ? "people removed" : "Removing someone"
        case 9002, 39000, 39001, 39002, 39003: return many ? "channel details" : "A channel’s settings"
        case 9007: return many ? "new channels" : "A new channel"
        case 9021: return many ? "requests to join" : "A request to join"
        case 9022: return many ? "people leaving" : "Leaving a channel"
        case 2101, 2100: return many ? "to-do and charter changes" : "A to-do or charter change"
        case 31922, 31923, 31925: return many ? "events and answers" : "An event or an answer to one"
        case 1985: return many ? "labels" : "A label"
        case 1059, 1060, 8572: return many ? "private messages" : "A private message"
        case 30023: return many ? "proposals" : "A proposal"
        default: return many ? "other events" : "An event"
        }
    }

    /// "12 events: 8 messages, 3 reactions, 1 other events"
    public static func receivedWords(_ events: [NostrEvent]) -> String {
        var counts = [String: Int]()
        for e in events { counts[kindWords(e.kind, many: true), default: 0] += 1 }
        let parts = counts.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }.prefix(4).map { "\($0.value) \($0.key)" }
        return (events.count == 1 ? "1 event" : "\(events.count) events") + ": " + parts.joined(separator: ", ")
    }

    /// An outbox error message in plain words: the part after "class:", cut short.
    public static func plain(_ m: String) -> String {
        let parts = m.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
        let s = parts.count == 2 && !parts[1].isEmpty ? parts[1] : m
        return String(s.prefix(120))
    }
}
