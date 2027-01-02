import Foundation

// Encrypted conversations, format 3, on this device (docs/encrypted.md §1–§28; SPEC 19.70). A port of
// the web's src/core/enc/runtime.ts (chat c8703b4): the device lists of the people I talk to, the
// conversation keys this device holds, opening 8572s, encrypting what it sends (people conversations
// and private groups), and a new device's flow (ask, the card, share, answer).
//
// The device key is the session's client key, already on this device (nothing new is generated).
// Keys are kept in this account's own database (kv "enc-keys"), never logged, never shown.
// Writing format 3 only when belfry.json says so (or this device once saw it say so: one way, §17.13);
// reading always. A guest's session does not run it (§25).

public final class EncEngine: @unchecked Sendable {
    public struct KeyRec: Codable, Equatable, Sendable {
        public var held: Enc.HeldKey
        /// the people of a people key (accounts)
        public var people: [String]?
        /// a people key's rumor as received or made (what a key pack hands on), as JSON
        public var rumor: String?
        /// my key's envelopes not confirmed out yet (P2.1): their ids, and what rebuilds them
        public var unconfirmed: [String]?
        public var madePer: [Per]?
        /// a group key's entry set as its maker claims it (adopted only while the entries add up)
        public var claimed: String?
        /// a group key I made whose envelopes aren't confirmed out (P2.2)
        public var unconfirmedGroup: [Tmpl]?
    }
    public struct Per: Codable, Equatable, Sendable { public var account: String; public var devices: [String] }
    public struct Tmpl: Codable, Equatable, Sendable {
        public var kind: Int; public var content: String; public var tags: [Tag]; public var createdAt: Int
        var template: EventTemplate { EventTemplate(kind: kind, content: content, tags: tags, createdAt: createdAt) }
        init(_ t: EventTemplate) { kind = t.kind; content = t.content; tags = t.tags; createdAt = t.createdAt }
    }

    /// Why a message could not be encrypted now: held on the device with its text kept (§9, §17).
    public enum Held: Error, Equatable, LocalizedError {
        public var errorDescription: String? { text { _ in "This person" } }
        /// Its case alone (Diagnostics: never a name or key).
        public var code: String {
            switch self {
            case .noList: return "no list"
            case .notListed: return "this device not listed"
            case .noDevice: return "no device"
            case .tooMany: return "too many devices"
            case .full: return "20 devices"
            case .fork: return "list fork"
            case .guest: return "guest"
            case .cantCheckGroup: return "group not checked"
            case .mail: return "mail"
            case .format: return "format unknown"
            case .noBelfry: return "no belfry key"
            case .notSaved: return "key not saved"
            }
        }
        case noList(String?), notListed, noDevice(String), tooMany, full, fork(String), guest, cantCheckGroup, mail, format, noBelfry
        /// A new key could not be written to this phone: nothing is encrypted with it.
        case notSaved
        public func text(_ name: (String) -> String) -> String {
            switch self {
            case .noDevice(let who): return "\(name(who)) isn’t signed in on any device · It will be sent when they are"
            case .notListed: return "This device isn’t set up for encrypted messages yet"
            case .full: return "You have 20 devices signed in · Remove one to send encrypted messages here"
            case .tooMany: return "Too many devices to encrypt for everyone here"
            case .guest: return "Not sent: this encrypted conversation now includes a guest, and guests can’t read encrypted messages yet"
            case .cantCheckGroup: return "Not sent: couldn’t check who can read this group"
            case .mail: return "E-mail from the chat waits for this belfry’s update"
            case .noBelfry: return "Not sent: this belfry’s key for e-mail isn’t known yet"
            case .notSaved: return "Not ready to encrypt: this phone couldn’t save the key. Is its storage full?"
            default: return "Not sent: couldn’t check who can read this conversation"
            }
        }
    }

    public enum Opened: Equatable {
        /// DEVICE: the signer of its seal (receipts.md §3: in Notes a receipt counts per device)
        case rumor(NostrEvent, conv: String, device: String)
        /// its key or the author's lists aren't here yet: kept, tried again (never marked seen)
        case keep(unreadable: Bool, why: String = "")
        case drop
    }

    /// A group's key from a key pack, not used yet: the pack's word is not enough that this account is
    /// in the group (the lead, 2026-12-26). See `judgeAside`.
    struct Aside: Codable, Equatable, Sendable {
        var K: String; var k: String; var group: String; var at: Int
        /// The packs that brought it: once dropped, none of them brings it again.
        var packs: Set<String> = []
    }

    let engine: SyncEngine
    let device: Data
    public let devicePub: String
    private let lock = NSLock()
    /// Over every write of the keys, with the copy it writes: two at once never leave the older one on the disk.
    /// Taken BEFORE `lock`, never while `lock` is held; `lock` itself is not held while anything is written.
    private let saveLock = NSLock()
    private var keys = [String: KeyRec]()
    private var byAlias = [String: String]()
    /// By K. Never in `keys`: nothing opens, encrypts or shares with one of these.
    private var aside = [String: Aside]()
    /// The connection a group's members were last asked on for a key set aside.
    private var asideAsked = [String: Int]()
    private var asideLater = false
    /// Keys dropped, by the pack that brought them ("<pack>:<K>"): dropped is for good, only a new pack
    /// is judged anew (vectors/group-key-packs.json). Kept in kv `enc-packs-dropped`.
    private var dropped = Set<String>()
    /// Keys held by a pack's word whose envelopes were looked for in this run.
    private var packOnlyTried = Set<String>()
    /// conversations known to be encrypted here, with their first key's date (people id, or "g:<id>")
    private var convs = [String: Int]()
    private var envSeen = Set<String>()
    private var packSeen = Set<String>()
    private var opened = Set<String>()
    /// A group key's envelopes refused after a fresh read (§28): judged again by the lists held, without
    /// asking for them or waiting. Forgotten, they were asked for again at every pass, without end.
    private var refusedKeys = Set<String>()
    private var listsRead = [String: (conn: Int, at: Double)]()
    /// When a message or a key was first held for its author's lists (`EncEngine.clock`); gone once decided.
    private var waitedFrom = [String: Double]()
    /// Whose lists each of them still waits for, and the other way round: nobody is followed for longer.
    private var waitsFor = [String: Set<String>](), waitedBy = [String: Set<String>]()
    /// Never set back, unlike the time of day: which of two things came first.
    static func clock() -> Double { ProcessInfo.processInfo.systemUptime }
    private var listAsks = ListAsks()
    private var readingLists = false, listTimer = false
    private var wanted = Set<String>()
    public private(set) var partners = [String]()
    private var dRead = [String: (at: Date, found: Bool, tries: Int)]()
    private var groupKeyRead = [String: Date]()
    /// group-key reads in flight on the groups relay (its cap is 20 subscriptions per connection)
    private var groupKeyReading = 0
    static let groupKeyReadsAtOnce = 4
    private var cantCheck = Set<String>()
    private var strangeEntries = Set<String>()
    private let startedAt = Date()
    /// What the app knows of the groups and people (set on every change of its snapshot): the
    /// private groups (closed + private), their members (39002), and who is a guest.
    public struct World: Sendable {
        public var privateIds: Set<String> = []
        public var members: [String: Set<String>] = [:]
        public var guests: Set<String> = []
        /// groups whose metadata this device has (a group not known yet: its writes wait)
        public var known: Set<String> = []
        /// keys that came by a link whose guest status the register hasn't answered yet: a send to a
        /// conversation with one of them waits (never Notes, never anyone else)
        public var unanswered: Set<String> = []
        public init(privateIds: Set<String> = [], members: [String: Set<String>] = [:], guests: Set<String> = [], known: Set<String> = [], unanswered: Set<String> = []) {
            self.privateIds = privateIds; self.members = members; self.guests = guests; self.known = known; self.unanswered = unanswered
        }
        /// The groups, their members and the guests of a snapshot. ANSWERED: the keys the register
        /// was asked about.
        public static func of(_ d: Derive, answered: Set<String>) -> World {
            var w = World()
            for g in d.allGroups() {
                if g.named || !g.metaExtra.isEmpty { w.known.insert(g.id) }
                // `private` decides, whatever the id looks like: only how a group is SHOWN depends on that
                if g.isPrivate { w.privateIds.insert(g.id); w.members[g.id] = g.members }
            }
            let kinds = d.ctx.kinds
            w.guests = Set(kinds.filter { $0.value == "guest" }.map(\.key))
            w.unanswered = Set(d.guestJoinKeys.filter { kinds[$0] == nil && !answered.contains($0) && $0 != d.me })
            return w
        }
    }
    private var world = World()
    /// The engine's data version `world` was read from, and what is needed to read it again
    /// (`freshen`): nil when it was given without them (tests).
    private var worldData = -1
    private var worldFrom: (ctx: WorldContext, answered: Set<String>)?
    /// Recursive: a changed world asks for new filters, which read the world again.
    private let freshening = NSRecursiveLock()

    /// DATA: the engine's data version D was built from. An older one than what this engine read
    /// by itself since never takes a group's privacy or members back.
    public func setWorld(from d: Derive, data: Int, answered: Set<String>) {
        var w = World.of(d, answered: answered)
        let changed = lock.withLock { () -> Bool in
            worldFrom = (d.ctx, answered)
            if data < worldData { w.privateIds = world.privateIds; w.members = world.members; w.known = world.known; w.unanswered.formUnion(world.unanswered.subtracting(answered)) }
            else { worldData = data }
            let changed = w.privateIds != world.privateIds
            // I came into a group whose key waits here: its members are asked for again
            for a in aside.values where w.members[a.group]?.contains(me) == true && world.members[a.group]?.contains(me) != true { asideAsked[a.group] = nil }
            world = w
            return changed
        }
        if changed { engine.refreshFilters(.groups) }
        if asideWaits() { Task { [weak self] in await self?.judgeAside() } }
    }

    /// Before anything is encrypted, sent in clear, or a key is made or shared: the groups as the
    /// log has them NOW, read here, on the thread that sends. Never as of the last redraw: the
    /// screens' snapshot is built in the background and comes later (the lead, 2026-12-23).
    func freshen() {
        let v = engine.dataVersion
        guard lock.withLock({ worldFrom != nil && worldData < v }) else { return }
        freshening.lock(); defer { freshening.unlock() }
        // another thread may have done it while this one waited
        guard let from = lock.withLock({ worldData < v ? worldFrom : nil }) else { return }
        let data = engine.dataVersion
        setWorld(from: Derive(events: engine.snapshot(), context: from.ctx), data: data, answered: from.answered)
    }
    public func setWorld(_ w: World) {
        lock.lock(); let changed = w.privateIds != world.privateIds; world = w; worldFrom = nil; lock.unlock()
        if changed { engine.refreshFilters(.groups) }
    }
    // Two reads of the groups, named apart on purpose. `…ForSend`: the log as it is now, at the cost
    // of building a snapshot on the calling thread; only on the way out (encrypting, sending in
    // clear, making or sharing a key), never on the main thread. `…OnScreen`: what the last
    // snapshot said, a lookup; for views, rows and filters, never to decide about a send.
    func isPrivateForSend(_ h: String) -> Bool { freshen(); return lock.withLock { world.privateIds.contains(h) } }
    func membersForSend(_ h: String) -> Set<String>? { freshen(); return lock.withLock { world.members[h] } }
    func privateGroupsForSend() -> [String] { freshen(); return privateGroupsOnScreen() }
    func privateGroupsOnScreen() -> [String] { lock.withLock { world.privateIds.filter { world.members[$0]?.contains(me) == true }.sorted() } }
    /// §26: private now, or ever encrypted on this device (a key of the group seen here).
    public func encryptedGroup(_ h: String) -> Bool { lock.withLock { world.privateIds.contains(h) || convs["g:" + h] != nil } }

    /// How a write of T in its group goes (the web's groupWriteMode): a group with a key seen here is
    /// always encrypted; on format 3 a private one is encrypted and one not known yet waits; with the
    /// format unknown on a device that saw it, private or unknown groups wait. §16.9's kinds go plain.
    /// For a send: reads the log as it is now.
    public func groupMode(_ t: EventTemplate) -> SyncEngine.GroupMode { freshen(); return lastMode(t) }
    /// Groups whose keys have rules of their own (an application's thread, a hosts' group:
    /// event-applications.md §5, §6) and events' chats: no ordinary group key is ever made or used for
    /// writing there, whatever their tags say. What would need one waits.
    static func noOrdinaryKey(_ h: String) -> Bool { AppGroups.isAppGroup(h) || Group.typeOf(h) == .event }
    private func lastMode(_ t: EventTemplate) -> SyncEngine.GroupMode {
        guard let h = t.tags.first(where: { $0.count > 1 && $0[0] == "h" })?[1], !h.isEmpty else { return .plain }
        if t.kind == Enc.key || t.kind == Enc.msg || clearInGroup(kind: t.kind, pubkey: me, tags: t.tags) { return .plain }
        let (here, priv, known) = lock.withLock { (convs["g:" + h] != nil, world.privateIds.contains(h), world.known.contains(h)) }
        if here || (priv && formatNow == 3), EncEngine.noOrdinaryKey(h) { return .hold }
        if here { return .enc }
        if formatNow == 3 { return priv ? .enc : known ? .plain : .hold }
        if formatNow == nil && seenEncrypted { return priv || !known ? .hold : .plain }
        return .plain
    }
    func isGuest(_ a: String) -> Bool { lock.withLock { world.guests.contains(a) } }
    public var onKeys: (() -> Void)?
    public var onV1Secrets: (([(lb: String, secret: String)]) -> Void)?
    public var v1Provider: () -> [(lb: String, secret: String)] = { [] }

    public init(engine: SyncEngine, deviceSecret: Data) {
        self.engine = engine
        self.device = deviceSecret
        self.devicePub = Enc.pub(deviceSecret)
        for a in engine.db.get("enc-keys-aside", as: [Aside].self) ?? [] where Enc.isKey(a.K) && Enc.isKey(a.k) { aside[a.K] = a }
        dropped = engine.db.get("enc-packs-dropped", as: Set<String>.self) ?? []
        var moved = false
        for r in engine.db.get("enc-keys", as: [KeyRec].self) ?? [] where Enc.isKey(r.held.K) && Enc.isKey(r.held.k) {
            // taken from a pack by an earlier version, which used it at once: judged now, once
            if EncEngine.onlyFromPack(r), engine.db.get("enc-aside-moved", as: Bool.self) != true {
                aside[r.held.K] = Aside(K: r.held.K, k: r.held.k, group: String(r.held.conv.dropFirst(2)), at: r.held.at)
                moved = true
            } else { _ = holdKey(r) }
        }
        for (c, at) in engine.db.get("enc-convs", as: [String: Int].self) ?? [:] { noteConv(c, at) }
        firstN = engine.db.get("enc-first-n", as: Int.self) ?? 0
        answeredHere = engine.db.get("enc-answered", as: [String: String].self) ?? [:]
        answeredAt = engine.db.get("enc-answered-at", as: [String: Int].self) ?? [:]
        asked = engine.db.get("enc-asked", as: AskedRec.self)
        if engine.config.encryptedFormat == 3 { engine.db.set("enc-format3", true) }
        if moved { keepEnveloped(); save() }
        engine.db.set("enc-aside-moved", true)
    }

    var me: String { engine.me }
    var belfry: String? { engine.config.belfryKey }
    var groupsKey: String? { engine.config.groupsKeyHex }

    /// §12 + §17.13: format 3 is what this belfry writes (belfry.json, or this device once saw it).
    public var writes3: Bool {
        if engine.db.get("enc-format3", as: Bool.self) == true { return true }
        if engine.config.encryptedFormat == 3 || configFormat() == 3 { engine.db.set("enc-format3", true); return true }
        return false
    }
    /// The app's belfry.json as it has it now (it may be newer than the engine's copy).
    private var cfgFormat: Int?
    public func setConfigFormat(_ f: Int?) {
        lock.withLock { cfgFormat = f }
        if f != nil { engine.db.set("enc-seen", true) }
        if f == 3 { engine.db.set("enc-format3", true) }
    }
    func configFormat() -> Int? { lock.withLock { cfgFormat } }
    /// belfry.json as the belfry answered it ON THIS RUN (never the stored copy): its format, and when.
    private var readFormat: (format: Int?, at: Date)?
    private var formatReads = 0
    /// How long a read 1 counts (the web's freshFormat: 5 minutes).
    public static let formatFresh: TimeInterval = 300
    public func formatRead(_ f: Int?, at: Date = Date()) {
        guard at > .distantPast else { return }
        lock.withLock { readFormat = (f, at); formatReads += 1 }
        setConfigFormat(f)
        if f == 3 { engine.dropV1Keys() }
    }
    /// Version-1 key events (§12, §17.13): never once format 3 was seen; allowed only while a 1
    /// (or a belfry.json with no "encrypted" object, as `freshFormat` reads it) was read on this
    /// run less than five minutes ago; otherwise held. No object on a device that saw one: held.
    public func v1Writes(now: Date = Date()) -> SyncEngine.V1Writes {
        if writes3 { return .never }
        guard let r = lock.withLock({ readFormat }), now.timeIntervalSince(r.at) < EncEngine.formatFresh else { return .hold }
        return readAnswer(r.format) == 1 ? .allowed : .hold
    }
    /// What a belfry.json read on this run says: its format; with no "encrypted" object, 1 on a
    /// device that never saw one, and NOTHING on a device that did (P1-5, as the web and Android:
    /// a belfry.json that lost the object must not turn a device back to version 1; it holds).
    public func readAnswer(_ format: Int?) -> Int? {
        if writes3 { return 3 }
        if let format { return format }
        return seenEncrypted ? nil : 1
    }
    /// The format to write now (the web's freshFormat): 3 for good, or a 1 read in the last 5 minutes
    /// (read again first when older); nil: unknown or a stale 1 (the caller holds).
    public var freshFormat: (() async -> Int?)?
    /// 3 when this device writes format 3; 1 when belfry.json says 1; nil when it says nothing.
    var formatNow: Int? { writes3 ? 3 : (configFormat() ?? engine.config.encryptedFormat) }
    /// This device saw an "encrypted" object in belfry.json once (then an unknown format holds).
    public var seenEncrypted: Bool { EncEngine.expected(db: engine.db, config: engine.config) }
    /// Format 3 is, or was, seen for this account (DirectMessages and the outbox hold without an engine).
    public static func expected(db: Database, config: BelfryConfig) -> Bool {
        if config.encryptedFormat != nil { db.set("enc-seen", true) }
        return config.encryptedFormat == 3 || db.get("enc-format3", as: Bool.self) == true || db.get("enc-seen", as: Bool.self) == true
    }
    /// The format a send uses now: 3 for good, or what belfry.json says, READ ON THIS RUN (§17.13;
    /// the lead, 2026-12-22: a kept 1, or a belfry never seen with "encrypted", is not enough: the
    /// message waits for the read). Nil: unknown, the caller holds.
    public func sendFormat() async -> Int? {
        if writes3 { return 3 }
        return await freshFormat?() ?? nil
    }

    private func save() {
        saveLock.lock(); defer { saveLock.unlock() }
        lock.lock(); let ks = Array(keys.values); let cs = convs; let out = Array(aside.values); let no = dropped; lock.unlock()
        engine.db.set("enc-packs-dropped", no)
        // first where they wait: a stop in between loses none
        engine.db.set("enc-keys-aside", out)
        engine.db.set("enc-keys", ks)
        engine.db.set("enc-convs", cs)
    }
    /// A key just made here: on the disk first, then held, so that nothing is ever encrypted with one a
    /// restart would lose. FOUND: a key another send made meanwhile is used, and MADE is forgotten.
    private func keepNew(_ made: KeyRec, unless found: () -> KeyRec?) throws -> KeyRec {
        saveLock.lock(); defer { saveLock.unlock() }
        if let k = found() { return k }
        let ks = lock.withLock { Array(keys.values) } + [made]
        guard engine.db.set("enc-keys", ks) else { throw Held.notSaved }
        let cs = lock.withLock { () -> [String: Int] in _ = holdKey(made); return convs }
        engine.db.set("enc-convs", cs)
        return made
    }
    private func noteConv(_ c: String, _ at: Int) {
        if let was = convs[c], was <= at { return }
        convs[c] = at
        // a group's first key: clear events after it go (§17.2)
        if c.hasPrefix("g:") { let e = engine; DispatchQueue.global().async { e.recheckRefused() } }
    }
    /// §17.12: the first valid declaration of a K stays; only "unconfirmed" clears or a live
    /// envelope upgrades metadata of a key previously loaded from a pack.
    @discardableResult
    private func holdKey(_ r: KeyRec) -> Bool {
        if var had = keys[r.held.K] {
            var updated = false
            if had.unconfirmed != nil && r.unconfirmed == nil { had.unconfirmed = nil; updated = true }
            // §17.12: only the same key may add what its first copy lacked; another k under this K changes nothing
            guard had.held.k == r.held.k else {
                if updated { keys[r.held.K] = had }
                return updated
            }
            if !had.held.mine && r.held.mine { had.held.mine = true; updated = true }
            if had.held.lists.isEmpty && !r.held.lists.isEmpty { had.held.lists = r.held.lists; updated = true }
            if had.claimed == nil && r.claimed != nil { had.claimed = r.claimed; updated = true }
            if updated { keys[r.held.K] = had }
            return updated
        }
        keys[r.held.K] = r
        byAlias[Enc.alias(r.held.K, me)] = r.held.K
        noteConv(r.held.conv, r.held.at)
        return true
    }
    public var keyCount: Int { lock.lock(); defer { lock.unlock() }; return keys.count }

    // ---- device lists ------------------------------------------------------------------------

    /// §17.1 + §20: an account's devices: its chain; the service keys their own device; unknown otherwise.
    public func devices(_ account: String) -> Enc.Devices {
        if !account.isEmpty, account == belfry || account == groupsKey { return .service }
        guard let b = belfry else { return .unknown }
        let lists = engine.snapshot().filter { $0.kind == Enc.list && $0.pubkey == b }
        return Enc.chainOf(lists, belfry: b, account: account).map { .chain($0) } ?? .unknown
    }
    func chain(_ a: String) -> Enc.Chain? { if case .chain(let c) = devices(a) { return c }; return nil }

    /// Changes when keys or lists may have changed (MSG-105: held messages are tried again at once).
    public func changeStamp() -> String {
        // a read of belfry.json counts as a change: a message held for the format goes right after it
        "\(lock.withLock { "\(keys.count)|\(formatReads)" })|\(engine.latest([Enc.list, Enc.key, Enc.pack]))"
    }

    /// The people I talk to: their lists are kept on the live subscription.
    public func setPartners(_ ps: [String]) {
        let next = Array(Set(ps)).sorted()
        lock.lock(); let same = next == partners; partners = next; lock.unlock()
        if !same { engine.refreshFilters(.main) }
    }

    /// The subscription's filters for the community relay (lists, my keys, messages, packs, asks).
    /// Once an initial catch-up succeeded, scope 8571/8572/8573 by `since` so filter refreshes don't
    /// replay 2000 historical messages down the live socket (`catchUp()` handles gaps).
    public func mainFilters() -> [[String: Any]] {
        guard let b = belfry else { return [] }
        lock.lock(); let ps = Array(Set([me] + partners + wanted)); lock.unlock()
        var msgFilter: [String: Any] = ["kinds": [Enc.key, Enc.msg, Enc.pack], "#p": [me], "limit": 2000]
        if engine.db.get("enc-caught-up", as: Int.self) != nil {
            let latest = engine.latestEncForMe()
            if latest > 0 { msgFilter["since"] = max(0, latest - 3600) }
        }
        return [
            ["kinds": [Enc.list], "authors": [b], "#p": ps, "limit": 2000],
            msgFilter,
            ["kinds": [Enc.ask, Enc.answer], "#p": [me], "limit": 200],
        ]
    }
    /// Once per connection to the community relay (after AUTH): everything of mine the live
    /// subscription's limit may have cut, paged (the relay answers 300 at most), since the last
    /// complete catch-up less an hour.
    private var caughtUpOn: Int?
    public func catchUp() async {
        guard let b = belfry, let conn = engine.connection(.main), lock.withLock({ caughtUpOn != conn }) else { return }
        lock.withLock { caughtUpOn = conn }
        let since = max(0, (engine.db.get("enc-caught-up", as: Int.self) ?? 0) - 3600)
        let started = Int(Date().timeIntervalSince1970), began = EncEngine.clock()
        let ps = lock.withLock { Array(Set([me] + partners + wanted)) }
        guard let got = await engine.queryPaged(.main, [["kinds": [Enc.list], "authors": [b], "#p": ps]], timeout: 8, maxPages: 1000, total: 60) else { catchUpLater(conn); return }
        _ = engine.add(got)
        lock.withLock { for a in ps { listsRead[a] = (conn, began) } }
        // a long one that breaks off goes on where it was (MSG-115)
        let mine = me
        guard await engine.readStream(.main, "enc", since: since, filters: { [["kinds": [Enc.key, Enc.msg, Enc.pack, Enc.ask, Enc.answer], "#p": [mine], "since": $0]] }) else {
            catchUpLater(conn) // what did come is in the log and used from there
            return
        }
        engine.db.set("enc-caught-up", started)
        takeEnvelopes()
        onKeys?()
        readWanted()
    }

    /// Not complete: again after a minute on this connection (a new one does its own). Until then CONN
    /// counts as asked: the pages that did come call `catchUp` again at once, and it went round without a pause.
    private func catchUpLater(_ conn: Int) {
        DispatchQueue.global().asyncAfter(deadline: .now() + SyncEngine.catchUpAgain) { [weak self] in
            guard let self, self.engine.connection(.main) == conn else { return }
            self.lock.withLock { if self.caughtUpOn == conn { self.caughtUpOn = nil } }
            Task { await self.catchUp() }
        }
    }

    /// Per private group: its 8571 and 8572 on the groups relay.
    public func groupFilters() -> [[String: Any]] {
        let ids = privateGroupsOnScreen() // asked again when the world changes (`setWorld`)
        guard !ids.isEmpty else { return [] }
        var f: [String: Any] = ["kinds": [Enc.key, Enc.msg], "#h": ids, "limit": 2000]
        let latest = engine.latestEncForGroups()
        if latest > 0 { f["since"] = max(0, latest - 3600) }
        return [f]
    }

    /// Tests: every list counts as read whole on this connection (a local-only engine has none).
    var assumeRead = false
    private func readOnThisConnection(_ a: String) -> Bool {
        if assumeRead { return true }
        guard let c = engine.connection(.main) else { return false }
        lock.lock(); defer { lock.unlock() }
        return listsRead[a]?.conn == c
    }
    /// A no that a newer list of ACCOUNT could turn around (§28): everything else about the event is
    /// right (the callers check that), only its device was not in force at its date by the lists held
    /// here. On none of them (just signed in), taken off, or not yet on: it may have been listed since.
    private func newerListMayTurn(_ account: String) -> Bool { chain(account) != nil }
    /// ACCOUNT's lists were read whole in a read that began after ID was first held for them, by this
    /// phone's running clock alone: judged by the message's date, a sender's slow clock or this phone's fast
    /// one made an older read count, and the message was dropped for good.
    private func readSinceHeld(_ id: String, _ account: String) -> Bool {
        let now = EncEngine.clock()
        lock.lock()
        let first = waitedFrom[id] ?? now
        if waitedFrom[id] == nil { waitedFrom[id] = now }
        lock.unlock()
        if assumeRead { return true }
        guard let c = conn else { return false }
        return lock.withLock { listsRead[account].map { $0.conn == c && $0.at > first } ?? false }
    }
    /// My lists read again: is DEVICE still on the current one? nil: they could not be read whole.
    public func stillListed(_ device: String) async -> Bool? {
        guard await readLists([me], timeout: 5), let c = chain(me), !c.gaps else { return nil }
        return c.current.devices.contains(device)
    }
    /// Read ACCOUNTS' lists whole on this connection; true when the read completed (after AUTH only).
    func readLists(_ accounts: [String], timeout: TimeInterval) async -> Bool {
        guard let b = belfry, !accounts.isEmpty, let conn = engine.connection(.main) else { return false }
        let readAt = EncEngine.clock() // when it began: what is listed later may not be in it
        guard let got = await engine.queryPaged(.main, [["kinds": [Enc.list], "authors": [b], "#p": accounts]], timeout: timeout, maxPages: 20, total: timeout) else { return false }
        _ = engine.add(got)
        readOver(accounts, began: readAt, on: conn)
        return true
    }
    /// ID can't be judged with the lists of ACCOUNTS held here: this device asks for them itself, at
    /// once (§28); those already read whole since ID was first held have said all they know.
    private func ask(_ accounts: [String], for id: String) {
        let need = accounts.filter { devices($0) != .service && !readSinceHeld(id, $0) }
        waits(id, for: Set(need))
        if !need.isEmpty { want(need) }
    }
    /// ID waits for the lists of ACCOUNTS and of nobody else; an account nothing waits for is no
    /// longer followed (a stranger's junk never keeps the places of real people).
    private func waits(_ id: String, for accounts: Set<String>) {
        lock.withLock {
            for a in (waitsFor[id] ?? []).subtracting(accounts) {
                waitedBy[a]?.remove(id)
                if waitedBy[a]?.isEmpty != false { waitedBy[a] = nil; wanted.remove(a) }
            }
            for a in accounts { waitedBy[a, default: []].insert(id) }
            waitsFor[id] = accounts.isEmpty ? nil : accounts
        }
    }
    /// ID is taken or refused.
    private func decided(_ id: String) {
        guard lock.withLock({ waitedFrom[id] != nil }) else { return }
        waits(id, for: [])
        lock.withLock { waitedFrom[id] = nil }
    }
    /// ACCOUNT's lists, read whole since ID was first held, are complete and still say no. With gaps
    /// between them nothing is refused.
    /// READ is asked with `readAlready` BEFORE the lists HELD are looked at: asked after, a read that
    /// ended in between made its own lists' absence from HELD a refusal for good (belfry-android, 2026-12-25).
    private func settled(read: Bool, _ held: Enc.Devices) -> Bool {
        guard read, case .chain(let c) = held else { return false }
        return !c.gaps
    }
    /// ACCOUNT's lists were read whole in a read that began after ID was first held; false for one
    /// not held yet. The read puts the lists in the log first and is counted after.
    private func readAlready(_ id: String, _ account: String) -> Bool {
        if assumeRead { return true }
        guard let c = conn else { return false }
        return lock.withLock {
            guard let first = waitedFrom[id], let r = listsRead[account] else { return false }
            return r.conn == c && r.at > first
        }
    }
    /// The connection the reads count on; tests have none and set one.
    private var conn: Int? { engine.connection(.main) ?? testConn }
    var testConn: Int?
    /// Tests: right after the lists were looked at for this event.
    var looked: ((String) -> Void)?
    /// A read of ACCOUNTS' lists that began at BEGAN is over and its lists are in the log.
    func readOver(_ accounts: [String], began: Double, on conn: Int) {
        lock.withLock { for a in accounts { listsRead[a] = (conn, began) } }
    }
    /// Tests: a private group's 8572 that was judged for good.
    func judged(_ id: String) -> Bool { lock.withLock { opened.contains(id) } }
    /// The accounts whose lists the live subscription follows (tests).
    var listsFollowed: Set<String> { lock.withLock { wanted } }
    private func want(_ accounts: [String]) {
        let list = accounts.prefix(200).filter { Enc.isKey($0) }.map { (key: $0, newest: chain($0)?.current.id) }
        let now = EncEngine.clock()
        lock.lock()
        // followed on the live subscription too, within bounds: a stranger can name any number of accounts
        let fresh = list.map(\.key).filter { !wanted.contains($0) && !partners.contains($0) }.prefix(max(0, 300 - wanted.count))
        for a in fresh { wanted.insert(a) }
        for a in list { listAsks.want(a.key, newest: a.newest, now: now) }
        lock.unlock()
        if !fresh.isEmpty { engine.refreshFilters(.main) }
        readWanted()
    }
    /// The one place that reads lists for what waits: one read at a time, `ListAsks` says when and
    /// whose. Off line nothing is asked; the next connection does (`catchUp`).
    private func readWanted() {
        guard engine.connection(.main) != nil else { return }
        let now = EncEngine.clock()
        lock.lock()
        if readingLists { lock.unlock(); return }
        let batch = listAsks.next(now: now)
        if batch.isEmpty {
            guard let at = listAsks.nextAt, !listTimer else { lock.unlock(); return }
            listTimer = true
            lock.unlock()
            DispatchQueue.global().asyncAfter(deadline: .now() + max(0.1, at - now)) { [weak self] in
                guard let self else { return }
                self.lock.withLock { self.listTimer = false }
                self.readWanted()
            }
            return
        }
        readingLists = true
        lock.unlock()
        Task { [weak self] in
            guard let self else { return }
            let ok = await self.readLists(batch, timeout: 5)
            self.lock.withLock {
                self.readingLists = false
                if !ok { self.listAsks.failed(batch, now: EncEngine.clock()) }
            }
            if ok {
                self.takeEnvelopes()
                self.onKeys?()
            }
            self.readWanted()
        }
    }

    public enum Listed: String, Sendable { case yes, notYet, held, full }
    public var chatSessions = 0
    /// This device on its own account's current list; "full": twenty and not listed (§17.4).
    public func listedHere() -> Listed {
        let c = chain(me)
        if let c, c.current.devices.contains(devicePub) { return .yes }
        if let c, c.current.devices.count >= Enc.maxList, chatSessions >= Enc.maxList { return .full }
        return Date().timeIntervalSince(startedAt) < 60 ? .notYet : .held
    }
    /// How many devices my current list has (Notes' "Encrypted for your N devices").
    public func myListDevices() -> Int { chain(me)?.current.devices.count ?? 0 }

    // ---- receiving ---------------------------------------------------------------------------

    /// Envelopes for my account: my entries opened and judged; held when accepted (§5, §16.2). Then packs.
    public func takeEnvelopes() {
        let m = me
        var changed = false
        for e in engine.snapshot() where e.kind == Enc.key && e.hasTag("p", m) {
            lock.lock(); let seen = envSeen.contains(e.id); lock.unlock()
            if seen { continue }
            var o: (seal: NostrEvent, rumor: NostrEvent)?
            do { o = try Enc.openPeopleEnvelope(device: device, e) } catch { lock.lock(); envSeen.insert(e.id); lock.unlock(); continue }
            checkEntries(e)
            guard let o else { lock.lock(); envSeen.insert(e.id); lock.unlock(); continue }
            let asked = Set(Enc.values(o.rumor.tags, "p"))
            let read = asked.filter { readAlready(e.id, $0) }
            var known = [String: Enc.Devices]()
            for a in asked { known[a] = devices(a) }
            looked?(e.id)
            let v = Enc.acceptKeyRumor(o.rumor, receiver: m, devices: { known[$0] ?? .unknown })
            if v == .wait {
                // §28: refused once the lists of everybody it names were read whole since it came and it
                // still can't be judged (junk naming accounts without a list); never while one has gaps
                let named = asked.filter { known[$0] != .service }
                let unread = named.filter { !read.contains($0) }
                let gaps = named.contains { if case .chain(let c)? = known[$0] { return c.gaps }; return false }
                if !unread.isEmpty || gaps { ask(Array(unread), for: e.id); continue }
            }
            decided(e.id)
            lock.lock(); envSeen.insert(e.id); lock.unlock()
            guard v == .ok, let K = o.rumor.tag("K") else { continue }
            let r = o.rumor
            let people = Enc.values(r.tags, "p")
            let named = r.tags.first { $0.count > 2 && $0[0] == "list" && $0[1] == m }?[2]
            let mine = named.flatMap { n in chain(m)?.list(n)?.devices.contains(r.pubkey) } ?? false
            let lists = Enc.peopleLists(r.tags.filter { $0.count > 2 && $0[0] == "list" }.map { (account: $0[1], id: $0[2]) })
            let held = Enc.HeldKey(K: K, k: r.content, conv: Enc.peopleId(people), mine: mine, service: r.pubkey == belfry || r.pubkey == groupsKey, lists: lists, at: r.createdAt)
            lock.lock(); let took = holdKey(KeyRec(held: held, people: people, rumor: Enc.rumorJSON(r))); lock.unlock()
            if took { changed = true }
        }
        if let c = chain(m), c.current.devices.contains(devicePub) {
            if firstN == 0 { firstN = c.current.n; engine.db.set("enc-first-n", firstN) }
            if engine.db.get("enc-listed-by", as: String.self) == nil {
                RemovedDevice.listedBy(engine.db, lists: heldLists, account: m, device: devicePub)
            }
            sayReads()
        }
        if takePacks() { changed = true }
        // a maker's device list may have come: an envelope that waited for it holds its key now
        if keepEnveloped() { changed = true }
        if changed { save(); onKeys?() }
        if asideWaits() { Task { [weak self] in await self?.judgeAside() } }
    }

    /// An 8572 for me: its rumor when it opens and is accepted.
    public func open(_ e: NostrEvent) async -> Opened {
        guard let d = Enc.named(e) else { return .drop }
        lock.lock(); var K = byAlias[d]; lock.unlock()
        if K == nil { takeEnvelopes(); lock.lock(); K = byAlias[d]; lock.unlock() }
        guard let K, let key = (lock.withLock { keys[K] }) else {
            // its envelopes, asked by #d: 5s retry while none found yet (relay race / pre-AUTH),
            // 60s once envelopes were found without my entry ("can't be read on this device")
            let r = lock.withLock { dRead[d] }
            let cooldown: TimeInterval = (r?.found == true) ? 60 : 5
            if r == nil || Date().timeIntervalSince(r!.at) > cooldown {
                let tries = (r?.tries ?? 0) + 1
                lock.withLock { dRead[d] = (Date(), r?.found ?? false, tries) }
                Task { [weak self] in
                    guard let self else { return }
                    guard let got = await self.engine.queryPaged(.main, [["kinds": [Enc.key], "#p": [self.me], "#d": [d]]], timeout: 5) else {
                        // query failed/timed out (e.g. pre-AUTH): don't throttle for 60s; retry once after cooldown
                        if tries < 3 {
                            DispatchQueue.global().asyncAfter(deadline: .now() + 5.5) { [weak self] in self?.onKeys?() }
                        }
                        return
                    }
                    _ = self.engine.add(got)
                    let mineIn = got.contains { env in ((try? Enc.openPeopleEnvelope(device: self.device, env)) ?? nil) != nil }
                    self.lock.withLock { self.dRead[d] = (Date(), !got.isEmpty && !mineIn, tries) }
                    self.takeEnvelopes()
                    if got.isEmpty && tries < 3 {
                        DispatchQueue.global().asyncAfter(deadline: .now() + 5.5) { [weak self] in self?.onKeys?() }
                    }
                }
            }
            return .keep(unreadable: r?.found ?? false, why: (r?.found ?? false) ? "its key has no entry for this device" : "its key is not here yet")
        }
        guard let o = try? Enc.openPeopleMessage(k: key.held.k, e) else { return .drop }
        let already = readAlready(e.id, o.rumor.pubkey), held = devices(o.rumor.pubkey)
        looked?(e.id)
        var v = Enc.acceptPeopleMessage(outer: e, seal: o.seal, rumor: o.rumor, keyPeople: key.held.conv, devices: held)
        // a device not in force by the lists held here: the next list may have it (§28 a, b; §21's grace)
        if v == .no, Enc.peopleOf(o.rumor) == key.held.conv, o.rumor.createdAt <= e.createdAt + Enc.skew, newerListMayTurn(o.rumor.pubkey) { v = .wait }
        if v == .wait {
            // Dropped only when a complete read that BEGAN after it was first held here finds no such device (§28);
            // otherwise a newly added device whose 8572 arrived before its 8570 would be permanently dropped.
            if settled(read: already, held) { decided(e.id); return .drop }
            ask([o.rumor.pubkey], for: e.id)
            // read, and still nothing to judge it by: kept (a list may come), asked for no more on this connection
            let read = readSinceHeld(e.id, o.rumor.pubkey)
            return .keep(unreadable: false, why: !read ? "waiting for the sender's device list" : chain(o.rumor.pubkey) == nil ? "the sender has no device list" : "the sender's device lists have gaps")
        }
        decided(e.id)
        if v == .no { return .drop }
        lock.withLock { noteConv(key.held.conv, key.held.at) }
        return .rumor(o.rumor, conv: key.held.conv, device: o.seal.pubkey)
    }

    /// Is this people conversation encrypted here (§18.6), by its accounts.
    public func isEncrypted(_ accounts: [String]) -> Bool { lock.withLock { convs[Enc.peopleId(accounts)] != nil } }
    public func firstKeyAt(_ accounts: [String]) -> Int? { lock.withLock { convs[Enc.peopleId(accounts)] } }

    // ---- sending, people conversations -------------------------------------------------------

    /// §17.2 + §18.6: a conversation over 100 devices goes unencrypted only when it was never
    /// encrypted, known from a complete read of every envelope and message for me on this connection.
    /// Tests: as if everything encrypted for me had been read (there is no relay to read it from).
    var assumeWholeRead = false
    private func neverEncrypted(_ conv: String) async -> Bool {
        if lock.withLock({ convs[conv] != nil }) { return false }
        if assumeWholeRead { return true }
        guard let got = await engine.queryPaged(.main, [["kinds": [Enc.key, Enc.msg], "#p": [me]]], timeout: 8, maxPages: 100, total: 15) else { return false }
        _ = engine.add(got)
        takeEnvelopes()
        if got.contains(where: { e in Enc.named(e).map { d in lock.withLock { byAlias[d] == nil } } ?? false }) { return false }
        return lock.withLock { convs[conv] == nil }
    }

    /// The events that carry RUMOR to PEOPLE encrypted: a new key's envelopes first (or its
    /// unconfirmed ones again), then one copy per person. nil: not encrypted (a conversation that
    /// starts over 100 devices: no lock). Throws Held when it can't be encrypted now. MISSING:
    /// people with no device (§17.5). Never another account's key (§17.8), never backdated (§17.11).
    /// RECEIPT (receipts.md §3): every copy is tagged silent + receipt, and a receipt never starts a
    /// key: without one this device can use it throws Held (a held conversation sends no receipt).
    public func encrypt(_ rumor: NostrEvent, people: [String], receipt: Bool = false, silentFor: ((String) -> Bool)? = nil, onGuest: (() -> Void)? = nil) async throws -> (events: [NostrEvent], missing: [String])? {
        let m = me
        let all = Array(Set([m] + people)).sorted()
        freshen()
        if lock.withLock({ all.contains(where: world.unanswered.contains) }) { throw Held.noList(nil) }
        // ONGUEST: nil is for a guest's sake. Said here: who is one may change before this returns (19.116)
        if all.contains(where: { isGuest($0) }) { onGuest?(); if await neverEncrypted(Enc.peopleId(all)) { return nil }; throw Held.guest }
        guard Enc.peopleOf(rumor) == Enc.peopleId(all) else { throw Enc.Failure.notAMessage }
        guard Enc.rumorJSON(Enc.withId(rumor)).utf8.count <= Enc.maxRumor else { throw Enc.Failure.tooLong }
        let toRead = all.filter { a in devices(a) != .service && (!readOnThisConnection(a) || devices(a) == .unknown) }
        if !toRead.isEmpty, !(await readLists(toRead, timeout: 3)) { throw Held.noList(nil) }
        switch listedHere() { case .yes: break; case .full: throw Held.full; default: throw Held.notListed }
        var per = [(account: String, list: String?, devices: [String])]()
        for a in all {
            switch devices(a) {
            case .unknown: throw Held.noList(a)
            case .service: per.append((a, nil, [a]))
            case .chain(let c):
                if c.fork || c.invalidAbove { throw Held.fork(a) }
                per.append((a, c.current.id, Enc.receivers(c.current)))
            }
        }
        let missing = per.filter { $0.account != m && $0.devices.isEmpty }.map(\.account)
        let others = per.filter { $0.account != m }
        if !others.isEmpty, missing.count == others.count { throw Held.noDevice(missing[0]) }
        let total = per.reduce(0) { $0 + $1.devices.count }
        let conv = Enc.peopleId(all)
        if total > Enc.maxPeopleDevices { if await neverEncrypted(conv) { return nil }; throw Held.tooMany }
        let lists = Enc.peopleLists(per.compactMap { p in p.list.map { (account: p.account, id: $0) } })
        var out = [NostrEvent]()
        func held() -> KeyRec? { lock.withLock { Enc.pickKey(keys.values.map(\.held), conv: conv, lists: lists).flatMap { keys[$0.K] } } }
        var key = held()
        // one by another device of mine that came and was not looked at yet (the engine started a moment ago: a guest just made a
        // member) is used, never a new one made beside it (19.117)
        if key == nil { takeEnvelopes(); key = held() }
        if key == nil, receipt { throw Held.noList(nil) }
        var fresh = false
        if key == nil {
            let nk = Enc.newKey()
            let r = Enc.keyRumor(maker: devicePub, k: nk.k, people: per.map { ($0.account, $0.list) })
            let made = per.filter { !$0.devices.isEmpty }.map { (account: $0.account, devices: $0.devices) }
            let envs = try Enc.peopleEnvelopes(maker: device, rumor: r, people: made)
            let rec = KeyRec(held: Enc.HeldKey(K: nk.K, k: nk.k, conv: conv, mine: true, lists: lists, at: r.createdAt), people: all, rumor: Enc.rumorJSON(r),
                             unconfirmed: envs.map(\.id), madePer: made.map { Per(account: $0.account, devices: $0.devices) })
            let kept = try keepNew(rec, unless: held)
            key = kept
            fresh = kept.held.K == rec.held.K
            if fresh { out += envs }
        }
        if !fresh, let k = key, let ids = k.unconfirmed, !ids.isEmpty {
            // its envelopes not confirmed out: the SAME key's envelopes again with a fresh date (N1)
            let live = Set(engine.outboxItems().filter { $0.status == .queued }.compactMap { $0.signed?.id })
            if ids.contains(where: { !live.contains($0) }), let per = k.madePer, let rj = k.rumor, let r = try? Enc.rumor(rj) {
                let again = try Enc.peopleEnvelopes(maker: device, rumor: r, people: per.map { (account: $0.account, devices: $0.devices) })
                lock.withLock { keys[k.held.K]?.unconfirmed = again.map(\.id) }
                save()
                out += again
            }
        }
        let to = all.filter { !missing.contains($0) }
        out += try Enc.peopleMessage(device: device, rumor: rumor, K: key!.held.K, people: to, me: m, receipt: receipt, silentFor: silentFor)
        lock.withLock { noteConv(conv, key!.held.at) }
        return (out, missing)
    }

    // ---- typing (docs/typing.md §7, kind 28572) ---------------------------------------------------

    /// The 28572s that tell the OTHER people of a conversation that I type (or stop), one copy each,
    /// none to myself. Only with a key this device holds for exactly this conversation and would use
    /// now: no key, no list read, no envelope; any doubt = nil (no typing event).
    public func typingForPeople(_ rumor: NostrEvent, people: [String]) -> [NostrEvent]? {
        let m = me
        let all = Array(Set([m] + people)).sorted()
        let others = all.filter { $0 != m }
        guard !others.isEmpty, rumor.kind == Typing.kind, Enc.peopleOf(rumor) == Enc.peopleId(all) else { return nil }
        freshen()
        if lock.withLock({ all.contains(where: world.unanswered.contains) }) { return nil }
        guard listedHere() == .yes else { return nil }
        var per = [(account: String, id: String)]()
        for a in all {
            switch devices(a) {
            case .unknown: return nil
            case .service: continue
            case .chain(let c):
                if c.fork || c.invalidAbove { return nil }
                per.append((a, c.current.id))
            }
        }
        let conv = Enc.peopleId(all)
        let lists = Enc.peopleLists(per)
        guard let key = lock.withLock({ Enc.pickKey(keys.values.map(\.held), conv: conv, lists: lists) }),
              // its envelopes out already: the others can open it
              lock.withLock({ keys[key.K]?.unconfirmed?.isEmpty ?? true }) else { return nil }
        return try? Enc.peopleMessage(device: device, rumor: rumor, K: key.K, people: others, me: m, kind: Enc.typing)
    }

    /// The 28572 for private group H (signed by the signer): only with the group key this device
    /// would use now, matching current members' current device lists; no 39002 read, no new key.
    public func typingForGroup(_ h: String, rumor: NostrEvent) -> EventTemplate? {
        guard rumor.kind == Typing.kind, groupEncrypts(h), listedHere() == .yes else { return nil }
        if EncEngine.noOrdinaryKey(h) { return nil }
        // two member lists of one second: who is in it is not known before the relay was asked
        guard engine.membersSettled(h), let members = membersForSend(h), members.contains(me) else { return nil }
        var devs = [String]()
        for a in members.sorted() {
            switch devices(a) {
            case .unknown: return nil
            case .service: devs.append(a)
            case .chain(let c):
                if isGuest(a) { continue }
                if c.fork || c.invalidAbove { return nil }
                devs += Enc.receivers(c.current)
            }
        }
        let set = Enc.deviceSet(devs)
        let now = Int(Date().timeIntervalSince1970)
        guard let key = lock.withLock({ Enc.pickKey(keys.values.map(\.held), conv: "g:" + h, lists: set, now: now) }),
              lock.withLock({ keys[key.K]?.unconfirmedGroup == nil }) else { return nil }
        return try? Enc.groupMessage(device: device, rumor: Enc.withId(rumor), K: key.K, group: h, kind: Enc.typing)
    }

    /// A 28572: the typing rumor and where, when it opens and is accepted with a key this device
    /// already holds. Anything else: nil, without a trace (no envelope fetched, nothing kept).
    public func openTyping(_ e: NostrEvent) -> (seen: Enc.TypingSeen, conv: String)? {
        guard e.kind == Enc.typing, let d = Enc.named(e) else { return nil }
        let now = Int(Date().timeIntervalSince1970)
        if let h = e.tag("h") {
            guard let k = lock.withLock({ keys[d] }), k.held.conv == "g:" + h,
                  let seen = Enc.readTyping(e, k: k.held.k, group: h, devices: devices, me: me, now: now) else { return nil }
            return (seen, "g:" + h)
        }
        guard let K = lock.withLock({ byAlias[d] }), let key = lock.withLock({ keys[K] }),
              let seen = Enc.readTyping(e, k: key.held.k, keyPeople: key.held.conv, devices: devices, me: me, now: now) else { return nil }
        return (seen, key.held.conv)
    }

    /// The outbox took one of my envelopes out: confirmed.
    public func confirmed(_ id: String) {
        var changed = false
        lock.lock()
        for (K, k) in keys where k.unconfirmed?.contains(id) == true {
            var x = k
            x.unconfirmed = k.unconfirmed!.filter { $0 != id }
            if x.unconfirmed!.isEmpty { x.unconfirmed = nil }
            keys[K] = x
            changed = true
        }
        lock.unlock()
        if changed { save() }
    }

    // ---- private groups ------------------------------------------------------------------------

    /// For a send (it reads the log as it is now): never from a view.
    public func groupEncrypts(_ h: String) -> Bool { lock.withLock { convs["g:" + h] != nil } || (writes3 && isPrivateForSend(h)) }
    /// A link preview's picture in this group is encrypted (§23). For the composer, on every
    /// redraw: the last snapshot's word. The message itself is decided when it is sent.
    public func previewEncrypted(_ h: String) -> Bool { lastMode(EventTemplate(kind: 9, content: "", tags: [["h", h]], createdAt: 0)) != .plain }
    public func clearInGroup(kind: Int, pubkey: String, tags: [Tag]) -> Bool { Enc.clearInGroup(kind: kind, pubkey: pubkey, tags: tags, groupsKey: groupsKey ?? "") }
    public func groupFirstAt(_ h: String) -> Int? { lock.withLock { convs["g:" + h] } }
    public func groupCantCheck(_ h: String) -> Bool { lock.withLock { cantCheck.contains(h) } }

    private func envelopes(_ h: String, _ K: String) -> [NostrEvent] {
        engine.snapshot().filter { $0.kind == Enc.key && $0.tag("h") == h && $0.hasTag("d", K) && $0.isValid }
    }
    private func judgeSet(_ h: String, _ rec: inout KeyRec, _ envs: [NostrEvent]) {
        if rec.held.mine && envs.isEmpty { return }
        let match = Enc.deviceSet(Enc.entryKeys(envs)) == rec.claimed
        rec.held.lists = match ? (rec.claimed ?? "") : ""
        lock.withLock { if match { cantCheck.remove(h) } else { cantCheck.insert(h) } }
    }
    /// The group key named by an 8572: held, or opened from the group's envelopes.
    func groupKey(_ h: String, _ K: String) -> KeyRec? {
        if var held = lock.withLock({ keys[K] }) {
            guard held.held.conv == "g:" + h else { return nil }
            // taken from a pack first: the group's own envelope, once here, says what it was made for
            if EncEngine.onlyFromPack(held), lock.withLock({ packOnlyTried.insert(K).inserted }) {
                let envs = envelopes(h, K)
                if !envs.isEmpty, let better = fromEnvelopes(h, K, envs) { save(); return better }
            }
            // Re-check multi-chunk 8571 set if earlier check couldn't add up (e.g. chunk 2 arrived later)
            if held.claimed != nil && held.held.lists.isEmpty && held.unconfirmedGroup == nil {
                let envs = envelopes(h, K)
                if !envs.isEmpty {
                    judgeSet(h, &held, envs)
                    if !held.held.lists.isEmpty { lock.withLock { keys[K] = held }; save() }
                }
            }
            return held
        }
        // every envelope that opens is judged: a decoy with the same d never hides the real key (§17.12)
        let localEnvs = envelopes(h, K)
        if localEnvs.isEmpty {
            let keyId = h + ":" + K
            let shouldAsk = lock.withLock { () -> Bool in
                if let at = groupKeyRead[keyId], Date().timeIntervalSince(at) < 30 { return false }
                guard groupKeyReading < EncEngine.groupKeyReadsAtOnce else { return false }
                groupKeyRead[keyId] = Date()
                groupKeyReading += 1
                return true
            }
            if shouldAsk {
                Task { [weak self] in
                    guard let self else { return }
                    let got = await self.engine.queryPaged(.groups, [["kinds": [Enc.key], "#h": [h], "#d": [K]]], timeout: 5)
                    self.lock.withLock { self.groupKeyReading -= 1 }
                    guard let got else { return }
                    if !got.isEmpty {
                        _ = self.engine.add(got)
                        self.onKeys?()
                    }
                }
            }
            return nil
        }
        guard let rec = fromEnvelopes(h, K, localEnvs) else { return nil }
        save()
        return rec
    }

    /// The key as the group's own ENVELOPES give it to this device, judged and held (not saved yet).
    private func fromEnvelopes(_ h: String, _ K: String, _ localEnvs: [NostrEvent]) -> KeyRec? {
        var got: Enc.GroupKey?
        for env in localEnvs {
            guard let g = try? Enc.openGroupEnvelope(device: device, env, group: h) else { continue }
            let already = readAlready(env.id, g.account), lists = devices(g.account)
            looked?(env.id)
            let v = Enc.acceptGroupKey(g, devices: lists)
            if lock.withLock({ refusedKeys.contains(env.id) }) {
                if v == .ok { lock.withLock { _ = refusedKeys.remove(env.id) }; got = g; break }
                continue
            }
            if v != .ok, settled(read: already, lists) {
                decided(env.id)
                lock.withLock { _ = refusedKeys.insert(env.id) }
                continue
            }
            if v == .wait { ask([g.account], for: env.id); continue }
            // a member's new device made it: their lists are asked for (nothing else asks for the lists
            // of somebody I only share a group with), and the key is judged again when they come
            if v == .no, g.at <= Int(Date().timeIntervalSince1970) + Enc.future, newerListMayTurn(g.account) { ask([g.account], for: env.id); continue }
            decided(env.id)
            if v == .ok { got = g; break }
        }
        guard let g = got else { return nil }
        for env in localEnvs { decided(env.id) } // the key is here: a decoy beside it waits for nobody
        let mine = chain(me)?.lists.contains { $0.devices.contains(g.maker) } ?? false
        var rec = KeyRec(held: Enc.HeldKey(K: K, k: g.k, conv: "g:" + h, mine: mine, service: g.account == groupsKey || g.account == belfry, lists: "", group: true, at: g.at), claimed: g.set)
        judgeSet(h, &rec, localEnvs)
        return lock.withLock { () -> KeyRec? in
            _ = holdKey(rec)
            aside[K] = nil // its own word is enough, whatever a pack said
            return keys[K]
        }
    }

    /// The private groups' 8572s opened: their rumors are the group's events (§6). Clear-list kinds and
    /// privileged labels found inside are dropped (§26).
    public func openGroupMessages() -> [NostrEvent] {
        var add = [NostrEvent]()
        for e in engine.snapshot() where e.kind == Enc.msg && !e.sig.isEmpty {
            if lock.withLock({ opened.contains(e.id) }) { continue }
            guard let h = e.tag("h"), let K = Enc.named(e), encryptedGroup(h), let key = groupKey(h, K) else { continue }
            guard let o = try? Enc.openGroupMessage(k: key.held.k, e) else { lock.withLock { _ = opened.insert(e.id) }; continue }
            let already = readAlready(e.id, o.rumor.pubkey), held = devices(o.rumor.pubkey)
            looked?(e.id)
            var v = Enc.acceptGroupMessage(outer: e, seal: o.seal, rumor: o.rumor, group: h, devices: held)
            // on none of the lists, and those are read whole since it came: refused, as in a conversation
            // (it waited for good; vectors/new-device.json, "a stranger … (group)")
            if v == .wait, settled(read: already, held) { v = .no }
            if v == .no, e.pubkey == o.rumor.pubkey, o.rumor.tag("h") == h, o.rumor.createdAt <= e.createdAt + Enc.skew,
               newerListMayTurn(o.rumor.pubkey), !settled(read: already, held) { v = .wait }
            if v == .wait { ask([o.rumor.pubkey], for: e.id); continue }
            decided(e.id)
            lock.withLock { _ = opened.insert(e.id) }
            guard v == .ok, !privileged(o.rumor) else { continue }
            lock.withLock { noteConv("g:" + h, key.held.at) }
            add.append(o.rumor)
        }
        if !add.isEmpty { save() }
        return add
    }
    private func privileged(_ r: NostrEvent) -> Bool {
        let L = r.kind == 1985 ? Enc.values(r.tags, "L") : []
        let service = r.pubkey == groupsKey || r.pubkey == belfry
        if !L.isEmpty && L.allSatisfy({ $0 == "belfry/action-result" }) && service { return false }
        if clearInGroup(kind: r.kind, pubkey: r.pubkey, tags: r.tags) { return true }
        guard r.kind == 1985, L.contains(where: { $0.hasPrefix("belfry/") }) else { return false }
        if L.allSatisfy({ $0 == "belfry/action" }) { return false }
        if L.allSatisfy({ ["belfry/pin", "belfry/inbox", "belfry/event-status", "belfry/proposal-status"].contains($0) }) { return false }
        return true
    }
    /// §17.2: a clear event in a private group after its first key, outside §16.9's list: never counts.
    public func refuseClear(_ e: NostrEvent) -> Bool {
        guard e.kind != Enc.key, e.kind != Enc.msg, !e.sig.isEmpty, let h = e.tag("h"), encryptedGroup(h),
              !clearInGroup(kind: e.kind, pubkey: e.pubkey, tags: e.tags), let f = groupFirstAt(h) else { return false }
        return e.createdAt >= f
    }

    /// §5 + §16.1 + §18.7 sending in a private group: the members' devices, the newest key whose entry
    /// set is exactly that device set (mine, or another member's), else a new key and its envelopes
    /// (signed by my account through the signer, sent BEFORE the message). nil: not a group write to wrap.
    public func wrapForGroup(_ t: EventTemplate) async throws -> (before: [EventTemplate], event: EventTemplate)? {
        guard let h = t.tags.first(where: { $0.count > 1 && $0[0] == "h" })?[1], groupEncrypts(h),
              !clearInGroup(kind: t.kind, pubkey: me, tags: t.tags), t.kind != Enc.key, t.kind != Enc.msg else { return nil }
        // the one place a group key is made: before anything else
        if EncEngine.noOrdinaryKey(h) { throw BelfryError.relay(SyncEngine.encHold) }
        guard let rk = await groupsRelayKey() else { throw Held.cantCheckGroup }
        // the members from the 39002 just read, signed by the groups relay's own key (its NIP-11
        // pubkey: 39000–39002 are the relay's, not the groups key's), never an older copy (§8). One that
        // comes while the devices are looked up, or two of one second: asked again, nothing is made meanwhile
        for _ in 0..<3 {
            let sent = GroupTies.Came.tick
            guard let got = await engine.queryAuthed(.groups, [["kinds": [39002], "#d": [h]]], timeout: 5) else { throw Held.cantCheckGroup }
            _ = engine.add(got, came: [:], asked: sent)
            let said = await engine.memberList(h, in: got, by: rk, sent: sent)
            if said.askAgain { continue }
            guard let list = said.list, let members = EncEngine.membersFrom([list], group: h, relayKey: rk), members.contains(me) else { throw Held.cantCheckGroup }
            let people = Array(members.union([me])).sorted()
            let devs = try await groupDevices(people)
            if (await engine.memberList(h, in: got, by: rk, sent: sent)).askAgain { continue }
            return try wrap(t, group: h, devs.all, devs.lines)
        }
        throw Held.cantCheckGroup
    }
    /// The devices of a group's PEOPLE, by their lists as they are now, and the lists they stand in.
    private func groupDevices(_ people: [String]) async throws -> (all: [String], lines: [(account: String, id: String)]) {
        let toRead = people.filter { a in devices(a) != .service && (!readOnThisConnection(a) || devices(a) == .unknown) }
        if !toRead.isEmpty, !(await readLists(toRead, timeout: 5)) { throw Held.cantCheckGroup }
        let none = people.filter { devices($0) == .unknown }
        if !none.isEmpty, !(await readLists(none, timeout: 5)) { throw Held.cantCheckGroup }
        guard listedHere() == .yes else { throw Held.notListed }
        var devs = [String](), lines = [(account: String, id: String)]()
        for a in people {
            switch devices(a) {
            case .unknown: continue
            case .service: devs.append(a)
            case .chain(let c):
                if isGuest(a) { continue }
                if c.fork || c.invalidAbove { throw Held.cantCheckGroup }
                devs += Enc.receivers(c.current)
                lines.append((a, c.current.id))
            }
        }
        return (devs, lines)
    }
    private func wrap(_ t: EventTemplate, group h: String, _ devs: [String], _ lines: [(account: String, id: String)]) throws -> (before: [EventTemplate], event: EventTemplate) {
        if devs.count > Enc.maxGroupDevices { throw BelfryError.relay("error: Too many devices in this group to encrypt for everyone.") }
        let set = Enc.deviceSet(devs)
        func picked() -> KeyRec? { lock.withLock { Enc.pickKey(keys.values.map(\.held), conv: "g:" + h, lists: set).flatMap { keys[$0.K] } } }
        var key = picked()
        if var k = key, k.claimed != nil, k.unconfirmedGroup == nil {
            judgeSet(h, &k, envelopes(h, k.held.K))
            lock.withLock { keys[k.held.K] = k }
            if !k.held.mine && k.held.lists != set { key = nil }
        }
        let now = Int(Date().timeIntervalSince1970)
        // a receipt (receipts.md §3) never starts a key: it waits, and is dropped after its tries
        let receipt = t.kind == Receipts.privateKind
        if key == nil, receipt { throw Held.cantCheckGroup }
        if key == nil {
            let nk = Enc.newKey()
            let envs = try Enc.groupEnvelopes(maker: device, k: nk.k, group: h, devices: devs, lists: Enc.listsHash(lines))
            let rec = KeyRec(held: Enc.HeldKey(K: nk.K, k: nk.k, conv: "g:" + h, mine: true, lists: set, group: true, at: now), claimed: set, unconfirmedGroup: envs.map(Tmpl.init))
            key = try keepNew(rec, unless: picked)
        }
        let before = (key!.unconfirmedGroup ?? []).map { var x = $0.template; x.createdAt = now; return x }
        let rumor = Enc.withId(NostrEvent(pubkey: me, createdAt: t.createdAt, kind: t.kind, tags: t.tags, content: t.content))
        let mentions = EncEngine.npubsIn(t.content)
        return (before, try Enc.groupMessage(device: device, rumor: rumor, K: key!.held.K, group: h, mentions: mentions, receipt: receipt))
    }
    static let npubRx = Rx("nostr:(npub1[02-9ac-hj-np-z]{58})")
    /// §17.14: the accounts a text mentions (nostr:npub…), for the outer p of a group 8572.
    static func npubsIn(_ text: String) -> [String] {
        var out = [String]()
        for m in npubRx.matches(text) { if let n = m[1], let h = Bech32.pubkey(npub: n), !out.contains(h) { out.append(h) } }
        return out
    }

    /// The members of group H from a read of 39002s: the newest valid one signed by RELAYKEY.
    public static func membersFrom(_ got: [NostrEvent], group h: String, relayKey: String) -> Set<String>? {
        guard let newest = got.filter({ $0.kind == 39002 && $0.tag("d") == h && $0.pubkey == relayKey && $0.isValid })
            .max(by: { $0.createdAt < $1.createdAt }) else { return nil }
        return Set(Enc.values(newest.tags, "p").filter(Enc.isKey))
    }

    /// The groups relay's own key (SyncEngine): it signs 39000–39002.
    public func setGroupsRelayKey(_ k: String) { engine.setGroupsRelayKey(k) }
    func groupsRelayKey() async -> String? { await engine.groupsRelayKey() }
    /// The key in a NIP-11 document that signs the groups' metadata: `self`, never `pubkey`.
    public static func relaySelf(_ nip11: [String: Any]) -> String? {
        guard let k = nip11["self"] as? String, Enc.isKey(k) else { return nil }
        return k
    }
    /// The group key's envelopes went out: no longer sent again.
    public func groupBeforeOut(_ K: String) { lock.withLock { keys[K]?.unconfirmedGroup = nil }; save() }

    // ---- §7 a new device -----------------------------------------------------------------------

    private struct AskedRec: Codable { var at: Int; var devices: [String]; var id: String }
    private var asked: AskedRec?
    private var firstN = 0
    private var answeredHere = [String: String]()
    /// When this device answered: its answer counts at once, also while it waits in the outbox
    /// (the log doesn't hold it yet, and an ask looked newer than no answer: the card came back).
    private var answeredAt = [String: Int]()
    /// My sign-ins on the community's website (ENC-112): never a key pack to one.
    private var websites = Set<String>()
    public func setWebsites(_ keys: Set<String>) { lock.withLock { websites = keys } }

    /// How many messages for me this device can't open (format-3 copies whose key it has no copy of),
    /// including unreadable private-group messages.
    public func unresolvedCount() -> Int {
        // a silent copy (a receipt, receipts.md §3) that can't be opened yet is never counted
        let snap = engine.snapshot()
        let dmCount = snap.filter { $0.kind == Enc.msg && $0.tag("h") == nil && $0.hasTag("p", me) && !Enc.silent($0) }
            .filter { e in Enc.named(e).map { d in lock.withLock { byAlias[d] == nil } } ?? false }.count
        let groupCount = snap.filter { $0.kind == Enc.msg && !Enc.silent($0) }
            .filter { e in
                guard let h = e.tag("h"), encryptedGroup(h), let K = Enc.named(e) else { return false }
                // one under a key set aside waits for the relay's word: asking my other devices again would not open it
                return lock.withLock { keys[K] == nil && aside[K] == nil }
            }.count
        return dmCount + groupCount
    }
    public var askedAt: Int? { lock.withLock { asked?.at } }
    /// Whether asking again is currently permitted (§7.3: never asked, >=24 h ago, or a new device joined).
    public var canAskForEarlier: Bool {
        let now = Int(Date().timeIntervalSince1970)
        let mine = chain(me)?.current.devices ?? []
        return lock.withLock {
            guard let a = asked else { return true }
            return now - a.at >= 86400 || !mine.allSatisfy({ a.devices.contains($0) })
        }
    }
    /// §7.3: ask my other devices for earlier messages. Again only after 24 h, or when another of my devices appeared.
    @discardableResult
    public func askForEarlier() throws -> Bool {
        let now = Int(Date().timeIntervalSince1970)
        let mine = chain(me)?.current.devices ?? []
        let allowed = lock.withLock { () -> Bool in
            if let a = asked, now - a.at < 86400, mine.allSatisfy({ a.devices.contains($0) }) { return false }
            return true
        }
        guard allowed else { return false }
        let ev = try Enc.askEvent(device: device, account: me, at: now)
        engine.enqueueSigned(ev, target: .main, dm: nil)
        let rec = AskedRec(at: now, devices: mine, id: ev.id)
        lock.withLock { asked = rec }
        engine.db.set("enc-asked", rec)
        return true
    }

    /// §7.5: packs to this device from an older device of mine: keys kept to read with, never adopted for sending.
    private func takePacks() -> Bool {
        let m = me
        // whose own-list read is already over, asked before the list is looked at (as in `settled`)
        let read = Set(engine.snapshot().filter { $0.kind == Enc.pack && $0.hasTag("d", devicePub) }.map(\.id).filter { readAlready($0, m) })
        // a pack that arrives before this device is on my list waits (never marked seen before)
        guard let c = chain(m), !c.gaps, c.current.devices.contains(devicePub) else {
            if engine.snapshot().contains(where: { $0.kind == Enc.pack && $0.hasTag("d", devicePub) }) { want([m]) }
            return false
        }
        var changed = false
        var v1 = [(lb: String, secret: String)]()
        for e in engine.snapshot() where e.kind == Enc.pack && e.hasTag("d", devicePub) {
            if lock.withLock({ packSeen.contains(e.id) }) { continue }
            guard let o = Enc.openPack(device: device, account: m, e, chain: c) else {
                // Marked seen only once my own lists were read since it came (§28), never by its date.
                if read.contains(e.id) { decided(e.id); lock.withLock { _ = packSeen.insert(e.id) } }
                else { ask([m], for: e.id) }
                continue
            }
            decided(e.id)
            lock.withLock { _ = packSeen.insert(e.id) }
            for k in o.keys {
                switch k {
                case .people(let r):
                    let people = Enc.values(r.tags, "p")
                    let held = Enc.HeldKey(K: r.tag("K") ?? "", k: r.content, conv: Enc.peopleId(people), mine: false,
                                           lists: Enc.peopleLists(r.tags.filter { $0.count > 2 && $0[0] == "list" }.map { (account: $0[1], id: $0[2]) }), at: r.createdAt)
                    if lock.withLock({ holdKey(KeyRec(held: held, people: people, rumor: Enc.rumorJSON(r))) }) { changed = true }
                case .group(let k, let K, let g):
                    lock.withLock { setAside(Aside(K: K, k: k, group: g, at: e.createdAt, packs: [e.id])) }
                case .v1(let s, let lb): v1.append((lb, s))
                }
            }
            changed = true
        }
        if !v1.isEmpty { onV1Secrets?(v1) }
        return changed
    }

    // ---- group keys from a pack, until the group's members are known -----------------------------

    /// A group key whose only word is a pack: no envelope of the group said what it was made for.
    static func onlyFromPack(_ r: KeyRec) -> Bool { r.held.group && !r.held.mine && !r.held.service && r.claimed == nil && r.unconfirmedGroup == nil }

    /// Under the lock. A key held already (from the group's own envelope) needs no second word.
    private func setAside(_ a: Aside) {
        guard keys[a.K] == nil, !a.packs.contains(where: { dropped.contains($0 + ":" + a.K) }) else { return }
        if aside[a.K] == nil { aside[a.K] = a } else { aside[a.K]?.packs.formUnion(a.packs) }
    }

    /// A key set aside that also came in the group's own envelope is held by that, now: such a key
    /// always stays, also in a group this account has left (belfry-encryption, 2026-12-26).
    @discardableResult private func keepEnveloped() -> Bool {
        var any = false
        for a in lock.withLock({ Array(aside.values) }) {
            let envs = envelopes(a.group, a.K)
            if !envs.isEmpty, fromEnvelopes(a.group, a.K, envs) != nil { any = true }
        }
        return any
    }
    /// Whether an envelope of the group holds this key for this device and is not refused (it waits for
    /// its maker's lists).
    private func hasEnvelope(_ a: Aside) -> Bool {
        envelopes(a.group, a.K).contains { e in !lock.withLock { refusedKeys.contains(e.id) } && ((try? Enc.openGroupEnvelope(device: device, e, group: a.group)) ?? nil) != nil }
    }

    /// Something set aside that was not asked about on this connection yet.
    private func asideWaits() -> Bool {
        guard !lock.withLock({ aside.isEmpty }), let conn = groupsConnection() else { return false }
        return lock.withLock { aside.values.contains { asideAsked[$0.group] != conn } }
    }

    /// Tests: who is in which group, instead of the relay (nil: it did not answer).
    var readMembers: (([String]) async -> [String: Set<String>]?)?
    private func groupsConnection() -> Int? { readMembers != nil ? 0 : engine.connection(.groups) }

    /// The members of GROUPS as the groups relay lists them NOW (39002, its own signature, asked after
    /// AUTH and answered to the end); nil: not known. A private group's 39002 is served to its members
    /// only, its 39000 to everybody: a 39000 without a 39002 says this account is not one of them
    /// (no members here). A group it says nothing at all of is not in the answer.
    private func membersNow(_ groups: [String]) async -> [String: Set<String>]? {
        if groups.isEmpty { return [:] }
        if let readMembers { return await readMembers(groups) }
        guard let rk = await groupsRelayKey() else { return nil }
        var out = [String: Set<String>]()
        for i in stride(from: 0, to: groups.count, by: 100) {
            var some = Array(groups[i..<min(i + 100, groups.count)])
            // two lists of one second, or one that came meanwhile: those groups are asked about again
            for _ in 0..<3 where !some.isEmpty {
                let sent = GroupTies.Came.tick
                guard let got = await engine.queryPaged(.groups, [["kinds": [39000, 39002], "#d": some]], timeout: 5, total: 15) else { return nil }
                _ = engine.add(got, came: [:], asked: sent)
                let others = got.filter { $0.kind != 39002 }
                var again = [String]()
                for g in some {
                    let said = await engine.memberList(g, in: got, by: rk, sent: sent)
                    if said.askAgain { again.append(g) } else if let m = EncEngine.saidOf(others + [said.list].compactMap { $0 }, group: g, relayKey: rk) { out[g] = m }
                }
                some = again
            }
            if !some.isEmpty { return nil }
        }
        return out
    }
    /// What a complete answer (39000 and 39002) says of group H's members to this account: the list;
    /// none, when only its 39000 came; nil, when nothing did.
    static func saidOf(_ got: [NostrEvent], group h: String, relayKey: String) -> Set<String>? {
        if let m = membersFrom(got, group: h, relayKey: relayKey) { return m }
        return got.contains { $0.kind == 39000 && $0.tag("d") == h && $0.pubkey == relayKey && $0.isValid } ? [] : nil
    }

    /// The keys set aside: held once the relay's list, read after AUTH, says this account is in the
    /// group; dropped when it is not in it. Nothing said, no answer: they stay aside, unused, and
    /// are asked about again (a minute later, on the next connection, or when I come into the group).
    func judgeAside() async {
        // one kept by an earlier version: which of the packs still here brought it
        if lock.withLock({ aside.values.contains { $0.packs.isEmpty } }), takePacks() { save() }
        if keepEnveloped() { save(); onKeys?() }
        guard let conn = groupsConnection() else { return }
        let groups = lock.withLock { () -> [String] in
            let l = Set(aside.values.map(\.group)).filter { asideAsked[$0] != conn }
            for g in l { asideAsked[g] = conn }
            return l.sorted()
        }
        guard !groups.isEmpty else { return }
        guard let members = await membersNow(groups) else {
            // still counted as asked until then: what arrives meanwhile does not ask without a pause
            guard !lock.withLock({ () -> Bool in let was = asideLater; asideLater = true; return was }) else { return }
            DispatchQueue.global().asyncAfter(deadline: .now() + SyncEngine.catchUpAgain) { [weak self] in
                guard let self else { return }
                self.lock.withLock { self.asideLater = false; self.asideAsked = [:] }
                Task { [weak self] in await self?.judgeAside() }
            }
            return
        }
        settleAside(members)
    }
    private func settleAside(_ members: [String: Set<String>]) {
        let m = me
        // an envelope that waits for its maker's lists: never dropped before it is judged
        let enveloped = Set(lock.withLock { Array(aside.values) }.filter { members[$0.group].map { !$0.contains(m) } ?? false }.filter(hasEnvelope).map(\.K))
        let (held, changed) = lock.withLock { () -> (Bool, Bool) in
            var held = false, changed = false
            for a in Array(aside.values) {
                guard let list = members[a.group], !enveloped.contains(a.K) else { continue }
                aside[a.K] = nil
                changed = true
                guard list.contains(m) else { dropped.formUnion(a.packs.map { $0 + ":" + a.K }); continue }
                if holdKey(KeyRec(held: Enc.HeldKey(K: a.K, k: a.k, conv: "g:" + a.group, mine: false, lists: "", group: true, at: a.at))) { held = true }
            }
            return (held, changed)
        }
        if changed { save() }
        if held { onKeys?() }
    }
    /// Tests: the keys held and those set aside (their K); another look, as on a new connection.
    var heldKeys: Set<String> { lock.withLock { Set(keys.keys) } }
    var asideKeys: Set<String> { lock.withLock { Set(aside.keys) } }
    var asideCount: Int { asideKeys.count }
    func lookAgain() async { lock.withLock { asideAsked = [:] }; await judgeAside() }

    /// The groups whose keys a new device of mine is given: those I am in now; nil: some answer is
    /// missing, and nothing is sent.
    func groupsToGive() async -> Set<String>? {
        // a key set aside is never given, so its group is not asked about and can't hold up the rest
        let of = lock.withLock { Set(keys.values.filter(\.held.group).map { String($0.held.conv.dropFirst(2)) }) }
        guard let members = await membersNow(of.sorted()) else { return nil }
        settleAside(members)
        let account = me
        return Set(members.filter { $0.value.contains(account) }.keys)
    }

    /// What a new device is given: my conversations' keys, and those of the GROUPS I am in now.
    func packKeys(groups: Set<String>) -> [Enc.PackKey] {
        var list = [Enc.PackKey]()
        for k in lock.withLock({ Array(keys.values) }) {
            if k.held.group {
                let g = String(k.held.conv.dropFirst(2))
                if groups.contains(g) { list.append(.group(k: k.held.k, K: k.held.K, group: g)) }
            } else if let rj = k.rumor, let r = try? Enc.rumor(rj), Enc.values(r.tags, "p").contains(me) { list.append(.people(r)) }
        }
        return list
    }

    /// A device of mine that needs the card (§7.4, §17.6, §17.7, §17.9).
    public struct AddedDevice: Equatable, Sendable { public let device: String; public let at: Int; public let reader: Bool; public let ask: String?; public let gone: Bool }
    public func addedDevices() -> [AddedDevice] {
        guard let c = chain(me), firstN > 0, c.current.devices.contains(devicePub) else { return [] }
        let snap = engine.snapshot()
        var asksById = [String: (device: String, at: Int)]()
        var latestAsk = [String: (id: String, at: Int)]()
        for e in snap where e.kind == Enc.ask {
            if let a = Enc.readAsk(e, account: me, chain: c) {
                asksById[a.id] = (a.device, e.createdAt)
                if let prev = latestAsk[a.device], prev.at > e.createdAt { continue }
                latestAsk[a.device] = (a.id, e.createdAt)
            }
        }
        var latestAnswerAt = lock.withLock { answeredAt }
        for e in snap where e.kind == Enc.answer {
            let askId = e.tag("e")
            let about = askId.flatMap { asksById[$0]?.device }
            if let a = Enc.readAnswer(e, account: me, chain: c, about: about), let d = a.device ?? about {
                if (latestAnswerAt[d] ?? -1) < e.createdAt { latestAnswerAt[d] = e.createdAt }
                lock.withLock { if answeredHere[d] == nil { answeredHere[d] = a.answer } }
            }
        }
        var seenDevs = Set<String>()
        var out = [AddedDevice]()
        let answered = lock.withLock { answeredHere }
        // First include devices added after firstN (passive card + active ask)
        for ch in Enc.changes(c) where ch.n > firstN {
            let at = c.list(ch.list)?.createdAt ?? 0
            for d in ch.added where d != devicePub && !seenDevs.contains(d) && c.current.devices.contains(d) && Enc.listedBefore(c, older: devicePub, device: d) {
                let ask = latestAsk[d]
                // Re-show the card if a newer 8574 ask arrived after the last 8575 answer
                let reasked = ask.map { $0.at > (latestAnswerAt[d] ?? 0) && answered[d] != "removed" } ?? false
                guard answered[d] == nil || reasked else { continue }
                seenDevs.insert(d)
                out.append(AddedDevice(device: d, at: at, reader: false, ask: ask?.id, gone: false))
            }
            for d in ch.readersAdded where !seenDevs.contains(d) && c.current.readers.contains(d) && answered[d] == nil {
                seenDevs.insert(d)
                out.append(AddedDevice(device: d, at: at, reader: true, ask: nil, gone: false))
            }
        }
        // Also surface explicit 8574 asks from newer devices added before firstN
        for (d, ask) in latestAsk where d != devicePub && !seenDevs.contains(d) && c.current.devices.contains(d) && Enc.listedBefore(c, older: devicePub, device: d) {
            let reasked = ask.at > (latestAnswerAt[d] ?? 0) && answered[d] != "removed"
            guard answered[d] == nil || reasked else { continue }
            seenDevs.insert(d)
            out.append(AddedDevice(device: d, at: ask.at, reader: false, ask: ask.id, gone: false))
        }
        return out
    }

    /// §17.9, ENC-112: on my current list, not a reader, not a sign-in on the website.
    func mayShare(with to: AddedDevice) -> Bool {
        guard let c = chain(me), c.current.devices.contains(to.device), !to.reader, !c.current.readers.contains(to.device) else { return false }
        return !lock.withLock { websites.contains(to.device) }
    }

    /// §7.5 Share: every key this device can open and its version-1 secrets, in packs; then the answer.
    /// Of the groups, only those this account is in now, by the relay's lists read here.
    public func share(with to: AddedDevice) async throws {
        // §17.9: only to a device still on my current list, and never to a reader
        guard await readLists([me], timeout: 5), mayShare(with: to) else {
            throw Held.noList(me)
        }
        guard let got = await engine.queryPaged(.main, [["kinds": [Enc.key], "#p": [me]]], timeout: 8, maxPages: 100, total: 30) else {
            throw Held.noList(nil)
        }
        _ = engine.add(got); takeEnvelopes()
        let pgroups = privateGroupsForSend()
        if !pgroups.isEmpty {
            // an unanswered read of the private groups' keys holds the pack: never a partial one
            guard let ggot = await engine.queryPaged(.groups, [["kinds": [Enc.key], "#h": pgroups]], timeout: 8, maxPages: 50, total: 15) else {
                throw Held.noList(nil)
            }
            _ = engine.add(ggot)
            for e in ggot where e.kind == Enc.key {
                if let h = e.tag("h"), let K = Enc.named(e) { _ = groupKey(h, K) }
            }
        }
        // an unanswered read of the members holds the pack too
        guard let groups = await groupsToGive() else { throw Held.noList(nil) }
        var list = packKeys(groups: groups)
        for v in v1Provider() { list.append(.v1(secret: v.secret, lb: v.lb)) }
        for p in try Enc.packs(sharer: device, account: me, to: to.device, keys: list) { engine.enqueueSigned(p, target: .main, dm: nil) }
        try answer(to, "shared")
    }
    /// A reader's card seen (OK): gone on this device; no answer is sent.
    public func dismiss(_ device: String) {
        let map = lock.withLock { () -> [String: String] in answeredHere[device] = "seen"; return answeredHere }
        engine.db.set("enc-answered", map)
    }

    /// §7.7 the answer, for every device of mine at once.
    public func answer(_ to: AddedDevice, _ what: String) throws {
        let ev = try Enc.answerEvent(device: device, account: me, to: to.ask.map { .ask($0) } ?? .device(to.device), what: what)
        engine.enqueueSigned(ev, target: .main, dm: nil)
        let (map, at) = lock.withLock { () -> ([String: String], [String: Int]) in
            answeredHere[to.device] = what
            answeredAt[to.device] = ev.createdAt
            return (answeredHere, answeredAt)
        }
        engine.db.set("enc-answered", map)
        engine.db.set("enc-answered-at", at)
        onKeys?()
    }

    /// §17.7: warnings that don't go away: my lists forked, or an envelope holds an entry for a key never on my lists.
    public func listWarnings() -> (fork: Bool, strange: Int) {
        let c = chain(me)
        return ((c?.fork ?? false) || (c?.invalidAbove ?? false), lock.withLock { strangeEntries.count })
    }
    private func checkEntries(_ env: NostrEvent) {
        guard let c = chain(me), !c.gaps, let map = Enc.entries(env.content) else { return }
        let ever = Set(c.lists.flatMap { $0.devices + $0.readers })
        lock.withLock { for k in map.keys where Enc.isKey(k) && !ever.contains(k) { strangeEntries.insert(k) } }
    }

    /// §12: once on my list, this device says it reads format 3 (a 30078 signed by the device).
    private func sayReads() {
        guard engine.db.get("enc-said-reads", as: String.self) != devicePub,
              let ev = try? Enc.signWith(device, kind: 30078, createdAt: Int(Date().timeIntervalSince1970), tags: [["d", "belfry:device:reads"], ["v", "3"]], content: "") else { return }
        engine.enqueueSigned(ev, target: .main, dm: nil)
        engine.db.set("enc-said-reads", devicePub)
    }

    /// ACCOUNT's current list for the screens: devices and readers, when each first appeared.
    public func devicesOf(_ account: String) -> (devices: [String], readers: [String], since: [String: Int])? {
        switch devices(account) {
        case .unknown: return nil
        case .service: return ([account], [], [:])
        case .chain(let c):
            var since = [String: Int]()
            for l in c.lists { for d in l.devices + l.readers where since[d] == nil { since[d] = l.createdAt } }
            return (c.current.devices, c.current.readers, since)
        }
    }

    /// Do the lists held here already say that this device was taken off?
    public func droppedByLists() -> Bool {
        guard let b = belfry else { return false }
        return Enc.removalProof(heldLists, belfry: b, account: me, device: devicePub) != nil
    }
    private var heldLists: [NostrEvent] { engine.snapshot().filter { $0.kind == Enc.list } }

    /// §16.6: was this device removed? Cleared only on the belfry's word that the person did it AND
    /// lists that prove it: held here, in the answer, or still readable.
    public func checkRemoved(_ http: URLSession = .shared) async -> RemovedDevice.Verdict {
        await RemovedDevice.check(engine, device: device, http, read: { await self.readLists([self.me], timeout: 5) })
    }
}
