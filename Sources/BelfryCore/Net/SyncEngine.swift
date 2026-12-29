import Foundation
import Network

// The sync engine (SPEC 4-5, 19.50): the one owner of every socket of the session (groups, main and
// the signer's), subscriptions with overlapping `since`, the outbox flushed in lanes per relay,
// wake-ups (network back or changed, foreground, 15 s watchdog), each socket asked for a pong when
// quiet, a dead one dropped and opened again (1, 2, 4, 8, 16, then 30 s).
// In local-only (demo) mode nothing leaves the device and the engine plays the relay's part.

public enum AccessState: String, Sendable { case unknown, ok, denied }

public final class SyncEngine: @unchecked Sendable {
    public static let kindsGroups = [0, 39000, 39001, 39002, 9, 1111, 1010, 7, 9007, 9002, 9008, 9000, 9001, 9005, 9021, 9022, 1068, 1018, 5, 1985, 30078, 2100, 2101, 2102, 2103, 31925, 8534, 8535, 8536, 8538]
    public static let kindsMain = [0, 31922, 31923, 31925, 30023, 30402, 5]
    public static let clientTag: Tag = ["client", "belfry-ios"]
    /// On a queued item only, never sent: it waits until the item named by this local id is out
    /// (CH-109: the old place's "moved" goes after the new place's 2100, also when it names no id).
    public static let afterTag = "belfry-after"

    public let config: BelfryConfig
    public let db: Database
    public let signer: Signer
    public let localOnly: Bool
    public let attachmentsDir: URL
    /// Guest mode (SPEC 19.26): while reading, nothing is queued, signed for a request or uploaded.
    public let guestMode = GuestModeGate()

    private let lock = NSLock()
    private var events = [String: NostrEvent]()
    private var maxAtByKind = [Int: Int]()
    private var maxProfileExtrasAt = 0
    private var maxEncForMeAt = 0
    private var maxEncGroupAt = 0
    private var outbox = [String: OutboxItem]()
    private var relays = [Target: Relay]()
    private var attempts = [Target: Int]()
    private var connecting = Set<Target>()
    private var lastCreatedAt = 0
    private var flushing = false
    private var flushAgain = false
    private var enqueuedDuringFlush = false
    private var started = false
    private var stopped = false
    private var watchdog: Timer?
    private let monitor = NWPathMonitor()
    private var pathKey = ""
    private var opening = [Target: Task<Relay, Error>]()
    private var retryStep = 0
    private var retryPending = false
    /// Batch incoming live relay events into SQLite transactions instead of committing per frame.
    private var incoming = [NostrEvent]()
    private var incomingScheduled = false
    /// Each send's steps and timing (SPEC 19.50): the line under a message, About → Diagnostics.
    public let trace = SendTrace()
    /// MSG-105: when what is addressed to me arrives and when it shows, CLOSED subscriptions (About →
    /// Diagnostics). Kinds, times and delays only: no content, no key, nobody's pubkey.
    public let arrivals = SendTrace()
    private var arrivedAt = [String: Date]()
    /// Kinds whose arrival is timed: format 3's keys, messages, packs; gift wraps.
    static let timedKinds: Set<Int> = [Enc.key, Enc.msg, Enc.pack, 1059]
    /// The time an event addressed to me arrived on a live socket in this run (nil: not timed).
    public func arrived(_ id: String) -> Date? { lock.withLock { arrivedAt[id] } }
    public static func clock(_ at: Int) -> String {
        let f = DateFormatter(); f.dateFormat = "HH:mm:ss"
        return f.string(from: Date(timeIntervalSince1970: TimeInterval(at)))
    }
    /// UI-75: what this app sent and received with each one's state (kv "sync-log").
    public let log: SyncLog
    private var logSaveDue = false
    private var _online = true
    public var online: Bool { lock.lock(); defer { lock.unlock() }; return _online }
    /// Tests: as without a network.
    func setOnline(_ up: Bool) { lock.lock(); _online = up; lock.unlock() }
    private var _access: AccessState = .unknown
    public var access: AccessState { lock.lock(); defer { lock.unlock() }; return _access }
    public private(set) var relayStates = [String: Relay.State]()
    private var cache: (version: Int, list: [NostrEvent])?
    public private(set) var version = 0

    /// An unsigned DM rumor queued for old-style wrapping: lets DirectMessages upgrade to sealed
    /// or hold if encryption state changed while waiting offline.
    public var wrapDm: ((OutboxItem, NostrEvent, String) async throws -> NostrEvent?)?
    /// An old-style copy (its rumor), right before it goes on the socket: throws when it may not leave
    /// any more. Signing it and waiting for the connection may have taken longer than an answer counts.
    public var mayLeave: ((OutboxItem, NostrEvent) async throws -> Void)?

    /// Something changed (events, outbox, status): views read again. Called on any thread.
    public var onChange: (() -> Void)?
    /// An outbox item went out (with its event) or failed for good.
    public var onSent: ((OutboxItem, NostrEvent?) -> Void)?
    public var onFailed: ((OutboxItem) -> Void)?
    /// The channels' receipts (38576, docs/receipts.md §2), fed by every event that arrives.
    public let receipts: ReceiptBook
    /// New events arrived (after storing).
    public var onNewEvents: (([NostrEvent]) -> Void)?
    /// A belfry call from the outbox was answered 2xx (its body): the app refreshes what it changed.
    public var onCallDone: ((HttpCall, Data) -> Void)?
    /// A relay answered the live subscription (EOSE).
    public var onEOSE: ((Target) -> Void)?
    /// Makes an HTTP request (tests, the demo); nil = URLSession. Returns the body and the status.
    public var transport: ((URLRequest) async throws -> (Data, Int))?

    public init(config: BelfryConfig, db: Database, signer: Signer, localOnly: Bool, attachmentsDir: URL) {
        self.config = config
        self.db = db
        self.receipts = ReceiptBook(db: db)
        self.signer = signer
        self.localOnly = localOnly
        self.attachmentsDir = attachmentsDir
        self.log = SyncLog(db.get("sync-log", as: [SyncRecord].self) ?? [])
        let me = signer.pubkey
        for e in db.allEvents() {
            guard let old = takeWord(e, GroupTies.Came(at: 0)) else { continue }
            for id in old { events[id] = nil }
            events[e.id] = e
            if e.kind == 39000, let d = e.tag("d") { knownGroups.insert(d) }
            if e.pubkey == me && e.createdAt > lastCreatedAt { lastCreatedAt = e.createdAt }
            if e.createdAt > (maxAtByKind[e.kind] ?? 0) { maxAtByKind[e.kind] = e.createdAt }
            if e.kind == 30078 && e.createdAt > maxProfileExtrasAt && e.hasTag("d", Derive.profileD) { maxProfileExtrasAt = e.createdAt }
            if (e.kind == Enc.key || e.kind == Enc.msg || e.kind == Enc.pack), e.createdAt > maxEncForMeAt, e.hasTag("p", me), e.tag("h") == nil { maxEncForMeAt = e.createdAt }
            if (e.kind == Enc.key || e.kind == Enc.msg), e.createdAt > maxEncGroupAt, e.tag("h") != nil { maxEncGroupAt = e.createdAt }
        }
        // stopped between "the event is stored" and "the item is dropped": what the log already
        // holds as sent is not queued again (it would show twice until it was sent once more)
        let sentBefore = db.get("outbox-sent", as: [String: String].self) ?? [:]
        for o in db.outbox() {
            if let id = sentBefore[o.localId], events[id] != nil { db.dropOutbox(o.localId); continue }
            if SyncEngine.openedGeneral(o) || o.uncheckedReceipt { db.dropOutbox(o.localId); continue }
            // what an older build queued in an application's thread or a hosts' group: a message
            // stays as not sent, a seen mark or a receipt goes (the lead, 23 Dec)
            if AppGroups.refuses(tags: o.tags) {
                guard AppGroups.keepsUnsent(kind: o.kind, content: o.content) else { db.dropOutbox(o.localId); continue }
                var held = o; held.status = .failed; held.error = AppGroups.notSent
                outbox[o.localId] = held
                continue
            }
            outbox[o.localId] = o
        }
        if let b = signer as? BunkerSigner {
            b.onRequest = { [weak self] m, secs in if secs >= 1 { self?.trace.note("signer \(m) \(SendTrace.secs(secs))") } }
        }
        log.onChange = { [weak self] _ in self?.saveLogSoon() }
    }

    /// The log is stored at most every 2 s.
    private func saveLogSoon() {
        lock.lock(); let due = logSaveDue; logSaveDue = true; lock.unlock()
        guard !due else { return }
        DispatchQueue.global().asyncAfter(deadline: .now() + 2) { [weak self] in
            guard let self else { return }
            self.lock.lock(); self.logSaveDue = false; self.lock.unlock()
            self.db.set("sync-log", Array(self.log.all().reversed()))
        }
    }

    /// The signer's socket, when the signer is the belfry's (NIP-46): owned here with the others.
    var bunker: BunkerSigner? { signer as? BunkerSigner }

    public var me: String { signer.pubkey }

    private func changed() {
        lock.lock(); version += 1; lock.unlock()
        onChange?()
    }

    // ---- the log ----------------------------------------------------------------------------------

    /// All events, with queued outbox items shown as if published (gift wraps and self-encrypted items excluded).
    public func snapshot() -> [NostrEvent] {
        lock.lock(); defer { lock.unlock() }
        if let c = cache, c.version == version { return c.list }
        var list = Array(events.values)
        // a group the relay's own key speaks of: nobody else's word of it counts
        if let key = relayKeys[config.groupsRelay], !key.isEmpty {
            let words = 39000...39003
            let own = Set(list.lazy.filter { words.contains($0.kind) && $0.pubkey == key }.compactMap(SyncEngine.wordOf))
            list.removeAll { words.contains($0.kind) && $0.pubkey != key && own.contains(SyncEngine.wordOf($0) ?? "") }
        }
        for o in outbox.values where o.signed == nil && o.encryptToMe != true && o.wrapTo == nil { list.append(shownWaiting(o.asEvent(me: me))) }
        cache = (version, list)
        return list
    }

    /// A waiting step about something that is out by now names it by the id it got: else a new
    /// to-do for Ben showed on nobody between the to-do's going out and the step's (the lock is held).
    private func shownWaiting(_ e: NostrEvent) -> NostrEvent {
        func local(_ t: Tag) -> Bool { t.count > 1 && t[0] == "e" && t[1].hasPrefix("local-") }
        guard e.tags.contains(where: local) else { return e }
        let m = sentAs ?? (db.get("outbox-sent", as: [String: String].self) ?? [:])
        sentAs = m
        var x = e
        x.tags = e.tags.map { t in
            guard local(t), let id = m[t[1]] else { return t }
            var n = t; n[1] = id; return n
        }
        return x
    }

    /// Goes up with every change of what `snapshot()` holds: the same number, the same events.
    public var dataVersion: Int { lock.lock(); defer { lock.unlock() }; return version }

    public func outboxItems() -> [OutboxItem] {
        lock.lock(); defer { lock.unlock() }
        return outbox.values.sorted { $0.createdAt != $1.createdAt ? $0.createdAt < $1.createdAt : $0.localId < $1.localId }
    }

    public func pending(_ id: String) -> OutboxItem? {
        lock.lock(); defer { lock.unlock() }
        return outbox[id]
    }

    /// Stores events (signatures checked for relay events), returns the new ones.
    @discardableResult
    public func add(_ list: [NostrEvent], verify: Bool = true) -> [NostrEvent] { add(list, verify: verify, came: [:]) }
    /// CAME: how the relay's words of groups (39000-39003) came, by id. ASKED: when the question went out these answer (0: not told).
    @discardableResult
    func add(_ list: [NostrEvent], verify: Bool = true, came: [String: GroupTies.Came], asked: UInt64 = 0) -> [NostrEvent] {
        // from here until the log has them and says so, no decision is taken about these groups
        let metas = list.compactMap(SyncEngine.wordOf)
        if !metas.isEmpty { lock.withLock { holdMeta(metas) } }
        defer { if !metas.isEmpty { releaseMeta(metas) } }
        // known ids first: a replayed subscription (a reconnect) costs no signature checks
        let now = GroupTies.Came(asked: asked)
        lock.lock()
        let fresh = list.filter { events[$0.id] == nil }
        // one that is held, said again
        if !metas.isEmpty { for e in list where SyncEngine.wordOf(e) != nil { if let h = events[e.id] { _ = takeWord(h, came[e.id] ?? now) } } }
        lock.unlock()
        guard !fresh.isEmpty else { return [] }
        var ok = verify ? fresh.filter(\.isValid) : fresh
        // §17.2: a clear event of a private group after its first key never counts
        if let refuse = encRefuse { ok = ok.filter { !refuse($0) } }
        lock.lock()
        var unseen = [NostrEvent](), replaced = [String](), before = [NostrEvent]()
        let me = signer.pubkey
        for e in ok where events[e.id] == nil {
            guard let old = takeWord(e, came[e.id] ?? now) else { continue }
            before += old.compactMap { events[$0] }
            for id in old { events[id] = nil; unwritten[id] = nil }
            replaced += old
            unseen.append(e)
            events[e.id] = e
            unwritten[e.id] = e
            if e.createdAt > (maxAtByKind[e.kind] ?? 0) { maxAtByKind[e.kind] = e.createdAt }
            if e.kind == 30078 && e.createdAt > maxProfileExtrasAt && e.hasTag("d", Derive.profileD) { maxProfileExtrasAt = e.createdAt }
            if (e.kind == Enc.key || e.kind == Enc.msg || e.kind == Enc.pack), e.createdAt > maxEncForMeAt, e.hasTag("p", me), e.tag("h") == nil { maxEncForMeAt = e.createdAt }
            if (e.kind == Enc.key || e.kind == Enc.msg), e.createdAt > maxEncGroupAt, e.tag("h") != nil { maxEncGroupAt = e.createdAt }
        }
        // I was put in a group, the first time or again after I was taken out: what was written there
        // meanwhile lies before the marks (MSG-115). Found by the act itself (9000 names me, my own 9021)
        // or by a member list that has me again.
        let lists = unseen.contains { $0.kind == 39002 && $0.hasTag("p", me) } ? events.values.filter { $0.kind == 39002 } + before.filter { $0.kind == 39002 } : []
        let back = unseen.compactMap { e -> String? in
            switch e.kind {
            case 9000 where e.hasTag("p", me): return e.tag("h")
            case 9021 where e.pubkey == me: return e.tag("h")
            case 39002 where e.hasTag("p", me):
                guard let d = e.tag("d"), let was = lists.filter({ $0.id != e.id && $0.tag("d") == d && $0.createdAt <= e.createdAt }).max(by: { $0.createdAt < $1.createdAt }) else { return nil }
                return was.hasTag("p", me) ? nil : d
            default: return nil
            }
        }
        // groups this device hears of for the first time (added to a closed group, a new channel)
        var learned = [String]()
        for e in unseen where e.kind == 39000 { if let d = e.tag("d"), knownGroups.insert(d).inserted { learned.append(d) } }
        let askHistory = !learned.isEmpty && authedAnswer.contains(.groups)
        // my own events from another device: what I write next comes after them (a profile of
        // the same second would tie, and the lower id would win over mine)
        if let newest = unseen.filter({ $0.pubkey == me }).map(\.createdAt).max(), newest > lastCreatedAt { lastCreatedAt = newest }
        lock.unlock()
        guard !unseen.isEmpty else { return [] }
        // the one it replaces goes once this one is written: a restart finds the same one
        if writeOwed(), !replaced.isEmpty { db.deleteEvents(replaced) }
        if verify { log.received(unseen) }
        receipts.take(unseen)
        changed()
        onNewEvents?(unseen)
        if askHistory { historyOf(learned) }
        // (the first read from the beginning brings every old 9000: it reads those groups anyway)
        if !back.isEmpty, !localOnly, db.get(SyncEngine.caughtUpKey(.groups), as: Int.self) != nil || unseen.contains(where: { $0.createdAt > madeAt - 300 }) { cameBack(Set(back)) }
        return unseen
    }

    // ---- the relay's words of a group (39000-39003) on their way into the log ----

    /// How many of a kind and a group came and are not in the log yet (received, buffered, being checked or
    /// stored); how often one was done; and the newest of each by each key.
    private var pendingMeta = [String: Int](), doneMeta = [String: Int]()
    private var newestMeta = [String: GroupTies]()
    /// "39002:<group>"; nil: another kind.
    private static func wordOf(_ e: NostrEvent) -> String? { (39000...39003).contains(e.kind) ? e.tag("d").map { "\(e.kind):\($0)" } : nil }
    /// Under the lock, these two.
    private func holdMeta(_ groups: [String]) { for h in groups { pendingMeta[h, default: 0] += 1 } }
    /// E is to be kept: the ids it replaces. Nil: another copy of the same second stands, E is not kept. So
    /// there is one winner for everything that reads the log, also after a restart.
    private func takeWord(_ e: NostrEvent, _ c: GroupTies.Came) -> [String]? {
        guard let w = SyncEngine.wordOf(e) else { return [] }
        let k = e.pubkey + ":" + w
        if e.kind == 39002, c.live || c.asked > 0 { membersSaid.insert(k) }
        guard var n = newestMeta[k], n.second >= e.createdAt else { newestMeta[k] = GroupTies(e, c); return [] }
        if n.second > e.createdAt { return [] }
        let was = n.id
        n.hear(e, c)
        newestMeta[k] = n
        return n.id != e.id ? nil : was == e.id ? [] : [was]
    }
    /// How the newest 39000 of H by KEY stands (tests).
    func newest39000(_ h: String, by key: String) -> GroupTies? { lock.withLock { newestMeta[key + ":39000:" + h] } }
    /// The same of its member list.
    func newestMembers(_ h: String, by key: String) -> GroupTies? { lock.withLock { newestMeta[key + ":39002:" + h] } }
    /// The member lists the relays said anything of since the app started, older ones too: by key and group.
    private var membersSaid = Set<String>()
    /// For typing, which asks nothing: the relay itself said H's member list since the app started (one from the
    /// disk may be one of two that stood open), none is on its way, nor are there two of one second the relay
    /// was not asked about since.
    func membersSettled(_ h: String) -> Bool {
        let w = "39002:" + h
        return lock.withLock { relayKeys[config.groupsRelay].map { membersSaid.contains($0 + ":" + w) } == true && (pendingMeta[w] ?? 0) == 0 && !newestMeta.contains { !$0.value.settled && $0.key.hasSuffix(":" + w) } }
    }
    /// The member list of H that counts, given GOT, the relay's (KEY) whole answer to a question sent at SENT
    /// (all of GOT is in the log by now): the newest by its key, given now or held, so an older one never brings
    /// back who was removed; nil when the relay gives this account none. ASKAGAIN: another list came since, or this answer brought a second one of the
    /// same second: what is there now, the next answer says.
    func memberList(_ h: String, in got: [NostrEvent], by key: String, sent: UInt64) async -> (list: NostrEvent?, askAgain: Bool) {
        guard (try? await settleMeta(h, 39002)) != nil else { return (nil, true) }
        let own = got.filter { $0.kind == 39002 && $0.tag("d") == h && $0.pubkey == key && $0.isValid }
        guard let t = newestMembers(h, by: key) else { return (nil, !own.isEmpty) }
        let ids = Set(own.map(\.id))
        if t.seen.contains(where: { !ids.contains($0.key) && $0.value >= sent }) { return (nil, true) }
        if own.isEmpty { return (nil, false) }
        guard t.settled, let list = lock.withLock({ events[t.id] }) else { return (nil, true) }
        return (list, false)
    }
    private func releaseMeta(_ groups: [String]) {
        lock.withLock {
            for h in groups {
                doneMeta[h, default: 0] += 1
                let n = (pendingMeta[h] ?? 1) - 1
                pendingMeta[h] = n > 0 ? n : nil
            }
        }
    }
    /// Nil while a 39000 of H is on its way; else a number that is another one once a further one came through.
    private func metaState(_ h: String, _ kind: Int = 39000) -> Int? {
        let w = "\(kind):\(h)"
        return lock.withLock { (pendingMeta[w] ?? 0) > 0 ? nil : (doneMeta[w] ?? 0) }
    }
    /// Until every 39000 (KIND) of H that came is in the log.
    private func settleMeta(_ h: String, _ kind: Int = 39000) async throws -> Int {
        if let n = metaState(h, kind) { return n }
        flushIncoming()
        let end = Date().addingTimeInterval(SyncEngine.groupReadTimeout)
        while true {
            if let n = metaState(h, kind) { return n }
            guard Date() < end else { throw BelfryError.relay(SyncEngine.groupUnread) }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
    }
    /// Of these 39000s, the groups whose newest held one by the relay's KEY it is, with none on its way.
    private func newestSaid(_ list: [NostrEvent], by key: String) -> [String] {
        lock.withLock {
            list.compactMap { e in
                guard let held = events[e.id], held.kind == 39000, held.pubkey == key, let h = held.tag("d"),
                      (pendingMeta["39000:" + h] ?? 0) == 0, newestMeta[key + ":39000:" + h]?.id == e.id else { return nil }
                return h
            }
        }
    }

    /// Held in memory and not on the disk yet: a write that failed (the disk was full) is tried again with
    /// the next events, every 15 s, and before a mark moves. Known ids are skipped when they come again,
    /// so without this they were gone after a restart, with the mark past them.
    private var unwritten = [String: NostrEvent]()
    /// Everything held is on the disk now. False: it is not, and no mark or position may move.
    @discardableResult
    func writeOwed() -> Bool {
        let list = lock.withLock { () -> [NostrEvent] in
            unwritten = unwritten.filter { events[$0.key] != nil } // refused or deleted meanwhile
            return Array(unwritten.values)
        }
        if list.isEmpty { return true }
        guard db.write(list) else { arrivals.note("not written to this phone: \(list.count) events, tried again"); return false }
        lock.withLock { for e in list { unwritten[e.id] = nil } }
        return true
    }

    /// The newest member profile extras (kind 30078, d = belfry:profile) held (SPEC 19.9).
    func latestProfileExtras() -> Int {
        lock.lock(); defer { lock.unlock() }
        return maxProfileExtrasAt
    }

    public func latest(_ kinds: [Int]) -> Int {
        lock.lock(); defer { lock.unlock() }
        var m = 0
        for k in kinds { if let v = maxAtByKind[k], v > m { m = v } }
        return m
    }

    /// Newest format-3 people event (8571/8572/8573) addressed to me (excludes private-group #h events).
    public func latestEncForMe() -> Int { lock.withLock { maxEncForMeAt } }
    /// Newest format-3 private-group event (8571/8572 with #h).
    public func latestEncForGroups() -> Int { lock.withLock { maxEncGroupAt } }

    // ---- the outbox -------------------------------------------------------------------------------

    func nextCreatedAt() -> Int {
        lock.lock(); defer { lock.unlock() }
        lastCreatedAt = Outbox.nextCreatedAt(last: lastCreatedAt)
        return lastCreatedAt
    }

    /// Groups nothing is written in (archived or deleted, SPEC 19.30): the app sets them from its
    /// snapshot. Only an unarchiving 9002 passes.
    public func setLocked(_ ids: Set<String>) { lock.lock(); lockedGroups = ids; lock.unlock() }
    private var lockedGroups = Set<String>()

    @discardableResult
    /// BASE: D replaces something whole (`Rebase`): the JSON it was changed from; AUTHORS: whose copies count.
    public func enqueue(_ d: Draft, attachments: [Attachment] = [], over base: String? = nil, by authors: [String]? = nil, fills: [String]? = nil) -> String {
        // guest mode: nothing is sent and the Join sheet opens (but a card topic's plain post)
        if d.target != .groups ? guestMode.refuse() : guestMode.refuse(kind: d.kind, tags: d.tags, fileTypes: attachments.map(\.mime)) { return "" }
        lock.lock(); let locked = lockedGroups; lock.unlock()
        if GroupLock.refuses(d, locked: locked) { return "" }
        // quietly: a seen mark or a receipt is nothing the person did (the lead, 23 Dec)
        if AppGroups.refuses(tags: d.tags) { return "" }
        var item = OutboxItem(target: d.target, kind: d.kind, content: d.content, tags: d.tags + [SyncEngine.clientTag],
                              createdAt: nextCreatedAt(), attachments: attachments)
        item.base = base
        item.baseAuthors = authors
        item.baseFills = fills
        put(item, fresh: true)
        flushSoon()
        return item.localId
    }

    /// A call to the belfry's API queued like an event (SPEC 19.37): DISPLAY is the change it
    /// makes as the log should show it until the relay has the result (a 9002 for a channel's
    /// settings); CALL is made, NIP-98 signed, when the item's turn comes.
    @discardableResult
    public func enqueueCall(_ call: HttpCall, display: Draft) -> String {
        if guestMode.refuse() { return "" }
        lock.lock(); let locked = lockedGroups; lock.unlock()
        if GroupLock.refuses(display, locked: locked) { return "" }
        if AppGroups.refuses(tags: display.tags) { return "" }
        var item = OutboxItem(target: .api, kind: display.kind, content: display.content, tags: display.tags,
                              createdAt: nextCreatedAt(), http: call)
        // the same client_id on every try: the belfry does it once (docs/retries.md)
        item.http = call.withClientId(item.localId)
        put(item, fresh: true)
        flushSoon()
        return item.localId
    }

    /// A call to the belfry's API made at once, NOT through the outbox (an answer the person
    /// waits for, e.g. deleting an e-mail thread): returns the status and body. On a 2xx, DISPLAY
    /// is shown (in memory) until the relay's own copy arrives. Throws when there is no answer.
    public func callNow(_ call: HttpCall, display: Draft) async throws -> (status: Int, body: Data) {
        try guestMode.check()
        let (data, status) = localOnly && transport == nil ? (Data("{}".utf8), 200) : try await signedRequest(call.url, method: call.method, json: call.json)
        if (200..<300).contains(status) {
            let id = "call-" + UUID().uuidString
            let at = nextCreatedAt()
            lock.lock()
            events[id] = NostrEvent(id: id, pubkey: me, createdAt: at, kind: display.kind, tags: display.tags, content: display.content)
            outboxVersion += 1
            lock.unlock()
            changed()
        }
        return (status, data)
    }

    /// Signs D and publishes it at once, NOT through the outbox (a button's press, SPEC 19.36):
    /// throws when it can't be sent; stored and shown once the relay took it.
    @discardableResult
    public func publishNow(_ d: Draft) async throws -> NostrEvent {
        try guestMode.check()
        // as in the outbox: nothing is written in an application's thread or a hosts' group
        if AppGroups.refuses(tags: d.tags) { throw BelfryError.relay(AppGroups.notSent) }
        let template = EventTemplate(kind: d.kind, content: d.content, tags: d.tags + [SyncEngine.clientTag], createdAt: nextCreatedAt())
        // format 3 (§24a): a press in a private group is encrypted into the group like any group
        // event, or refused while encryption can't tell; never clear
        if d.target == .groups {
            if online, writeMode(template) == .plain { try await readGroup(of: template) }
            switch writeMode(template) {
            case .hold: throw BelfryError.relay("timeout: encryption isn’t ready on this device yet")
            case .enc:
                guard online else { throw BelfryError.relay("timeout: offline") }
                guard let wrap = groupWrap, let w = try await wrap(template) else { throw BelfryError.relay("timeout: encryption isn’t ready on this device yet") }
                for b in w.before { try await publish(.groups, try await signer.sign(b)) }
                if !w.before.isEmpty, let K = w.event.tags.first(where: { $0.count > 1 && $0[0] == "d" })?[1] { groupBeforeOut?(K) }
                try await publish(.groups, try await signer.sign(w.event))
                var shown = NostrEvent(pubkey: me, createdAt: template.createdAt, kind: template.kind, tags: template.tags, content: template.content)
                shown.id = shown.computedId
                lock.lock(); outboxVersion += 1; lock.unlock()
                add([shown], verify: false)
                return shown
            case .plain: break
            }
        }
        let ev = try await signer.sign(template)
        if !localOnly {
            guard online else { throw BelfryError.relay("timeout: offline") }
            // signing can take seconds (a remote signer): still clear now?
            if d.target == .groups, writeMode(template) != .plain { throw BelfryError.relay("timeout: encryption isn’t ready on this device yet") }
            try await publish(d.target, ev, group: d.target == .groups ? template : nil)
        }
        lock.lock(); outboxVersion += 1; lock.unlock() // my own action: shown at once
        add([ev], verify: false)
        return ev
    }

    /// A signed event published at once (not through the outbox): throws when it can't be.
    public func publishSigned(_ ev: NostrEvent, _ t: Target) async throws {
        guard !localOnly else { return }
        guard online else { throw BelfryError.relay("timeout: offline") }
        try await publish(t, ev)
    }

    /// A self-encrypted Nostr event (pins, settings, read state): queued synchronously offline with
    /// plaintext `content`, encrypted via NIP-44 to myself at send time so offline changes never drop.
    @discardableResult
    public func enqueueEncryptedToMe(_ d: Draft, over base: String? = nil) -> String {
        if guestMode.refuse() { return "" }
        var item = OutboxItem(target: d.target, kind: d.kind, content: d.content, tags: d.tags + [SyncEngine.clientTag],
                              createdAt: nextCreatedAt(), encryptToMe: true)
        // one of the same still waiting is replaced; what it was changed from stays the base
        if let base, let name = d.tags.first(where: { $0.first == "d" }) {
            item.base = base
            for w in outboxItems().filter({ $0.kind == d.kind && $0.tags.contains(name) && $0.signed == nil }).reversed() {
                if let b = w.base { item.base = b }
                cancel(w.localId)
            }
        }
        put(item, fresh: true)
        flushSoon()
        return item.localId
    }

    /// An unsigned DM rumor queued to be NIP-59 wrapped to RECIPIENT at send time (after encryption
    /// gates allowed old-style NIP-17): survives offline and retries without dropping the bubble.
    @discardableResult
    public func enqueueDmWrap(_ rumor: NostrEvent, to recipient: String, asGuest: Bool? = nil) -> String {
        if guestMode.refuse() { return "" }
        let item = OutboxItem(target: .main, kind: 1059, content: rumor.json, tags: [["p", recipient]],
                              createdAt: nextCreatedAt(), dm: rumor.id, wrapTo: recipient, asGuest: asGuest)
        put(item, fresh: true)
        flushSoon()
        return item.localId
    }

    @discardableResult
    public func enqueueSigned(_ ev: NostrEvent, target: Target, dm: String?, asGuest: Bool? = nil, oldWay: NostrEvent? = nil) -> String {
        if guestMode.refuse() { return "" }
        var item = OutboxItem(target: target, kind: ev.kind, content: ev.content, tags: ev.tags, createdAt: ev.createdAt, signed: ev, dm: dm)
        item.asGuest = asGuest
        item.oldWay = oldWay?.json
        put(item, fresh: true)
        flushSoon()
        return item.localId
    }

    /// Version-1 key events (docs/encrypted.md §12, §17.13): written only while the belfry's format
    /// is KNOWN to be 1, read on this run. `hold`: unknown or stale (nothing leaves, tried again
    /// after the read). `never`: format 3 (nothing leaves, what waited is dropped). No closure
    /// (no encryption engine) counts as unknown.
    public enum V1Writes: Sendable { case allowed, hold, never }
    public var v1Writes: (() -> V1Writes)?
    /// Reads belfry.json again (the app's); the gate is asked again after it.
    public var v1Refresh: (() async -> Void)?
    public func v1Gate() -> V1Writes { v1Writes?() ?? .hold }

    /// THE writer of every version-1 key event. Nil: not queued (the format is not known to be 1).
    @discardableResult
    public func enqueueV1Key(_ ev: NostrEvent, dm: String? = nil) -> String? {
        switch v1Gate() {
        case .never: dropV1Keys(); return nil
        case .hold: return nil
        case .allowed: break
        }
        if guestMode.refuse() { return nil }
        let item = OutboxItem(target: .main, kind: ev.kind, content: ev.content, tags: ev.tags, createdAt: ev.createdAt, signed: ev, dm: dm, v1key: true)
        put(item, fresh: true)
        flushSoon()
        return item.localId
    }

    /// Format 3: the version-1 KEY events still waiting are dropped. Never a person's message.
    @discardableResult
    public func dropV1Keys() -> Int {
        let gone = outboxItems().filter(\.isV1Key)
        for o in gone {
            log.dropped(o, reason: "format 3: no version-1 key event is sent")
            drop(o.localId)
        }
        return gone.count
    }

    /// The demo's screenshots: an outbox item in a given state (a refused settings change).
    public func demoPut(_ item: OutboxItem) { put(item) }

    /// Bumped by every change of the outbox (my own actions): the app's snapshot follows it at once.
    public private(set) var outboxVersion = 0

    func put(_ item: OutboxItem, fresh: Bool = false) {
        lock.lock()
        outbox[item.localId] = item
        outboxVersion += 1
        if fresh && flushing { enqueuedDuringFlush = true }
        lock.unlock()
        db.putOutbox(item)
        if fresh { log.queued(item) }
        changed()
    }

    /// Writes ITEM back only if it is still in the outbox, checked and written under one lock. False: it is gone.
    @discardableResult
    func putIfPresent(_ item: OutboxItem) -> Bool {
        lock.lock()
        guard let cur = outbox[item.localId] else { lock.unlock(); return false }
        // a pass's copy is older than the key its send made: the key stays
        var item = item
        for i in item.attachments.indices where item.attachments[i].key == nil {
            if let had = cur.attachments.first(where: { $0.file == item.attachments[i].file && $0.key != nil }) {
                item.attachments[i].key = had.key; item.attachments[i].nonce = had.nonce
            }
        }
        if cur == item { lock.unlock(); return true }
        outbox[item.localId] = item
        outboxVersion += 1
        // stored inside the lock, so a drop after it removes this row too
        db.putOutbox(item)
        lock.unlock()
        changed()
        return true
    }

    /// The key and nonce a private group's file is encrypted under: made once, stored on the outbox
    /// item BEFORE the first upload, the same on every later try ("a retry never makes a new event id").
    /// Safe only while the bytes under them never change: the queued file is read as it is on every
    /// try. Anything that re-encodes or replaces that file must make a new key (clear `key` / `nonce`).
    func fileKey(_ localId: String, _ file: String) -> (key: Data, nonce: Data) {
        lock.lock(); defer { lock.unlock() }
        guard var cur = outbox[localId], let i = cur.attachments.firstIndex(where: { $0.file == file }) else {
            return (Crypto.random(32), Crypto.random(12))
        }
        if let k = cur.attachments[i].key.flatMap({ Data(hex: $0) }), let n = cur.attachments[i].nonce.flatMap({ Data(hex: $0) }),
           k.count == 32, n.count == 12 { return (k, n) }
        let k = Crypto.random(32), n = Crypto.random(12)
        cur.attachments[i].key = k.hex; cur.attachments[i].nonce = n.hex
        outbox[localId] = cur
        db.putOutbox(cur)
        return (k, n)
    }

    /// A sent item: its event enters the log and the item leaves the outbox in ONE step (one lock,
    /// one version), so no snapshot ever holds both (shown twice) or neither (gone for a moment).
    /// The database follows; a restart between its two writes is undone when the outbox is loaded
    /// (`init`: an item the log already holds as sent is not queued again).
    /// ID: what it was sent as, noted in the same step: what waits behind it names it by that from then on.
    private func settle(_ item: OutboxItem, as ev: NostrEvent?, id: String?) {
        lock.lock()
        let sent = id.map { noteSentAs(item.localId, $0) }
        if let ev { events[ev.id] = ev; unwritten[ev.id] = ev }
        let gone = outbox.removeValue(forKey: item.localId)
        outboxVersion += 1
        version += 1
        let others = gone?.dm.map { dm in outbox.values.contains { $0.dm == dm } } ?? false
        lock.unlock()
        if let sent { db.set("outbox-sent", sent) }
        if ev != nil { writeOwed() }
        if let gone, !others { trace.forget(gone.dm ?? gone.localId) }
        db.dropOutbox(item.localId)
        onChange?()
    }

    func drop(_ localId: String) {
        lock.lock()
        let gone = outbox.removeValue(forKey: localId)
        outboxVersion += 1
        let others = gone?.dm.map { dm in outbox.values.contains { $0.dm == dm } } ?? false
        lock.unlock()
        if let gone, !others { trace.forget(gone.dm ?? gone.localId) }
        db.dropOutbox(localId)
        changed()
    }

    public func retry(_ localId: String) {
        lock.lock()
        guard var item = outbox[localId] else { lock.unlock(); return }
        lock.unlock()
        item.status = .queued
        item.error = nil
        put(item, fresh: true)
        flushSoon()
    }

    /// Removes a queued item that has not gone out (a reaction taken back before it was sent).
    public func cancel(_ localId: String) { log.cancelled(localId); drop(localId) }

    /// Takes ITEM out without sending it, with a record in the log.
    func dropWithRecord(_ item: OutboxItem, reason: String) { log.dropped(item, reason: reason); drop(item.localId) }

    public func flushSoon() { Task { await self.flush() } }

    /// "Not sent yet · Retry": every socket asked now, the backoff forgotten, a fresh 30 s, a pass at once.
    public func retryNow() {
        lock.lock(); attempts = [:]; unsigned = [:]; holdOff = [:]; retryStep = 0; lock.unlock()
        trace.restart()
        wake()
    }

    /// SPEC 19.50: 1 s, 2 s, 4 s, 8 s, 16 s, then every 30 s.
    public static let steps: [TimeInterval] = [1, 2, 4, 8, 16, 30]
    /// The outbox's own passes (UI-66, shared ruling): the same start, then at most once a minute
    /// once an item says "Not sent"; it keeps trying quietly and becomes sent if it goes out later.
    public static let outboxSteps: [TimeInterval] = [1, 2, 4, 8, 16, 30, 60]
    static func outboxStep(_ n: Int) -> TimeInterval { outboxSteps[min(max(n, 0), outboxSteps.count - 1)] }
    static func step(_ n: Int) -> TimeInterval { steps[min(max(n, 0), steps.count - 1)] }

    /// A pass left items to try again: the next one after 1, 2, 4… s (not the 15 s watchdog).
    private func retrySoon() {
        lock.lock()
        if retryPending || stopped { lock.unlock(); return }
        retryPending = true
        let delay = SyncEngine.outboxStep(retryStep)
        retryStep += 1
        lock.unlock()
        DispatchQueue.global().asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self else { return }
            self.lock.lock()
            self.retryPending = false
            let gone = self.stopped
            self.lock.unlock()
            if !gone { self.flushSoon() }
        }
    }

    /// A receipt that was refused or is out of tries is forgotten, silently (receipts.md §2 "a
    /// failure is silent", §3 the same): no mark, no Why, no count. True: UPDATED was one.
    @discardableResult
    func receiptUpdate(_ updated: OutboxItem) -> Bool {
        guard updated.receiptGivesUp else { return false }
        if pending(updated.localId) != nil { drop(updated.localId) }
        return true
    }

    /// The clock of the ten minutes in SPEC 19.119 (tests move it).
    var outboxNow: () -> Int = { Int.now }

    public func flush() async {
        lock.lock()
        if stopped { lock.unlock(); return }
        if flushing { flushAgain = true; lock.unlock(); return }
        flushing = true
        flushAgain = false
        enqueuedDuringFlush = false
        lock.unlock()
        // a set-to-a-state call older than the belfry's memory of it is dropped, not sent
        let cutoff = Int(Date().timeIntervalSince1970) - HttpCall.replayWindow
        for o in outboxItems() where o.http?.setsState == true && o.createdAt < cutoff {
            log.dropped(o, reason: "older than a day: not sent")
            drop(o.localId)
        }
        // version-1 key events leave only while the format is known to be 1 (asked again per pass:
        // one queued a minute ago does not leave after the belfry switched)
        let gate = v1Gate()
        if gate == .never { dropV1Keys() }
        let items = outboxItems().filter { gate == .allowed || !$0.isV1Key }
        let result = await OutboxPass.run(items, onSent: { item, ev in
            // persist and drop each sent item incrementally so a crash/kill mid-pass never replays it
            self.noteSetUp(item) // before the item is gone from the outbox
            self.settle(item, as: item.signed == nil && item.wrapTo == nil ? ev : nil, id: item.http == nil ? ev?.id : nil)
            self.onSent?(item, ev)
        }, onUpdate: { updated in
            if self.receiptUpdate(updated) { return }
            var updated = updated
            // what its send wrote on it meanwhile stays: the pass's copy is older
            if let cur = self.pending(updated.localId), cur.base != nil || Rebase.needsBase(cur) {
                var c = cur
                c.status = updated.status; c.tries = updated.tries; c.error = updated.error
                updated = c
            }
            if Outbox.waitsToBeListed(updated.error), updated.notListedAt == nil { updated.notListedAt = self.outboxNow() }
            // only if it is still queued: a cancel that lands meanwhile is never undone
            guard self.putIfPresent(updated) else { return }
            if updated.status == .failed { self.onFailed?(updated) }
        }, current: { self.pending($0.localId) }) { item in
            if !self.localOnly && !self.online { return .error("timeout: offline") }
            if self.holdsNow() { return .error("timeout: offline") }
            let id = item.dm ?? item.localId
            let label = SendTrace.label(item)
            let outcome: SendOutcome
            let local = self.localOnly
            do { outcome = .ok(try await self.send(item) { if !local { self.trace.step(id, label: label, $0) } }) }
            catch let e as BelfryError { outcome = .error(Outbox.refusal(e.relayMessage, of: item, now: self.outboxNow())) }
            catch { outcome = .error(NetWords.reason(error)) }
            if !self.localOnly { self.traceEnd(item, id, outcome) }
            if case .error(let m) = outcome { self.log.attempt(item, error: m) } else { self.log.attempt(item, error: nil) }
            return outcome
        }
        lock.lock()
        if !result.sent.isEmpty { retryStep = 0 }
        let isStopped = stopped
        lock.unlock()
        if !result.stalled.isEmpty && (!localOnly || localHold) && !isStopped { retrySoon() }
        lock.lock()
        flushing = false
        // a newly enqueued item in another lane runs at once, never waiting behind a stalled item's backoff
        let again = !stopped && (enqueuedDuringFlush || (flushAgain && result.items.allSatisfy { $0.status == .failed || $0.tries == 0 }))
        enqueuedDuringFlush = false
        lock.unlock()
        if again { await flush() }
    }

    /// The trace's end of one attempt: "OK", "refused" or "retry (<class>)"; a direct message
    /// whose other wraps still wait goes on.
    private func traceEnd(_ item: OutboxItem, _ id: String, _ outcome: SendOutcome) {
        var said = "OK"
        var retry = false
        if case .error(let m) = outcome {
            switch Outbox.classify(m) {
            case .duplicate: said = "OK"
            case .failed: said = "refused"
            case .retry: said = "retry (" + String(String(m.split(separator: ":").first ?? "").prefix(24)) + ")"; retry = true
            }
        }
        lock.lock()
        let others = item.dm.map { dm in outbox.values.contains { $0.dm == dm && $0.localId != item.localId && $0.status == .queued } } ?? false
        lock.unlock()
        trace.end(id, said, left: retry || others)
    }

    /// What a queued item was sent as (local id → event id), for the items queued behind it that
    /// name it by `e`. Kept (the newest 200) so a step still waiting after a restart finds it.
    func noteSent(_ local: String, as id: String) { // tests
        let m = lock.withLock { () -> [String: String] in version += 1; return noteSentAs(local, id) }
        db.set("outbox-sent", m)
    }
    /// Under the lock; the caller stores what it gives back.
    private func noteSentAs(_ local: String, _ id: String) -> [String: String] {
        var m = sentAs ?? (db.get("outbox-sent", as: [String: String].self) ?? [:])
        m[local] = id
        if m.count > 200 { for k in m.keys.sorted().prefix(m.count - 200) { m[k] = nil } }
        sentAs = m
        return m
    }
    private var sentAs: [String: String]?

    /// TAGS with every `e` that names a queued item by its local id replaced by the id it was sent
    /// as. Still queued: this one waits its turn ("hold:"); gone unsent: it can never be sent.
    /// The same for a `moved-to`'s id (CH-109), and an `afterTag` is taken out once what it names is out.
    func resolveLocal(_ tags: [Tag]) throws -> [Tag] {
        // where a tag holds a local id
        func at(_ t: Tag) -> Int? {
            if t.count > 1, t[0] == "e" || t[0] == SyncEngine.afterTag, t[1].hasPrefix("local-") { return 1 }
            if t.count > 2, t[0] == "moved-to", t[2].hasPrefix("local-") { return 2 }
            return nil
        }
        guard tags.contains(where: { at($0) != nil }) else { return tags }
        lock.lock()
        let m = sentAs ?? (db.get("outbox-sent", as: [String: String].self) ?? [:])
        sentAs = m
        let waiting = Set(outbox.keys)
        lock.unlock()
        return try tags.compactMap { t -> Tag? in
            guard let i = at(t) else { return t }
            if let id = m[t[i]] {
                if t[0] == SyncEngine.afterTag { return nil }
                var n = t; n[i] = id; return n
            }
            if waiting.contains(t[i]) { throw BelfryError.relay("hold: waits for what it is about") }
            throw BelfryError.relay("invalid: what it is about was never sent")
        }
    }

    private func send(_ item: OutboxItem, step: @escaping (String) -> Void = { _ in }) async throws -> NostrEvent? {
        if let call = item.http {
            step(SendState.sign)
            // signed now, not when queued; a 4xx that isn't 401 / 408 / 429 fails for good
            // the demo (local only, no transport): nothing leaves the device
            let (data, status) = localOnly && transport == nil ? (Data("{}".utf8), 200) : try await signedRequest(call.url, method: call.method, json: call.json)
            if let err = call.outcome(status: status, body: data) { throw BelfryError.relay(err) }
            onCallDone?(call, data)
            // the change stays shown (in memory) until the relay's own copy arrives
            let shown = item.asEvent(me: me)
            lock.lock(); events["call-" + item.localId] = NostrEvent(id: "call-" + item.localId, pubkey: shown.pubkey, createdAt: shown.createdAt,
                                                                       kind: shown.kind, tags: shown.tags, content: shown.content); lock.unlock()
            return nil
        }
        if let made = item.signed {
            // a sealed wrap whose letterbox changed while it waited is sealed again (sealed.md 9);
            // one that may not leave yet throws and stays
            let signed = try await reseal?(item) ?? made
            if localOnly {
                // tests: the relay refuses this one
                if let why = localRefuse?(signed) { throw BelfryError.relay(why) }
                return signed
            }
            var before: (() async throws -> Void)?
            if let r = item.oldWay {
                guard let rumor = NostrEvent.from(json: r) else { throw BelfryError.relay("invalid: malformed dm rumor") }
                before = { [weak self] in try await self?.mayLeave?(item, rumor) }
            }
            do {
                try await publish(item.target, signed, step: step, before: before)
            } catch let e as BelfryError where Outbox.classify(e.relayMessage) == .duplicate {
                onPublished?(signed)
                throw e
            }
            onPublished?(signed)
            return signed
        }
        if let recipient = item.wrapTo {
            guard let rumor = NostrEvent.from(json: item.content) else { throw BelfryError.relay("invalid: malformed dm rumor") }
            // if the conversation became sealed while offline, let DirectMessages seal/hold it instead
            let wrapped: NostrEvent
            var before: (() async throws -> Void)?
            if let sealedWrap = try await wrapDm?(item, rumor, recipient) {
                wrapped = sealedWrap
            } else {
                step(SendState.prepare)
                wrapped = try await GiftWrap.wrap(rumor, to: recipient, signer: signer)
                before = { [weak self] in try await self?.mayLeave?(item, rumor) }
            }
            if localOnly {
                if let why = localRefuse?(wrapped) { throw BelfryError.relay(why) }
                if recipient == me { add([wrapped], verify: false) }
                return wrapped
            }
            try await publish(item.target, wrapped, step: step, before: before)
            onPublished?(wrapped)
            return wrapped
        }
        var content = item.content
        // a step queued behind the to-do it is about (CH-110: "New to-do for Ben" offline) names it
        // by its local id until it is out
        var tags = try resolveLocal(item.tags)
        // format 3: a write in a private group is encrypted, or waits; decided BEFORE any upload
        // an application's thread or a hosts' group: nothing leaves, whatever queued it
        if AppGroups.refuses(tags: tags) { throw BelfryError.relay(AppGroups.notSent) }
        let written = EventTemplate(kind: item.kind, content: content, tags: tags, createdAt: item.createdAt)
        var mode = item.target == .groups ? writeMode(written) : .plain
        if item.target == .groups, mode == .plain, !localOnly {
            step(SendState.relayWait)
            try await readGroup(of: written)
            mode = writeMode(written)
        }
        if mode == .hold { throw BelfryError.relay(SyncEngine.encHold) }
        // something of mine that is replaced whole: what is there now, before anything is uploaded
        let whole = !localOnly && (item.base != nil || Rebase.needsBase(item))
        var now = item
        var newest: Copy?, latest: Int?
        if whole {
            step(SendState.relayWait)
            let there = try await copies(item, encrypted: mode == .enc)
            newest = there.newest; latest = there.latest
            // it went out before, and what the relay had then was never read
            if mode != .enc, let s = now.sent {
                let mine = there.relay.first { $0.id == s.id }
                switch Rebase.next(base: item.base, mine: s.mine, on: s.on, at: s.at, answer: there.relay.first.map { ($0.at, $0.content) }, given: mine != nil, ok: false, later: true, own: item.encryptToMe == true) {
                case .out:
                    replaced(by: now)
                    return (mine ?? there.relay.first)?.event
                case .first: break
                case .on(let l):
                    now.content = l; now.attachments = []; now.sent = nil
                    content = l
                    try keep(now)
                case .notSent(let l):
                    now.content = l; now.attachments = []; now.sent = nil
                    try keep(now)
                    throw BelfryError.relay(SyncEngine.changedElsewhere)
                }
            }
        }
        let before = mode == .enc ? nil : now.sent // its picture is uploaded already
        if let before { content = before.mine }
        for a in before == nil ? now.attachments : [] {
            let file = attachmentsDir.appendingPathComponent(a.file)
            let url: String
            var x: String?
            if localOnly {
                url = item.kind == 0 ? "https://demo.belfry.sh/avatar-\(a.file).jpg" : file.absoluteString
            } else {
                guard let data = try? Data(contentsOf: file) else { continue }
                // §23: a private group's file is encrypted on the device before upload
                if mode == .enc {
                    // the same key on every try: same bytes, same address, same message id
                    let (k, n) = fileKey(item.localId, a.file)
                    let (cipher, f) = try DmFiles.prepare(data, mime: a.mime, name: a.name, key: k, nonce: n)
                    let cx = Crypto.sha256(cipher).hex
                    step(SendState.uploading(0, Int64(cipher.count)))
                    let u = try await upload(cipher, name: "file", mime: "application/octet-stream", sha: cx) { sent, total in step(SendState.uploading(sent, total)) }
                    var imeta: Tag = ["imeta", "url \(u)", "m \(a.mime)", "size \(a.size)", "x \(cx)", "ox \(f.ox)",
                                      "encryption-algorithm aes-gcm", "decryption-key \(f.key)", "decryption-nonce \(f.nonce)"]
                    if let w = a.width, let hh = a.height { imeta.append("dim \(w)x\(hh)") }
                    imeta.append("alt \(a.name)")
                    tags.append(imeta)
                    content = content.isEmpty ? u : content + "\n" + u
                    continue
                }
                x = Crypto.sha256(data).hex
                step(SendState.uploading(0, Int64(data.count)))
                url = try await upload(data, name: a.name, mime: a.mime, sha: x!) { sent, total in step(SendState.uploading(sent, total)) }
            }
            if item.kind == 0 {
                // profile avatar upload: replace `picture` in the kind-0 JSON object
                var obj = (JSON.parse(content) as? [String: Any]) ?? [:]
                obj["picture"] = url
                content = JSON.encode(obj)
                continue
            }
            var imeta: Tag = ["imeta", "url \(url)", "m \(a.mime)", "size \(a.size)"]
            if let x { imeta.append("x \(x)") }
            if let w = a.width, let h = a.height { imeta.append("dim \(w)x\(h)") }
            imeta.append("alt \(a.name)")
            tags.append(imeta)
            content = content.isEmpty ? url : content + "\n" + url
        }
        // what the person made of it, before it is put on what is there
        var made = content
        let made0 = tags
        for _ in 1...3 {
            content = made
            var at = item.createdAt
            if whole {
                content = Rebase.content(base: item.base, new: content, current: newest?.content, fills: item.baseFills ?? [])
                guard let date = Rebase.date(change: at, current: latest, now: .now) else { throw BelfryError.relay(SyncEngine.datedAhead) }
                at = date
                tags = newest.map { Rebase.tags(made0, onto: $0.tags) } ?? made0
            }
            if item.encryptToMe == true {
                step(SendState.prepare)
                content = try await signer.nip44Encrypt(peer: me, plaintext: content)
            }
            step(SendState.sign)
            let template = EventTemplate(kind: item.kind, content: content, tags: tags, createdAt: at)
            // format 3 in a private group: the key's envelopes first, then the write as an 8572; what this
            // device keeps and shows is the write itself (the rumor), as the group's members will open it
            if mode == .enc {
                guard let wrap = groupWrap, let w = try await wrap(template) else { throw BelfryError.relay(SyncEngine.encHold) }
                for b in w.before { try await publish(.groups, try await signer.sign(b), step: step) }
                if !w.before.isEmpty, let K = w.event.tags.first(where: { $0.count > 1 && $0[0] == "d" })?[1] { groupBeforeOut?(K) }
                try await publish(.groups, try await signer.sign(w.event), step: step)
                var shown = NostrEvent(pubkey: me, createdAt: template.createdAt, kind: template.kind, tags: template.tags, content: template.content)
                shown.id = shown.computedId
                // into the log when the item leaves the outbox (`settle`), never beside it
                return shown
            }
            let ev = try await signer.sign(template)
            if localOnly {
                synthesizeRelayEvents(ev)
                return ev
            }
            // decided before the uploads and the signature, which can take minutes: a group that became
            // private meanwhile never gets it in clear; the next try encrypts it, files included
            if item.target == .groups, writeMode(template) != .plain { throw BelfryError.relay(SyncEngine.encHold) }
            guard whole else {
                try await publish(item.target, ev, step: step, group: item.target == .groups ? template : nil)
                return ev
            }
            // kept before it goes: whatever happens now, a later try knows what this one was put on
            now.sent = OutboxItem.Sent(on: newest?.content ?? "{}", id: ev.id, at: at, mine: made)
            try keep(now)
            var ok = true
            do {
                try await publish(item.target, ev, step: step, group: item.target == .groups ? template : nil)
            } catch let e as BelfryError where Outbox.classify(e.relayMessage) == .duplicate {
                ok = false // "I have a newer one"
            } catch let e as BelfryError {
                // refused, or it never left: the next try is a first one
                if !SyncEngine.mayHaveArrived(e.relayMessage) { now.sent = nil; try keep(now) }
                throw e
            }
            // an OK does not say that it was kept: another device may have written between the question and this
            guard let there = try? await copies(item, encrypted: false) else { throw BelfryError.relay(SyncEngine.mineUnread) }
            // where several people each have their own (a channel's settings), the latest counts: mine is there, but
            // with a later one by another of them nobody reads it
            let given = there.relay.contains { $0.id == ev.id } && !there.relay.contains { $0.event.pubkey != ev.pubkey && $0.at > at }
            switch Rebase.next(base: item.base, mine: made, on: newest?.content ?? "{}", at: at, answer: there.relay.first.map { ($0.at, $0.content) }, given: given, ok: ok, later: false, own: item.encryptToMe == true) {
            case .out:
                replaced(by: now)
                guard !given, let theirs = there.relay.first, theirs.at >= at else { return ev }
                return theirs.event
            case .first: now.sent = nil
            case .on(let l), .notSent(let l):
                made = l
                now.content = l; now.attachments = []; now.sent = nil
            }
            try keep(now)
            newest = there.newest; latest = there.latest
        }
        throw BelfryError.relay(SyncEngine.mineUnread)
    }
    static let changedElsewhere = "error: This was changed elsewhere meanwhile. Try again puts your change on it."
    /// The event was on the socket and no answer came: nobody knows whether the relay has it.
    static func mayHaveArrived(_ m: String) -> Bool { ["timeout: the relay did not answer", "timeout: replaced", "connection closed"].contains(m) }
    /// ITEM as it stands now; one that was taken back meanwhile goes no further.
    private func keep(_ item: OutboxItem) throws {
        guard putIfPresent(item) else { throw BelfryError.relay("hold: taken back") }
    }

    /// ITEM went out: its fields leave every older change of the same event that waits or was refused, so that
    /// Try again brings back only what nothing newer has replaced. One with nothing left is dropped, silently.
    private func replaced(by item: OutboxItem) {
        func name(_ i: OutboxItem) -> String? { i.tags.first { $0.count > 1 && $0[0] == "d" }?[1] }
        let newerBase = Rebase.object(item.base ?? "{}"), newer = Rebase.object(item.content)
        for old in outboxItems() where old.localId != item.localId && old.createdAt < item.createdAt && old.target == item.target && old.kind == item.kind
            && name(old) == name(item) && old.signed == nil && old.wrapTo == nil && old.http == nil {
            let base = Rebase.object(old.base ?? "{}"), was = Rebase.object(old.content)
            guard let left = Rebase.left(olderBase: base, older: was, newerBase: newerBase, newer: newer, fills: item.baseFills ?? []) else {
                drop(old.localId)
                continue
            }
            if Rebase.same(left, was) { continue }
            var o = old
            o.content = JSON.encode(left)
            // the picture is another one by now: not uploaded for nothing
            if o.kind == 0, !Rebase.same(left["picture"], was["picture"]) { o.attachments = [] }
            _ = putIfPresent(o)
        }
    }

    static let datedAhead = "what is there now carries a later date than the relay takes yet"
    static let mineUnread = "timeout: the relay did not say what is there now"
    /// A copy of something replaced whole, its content readable.
    struct Copy { let event: NostrEvent, content: String; var id: String { event.id }; var at: Int { event.createdAt }; var tags: [Tag] { event.tags } }
    /// The copies of what ITEM replaces whole: those the relay gives, the newest first; the one a write is put on,
    /// the relay's newest, or a held one when it gives none (nil: there is none); and the latest date of them all,
    /// which the write has to pass. A newer one held here may never have been stored there. The relay is asked, signed in, up to its end: "none" is an answer; no
    /// answer: the write waits and is tried again.
    /// ENCRYPTED: in a private group the relay can't tell which event it is; the copy in the log counts.
    private func copies(_ item: OutboxItem, encrypted: Bool) async throws -> (relay: [Copy], newest: Copy?, latest: Int?) {
        let d = item.tags.first { $0.count > 1 && $0[0] == "d" }?[1]
        let authors = Set(item.baseAuthors ?? []).union([me])
        func fits(_ e: NostrEvent) -> Bool { e.kind == item.kind && authors.contains(e.pubkey) && (d == nil || e.tag("d") == d) }
        func newer(_ a: NostrEvent, _ b: NostrEvent) -> Bool { a.createdAt != b.createdAt ? a.createdAt > b.createdAt : a.id < b.id }
        var found = [NostrEvent]()
        if !encrypted {
            let r = try await relay(item.target), number = r.connectionNumber
            try await r.untilSignedIn()
            var f: [String: Any] = ["kinds": [item.kind], "authors": authors.sorted()]
            if let d { f["#d"] = [d] }
            let got = await r.queryOutcome([f], timeout: SyncEngine.groupReadTimeout)
            // refused, not unanswered: what holds for a refused write holds here (19.119, else "Not sent")
            if !got.eose, got.why.hasPrefix("restricted") || got.why.hasPrefix("blocked") { throw BelfryError.relay(got.why) }
            guard got.eose, r.authed || r.authSigner == nil, r.connectionNumber == number else { throw BelfryError.relay(SyncEngine.mineUnread) }
            found = got.events.filter { fits($0) && $0.isValid }.sorted(by: newer)
            add(found)
        }
        func read(_ e: NostrEvent) async throws -> Copy {
            Copy(event: e, content: item.encryptToMe == true ? try await signer.nip44Decrypt(peer: me, payload: e.content) : e.content)
        }
        var out = [Copy]()
        for e in found { out.append(try await read(e)) }
        let held = lock.withLock { Array(events.values) }.filter(fits).min(by: newer)
        if let first = out.first { return (out, first, max(first.at, held?.createdAt ?? 0)) }
        guard let held else { return (out, nil, nil) }
        return (out, try await read(held), held.createdAt)
    }

    /// Local-only mode: what the relay would publish for 9007 / 9002 / 9000.
    private func synthesizeRelayEvents(_ ev: NostrEvent) {
        guard let h = ev.tag("h"), ev.kind == 9007 || ev.kind == 9002 else { return }
        let meta = ev.tags.filter { ["name", "about", "picture"].contains($0.first ?? "") }
        var out = [NostrEvent]()
        if ev.kind == 9002 || !meta.isEmpty {
            out.append(NostrEvent(id: Crypto.sha256("meta-" + ev.id).hex, pubkey: ev.pubkey, createdAt: ev.createdAt, kind: 39000, tags: [["d", h]] + meta, content: ""))
        }
        if ev.kind == 9007 {
            out.append(NostrEvent(id: Crypto.sha256("members-" + ev.id).hex, pubkey: ev.pubkey, createdAt: ev.createdAt, kind: 39002, tags: [["d", h], ["p", ev.pubkey]], content: ""))
        }
        add(out, verify: false)
    }

    // ---- Blossom, NIP-98 -------------------------------------------------------------------------

    public func upload(_ data: Data, name: String, mime: String, sha: String, progress: ((Int64, Int64) -> Void)? = nil) async throws -> String {
        try guestMode.checkUpload(mime: mime)
        let auth = try await signer.sign(Actions.blossomAuth(sha256: sha, name: name))
        guard let url = URL(string: config.blossom + "/upload") else { throw BelfryError.network("upload failed (no file server)") }
        var req = URLRequest(url: url, timeoutInterval: 120)
        req.httpMethod = "PUT"
        req.setValue("Nostr " + Data(auth.json.utf8).base64EncodedString(), forHTTPHeaderField: "Authorization")
        req.setValue(mime, forHTTPHeaderField: "Content-Type")
        let (body, resp) = try await URLSession.shared.upload(for: req, from: data, delegate: progress.map { UploadProgress($0) })
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 || status == 201, let obj = try? JSONSerialization.jsonObject(with: body) as? [String: Any], let u = obj["url"] as? String else {
            throw BelfryError.network("upload failed (\(status))")
        }
        return u
    }

    /// A request with a NIP-98 Authorization header signed by the member.
    public func signedRequest(_ urlString: String, method: String = "GET", json: [String: Any]? = nil) async throws -> (Data, Int) {
        guard let url = URL(string: urlString) else { throw BelfryError.invalid("bad url") }
        try guestMode.check(url: urlString, method: method)
        let body = try json.map { try JSONSerialization.data(withJSONObject: $0) }
        let auth = try await signer.sign(Actions.httpAuth(url: urlString, method: method, body: body))
        var req = URLRequest(url: url, timeoutInterval: 20)
        req.httpMethod = method
        req.setValue("Nostr " + Data(auth.json.utf8).base64EncodedString(), forHTTPHeaderField: "Authorization")
        if let body { req.httpBody = body; req.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        if let transport { return try await transport(req) }
        let request = req
        let (data, resp) = try await withTimeout(NetWords.callLimit, NetWords.noAnswer) { try await URLSession.shared.data(for: request) }
        return (data, (resp as? HTTPURLResponse)?.statusCode ?? 0)
    }

    // ---- relays -----------------------------------------------------------------------------------

    func url(_ t: Target) -> String { t == .groups ? config.groupsRelay : config.mainRelay }

    /// T's socket, open (connected now if needed; callers at the same time share one connect).
    /// A new socket gets the live subscription at once.
    func relay(_ t: Target) async throws -> Relay {
        lock.lock()
        if let r = relays[t], r.isUp { lock.unlock(); return r }
        if let o = opening[t] { lock.unlock(); return try await o.value }
        let o = Task { try await self.open(t) }
        opening[t] = o
        lock.unlock()
        defer { lock.lock(); opening[t] = nil; lock.unlock() }
        return try await o.value
    }

    /// Tests: a relay without a socket.
    var makeRelay: ((Target) -> Relay)?
    #if targetEnvironment(simulator)
    /// UI tests in the simulator (App/Sources/PretendBelfry.swift): both relays without a socket. CONNECT gets
    /// what sends a frame to the app and gives back what takes the app's frames.
    public func pretendRelays(_ connect: @escaping (@escaping (String) -> Void) -> (String) -> Void) {
        makeRelay = { t in
            let r = Relay(url: "wss://\(t.rawValue).pretend.example"), line = DispatchQueue(label: "belfry.pretend")
            let take = connect { [weak r] text in line.async { r?.receiveForTest(text) } }
            r.testSink = { text in line.async { take(text) } }
            line.asyncAfter(deadline: .now() + 0.1) { [weak r] in r?.receiveForTest(#"["AUTH","pretend"]"#) }
            return r
        }
    }
    #endif
    private func open(_ t: Target) async throws -> Relay {
        let r = makeRelay?(t) ?? Relay(url: url(t))
        wireAnswers(r, t)
        r.onClosed = { [weak self] sub, reason in self?.closed(t, sub, reason) }
        r.onState = { [weak self] s in
            guard let self else { return }
            self.lock.lock(); self.relayStates[self.url(t)] = s; self.lock.unlock()
            self.changed()
        }
        r.onDisconnect = { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let same = self.relays[t] === r
            if same { self.relays[t] = nil }
            self.lock.unlock()
            if same { self.retryLater(t) }
        }
        try await r.connect()
        lock.lock()
        if stopped {
            lock.unlock()
            r.onDisconnect = nil
            r.close()
            throw BelfryError.relay("connection closed")
        }
        relays[t] = r; connNumber[t, default: 0] += 1
        lock.unlock()
        opened(t)
        subscribe(t, r)
        return r
    }

    func backoff(_ t: Target) -> TimeInterval {
        lock.lock(); defer { lock.unlock() }
        let n = attempts[t] ?? 0
        attempts[t] = n + 1
        return SyncEngine.step(n)
    }

    /// Connections in a row that opened but were never signed in (SPEC 19.106): opening alone does not
    /// start the waits over, signing in does.
    private var unsigned = [Target: Int]()
    /// Until when the 15 s watchdog leaves such a relay alone.
    private var holdOff = [Target: Date]()
    func signInLost(_ t: Target) {
        arrivals.note("\(t.rawValue): not signed in, no answer in \(Int(Relay.signInTimeout))s, reconnecting")
        lock.withLock { unsigned[t, default: 0] += 1 }
    }
    /// How often in a row T's relay said "no" to the sign-in. It can pass by itself (a new member the
    /// relay doesn't know yet, a clock that was off): asked again slowly, on a new connection, and at
    /// once when the app comes back. Nobody is told they have no access because of it.
    private var refused = [Target: Int]()
    static func refusedDelay(_ n: Int) -> TimeInterval { n <= 1 ? 30 : n == 2 ? 120 : 300 }
    /// The wait before the next try.
    @discardableResult
    func signInRefused(_ t: Target, _ reason: String, _ r: Relay?) -> TimeInterval {
        let n = lock.withLock { () -> Int in
            unsigned[t] = nil // it did answer
            refused[t, default: 0] += 1
            return refused[t] ?? 1
        }
        let delay = SyncEngine.refusedDelay(n)
        arrivals.note("\(t.rawValue): sign-in refused · \(SyncEngine.reasonPrefix(reason)) · again in \(Int(delay))s")
        DispatchQueue.global().asyncAfter(deadline: .now() + delay) { [weak self, weak r] in
            guard let self, let r, !r.authed else { return }
            let still = self.lock.withLock { () -> Bool in
                guard !self.stopped, self.relays[t] === r else { return false }
                self.relays[t] = nil
                return true
            }
            guard still else { return }
            r.close()
            Task { await self.connect(t) }
        }
        return delay
    }
    func opened(_ t: Target) { lock.withLock { attempts[t] = unsigned[t] ?? 0 } }
    func signedIn(_ t: Target) {
        lock.withLock { unsigned[t] = nil; holdOff[t] = nil; refused[t] = nil }
    }
    /// The watchdog may connect T now.
    func mayConnect(_ t: Target, now: Date = Date()) -> Bool { lock.withLock { holdOff[t].map { $0 <= now } ?? true } }

    func retryLater(_ t: Target) {
        lock.lock(); let isStopped = stopped; lock.unlock()
        if isStopped { return }
        let delay = backoff(t)
        lock.withLock { if unsigned[t] != nil { holdOff[t] = Date().addingTimeInterval(delay) } }
        DispatchQueue.global().asyncAfter(deadline: .now() + delay) { [weak self] in
            Task { await self?.connect(t) }
        }
    }

    /// Publishes EV on T's socket: a socket quiet for more than 10 s is asked first, a dead one is
    /// replaced before the EVENT goes; no OK in time drops it (Relay).
    /// GROUP: a write in a group that goes as it is: looked at once more on the connection it leaves on.
    func publish(_ t: Target, _ ev: NostrEvent, step: (String) -> Void = { _ in }, before: (() async throws -> Void)? = nil, group: EventTemplate? = nil) async throws {
        lock.lock(); let up = relays[t]?.isUp == true; lock.unlock()
        if !up { step(SendState.connecting) }
        var r = try await relay(t)
        if r.quietFor > Relay.quietBeforeSend {
            step(SendState.checking)
            if !(await r.probe()) {
                step(SendState.connecting)
                r = try await relay(t)
            }
        }
        step(SendState.relayWait)
        do {
            let on = r
            try await on.publish(ev, before: {
                try await before?()
                guard let group else { return }
                try await self.mayGoReadable(group, on: on)
            })
        } catch let e as BelfryError where e.relayMessage == "timeout: the relay did not answer" {
            trace.note("\(t.rawValue): no answer in 15s, socket dropped")
            throw e
        }
    }

    /// The last look at a write T in a group before it goes as it is: the group read, every 39000 of it that
    /// came in the log, and none come while it was decided.
    private func mayGoReadable(_ t: EventTemplate, on r: Relay) async throws {
        for _ in 0..<5 {
            try await readGroup(of: t, on: r)
            let h = groupToRead(t)
            var n: Int?
            if let h { n = try await settleMeta(h) }
            if writeMode(t) != .plain { throw BelfryError.relay(SyncEngine.encHold) }
            guard let h, let n else { return }
            if metaState(h) == n { return }
        }
        throw BelfryError.relay(SyncEngine.groupUnread)
    }
    /// The group a write T has to be looked at for (nil: none, it goes as it is).
    private func groupToRead(_ t: EventTemplate) -> String? {
        guard !localOnly, expectsEncryption, let h = t.tags.first(where: { $0.count > 1 && $0[0] == "h" })?[1], !h.isEmpty,
              !Enc.clearInGroup(kind: t.kind, pubkey: me, tags: t.tags, groupsKey: config.groupsKeyHex ?? "") else { return nil }
        return h
    }

    /// A write T in a group goes as it is only once the group's 39000 was read, signed in, on the connection
    /// it leaves on (the lead, 2026-12-28): what this phone holds may be from before it was offline. One
    /// question for the groups of everything that waits, asked at the first such write; what changes later
    /// arrives by the live subscription. So the answer counts for as long as that one stands as it was asked;
    /// while none stands it serves this write only. No answer: it is tried again.
    static var groupReadTimeout: TimeInterval = 8
    static let groupUnread = "timeout: the relay did not say how the group is now"
    static let groupGone = "restricted: the group is not there for this account"
    func readGroup(of t: EventTemplate, on connection: Relay? = nil) async throws {
        guard let h = groupToRead(t) else { return }
        let r: Relay
        if let connection { r = connection } else { r = try await relay(.groups) }
        _ = try await settleMeta(h)
        if r.hasRead(h) { return }
        let number = r.connectionNumber
        try await r.untilSignedIn()
        let asking = r.groupsAsking
        let waiting = Set(outboxItems().filter { $0.target == .groups && $0.status == .queued }.compactMap { i in i.tags.first { $0.count > 1 && $0[0] == "h" }?[1] })
        let ids = [h] + waiting.subtracting([h, ""]).sorted().prefix(49)
        async let relayKey = groupsRelayKey()
        let sent = GroupTies.Came.tick
        let answer = await r.queryComplete([["kinds": [39000], "#d": ids]], timeout: SyncEngine.groupReadTimeout)
        // only the relay's own word counts (its NIP-11 `self`); its key not known: asked again with the next try
        guard let key = await relayKey, let answer, r.authed || r.authSigner == nil else { throw BelfryError.relay(SyncEngine.groupUnread) }
        let found = answer.filter { $0.kind == 39000 && $0.pubkey == key && $0.isValid }
        let said = Set(found.compactMap { $0.tag("d") })
        if !said.contains(h), answer.contains(where: { $0.kind == 39000 && $0.tag("d") == h }) {
            // by another key: no word of the relay's, or its key is a new one
            forgetGroupsRelayKey()
            throw BelfryError.relay(SyncEngine.groupUnread)
        }
        add(found, came: [:], asked: sent)
        // the answer of a socket that is gone says nothing about the one there is now
        guard r.connectionNumber == number else { throw BelfryError.relay(SyncEngine.groupUnread) }
        r.noteRead(newestSaid(found, by: key), asking: asking, answer: true)
        // the relay has none: one I just made or set up is on its way, asked again; any other is not there
        // (any more, or for this account), and nothing is written in it
        if !said.contains(h) { throw BelfryError.relay(settingUp(h) ? SyncEngine.groupNotYet : SyncEngine.groupGone) }
    }
    /// The groups relay's own key, read once per relay address: NIP-11 `self` (zooid signs 39000–39002
    /// with it; `pubkey` is the relay's operator). No `self`: nil (group writes wait).
    private var relayKeys = [String: String]()
    func setGroupsRelayKey(_ k: String) { lock.withLock { relayKeys[config.groupsRelay] = k; version += 1 } }
    private func forgetGroupsRelayKey() { lock.withLock { relayKeys[config.groupsRelay] = nil } }
    /// How the key is asked for (tests: without the network).
    var askRelayKey: (String) async -> String? = { url in
        let http = url.replacingOccurrences(of: "wss://", with: "https://").replacingOccurrences(of: "ws://", with: "http://")
        guard let u = URL(string: http) else { return nil }
        var req = URLRequest(url: u, timeoutInterval: 5)
        req.setValue("application/nostr+json", forHTTPHeaderField: "Accept")
        guard let (data, resp) = try? await URLSession.shared.data(for: req), (resp as? HTTPURLResponse)?.statusCode == 200,
              let d = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        return EncEngine.relaySelf(d)
    }
    func groupsRelayKey() async -> String? {
        let url = config.groupsRelay
        if let k = lock.withLock({ relayKeys[url] }) { return k }
        guard let k = await askRelayKey(url) else { return nil }
        lock.withLock { if relayKeys[url] != k { relayKeys[url] = k; version += 1 } }
        return k
    }
    static let groupNotYet = "the relay has not made the group yet"
    static let settingUpFor = 120
    /// My creation (9007) or settings (9002) of group H wait in the outbox, or went out in the last two minutes.
    private func settingUp(_ h: String) -> Bool {
        if outboxItems().contains(where: { SyncEngine.setsUp($0) == h && $0.status == .queued }) { return true }
        guard let at = (db.get("groups-set-up", as: [String: Int].self) ?? [:])[h] else { return false }
        return outboxNow() - at < SyncEngine.settingUpFor
    }
    /// The group I makes or sets up; nil: none.
    private static func setsUp(_ i: OutboxItem) -> String? {
        guard i.target == .groups, i.kind == 9007 || i.kind == 9002 else { return nil }
        return i.tags.first { $0.count > 1 && $0[0] == "h" }?[1]
    }
    /// Kept in the store: the app may be started again in between.
    private func noteSetUp(_ i: OutboxItem) {
        guard let h = SyncEngine.setsUp(i) else { return }
        let now = outboxNow()
        var all = (db.get("groups-set-up", as: [String: Int].self) ?? [:]).filter { now - $0.value < SyncEngine.settingUpFor }
        all[h] = now
        db.set("groups-set-up", all)
    }

    /// One-off query that counts only when answered to EOSE (nil: no answer).
    public func queryComplete(_ t: Target, _ filters: [[String: Any]], timeout: TimeInterval = 8) async -> [NostrEvent]? {
        if localOnly { return nil }
        guard let r = try? await relay(t) else { return nil }
        return await r.queryComplete(filters, timeout: timeout)
    }

    /// One-off query up to EOSE.
    public func query(_ t: Target, _ filters: [[String: Any]], timeout: TimeInterval = 8) async -> [NostrEvent] {
        if localOnly { return [] }
        guard let r = try? await relay(t) else { return [] }
        return await r.query(filters, timeout: timeout)
    }

    /// The groups' metadata, always asked whole (no `since`, SPEC 19.42): a channel this key could
    /// not read before (a guest who became a member, a channel opened to everyone) has metadata
    /// older than the newest event stored here, and would otherwise show by its id.
    public static let metadataFilter: [String: Any] = ["kinds": [39000, 39001, 39002, 39003], "limit": 2000]

    /// The charter, always asked whole (no `since`, SPEC 19.32): every agreement ever added and not
    /// deleted is listed (Xavier, 2026-11-18). The first subscription asks the newest 2000 events of
    /// every group: on a busy belfry an agreement written long ago was not among them, and later
    /// subscriptions ask only from the newest stored event on. Its ticks come with it.
    public static let charterFilters: [[String: Any]] = [
        ["kinds": [2100], "#h": [Derive.charterId], "limit": 1000],
        ["kinds": [2101], "#h": [Derive.charterId], "limit": 5000],
    ]

    /// Requests to join and what was said on them (docs/join-requests.md): asked whole, so an old
    /// request keeps its thread.
    public static let joiningFilter: [String: Any] = ["kinds": [9, 7, 1111, 5, 9005, 1985], "#h": [Derive.joiningId], "limit": 2000]

    /// Ask everything again on the next subscription to T (no `since`), until its EOSE: after this
    /// key's access changed (a guest became a member, SPEC 19.43).
    public func catchUpFromStart() {
        if localOnly { return }
        lock.lock(); fullSync = [.groups, .main]; lock.unlock()
        db.set("full-sync", [Target.groups.rawValue, Target.main.rawValue])
        db.set("member-view", true)
        forgetMarks()
        dropSockets()
        wake()
    }
    /// The same, before the engine starts (no reconnect): a store that never had a member's view
    /// (SPEC 19.42; Android's `groups-full-1`). Once per store: `member-view` is kept after.
    public func catchUpOnceAsMember() {
        if localOnly || db.get("member-view", as: Bool.self) == true { return }
        db.set("member-view", true)
        lock.lock(); fullSync = [.groups, .main]; lock.unlock()
        db.set("full-sync", [Target.groups.rawValue, Target.main.rawValue])
        forgetMarks()
    }
    /// What this key may read has changed: what was read whole as a guest is not whole for a member. The
    /// live subscription alone brings the newest 1000 (the groups relay cuts every answer there).
    private func forgetMarks() {
        for t in [Target.groups, .main] {
            db.remove(SyncEngine.caughtUpKey(t))
            db.remove("catch-up-rest-" + t.rawValue)
        }
    }

    private lazy var fullSync: Set<Target> = Set((db.get("full-sync", as: [String].self) ?? []).compactMap { Target(rawValue: $0) })

    /// Community relays (rnostr) cap filters per REQ at 10 (docs/encrypted.md; web sync.ts MAX_FILTERS).
    public static let maxFiltersPerReq = 10

    /// Splits a filter list into chunks of at most `max` filters so no single REQ exceeds relay limits.
    public static func chunkFilters(_ fs: [[String: Any]], max: Int = maxFiltersPerReq) -> [[[String: Any]]] {
        guard !fs.isEmpty else { return [] }
        let step = Swift.max(1, max)
        return stride(from: 0, to: fs.count, by: step).map { Array(fs[$0..<min($0 + step, fs.count)]) }
    }

    public static func liveSubId(_ t: Target, part: Int) -> String {
        part == 0 ? "live-" + t.rawValue : "live-\(t.rawValue)-\(part + 1)"
    }

    static func livePartIndex(_ id: String, for t: Target) -> Int? {
        let base = "live-" + t.rawValue
        if id == base { return 0 }
        let prefix = base + "-"
        guard id.hasPrefix(prefix), let n = Int(id.dropFirst(prefix.count)), n >= 2 else { return nil }
        return n - 1
    }

    func sinceFor(_ t: Target, _ kinds: [Int], back: Int) -> Int {
        lock.lock(); let full = fullSync.contains(t); lock.unlock()
        return full ? 0 : max(0, latest(kinds) - back)
    }

    /// FROMSTART: the first subscription after AUTH (everything from 0, see `Relay.refilter`).
    func filters(_ t: Target, fromStart: Bool = false) -> [[String: Any]] {
        let kinds = t == .groups ? SyncEngine.kindsGroups : SyncEngine.kindsMain
        let since = fromStart ? 0 : sinceFor(t, kinds, back: 3600)
        if t == .groups { return [["kinds": kinds, "since": since, "limit": 2000], SyncEngine.metadataFilter] + SyncEngine.charterFilters + [SyncEngine.joiningFilter] }
        let wraps = max(0, latest([1059]) - 3 * 86400)
        let old = max(0, latest([4]) - 3600)
        let extras = since == 0 ? 0 : max(0, latestProfileExtras() - 3600)
        return [
            ["kinds": kinds, "since": since, "limit": 2000],
            ["kinds": [30078], "#d": [Derive.profileD], "since": extras, "limit": 2000],
            // my read state (SPEC 19.27): always the exact d
            ["kinds": [ReadState.kind], "authors": [me], "#d": [ReadState.readD], "limit": 5],
            ["kinds": [MySettings.kind], "authors": [me], "#d": [MySettings.d], "limit": 5],
            ["kinds": [1059], "#p": [me], "since": wraps, "limit": 1000],
        ] + sealedFilters + [
            ["kinds": [4], "#p": [me], "since": old, "limit": 500],
            ["kinds": [4], "authors": [me], "since": old, "limit": 500],
        ]
    }

    /// The connection open now for T, when it is authenticated: a number that changes with every
    /// new socket (never an object's identity, which a later socket could reuse).
    public func connection(_ t: Target) -> Int? {
        lock.lock(); defer { lock.unlock() }
        guard let r = relays[t], r.authed else { return nil }
        return connNumber[t]
    }
    private var connNumber = [Target: Int]()

    /// Everything a question matches, from the start, in pages. ASK answers one page (the newest
    /// events not after `until`, at most `limit`), or nil when it could not answer. A relay may
    /// cap `limit` below what was asked (ours gives 300 at most), so a short page proves nothing:
    /// only an EMPTY page, or one that brings nothing new at a time already asked, ends it.
    /// False when a page did not come: the caller knows nothing for sure.
    static func pageAll(limit: Int = 300, from: Int, ask: (_ until: Int, _ limit: Int) async -> [NostrEvent]?, take: ([NostrEvent]) -> Int) async -> Bool {
        var until = from
        for _ in 0..<2000 {
            guard let got = await ask(until, limit) else { return false }
            if got.isEmpty { return true }
            let fresh = take(got)
            guard let oldest = got.map(\.createdAt).min() else { return true }
            // the same second again with nothing new: step over it
            until = oldest < until ? oldest : (fresh == 0 ? oldest - 1 : oldest)
        }
        return true
    }

    public func fetchAll(_ base: [String: Any]) async -> Bool {
        if localOnly { return false }
        return await SyncEngine.pageAll(from: Int.now + 3 * 86400, ask: { until, limit in
            var f = base
            f["until"] = until
            f["limit"] = limit
            return await self.queryAuthed(.main, [f], timeout: 15)
        }, take: { self.add($0).count })
    }

    /// Sealed conversations (docs/sealed.md): the anchors and rosters of everybody, the requests
    /// for my account, the key hand-overs to this device, my device names. Always whole (no `since`).
    public var sealedDevice: String?
    /// A queued sealed wrap, made again for the head its letterbox moved to; nil = send it as it is.
    /// Throws to keep the item for a later try (its people's heads could not be checked just now).
    public var reseal: ((OutboxItem) async throws -> NostrEvent?)?
    /// Tests: a local-only engine's "relay" refuses an event (the reason, as a relay would give it).
    var localRefuse: ((NostrEvent) -> String?)?
    /// The demo with a belfry that does not answer (UI tests, `-holdsends`): everything stays queued.
    public var localHold = false
    /// How long the hold lasts from the first item it held (0 = for good): after it the demo accepts
    /// everything, so a test sees the local item replaced by the accepted one.
    public var localHoldSeconds: TimeInterval = 0
    private var localHoldEnd: Date?
    private let holdLock = NSLock()
    private func holdsNow() -> Bool {
        guard localOnly, localHold else { return false }
        guard localHoldSeconds > 0 else { return true }
        holdLock.lock(); defer { holdLock.unlock() }
        if localHoldEnd == nil { localHoldEnd = Date().addingTimeInterval(localHoldSeconds) }
        return Date() < (localHoldEnd ?? Date())
    }
    var sealedFilters: [[String: Any]] {
        guard let d = sealedDevice else { return [] }
        return [
            ["kinds": [30078], "#d": [SealedKind.anchorD], "limit": 5000],
            ["kinds": [SealedKind.roster], "limit": 5000],
            ["kinds": [SealedKind.request], "#p": [me], "limit": 200],
            ["kinds": [1059], "#p": [d], "limit": 200],
            // (anchors and rosters beyond these limits are paged by the sealed engine, once per connection)
            // my device names (`belfry:device:<key>`): by author, the `d` prefix matched here
            ["kinds": [30078], "authors": [me], "limit": 200],
        ]
    }

    /// Format 3 (docs/encrypted.md): the encryption engine's own filters, added to the live subscription.
    public var encFilters: ((Target) -> [[String: Any]])?
    /// A clear event the encryption engine refuses (§17.2: a private group's, after its first key).
    public var encRefuse: ((NostrEvent) -> Bool)?
    /// Format 3 in a private group: the write as its 8572, and the key's envelopes to send first.
    public var groupWrap: ((EventTemplate) async throws -> (before: [EventTemplate], event: EventTemplate)?)?
    /// Format 3: how a write in a group goes (docs/encrypted.md §4, §17.2; the web's groupWriteMode):
    /// encrypted, held (the engine can't tell yet), or plain. Nil closure: `encExpected` decides.
    public enum GroupMode: Sendable { case enc, hold, plain }
    public var groupMode: ((EventTemplate) -> GroupMode)?
    /// This device has seen format 3 or an "encrypted" object in belfry.json: with no engine attached,
    /// a group write waits (never clear).
    public var encExpected = false
    static let encHold = "hold: encryption isn’t ready on this device yet"
    /// The same, without waiting for the app to say so.
    private var expectsEncryption: Bool {
        if encExpected { return true }
        guard EncEngine.expected(db: db, config: config) else { return false }
        encExpected = true
        return true
    }
    /// A guest's session (§25: out of encryption): decided per call from what the app knows now.
    private var guestNow = false
    private var guestPrivate = Set<String>(), guestKnown = Set<String>()
    /// The data version the two were read from, and what is needed to read them again.
    private var guestData = -1
    private var guestFrom: WorldContext?
    private let guestReads = NSLock()
    /// D: the app's snapshot, built from DATA. An older one than was read here since takes nothing back.
    public func setGuestSession(_ guest: Bool, from d: Derive, data: Int) {
        let w = guest ? EncEngine.World.of(d, answered: []) : EncEngine.World()
        lock.lock(); defer { lock.unlock() }
        guestNow = guest
        guestFrom = guest ? d.ctx : nil
        if !guest { guestData = -1; guestPrivate = []; guestKnown = [] }
        else if data >= guestData { guestData = data; guestPrivate = w.privateIds; guestKnown = w.known }
    }
    /// Tests: as given, never read again.
    func setGuestSession(_ guest: Bool, privateGroups: Set<String>) {
        lock.lock(); guestNow = guest; guestPrivate = privateGroups; guestKnown = []; guestData = -1; guestFrom = nil; lock.unlock()
    }
    /// The groups as the log has them now, as `EncEngine.freshen`.
    private func freshenGuest() {
        guestReads.lock(); defer { guestReads.unlock() }
        let (from, held) = lock.withLock { (guestFrom, guestData) }
        let data = dataVersion
        guard let from, held < data else { return }
        let w = EncEngine.World.of(Derive(events: snapshot(), context: from), answered: [])
        lock.withLock { if guestFrom != nil, data >= guestData { guestData = data; guestPrivate = w.privateIds; guestKnown = w.known } }
    }
    public var isGuestSession: Bool { lock.lock(); defer { lock.unlock() }; return guestNow }

    /// The mode of a write of TEMPLATE in a group (nil for a write outside groups).
    public func writeMode(_ t: EventTemplate) -> GroupMode {
        guard !localOnly, let h = t.tags.first(where: { $0.count > 1 && $0[0] == "h" })?[1] else { return .plain }
        // a guest never posts in a private group; one not known yet waits; everywhere else plain
        if isGuestSession {
            if Enc.clearInGroup(kind: t.kind, pubkey: me, tags: t.tags, groupsKey: config.groupsKeyHex ?? "") { return .plain }
            freshenGuest()
            let (priv, known) = lock.withLock { (guestPrivate.contains(h), guestKnown.contains(h)) }
            return priv || (!known && expectsEncryption) ? .hold : .plain
        }
        let mode = groupMode?(t) ?? (expectsEncryption ? .hold : .plain)
        // belfry.json was never read: nobody knows whether this belfry encrypts. A group that says it is
        // private waits; any other goes, or a belfry whose document can't be read would send nothing at all
        if mode == .plain, !configRead, !expectsEncryption,
           !Enc.clearInGroup(kind: t.kind, pubkey: me, tags: t.tags, groupsKey: config.groupsKeyHex ?? ""), heldPrivate(h) { return .hold }
        return mode
    }
    /// belfry.json was read, on this run or an earlier one whose copy is kept.
    public var configRead: Bool {
        get { lock.withLock { _configRead ?? (config.reading != nil) } }
        set { lock.withLock { _configRead = newValue } }
    }
    private var _configRead: Bool?
    /// Group H as the log has it now.
    private func heldPrivate(_ h: String) -> Bool {
        let own = snapshot().filter { [9007, 9002, 39000].contains($0.kind) && ($0.kind == 39000 ? $0.tag("d") : $0.tag("h")) == h }
        return Derive(events: own, context: WorldContext(me: me)).group(h)?.isPrivate == true
    }
    /// After a group wrap's envelopes went out.
    public var groupBeforeOut: ((String) -> Void)?
    /// An event of mine went out (the encryption engine confirms its envelopes).
    public var onPublished: ((NostrEvent) -> Void)?

    /// §17.2: events already stored that the encryption engine now refuses (a private group's first
    /// key just became known) go too: out of memory and out of the database.
    public func recheckRefused() {
        guard let refuse = encRefuse else { return }
        lock.lock()
        let out = events.values.filter { refuse($0) }.map(\.id)
        for id in out { events[id] = nil }
        if !out.isEmpty {
            maxAtByKind = [:]
            maxProfileExtrasAt = 0
            maxEncForMeAt = 0
            maxEncGroupAt = 0
            let me = signer.pubkey
            for e in events.values {
                if e.createdAt > (maxAtByKind[e.kind] ?? 0) { maxAtByKind[e.kind] = e.createdAt }
                if e.kind == 30078 && e.createdAt > maxProfileExtrasAt && e.hasTag("d", Derive.profileD) { maxProfileExtrasAt = e.createdAt }
                if (e.kind == Enc.key || e.kind == Enc.msg || e.kind == Enc.pack), e.createdAt > maxEncForMeAt, e.hasTag("p", me), e.tag("h") == nil { maxEncForMeAt = e.createdAt }
                if (e.kind == Enc.key || e.kind == Enc.msg), e.createdAt > maxEncGroupAt, e.tag("h") != nil { maxEncGroupAt = e.createdAt }
            }
        }
        lock.unlock()
        guard !out.isEmpty else { return }
        db.deleteEvents(out)
        lock.lock(); outboxVersion += 1; lock.unlock()
        onNewEvents?([])
    }

    /// A read paged past the relay's cap (300 per answer; the web's queryPaged): each filter from the
    /// newest back, on an authenticated socket. Nil: any page failed, or past MAXPAGES / TOTAL.
    public func queryPaged(_ t: Target, _ filters: [[String: Any]], timeout: TimeInterval = 8, maxPages: Int = 100, total: TimeInterval? = nil, from start: Int? = nil, each: (([NostrEvent]) -> Void)? = nil) async -> [NostrEvent]? {
        let page = 300
        let deadline = total.map { Date().addingTimeInterval($0) }
        var out = [String: NostrEvent]()
        var biggest = 0 // the relay's own limit may be below ours
        for f in filters {
            var until = start
            var complete = false
            for _ in 0..<maxPages {
                let left = deadline.map { $0.timeIntervalSinceNow } ?? timeout
                if left <= 0 { return nil }
                var q = f
                q["limit"] = page
                if let until { q["until"] = until }
                guard let got = await queryAuthed(t, [q], timeout: min(timeout, left)) else { return nil }
                let fresh = got.filter { out[$0.id] == nil }
                for e in fresh { out[e.id] = e }
                if !fresh.isEmpty { each?(fresh) }
                let oldest = got.map(\.createdAt).min() ?? 0
                if got.isEmpty { complete = true; break }
                biggest = max(biggest, got.count)
                // a whole page of one second, nothing new in it: that second holds more than a page and
                // the rest of it can't be asked for; what is older still comes
                if fresh.isEmpty, got.count >= min(page, max(100, biggest)), got.allSatisfy({ $0.createdAt == oldest }) {
                    arrivals.note("\(t.rawValue): more than \(got.count) events in one second, cut")
                }
                // the same second is asked once more (several events can share it), then stepped over
                until = fresh.isEmpty ? oldest - 1 : oldest
                if let u = until, u < (f["since"] as? Int ?? 0) { complete = true; break } // nothing left to ask
            }
            if !complete { return nil }
        }
        return Array(out.values)
    }

    /// The live subscriptions asked again with today's filters (pass TARGET to refresh only one relay).
    public func refreshFilters(_ target: Target? = nil) {
        lock.lock(); let rs = relays; lock.unlock()
        for (t, r) in rs where r.isUp && (target == nil || target == t) { subscribe(t, r) }
        // a private group known only now: its own catch-up on this connection
        if !localOnly, target != .main, encFilters != nil, let conn = connection(.groups) {
            Task { [weak self] in
                guard let self, await !self.catchUpPrivate() else { return }
                self.catchUpLater(.groups, conn)
            }
        }
    }

    private var livePartCount = [Target: Int]()
    private var livePendingEose = [Target: Set<String>]()

    func subscribe(_ t: Target, _ r: Relay) {
        let all = filters(t) + (encFilters?(t) ?? [])
        let parts = SyncEngine.chunkFilters(all)
        let ids = parts.indices.map { SyncEngine.liveSubId(t, part: $0) }
        let prevCount = lock.withLock { () -> Int in
            let prev = livePartCount[t] ?? 0
            livePartCount[t] = parts.count
            livePendingEose[t] = Set(ids)
            return prev
        }
        for (i, part) in parts.enumerated() {
            r.subscribe(ids[i], filters: part)
        }
        if prevCount > parts.count {
            for i in parts.count..<prevCount {
                r.unsubscribe(SyncEngine.liveSubId(t, part: i))
            }
        }
        // typing in my direct conversations: ephemeral wraps to me, from a few seconds ago on
        // and format 3's 28572s to me (docs/typing.md §7)
        if t == .main { r.subscribe("typing-dm", filters: [["kinds": [Typing.wrapKind, Enc.typing], "#p": [me], "since": Int.now - 5]]) }
        lock.lock(); let g = typingGroup; let rg = receiptGroups; lock.unlock()
        if t == .groups, let g { r.subscribe("typing", filters: SyncEngine.typingFilters(g)) }
        if t == .groups, !rg.isEmpty { r.subscribe("receipts", filters: SyncEngine.receiptFilters(rg)) }
    }

    // ---- receipts (docs/receipts.md §2) ---------------------------------------------------------

    private var receiptGroups = Set<String>()

    /// One subscription for the set of groups whose receipts matter now (the channel on screen,
    /// groups with a message of mine of the last 7 days not yet blue); asked again only when the
    /// set changes.
    public func watchReceipts(groups: Set<String>) {
        if localOnly { return }
        lock.lock()
        let same = receiptGroups == groups
        receiptGroups = groups
        let r = relays[.groups]
        lock.unlock()
        guard !same, let r, r.isUp else { return }
        if groups.isEmpty { r.unsubscribe("receipts") } else { r.subscribe("receipts", filters: SyncEngine.receiptFilters(groups)) }
    }

    public static func receiptFilters(_ groups: Set<String>) -> [[String: Any]] {
        [["kinds": [Receipts.groupKind], "#h": groups.sorted(), "limit": 2000]]
    }

    // ---- typing indicators (SPEC 19.66) ------------------------------------------------------------

    /// A typing event (kind 20100 from the groups relay, or a 21059 wrap from the community relay).
    public var onTyping: ((NostrEvent) -> Void)?
    private var typingGroup: String?
    private var typingPausedUntil = [Target: Date]()

    /// The group whose conversation (or thread) is open: its typing events are asked for; nil: none.
    public func watchTyping(group: String?) {
        if localOnly { return }
        lock.lock()
        let same = typingGroup == group
        typingGroup = group
        let r = relays[.groups]
        lock.unlock()
        guard !same, let r, r.isUp else { return }
        if let group { r.subscribe("typing", filters: SyncEngine.typingFilters(group)) }
        else { r.unsubscribe("typing") }
    }

    /// An open group's typing: its 20100s, and its 28572s for a private group (docs/typing.md §7).
    static func typingFilters(_ group: String) -> [[String: Any]] {
        [["kinds": [Typing.kind, Enc.typing], "#h": [group], "since": Int.now - 5]]
    }

    /// Publishes a typing event, best effort: only on a socket that is up, never through the
    /// outbox, never retried; a refusal pauses that relay for 30 s.
    public func publishTyping(_ ev: NostrEvent, to t: Target, before: (() async throws -> Void)? = nil) async {
        if localOnly { return }
        lock.lock()
        let paused = (typingPausedUntil[t] ?? .distantPast) > Date()
        let r = relays[t]
        lock.unlock()
        guard !paused, let r, r.isUp else { return }
        // readable typing in a group: only where the group was read on this connection already. Never asked
        // for, never kept: it is dropped
        let clear = t == .groups && ev.kind == Typing.kind
        let template = EventTemplate(kind: ev.kind, content: ev.content, tags: ev.tags, createdAt: ev.createdAt)
        do { try await r.publish(ev, timeout: 5, before: {
            try await before?()
            guard clear else { return }
            let h = ev.tag("h") ?? "", n = self.metaState(h)
            if self.expectsEncryption, n == nil || !r.hasRead(h) { throw BelfryError.relay(SyncEngine.groupUnread) }
            if self.writeMode(template) != .plain { throw BelfryError.relay(SyncEngine.encHold) }
            if self.expectsEncryption, self.metaState(h) != n { throw BelfryError.relay(SyncEngine.groupUnread) }
        }) } catch let e as BelfryError {
            if e.relayMessage.lowercased().hasPrefix("rate-limited") {
                lock.lock(); typingPausedUntil[t] = Date().addingTimeInterval(Typing.refusedPause); lock.unlock()
            }
        } catch {}
    }

    /// Signs a typing event with the person's key, within 3 s or not at all.
    public func signTyping(_ t: EventTemplate) async -> NostrEvent? {
        let s = signer
        return try? await withTimeout(Typing.signerWait, "timeout: typing") { try await s.sign(t) }
    }

    /// SAID: a 39000 the groups relay sent signed in: the asking of the live subscription it answers.
    private func bufferIncoming(_ ev: NostrEvent, said: (Relay, Int)? = nil, came: GroupTies.Came? = nil) {
        // MSG-105: an event to me made in the last 10 minutes: its arrival timed (not catch-up's old ones)
        let now = Date()
        if SyncEngine.timedKinds.contains(ev.kind), ev.hasTag("p", me), Double(ev.createdAt) > now.timeIntervalSince1970 - 600 {
            let fresh = lock.withLock { () -> Bool in
                guard arrivedAt[ev.id] == nil else { return false }
                if arrivedAt.count > 500 { arrivedAt.removeAll() }
                arrivedAt[ev.id] = now
                return true
            }
            if fresh { arrivals.note("in \(ev.kind) · made \(SyncEngine.clock(ev.createdAt)) · after \(SendTrace.secs(now.timeIntervalSince1970 - Double(ev.createdAt)))") }
        }
        lock.lock()
        incoming.append(ev)
        holdMeta([ev].compactMap(SyncEngine.wordOf))
        if let came { incomingCame[ev.id] = came }
        if let said { incomingSaid.append((ev, said.0, said.1)) }
        let full = incoming.count >= 100
        let schedule = !full && !incomingScheduled
        if schedule { incomingScheduled = true }
        lock.unlock()
        if full {
            flushIncoming()
        } else if schedule {
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.05) { [weak self] in
                self?.flushIncoming()
            }
        }
    }

    func flushIncoming() {
        lock.lock()
        let batch = incoming, said = incomingSaid, came = incomingCame
        incoming = []; incomingSaid = []; incomingCame = [:]
        incomingScheduled = false
        lock.unlock()
        if !batch.isEmpty { add(batch, came: came); releaseMeta(batch.compactMap(SyncEngine.wordOf)) }
        if !said.isEmpty { groupsSaid(said) }
    }

    /// The live subscription brings every group's 39000 each time it is asked: those by the relay's own key
    /// count as read, like the answer to a question (`readGroup`). They are in the log by now. One that is not
    /// the newest held, or with another on its way, says nothing.
    private var incomingSaid = [(NostrEvent, Relay, Int)]()
    private var incomingCame = [String: GroupTies.Came]()
    private func groupsSaid(_ list: [(NostrEvent, Relay, Int)]) {
        guard expectsEncryption else { return }
        Task { [weak self] in
            guard let self, let key = await self.groupsRelayKey() else { return }
            // the copies held here: their signatures were checked when they were taken in
            for (e, r, asking) in list { r.noteRead(self.newestSaid([e], by: key), asking: asking, answer: false) }
        }
    }

    /// A relay's events, its ends of stored events and its subscriptions after AUTH (every
    /// connection: a reconnect or the next launch asks again from 0 once AUTH succeeds).
    func wireAnswers(_ r: Relay, _ t: Target) {
        r.authSigner = signer
        r.onSignInLost = { [weak self] in self?.signInLost(t) }
        r.onSignInRefused = { [weak self, weak r] reason in self?.signInRefused(t, reason, r) }
        r.onSignedIn = { [weak self] in self?.signedIn(t) }
        r.onEvent = { [weak self] _, ev in
            guard let self else { return }
            // typing indicators are never kept (SPEC 19.66): handed over, signature checked
            if ev.kind == Typing.kind || ev.kind == Typing.wrapKind || ev.kind == Enc.typing {
                if ev.isValid { self.onTyping?(ev) }
                return
            }
            self.bufferIncoming(ev)
        }
        if t == .groups {
            r.onGroup = { [weak self, weak r] ev, asking, came in
                guard let self, let r else { return }
                self.bufferIncoming(ev, said: ev.kind == 39000 ? (r, asking) : nil, came: came)
            }
        }
        r.onEOSE = { [weak self, weak r] sub in
            guard let self, let r else { return }
            self.flushIncoming()
            self.eose(t, sub, relay: r)
        }
        r.refilter = { [weak self, weak r] id in
            guard let self, let part = SyncEngine.livePartIndex(id, for: t) else { return nil }
            // from 0 until one answer after AUTH came in this run; a later reconnect asks from
            // `since`, which that answer made safe (replaying 2000 events at every reconnect kept
            // the phone busy and live events late)
            let had = self.lock.withLock { self.authedAnswer.contains(t) }
            let parts = SyncEngine.chunkFilters(self.filters(t, fromStart: !had) + (self.encFilters?(t) ?? []))
            if part == 0 {
                let held = self.lock.withLock { () -> Int in
                    let n = self.livePartCount[t] ?? 0
                    self.livePartCount[t] = parts.count
                    self.livePendingEose[t] = Set(parts.indices.map { SyncEngine.liveSubId(t, part: $0) })
                    return n
                }
                // more chunks than the relay holds: the resend covers only the ones it has, so the
                // new ones are asked here (otherwise their EOSE never comes and nothing counts as answered)
                if parts.count > held, let r {
                    for i in held..<parts.count { r.subscribe(SyncEngine.liveSubId(t, part: i), filters: parts[i]) }
                }
            }
            return part < parts.count ? parts[part] : []
        }
    }

    /// The groups (39000 `d`) this device holds metadata of.
    private var knownGroups = Set<String>()

    /// The filters that ask the whole history of newly learned groups.
    static func historyFilters(_ groups: [String]) -> [[String: Any]] {
        [["kinds": kindsGroups, "#h": groups, "limit": 2000]]
    }

    // ---- the catch-up (SPEC 19.107) -----------------------------------------------------------------

    /// The live subscription asks from the newest event held. That says nothing about the ones before
    /// it: an answer cut off half-way, or cut at the relay's own limit, brings the newest first, and
    /// what lay before them was never asked for again. So once per connection, after the sign-in,
    /// everything since the last COMPLETE catch-up is read in pages; only an end from the relay for
    /// every page moves the mark.
    private var caughtUpOn = [Target: Int]()
    static func caughtUpKey(_ t: Target) -> String { "caught-up-" + t.rawValue }
    static var catchUpAgain: TimeInterval = 60
    static let catchUpPages = 2000
    private static let privateMarks = "caught-up-private"

    /// A long read that broke off: what it covers down from (TOP), and per filter how far down it came
    /// (-1: to its end). Kept over restarts.
    private struct Rest: Codable { var top: Int; var down: [Int: Int] }

    /// Reads the stream KEY whole from SINCE to now: the newest page first, each page stored as it comes.
    /// One that breaks off goes on where it was; first comes what is new since it began. True when every
    /// part ended with the relay's own end: only then may the caller move the stream's mark.
    /// STILL: false once the stream was forgotten meanwhile; then this read saves no position any more.
    func readStream(_ t: Target, _ key: String, since: Int, still: @escaping () -> Bool = { true }, filters: (_ since: Int) -> [[String: Any]]) async -> Bool {
        let restKey = "catch-up-rest-" + key, started = Int.now
        // asked and saved in one step, under the lock `cameBack` forgets under
        func keep(_ r: Rest?) {
            marksLock.withLock {
                guard still() else { return }
                if let r { db.set(restKey, r) } else { db.remove(restKey) }
            }
        }
        var rest = db.get(restKey, as: Rest.self) ?? Rest(top: started, down: [:])
        if !rest.down.isEmpty {
            guard await queryPaged(t, filters(max(0, rest.top - 3600)), timeout: 15, maxPages: SyncEngine.catchUpPages, each: { [weak self] in _ = self?.add($0) }) != nil, writeOwed() else { return false }
            rest.top = started
            keep(rest)
        }
        for (i, f) in filters(since).enumerated() where rest.down[i] != -1 {
            var down = rest.down
            let got = await queryPaged(t, [f], timeout: 15, maxPages: SyncEngine.catchUpPages, from: rest.down[i]) { [weak self] page in
                guard let self else { return }
                self.add(page)
                if let oldest = page.map(\.createdAt).min() { down[i] = min(down[i] ?? Int.max, oldest) }
                if self.writeOwed() { keep(Rest(top: rest.top, down: down)) } // only past what is on the disk
            }
            guard got != nil, writeOwed() else { return false }
            rest.down[i] = -1
            keep(rest)
        }
        keep(nil)
        return true
    }

    /// The channels, or the community relay's events, profiles and old-format messages.
    func catchUpFilters(_ t: Target, since: Int) -> [[String: Any]] {
        if t == .groups { return [["kinds": SyncEngine.kindsGroups + [39003], "since": since]] }
        return [
            ["kinds": SyncEngine.kindsMain, "since": since],
            ["kinds": [30078], "#d": [Derive.profileD], "since": since],
            // wraps are dated up to two days back
            ["kinds": [1059], "#p": [me], "since": max(0, since - 3 * 86400)],
            ["kinds": [4], "#p": [me], "since": since],
            ["kinds": [4], "authors": [me], "since": since],
        ]
    }

    func catchUp(_ t: Target) async {
        guard !localOnly, let conn = connection(t),
              lock.withLock({ () -> Bool in if caughtUpOn[t] == conn { return false }; caughtUpOn[t] = conn; return true }) else { return }
        let started = Int.now
        let mark = db.get(SyncEngine.caughtUpKey(t), as: Int.self)
        if t == .groups, mark != nil { oweWhatIsNew() }
        // no mark: from the beginning, once (MSG-115)
        var whole = await readStream(t, t.rawValue, since: mark.map { max(0, $0 - 3600) } ?? 0) { self.catchUpFilters(t, since: $0) }
        if whole {
            if t == .groups, mark == nil { noteGroups() } // read from the beginning: all of them
            setMark(t, mark, started: started)
        }
        if t == .groups {
            let history = await payHistory(), secret = await catchUpPrivate()
            whole = whole && history && secret
        }
        if !whole { catchUpLater(t, conn) }
    }

    /// Never past what is held: a phone clock that is ahead must not skip anything.
    private func setMark(_ t: Target, _ mark: Int?, started: Int) {
        let held = latest(t == .groups ? SyncEngine.kindsGroups : SyncEngine.kindsMain + [1059, 4])
        if held > 0 { db.set(SyncEngine.caughtUpKey(t), max(mark ?? 0, min(started, held))) }
    }

    private func catchUpLater(_ t: Target, _ conn: Int) {
        arrivals.note("\(t.rawValue): catch-up not complete, again in \(Int(SyncEngine.catchUpAgain))s")
        DispatchQueue.global().asyncAfter(deadline: .now() + SyncEngine.catchUpAgain) { [weak self] in
            guard let self, self.connection(t) == conn else { return } // a new connection does its own
            self.lock.withLock { if self.caughtUpOn[t] == conn { self.caughtUpOn[t] = nil } }
            Task { await self.catchUp(t) }
        }
    }

    /// The private groups' keys and messages: a mark per group, because which groups are private, and
    /// that I am in them, is known later than the connection (asked again by `refreshFilters`).
    private var privateDone = [String: Int]()
    func catchUpPrivate() async -> Bool {
        guard let conn = connection(.groups), let f = encFilters?(.groups).first, let kinds = f["kinds"] as? [Int], let ids = f["#h"] as? [String] else { return true }
        let todo = lock.withLock { () -> [String] in
            let l = ids.filter { privateDone[$0] != conn }
            for id in l { privateDone[id] = conn }
            return l
        }
        if todo.isEmpty { return true }
        let started = Int.now
        // each group is a stream of its own, so one that breaks off costs the others nothing
        for id in todo {
            // the mark and its turn together: a mark forgotten right after goes with an old turn
            let (mark, turn) = marksLock.withLock { ((db.get(SyncEngine.privateMarks, as: [String: Int].self) ?? [:])[id], lock.withLock { privateTurn[id] ?? 0 }) }
            let same = { [weak self] () -> Bool in self.map { e in e.lock.withLock { (e.privateTurn[id] ?? 0) == turn } } ?? false }
            let whole = await readStream(.groups, "private-" + id, since: mark.map { max(0, $0 - 3600) } ?? 0, still: same) { [["kinds": kinds, "#h": [id], "since": $0]] }
            guard whole else {
                lock.withLock { for id in todo where privateDone[id] == conn { privateDone[id] = nil } }
                return false
            }
            // the newest one held of these kinds, or the start: never past either
            let held = latestEncForGroups()
            marksLock.withLock {
                guard same() else { return } // put back in meanwhile: the read from the beginning sets it
                var now = db.get(SyncEngine.privateMarks, as: [String: Int].self) ?? [:]
                now[id] = max(now[id] ?? 0, held > 0 ? min(started, held) : 0)
                db.set(SyncEngine.privateMarks, now)
            }
        }
        return true
    }
    private let marksLock = NSLock()

    /// The times I was put in a group (event ids) and the groups known, whose history was read or is owed.
    /// Kept beside the marks: an older build of the app on the same store takes such events in and does
    /// not know the marks, and a crash can come between an event and what it asks for.
    private static let joinsKey = "joins-seen", groupsKey = "groups-seen"
    private func heldJoins() -> [String: String] {
        lock.withLock {
            var out = [String: String]()
            for e in events.values where (e.kind == 9000 && e.hasTag("p", me)) || (e.kind == 9021 && e.pubkey == me) { out[e.id] = e.tag("h") }
            return out
        }
    }
    private func noteGroups() {
        db.set(SyncEngine.joinsKey, heldJoins().keys.sorted())
        db.set(SyncEngine.groupsKey, lock.withLock { knownGroups.sorted() })
    }
    private func oweWhatIsNew() {
        let seen = Set(db.get(SyncEngine.joinsKey, as: [String].self) ?? []), groups = Set(db.get(SyncEngine.groupsKey, as: [String].self) ?? [])
        let back = Set(heldJoins().filter { !seen.contains($0.key) }.values)
        let new = lock.withLock { knownGroups.subtracting(groups) }
        forget(back)
        owe(back.union(new))
        noteGroups()
    }

    /// Read these groups from their beginning, whatever their marks say.
    private func cameBack(_ groups: Set<String>) {
        forget(groups)
        historyOf(Array(groups))
        guard let conn = connection(.groups) else { return } // the next connection does it
        Task { [weak self] in
            guard let self, await !self.catchUpPrivate() else { return }
            self.catchUpLater(.groups, conn)
        }
    }
    private func forget(_ groups: Set<String>) {
        if groups.isEmpty { return }
        marksLock.withLock {
            // in one step: from here on an older read saves neither its position nor the mark
            lock.withLock { for id in groups { privateDone[id] = nil; privateTurn[id, default: 0] += 1 } }
            var now = db.get(SyncEngine.privateMarks, as: [String: Int].self) ?? [:]
            for id in groups { now[id] = nil; db.remove("catch-up-rest-private-" + id) }
            db.set(SyncEngine.privateMarks, now)
        }
    }
    /// Counts the times a group's mark was forgotten: a read begun before must not set it again.
    private var privateTurn = [String: Int]()
    private let madeAt = Int(Date().timeIntervalSince1970)

    /// The groups whose history from 0 is still owed (kept until one complete answer).
    private lazy var historyOwed = Set(db.get("history-owed", as: [String].self) ?? [])
    private func payHistory() async -> Bool {
        let ids = lock.withLock { historyOwed.sorted() }
        if ids.isEmpty { return true }
        guard await queryPaged(.groups, SyncEngine.historyFilters(ids), timeout: 15, maxPages: SyncEngine.catchUpPages, each: { [weak self] page in _ = self?.add(page) }) != nil, writeOwed() else { return false }
        let left = lock.withLock { () -> [String] in historyOwed.subtract(ids); return historyOwed.sorted() }
        db.set("history-owed", left)
        return true
    }

    private func owe(_ groups: Set<String>) {
        if groups.isEmpty { return }
        let owed = lock.withLock { () -> [String] in historyOwed.formUnion(groups); return historyOwed.sorted() }
        db.set("history-owed", owed)
    }

    /// A group first learned from the metadata after this run's from-0 answer: its own history
    /// is asked from 0 (the live subscription asks from `since`, which is past it).
    func historyOf(_ groups: [String]) {
        if localOnly { return }
        owe(Set(groups))
        // owed is written first: noted as seen only then
        if db.get(SyncEngine.caughtUpKey(.groups), as: Int.self) != nil { noteGroups() }
        Task { [weak self] in _ = await self?.payHistory() } // no answer: with the next catch-up
    }

    /// Every gift wrap addressed to me, from the start (after a device was given keys: what it
    /// could not read before is asked again, sealed.md 5.5).
    public func fetchAllWraps() async { _ = await fetchAll(["kinds": [1059], "#p": [me]]) }

    /// Whether T's live subscription was answered after AUTH on the connection that is open now
    /// (a question asked before that, or on an earlier connection, proves nothing).
    public func answeredAfterAuth(_ t: Target) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard let r = relays[t], r.authed else { return false }
        return liveAnswer[t] == connNumber[t]
    }
    private var liveAnswer = [Target: Int]()

    /// A one-off question whose answer counts as knowledge: asked on an authenticated socket,
    /// complete to EOSE, the socket still the same and still authenticated at the end. Nil otherwise.
    public func queryAuthed(_ t: Target, _ filters: [[String: Any]], timeout: TimeInterval = 8) async -> [NostrEvent]? {
        if localOnly { return nil }
        guard let r = try? await relay(t), r.authed else { return nil }
        guard let found = await r.queryComplete(filters, timeout: timeout) else { return nil }
        lock.lock(); let same = relays[t] === r; lock.unlock()
        return same && r.authed ? found : nil
    }

    /// The relays whose answer after AUTH (an EOSE of the live subscription) came in this run.
    private var authedAnswer = Set<Target>()

    /// Every 15 s and when the app comes back: a relay that sent nothing for IDLE seconds is asked
    /// for a pong; a socket that doesn't answer is dropped and connected again (a phone back from
    /// sleep, or a network that changed, can hold a dead socket that still looks up: no live events).
    public func checkSockets(idle: TimeInterval = 25) {
        lock.lock(); var rs = Array(relays.values); lock.unlock()
        if let b = bunker, b.relay.isUp { rs.append(b.relay) }
        for r in rs where r.isUp && r.quietFor >= idle { r.ping() }
    }

    /// Each socket of the session, for About → Diagnostics: its name, state and seconds of quiet.
    public func socketStates() -> [(name: String, state: String, quiet: Int?)] {
        lock.lock(); let rs = relays; lock.unlock()
        var out = [(name: String, state: String, quiet: Int?)]()
        for t in [Target.groups, .main] {
            let r = rs[t]
            out.append((t == .groups ? "Groups relay" : "Community relay", r?.state.rawValue ?? "down", r?.isUp == true ? Int(r!.quietFor) : nil))
        }
        if let b = bunker { out.append(("Signer", b.relay.state.rawValue, b.relay.isUp ? Int(b.relay.quietFor) : nil)) }
        return out
    }

    /// An end of stored events from relay R. Before AUTH the answer holds only public events: it
    /// is not "the relay's answer" (no catch-up done, no deleted-by-absence check) before
    /// the sign-in; the subscription sent again after AUTH (from 0) answers instead.
    func eose(_ t: Target, _ sub: String, relay r: Relay) {
        if sub.hasPrefix("live-"), r.authSigner != nil, !r.authed {
            // the belfry's relays always ask for the sign-in: no challenge yet means it is late or lost
            // (a slow relay, a bad network, a server starting), and this answer held only what is
            // public. It is shown, and no timer makes it the relay's answer (MSG-115, SPEC 19.107).
            if !r.challenged { r.expectChallenge() }
            return
        }
        if sub.hasPrefix("live-"), r.authed {
            let done = lock.withLock { () -> Bool in
                if var pending = livePendingEose[t], !pending.isEmpty {
                    pending.remove(sub)
                    livePendingEose[t] = pending
                    if !pending.isEmpty { return false }
                }
                authedAnswer.insert(t)
                if relays[t] === r { liveAnswer[t] = connNumber[t] }
                return true
            }
            guard done else { return }
            Task { [weak self] in await self?.catchUp(t) }
        }
        eose(t, sub)
    }

    func eose(_ t: Target, _ sub: String) {
        if sub.hasPrefix("live-") {
            lock.lock()
            let was = fullSync.remove(t) != nil
            let left = fullSync
            lock.unlock()
            if was { db.set("full-sync", left.map(\.rawValue)) }
            onEOSE?(t)
        }
        guard t == .groups else { return }
        lock.lock()
        let changedAccess = _access != .ok
        if changedAccess { _access = .ok }
        lock.unlock()
        if changedAccess { changed() }
    }

    func closed(_ t: Target, _ sub: String, _ reason: String) {
        if reason.hasPrefix("auth-required") { return } // the relay resubscribes after AUTH
        arrivals.note("closed \(sub) · \(SyncEngine.reasonPrefix(reason))")
        if t == .groups { noteRefusal(reason) }
        // MSG-105: a live subscription the relay closed is asked for again (never left dead while
        // the socket answers pings): after 2 s, doubling to 60 s; a second CLOSED within a minute
        // reconnects; rate limits and refusals (whitelist, restricted, blocked) wait 2 minutes
        guard sub.hasPrefix("live-") else { return }
        let now = Date()
        let (n, delay, reconnect) = lock.withLock { () -> (Int, TimeInterval, Bool) in
            let prev = liveClosed[t]
            let n = prev.map { now.timeIntervalSince($0.at) < 60 ? $0.n + 1 : 1 } ?? 1
            liveClosed[t] = (n, now)
            return (n, SyncEngine.closedDelay(reason, n: n), n >= 2)
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let r = self.relays[t]
            let still = self.liveClosed[t]?.n == n && !self.stopped
            self.lock.unlock()
            guard still, let r, r.isUp else { return }
            if reconnect && !SyncEngine.slowClose(reason) {
                self.arrivals.note("\(t.rawValue): closed again, reconnecting")
                self.lock.lock(); if self.relays[t] === r { self.relays[t] = nil }; self.lock.unlock()
                r.close()
                Task { await self.connect(t) }
            } else {
                self.subscribe(t, r)
            }
        }
    }

    /// The CLOSED subscriptions per relay: how many in a row (within a minute of each other) and when.
    private var liveClosed = [Target: (n: Int, at: Date)]()

    /// The words of a CLOSED reason before its first ":" (at most 40 characters): no names, no keys.
    public static func reasonPrefix(_ reason: String) -> String {
        let p = reason.split(separator: ":", maxSplits: 1).first.map(String.init) ?? ""
        let w = p.trimmingCharacters(in: .whitespaces)
        return w.isEmpty ? "(no reason)" : String(w.prefix(40))
    }

    /// A rate limit or a refusal (whitelist, restricted, blocked): asked again only after 2 minutes.
    static func slowClose(_ reason: String) -> Bool {
        Rx("^(rate-limited|restricted|blocked)|whitelist|rate.limit", [.caseInsensitive]).test(reason)
    }

    /// How long before a closed live subscription is asked for again: 2 s doubling to 60 s, 2 min slow.
    static func closedDelay(_ reason: String, n: Int) -> TimeInterval {
        slowClose(reason) ? 120 : min(60, 2 * pow(2, Double(max(0, n - 1))))
    }

    func noteRefusal(_ reason: String) {
        if Rx("^(restricted|blocked)|pass|member", [.caseInsensitive]).test(reason) {
            lock.lock(); _access = .denied; lock.unlock()
            changed()
        }
    }

    /// What earlier versions queued by themselves to open #general on a belfry they took for a new one
    /// (SPEC 19.115). Told by its own words: the 9007 may be gone while the 9002 stays refused, and a
    /// person's own change of #general says whether it is open or closed.
    static func openedGeneral(_ o: OutboxItem) -> Bool {
        guard o.http == nil, o.tags.contains(["h", generalId]) else { return false }
        if o.kind == 9007 { return true }
        guard o.kind == 9002, o.tags.contains(["name", "general"]), !o.tags.contains(["open"]), !o.tags.contains(["closed"]),
              let about = o.tags.first(where: { $0.count > 1 && $0[0] == "about" })?[1] else { return false }
        return about.hasPrefix("Everything about ") && about.hasSuffix(". Say hi 👋")
    }

    public func connect(_ t: Target) async {
        if localOnly { return }
        lock.lock()
        if stopped || relays[t]?.isUp == true || connecting.contains(t) || !_online { lock.unlock(); return }
        connecting.insert(t)
        lock.unlock()
        defer { lock.lock(); connecting.remove(t); lock.unlock() }
        do {
            _ = try await relay(t)
            await flush()
        } catch {
            retryLater(t)
        }
    }

    // ---- life cycle -------------------------------------------------------------------------------

    public func start() {
        lock.lock()
        if started || stopped { lock.unlock(); return }
        started = true
        lock.unlock()
        monitor.pathUpdateHandler = { [weak self] path in
            guard let self else { return }
            let up = path.status == .satisfied
            // a new network while online (Wi-Fi to mobile) counts as a change too: every socket asked
            let key = path.availableInterfaces.map { "\($0.type)" }.joined(separator: ",") + (path.isExpensive ? "+e" : "")
            self.lock.lock()
            let isStopped = self.stopped
            let was = self._online
            let moved = !self.pathKey.isEmpty && self.pathKey != key
            self.pathKey = key
            self._online = up
            self.lock.unlock()
            guard !isStopped else { return }
            if up != was {
                self.changed()
                if up { self.trace.restart(); self.wake() } else { self.dropSockets() }
            } else if up && moved {
                self.wake()
            }
        }
        monitor.start(queue: DispatchQueue.global())
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.lock.withLock({ self.stopped }) else { return }
            self.watchdog = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in self?.tick() }
        }
        if !localOnly { wake() } // local-only (demo) data is seeded by the app
        flushSoon()
    }

    /// Network back, app in the foreground, pull to refresh: reconnect, catch up, send.
    public func wake() {
        if localOnly { return }
        lock.lock()
        if stopped { lock.unlock(); return }
        attempts = [:]
        unsigned = [:]
        holdOff = [:]
        // a relay that said "no" to the sign-in is asked again now, on a new connection
        var no = [Relay]()
        for t in refused.keys { if let r = relays[t], !r.authed { relays[t] = nil; no.append(r) } }
        refused = [:]
        lock.unlock()
        no.forEach { $0.close() }
        // a socket that looks up may have died while the app slept: ask each one now (5 s)
        checkSockets(idle: 0)
        Task {
            await withTaskGroup(of: Void.self) { g in
                g.addTask { await self.connect(.groups) }
                g.addTask { await self.connect(.main) }
                // the signer said hello to ahead of the next send (a dead socket is found and replaced)
                if let b = self.bunker { g.addTask { await b.warm() } }
            }
            await self.flush()
        }
    }

    /// Re-sends the subscriptions (catching up from the latest event).
    public func refresh() async {
        if localOnly { return }
        for t in [Target.groups, .main] {
            lock.lock(); let had = relays[t]?.isUp == true; lock.unlock()
            if let r = try? await relay(t), had { subscribe(t, r) }
        }
        await flush()
    }

    private func tick() {
        if localOnly { return }
        lock.lock()
        let isStopped = stopped
        let isOnline = _online
        let down = [Target.groups, .main].filter { relays[$0]?.isUp != true }
        lock.unlock()
        guard !isStopped else { return }
        writeOwed()
        if isOnline { for t in down where mayConnect(t) { Task { await connect(t) } } }
        checkSockets()
        if outboxItems().contains(where: { $0.status != .failed }) { flushSoon() }
    }

    private func dropSockets() {
        lock.lock()
        let rs = relays
        relays = [:]
        let ops = opening
        opening = [:]
        lock.unlock()
        for o in ops.values { o.cancel() }
        for r in rs.values { r.onDisconnect = nil; r.close() }
        bunker?.disconnect()
    }

    /// Stopped for good: its account was switched away from or signed out.
    public var isStopped: Bool { lock.withLock { stopped } }

    public func stop() {
        lock.lock(); stopped = true; lock.unlock()
        flushIncoming()
        monitor.cancel()
        DispatchQueue.main.async { self.watchdog?.invalidate(); self.watchdog = nil }
        dropSockets()
    }

    public var relaysUp: Bool {
        if localOnly { return true }
        lock.lock(); defer { lock.unlock() }
        return relays[.groups]?.isUp == true
    }
}

/// An upload's progress (bytes sent, total), for "uploading 2.2 of 4.8 MB".
final class UploadProgress: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    let report: (Int64, Int64) -> Void
    init(_ report: @escaping (Int64, Int64) -> Void) { self.report = report }
    func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64, totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
        report(totalBytesSent, totalBytesExpectedToSend)
    }
}
