import Foundation

// The outbox (SPEC 5): saved first, published in order per relay, classified errors.
// The pass logic is pure (OutboxPass) so it is tested against vectors/outbox.json; the app's
// SyncEngine runs it with real relays.

public struct Attachment: Codable, Hashable, Sendable {
    public var file: String // a file name in the app's attachments folder
    public var name: String
    public var mime: String
    public var size: Int
    public var width: Int?
    public var height: Int?
    /// A private group's file: the key and nonce it is encrypted under (hex), made once before the
    /// first upload and kept, so a retry sends the same bytes to the same address and the message
    /// keeps its id (a lost OK never shows it twice). No more secret than the file beside it.
    public var key: String?
    public var nonce: String?

    public init(file: String, name: String, mime: String, size: Int, width: Int? = nil, height: Int? = nil) {
        self.file = file
        self.name = name
        self.mime = mime
        self.size = size
        self.width = width
        self.height = height
    }
}

/// A call to the belfry's HTTP API waiting in the outbox (SPEC 19.37). Its NIP-98 header is
/// signed when it is sent, never when it is queued.
public struct HttpCall: Codable, Hashable, Sendable {
    public var method: String
    public var url: String
    /// The JSON body as text.
    public var body: String

    public init(method: String = "POST", url: String, json: [String: Any]) {
        self.method = method
        self.url = url
        let data = (try? JSONSerialization.data(withJSONObject: json, options: [.sortedKeys])) ?? Data("{}".utf8)
        self.body = String(decoding: data, as: UTF8.self)
    }

    public var json: [String: Any] {
        (try? JSONSerialization.jsonObject(with: Data(body.utf8))) as? [String: Any] ?? [:]
    }

    /// docs/retries.md (SRV-69): the same `client_id` on every try makes the tries one call.
    /// Only on writes (a path that also reads would give the same reading back for a day).
    public func withClientId(_ id: String) -> HttpCall {
        guard HttpCall.isClientId(id) else { return self }
        var j = json
        if j["client_id"] == nil { j["client_id"] = id }
        return HttpCall(method: method, url: url, json: j)
    }

    /// 8–64 characters of A-Z a-z 0-9 -.
    public static func isClientId(_ s: String) -> Bool {
        (8...64).contains(s.count) && s.unicodeScalars.allSatisfy { ($0.value < 128) && (CharacterSet.alphanumerics.contains($0) || $0 == "-") }
    }

    /// A call that sets something to a state (a vouch, a channel's settings, a role in a
    /// group): past the belfry's 24 h memory of its `client_id`, a late try could undo a newer
    /// change, so it is dropped instead of sent (docs/retries.md).
    public var setsState: Bool {
        let path = URL(string: url)?.path ?? ""
        if path.hasSuffix("/applications") { return json["vouch"] != nil }
        return path.hasSuffix("/group-meta") || path.hasSuffix("/group-roles")
    }

    /// How long the belfry keeps a call's first answer.
    public static let replayWindow = 24 * 3600

    /// What an answer means for the outbox: nil = done; else an error message for
    /// `Outbox.classify`: 401 / 408 / 429 / 5xx / no answer are tried again, any other 4xx fails
    /// for good with its `error` code.
    public static func outcome(status: Int, body: Data) -> String? {
        if (200..<300).contains(status) { return nil }
        let code = ((try? JSONSerialization.jsonObject(with: body)) as? [String: Any])?["error"] as? String ?? ""
        if status == 0 || status >= 500 || [401, 408, 429].contains(status) { return "timeout: http \(status)" }
        return "error: http \(status)" + (code.isEmpty ? "" : " " + code)
    }

    /// OUTCOME for this call: a decision on a request (Decisions) is also done when the request
    /// was decided already (409 decided: SRV-67, the opposite decision while the first works) or
    /// is gone (404 not_found).
    public func outcome(status: Int, body: Data) -> String? {
        if Decisions.isDecision(self), status == 409 || status == 404 {
            let code = ((try? JSONSerialization.jsonObject(with: body)) as? [String: Any])?["error"] as? String ?? ""
            if (status == 409 && code == "decided") || (status == 404 && code == "not_found") { return nil }
        }
        return HttpCall.outcome(status: status, body: body)
    }

    /// What a call made at once means for the person (moderation.md): 2xx, also
    /// {"already": true}, is done; 403 = not allowed (nothing changed, say so); anything else,
    /// 503 relay or no answer, = nothing changed, Try again.
    public enum NowResult: Equatable, Sendable { case done, notAllowed, tryAgain }
    public static func now(status: Int) -> NowResult {
        if (200..<300).contains(status) { return .done }
        if status == 403 { return .notAllowed }
        return .tryAgain
    }

    /// The `error` code of a failed call's message ("error: http 403 not_allowed" → not_allowed).
    public static func code(of message: String?) -> String? {
        guard let m = message, let x = Rx("^error: http \\d+ ([a-z_]+)").first(m) else { return nil }
        return x[1]
    }
}

public struct OutboxItem: Codable, Hashable, Sendable, Identifiable {
    public enum Status: String, Codable, Sendable { case queued, failed }

    public var localId: String
    public var target: Target
    public var kind: Int
    public var content: String
    public var tags: [Tag]
    public var createdAt: Int
    public var attachments: [Attachment]
    public var status: Status
    public var tries: Int
    public var error: String?
    /// Signed already (a gift wrap): published as is.
    public var signed: NostrEvent?
    /// The direct message (rumor id) it carries.
    public var dm: String?
    /// Target `api`: the call to make. KIND / TAGS then describe the change it makes (a 9002 for
    /// a channel's settings), shown in the log until it is out, as a queued event is.
    public var http: HttpCall?
    /// Plaintext in `content` that is NIP-44 encrypted to myself at send time (pins, settings,
    /// read state): queued offline without waiting for the remote signer.
    public var encryptToMe: Bool?
    /// An unsigned DM rumor JSON in `content` to NIP-59 gift-wrap to this recipient pubkey at send
    /// time (only after encryption gates allowed old-style NIP-17): survives offline and retries.
    public var wrapTo: String?
    /// A version-1 KEY event (roster 8560, the anchor, a device's name, a request 8562, or a wrap
    /// of 8561 / 8563 / 8564): it leaves only while the format is known to be 1 (`SyncEngine.v1Writes`).
    public var v1key: Bool?
    /// With `wrapTo`: it goes the old way because somebody is taken for a guest (SPEC 19.114), which
    /// the belfry confirms before it leaves. False: for another reason. Nil: queued before 19.114.
    public var asGuest: Bool?
    /// A receipt wrapped the old way for a guest's sake: its rumor (JSON), so that it is judged again
    /// right before it leaves (SPEC 19.116).
    public var oldWay: String?
    /// When the community relay first refused it because this person is not on its list (SPEC 19.119).
    public var notListedAt: Int?
    /// Of what is replaced whole: the JSON it was changed from, "{}" when this phone held none (`Rebase`).
    public var base: String?
    /// Whose newest copy counts (nil: mine alone).
    public var baseAuthors: [String]?
    /// Fields the app only filled in (`Rebase.content`).
    public var baseFills: [String]?
    /// It went out and what the relay has now was not read yet (`Rebase.next`).
    public var sent: Sent?
    public struct Sent: Codable, Hashable, Sendable {
        /// The copy it was put on ("{}": there was none), the signed event's id and date, what the person made
        /// of it (its picture uploaded).
        public var on: String, id: String, at: Int, mine: String
    }

    /// A receipt an earlier version wrapped the old way: nothing says whether it was for a guest's sake,
    /// so it can't be judged before it leaves and is dropped (SPEC 19.116). Never a sealed one (`lb`).
    var uncheckedReceipt: Bool {
        guard let w = signed, w.kind == 1059, target == .main, dm == nil, asGuest == nil else { return false }
        return w.tags.contains(Receipts.outerTag) && !w.tags.contains { $0.first == "lb" }
    }

    public var id: String { localId }

    public init(localId: String = "local-" + Crypto.random(8).hex, target: Target, kind: Int, content: String, tags: [Tag], createdAt: Int,
                attachments: [Attachment] = [], status: Status = .queued, tries: Int = 0, error: String? = nil, signed: NostrEvent? = nil, dm: String? = nil,
                http: HttpCall? = nil, encryptToMe: Bool? = nil, wrapTo: String? = nil, v1key: Bool? = nil, asGuest: Bool? = nil) {
        self.v1key = v1key
        self.asGuest = asGuest
        self.localId = localId
        self.target = target
        self.kind = kind
        self.content = content
        self.tags = tags
        self.createdAt = createdAt
        self.attachments = attachments
        self.status = status
        self.tries = tries
        self.error = error
        self.signed = signed
        self.dm = dm
        self.http = http
        self.encryptToMe = encryptToMe
        self.wrapTo = wrapTo
    }

    /// How it shows in the feed until it is out (pubkey = me).
    public func asEvent(me: String) -> NostrEvent {
        NostrEvent(id: localId, pubkey: me, createdAt: createdAt, kind: kind, tags: tags, content: content)
    }
}

public enum Outbox {
    public enum ErrorClass: String, Sendable { case duplicate, failed, retry }

    static let permanentPrefix = Rx("^(blocked|invalid|restricted|pow|duplicate|error):")
    static let permanentWords = Rx("not allowed|denied|unauthori[sz]ed", [.caseInsensitive])

    public static func classify(_ message: String) -> ErrorClass {
        if message.hasPrefix(waitPrefix) { return .retry }
        // "replaced: have newer event": the community relay's words for the same
        if message.hasPrefix("duplicate:") || message.hasPrefix("replaced:") { return .duplicate }
        if permanentPrefix.test(message) || permanentWords.test(message) || refusedUpload(message) { return .failed }
        return .retry
    }

    // ---- somebody just let in, whom the relay does not know yet (SPEC 19.119) ----

    /// Before the relay's words of a refusal that is tried again.
    static let waitPrefix = "wait: "
    static let notListedRx = Rx("^restricted\\b.*whitelist", [.caseInsensitive])
    public static let notListedWait = 600

    /// What the outbox makes of the relay's refusal WHY of ITEM: "not on the whitelist", said by the community
    /// relay, is tried again for ten minutes from the first time it said so of ITEM. Any other is what it was.
    static func refusal(_ why: String, of item: OutboxItem, now: Int) -> String {
        guard item.target == .main, now - (item.notListedAt ?? now) < notListedWait, notListedRx.test(why) else { return why }
        return waitPrefix + why
    }
    static func waitsToBeListed(_ error: String?) -> Bool { error?.hasPrefix(waitPrefix) == true }

    static let refusedUploadRx = Rx("^upload failed \\((4\\d\\d)")
    static let uploadMayPass: Set<String> = ["401", "408", "429"]

    /// A file the storage refuses (4xx but 401 / 408 / 429) fails its message for good (SPEC 19.17).
    static func refusedUpload(_ message: String) -> Bool {
        guard let code = refusedUploadRx.first(message)?[1] else { return false }
        return !uploadMayPass.contains(code)
    }

    /// created_at strictly increasing per client.
    public static func nextCreatedAt(last: Int, now: Int = .now) -> Int { max(last + 1, now) }
}

public enum SendOutcome: Sendable {
    case ok(NostrEvent?)
    case error(String)
}

public struct PassResult: Sendable {
    public var attempted: [String] = []
    public var sent: [(item: OutboxItem, event: NostrEvent?)] = []
    public var failed: [OutboxItem] = []
    public var items: [OutboxItem] = []
    /// Relays with an item left to try again (it failed for now, or waited behind one that did):
    /// when not empty, run again soon (1, 2, 4… s), not at once.
    public var stalled: Set<Target> = []
}

public enum OutboxPass {
    /// Which items keep their order among themselves (SPEC 19.50): a direct message's wraps by
    /// whom they go to, a group's events and API calls by the group (`h`), anything else by its
    /// kind (and `d`). A retrying item holds back only its own lane, so a message never waits
    /// behind a read marker or a settings call.
    public static func lane(_ item: OutboxItem) -> String {
        if let dm = item.dm { return "dm:" + (item.signed?.tag("p") ?? item.wrapTo ?? dm) }
        // a belfry call with no group: its own lane per endpoint and subject (UI-76), so one
        // that waits never holds back another
        if let c = item.http, !item.tags.contains(where: { $0.count >= 2 && $0[0] == "h" }) {
            let j = c.json
            let subject = ["decide", "vouch", "pubkey", "channel", "id"].lazy.compactMap { j[$0].map { "\($0)" } }.first ?? ""
            return "api:" + (URL(string: c.url)?.path ?? c.url) + ":" + subject
        }
        if let h = item.tags.first(where: { $0.count >= 2 && $0[0] == "h" })?[1] { return "h:" + h }
        let d = item.tags.first(where: { $0.count >= 2 && $0[0] == "d" })?[1]
        return "k:\(item.kind)" + (d.map { ":" + $0 } ?? "")
    }

    /// After this many transient failures an item holds back only its own lane, never its whole relay.
    public static let stallsRelayUntil = 3

    /// The signer did not answer: nothing else that needs a signature goes in this pass.
    public static func signerDown(_ message: String) -> Bool { message.hasPrefix("timeout: the signer") }

    /// The relay (or the API) did not answer or is not reachable: its other items would wait the same.
    public static func connectionDown(_ message: String) -> Bool { message.hasPrefix("timeout:") || message == "connection closed" }

    /// One flush pass over ITEMS. SEND signs (unless pre-signed), uploads and publishes one item.
    /// CURRENT reads an item's copy in the store at its turn (shared rule, the lead 2026-12-08,
    /// vectors/outbox.json "replaced or discarded during a pass"): an item gone from the store is
    /// skipped, not attempted; one changed since the pass began is sent as its current copy (its
    /// local id and client_id as stored); one that left the store while it was being sent is not
    /// written back if its send fails. Already sent when it left: it was sent (it can't be taken back).
    /// Items are walked by created_at; failed ones are skipped. After a retryable error (SPEC 5, 19.50):
    /// - the item's lane waits for the rest of the pass (order kept within it);
    /// - a signer that did not answer holds back every item that still needs signing;
    /// - a relay that did not answer holds back its other items, unless the item failed
    ///   `stallsRelayUntil` times already, and never a direct message for another item's sake.
    public static func run(_ items: [OutboxItem],
                           onSent: ((OutboxItem, NostrEvent?) -> Void)? = nil,
                           onUpdate: ((OutboxItem) -> Void)? = nil,
                           current: ((OutboxItem) -> OutboxItem?)? = nil,
                           send: (OutboxItem) async -> SendOutcome) async -> PassResult {
        var box = items
        var r = PassResult()
        var lanes = Set<String>()
        var relayDown = Set<Target>()          // by a direct message: holds back everything on that relay
        var relayDownForOthers = Set<Target>() // by anything else: direct messages still go
        var signerOut = false
        func replace(_ next: OutboxItem) { box = box.map { $0.localId == next.localId ? next : $0 } }
        func kindOrder(_ kind: Int) -> Int {
            switch kind {
            case Enc.key: return 0
            case Enc.msg: return 1
            case Enc.pack: return 2
            case Enc.answer: return 3
            default: return 1
            }
        }
        for first in items.sorted(by: {
            if $0.createdAt != $1.createdAt { return $0.createdAt < $1.createdAt }
            let ka = kindOrder($0.kind), kb = kindOrder($1.kind)
            if ka != kb { return ka < kb }
            return $0.localId < $1.localId
        }) {
            var item = first
            if let current {
                guard let now = current(first) else { box.removeAll { $0.localId == first.localId }; continue }
                item = now
                replace(now)
            }
            if item.status == .failed { continue }
            let lane = item.target.rawValue + "/" + lane(item)
            let isDm = item.dm != nil
            let held = lanes.contains(lane) || relayDown.contains(item.target) || (!isDm && relayDownForOthers.contains(item.target))
                || (signerOut && item.signed == nil)
            if held { r.stalled.insert(item.target); continue }
            r.attempted.append(item.localId)
            let outcome = await send(item)
            // taken out of the store while it was being sent, and not sent: nothing to write back
            if case .error(let msg) = outcome, Outbox.classify(msg) != .duplicate, let current, current(item) == nil {
                box.removeAll { $0.localId == item.localId }
                // the relay's state still holds back this item's lane for the rest of the pass
                if !msg.hasPrefix("hold:"), Outbox.classify(msg) == .retry { r.stalled.insert(item.target); lanes.insert(lane) }
                continue
            }
            switch outcome {
            case .ok(let ev):
                box.removeAll { $0.localId == item.localId }
                r.sent.append((item, ev))
                onSent?(item, ev)
            case .error(let msg) where msg.hasPrefix("hold:"):
                // this item waits for something of its own (a sealed wrap whose head could not be
                // checked): tried again next time, and the items after it still go
                var next = item
                next.tries += 1
                next.error = msg
                box = box.map { $0.localId == item.localId ? next : $0 }
                onUpdate?(next)
            case .error(let msg):
                switch Outbox.classify(msg) {
                case .duplicate:
                    box.removeAll { $0.localId == item.localId }
                    r.sent.append((item, item.signed))
                    onSent?(item, item.signed)
                case .failed:
                    var next = item
                    next.tries += 1
                    next.status = .failed
                    next.error = msg
                    replace(next)
                    r.failed.append(next)
                    onUpdate?(next)
                case .retry:
                    var next = item
                    next.tries += 1
                    next.error = msg
                    replace(next)
                    onUpdate?(next)
                    r.stalled.insert(item.target)
                    lanes.insert(lane)
                    if signerDown(msg) { signerOut = true }
                    else if connectionDown(msg) && item.tries < stallsRelayUntil {
                        if isDm { relayDown.insert(item.target) } else { relayDownForOthers.insert(item.target) }
                    }
                }
            }
        }
        r.items = box
        return r
    }
}

// ---- receipts in the outbox (docs/receipts.md §2 "a failure is silent", §3 the same) --------------

public extension OutboxItem {
    /// A receipt on its way: my 38576, a private group's 8576 before it is wrapped, or a signed
    /// copy tagged ["receipt", "1"] (a 1059 wrap, an 8572).
    /// A version-1 key event: marked when queued, or (queued by an earlier build) known by its kind.
    /// A wrap queued by an earlier build cannot be told from a message's: it is left alone.
    var isV1Key: Bool {
        if v1key == true { return true }
        guard signed != nil else { return false }
        if kind == SealedKind.roster || kind == SealedKind.request { return true }
        let d = tags.first { $0.first == "d" }.flatMap { $0.count > 1 ? $0[1] : nil } ?? ""
        return kind == 30078 && d == SealedKind.anchorD
    }
    var isReceipt: Bool {
        kind == Receipts.groupKind || kind == Receipts.privateKind || (signed?.tags ?? tags).contains(Receipts.outerTag)
    }
    /// A receipt is tried this often (waiting counts), then forgotten.
    static let receiptTries = 20
    /// Refused, or out of tries: it leaves the outbox without a word (no mark, no Why, no count).
    var receiptGivesUp: Bool { isReceipt && (status == .failed || tries >= OutboxItem.receiptTries) }
}

public extension Array where Element == OutboxItem {
    /// What a count or a list of things waiting shows: never a receipt.
    var shown: [OutboxItem] { filter { !$0.isReceipt } }
}
