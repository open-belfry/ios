import Foundation

// Outside messages (server docs/outside-messages.md, MSG-95…103; the web's chat src/core/dm.ts
// convOf / sendOutside, outside.ts, outsidecore.ts). Somebody on any Nostr app writes to a member
// at name@domain; the belfry opens it with the identity key and hands it to the member's devices
// in format 3: a kind 14 BY THE BELFRY KEY with ["outside-from", <their key>]. Answers go to the
// belfry key with ["outside-to", <their key>]. Not end to end: "through the belfry" (MSG-98).

public enum Outside {
    /// An outside conversation: "x:" + the outside person's key (hex).
    public static func isOutside(_ conv: String) -> Bool { conv.hasPrefix("x:") }
    public static func key(_ conv: String) -> String { String(conv.dropFirst(2)) }
    public static func conv(_ key: String) -> String { "x:" + key }

    /// What a rumor is for outside conversations (§3, §4).
    public enum Reading: Equatable {
        /// no outside tag: an ordinary message
        case none
        /// an outside-from or outside-to that may not be believed: dropped, nothing shown
        case forged
        /// a message in the conversation with this outside key; MINE: my answer
        case conv(String, mine: Bool)
    }

    /// §3: an outside copy counts ONLY when its rumor is by the belfry key and it came in format 3
    /// (TRUSTED: opened by the encryption engine, whose rule for a service is seal = rumor author,
    /// so the seal is the belfry's too). From anyone else, or any other way, outside-from is a
    /// forgery. §4: my answer is by me with outside-to. Only kind 14 (no files from outside, v1).
    public static func read(_ rumor: NostrEvent, me: String, belfryKey: String?, trusted: Bool) -> Reading {
        let from = rumor.tag("outside-from"), to = rumor.tag("outside-to")
        guard from != nil || to != nil else { return .none }
        guard trusted, rumor.kind == 14 else { return .forged }
        if let from {
            guard let b = belfryKey, isHex64(b), rumor.pubkey == b, isHex64(from), from != me, from != b else { return .forged }
            return .conv(conv(from), mine: false)
        }
        if let to, rumor.pubkey == me, isHex64(to), to != me { return .conv(conv(to), mine: true) }
        return .forged
    }

    /// The rumor of my answer (§4): to the belfry key, outside-to their key; NIP-04 only when their
    /// newest message came that way (MSG-100: answered, never started); `e` = their outside-id.
    public static func answerTags(belfryKey: String, to key: String, lastTheirs: Dm?) -> [Tag] {
        var tags: [Tag] = [["p", belfryKey], ["outside-to", key]]
        if lastTheirs?.outside == "nip04" { tags.append(["outside", "nip04"]) }
        if let id = lastTheirs?.outsideId, !id.isEmpty { tags.append(["e", id, "", "reply"]) }
        return tags
    }

    /// Fixed words for a failed answer's code (never the server's text).
    public static func failWords(_ code: String?) -> String {
        switch code ?? "" {
        case "refused": return "The relays refused it."
        case "timeout": return "No relay could be reached."
        case "no_relays": return "They have no relay to send to."
        case "off": return "Messages to people outside are off."
        case "not_member": return "Your account can’t write outside."
        case "inside": return "They are in this belfry: write to them the usual way."
        case "rate": return "Too many messages outside this hour."
        case "nip04": return "This conversation can’t use the old format."
        case "too_big": return "This message is too long."
        case "invalid": return "The belfry couldn’t read this message."
        default: return "Not sent."
        }
    }

    /// Fixed words for a lookup's or a switch's error code.
    public static func lookupWords(_ code: String) -> String {
        switch code {
        case "unknown": return "No one on Nostr has this address."
        case "invalid": return "This isn’t an address to write to."
        case "too_many": return "Too many searches. Try again in a minute."
        case "unreachable": return "Their server didn’t answer. Try again in a moment."
        case "off": return "People outside can’t be written to from here."
        case "offline": return "No connection to the belfry. Try again."
        default: return "Not done: try again."
        }
    }

    /// An address New message asks the belfry about: name@another-domain, a bare domain, an npub.
    public static func looksOutside(_ v: String) -> Bool {
        let s = v.trimmingCharacters(in: .whitespaces)
        if s.range(of: #"^npub1[02-9ac-hj-np-z]{58}$"#, options: .regularExpression) != nil { return true }
        if s.range(of: #"^[^@\s]+@[a-z0-9.-]+\.[a-z]{2,}$"#, options: [.regularExpression, .caseInsensitive]) != nil { return true }
        return s.range(of: #"^[a-z0-9-]+(\.[a-z0-9-]+)+$"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// The name shown for an outside person: never an npub or a key as text.
    public static func name(_ p: OutsideProfile?) -> String {
        if let n = p?.name, !n.isEmpty { return n }
        if let a = p?.nip05, !a.isEmpty { return a }
        return "Someone on Nostr"
    }
}

/// What the belfry says of an outside person (GET /outside-profile, POST /outside-lookup), cleaned.
public struct OutsideProfile: Codable, Hashable, Sendable {
    public var pubkey: String
    public var name: String?
    public var about: String?
    /// Only the belfry's image proxy (PRIV-21/23): never a picture from anywhere else.
    public var picture: String?
    public var nip05: String?
    /// POST /outside-lookup: somebody of this belfry (the usual conversation opens).
    public var inside: Bool?
    public var at: Int?

    public init(pubkey: String, name: String? = nil, about: String? = nil, picture: String? = nil, nip05: String? = nil, inside: Bool? = nil, at: Int? = nil) {
        self.pubkey = pubkey; self.name = name; self.about = about; self.picture = picture; self.nip05 = nip05; self.inside = inside; self.at = at
    }

    /// An answer as the belfry gave it, cleaned; nil when its key is not a key. API: the belfry's
    /// API base (`https://belfry.<domain>/api/v1`), the only host a picture may come from.
    public static func clean(_ o: [String: Any], api: String) -> OutsideProfile? {
        guard let pk = o["pubkey"] as? String, isHex64(pk) else { return nil }
        func c(_ v: Any?, _ n: Int) -> String? {
            guard let s = v as? String else { return nil }
            let t = s.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            return t.isEmpty ? nil : String(t.prefix(n))
        }
        return OutsideProfile(pubkey: pk, name: c(o["name"], 80), about: c(o["about"], 300), picture: ownPicture(o["picture"], api: api),
                              nip05: c(o["nip05"], 120), inside: (o["inside"] as? Bool) == true ? true : nil, at: Int(Date().timeIntervalSince1970))
    }

    /// https on the API's own host, under /api/v1/link-preview/image/; anything else: none.
    public static func ownPicture(_ v: Any?, api: String) -> String? {
        guard let s = v as? String, let u = URL(string: s), let a = URL(string: api), u.scheme == "https",
              let h = u.host, h.lowercased() == a.host?.lowercased(), u.port == a.port, u.user == nil,
              u.path.hasPrefix("/api/v1/link-preview/image/") else { return nil }
        return u.absoluteString
    }
}

// ---- message requests (MSG-99; chat outsidecore.ts, vectors/outside-requests.json) ---------------
// belfry:settings gains "outside_people": {<hex>: {"s": accepted|deleted|blocked, "at": unix, "upto"?: unix}}.

public struct OutsideEntry: Codable, Hashable, Sendable {
    public enum State: String, Codable, Sendable { case accepted, deleted, blocked }
    public var s: State
    public var at: Int
    public var upto: Int?
    public init(s: State, at: Int, upto: Int? = nil) { self.s = s; self.at = at; self.upto = upto }
    var rank: Int { s == .accepted ? 0 : s == .deleted ? 1 : 2 }
}

public typealias OutsidePeople = [String: OutsideEntry]

public enum OutsideRequests {
    public enum Place: String, Sendable { case conversation, request, hidden }
    public static let maxEntries = 2000

    /// A stored value read leniently: malformed entries are left out, never an error.
    public static func read(_ v: Any?) -> OutsidePeople {
        guard let o = v as? [String: Any] else { return [:] }
        var out = OutsidePeople()
        for (k, e) in o {
            guard isHex64(k), let e = e as? [String: Any], let s = (e["s"] as? String).flatMap(OutsideEntry.State.init(rawValue:)),
                  let at = num(e["at"]) else { continue }
            out[k] = OutsideEntry(s: s, at: at, upto: s == .deleted ? num(e["upto"]) : nil)
        }
        return out
    }

    private static func num(_ v: Any?) -> Int? {
        guard let n = v as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() else { return nil }
        let d = n.doubleValue
        return d.isFinite ? Int(d) : nil
    }

    /// The JSON text kept in belfry:settings (keys sorted).
    public static func json(_ p: OutsidePeople) -> String {
        let parts = p.keys.sorted().map { k -> String in
            let e = p[k]!
            return "\"\(k)\":{\"s\":\"\(e.s.rawValue)\",\"at\":\(e.at)" + (e.upto.map { ",\"upto\":\($0)" } ?? "") + "}"
        }
        return "{" + parts.joined(separator: ",") + "}"
    }

    /// A wins over B: the greater at; equal: blocked > deleted > accepted.
    static func wins(_ a: OutsideEntry, _ b: OutsideEntry) -> Bool { a.at != b.at ? a.at > b.at : a.rank >= b.rank }

    public static func merge(_ a: OutsidePeople, _ b: OutsidePeople) -> OutsidePeople {
        var out = a
        for (k, e) in b { if let o = out[k], wins(o, e) { continue }; out[k] = e }
        return prune(out)
    }

    /// Over 2000: the oldest deleted go first, then the oldest accepted; blocked stay.
    public static func prune(_ p: OutsidePeople) -> OutsidePeople {
        guard p.count > maxEntries else { return p }
        let order = p.keys.filter { p[$0]!.s != .blocked }.sorted { x, y in
            let a = p[x]!, b = p[y]!
            return a.rank != b.rank ? a.rank > b.rank : a.at < b.at
        }
        var out = p
        for k in order.prefix(p.count - maxEntries) { out[k] = nil }
        return out
    }

    /// Where a message from KEY dated AT goes. I_WROTE: I sent a message in this conversation.
    public static func place(_ p: OutsidePeople, key: String, at: Int, iWrote: Bool) -> Place {
        let e = p[key]
        if e?.s == .blocked { return .hidden }
        if let e, e.s == .deleted, at <= (e.upto ?? e.at) { return .hidden }
        if e?.s == .accepted || iWrote { return .conversation }
        return .request
    }

    /// The member's choice now; a clock behind still moves `at` forward. Delete: up to UPTO.
    public static func decide(_ p: OutsidePeople, key: String, _ s: OutsideEntry.State, now: Int, upto: Int? = nil) -> OutsidePeople {
        let at = max(now, (p[key]?.at ?? 0) + 1)
        var out = p
        out[key] = OutsideEntry(s: s, at: at, upto: s == .deleted ? (upto ?? now) : nil)
        return prune(out)
    }
}
