import Foundation

/// Group keys (ENC-63) and thread keys (ENC-64): the server's docs/event-applications.md §5–§6, the
/// web's src/core/enc/groupkeys.ts, vectors/groupkeys.json. The READING half only: every check a
/// reader makes, opening a key addressed to this device or to a group key it holds, opening a
/// thread's messages. iPhone does not make, wrap or rotate these keys yet.
///
/// Never log or throw a secret or a rumor's text: a failure says which check failed, nothing else.
public extension Enc {
    static let label = 1985
    static let labelNS = "belfry/device", labelMember = "member-device"
    /// §5: an announcement, or a label, this old is not used.
    static let stale = 37 * 86400
    static let roleGroup = "group", roleThread = "thread"
    static let gEntry = "g:"

    /// Why a check failed: fixed codes (vectors/groupkeys.json). What fails is treated as not there.
    enum Why: String, Error, Sendable {
        case shape, future, declare, proof
        case proofDevice = "proof_device", proofAccount = "proof_account", proofGroup = "proof_group", proofOld = "proof_old", proofBehind = "proof_behind"
        case notMember = "not_member", entry
    }

    /// Exactly one tag of that name, and its value (the web's `one`).
    internal static func only(_ tags: [Tag], _ name: String) -> String? {
        let v = tags.filter { $0.first == name }
        return v.count == 1 && v[0].count > 1 ? v[0][1] : nil
    }

    // ---- the proof: a belfry-signed label naming one device of one member ----------------------

    struct Proof: Equatable, Sendable { public let id: String, account: String, device: String, group: String; public let listN: Int, at: Int }

    /// A label as the belfry signed it, or why not.
    static func readProof(_ l: NostrEvent?, belfry: String) -> Result<Proof, Why> {
        guard let l, valid(l), l.kind == label, l.pubkey == belfry else { return .failure(.proof) }
        guard only(l.tags, "L") == labelNS, l.tags.contains(where: { $0.count > 2 && $0[0] == "l" && $0[1] == labelMember && $0[2] == labelNS }) else { return .failure(.proof) }
        let lists = l.tags.filter { $0.first == "list" }
        guard let account = only(l.tags, "p"), isKey(account), let device = only(l.tags, "device"), isKey(device),
              let group = only(l.tags, "h"), !group.isEmpty,
              lists.count == 1, lists[0].count > 2, lists[0][1] == account, nRx.test(lists[0][2]), let n = Int(lists[0][2]) else { return .failure(.proof) }
        return .success(Proof(id: l.id, account: account, device: device, group: group, listN: n, at: l.createdAt))
    }

    /// The label an announcement, envelope or message carries in its one ["proof", <JSON>] tag.
    internal static func proofOf(_ tags: [Tag]) -> NostrEvent? {
        let p = tags.filter { $0.first == "proof" }
        guard p.count == 1, p[0].count > 1 else { return nil }
        return validEvent(p[0][1])
    }

    /// The members of GROUP from its 39002 (or 39001) as the groups relay signed it.
    static func membersOf(_ e: NostrEvent, relay: String, group: String) -> Set<String>? {
        guard valid(e), e.kind == 39002 || e.kind == 39001, e.pubkey == relay, only(e.tags, "d") == group else { return nil }
        return Set(e.tags.filter { $0.count > 1 && $0[0] == "p" && isKey($0[1]) }.map { $0[1] })
    }

    struct Trust: Sendable {
        /// The belfry key (belfry.json), which signs the device lists and the labels.
        public let belfry: String
        /// The group's members (and admins).
        public let members: Set<String>
        /// The newest n this reader knows of an account's device list dated at or before AT (the
        /// date of what the label proves). A list made later never makes an earlier message unreadable.
        public let knownListN: (@Sendable (String, Int) -> Int?)?
        public init(belfry: String, members: Set<String>, knownListN: (@Sendable (String, Int) -> Int?)? = nil) {
            self.belfry = belfry; self.members = members; self.knownListN = knownListN
        }
    }

    /// For one signing DEVICE writing as ACCOUNT in GROUP at AT (the date of the event it proves).
    static func checkProof(_ l: NostrEvent?, device: String, account: String, group: String, at: Int, _ t: Trust) -> Result<Proof, Why> {
        guard case .success(let p) = readProof(l, belfry: t.belfry) else { return .failure(.proof) }
        if p.device != device { return .failure(.proofDevice) }
        if p.account != account { return .failure(.proofAccount) }
        if p.group != group { return .failure(.proofGroup) }
        if p.at > at + future || at - p.at > stale { return .failure(.proofOld) }
        if let known = t.knownListN?(account, at), p.listN < known { return .failure(.proofBehind) }
        if !t.members.contains(account) { return .failure(.notMember) }
        return .success(p)
    }

    // ---- §5 the group key ------------------------------------------------------------------------

    struct Announcement: Equatable, Sendable {
        public let id: String, group: String, gp: String
        public let n: Int
        public let prev: String?
        public let maker: String, account: String
        /// The declare's date.
        public let at: Int
        public let devices: [String]
    }

    /// A signed event held as a JSON object inside another one's content.
    internal static func inner(_ v: Any?) -> NostrEvent? {
        guard let o = v as? [String: Any], let d = try? JSONSerialization.data(withJSONObject: o),
              let e = try? JSONDecoder().decode(NostrEvent.self, from: d), valid(e) else { return nil }
        return e
    }

    /// §5's checks, for anyone (a member or an outsider). Valid → the announcement; else why.
    static func checkAnnouncement(_ e: NostrEvent, group: String, _ t: Trust, now: Int = now0()) -> Result<Announcement, Why> {
        guard valid(e), e.kind == key, only(e.tags, "role") == roleGroup else { return .failure(.shape) }
        let prev = only(e.tags, "prev")
        guard only(e.tags, "h") == group, let gp = only(e.tags, "d"), isKey(gp), let nS = only(e.tags, "n"), nRx.test(nS), let n = Int(nS),
              let maker = only(e.tags, "maker"), isKey(maker), prev == nil || isKey(prev) else { return .failure(.shape) }
        if (n == 1) != (prev == nil) { return .failure(.shape) }
        if e.createdAt > now + future { return .failure(.future) }
        guard let c = entries(e.content), c["maker"] as? String == maker else { return .failure(.shape) }
        // 1. the declaration, by the maker device, names the same h, d, n, prev
        guard let d = inner(c["declare"]), d.kind == key, d.pubkey == maker, only(d.tags, "h") == group, only(d.tags, "d") == gp,
              only(d.tags, "n") == nS, only(d.tags, "prev") == prev, d.createdAt <= now + future else { return .failure(.declare) }
        // 2–4. the maker device is vouched for by the belfry for the announcing account, a member
        if case .failure(let w) = checkProof(proofOf(e.tags), device: maker, account: e.pubkey, group: group, at: d.createdAt, t) { return .failure(w) }
        return .success(Announcement(id: e.id, group: group, gp: gp, n: n, prev: prev, maker: maker, account: e.pubkey, at: d.createdAt,
                                     devices: c.keys.filter { isKey($0) }.sorted()))
    }

    /// A group key this device holds.
    struct GKey: Equatable, Sendable, Codable {
        public let gs: String, gp: String, group: String
        public let n: Int
        public init(gs: String, gp: String, group: String, n: Int) { self.gs = gs; self.gp = gp; self.group = group; self.n = n }
    }

    /// My entry (DEVICE's secret), checked: it opens to a secret whose public half is the announced
    /// one, for this group and n. Nil: no entry for this device. Throws `Why.entry` when it lies.
    ///
    /// NOT checked here, and it MUST be before this phone wraps, rotates or writes anything with a
    /// group key (the lead, 2026-12-23; step 3, and step 2 if a decision ever writes in the
    /// thread): §5 check 3's other half, "the entries match exactly the devices of the members'
    /// lists" (the web's `entriesMatch`). While the phone only reads, an extra entry cannot change
    /// what it reads. `GroupKeysTests.testEntriesMatchTheMembersDevices` is skipped until then.
    static func openAnnouncement(device: Data, _ e: NostrEvent, _ a: Announcement) throws -> GKey? {
        guard let c = entries(e.content) else { throw Why.entry }
        guard let entry = c[pub(device)] as? String else { return nil }
        guard let plain = try? decrypt(entry, device, a.maker), let x = entries(plain) else { throw Why.entry }
        guard let k = x["k"] as? String, isKey(k), x["K"] as? String == a.gp, x["h"] as? String == a.group,
              let n = x["n"] as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(), n.doubleValue == Double(a.n), pub(hex: k) == a.gp else { throw Why.entry }
        return GKey(gs: k, gp: a.gp, group: a.group, n: a.n)
    }

    /// §5 the current group key among VALID announcements: the highest n whose prev chains to one
    /// the reader HOLDS (or to n = 1); the same n: the lowest id. Nothing chains: the highest n,
    /// then the lowest id.
    static func currentGroupKey(_ valid: [Announcement], held: Set<String> = []) -> Announcement? {
        guard !valid.isEmpty else { return nil }
        var ok = [String: Announcement]()
        for a in valid where a.n == 1 || held.contains(a.id) { ok[a.id] = a }
        var grew = true
        while grew {
            grew = false
            for a in valid {
                guard ok[a.id] == nil, let prev = a.prev else { continue }
                // a key the reader holds chains its successor even when the relay no longer serves it
                if let p = ok[prev] { if p.n == a.n - 1 { ok[a.id] = a; grew = true } }
                else if held.contains(prev) { ok[a.id] = a; grew = true }
            }
        }
        let pool = ok.isEmpty ? valid : Array(ok.values)
        let top = pool.map(\.n).max() ?? 0
        return pool.filter { $0.n == top }.min { $0.id < $1.id }
    }

    // ---- §6 the thread key -------------------------------------------------------------------------

    struct ThreadFor: Equatable, Sendable { public let group: String, gp: String; public let n: Int }
    struct ThreadEnvelope: Equatable, Sendable {
        public let id: String, thread: String, tp: String, maker: String, account: String
        public let at: Int
        /// The group key its g: entry is wrapped for, when it has one.
        public let to: ThreadFor?
        public let prevThread: String?
        public let devices: [String]
    }

    /// §6's checks (every reader): role thread, h = THREAD, the maker device vouched for the
    /// envelope's account in the thread group, that account a member of it; at most one g: entry,
    /// there exactly when `for` is.
    static func checkThreadEnvelope(_ e: NostrEvent, thread: String, _ t: Trust, now: Int = now0()) -> Result<ThreadEnvelope, Why> {
        guard valid(e), e.kind == key, only(e.tags, "role") == roleThread else { return .failure(.shape) }
        let prevThread = only(e.tags, "prev-thread")
        guard only(e.tags, "h") == thread, let tp = only(e.tags, "d"), isKey(tp), let maker = only(e.tags, "maker"), isKey(maker),
              prevThread == nil || isKey(prevThread) else { return .failure(.shape) }
        let fr = e.tags.filter { $0.first == "for" }
        var to: ThreadFor?
        if fr.count > 1 { return .failure(.shape) }
        if let f = fr.first {
            guard f.count > 3, !f[1].isEmpty, isKey(f[2]), nRx.test(f[3]), let n = Int(f[3]) else { return .failure(.shape) }
            to = ThreadFor(group: f[1], gp: f[2], n: n)
        }
        if e.createdAt > now + future { return .failure(.future) }
        guard let c = entries(e.content), c["maker"] as? String == maker else { return .failure(.shape) }
        let gKeys = c.keys.filter { $0.hasPrefix(gEntry) }
        if gKeys.count > 1 { return .failure(.shape) }
        if let g = gKeys.first { guard let to, g == gEntry + to.gp else { return .failure(.shape) } }
        else if to != nil { return .failure(.shape) }
        if case .failure(let w) = checkProof(proofOf(e.tags), device: maker, account: e.pubkey, group: thread, at: e.createdAt, t) { return .failure(w) }
        return .success(ThreadEnvelope(id: e.id, thread: thread, tp: tp, maker: maker, account: e.pubkey, at: e.createdAt, to: to, prevThread: prevThread,
                                       devices: c.keys.filter { isKey($0) }.sorted()))
    }

    /// A thread key this device holds.
    struct TKey: Equatable, Sendable, Codable {
        public let ts: String, tp: String, thread: String
        public init(ts: String, tp: String, thread: String) { self.ts = ts; self.tp = tp; self.thread = thread }
    }
    enum OpenBy { case device(Data), group(GKey) }

    /// Open the envelope with a device's own secret (its entry) or a group key's (the g: entry).
    /// Nil: nothing for me there. Throws `Why.entry` when the entry lies.
    static func openThreadEnvelope(_ e: NostrEvent, _ env: ThreadEnvelope, by: OpenBy) throws -> TKey? {
        guard let c = entries(e.content) else { throw Why.entry }
        let secret: Data, entry: Any?
        switch by {
        case .device(let d): secret = d; entry = c[pub(d)]
        case .group(let g):
            guard let to = env.to, to.gp == g.gp, to.group == g.group, let s = Data(hex: g.gs) else { return nil }
            secret = s; entry = c[gEntry + g.gp]
        }
        guard let payload = entry as? String else { return nil }
        guard let plain = try? decrypt(payload, secret, env.maker), let x = entries(plain) else { throw Why.entry }
        guard let k = x["k"] as? String, isKey(k), x["K"] as? String == env.tp, x["h"] as? String == env.thread, pub(hex: k) == env.tp else { throw Why.entry }
        return TKey(ts: k, tp: env.tp, thread: env.thread)
    }

    /// The current thread key among valid envelopes: from the first key (one without prev-thread)
    /// along each change to the newest; several at one step: the lowest id. The older ones are
    /// kept for the thread's history.
    static func currentThreadKey(_ envs: [ThreadEnvelope]) -> String? {
        guard let start = envs.filter({ $0.prevThread == nil }).min(by: { $0.id < $1.id }) else { return nil }
        var cur = start.tp
        for _ in 0..<envs.count {
            guard let next = envs.filter({ $0.prevThread == cur && $0.tp != cur }).min(by: { $0.id < $1.id }) else { break }
            cur = next.tp
        }
        return cur
    }

    // ---- §6 reading the thread ----------------------------------------------------------------------

    /// Open and check a thread message: the seal's signer is vouched for the rumor's author in the
    /// thread group, the outer event is the author's, h matches, the rumor no newer than the outer
    /// one + 5 minutes.
    static func readThreadMessage(ts: String, _ m: NostrEvent, thread: String, _ t: Trust) -> Result<(seal: NostrEvent, rumor: NostrEvent), Why> {
        guard valid(m), m.kind == msg, only(m.tags, "h") == thread else { return .failure(.shape) }
        guard let o = try? openGroupMessage(k: ts, m) else { return .failure(.entry) }
        guard m.pubkey == o.rumor.pubkey, only(o.rumor.tags, "h") == thread, o.rumor.createdAt <= m.createdAt + skew else { return .failure(.shape) }
        if case .failure(let w) = checkProof(proofOf(m.tags), device: o.seal.pubkey, account: o.rumor.pubkey, group: thread, at: m.createdAt, t) { return .failure(w) }
        return .success(o)
    }
}

// ---- reading one thread, whole (step 1: nothing is written, no key is made) ------------------------

public extension Enc {
    /// What this device reads of a thread.
    struct ThreadRead: Sendable {
        /// The rumors of the messages that opened and passed every check, oldest first.
        public let rumors: [NostrEvent]
        /// Sealed messages this device holds no key for.
        public let locked: Int
    }

    /// The newest member list of GROUP as the groups relay signed it: members and admins.
    internal static func membersNow(_ events: [NostrEvent], relay: String, group: String) -> Set<String> {
        var out = Set<String>()
        for kind in [39002, 39001] {
            let newest = events.filter { $0.kind == kind && $0.pubkey == relay && only($0.tags, "d") == group }.max { $0.createdAt < $1.createdAt }
            if let n = newest, let m = membersOf(n, relay: relay, group: group) { out.formUnion(m) }
        }
        return out
    }

    /// Read THREAD (a pod-apply-… group) from what the groups relay served: its member lists, the
    /// hosts' group's announcements, the thread's envelopes and messages. Every check of §5 and §6
    /// applies: an announcement, envelope or message that fails one is treated as not there. Every
    /// thread key that opens is used (a thread keeps its older keys for its history).
    static func readThread(_ events: [NostrEvent], thread: String, hosts: String, device: Data, belfry: String, relay: String,
                           knownListN: (@Sendable (String, Int) -> Int?)? = nil, now: Int = now0()) -> ThreadRead {
        let hostsTrust = Trust(belfry: belfry, members: membersNow(events, relay: relay, group: hosts), knownListN: knownListN)
        let threadTrust = Trust(belfry: belfry, members: membersNow(events, relay: relay, group: thread), knownListN: knownListN)
        // the hosts' group keys this device has an entry in
        var groupKeys = [GKey]()
        for e in events where e.kind == key && only(e.tags, "h") == hosts {
            guard case .success(let a) = checkAnnouncement(e, group: hosts, hostsTrust, now: now),
                  let k = try? openAnnouncement(device: device, e, a) else { continue }
            groupKeys.append(k)
        }
        // the thread keys: my own entry (the participant's devices), or through a hosts' key
        var threadKeys = [String: TKey]()
        for e in events where e.kind == key && only(e.tags, "h") == thread {
            guard case .success(let env) = checkThreadEnvelope(e, thread: thread, threadTrust, now: now), threadKeys[env.tp] == nil else { continue }
            if let k = try? openThreadEnvelope(e, env, by: .device(device)) { threadKeys[env.tp] = k; continue }
            for g in groupKeys { if let k = try? openThreadEnvelope(e, env, by: .group(g)) { threadKeys[env.tp] = k; break } }
        }
        var rumors = [String: NostrEvent](), locked = 0
        for m in events where m.kind == msg && only(m.tags, "h") == thread && valid(m) {
            guard let d = only(m.tags, "d"), let k = threadKeys[d] else { locked += 1; continue }
            if case .success(let o) = readThreadMessage(ts: k.ts, m, thread: thread, threadTrust) { rumors[o.rumor.id] = o.rumor }
        }
        return ThreadRead(rumors: rumors.values.sorted { ($0.createdAt, $0.id) < ($1.createdAt, $1.id) }, locked: locked)
    }
}

public extension EncEngine {
    /// Ask the groups relay for a thread and read it with this device's key. Nil: no answer from
    /// the relay (offline), or its own key is not known.
    func readThread(_ thread: String, hosts: String) async -> Enc.ThreadRead? {
        guard let belfry, let relay = await groupsRelayKey() else { return nil }
        guard let got = await engine.queryPaged(.groups, [
            ["kinds": [39002, 39001], "#d": [thread, hosts]],
            ["kinds": [Enc.key], "#h": [thread, hosts]],
            ["kinds": [Enc.msg], "#h": [thread]],
        ], timeout: 8, total: 25) else { return nil }
        return Enc.readThread(got, thread: thread, hosts: hosts, device: device, belfry: belfry, relay: relay, knownListN: { [weak self] account, at in
            self?.chain(account)?.lists.filter { $0.createdAt <= at }.map(\.n).max()
        })
    }
}
