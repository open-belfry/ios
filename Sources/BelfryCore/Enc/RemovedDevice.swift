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

    /// Cleared only on the person's own request AND a proof in LISTS (those held; the answer's is added).
    public static func judge(_ a: Answer?, lists: [NostrEvent], belfry: String?, account: String, device: String) -> Verdict {
        guard let a else { return .unknown }
        guard a.removed else { return .no }
        guard a.why == .you, let belfry,
              let proof = Enc.removalProof(lists + (a.list.map { [$0] } ?? []), belfry: belfry, account: account, device: device) else { return .closed(why: a.why, at: a.at) }
        return .removed(at: a.at, by: a.by, others: !proof.devices.isEmpty)
    }

    /// For the open account of ENGINE, a guest's too. READ: reads its lists on the relay; false: it can't.
    public static func check(_ engine: SyncEngine, device: Data, _ http: URLSession = .shared, read: () async -> Bool = { false }) async -> Verdict {
        let a = await ask(apiBase: engine.config.apiBase, device: device, http)
        func now() -> Verdict {
            judge(a, lists: engine.snapshot().filter { $0.kind == Enc.list }, belfry: engine.config.belfryKey, account: engine.me, device: Enc.pub(device))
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
        for k in ["enc-first-n", "enc-asked", "enc-said-reads", "session-device"] { db.remove(k) }
        return true
    }

    /// Sealed or signed by the device's key: with another key on the account's list it is refused by everyone.
    static func byDevice(_ i: OutboxItem, account: String) -> Bool {
        guard let e = i.signed else { return false }
        return [Enc.key, Enc.msg, Enc.pack, Enc.ask, Enc.answer].contains(e.kind) || (e.kind == 30078 && e.pubkey != account)
    }
}
