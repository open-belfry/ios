import Foundation

// Was this phone's session ended elsewhere (docs/encrypted.md §16.6; SPEC 19.113)? The question is
// signed by the device's own key, so it needs neither a session nor the relay, and can be asked for
// an account that is not open.

public enum RemovedDevice {
    public enum Verdict: Equatable, Sendable {
        case no
        /// no answer, or "ask again" (503): nothing changes
        case unknown
        /// The session ended, and nothing proves that the person asked for it: closed, nothing deleted.
        case closed(why: Why, at: Int)
        /// The person removed this device: cleared. OTHERS: the newest list names another device.
        case removed(at: Int, by: String?, others: Bool)
    }
    public enum Why: String, Codable, Hashable, Sendable {
        case you, appOff = "app_off", belfry
        /// a word not known here is the belfry's
        init(_ s: String?) { self = s.flatMap(Why.init(rawValue:)) ?? .belfry }
    }
    public struct Answer: Sendable {
        public let removed: Bool, why: Why, at: Int, by: String?, list: NostrEvent?
    }

    /// GET /sessions/removed, signed by DEVICE. Nil: no answer that says something.
    public static func ask(apiBase: String, device: Data, _ http: URLSession = .shared) async -> Answer? {
        let url = apiBase + "/sessions/removed"
        guard let auth = try? Enc.signWith(device, kind: 27235, createdAt: Int(Date().timeIntervalSince1970), tags: [["u", url], ["method", "GET"]], content: ""),
              let u = URL(string: url) else { return nil }
        var req = URLRequest(url: u, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        req.setValue("Nostr " + Data(auth.json.utf8).base64EncodedString(), forHTTPHeaderField: "Authorization")
        guard let (data, resp) = try? await http.data(for: req), (resp as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return read(data)
    }

    static func read(_ data: Data) -> Answer? {
        guard let d = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any], let removed = d["removed"] as? Bool else { return nil }
        let list = (d["list"] as? [String: Any]).flatMap { try? JSONSerialization.data(withJSONObject: $0) }.flatMap { try? JSONDecoder().decode(NostrEvent.self, from: $0) }
        let at = (d["at"] as? NSNumber)?.intValue ?? (d["at"] as? String).flatMap { ISO8601DateFormatter().date(from: $0) }.map { Int($0.timeIntervalSince1970) } ?? 0
        let by = (d["by_name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return Answer(removed: removed, why: Why(d["why"] as? String), at: at, by: by.isEmpty ? nil : String(by.prefix(80)), list: list)
    }

    /// The belfry key by which this device first saw itself listed (kv `enc-listed-by`), kept from then on
    /// and never replaced by one that comes later: whoever could swap the key in belfry.json could else sign
    /// both lists and wipe the phone. LISTS: all held, by whatever key. Named by lists of more than one key
    /// when it is first noted (the key was swapped before this version came): none of them, for good; such
    /// an account can only close, until a new sign-in. Nil: none.
    @discardableResult
    public static func listedBy(_ db: Database, lists: [NostrEvent], account: String, device: String) -> String? {
        if let k = db.get("enc-listed-by", as: String.self) { return k.isEmpty ? nil : k }
        let keys = Set(lists.filter { e in
            Enc.parseList(e, belfry: e.pubkey).map { $0.account == account && ($0.devices + $0.readers).contains(device) } ?? false
        }.map(\.pubkey))
        guard let one = keys.first else { return nil }
        db.set("enc-listed-by", keys.count == 1 ? one : "")
        return keys.count == 1 ? one : nil
    }

    /// Cleared only on the person's own request AND a proof in LISTS (those held; the answer's is added),
    /// by the key this device was LISTEDBY, still the belfry's (BELFRY, as belfry.json last said).
    public static func judge(_ a: Answer?, lists: [NostrEvent], belfry: String?, listedBy: String?, account: String, device: String) -> Verdict {
        guard let a else { return .unknown }
        guard a.removed else { return .no }
        guard a.why == .you, let belfry, belfry == listedBy,
              let proof = Enc.removalProof(lists + (a.list.map { [$0] } ?? []), belfry: belfry, account: account, device: device) else { return .closed(why: a.why, at: a.at) }
        return .removed(at: a.at, by: a.by, others: !proof.devices.isEmpty)
    }

    /// For the open account of ENGINE, a guest's too. READ: reads its lists on the relay; false: it can't.
    public static func check(_ engine: SyncEngine, device: Data, _ http: URLSession = .shared, read: () async -> Bool = { false }) async -> Verdict {
        let me = engine.me, pub = Enc.pub(device), db = engine.db
        func held() -> [NostrEvent] { engine.snapshot().filter { $0.kind == Enc.list } }
        // before the answer: nothing that comes with it or after decides whose word counts
        let by = listedBy(db, lists: held(), account: me, device: pub)
        let a = await ask(apiBase: engine.config.apiBase, device: device, http)
        func now() -> Verdict {
            // the stored belfry.json is the newest one read; this engine keeps the one it began with
            let current = db.get("config", as: BelfryConfig.self) ?? engine.config
            return judge(a, lists: held(), belfry: current.belfryKey, listedBy: by, account: me, device: pub)
        }
        let said = now()
        guard case .closed(.you, _) = said, await read() else { return said }
        return now()
    }

    // ---- signed in again: a new device key on the same store ---------------------------------------

    /// The device DB was last used by is another one than DEVICE: what that one alone could use is
    /// forgotten (its asks, since when it was listed, the name it gave its session). The keys it held
    /// stay: they open what is on this phone. True once per new key; a store without the mark is only marked.
    public static func renew(_ db: Database, device: String) -> Bool {
        let before = db.get("enc-device", as: String.self)
        guard before != device else { return false }
        db.set("enc-device", device)
        guard before != nil else { return false }
        for k in ["enc-first-n", "enc-asked", "enc-said-reads", "enc-listed-by", "session-device"] { db.remove(k) }
        return true
    }

    /// Sealed or signed by the device's key: with another key on the account's list it is refused by everyone.
    static func byDevice(_ i: OutboxItem, account: String) -> Bool {
        guard let e = i.signed else { return false }
        return [Enc.key, Enc.msg, Enc.pack, Enc.ask, Enc.answer].contains(e.kind) || (e.kind == 30078 && e.pubkey != account)
    }
}
