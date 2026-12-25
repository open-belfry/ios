import Foundation

// NIP-59 gift wraps carrying NIP-17 messages (kind 14) and Nostr Mail (kind 1301). SPEC 10.

public enum GiftWrap {
    /// Random up to two days in the past, as NIP-59 asks.
    public static func backdate(now: Int = .now) -> Int { now - Int.random(in: 0..<(2 * 86400)) }

    /// An unsigned rumor with its id.
    public static func rumor(kind: Int, pubkey: String, tags: [Tag], content: String, createdAt: Int = .now) -> NostrEvent {
        NostrEvent(pubkey: pubkey, createdAt: createdAt, kind: kind, tags: tags, content: content).withId()
    }

    /// Seal (signed by SIGNER, the author) and wrap (signed by a one-time key) RUMOR for TO.
    /// RECEIPT (receipts.md §3): every wrap of a receipt is silent and tagged ["receipt", "1"].
    public static func wrap(_ rumor: NostrEvent, to: String, signer: Signer, receipt: Bool = false) async throws -> NostrEvent {
        let sealed = try await signer.nip44Encrypt(peer: to, plaintext: rumor.json)
        let seal = try await signer.sign(EventTemplate(kind: 13, content: sealed, tags: [], createdAt: backdate()))
        let one = Keys.generateSecret()
        let content = try NIP44.encrypt(seal.json, conversationKey: NIP44.conversationKey(secret: one, publicKey: Data(hex: to) ?? Data()))
        // my own copy (a note to myself too): silent, the belfry sends no push for it (sealed.md 4)
        let tags = Sealed.outer([["p", to]] + (to == rumor.pubkey ? [Sealed.silentTag] : []), receipt)
        return try NostrEvent(pubkey: "", createdAt: backdate(), kind: 1059, tags: tags, content: content).signed(with: one)
    }

    public struct Opened: Sendable { public let rumor: NostrEvent; public let sealPubkey: String }

    /// Wrap → seal (signature checked) → rumor. nil when the rumor claims another author.
    public static func unwrap(_ wrap: NostrEvent, signer: Signer) async throws -> Opened? {
        let sealJSON = try await signer.nip44Decrypt(peer: wrap.pubkey, payload: wrap.content)
        guard let seal = NostrEvent.from(json: sealJSON), seal.kind == 13, seal.isValid else { return nil }
        let rumorJSON = try await signer.nip44Decrypt(peer: seal.pubkey, payload: seal.content)
        guard var rumor = NostrEvent.from(json: rumorJSON) else { return nil }
        guard rumor.pubkey == seal.pubkey else { return nil }
        // a rumor is unsigned: its id is what its content gives, never what it claims (a rumor
        // carrying another message's id must not take its place)
        rumor = rumor.withId()
        rumor.sig = ""
        return Opened(rumor: rumor, sealPubkey: seal.pubkey)
    }
}

/// A direct message or e-mail as the Messages screens show it (kept on the device only).
public struct Dm: Codable, Hashable, Sendable, Identifiable {
    public var rid: String
    public var conv: String
    public var from: String
    public var mine: Bool
    public var at: Int
    public var kind: Int
    public var text: String
    public var subject: String?
    public var fromName: String?
    public var emailId: String?
    public var messageId: String?
    public var references: String?
    public var verified: Bool?
    public var attachments: [AttachmentInfo]?
    public var raw: String?
    public var pending: Bool?
    /// A note written while this device was not among my devices: only on this phone until it is.
    public var held: Bool?
    public var failed: String?
    /// Tries started: the first send and every Try again (MSG-82).
    public var tries: Int?
    /// When the relay accepted it (this phone's clock, seconds).
    public var sentAt: Int?
    /// An earlier message someone shared with this device after I started fresh (sealed.md 8):
    /// who shared it. It is not proven to be authentic; the mark stays on this device.
    public var sharedBy: String?
    /// A sealed message's rumor as it travelled (so its history can be shared with its own id).
    public var rumor: String?
    /// Format 3: the people of the conversation who have no device and won't get it (§17.5)
    public var missing: [String]?
    /// §17.2: a clear message in a conversation known encrypted, dated after its first key
    public var clear: Bool?
    /// It arrived the old way (no lock) in a conversation this device had already seen sealed.
    public var unsealed: Bool?
    /// Its link preview's tags, as the sender built them (SPEC 19.69): inside the rumor, so as
    /// private as the message; the picture encrypted like a file of a direct message.
    public var previewTags: [Tag]?
    /// Kind 15: the file it carries (nil with `unreadable`: a tag missing or malformed).
    public var file: DmFile?
    public var unreadable: Bool?
    /// An outside conversation (docs/outside-messages.md §3): the id their client knows it by (an
    /// answer's `e`), and how it came or goes: "nip17" | "nip04".
    public var outsideId: String?
    public var outside: String?
    /// Several files and a caption sent together (16 hex).
    public var group: String?
    /// A reply in the thread of this rumor id (["e", root, "", "root"], one-shape.md §3).
    public var root: String?
    /// A large e-mail kept on the file server: fetched and opened on this device when it is shown.
    public var large: LargeMail?
    /// Format 3: the device that sealed it (MSG-106: in Notes, a receipt from that device never counts).
    public var device: String?
    /// Refused by an older build and taken at the second look (§28): never unread, never announced.
    public var late: Bool?

    public var id: String { rid }

    public struct AttachmentInfo: Codable, Hashable, Sendable { public let name: String; public let type: String; public let size: Int }

    public init(rid: String, conv: String, from: String, mine: Bool, at: Int, kind: Int, text: String) {
        self.rid = rid
        self.conv = conv
        self.from = from
        self.mine = mine
        self.at = at
        self.kind = kind
        self.text = text
    }
}

public struct DeliveryReport: Codable, Hashable, Sendable {
    public var status: String // delivered | failed | delayed | queued | unconfirmed
    public var details: String
    /// When the relay accepted the event carrying it (this phone's clock, seconds; MSG-82).
    public var sentAt: Int?
    /// The belfry's 7679: its created_at, and when this phone first had it.
    public var reportAt: Int?
    public var seenAt: Int?
    /// The belfry's opened reports (8577, docs/receipts.md §4): address (lower case) → opened_at.
    public var opened: [String: Int]?

    public init(status: String, details: String, sentAt: Int? = nil, reportAt: Int? = nil, seenAt: Int? = nil) {
        self.status = status; self.details = details; self.sentAt = sentAt; self.reportAt = reportAt; self.seenAt = seenAt
    }

    /// OLD moved to STATUS / DETAILS, its times kept.
    public static func next(_ old: DeliveryReport?, _ status: String, _ details: String) -> DeliveryReport {
        var r = old ?? DeliveryReport(status: status, details: details)
        r.status = status; r.details = details
        return r
    }

    /// "accepted 08:27:05 · written 08:27:09 (+4 s) · seen 08:28:40 (+95 s)": where a wait was.
    public static func times(_ r: DeliveryReport, zone: TimeZone = .current) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = zone; f.dateFormat = "HH:mm:ss"
        func t(_ s: Int) -> String { f.string(from: Date(timeIntervalSince1970: TimeInterval(s))) }
        var parts = [String]()
        if let a = r.sentAt { parts.append("accepted " + t(a)) }
        if let w = r.reportAt { parts.append("written " + t(w) + (r.sentAt.map { " (+\(w - $0) s)" } ?? "")) }
        if let s = r.seenAt { parts.append("seen " + t(s) + (r.sentAt.map { " (+\(s - $0) s)" } ?? "")) }
        return parts.isEmpty ? "no times" : parts.joined(separator: " · ")
    }
}

public enum DmReader {
    /// A rumor as a Dm (SPEC 10). KNOWN: mails already placed (for thread assignment).
    /// BELFRYKEY + TRUSTED (opened in format 3): an outside copy may be believed (Outside.read).
    public static func dm(from rumor: NostrEvent, me: String, bridge: String?, known: [(messageId: String?, conv: String)],
                          belfryKey: String? = nil, trusted: Bool = false) -> Dm? {
        let mine = rumor.pubkey == me
        switch Outside.read(rumor, me: me, belfryKey: belfryKey, trusted: trusted) {
        case .forged: return nil
        case .conv(let c, let mineOut):
            var d = Dm(rid: rumor.id, conv: c, from: mineOut ? me : Outside.key(c), mine: mineOut, at: rumor.createdAt, kind: 14, text: rumor.content)
            d.outside = rumor.tag("outside") == "nip04" ? "nip04" : "nip17"
            if !mineOut { d.outsideId = rumor.tag("outside-id") }
            return d
        case .none: break
        }
        if rumor.kind == 14 || rumor.kind == DmFiles.kind {
            let conv = MailThreads.nostrConv(author: rumor.pubkey, pTags: rumor.tagValues("p"), me: me)
            var d = Dm(rid: rumor.id, conv: conv, from: rumor.pubkey, mine: mine, at: rumor.createdAt, kind: rumor.kind, text: rumor.content)
            d.group = DmFiles.hex(rumor.tag("group"), bytes: 8)
            // a thread reply's e: on a 14, and on a 15 sent in a thread (the lead, 2026-12-14)
            d.root = DmThreads.root(rumor.tags)
            if rumor.kind == 14 {
                let pt = LinkPreviews.wireTags(rumor.tags)
                if !pt.isEmpty { d.previewTags = pt }
            }
            if rumor.kind == DmFiles.kind {
                if let f = DmFiles.parse(tags: rumor.tags, content: rumor.content) { d.file = f; d.text = DmFiles.lastLine([f]) }
                else { d.unreadable = true; d.text = DmFiles.unreadable }
            }
            return d
        }
        guard rumor.kind == 1301 else { return nil }
        // my answer as a shared inbox (an `e` to its card): its card shows in the channel; my own
        // copy of it (format 3 sends me one, §10) is not filed among my mail (as the web)
        if mine, rumor.tag("e") != nil { return nil }
        var address: String?
        if mine, let to = rumor.tag("rcpt-to") { address = to.lowercased() }
        else if let from = rumor.tag("mail-from"), rumor.pubkey == bridge { address = from.lowercased() }
        let bridged = rumor.pubkey == bridge && rumor.tag("mail-from") != nil
        var d = Dm(rid: rumor.id, conv: address.map { "m:" + $0 } ?? MailThreads.nostrConv(author: rumor.pubkey, pTags: rumor.tagValues("p"), me: me),
                   from: bridged ? rumor.tag("mail-from")!.lowercased() : rumor.pubkey, mine: mine, at: rumor.createdAt, kind: 1301, text: "")
        d.emailId = rumor.tag("email-id")
        d.subject = rumor.tag("subject")
        d.verified = bridged ? rumor.tag("belfry-auth") == "pass" : true
        let raw = rumor.content
        if raw.isEmpty, rumor.tag("x") != nil {
            d.large = LargeMail(tags: rumor.tags)
            d.text = "(This e-mail is stored on the file server.)"
        } else {
            d.raw = raw
            let m = MIME.parse(raw)
            if !m.subject.isEmpty { d.subject = m.subject }
            d.text = m.text
            let name = MIME.address(m.from).name
            d.fromName = name.isEmpty ? nil : name
            d.messageId = m.headers["message-id"]
            d.references = m.headers["references"]
            d.attachments = m.attachments.map { Dm.AttachmentInfo(name: $0.name, type: $0.type, size: $0.data.count) }
            if let a = address {
                d.conv = MailThreads.place(address: a, subject: d.subject, inReplyTo: m.headers["in-reply-to"], references: d.references, known: known)
            }
            return d
        }
        if let a = address { d.conv = MailThreads.thread(address: a, subject: d.subject) }
        return d
    }
}
