import Foundation

// Sealed conversations (collective-belfry docs/sealed.md, version 1): the key chain, sealing and
// opening a message, handing keys to a device, a new device's request, my device names, shared
// history. Everything here happens on the device: the signer is never asked.

/// Every letterbox secret this device was ever given, by its public key. Kept in the Keychain
/// by the app (never in the database, never logged).
public struct KeyChain: Codable, Hashable, Sendable {
    /// letterbox public key (hex) → secret (hex)
    public private(set) var keys: [String: String]

    public init(keys: [String: String] = [:]) { self.keys = keys.filter { KeyChain.matches(lb: $0.key, secret: $0.value) } }

    public var isEmpty: Bool { keys.isEmpty }

    public func secret(_ lb: String) -> Data? { keys[lb].flatMap { Data(hex: $0) } }

    public static func matches(lb: String, secret: String) -> Bool {
        guard isHex64(lb), isHex64(secret), let s = Data(hex: secret), let pub = try? Keys.publicKeyHex(secret: s) else { return false }
        return pub == lb
    }

    /// Adds a secret after checking it against its public key. False when it does not match.
    @discardableResult
    public mutating func add(lb: String, secret: String) -> Bool {
        guard KeyChain.matches(lb: lb, secret: secret) else { return false }
        keys[lb] = secret
        return true
    }

    /// A new letterbox: added to the chain, its public key returned.
    public mutating func make() throws -> String {
        let s = Keys.generateSecret()
        let lb = try Keys.publicKeyHex(secret: s)
        keys[lb] = s.hex
        return lb
    }

    /// Keys handed over by another device: true when anything new came.
    @discardableResult
    public mutating func merge(_ other: [(lb: String, secret: String)]) -> Bool {
        var changed = false
        for k in other where keys[k.lb] == nil { if add(lb: k.lb, secret: k.secret) { changed = true } }
        return changed
    }
}

public enum Sealed {
    /// The letterbox a wrap is sealed to; nil for a wrap of the old kind (it goes to the signer).
    public static func lb(of wrap: NostrEvent) -> String? {
        // exactly one lb (a wrap that names two is no sealed wrap)
        guard wrap.kind == 1059, wrap.tags.filter({ $0.first == "lb" }).count == 1, let lb = wrap.tag("lb"), isHex64(lb) else { return nil }
        return lb
    }

    /// A sealed rumor as it is written: compact JSON, its keys in the order id, pubkey,
    /// created_at, kind, tags, content (no sig), non-ASCII and '/' as they are. The 40 000-byte
    /// ceiling counts this exact string.
    public static func json(_ r: NostrEvent) -> String {
        var s = "{\"id\":\(JSON.string(r.id)),\"pubkey\":\(JSON.string(r.pubkey)),\"created_at\":\(r.createdAt),\"kind\":\(r.kind),\"tags\":["
        s += r.tags.map { "[" + $0.map(JSON.string).joined(separator: ",") + "]" }.joined(separator: ",")
        s += "],\"content\":\(JSON.string(r.content))}"
        return s
    }

    /// What a person reads when a message is too long to lock (the text stays in the box).
    public static let tooLong = "Not sent: the message is too long to lock. Shorten it and send again."

    /// The most a sealed rumor's JSON may weigh (what NIP-44 carries once sealed and wrapped).
    public static let maxRumorBytes = 40_000

    private static func conv(_ secret: Data, _ pub: String) throws -> Data {
        guard let p = Data(hex: pub), p.count == 32 else { throw BelfryError.crypto("bad key") }
        return try NIP44.conversationKey(secret: secret, publicKey: p)
    }

    /// Seal (signed by the device) and wrap (a one-time key) RUMOR for ACCOUNT's letterbox LB
    /// (sealed.md 4). SIGN: nil = the device key signs the seal.
    /// SILENT (sealed.md 4 "Silent wraps", 2026-11-23): a wrap that addresses only its own sender
    /// carries ["silent", "1"] and the belfry sends no push for it. nil = when the rumor's author
    /// is the account it is wrapped for (my copy of a message I send, a note to myself).
    public static let silentTag: Tag = ["silent", "1"]

    /// Only the exact two-element tag counts (another value, a third element, another case: absent).
    public static func isSilent(_ tags: [Tag]) -> Bool { tags.contains(silentTag) }
    static func outer(_ tags: [Tag], _ receipt: Bool) -> [Tag] { receipt ? Receipts.outerTags(tags) : tags }

    public static func wrap(_ rumor: NostrEvent, device: Data, to account: String, lb: String, now: Int = .now, silent: Bool? = nil, receipt: Bool = false) throws -> NostrEvent {
        let json = Sealed.json(rumor)
        // a sealed rumor's JSON is at most 40 000 bytes: a sender never seals a larger one
        guard json.utf8.count <= maxRumorBytes else { throw BelfryError.invalid(tooLong) }
        let sealContent = try NIP44.encrypt(json, conversationKey: conv(device, lb))
        let seal = try NostrEvent(pubkey: "", createdAt: GiftWrap.backdate(now: now), kind: 13, tags: [], content: sealContent).signed(with: device)
        let one = Keys.generateSecret()
        let content = try NIP44.encrypt(seal.json, conversationKey: conv(one, lb))
        return try NostrEvent(pubkey: "", createdAt: GiftWrap.backdate(now: now), kind: 1059, tags: Sealed.outer([["p", account], ["lb", lb]] + ((silent ?? (account == rumor.pubkey)) ? [silentTag] : []), receipt), content: content).signed(with: one)
    }

    public enum Opening: Sendable {
        /// The rumor and the key that signed its seal. Whether that key may speak for the rumor's
        /// author is the caller's check (the author's chain, or the belfry's key for a mail).
        case opened(rumor: NostrEvent, sealPubkey: String)
        /// No secret for its letterbox on this device: locked here, keep the wrap.
        case locked
        /// Not a sealed wrap, or it does not open: nothing to keep trying.
        case invalid
    }

    public static func open(_ wrap: NostrEvent, keys: KeyChain) -> Opening {
        guard let lb = lb(of: wrap) else { return .invalid }
        guard let secret = keys.secret(lb) else { return .locked }
        return open(wrap, secret: secret)
    }

    /// Wrap → seal (signature checked) → rumor, with the secret the wrap was made for.
    static func open(_ wrap: NostrEvent, secret: Data) -> Opening {
        guard let sealJSON = try? NIP44.decrypt(wrap.content, conversationKey: conv(secret, wrap.pubkey)),
              let seal = NostrEvent.from(json: sealJSON), seal.kind == 13, seal.isValid,
              let rumorJSON = try? NIP44.decrypt(seal.content, conversationKey: conv(secret, seal.pubkey)),
              var rumor = NostrEvent.from(json: rumorJSON) else { return .invalid }
        // a rumor is unsigned: its id is what its content gives
        rumor.id = rumor.computedId
        rumor.sig = ""
        return .opened(rumor: rumor, sealPubkey: seal.pubkey)
    }

    /// Whether the key that signed a seal may speak for the rumor's author: a device of the
    /// author's valid chain (the head, or an earlier roster for a rumor not dated after the roster
    /// that dropped it). The one exception (sealed.md 7): a mail, kind 1301, whose author and
    /// whose seal's signer are both the belfry's key (the key in belfry.json); any other kind
    /// sealed by that key is refused.
    public static func accepted(_ rumor: NostrEvent, sealPubkey: String, chain: RosterChain?, belfry: String?) -> Bool {
        if let belfry, sealPubkey == belfry { return rumor.pubkey == belfry && rumor.kind == 1301 }
        guard let chain, chain.account == rumor.pubkey else { return false }
        return chain.accepts(device: sealPubkey, rumorAt: rumor.createdAt)
    }

    /// The rumors of a shared history (8564) that RECEIVER takes: those of conversations both the
    /// sharer and the receiver are in (author or `p`).
    public static func sharedTaken(_ history: NostrEvent, receiver: String) -> [NostrEvent] {
        // the 8564's own p must be the receiver; only messages, reactions and their taking back
        guard history.tags.filter({ $0.first == "p" }).count == 1, history.tag("p") == receiver else { return [] }
        let sharer = history.pubkey
        func inIt(_ r: NostrEvent, _ who: String) -> Bool { r.pubkey == who || r.tagValues("p").contains(who) }
        return sharedRumors(history).filter { [14, 7, 5].contains($0.kind) && inIt($0, sharer) && inIt($0, receiver) }
    }

    // ---- delivery reports (sealed.md 7) -------------------------------------------------------------

    public enum ReportState: Sendable, Equatable {
        /// Its body (a JSON object as text).
        case opened(String)
        /// It names a letterbox this device holds, and does not open with its secret.
        case error
        /// No `lb`: the old kind, the signer's to open; never tried with a letterbox.
        case signer
        /// Its letterbox is not in the key chain: kept, not opened.
        case locked
        /// Not a report of the belfry (another signer, no valid ephemeral key, more than one `lb`).
        case refused
    }

    /// A delivery report (7679) of a mail I sent. With an `lb` tag its content is NIP-44 with
    /// conv(that letterbox's secret, the key in `ephemeral-pubkey`). SECRET: the letterbox secrets
    /// this device holds. BELFRY: the belfry's key, which must have signed it. VERIFY: check the
    /// signature here (events from the local log were checked when stored).
    public static func report(_ e: NostrEvent, belfry: String?, verify: Bool = true, secret: (String) -> Data?) -> ReportState {
        let ephs = e.tags.filter { $0.first == "ephemeral-pubkey" }, lbs = e.tags.filter { $0.first == "lb" }
        guard e.kind == 7679, belfry.map({ $0 == e.pubkey }) ?? true, !verify || e.isValid,
              ephs.count == 1, ephs[0].count >= 2, isHex64(ephs[0][1]), lbs.count <= 1 else { return .refused }
        guard let lbTag = lbs.first else { return .signer }
        guard lbTag.count >= 2, isHex64(lbTag[1]) else { return .refused }
        guard let s = secret(lbTag[1]) else { return .locked }
        guard let text = try? NIP44.decrypt(e.content, conversationKey: conv(s, ephs[0][1])) else { return .error }
        return .opened(text)
    }

    // ---- handing keys to a device (sealed.md 5.5) --------------------------------------------------

    public struct Handover: Sendable {
        /// The device that gave them (the seal's signer).
        public let giver: String
        public let account: String
        public let keys: [(lb: String, secret: String)]
    }

    /// Gift wraps to the DEVICE `to`: the giver's whole chain, in several 8561 when one would pass
    /// the 40 000-byte ceiling.
    public static func keysWraps(_ chain: KeyChain, account: String, device: Data, to: String, now: Int = .now) throws -> [NostrEvent] {
        let giver = try Keys.publicKeyHex(secret: device)
        let rumors = keysRumors(chain.keys.sorted { $0.key < $1.key }.map { (lb: $0.key, secret: $0.value) }, account: account, giver: giver, now: now)
        return try rumors.map { r in
            let seal = try NostrEvent(pubkey: "", createdAt: GiftWrap.backdate(now: now), kind: 13, tags: [],
                                      content: NIP44.encrypt(Sealed.json(r), conversationKey: conv(device, to))).signed(with: device)
            let one = Keys.generateSecret()
            // (to a device of my own: silent)
            return try NostrEvent(pubkey: "", createdAt: GiftWrap.backdate(now: now), kind: 1059, tags: [["p", to], silentTag],
                                  content: NIP44.encrypt(seal.json, conversationKey: conv(one, to))).signed(with: one)
        }
    }

    /// The 8561 rumors of a hand-over: each filled until one more key would take its JSON past the
    /// ceiling.
    static func keysRumors(_ keys: [(lb: String, secret: String)], account: String, giver: String, now: Int) -> [NostrEvent] {
        func rumor(_ list: [String]) -> NostrEvent {
            GiftWrap.rumor(kind: SealedKind.keys, pubkey: giver, tags: [["p", account]],
                           content: "{\"v\":1,\"account\":\(JSON.string(account)),\"keys\":[\(list.joined(separator: ","))]}", createdAt: now)
        }
        let base = Sealed.json(rumor([])).utf8.count
        var rumors = [NostrEvent](), batch = [String](), size = base
        for k in keys {
            let one = "{\"lb\":\(JSON.string(k.lb)),\"secret\":\(JSON.string(k.secret))}"
            let n = JSON.string(one).utf8.count - 2 + 1
            if !batch.isEmpty, size + n > maxRumorBytes { rumors.append(rumor(batch)); batch = []; size = base }
            batch.append(one); size += n
        }
        if !batch.isEmpty || rumors.isEmpty { rumors.append(rumor(batch)) }
        return rumors
    }

    /// Opens a key hand-over addressed to this device. The caller accepts it only when `giver` is
    /// a device of a roster of its own account's chains; each secret is checked on merge.
    public static func openKeys(_ wrap: NostrEvent, device: Data) -> Handover? {
        guard wrap.kind == 1059, case .opened(let rumor, let giver) = open(wrap, secret: device),
              rumor.kind == SealedKind.keys, rumor.pubkey == giver, rumor.tags.filter({ $0.first == "p" }).count == 1,
              let o = JSON.parse(rumor.content) as? [String: Any], (o["v"] as? Int) == 1,
              let account = o["account"] as? String, isHex64(account), rumor.tag("p") == account,
              let list = o["keys"] as? [[String: Any]] else { return nil }
        let keys = list.compactMap { k -> (lb: String, secret: String)? in
            guard let lb = k["lb"] as? String, let s = k["secret"] as? String, KeyChain.matches(lb: lb, secret: s) else { return nil }
            return (lb, s)
        }
        return Handover(giver: giver, account: account, keys: keys)
    }

    // ---- a new device asks (sealed.md 5.2) -----------------------------------------------------------

    /// hex HMAC-SHA256(link secret, device pubkey bytes)
    public static func linkProof(secret: String, device: String) -> String? {
        guard isHex64(secret), let k = Data(hex: secret), let d = Data(hex: device), d.count == 32 else { return nil }
        return Crypto.hmacSHA256(key: k, d).hex
    }

    /// The request a new device signs with its own key. LINK: the secret of the login link it
    /// signed in from, when there was one.
    public static func request(account: String, device: String, link: String? = nil, now: Int = .now) -> EventTemplate {
        var tags: [Tag] = [["p", account]]
        if let link, let proof = linkProof(secret: link, device: device) { tags.append(["link", proof]) }
        return EventTemplate(kind: SealedKind.request, content: "", tags: tags, createdAt: now)
    }

    /// Whether REQUEST carries the proof of one of the link secrets this device showed.
    public static func linked(_ request: NostrEvent, secrets: [String]) -> Bool {
        guard request.kind == SealedKind.request, let proof = request.tag("link") else { return false }
        guard let given = Data(hex: proof) else { return false }
        // compared in constant time
        return secrets.contains { s in linkProof(secret: s, device: request.pubkey).flatMap { Data(hex: $0) }.map { Crypto.equal($0, given) } ?? false }
    }

    // ---- my device names (sealed.md 3.5) ----------------------------------------------------------------

    public struct DeviceName: Hashable, Sendable {
        public var name: String
        /// phone | tablet | computer
        public var kind: String
        public var added: Int
        public init(name: String, kind: String, added: Int) { self.name = name; self.kind = kind; self.added = added }
    }

    /// One device's name record (30078 `belfry:device:<device>`), opened with the letterbox its
    /// `lb` tag names (the key chain has the older ones).
    public static func deviceName(_ e: NostrEvent, keys: KeyChain) -> (device: String, name: DeviceName)? {
        guard e.kind == 30078, let d = e.tag("d"), d.hasPrefix(SealedKind.deviceD) else { return nil }
        let device = String(d.dropFirst(SealedKind.deviceD.count))
        guard isHex64(device), let lb = e.tag("lb"), let s = keys.secret(lb),
              let text = try? NIP44.decrypt(e.content, conversationKey: conv(s, lb)),
              let o = JSON.parse(text) as? [String: Any], let name = o["name"] as? String else { return nil }
        let kind = (o["kind"] as? String).flatMap { ["phone", "tablet", "computer"].contains($0) ? $0 : nil } ?? "computer"
        return (device, DeviceName(name: String(name.prefix(60)), kind: kind, added: (o["added"] as? Int) ?? 0))
    }

    /// This device's own record, to sign with the account: encrypted to the head letterbox itself.
    public static func deviceTemplate(device: String, entry: DeviceName, lb: String, keys: KeyChain, now: Int = .now) throws -> EventTemplate {
        guard let s = keys.secret(lb) else { throw BelfryError.crypto("no letterbox key") }
        let text = "{\"v\":1,\"name\":\(JSON.string(entry.name)),\"kind\":\(JSON.string(entry.kind)),\"added\":\(entry.added)}"
        return EventTemplate(kind: 30078, content: try NIP44.encrypt(text, conversationKey: conv(s, lb)),
                             tags: [["d", SealedKind.deviceD + device], ["lb", lb]], createdAt: now)
    }

    // ---- sharing history (sealed.md 8) --------------------------------------------------------------------

    /// What one wrap may hold: 200 rumors, and no more text than NIP-44 can carry once sealed.
    public static let historyMaxRumors = 200

    /// The rumors (oldest first) as 8564 rumors of SHARER for PERSON. Each is packed until its OWN
    /// JSON (the shared rumors escaped inside its content) would pass `maxRumorBytes`, or 200
    /// rumors; a rumor that fits in no wrap is left out.
    public static func history(_ rumors: [NostrEvent], sharer: String, person: String, now: Int = .now) -> [NostrEvent] {
        func make(_ batch: [String]) -> NostrEvent {
            GiftWrap.rumor(kind: SealedKind.history, pubkey: sharer, tags: [["p", person]],
                           content: "{\"v\":1,\"rumors\":[\(batch.joined(separator: ","))]}", createdAt: now)
        }
        let base = Sealed.json(make([])).utf8.count
        var out = [NostrEvent](), batch = [String](), size = base
        func flush() {
            guard !batch.isEmpty else { return }
            out.append(make(batch))
            batch = []; size = base
        }
        for r in rumors where [14, 7, 5].contains(r.kind) {
            let j = Sealed.json(r)
            // what it adds to the 8564's JSON: itself as escaped text, and a comma
            let n = JSON.string(j).utf8.count - 2 + 1
            if base + n > maxRumorBytes { continue }
            if batch.count >= historyMaxRumors || size + n > maxRumorBytes { flush() }
            batch.append(j); size += n
        }
        flush()
        return out
    }

    /// The rumors of a shared history, ids recomputed. The caller keeps those whose conversation
    /// the sharer is in, and marks them as shared by that person.
    public static func sharedRumors(_ rumor: NostrEvent) -> [NostrEvent] {
        guard rumor.kind == SealedKind.history, let o = JSON.parse(rumor.content) as? [String: Any], (o["v"] as? Int) == 1,
              let list = o["rumors"] as? [Any] else { return [] }
        return list.prefix(historyMaxRumors).compactMap { item -> NostrEvent? in
            guard let data = try? JSONSerialization.data(withJSONObject: item), var e = try? JSONDecoder().decode(NostrEvent.self, from: data) else { return nil }
            e.id = e.computedId
            e.sig = ""
            return e
        }
    }
}
