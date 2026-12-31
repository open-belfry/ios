import Foundation

// Direct messages and e-mail (SPEC 10): unwraps gift wraps as they arrive, keeps the decrypted
// messages on this device (Database kv), sends NIP-17 messages and Nostr Mail through the outbox,
// follows delivery reports. From src/core/dm.ts.

public struct DmThread: Hashable, Sendable, Identifiable {
    public let conv: String
    public let last: Dm
    public let unread: Int
    public let count: Int
    public var id: String { conv }
}

public final class DirectMessages: @unchecked Sendable {
    let engine: SyncEngine
    let db: Database
    let lock = NSLock()
    var items = [String: Dm]()
    private var seen = Set<String>()
    /// Personal to-dos (CH-102, encrypted.md §30): their rumors from Notes to myself, by id (JSON).
    private var personal = [String: String]()
    /// Mine still on their way (shown with the clock).
    private var personalPending = Set<String>()
    /// Notes copies opened again once (§30) for the personal to-dos an older build dropped: only
    /// their to-do rumors are taken, nothing else of them acts twice.
    private var rereadIds = Set<String>()
    /// Copies of the last 30 days judged once more (§28, 2026-12-25): what an older build refused
    /// because its author's lists here were behind. What it did take is not taken twice, what comes
    /// back is never unread (ONB-83). Kept: one of them may wait for a list over a restart.
    private var secondLook = Set<String>()
    private var read = [String: Int]()
    var reports = [String: DeliveryReport]()
    /// Reactions to direct messages (SPEC 19.50): never messages, never unread.
    private var reactions = DmReactions()
    private var busy = false
    private var processAgain = false
    public var myAddress: String?
    /// Sealed conversations (docs/sealed.md): set by the app for a member's session. From that
    /// moment every queued wrap is checked before it leaves (also the ones a restart found queued).
    /// Format 3 (docs/encrypted.md): the encryption engine of this device, when it runs.
    public var enc: EncEngine?

    public var sealed: SealedEngine? {
        didSet { sealed?.holdRumor = { [weak self] r in self?.hold(r) } }
    }
    /// The one line a person sees when a send is refused because this device can't tell how to
    /// lock it (board messages/encryption-held): never a technical reason.
    public static let cantCheck = "Can't send yet: this device can't reach the belfry to check how to lock it."

    /// This session can seal (a member's own, not the demo, not a guest reading): set by the app
    /// when the session opens, BEFORE the engine starts. Until the sealed engine is attached, no
    /// queued gift wrap leaves: the first flush of a launch must not send one unchecked.
    public var sealedExpected = false
    private var flushingHeld = false
    /// How long a first note waits for my chain to be made and anchored.
    public var notesWait = 12.0
    /// Wraps kept because this device has no secret for their letterbox (the banner).
    public private(set) var lockedWraps = 0
    /// Sealed wraps kept for a letterbox this device does not know yet (my chain was not read, or
    /// not far enough): "Checking your devices…" in Messages.
    public private(set) var unknownWraps = 0
    /// The rumors of sealed wraps still in the outbox (to seal them again if a head changes).
    private var queued = [String: NostrEvent]()
    /// Old-style reactions and take-backs whose message is not on the device yet: the opened
    /// rumor, kept with the conversation data (`dm-waiting-reactions`) for at most 30 days.
    struct Waiting: Codable { var json: String; var at: Int; var device: String? = nil }
    private var waitingReactions = [String: Waiting]()
    /// Receipts (8576, receipts.md §3) opened in this pass: placed once the pass has taken its messages.
    private var receiptRumors = [NostrEvent]()
    /// MSG-105: arrivals already said to be kept (one line each), held sends since when.
    private var keptNoted = Set<String>()
    private var heldSince = [String: Date]()
    /// The keys-and-lists stamp each held message was last tried with (tried again when it moves).
    private var heldStamp = [String: String]()
    /// Notes' receipts this pass opened, with the device that sealed each (MSG-106).
    private var noteReceipts = [(rumor: NostrEvent, device: String)]()
    /// Early 8576 receipts whose conversation's messages haven't arrived yet (kept up to 30 days / 500 entries).
    private var waitingReceipts = [String: Waiting]()

    /// The conversation of the message a reaction (or the reaction a take-back) points at, as
    /// this device holds it. Call with the lock held.
    private func targetConv(_ rumor: NostrEvent) -> String? {
        let es = rumor.tagValues("e")
        let message = rumor.kind == 7 ? es.last : es.compactMap { reactions.reactions[$0]?.target }.first
        return message.flatMap { items[$0]?.conv }
    }

    /// An old-style reaction or take-back whose conversation is known (or a session that never
    /// seals): ignored only when it is dated after this device first saw that conversation
    /// sealed. Call with the lock held.
    private func settle(_ rumor: NostrEvent) {
        let conv = targetConv(rumor) ?? MailThreads.nostrConv(author: rumor.pubkey, pTags: rumor.tagValues("p"), me: me)
        let since = sealed?.sealedSince(conv)
        if since.map({ rumor.createdAt < $0 }) ?? true { reactions.apply(rumor) }
    }

    /// The waiting ones whose message has come are decided; those older than 30 days are dropped.
    /// Call with the lock held; true when something changed.
    private func settleWaiting() -> Bool {
        guard !waitingReactions.isEmpty else { return false }
        var changed = false
        // reactions first: a take-back finds its conversation through the reaction it removes
        for (id, w) in waitingReactions.sorted(by: { $0.value.at < $1.value.at }) {
            guard let r = NostrEvent.from(json: w.json) else { waitingReactions[id] = nil; changed = true; continue }
            if targetConv(r) != nil { settle(r); waitingReactions[id] = nil; changed = true }
            else if Int.now - w.at > 30 * 86400 { waitingReactions[id] = nil; changed = true }
        }
        return changed
    }

    /// Reactions that came with a shared history (their take-backs may remove only these).
    private var sharedReactions = Set<String>()
    public private(set) var bridge: String?
    public var onChange: (() -> Void)?
    /// Outside messages (docs/outside-messages.md): shown only while the belfry has them on and I
    /// am a member (never a guest or an agent); what I decided per person (belfry:settings).
    /// Set through `setOutside`; read with the lock held.
    var outsideOn = false
    var outsidePeople = OutsidePeople()

    /// A channel's answers by e-mail: their rumor's id → e-mail id (their reports are followed).
    var channelMail = [String: String]()
    /// Cached file queue (loaded lazily from SQLite).
    var fileQueueCache: [String: QueuedFile]?

    // ---- MSG-82: messages an earlier version left without a send job --------------------------------

    public static let noCopy = "This phone kept nothing it can send: it was written on an earlier version of the app. Copy the text and send it again."
    public static let earlierVersion = "Not sent yet: it was written on an earlier version of the app. Try again sends it."

    /// Messages of mine still pending or failed with nothing on this phone to send them: an e-mail
    /// whose text was kept is shown failed with Try again (which makes it again); anything else is
    /// shown failed with the reason. Never "Sending…" for something nobody sends.
    func adoptOrphans() {
        let jobs = Set(engine.outboxItems().compactMap(\.dm))
        var changed = false
        lock.lock()
        for (rid, d) in items where d.mine && d.sharedBy == nil && d.held != true && (d.pending == true || d.failed != nil) && !jobs.contains(rid) {
            guard d.rumor == nil, queued[rid] == nil, d.kind == 14 || d.kind == 1301 else { continue }
            let canMake = d.kind == 1301 && !(d.raw ?? "").isEmpty
            let why = canMake ? DirectMessages.earlierVersion : DirectMessages.noCopy
            if d.failed == why && d.pending != true { continue }
            items[rid]?.pending = false
            items[rid]?.failed = why
            if let e = d.emailId, reports[e]?.status != "delivered" { reports[e] = DeliveryReport.next(reports[e], "failed", why) }
            changed = true
        }
        lock.unlock()
        if changed {
            lock.lock(); let list = Array(items.values), rp = reports; lock.unlock()
            db.set("dm-items", list); db.set("dm-reports", rp)
        }
    }

    /// An e-mail of mine kept by an earlier version without its rumor (0.8 kept only the text and
    /// made no send job on format 3): its rumor made again from the MIME it kept, filed under the
    /// new rumor's id (my own copy coming back finds it). Nil when there is nothing to make.
    func rebuildMail(_ d: Dm) -> Dm? {
        guard d.kind == 1301, d.mine, d.rumor == nil, let raw = d.raw, !raw.isEmpty, let b = bridge else { return nil }
        let m = MIME.parse(raw)
        let from = MIME.address(m.from).address.lowercased()
        let to = MailThreads.address(d.conv)
        guard !from.isEmpty, !to.isEmpty else { return nil }
        let emailId = d.emailId ?? UUID().uuidString.lowercased()
        let subj = d.subject ?? (m.subject.isEmpty ? "(no subject)" : m.subject)
        let rumor = GiftWrap.rumor(kind: 1301, pubkey: me, tags: [["email-id", emailId], ["mail-from", from], ["rcpt-to", to], ["subject", subj]] + mailPeople(b) + receiptsTags,
                                   content: raw, createdAt: d.at)
        var n = d
        n.rid = rumor.id
        n.rumor = Sealed.json(rumor)
        n.emailId = emailId
        n.subject = subj
        if n.failed == nil { n.failed = DirectMessages.earlierVersion }
        lock.lock()
        items[d.rid] = nil
        items[rumor.id] = n
        lock.unlock()
        engine.trace.note("e-mail · made again from the text an earlier version kept")
        save()
        return n
    }

    /// How many times it was tried: the first send and every Try again (MSG-82), or the outbox's
    /// count when that is higher (its own retries).
    public func tries(_ rid: String) -> Int {
        let mine = lock.withLock { items[rid]?.tries ?? 0 }
        return max(mine, engine.outboxItems().filter { $0.dm == rid }.map(\.tries).max() ?? 0)
    }

    public init(engine: SyncEngine) {
        self.engine = engine
        self.db = engine.db
        for d in db.get("dm-items", as: [Dm].self) ?? [] { items[d.rid] = d }
        seen = Set(db.get("dm-seen", as: [String].self) ?? [])
        secondLook = Set(db.get("dm-second-look-ids", as: [String].self) ?? [])
        personal = db.get("dm-personal", as: [String: String].self) ?? [:]
        read = db.get("dm-read", as: [String: Int].self) ?? [:]
        reports = db.get("dm-reports", as: [String: DeliveryReport].self) ?? [:]
        bridge = db.get("dm-bridge", as: String.self)
        reactions = db.get("dm-reactions", as: DmReactions.self) ?? DmReactions()
        for (rid, json) in db.get("dm-queued", as: [String: String].self) ?? [:] { if let r = NostrEvent.from(json: json) { queued[rid] = r } }
        waitingReactions = db.get("dm-waiting-reactions", as: [String: Waiting].self) ?? [:]
        waitingReceipts = db.get("dm-waiting-receipts", as: [String: Waiting].self) ?? [:]
        channelMail = db.get("dm-channel-mail", as: [String: String].self) ?? [:]
        anew = db.get("dm-anew", as: [String: String].self) ?? [:]
        refileOutside()
        adoptOrphans()
        // from the first moment: every queued wrap is looked at before it leaves
        engine.reseal = { [weak self] item in try await self?.reseal(item) }
        engine.wrapDm = { [weak self] item, rumor, to in try await self?.wrapQueued(item, rumor: rumor, to: to) }
        engine.mayLeave = { [weak self] item, rumor in
            guard let self else { throw BelfryError.relay(DirectMessages.guestUnknown) }
            if item.oldWay == nil { try await self.confirmGuest(item, rumor) } else { try await self.confirmReceipt(item, rumor) }
        }
    }

    var me: String { engine.me }

    func save() {
        lock.lock()
        let list = Array(items.values), s = Array(seen), rp = reports, rx = reactions, wr = waitingReactions, wrc = waitingReceipts, pt = personal
        lock.unlock()
        let enc = JSONEncoder()
        var pairs = [(String, Data)]()
        if let d = try? enc.encode(pt) { pairs.append(("dm-personal", d)) }
        if let d = try? enc.encode(wr) { pairs.append(("dm-waiting-reactions", d)) }
        if let d = try? enc.encode(wrc) { pairs.append(("dm-waiting-receipts", d)) }
        if let d = try? enc.encode(rx) { pairs.append(("dm-reactions", d)) }
        if let d = try? enc.encode(list) { pairs.append(("dm-items", d)) }
        if let d = try? enc.encode(s) { pairs.append(("dm-seen", d)) }
        if let d = try? enc.encode(rp) { pairs.append(("dm-reports", d)) }
        db.setBatch(pairs)
        onChange?()
    }

    /// The mail bridge key (`_smtp@<domain>`), cached.
    public func loadBridge() async {
        if engine.localOnly { return }
        if let k = await Discovery.nip05(name: "_smtp", domain: engine.config.domain) {
            bridge = k
            db.set("dm-bridge", k)
        }
    }

    // ---- reading ----------------------------------------------------------------------------------

    /// Unwraps every gift wrap (and kind 4) not read yet, newest first. Re-runs if new events
    /// arrived while a pass was already in progress, and processes fast local-crypto events
    /// (format-3 8572 and v1 sealed 1059) before slow remote-signer NIP-17/kind-4 unwraps.
    public func process() async {
        lock.lock()
        if busy { processAgain = true; lock.unlock(); return }
        busy = true
        lock.unlock()
        defer { lock.lock(); busy = false; processAgain = false; lock.unlock() }
        while true {
            lock.lock(); processAgain = false; lock.unlock()
            await processPass()
            lock.lock()
            let more = processAgain
            if !more { busy = false }
            lock.unlock()
            if !more { return }
        }
    }

    private func processPass() async {
        rejudgeClear()
        let snap = engine.snapshot()
        lock.lock()
        // §30: once, every format 3 copy to me (an 8572 with my p and no h) that an older build marked
        // seen is opened again, for its to-dos only (local crypto, no signer; nothing else is taken).
        // Picked by p: an 8572 is signed by a one-time key, so the first pass ("dm-personal-reread",
        // in build 29956275), which picked by pubkey, opened none; a new key so its spent flag
        // doesn't block this one.
        // CH-103: its own key again (the build with "dm-todos-reread" took only personal to-dos)
        if db.get("dm-convtodos-reread", as: Int.self) == nil {
            let again = Set(snap.filter { $0.kind == Enc.msg && $0.hasTag("p", me) && $0.tag("h") == nil && seen.contains($0.id) }.map(\.id))
            seen.subtract(again)
            rereadIds = again
            db.set("dm-convtodos-reread", 1)
        }
        // §28: once, and only when the encryption runs (else this pass opens none of them)
        var looking = false
        if enc != nil, db.get("dm-second-look", as: Int.self) == nil {
            let since = Int(Date().timeIntervalSince1970) - 30 * 86_400
            secondLook = Set(snap.filter { $0.kind == Enc.msg && $0.createdAt >= since && $0.hasTag("p", me) && $0.tag("h") == nil && (seen.contains($0.id) || rereadIds.contains($0.id)) }.map(\.id))
            seen.subtract(secondLook)
            looking = true
        }
        let unseen = snap.filter { e in
            !seen.contains(e.id) &&
                ((e.kind == 1059 && e.tags.contains { $0.first == "p" && $0.count > 1 && $0[1] == me }) || e.kind == 4 || (e.kind == Enc.msg && e.hasTag("p", me)))
        }
        lock.unlock()
        // written as not seen first: one that still waits for a list is waited for after a restart too
        if looking { db.set("dm-second-look-ids", Array(lock.withLock { secondLook })); save(); db.set("dm-second-look", 1) }
        let filtered = unseen.filter { engine.pending($0.id) == nil }
        // local-crypto events (format 3 and v1 sealed) first so remote-signer NIP-17 unwraps never delay live DMs or receipts
        let localFirst = filtered.filter { $0.kind == Enc.msg || ($0.kind == 1059 && Sealed.lb(of: $0) != nil) }.sorted { $0.createdAt > $1.createdAt }
        let remoteLater = filtered.filter { $0.kind != Enc.msg && !($0.kind == 1059 && Sealed.lb(of: $0) != nil) }.sorted { $0.createdAt > $1.createdAt }
        let todo = localFirst + remoteLater
        var changed = false
        var done = 0
        var locked = 0
        var unknown = 0
        for e in todo {
            // format 3: opened on this device with the conversation key; kept while its key or the
            // author's lists aren't here (never marked seen on that, §6)
            if e.kind == Enc.msg {
                guard let enc else { continue }
                switch await enc.open(e) {
                case .keep(let unreadable, let why):
                    if unreadable && !Enc.silent(e) { locked += 1 }
                    if engine.arrived(e.id) != nil, lock.withLock({ keptNoted.insert(e.id).inserted }) { engine.arrivals.note("kept \(e.kind) · \(why)") }
                    continue
                case .drop: break
                case .rumor(let r, _, let device):
                    // looked at again (§28): taken before = nothing more to do; refused before = taken now, below
                    // (written on this phone and not here: discarded, it stays so)
                    let again = lock.withLock { secondLook.contains(e.id) }
                    if again, lock.withLock({ items[r.id] != nil }) || (r.pubkey == me && device == enc.devicePub && !PersonalTodos.kinds.contains(r.kind)) {
                        lock.lock(); seen.insert(e.id); rereadIds.remove(e.id); lock.unlock()
                        changed = true
                        continue
                    }
                    if lock.withLock({ rereadIds.remove(e.id) != nil }), !again {
                        // read again only for a to-do (§30, §30b)
                        if PersonalTodos.kinds.contains(r.kind) { _ = take(r, sharedBy: nil, trusted: true, device: device) }
                        lock.lock(); seen.insert(e.id); lock.unlock()
                        changed = true
                        continue
                    }
                    if let got = engine.arrived(e.id) {
                        let now = Date()
                        engine.arrivals.note("shown \(e.kind)→\(r.kind) · made \(SyncEngine.clock(e.createdAt)) · after \(SendTrace.secs(now.timeIntervalSince1970 - Double(e.createdAt))) (\(SendTrace.secs(now.timeIntervalSince(got))) after arrival)")
                    }
                    if let landed = take(r, sharedBy: nil, trusted: true, device: device), !again { onMessage?(landed.conv, landed.from) }
                    if again { lock.withLock { items[r.id]?.late = true } }
                }
                lock.lock(); seen.insert(e.id); lock.unlock()
                changed = true
                continue
            }
            // a sealed wrap opens on this device, never through the signer; one that can't be
            // opened yet (no key here, its author's chain not loaded) is kept and tried again
            if e.kind == 1059, Sealed.lb(of: e) != nil {
                guard let s = sealed else { continue }
                // kept for an author whose chain did not accept it: opened again only when a chain changed
                if !s.worthTrying(e) { continue }
                switch s.open(e) {
                case .keep:
                    // the banner: only a wrap to a letterbox of my own chain that this device has no key for
                    if Enc.silent(e) {} else if s.isLocked(e) { locked += 1 } else if s.isUnknown(e) { unknown += 1 }
                    continue
                case .drop: break
                case .rumor(let rumor):
                    if let landed = take(rumor, sharedBy: nil) { onMessage?(landed.conv, landed.from) }
                case .shared(let list, let by): for r in list { _ = take(r, sharedBy: by) }
                }
                lock.lock(); seen.insert(e.id); lock.unlock()
                changed = true
                continue
            }
            do {
                var d: Dm?
                if e.kind == 1059 {
                    if let opened = try await GiftWrap.unwrap(e, signer: engine.signer) {
                        lock.lock()
                        // a receipt the old way (receipts.md §3); in a conversation sealed or
                        // encrypted here it never counts (as a clear reaction, §17.2)
                        if opened.rumor.kind == Receipts.privateKind {
                            let c = MailThreads.nostrConv(author: opened.rumor.pubkey, pTags: opened.rumor.tagValues("p"), me: me)
                            if sealed?.isSealed(c) != true, !clearAfterKey(c, opened.rumor.createdAt) { receiptRumors.append(opened.rumor) }
                        }
                        // a reaction or its taking back: under the bubble, never a message. One that
                        // comes the old way into a conversation already sealed here is ignored.
                        if (opened.rumor.kind == 7 || opened.rumor.kind == 5), clearAfterKey(targetConv(opened.rumor), opened.rumor.createdAt) {
                            // §17.2: a clear reaction or take-back in a conversation encrypted since before it never acts
                        } else if opened.rumor.kind == 7 || opened.rumor.kind == 5 {
                            // decided by the conversation of the message it points at, as this
                            // device holds it; while that message is not here yet, the opened
                            // rumor waits (never a second call to the signer)
                            if sealed != nil, targetConv(opened.rumor) == nil {
                                waitingReactions[opened.rumor.id] = Waiting(json: Sealed.json(opened.rumor), at: Int.now)
                            } else {
                                settle(opened.rumor)
                            }
                        }
                        // a to-do (§30, §30b) that came the old way
                        if PersonalTodos.kinds.contains(opened.rumor.kind), keepTodo(opened.rumor) {
                            personal[opened.rumor.id] = Sealed.json(opened.rumor)
                        }
                        let needsDm = opened.rumor.kind != 7 && opened.rumor.kind != 5 && opened.rumor.kind != Receipts.privateKind
                            && !PersonalTodos.kinds.contains(opened.rumor.kind)
                        let known: [(messageId: String?, conv: String)] = opened.rumor.kind == 1301
                            ? items.values.compactMap { $0.messageId != nil && MailThreads.isMail($0.conv) ? (messageId: $0.messageId, conv: $0.conv) : nil }
                            : []
                        lock.unlock()
                        if needsDm {
                            d = DmReader.dm(from: opened.rumor, me: me, bridge: bridge, known: known)
                        }
                        // the old way, in a conversation already sealed here: marked "not sealed"
                        // (by its date against the time this device first saw the conversation
                        // sealed, never by when it arrived: history read later is history)
                        if let x = d, x.kind == 14 || x.kind == DmFiles.kind, let since = sealed?.sealedSince(x.conv), x.at >= since { d?.unsealed = true }
                        // §17.2 (format 3): clear, in a conversation encrypted before it: "Not encrypted"
                        if let x = d, clearAfterKey(x.conv, x.at) { d?.clear = true }
                    }
                } else if e.pubkey == me || e.hasTag("p", me) {
                    guard let bunker = engine.signer as? BunkerSigner else { continue }
                    let peer = e.pubkey == me ? (e.tag("p") ?? me) : e.pubkey
                    guard isHex64(peer) else {
                        lock.lock(); seen.insert(e.id); lock.unlock()
                        continue
                    }
                    let text: String
                    do {
                        text = try await bunker.nip04Decrypt(peer: peer, payload: e.content)
                    } catch {
                        if DirectMessages.isTransientSignerError(error) { break }
                        text = "(an old-style message this app cannot read)"
                    }
                    d = Dm(rid: e.id, conv: "n:" + peer, from: e.pubkey, mine: e.pubkey == me, at: e.createdAt, kind: 4, text: text)
                    if let since = sealed?.sealedSince("n:" + peer), e.createdAt >= since { d?.unsealed = true }
                    if clearAfterKey("n:" + peer, e.createdAt) { d?.clear = true }
                }
                lock.lock()
                if let d {
                    // the old way never replaces a message this device holds, except my own while
                    // it is still on its way (its copy coming back)
                    if let old = items[d.rid] {
                        if old.rumor == nil, old.sharedBy == nil, old.kind == d.kind, old.conv == d.conv, old.from == d.from {
                            var n = d
                            n.mine = d.mine || old.mine; n.pending = old.pending; n.failed = old.failed; n.unsealed = old.unsealed ?? d.unsealed
                            items[d.rid] = n
                        } else if old.rumor != nil, old.sharedBy == nil, d.kind == 14 || d.kind == DmFiles.kind, old.from == d.from, enc != nil, sealed?.isSealed(d.conv) != true {
                            // here encrypted, and its author sent it unencrypted too (SPEC 19.114)
                            items[d.rid]?.clear = true
                        }
                    } else {
                        items[d.rid] = d
                    }
                }
                seen.insert(e.id)
                done += 1
                lock.unlock()
                // their message ends their typing in that conversation (SPEC 19.66)
                if let d, !d.mine, d.kind == 14 || d.kind == DmFiles.kind { onMessage?(d.conv, d.from) }
                changed = true
                // kept as it goes: a restart never asks the signer again for what was opened
                if done % 20 == 0 { save() }
            } catch {
                if DirectMessages.isTransientSignerError(error) { break } // the signer is away or disconnected: next time
                lock.lock(); seen.insert(e.id); lock.unlock()
                changed = true
            }
        }
        if placeReceipts() { changed = true }
        let outboxDms = Set(engine.outboxItems().compactMap(\.dm))
        lock.lock()
        if settleWaiting() { changed = true }
        let was = lockedWraps
        lockedWraps = locked
        let wasUnknown = unknownWraps
        unknownWraps = unknown
        // a rumor kept for an item that is no longer in the outbox (cancelled, discarded): not kept
        // any longer (two minutes of grace: a send holds its rumor just before it queues its wraps)
        let cutoff = Int.now - 120
        let stale = queued.filter { rid, r in r.createdAt < cutoff && !outboxDms.contains(rid) }.map(\.key)
        for rid in stale { queued[rid] = nil }
        let left = stale.isEmpty ? [String: String]() : queued.mapValues(Sealed.json)
        lock.unlock()
        if !stale.isEmpty { db.set("dm-queued", left) }
        if changed { save() } else if was != locked || wasUnknown != unknown { onChange?() }
    }

    /// Transient signer / transport failures (timeout, dropped socket, offline) should NOT permanently
    /// mark a NIP-17 wrap or NIP-04 message as seen; retry on the next pass instead.
    static func isTransientSignerError(_ error: Error) -> Bool {
        let s = "\(error)".lowercased()
        return s.contains("timeout") || s.contains("connection closed") || s.contains("not connected")
            || s.contains("offline") || s.contains("cancelled") || s.contains("canceled")
            || s.contains("network")
    }

    /// A sealed rumor, opened: a message, a reaction, or (SHAREDBY) a piece of shared history,
    /// which never replaces a message this device already has.
    /// §17.2 (docs/encrypted.md; core clearAfterKey): a clear message dated after its people
    /// conversation's first key (as this device knows it) never counts as encrypted.
    func clearAfterKey(_ conv: String?, _ at: Int) -> Bool {
        guard let conv, conv.hasPrefix("n:"), let enc else { return false }
        let people = Array(Set(MailThreads.peers(conv) + [me]))
        return Enc.clearAfterKey(enc.firstKeyAt(people), at)
    }

    /// Keys arrived: clear messages already here, in a conversation now known encrypted and dated
    /// after its first key, are marked "Not encrypted".
    func rejudgeClear() {
        guard enc != nil else { return }
        lock.lock()
        var changed = false
        for (id, d) in items where d.rumor == nil && d.clear != true && d.kind != 1301 && d.pending != true && clearAfterKey(d.conv, d.at) {
            items[id]?.clear = true
            changed = true
        }
        lock.unlock()
        if changed { save() }
    }

    @discardableResult
    func take(_ rumor: NostrEvent, sharedBy: String?, trusted: Bool = false, device: String? = nil) -> (conv: String, from: String)? {
        lock.lock()
        defer { lock.unlock() }
        // a to-do of a people conversation (§30 personal, §30b any): kept when it passes the
        // conversation's rules (ConvTodos.dropWhy); never a message. Anything else of these kinds is
        // dropped; shared history never counts.
        if PersonalTodos.kinds.contains(rumor.kind) {
            if sharedBy == nil, keepTodo(rumor) {
                personal[rumor.id] = Sealed.json(rumor)
                personalPending.remove(rumor.id)
            }
            return nil
        }
        // a receipt (receipts.md §3): never a message; one that came as shared history proves nothing
        if rumor.kind == Receipts.privateKind {
            if sharedBy == nil {
                // Notes (MSG-106): counted per device, the seal's signer (format 3 only)
                if let device, Receipts.isNoteReceipt(rumor, me: me) { noteReceipts.append((rumor, device)) } else { receiptRumors.append(rumor) }
            }
            return nil
        }
        if rumor.kind == 7 || rumor.kind == 5 {
            // shared history is not proven: its reactions count only on messages that are themselves
            // shared, and its take-backs only for reactions that came the same way; they never
            // touch a real reaction
            guard sharedBy != nil else { reactions.apply(rumor); return nil }
            let targets = rumor.tagValues("e")
            if rumor.kind == 7 {
                guard let t = targets.last, items[t]?.sharedBy != nil else { return nil }
                sharedReactions.insert(rumor.id)
                reactions.apply(rumor)
            } else if !targets.isEmpty, targets.allSatisfy(sharedReactions.contains) {
                reactions.apply(rumor)
            }
            return nil
        }
        if sharedBy != nil, items[rumor.id] != nil { return nil }
        let known: [(messageId: String?, conv: String)] = rumor.kind == 1301
            ? items.values.compactMap { $0.messageId != nil && MailThreads.isMail($0.conv) ? (messageId: $0.messageId, conv: $0.conv) : nil }
            : []
        // outside copies (§3): believed only as format 3 opened here, never as shared history
        guard var d = DmReader.dm(from: rumor, me: me, bridge: bridge, known: known, belfryKey: engine.config.belfryKey, trusted: trusted && sharedBy == nil) else { return nil }
        d.sharedBy = sharedBy
        d.device = device
        if d.kind == 14 || d.kind == DmFiles.kind { d.rumor = Sealed.json(rumor) }
        // it came unencrypted before (SPEC 19.114): one message, and "Not encrypted" stays on it
        if let old = items[d.rid], sharedBy == nil, d.kind == 14 || d.kind == DmFiles.kind {
            let cameClear = trusted && old.rumor == nil && old.sharedBy == nil && old.pending != true && old.failed == nil
            d.clear = old.clear ?? (cameClear ? true : nil)
        }
        if let old = items[d.rid] { d.mine = d.mine || old.mine; d.pending = old.pending; d.failed = old.failed; d.sentAt = old.sentAt ?? d.sentAt; d.tries = old.tries ?? d.tries; d.device = old.device ?? d.device }
        items[d.rid] = d
        if sharedBy == nil, !d.mine, d.kind == 14 || d.kind == DmFiles.kind { return (d.conv, d.from) }
        return nil
    }

    /// The sealed messages of CONV as rumors, oldest first (what Share history sends).
    public func rumors(_ conv: String) -> [NostrEvent] {
        thread(conv).compactMap { d in d.sharedBy == nil ? d.rumor.flatMap(NostrEvent.from(json:)) : nil }
    }

    // ---- to-dos in people conversations (CH-102 §30 personal, CH-103 §30b any) --------------------
    // Stored as their rumors (kv "dm-personal", every conversation's), folded per conversation.

    /// The people of conversation CONV, me included ("n:<me>" = Notes: me alone).
    public func todoPeople(_ conv: String) -> [String] { Array(Set(MailThreads.peers(conv) + [me])).sorted() }

    /// A to-do rumor that counts: I am one of its people and it passes their rules (§30b).
    private func keepTodo(_ r: NostrEvent) -> Bool {
        let people = ConvTodos.people(of: r)
        return people.contains(me) && ConvTodos.dropWhy(r, people: people) == nil
    }

    /// The conversation a kept to-do rumor belongs to.
    private func todoConv(_ r: NostrEvent) -> String { MailThreads.nostrConv(author: r.pubkey, pTags: ConvTodos.people(of: r), me: me) }

    /// The message a private link names, when this device holds it (never an e-mail or one from outside).
    public func message(_ rid: String) -> Dm? {
        guard let d = lock.withLock({ items[rid] }), d.kind == 14 || d.kind == DmFiles.kind, !Outside.isOutside(d.conv) else { return nil }
        return d
    }

    /// The conversation of the to-do a private link names, and the to-do.
    public func todo(_ task: String) -> (conv: String, todo: TodoTask)? {
        guard let r = lock.withLock({ personal[task] }).flatMap(NostrEvent.from(json:)), r.kind == ConvTodos.todo else { return nil }
        let conv = todoConv(r)
        return todos(conv).first { $0.id == task }.map { (conv, $0) }
    }

    /// A private link as this device can show it: who wrote it or what the to-do is, never the
    /// message's words; what isn't here reads the same for everybody (CH-135).
    public func refShown(_ t: RefTarget, _ d: Derive) -> RefShown {
        switch t {
        case .dmMessage(let id):
            guard let m = message(id) else { break }
            let who = m.from == me ? "you" : d.displayName(m.from)
            return RefShown(kind: .message, name: "a message from " + who, title: d.displayName(m.from), line: "Message in a private conversation", open: .dmMessage(id), face: m.from)
        case .dmTodo(let task, let comment):
            guard let x = todo(task)?.todo else { break }
            return RefShown(kind: .todo, name: (x.done ? "☑ " : "☐ ") + d.shownWords(x.title), title: d.shownWords(x.title),
                            line: "To-do in a private conversation · " + d.todoState(x, in: "", working: x.claimed), open: .dmTodo(task: task, comment: comment), done: x.done)
        default: break
        }
        return d.refShown(t)
    }

    /// Conversation CONV's to-dos, in the order they were made (done ones included).
    public func todos(_ conv: String) -> [TodoTask] {
        let (rumors, pending) = lock.withLock { (personal.values.compactMap(NostrEvent.from(json:)), personalPending) }
        return ConvTodos.fold(rumors.filter { todoConv($0) == conv }, people: todoPeople(conv), pending: pending)
    }

    /// Conversation CONV's to-do steps (made, on it, done…) for its feed.
    public func todoSteps(_ conv: String) -> [ConvTodos.Step] {
        let rumors = lock.withLock { personal.values.compactMap(NostrEvent.from(json:)) }
        return ConvTodos.steps(rumors.filter { todoConv($0) == conv }, people: todoPeople(conv))
    }

    /// Every conversation that has a to-do, with its to-dos (Notes to myself included).
    public func allTodos() -> [(conv: String, todos: [TodoTask])] {
        let convs = lock.withLock { Set(personal.values.compactMap(NostrEvent.from(json:)).map(todoConv)) }
        return convs.sorted().map { ($0, todos($0)) }.filter { !$0.1.isEmpty }
    }

    /// My personal to-dos, in the order they were made (done ones included).
    public func personalTodos() -> [TodoTask] { todos(Notes.conv(me)) }

    /// Sends a to-do's rumor to conversation CONV (the same path as its messages: format 3, one
    /// 8572 copy per person; every copy silent but an assignee's, §30b). Shown at once; taken back
    /// when it could not be sent.
    public func sendTodo(_ rumor: NostrEvent, conv: String) async throws {
        try engine.guestMode.check()
        let people = todoPeople(conv)
        guard ConvTodos.dropWhy(rumor, people: people) == nil, rumor.pubkey == me else { throw BelfryError.invalid("Not a to-do of this conversation.") }
        lock.lock(); personal[rumor.id] = Sealed.json(rumor); if !engine.localOnly { personalPending.insert(rumor.id) }; lock.unlock()
        save()
        onChange?()
        if engine.localOnly { return }
        do {
            // never the old way (gift wrap, sealed v1): a to-do goes only in format 3 (the lead,
            // 2026-12-16: a conversation that isn't format 3 offers no To-do)
            guard let enc, await enc.sendFormat() == 3 else { throw EncEngine.Held.format }
            try await deliver(rumor, to: people.filter { $0 != me }, conv: conv, silentFor: { ConvTodos.silentCopy(rumor, recipient: $0) })
        } catch {
            lock.lock(); personal[rumor.id] = nil; personalPending.remove(rumor.id); lock.unlock()
            save()
            onChange?()
            throw error
        }
    }

    /// Sends a personal to-do's rumor into Notes to myself.
    public func sendPersonal(_ rumor: NostrEvent) async throws { try await sendTodo(rumor, conv: Notes.conv(me)) }

    /// The rumor's time for a new to-do step: after every step of the same to-do.
    public func todoAt(after task: String?) -> Int { personalAt(after: task) }

    /// The rumor's time for a new personal to-do step: after every step of the same to-do.
    public func personalAt(after task: String?) -> Int {
        let last = lock.withLock { () -> Int in
            guard let task else { return 0 }
            return personal.values.compactMap(NostrEvent.from(json:)).filter { $0.id == task || $0.tag("e") == task }.map(\.createdAt).max() ?? 0
        }
        return max(Int(Date().timeIntervalSince1970), last + 1)
    }

    // ---- views ------------------------------------------------------------------------------------

    public func threads() -> [DmThread] {
        let r = lock.withLock { requestConvs() }
        return allThreads().filter { !r.contains($0.conv) }
    }

    /// Message requests (MSG-99), newest first.
    public func requests() -> [DmThread] {
        let r = lock.withLock { requestConvs() }
        return allThreads().filter { r.contains($0.conv) }
    }

    private func allThreads() -> [DmThread] {
        lock.lock(); defer { lock.unlock() }
        var by = [String: (last: Dm, unread: Int, count: Int)]()
        var floors = [String: Int]()
        let hidden = hiddenOutside()
        for d in items.values where !hidden.contains(d.rid) {
            let r: Int
            if let f = floors[d.conv] { r = f } else {
                let f = max(read[d.conv] ?? 0, readFloor?(d.conv) ?? 0)
                floors[d.conv] = f
                r = f
            }
            let u = (!d.mine && d.at > r && d.late != true) ? 1 : 0
            if var e = by[d.conv] {
                if d.at > e.last.at || (d.at == e.last.at && d.rid > e.last.rid) { e.last = d }
                e.unread += u
                e.count += 1
                by[d.conv] = e
            } else {
                by[d.conv] = (d, u, 1)
            }
        }
        return by.map { DmThread(conv: $0.key, last: $0.value.last, unread: $0.value.unread, count: $0.value.count) }
            .sorted { $0.last.at > $1.last.at }
    }

    public func thread(_ conv: String) -> [Dm] {
        lock.lock(); defer { lock.unlock() }
        let list = items.values.filter { $0.conv == conv }
        guard Outside.isOutside(conv) else { return list.sorted { $0.at < $1.at } }
        let hidden = hiddenOutside()
        return list.filter { !hidden.contains($0.rid) }.sorted { $0.at < $1.at }
    }

    /// The conversations in which something shown contains WORDS (the search of Messages).
    public func conversations(saying words: String) -> Set<String> {
        lock.lock()
        let hidden = hiddenOutside()
        let list = items.values.filter { !hidden.contains($0.rid) }
        lock.unlock()
        var out = Set<String>()
        for d in list where !out.contains(d.conv) {
            if d.text.localizedStandardContains(words) || d.subject?.localizedStandardContains(words) == true { out.insert(d.conv) }
        }
        return out
    }

    /// Map of e-mail address → latest sender display name across all mail conversations.
    public func mailSenderNames() -> [String: String] {
        lock.lock(); defer { lock.unlock() }
        var out = [String: String]()
        for d in items.values where !d.mine && d.fromName != nil && MailThreads.isMail(d.conv) {
            let a = MailThreads.address(d.conv)
            if out[a] == nil { out[a] = d.fromName }
        }
        return out
    }

    public var unreadTotal: Int {
        lock.lock(); defer { lock.unlock() }
        var unreadConvs = Set<String>()
        var floors = [String: Int]()
        let hidden = hiddenOutside()
        let requests = requestConvs()
        for d in items.values where !d.mine && !unreadConvs.contains(d.conv) && !hidden.contains(d.rid) && !requests.contains(d.conv) {
            let r: Int
            if let f = floors[d.conv] { r = f } else {
                let f = max(read[d.conv] ?? 0, readFloor?(d.conv) ?? 0)
                floors[d.conv] = f
                r = f
            }
            if d.at > r, d.late != true { unreadConvs.insert(d.conv) }
        }
        return unreadConvs.count
    }

    /// The shared read state's mark for a conversation (SPEC 19.27); the higher of it and this
    /// phone's own mark counts.
    public var readFloor: ((String) -> Int)?
    /// My read receipts are off (docs/receipts.md §5): my e-mails carry ["receipts","off"], so the
    /// belfry adds no picture and they stop at two grey ticks.
    public var receiptsOff = false
    var receiptsTags: [Tag] { receiptsOff ? [["receipts", "off"]] : [] }
    /// This phone's own marks (seeded once into the shared read state).
    public var readMarks: [String: Int] { lock.lock(); defer { lock.unlock() }; return read }

    /// One of the messages by its rumor id.
    public func item(_ rid: String) -> Dm? { lock.lock(); defer { lock.unlock() }; return items[rid] }

    /// Discard (UI-66): a send of mine that did not go, taken back: its queued wraps and its row.
    public func discard(_ rid: String) {
        for o in engine.outboxItems() where o.dm == rid { engine.cancel(o.localId) }
        lock.lock()
        if items[rid]?.mine == true { items[rid] = nil }
        queued[rid] = nil
        let all = queued.mapValues(Sealed.json)
        lock.unlock()
        db.set("dm-queued", all)
        save()
    }

    public func report(_ emailId: String?) -> DeliveryReport? {
        guard let emailId else { return nil }
        lock.lock(); defer { lock.unlock() }
        return reports[emailId]
    }

    /// A mail thread's name: its subject without Re:/Fwd:.
    public func threadName(_ conv: String) -> String {
        let s = MailThreads.baseSubject(thread(conv).first { $0.subject != nil }?.subject)
        return s.isEmpty ? "(no subject)" : s
    }

    public func markRead(_ conv: String) {
        lock.lock()
        var last = 0
        for d in items.values where d.conv == conv && d.at > last { last = d.at }
        guard (read[conv] ?? 0) < last else { lock.unlock(); return }
        read[conv] = last
        let r = read
        lock.unlock()
        db.set("dm-read", r)
        onChange?()
    }

    // ---- sending ----------------------------------------------------------------------------------

    /// CONV: the Nostr conversation it belongs to; MAIL: it goes to the belfry's bridge.
    /// SILENTFOR (format 3): the other people whose copy goes silent (a to-do step, §30b).
    func deliver(_ rumor: NostrEvent, to: [String], selfCopy: Bool = true, conv: String? = nil, mail: Bool = false, silentFor: ((String) -> Bool)? = nil) async throws {
        try engine.guestMode.check()
        // (looked at before and after: what is decided below may rest on either)
        let guestHere = { [self] in engine.isGuestSession || to.contains { enc?.isGuest($0) == true } }
        var guestBefore = guestHere()
        // format 3 (docs/encrypted.md §5, §6, §17.2, §17.13; the web's dm.ts deliver): on a belfry that
        // writes it, or once seen here, the format is read fresh first; a people conversation goes as
        // 8572s under its conversation key; one this device has seen encrypted stays encrypted whatever
        // the cache says; unknown format or no engine: held (EncEngine.Held), never the old way. E-mail
        // from the chat waits for the belfry's update. Format-1 belfries: as before.
        // a guest's session is out of encryption (§25): the old way, never held
        if !engine.localOnly, !engine.isGuestSession, conv != nil || mail {
            let isMail = mail || conv.map(MailThreads.isMail) == true
            let people = Array(Set(to + [me]))
            let encConv = !isMail && enc?.isEncrypted(people) == true
            // with an engine the format is always asked (read on this run, or the message waits)
            if enc != nil || EncEngine.expected(db: engine.db, config: engine.config) || encConv {
                let f: Int? = enc == nil ? nil : await enc!.sendFormat()
                if isMail {
                    // §10: e-mail out on format 3 = a people message to {me, the belfry key}: the
                    // belfry key is one more person of that one message (a service: no list), my
                    // own devices get their copies; the mail server opens it and sends it on
                    if f == 3 {
                        guard let enc else { throw EncEngine.Held.format }
                        guard let b = engine.config.belfryKey, Enc.isKey(b), Enc.values(rumor.tags, "p").contains(b) else { throw EncEngine.Held.noBelfry }
                        guard let r = try await enc.encrypt(rumor, people: [b]) else { throw EncEngine.Held.format }
                        hold(rumor)
                        for e in r.events { engine.enqueueSigned(e, target: .main, dm: rumor.id) }
                        lock.lock(); items[rumor.id]?.rumor = Sealed.json(rumor); lock.unlock()
                        save()
                        return
                    }
                    if f != 1 { throw EncEngine.Held.mail }
                } else if f == 3 || encConv {
                    guard let enc else { throw EncEngine.Held.format }
                    if let r = try await enc.encrypt(rumor, people: to, silentFor: silentFor, onGuest: { guestBefore = true }) {
                        hold(rumor)
                        for e in r.events { engine.enqueueSigned(e, target: .main, dm: rumor.id) }
                        // the rumor kept with my message: never judged "Not encrypted" while its copy comes back
                        lock.lock(); items[rumor.id]?.rumor = Sealed.json(rumor); if !r.missing.isEmpty { items[rumor.id]?.missing = r.missing }; lock.unlock()
                        save()
                        return
                    }
                    // nil: a conversation that starts over 100 devices and was never encrypted: the old way
                } else if f == nil {
                    throw EncEngine.Held.format
                }
            }
        }
        // the first moments of a launch: the sealed engine is not attached yet, so nobody can tell
        // whether this conversation is sealed. Never the old way on silence (sealed.md 6): refused,
        // the text stays in the box, a file stays queued and is tried again.
        if sealed == nil, sealedExpected, conv != nil || mail { throw BelfryError.invalid(DirectMessages.cantCheck) }
        // the people's heads as the relay has them now (at most 3 s), then:
        // sealed (docs/sealed.md): made on this device, no signer call, never the old way again
        // Notes to myself on an account that can seal: never the old way because my chain does not
        // exist yet (the lead, 2026-11-23: the lock is there from the first note). The first-device
        // path runs now (the upkeep, with all its gates); the note keeps its sending state until
        // my chain is anchored, at most `notesWait` seconds; then it is refused and the text kept.
        if let s = sealed, let conv, Notes.isNotes(conv, me: me) {
            await s.refresh([me])
            let c = s.chain(me)
            switch Notes.plan(canSeal: s.mayStart, hasChain: c != nil, inHead: c?.devices.contains(s.devicePub) ?? false, answered: s.way(conv) != .unknown) {
            case .makeChainThenSeal:
                await s.maintain()
                var waited = 0.0
                while !s.isSealed(conv), waited < notesWait {
                    try? await Task.sleep(nanoseconds: 500_000_000)
                    waited += 0.5
                }
                if !s.isSealed(conv) { throw BelfryError.invalid(Notes.notYet) }
            case .hold:
                throw BelfryError.invalid(DirectMessages.cantCheck)
            case .waitForDevice:
                // this device is not among my devices yet (Xavier, 2026-11-23: his first note went
                // and vanished): the note is kept, shown as waiting, and leaves once it is added
                // Nothing is sealed or sent now (the lead, 2026-11-23: a wrap sealed by a device that
                // was not in the chain at the rumor's time is the back-dating case): only the text
                // stays, on this phone; `sendHeldNotes` dates and seals it once this device is in.
                throw BelfryError.relay(DirectMessages.heldNote)
            case .seal, .oldWay:
                break
            }
        }
        if let s = sealed, conv != nil || mail {
            await s.refresh(conv.map(MailThreads.peers) ?? [])
            // the old way only on knowledge, never on silence (sealed.md 6): refused, the text is kept
            let way = conv.map { s.way($0) } ?? s.mailWay()
            if way == .unknown { throw BelfryError.invalid(DirectMessages.cantCheck) }
        }
        if let s = sealed, let conv, s.isSealed(conv) {
            hold(rumor)
            do {
                for w in try s.wraps(rumor, to: to, selfCopy: selfCopy) { engine.enqueueSigned(w, target: .main, dm: rumor.id) }
            } catch { unhold(rumor.id); throw error }
            return
        }
        if let s = sealed, mail, s.mailSealed, let b = to.first {
            guard s.mine == .inside else { throw BelfryError.invalid("You can write here once this device is added.") }
            var list = [try s.mailWrap(rumor, bridge: b)]
            if selfCopy {
                hold(rumor)
                do { list += try s.wraps(rumor, to: [], selfCopy: true) } catch { unhold(rumor.id); throw error }
            }
            for w in list { engine.enqueueSigned(w, target: .main, dm: rumor.id) }
            return
        }
        var targets = [String]()
        for p in to + (selfCopy ? [me] : []) where !targets.contains(p) { targets.append(p) }
        if sealed != nil, conv != nil { hold(rumor) }
        // queue the unsigned rumor for each recipient in the persistent outbox: NIP-59 wrapping
        // runs at send time so offline DMs and reactions stay queued and sync automatically
        // for a guest's sake: the belfry confirms it when the wrap leaves (`confirmGuest`)
        let asGuest = guestBefore || guestHere()
        for p in targets { engine.enqueueDmWrap(rumor, to: p, asGuest: asGuest) }
    }

    /// Kept with the device's other messages until its wraps have left (a restart finds it again).
    func hold(_ rumor: NostrEvent) {
        lock.lock()
        queued[rumor.id] = rumor
        let all = queued.mapValues(Sealed.json)
        lock.unlock()
        db.set("dm-queued", all)
    }

    /// Nothing of RID is queued (making its wraps failed): its rumor is not kept either.
    private func unhold(_ rid: String) {
        guard !engine.outboxItems().contains(where: { $0.dm == rid }) else { return }
        lock.lock()
        guard queued[rid] != nil else { lock.unlock(); return }
        queued[rid] = nil
        let all = queued.mapValues(Sealed.json)
        lock.unlock()
        db.set("dm-queued", all)
    }

    /// A queued wrap, just before it leaves (sealed.md 9). A sealed one: its account's head is
    /// asked from the relay first (no complete answer: it waits for the next try), and it is
    /// sealed again when its letterbox is no longer that head. An old-style one whose conversation
    /// became sealed while it waited is sealed now instead: never the old way once sealed.
    func reseal(_ item: OutboxItem) async throws -> NostrEvent? {
        guard let w = item.signed, w.kind == 1059, let account = w.tag("p"), let rid = item.dm else { return nil }
        // the sealed engine is not attached yet (the first moments of a launch): the wrap waits
        guard let s = sealed else {
            if sealedExpected { throw BelfryError.relay("hold: the lock is not ready yet") }
            return nil
        }
        lock.lock()
        let rumor = queued[rid] ?? items[rid]?.rumor.flatMap(NostrEvent.from(json:))
        lock.unlock()
        if let lb = Sealed.lb(of: w) {
            // this device is no longer in my head (a fresh start elsewhere, a removal it missed):
            // nothing it sealed before leaves now, resealed or not (the lead, 2026-11-21)
            guard s.mine == .inside else { throw BelfryError.relay("hold: this device is locked") }
            // "hold:": this wrap waits, the others in the outbox still go
            guard await s.refresh([account]) else { throw BelfryError.relay("hold: the lock could not be checked") }
            return rumor.flatMap { s.again($0, for: account, was: lb) }
        }
        // old-style whose rumor this device no longer has: it can't be checked, so it never leaves
        // to someone this device has a sealed conversation with (my own copy may go)
        guard let rumor else {
            if account != me, s.sealedWith(account) { throw BelfryError.relay("hold: it can't be checked against the lock") }
            return nil
        }
        // old-style: only messages, files, reactions and take-backs between people are ever sealed
        guard [14, DmFiles.kind, 7, 5].contains(rumor.kind) else { return nil }
        let conv = MailThreads.nostrConv(author: rumor.pubkey, pTags: rumor.tagValues("p"), me: me)
        guard s.isSealed(conv) else { return nil }
        guard await s.refresh([account]) else { throw BelfryError.relay("hold: the lock could not be checked") }
        // it can't be sealed just now (this device is not in my head, the person has no letterbox):
        // it waits by itself, never the old way, and never in the way of the items after it
        do { return try s.wrapOne(rumor, to: account) } catch {
            // one that can never be locked (over the ceiling) fails with its reason; any other waits
            if (error as? BelfryError)?.relayMessage == Sealed.tooLong { throw BelfryError.relay("invalid: " + Sealed.tooLong) }
            throw BelfryError.relay("hold: it can't be locked yet")
        }
    }

    /// A queued old-style DM rumor about to be NIP-59 wrapped: if the conversation became sealed
    /// while offline, seal it instead (or hold until the lock is ready); nil = wrap the old way.
    func wrapQueued(_ item: OutboxItem, rumor: NostrEvent, to account: String) async throws -> NostrEvent? {
        try await confirmGuest(item, rumor)
        guard let s = sealed else {
            if sealedExpected { throw BelfryError.relay("hold: the lock is not ready yet") }
            return nil
        }
        guard [14, DmFiles.kind, 7, 5].contains(rumor.kind) else { return nil }
        let conv = MailThreads.nostrConv(author: rumor.pubkey, pTags: rumor.tagValues("p"), me: me)
        guard s.isSealed(conv) else { return nil }
        guard await s.refresh([account]) else { throw BelfryError.relay("hold: the lock could not be checked") }
        do { return try s.wrapOne(rumor, to: account) } catch {
            if (error as? BelfryError)?.relayMessage == Sealed.tooLong { throw BelfryError.relay("invalid: " + Sealed.tooLong) }
            throw BelfryError.relay("hold: it can't be locked yet")
        }
    }

    // ---- a guest's word must be fresh (docs/encrypted.md §25; SPEC 19.114) ---------------------------

    /// The belfry's word on who is a guest. Unset: nobody can say, so nothing goes out for a guest's sake.
    public var guestWord: GuestWord?
    static let guestUnknown = "hold: who is a guest here could not be checked"
    static let notAGuest = "hold: it goes encrypted instead"
    static let notKnownHere = "hold: the belfry knows no such account"

    /// Whoever is taken for a guest here (I, or one of OTHERS), and whether the belfry said so within
    /// the last minute. `nobody`: guests are no reason here. `no`: it answered, and nobody of them is
    /// one. `unknown`: no answer. `leftOut`: I am the one asked about, and its answer leaves me out (no
    /// active pass): no guest, and nothing it would take from this account either.
    enum GuestSay { case nobody, yes, no, unknown, leftOut }
    func guestSay(_ others: [String]) async -> GuestSay {
        let who = engine.isGuestSession ? [me] : others.filter { enc?.isGuest($0) == true }
        if who.isEmpty { return .nobody }
        guard let roles = await guestWord?.roles(who) else { return .unknown }
        if roles.values.contains("guest") { return .yes }
        return who == [me] && roles[me] == "" ? .leftOut : .no
    }

    /// Where every old-style private message, file, reaction and e-mail leaves: with the guest it goes
    /// that way for confirmed, it goes. No answer: it waits in the outbox, as without a connection.
    /// The belfry says they are no guest: made again through `deliver`, encrypted, and its old copies
    /// are taken back; until that works it waits.
    func confirmGuest(_ item: OutboxItem, _ rumor: NostrEvent) async throws {
        guard !engine.localOnly, item.asGuest != false, EncEngine.expected(db: engine.db, config: engine.config) else { return }
        let mail = rumor.kind == 1301
        let others = mail ? [] : Array(Set(rumor.tagValues("p")).subtracting([me])).sorted()
        let say = await guestSay(others)
        switch say {
        case .yes: return
        case .no, .unknown, .leftOut:
            // still taken for a guest here: no answer, one the app has not taken in yet, or one that
            // leaves me out (then it waits until an answer names me; no encryption is set up for it)
            if engine.isGuestSession || others.contains(where: { enc?.isGuest($0) == true }) {
                throw BelfryError.relay(say == .unknown ? DirectMessages.guestUnknown : say == .leftOut ? DirectMessages.notKnownHere : DirectMessages.notAGuest)
            }
        case .nobody:
            // queued by an earlier version: an e-mail, or on a belfry whose format is not 3: not for a guest's sake
            if item.asGuest == nil, mail || enc?.writes3 == false { return }
        }
        // one of its copies is doing it already
        guard lock.withLock({ remaking.insert(rumor.id).inserted }) else { throw BelfryError.relay(DirectMessages.notAGuest) }
        defer { lock.withLock { _ = remaking.remove(rumor.id) } }
        let old = engine.outboxItems().filter { $0.dm == rumor.id && $0.wrapTo != nil }
        // taken back meanwhile by the copy before it
        guard old.contains(where: { $0.localId == item.localId }) else { throw BelfryError.relay(DirectMessages.notAGuest) }
        // whose unencrypted copy left already: it can't be taken back
        let waiting = Set(old.compactMap(\.wrapTo))
        // an e-mail the belfry has is never sent a second time: my own copy goes after it as it is
        if mail, waiting == [me] { return }
        let gone = mail ? [] : Set(others + [me]).subtracting(waiting)
        do {
            if mail {
                guard let b = bridge else { throw EncEngine.Held.noBelfry }
                try await deliver(rumor, to: [b], selfCopy: lock.withLock { channelMail[rumor.id] == nil }, mail: true)
            } else {
                let conv = lock.withLock { items[rumor.id]?.conv } ?? MailThreads.nostrConv(author: me, pTags: others, me: me)
                // no second notification for whoever has it
                try await deliver(rumor, to: others, conv: conv, silentFor: gone.isEmpty ? nil : { gone.contains($0) })
                // "Not encrypted" stays on it for good, whatever follows
                if !gone.isEmpty { lock.withLock { items[rumor.id]?.clear = true }; save() }
            }
        } catch {
            engine.trace.note("no guest any more, waits · \((error as? EncEngine.Held)?.code ?? "not made")")
            throw BelfryError.relay(DirectMessages.notAGuest)
        }
        for o in old { engine.cancel(o.localId) }
        engine.trace.note("no guest any more: made again")
        throw BelfryError.relay(DirectMessages.notAGuest)
    }

    /// The same for a receipt, wrapped already: for a guest it goes; no answer, or one not taken in yet:
    /// it waits (a receipt is forgotten after `receiptTries`); no guest any more: made again encrypted,
    /// and its old copies go.
    func confirmReceipt(_ item: OutboxItem, _ rumor: NostrEvent) async throws {
        let others = Array(Set(rumor.tagValues("p")).subtracting([me])).sorted()
        let say = await guestSay(others)
        if say == .yes { return }
        if say != .nobody, engine.isGuestSession || others.contains(where: { enc?.isGuest($0) == true }) {
            throw BelfryError.relay(say == .unknown ? DirectMessages.guestUnknown : say == .leftOut ? DirectMessages.notKnownHere : DirectMessages.notAGuest)
        }
        let id = rumor.computedId
        guard lock.withLock({ remaking.insert(id).inserted }) else { throw BelfryError.relay(DirectMessages.notAGuest) }
        defer { lock.withLock { _ = remaking.remove(id) } }
        let old = engine.outboxItems().filter { $0.oldWay == item.oldWay }
        if old.contains(where: { $0.localId == item.localId }), let r = Receipts.receipt(of: rumor.tags),
           await sendReceipt(r, in: MailThreads.nostrConv(author: me, pTags: others, me: me)) {
            for o in old { engine.cancel(o.localId) }
        }
        throw BelfryError.relay(DirectMessages.notAGuest)
    }

    /// The chips under a direct message, for me.
    public func chips(_ rid: String) -> [DmChip] {
        lock.lock(); defer { lock.unlock() }
        return reactions.chips(rid, viewer: me)
    }

    /// Tap a chip or pick an emoji: adds my reaction to D, or takes it back when I gave it.
    /// Shown at once; wrapped to every participant and to me. Never on e-mail.
    public func react(_ emoji: String, on d: Dm) async throws {
        try engine.guestMode.check()
        guard d.kind == 14 || d.kind == DmFiles.kind, d.pending != true, !Outside.isOutside(d.conv) else { return }
        try await react(emoji, target: d.rid, author: d.from, kind: d.kind, conv: d.conv)
    }

    /// CH-134: the same on a comment of a private conversation's to-do (`k` "2103"); like the
    /// to-do itself, only encrypted (format 3).
    public func react(_ emoji: String, onComment c: TaskComment, conv: String) async throws {
        try engine.guestMode.check()
        guard isHex64(c.id), !MailThreads.isMail(conv), !Outside.isOutside(conv), lock.withLock({ !personalPending.contains(c.id) }) else { return }
        if !engine.localOnly { guard let enc, await enc.sendFormat() == 3 else { throw EncEngine.Held.format } }
        try await react(emoji, target: c.id, author: c.author, kind: ConvTodos.comment, conv: conv)
    }

    private func react(_ emoji: String, target: String, author: String, kind: Int, conv: String) async throws {
        let others = MailThreads.peers(conv).filter { $0 != me }
        // (in Notes there is nobody else: the reaction goes to me alone)
        guard !others.isEmpty || Notes.isNotes(conv, me: me), others.allSatisfy(isHex64) else { return }
        lock.lock()
        let mine = reactions.mine(target, emoji: emoji, viewer: me)
        lock.unlock()
        let rumor: NostrEvent
        if let mine {
            rumor = GiftWrap.rumor(kind: 5, pubkey: me, tags: DmReactions.removeTags(reaction: mine, participants: others + [me], me: me), content: "")
        } else {
            rumor = GiftWrap.rumor(kind: 7, pubkey: me, tags: DmReactions.addTags(message: target, author: author, participants: others + [me], me: me, kind: kind), content: emoji)
        }
        // immediate optimistic UI: apply locally first, roll back only if security/format gates refuse
        lock.lock()
        let prev = reactions
        reactions.apply(rumor)
        lock.unlock()
        save()
        do {
            try await deliver(rumor, to: others, conv: conv)
        } catch {
            lock.lock(); reactions = prev; lock.unlock()
            save()
            throw error
        }
    }

    /// A message of AUTHOR landed in CONV (typing indicators).
    public var onMessage: ((String, String) -> Void)?

    // ---- receipts (docs/receipts.md §3) ----------------------------------------------------------

    /// A receipt of AUTHOR opened in people conversation CONV, dated AT (any thread).
    public var onReceipt: ((_ conv: String, _ author: String, _ receipt: Receipt, _ at: Int) -> Void)?

    /// The receipts this pass opened (and any waiting from earlier passes), given to `onReceipt`:
    /// each belongs to the conversation whose people are exactly its p tags plus its author, and
    /// only when this device has that conversation (it never creates one). Unmatched receipts wait
    /// up to 30 days (newest-first paging may deliver a receipt before its message). Returns true
    /// when `waitingReceipts` changed.
    @discardableResult
    private func placeReceipts() -> Bool {
        let now = Int.now
        lock.lock()
        let fresh = receiptRumors
        receiptRumors = []
        let notes = noteReceipts
        noteReceipts = []
        let have = Set(items.values.map(\.conv))
        var waitingChanged = false
        var matched = [(conv: String, author: String, receipt: Receipt, at: Int)]()
        func handle(_ r: NostrEvent, fromWaiting id: String?) {
            if let conv = Receipts.peopleConv(r, me: me, have: have), !Notes.isNotes(conv, me: me),
               let v = Receipts.receipt(of: r.tags) {
                matched.append((conv, r.pubkey, v, r.createdAt))
                if let id { waitingReceipts[id] = nil; waitingChanged = true }
                return
            }
            // keep unmatched valid people receipts so they apply once their conversation loads
            guard id == nil else { return }
            let p = r.tagValues("p")
            let all = Set(p + [r.pubkey])
            guard r.kind == Receipts.privateKind, r.tag("h") == nil, all.contains(me), all.count > 1,
                  all.allSatisfy(isHex64), Receipts.receipt(of: r.tags) != nil else { return }
            let rid = r.id.isEmpty ? r.computedId : r.id
            if waitingReceipts[rid] == nil {
                waitingReceipts[rid] = Waiting(json: Sealed.json(r), at: now)
                waitingChanged = true
            }
        }
        if !waitingReceipts.isEmpty {
            let notesConv = Notes.conv(me)
            for (id, w) in waitingReceipts.sorted(by: { $0.value.at < $1.value.at }) {
                if now - w.at > 30 * 86400 { waitingReceipts[id] = nil; waitingChanged = true; continue }
                guard let r = NostrEvent.from(json: w.json) else { waitingReceipts[id] = nil; waitingChanged = true; continue }
                if let dev = w.device {
                    if have.contains(notesConv) {
                        if let v = Receipts.receipt(of: r.tags) { matched.append((notesConv, dev, v, r.createdAt)) }
                        waitingReceipts[id] = nil
                        waitingChanged = true
                    }
                    continue
                }
                handle(r, fromWaiting: id)
            }
        }
        for r in fresh { handle(r, fromWaiting: nil) }
        // Notes (MSG-106): one receipt per device of mine, into Notes' book under the device's key;
        // queue if Notes hasn't loaded yet so early receipts aren't dropped forever.
        let notesConv = Notes.conv(me)
        if have.contains(notesConv) {
            for n in notes { if let v = Receipts.receipt(of: n.rumor.tags) { matched.append((notesConv, n.device, v, n.rumor.createdAt)) } }
        } else {
            for n in notes {
                guard Receipts.receipt(of: n.rumor.tags) != nil else { continue }
                let rid = n.rumor.id.isEmpty ? n.rumor.computedId : n.rumor.id
                if waitingReceipts[rid] == nil {
                    waitingReceipts[rid] = Waiting(json: Sealed.json(n.rumor), at: now, device: n.device)
                    waitingChanged = true
                }
            }
        }
        if waitingReceipts.count > 500 {
            for (id, _) in waitingReceipts.sorted(by: { $0.value.at < $1.value.at }).prefix(waitingReceipts.count - 500) {
                waitingReceipts[id] = nil
                waitingChanged = true
            }
        }
        lock.unlock()
        for m in matched { onReceipt?(m.conv, m.author, m.receipt, m.at) }
        return waitingChanged
    }

    /// Sends my receipt R in people conversation CONV as its messages go (§3): format 3 under the
    /// conversation's key, sealed, or NIP-17 wraps made now; every copy silent and tagged
    /// ["receipt", "1"], one to myself. False: nothing was queued (the gate, a held conversation,
    /// the signer away…): the caller tries again at the next change. Never shown, never kept here.
    public func sendReceipt(_ r: Receipt, in conv: String) async -> Bool {
        guard Receipts.privateSending, !engine.localOnly, !engine.guestMode.reading else { return false }
        guard !MailThreads.isMail(conv), !Outside.isOutside(conv) else { return false }
        let notes = Notes.isNotes(conv, me: me)
        let to = MailThreads.peers(conv).filter { $0 != me }
        guard !to.isEmpty || notes, to.allSatisfy(isHex64) else { return false }
        // Notes (MSG-106): its one p = me, format 3 only (format 1 has no device in the seal)
        let rumor = GiftWrap.rumor(kind: Receipts.privateKind, pubkey: me, tags: Receipts.rumorTags(place: (notes ? [me] : to).map { ["p", $0] }, r), content: "")
        if notes {
            guard !engine.isGuestSession, let enc, await enc.sendFormat() == 3,
                  let out = try? await enc.encrypt(rumor, people: [], receipt: true) else { return false }
            for e in out.events { engine.enqueueSigned(e, target: .main, dm: nil) }
            return true
        }
        var guestBefore = engine.isGuestSession || to.contains { enc?.isGuest($0) == true }
        // format 3 first, as `deliver`: unknown format, no engine, or anything held = no receipt
        if !engine.isGuestSession {
            let encConv = enc?.isEncrypted(Array(Set(to + [me]))) == true
            if enc != nil || EncEngine.expected(db: engine.db, config: engine.config) || encConv {
                guard let enc else { return false }
                let f = await enc.sendFormat()
                if f == 3 || encConv {
                    do {
                        if let out = try await enc.encrypt(rumor, people: to, receipt: true, onGuest: { guestBefore = true }) {
                            for e in out.events { engine.enqueueSigned(e, target: .main, dm: nil) }
                            return true
                        }
                        // nil: never encrypted (a guest is in it): the old way, as its messages go
                    } catch { return false }
                }
                if f == nil { return false }
            }
        }
        if sealed == nil, sealedExpected { return false }
        if let s = sealed {
            await s.refresh(to)
            if s.way(conv) == .unknown { return false }
            if s.isSealed(conv) {
                if s.writesStopped?() == true { return false }
                guard let ws = try? s.wraps(rumor, to: to, receipt: true) else { return false }
                for w in ws { engine.enqueueSigned(w, target: .main, dm: nil) }
                return true
            }
        }
        // for a guest's sake only on the belfry's fresh word (SPEC 19.114): else no receipt
        var forGuest = false
        if EncEngine.expected(db: engine.db, config: engine.config) {
            switch await guestSay(to) {
            case .yes: forGuest = true
            // a guest a moment ago, nobody now: the next try encrypts it
            case .nobody: if guestBefore { return false }
            case .no, .unknown, .leftOut: return false
            }
        }
        // the old way: wrapped now through the signer (a receipt does not wait in the outbox for it)
        var ws = [NostrEvent]()
        for p in to + [me] {
            guard let w = try? await withTimeout(8, "timeout: receipt", { try await GiftWrap.wrap(rumor, to: p, signer: self.engine.signer, receipt: true) }) else { return false }
            ws.append(w)
        }
        // asked again right before each leaves (`confirmReceipt`): it may wait for a connection
        for w in ws { engine.enqueueSigned(w, target: .main, dm: nil, asGuest: forGuest, oldWay: forGuest ? rumor : nil) }
        return true
    }

    /// Called when this device sends a DM or an e-mail (push: stay quiet for its own echo).
    public var onSend: (() -> Void)?

    // ---- typing (SPEC 19.66) --------------------------------------------------------------------

    /// Tells the other participants of CONV that I type (or STOP): a 20100 rumor sealed by me and
    /// wrapped in a kind 21059 ephemeral gift wrap (real time) to each of them; no copy to me.
    /// Dropped when the signer takes over 3 s.
    public func sendTyping(in conv: String, stop: Bool) async {
        if engine.localOnly || MailThreads.isMail(conv) || Notes.isNotes(conv, me: me) || Outside.isOutside(conv) { return }
        let others = MailThreads.peers(conv).filter { $0 != me }
        guard !others.isEmpty, others.allSatisfy(isHex64) else { return }
        let now = Int.now
        let rumor = GiftWrap.rumor(kind: Typing.kind, pubkey: me, tags: Typing.dmTags(others: others, stop: stop), content: "", createdAt: now)
        // format 3 first (docs/typing.md §7): kind 28572 with a key held for it, or nothing (never
        // fall through to clear 21059 on a format-3 belfry or an already-encrypted conversation)
        if !engine.isGuestSession, let enc {
            let people = others + [me]
            let isEnc = enc.isEncrypted(people)
            let wantsEnc3 = enc.writes3 && !others.contains(where: { enc.isGuest($0) })
            if isEnc || wantsEnc3 {
                for ev in enc.typingForPeople(rumor, people: others) ?? [] { await engine.publishTyping(ev, to: .main) }
                return
            }
        }
        // encryption is expected here: a guest on the belfry's fresh word (SPEC 19.114), and never
        // before this device's engine runs
        var before: (() async throws -> Void)?
        if EncEngine.expected(db: engine.db, config: engine.config) {
            switch await guestSay(others) {
            case .yes:
                // and still so when it goes on the socket
                before = { [weak self] in
                    guard await self?.guestSay(others) == .yes else { throw BelfryError.relay(DirectMessages.guestUnknown) }
                }
            case .no, .unknown, .leftOut: return
            case .nobody: if enc == nil { return }
            }
        }
        // never in a v1 sealed conversation (docs/typing.md)
        if sealed?.isSealed(conv) == true { return }
        let signer = engine.signer
        for p in others {
            guard let w = try? await withTimeout(Typing.signerWait, "timeout: typing", {
                let sealed = try await signer.nip44Encrypt(peer: p, plaintext: rumor.json)
                let seal = try await signer.sign(EventTemplate(kind: 13, content: sealed, tags: [], createdAt: now))
                let one = Keys.generateSecret()
                let content = try NIP44.encrypt(seal.json, conversationKey: NIP44.conversationKey(secret: one, publicKey: Data(hex: p) ?? Data()))
                return try NostrEvent(pubkey: "", createdAt: now, kind: Typing.wrapKind, tags: [["p", p]], content: content).signed(with: one)
            }) else { return }
            await engine.publishTyping(w, to: .main, before: before)
        }
    }

    /// A 21059 wrap or 28572 to me: the typing rumor inside and its conversation (nil: not one for me).
    public func openTyping(_ wrap: NostrEvent) async -> (conv: String, author: String, createdAt: Int, stop: Bool)? {
        // format 3 (docs/typing.md §7): a 28572 for me opens only with a key held here
        if wrap.kind == Enc.typing {
            guard wrap.hasTag("p", me), wrap.tag("h") == nil, let o = enc?.openTyping(wrap), let peers = o.seen.peers else { return nil }
            let conv = "n:" + peers.joined(separator: ",")
            if Notes.isNotes(conv, me: me) { return nil }
            return (MailThreads.nostrConv(author: o.seen.from, pTags: peers, me: me), o.seen.from, o.seen.at, o.seen.stop)
        }
        guard wrap.kind == Typing.wrapKind, wrap.hasTag("p", me),
              Typing.accepted(createdAt: TimeInterval(wrap.createdAt), now: Date().timeIntervalSince1970),
              let o = try? await withTimeout(Typing.signerWait, "timeout: typing", { try await GiftWrap.unwrap(wrap, signer: self.engine.signer) }),
              o.rumor.kind == Typing.kind else { return nil }
        let r = o.rumor
        let conv = MailThreads.nostrConv(author: r.pubkey, pTags: r.tagValues("p"), me: me)
        // a sealed or format-3 conversation shows no clear 21059 typing
        if sealed?.isSealed(conv) == true { return nil }
        if enc?.isEncrypted(Array(Set(MailThreads.peers(conv) + [me]))) == true { return nil }
        return (conv, r.pubkey, r.createdAt, Typing.isStop(r.tags))
    }

    /// The accounts a rumor of CONV names in its `p` tags: the others; in Notes (the conversation
    /// whose only participant is me) exactly one, my own account. It is still wrapped once, to me.
    func tagged(_ conv: String) -> [String] {
        let others = MailThreads.peers(conv).filter { $0 != me }
        return others.isEmpty && Notes.isNotes(conv, me: me) ? [me] : others
    }

    /// A NIP-17 message in a Nostr conversation. GROUP: the caption of files sent with it.
    /// ROOT: a reply in that message's thread (["e", root, "", "root"]), wrapped like any other.
    /// PREVIEW: the link preview's tags (SPEC 19.69), put inside the rumor; its picture is
    /// encrypted (a direct message's files always are), so the wrap tells nobody the link.
    /// A text message's rumor (kind 14): one p per person of the conversation, never one for a
    /// mention (`nostr:npub…` stays in the text: the lead, 2026-12-14); the files' group; the
    /// thread's marked root e; the preview's tags.
    static func textRumor(me: String, people: [String], text: String, group: String?, root: String?, preview: [Tag], createdAt: Int) -> NostrEvent {
        GiftWrap.rumor(kind: 14, pubkey: me, tags: people.map { ["p", $0] } + (group.map { [["group", $0]] } ?? []) + (root.map { [DmThreads.rootTag($0)] } ?? []) + preview,
                       content: text, createdAt: createdAt)
    }

    public func send(_ text: String, in conv: String, group: String? = nil, root: String? = nil, preview: [Tag] = []) async throws {
        try engine.guestMode.check()
        onSend?()
        let to = MailThreads.peers(conv).filter { $0 != me }
        guard to.allSatisfy(isHex64) else { throw BelfryError.invalid("This is not a valid Nostr key.") }
        // a preview's picture in the clear never goes in a direct message
        let pv = DirectMessages.privatePreview(preview)
        let rumor = DirectMessages.textRumor(me: me, people: tagged(conv), text: text, group: group, root: root, preview: pv,
                                             createdAt: group == nil ? .now : engine.nextCreatedAt())
        var d = Dm(rid: rumor.id, conv: conv, from: me, mine: true, at: rumor.createdAt, kind: 14, text: text)
        if !pv.isEmpty { d.previewTags = pv }
        d.group = group
        d.root = root
        if Notes.isNotes(conv, me: me) { d.device = enc?.devicePub }
        d.pending = engine.localOnly ? nil : true
        if sealed?.isSealed(conv) == true { d.rumor = Sealed.json(rumor) }
        lock.lock(); items[rumor.id] = d; lock.unlock()
        save()
        do {
            try await deliver(rumor, to: to, conv: conv)
        } catch let h as EncEngine.Held {
            // format 3: never sent unencrypted; kept in the conversation with its text, faded, with
            // Try again · Delete (Encrypted canvas, encrypted/state-held)
            engine.trace.note("held · \(h.code)")
            lock.lock(); items[rumor.id]?.failed = h.errorDescription; items[rumor.id]?.pending = false; items[rumor.id]?.rumor = Sealed.json(rumor)
            heldSince[rumor.id] = heldSince[rumor.id] ?? Date(); heldStamp[rumor.id] = enc?.changeStamp(); lock.unlock()
            save()
            return
        } catch {
            // a note on a device that is not added yet: kept as it is, shown as waiting
            if (error as? BelfryError)?.relayMessage == DirectMessages.heldNote {
                lock.lock(); items[rumor.id]?.held = true; items[rumor.id]?.pending = true; lock.unlock()
                save()
                return
            }
            lock.lock(); items[rumor.id] = nil; lock.unlock()
            save()
            throw error
        }
    }

    static let heldNote = "hold: this device is not added yet"

    /// The person an e-mail's rumor names (§10), only where format 3 is expected (format 3
    /// addresses the belfry key as one more person of the message): the belfry key, else the
    /// bridge. Format-1 bytes stay exactly as before (no p), as the web (chat 7401a37).
    func mailPeople(_ bridge: String) -> [Tag] {
        guard EncEngine.expected(db: engine.db, config: engine.config) else { return [] }
        return [["p", engine.config.belfryKey.flatMap { Enc.isKey($0) ? $0 : nil } ?? bridge]]
    }

    /// Why an e-mail was not sent, in words for its row (the held reason, else a fixed line).
    static func mailWhy(_ error: Error) -> String {
        if let h = error as? EncEngine.Held { return h.errorDescription ?? "Not sent" }
        if let b = error as? BelfryError, case .invalid(let m) = b { return m }
        return "It could not be prepared. Try again."
    }

    /// The preview tags a direct message may carry: `["preview","none"]`, or the `preview` tag
    /// with, at most, a picture that is encrypted (an `imeta` with a key); a picture in the clear
    /// is dropped (the preview goes without it).
    public static func privatePreview(_ tags: [Tag]) -> [Tag] {
        if LinkPreviews.hasNoPreview(tags) { return [LinkPreviews.noPreview] }
        guard let p = tags.first(where: { $0.count >= 5 && $0[0] == "preview" }) else { return [] }
        let pic = tags.first { LinkPreviews.isPreviewImeta($0) && $0.contains { $0.hasPrefix("decryption-key ") } }
        return [p] + (pic.map { [$0] } ?? [])
    }

    /// The notes written while this device was not among my devices: once it is, each is dated
    /// now, sealed and sent (its text and its place in a thread kept). Called when the sealed
    /// state changes; does nothing while the device is outside.
    public func sendHeldNotes() async {
        guard let s = sealed, s.mine == .inside else { return }
        let conv = Notes.conv(me)
        lock.lock()
        if flushingHeld { lock.unlock(); return }
        let busy = Set(engine.outboxItems().compactMap(\.dm))
        let held = items.values.filter { $0.held == true && $0.conv == conv && $0.mine && $0.kind == 14 && !busy.contains($0.rid) && queued[$0.rid] == nil }
            .sorted { $0.at < $1.at }
        flushingHeld = !held.isEmpty
        lock.unlock()
        guard !held.isEmpty else { return }
        defer { lock.lock(); flushingHeld = false; lock.unlock() }
        for old in held {
            let rumor = GiftWrap.rumor(kind: 14, pubkey: me, tags: [["p", me]] + (old.root.map { [DmThreads.rootTag($0)] } ?? []),
                                       content: old.text, createdAt: engine.nextCreatedAt())
            var d = Dm(rid: rumor.id, conv: conv, from: me, mine: true, at: rumor.createdAt, kind: 14, text: old.text)
            d.root = old.root
            d.pending = true
            d.rumor = Sealed.json(rumor)
            lock.lock(); items[old.rid] = nil; items[rumor.id] = d; lock.unlock()
            save()
            do { try await deliver(rumor, to: [], conv: conv) } catch {
                // not this time: the text goes back to waiting under its own id
                lock.lock(); items[rumor.id] = nil; items[old.rid] = old; lock.unlock()
                save()
                return
            }
        }
        onChange?()
    }

    /// An e-mail through the belfry's bridge. Returns the thread it lands in.
    @discardableResult
    public func sendMail(_ text: String, in conv: String, subject: String? = nil, fromName: String) async throws -> String {
        try engine.guestMode.check()
        onSend?()
        guard let b = bridge else { throw BelfryError.invalid("This belfry does not send e-mail yet.") }
        guard let from = myAddress else { throw BelfryError.invalid("You have no address here yet (name@domain).") }
        let to = MailThreads.address(conv)
        let fresh = MailThreads.isNewMail(conv)
        let before = fresh ? nil : thread(conv).last { $0.kind == 1301 }
        let base = fresh ? ((subject?.trimmingCharacters(in: .whitespaces)).flatMap { $0.isEmpty ? nil : $0 } ?? "(no subject)")
            : (MailThreads.baseSubject(before?.subject).isEmpty ? "(no subject)" : MailThreads.baseSubject(before?.subject))
        let subj = fresh || before == nil ? base : "Re: " + base
        let (raw, messageId) = MIME.build(fromName: fromName.isEmpty ? String(from.split(separator: "@").first ?? "") : fromName,
                                          from: from, to: to, subject: subj, text: text,
                                          inReplyTo: before?.messageId, references: before?.references, domain: engine.config.domain)
        let target = fresh ? MailThreads.thread(address: to, subject: subj) : conv
        let emailId = UUID().uuidString.lowercased()
        let rumor = GiftWrap.rumor(kind: 1301, pubkey: me, tags: [["email-id", emailId], ["mail-from", from], ["rcpt-to", to], ["subject", subj]] + mailPeople(b) + receiptsTags, content: raw)
        var d = Dm(rid: rumor.id, conv: target, from: me, mine: true, at: rumor.createdAt, kind: 1301, text: text)
        d.rumor = Sealed.json(rumor)
        d.subject = subj
        d.emailId = emailId
        d.raw = raw
        d.messageId = messageId
        d.references = before.map { [$0.references, $0.messageId].compactMap { $0 }.joined(separator: " ") }
        d.pending = true
        d.tries = 1
        lock.lock()
        items[rumor.id] = d
        reports[emailId] = DeliveryReport.next(reports[emailId], "queued", "Waiting for the connection")
        lock.unlock()
        save()
        do {
            try await deliver(rumor, to: [b], mail: true)
        } catch {
            let why = DirectMessages.mailWhy(error)
            lock.lock()
            reports[emailId] = DeliveryReport.next(reports[emailId], "failed", why)
            items[rumor.id]?.pending = false
            items[rumor.id]?.failed = why
            lock.unlock()
        }
        if engine.localOnly {
            lock.lock()
            reports[emailId] = DeliveryReport.next(reports[emailId], "failed", "Demo mode sends no e-mail.")
            items[rumor.id]?.pending = false
            lock.unlock()
        }
        save()
        return target
    }

    /// Shared inbox: an answer by e-mail as the channel (mail-from = <channel>@domain), to the
    /// sender of the inbox card CARDID (SPEC 19.6). Returns the e-mail's id (its delivery report).
    @discardableResult
    /// LOCAL: the channel's address before the @ (its plain alias when it has one, SPEC 19.33).
    /// REFERENCES: the thread's Message-IDs before In-Reply-To, oldest first, space-separated.
    public func sendAsChannel(channel: String, local: String? = nil, channelName: String, to: String, subject: String, text: String, inReplyTo: String?,
                              references: String? = nil, cardId: String, myName: String, cc: [String] = [], draft: String? = nil) async throws -> String {
        try engine.guestMode.check()
        guard let b = bridge else { throw BelfryError.invalid("This belfry does not send e-mail yet.") }
        // envelope (mail-from) and From header alike: the bridge checks they match
        let from = (local.flatMap { $0.isEmpty ? nil : $0 } ?? channel) + "@" + engine.config.domain
        let (raw, _) = MIME.build(fromName: myName.isEmpty ? channelName : "\(myName) for \(channelName)", from: from, to: to, cc: cc, subject: subject, text: text,
                                  inReplyTo: inReplyTo, references: references, domain: engine.config.domain)
        let emailId = UUID().uuidString.lowercased()
        // Reply all (one-shape.md §4): one rcpt-to per person; the draft it came from
        // the web's order (chat 7401a37): email-id, mail-from, rcpt-to…, subject, e, (draft), then the one p
        var tags: [Tag] = [["email-id", emailId], ["mail-from", from]] + ([to] + cc).map { ["rcpt-to", $0] }
        tags += [["subject", subject], ["e", cardId]]
        if let draft, !draft.isEmpty { tags.append(["draft", draft]) }
        tags += mailPeople(b) + receiptsTags
        let rumor = GiftWrap.rumor(kind: 1301, pubkey: me, tags: tags, content: raw)
        if engine.localOnly {
            lock.lock(); reports[emailId] = DeliveryReport.next(reports[emailId], "failed", "Demo mode sends no e-mail."); lock.unlock()
            save()
            return emailId
        }
        lock.lock()
        reports[emailId] = DeliveryReport.next(reports[emailId], "queued", "Sending…")
        channelMail[rumor.id] = emailId
        let cm = channelMail
        lock.unlock()
        db.set("dm-channel-mail", cm)
        save()
        do {
            try await deliver(rumor, to: [b], selfCopy: false, mail: true)
        } catch {
            lock.lock(); reports[emailId] = DeliveryReport.next(reports[emailId], "failed", (error as? EncEngine.Held)?.errorDescription ?? "It could not be prepared. Try again."); lock.unlock()
            save()
            throw BelfryError.invalid("The e-mail could not be prepared. Try again.")
        }
        return emailId
    }

    /// Outbox news: a DM is out once no wrap for someone else waits any more.
    public func outboxSent(_ item: OutboxItem, event: NostrEvent? = nil) {
        guard let rid = item.dm else { return }
        // an e-mail's events as they went out: Try again on one the belfry didn't confirm
        // publishes the SAME events again (UI-69: same ids, never a second e-mail)
        lock.lock()
        if items[rid]?.kind == 1301, let ev = event ?? item.signed, !(mailSent[rid] ?? []).contains(where: { $0.id == ev.id }) {
            mailSent[rid, default: []].append(ev)
            let all = mailSent.mapValues { $0.map(Sealed.json) }
            lock.unlock()
            db.set("dm-mail-sent", all)
        } else { lock.unlock() }
        let jobs = engine.outboxItems()
        if !jobs.contains(where: { $0.dm == rid }) {
            lock.lock()
            let had = queued.removeValue(forKey: rid) != nil
            let all = had ? queued.mapValues(Sealed.json) : [:]
            lock.unlock()
            if had { db.set("dm-queued", all) }
        }
        let isNote = lock.withLock { items[rid].map { Notes.isNotes($0.conv, me: me) } ?? false }
        let left = jobs.filter { job in
            job.dm == rid && (isNote || job.tags.contains { $0.first == "p" && $0.count > 1 && $0[1] != me })
        }
        guard left.isEmpty else { return }
        let now = Int.now
        lock.lock()
        // a channel's answer by e-mail is not among my items: its report is followed all the same
        let channel = channelMail[rid]
        if items[rid] != nil {
            items[rid]?.pending = false
            items[rid]?.failed = nil
            items[rid]?.sentAt = now
        }
        let emailId = items[rid]?.kind == 1301 ? items[rid]?.emailId : channel
        if let emailId {
            reports[emailId] = DeliveryReport.next(reports[emailId], "queued", DirectMessages.waitingForBelfry)
            reports[emailId]?.sentAt = now
        }
        lock.unlock()
        save()
        if let emailId {
            engine.trace.note("e-mail · accepted by the relay, waiting for the belfry's report")
            watchReport(emailId)
        }
        if lock.withLock({ items[rid].map { Outside.isOutside($0.conv) && $0.mine } ?? false }) { watchOutsideReport(rid) }
    }

    /// When the report of an e-mail out is asked for, in seconds after the relay accepted it (the
    /// belfry usually answers within seconds; "Longer message" sat on waiting for 4 checks).
    public static let reportChecks: [Double] = [2, 4, 7, 10, 15, 20, 30, 45, 60, 90, 120, 180, 300, 600]

    /// Asks for EMAILID's report again and again; no report within `reportTimeout`: said so (the
    /// mail is not "sent" until the belfry's 7679 says so). A report that comes later still lands.
    func watchReport(_ emailId: String) {
        guard !engine.localOnly else { return }
        for wait in DirectMessages.reportChecks {
            DispatchQueue.global().asyncAfter(deadline: .now() + wait) { [weak self] in
                guard let self, self.lock.withLock({ ["queued", "unconfirmed"].contains(self.reports[emailId]?.status) }) else { return }
                Task { await self.checkReports() }
            }
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + DirectMessages.reportTimeout) { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let open = self.reports[emailId]?.status == "queued"
            if open { self.reports[emailId] = DeliveryReport.next(self.reports[emailId], "unconfirmed", DirectMessages.notConfirmed) }
            self.lock.unlock()
            if open { self.save() }
        }
    }

    public static let waitingForBelfry = "Sent to the belfry, waiting for its answer"
    public static let notConfirmed = "The belfry did not confirm"
    /// How long an e-mail out waits for the belfry's report before saying it did not confirm.
    public static let reportTimeout: TimeInterval = 120

    /// A relay's refusal of an event for its date (the community relay takes 8571–8573 only
    /// within 300 s of its clock), never a duplicate.
    public static func staleDate(_ message: String) -> Bool {
        // the community relay (open-belfry/server infra/relay patch 0001): OK false "invalid: created_at
        // must be within <max_skew> seconds of the relay's clock"; other relays by their words
        if message.hasPrefix("invalid: created_at must be within ") { return true }
        let m = message.lowercased()
        guard !m.hasPrefix("duplicate"), !m.hasPrefix("replaced") else { return false }
        return Rx("created[_ ]at|timestamp|too old|too far|too early|too late|in the future|clock|time window|stale").test(m)
    }

    /// The shared rule (the lead, 2026-11-30): a queued 8571 / 8572 / 8573 is first published as it is
    /// (the same event); if the relay refuses it for its date, the message is made again with a fresh
    /// date (new ids) and that goes. Why? shows the relay's words in between. Once per refusal.
    private var remaking = Set<String>()
    /// Date refusals in a row per message: after three it stops (this device's clock may be wrong,
    /// the web found the loop); Try again gives it three more.
    private var staleRefusals = [String: Int]()
    public static let staleLimit = 3
    public func resetStale(_ rid: String) { lock.lock(); staleRefusals[rid] = nil; lock.unlock() }
    private func remakeIfStale(_ item: OutboxItem) -> Bool {
        guard [Enc.key, Enc.msg, Enc.pack].contains(item.kind), let rid = item.dm, let err = item.error, DirectMessages.staleDate(err) else { return false }
        lock.lock()
        guard !remaking.contains(rid), let d = items[rid], let rumor = queued[rid] ?? d.rumor.flatMap(NostrEvent.from(json:)) else { lock.unlock(); return false }
        let n = (staleRefusals[rid] ?? 0) + 1
        staleRefusals[rid] = n
        // the third refusal in a row: stop; it reads "Not sent" with the relay's words
        if n >= DirectMessages.staleLimit { lock.unlock(); return false }
        remaking.insert(rid)
        mailSent[rid] = nil
        lock.unlock()
        // the old events go: the fresh ones replace them
        for o in engine.outboxItems() where o.dm == rid { engine.cancel(o.localId) }
        Task {
            defer { lock.lock(); remaking.remove(rid); lock.unlock() }
            do {
                if d.kind == 1301 {
                    guard let b = bridge else { return }
                    try await deliver(rumor, to: [b], mail: true)
                } else {
                    try await deliver(rumor, to: MailThreads.peers(d.conv).filter { $0 != me }, conv: d.conv)
                }
            } catch {
                let why = d.kind == 1301 ? DirectMessages.mailWhy(error) : ((error as? LocalizedError)?.errorDescription ?? "Not sent")
                lock.lock(); items[rid]?.failed = why; items[rid]?.pending = false; lock.unlock()
                save()
            }
        }
        return true
    }

    public func outboxFailed(_ item: OutboxItem) {
        if remakeIfStale(item) { return }
        // (a wrap to me alone only counts for a note: there it is the one wrap)
        lock.lock(); let note = item.dm.flatMap { items[$0] }.map { Notes.isNotes($0.conv, me: me) } ?? false; lock.unlock()
        guard let rid = item.dm, note || item.tags.contains(where: { $0.first == "p" && $0.count > 1 && $0[1] != me }) else { return }
        lock.lock()
        items[rid]?.failed = item.error ?? "The relay refused it."
        if let e = items[rid]?.emailId { reports[e] = DeliveryReport.next(reports[e], "failed", "The relay refused it.") }
        lock.unlock()
        save()
    }

    /// A format-3 message held here (nothing of it queued): encrypted again now, or held again.
    public func heldByEncryption(_ d: Dm) -> Bool {
        guard d.failed != nil, d.kind == 14 || d.kind == 1301, d.rumor != nil else { return false }
        return !engine.outboxItems().contains { $0.dm == d.rid }
    }

    /// Held format-3 messages tried again (lists or keys changed: "It will be sent when they are", §17.5).
    /// Backing off: each held message at most every 2, 4, 8… minutes (up to an hour).
    private var heldTries = [String: (at: Date, n: Int)]()
    /// MSG-105: a held message is tried again at once (at most every 5 s) when keys or lists moved
    /// since its last try; the backoff stays the fallback. Only WHEN changes: `retry` sends it
    /// through `deliver` with every check of the first send.
    public func retryHeld() {
        sendAnew()
        let stamp = enc?.changeStamp()
        lock.lock()
        let now = Date()
        let held = items.values.filter { $0.mine && $0.failed != nil && $0.failed != DirectMessages.tooOld && ($0.kind == 14 || $0.kind == 1301) && $0.rumor != nil }.filter { d in
            guard let t = heldTries[d.rid] else { return true }
            if let stamp, heldStamp[d.rid] != stamp, now.timeIntervalSince(t.at) >= 5 { return true }
            return now.timeIntervalSince(t.at) >= min(3600, 120 * pow(2, Double(t.n)))
        }
        for d in held { heldStamp[d.rid] = stamp }
        for d in held { heldTries[d.rid] = (now, (heldTries[d.rid]?.n ?? -1) + 1) }
        lock.unlock()
        for d in held where heldByEncryption(d) { retry(d) }
    }

    // ---- signed in again with a new device key (docs/encrypted.md §16.6; SPEC 19.113) ----------------

    public static let sealAgain = "Not sent yet: you signed in again. It goes as soon as this phone is ready."
    /// Reactions, to-do steps and files waiting to be sealed by the new key, by rumor id (kv `dm-anew`).
    private var anew = [String: String]()
    private var anewRunning = false

    public static let tooOld = "Not sent: it was written more than a day before you signed in again. Try again sends it."
    /// Only what was written less than this before goes by itself (the lead, 2026-12-26).
    static let anewWithin = 86400
    /// What a late send can't harm: reactions, deletions and things made (a to-do, a comment, a poll, an
    /// expense, a group), and an edit of one's own message (`mayGoLate(_:_:me:target:)`). Everything else
    /// but messages sets something to a state (a to-do step, an event answer, a vote, settings): sent late
    /// it would beat what others did meanwhile.
    static let lateKinds: Set<Int> = [5, 7, 1068, 2100, 2103, 2110, 9007]
    /// What an edit (1010) may name to go late, when it is one's own: only its author edits a message.
    static let editedAlone: Set<Int> = [9, 14, DmFiles.kind, 1111]
    /// An edit is judged by what it names: a to-do (CH-106) or an expense is edited by others too, so an
    /// old edit of one sets a state. What it names is not known here: it doesn't go.
    static func mayGoLate(_ kind: Int, _ tags: [Tag], me: String, target: (String) -> (kind: Int, author: String)?) -> Bool {
        guard kind == Derive.editKind else { return lateKinds.contains(kind) }
        guard let id = tags.first(where: { $0.count > 1 && $0[0] == "e" })?[1], let t = target(id) else { return false }
        return t.author == me && editedAlone.contains(t.kind)
    }
    static let staleState = "older than a day when you signed in again: it could undo what others did meanwhile"

    /// Signed in again (`RemovedDevice.renew`), before the engine starts. What the old device key sealed is
    /// thrown away, never sent. A message written less than a day ago goes by itself: held as one that
    /// couldn't be encrypted (`retryHeld` seals it with the new key), a reaction, a to-do step or a file in
    /// `anew`. An older message is not sent: it stays where it was written with Try again, in a group too;
    /// an older step, answer or setting is dropped with a record in the log, and not counted.
    /// LOST: messages that don't go by themselves, or have nothing here to make them again from. LATE:
    /// messages that go now.
    public func sealAnew(now: Int = .now) -> (lost: Int, late: Int) {
        let jobs = engine.outboxItems()
        let sealed = jobs.filter { RemovedDevice.byDevice($0, account: me) }, rids = Set(sealed.compactMap(\.dm))
        var wraps = [String: String]()
        for o in jobs where o.wrapTo != nil { if let rid = o.dm { wraps[rid] = o.content } }
        var gone = sealed.map(\.localId), lost = 0
        // what an edit names: in a channel (what still waits too, under the id it has by now) …
        var named = [String: (kind: Int, author: String)](), asShown = [String: [Tag]]()
        for e in engine.snapshot() {
            named[e.id] = (e.kind, e.pubkey)
            if e.kind == Derive.editKind { asShown[e.id] = e.tags }
        }
        lock.lock()
        // … or in a conversation
        for (rid, r) in queued { named[rid] = (r.kind, r.pubkey) }
        for (rid, d) in items { named[rid] = (d.kind, d.mine && d.sharedBy == nil ? me : d.from) }
        // files not out yet
        for (id, q) in queue where now - q.createdAt >= DirectMessages.anewWithin { fileQueueCache?[id]?.old = true }
        let files = queue
        let oldFiles = Set(files.values.filter { $0.old == true }.map(\.key))
        for (rid, d) in items where d.mine && d.sharedBy == nil && d.held != true && [14, 1301, DmFiles.kind].contains(d.kind) && (d.pending == true || d.failed != nil) {
            guard rids.contains(rid) || now - d.at >= DirectMessages.anewWithin else { continue }
            let json = queued[rid].map(Sealed.json) ?? d.rumor ?? wraps[rid]
            if json == nil, !oldFiles.contains(rid) {
                // nothing to make it again from; one that had failed before already says why
                if rids.contains(rid) { items[rid]?.failed = DirectMessages.noCopy; items[rid]?.pending = false; lost += 1 }
                continue
            }
            if d.rumor == nil { items[rid]?.rumor = json }
            if now - d.at >= DirectMessages.anewWithin {
                items[rid]?.failed = DirectMessages.tooOld
                items[rid]?.pending = false
                if let e = d.emailId { reports[e] = DeliveryReport.next(reports[e], "failed", DirectMessages.tooOld) }
                gone += jobs.filter { $0.dm == rid }.map(\.localId)
                lost += 1
            } else if d.kind == DmFiles.kind {
                anew[rid] = json
            } else {
                items[rid]?.failed = DirectMessages.sealAgain
                items[rid]?.pending = false
            }
        }
        // reactions and to-do steps: no messages of their own
        var stale = Set<String>()
        for rid in Set(jobs.compactMap(\.dm)) where items[rid] == nil {
            guard let r = queued[rid] ?? wraps[rid].flatMap(NostrEvent.from(json:)) else { continue }
            if now - r.createdAt >= DirectMessages.anewWithin, !DirectMessages.mayGoLate(r.kind, r.tags, me: me, target: { named[$0] }) { stale.insert(rid) }
            else if rids.contains(rid) { anew[rid] = Sealed.json(r) }
        }
        let list = anew
        lock.unlock()
        for rid in stale {
            let all = jobs.filter { $0.dm == rid }
            if let first = all.first { engine.dropWithRecord(first, reason: DirectMessages.staleState) }
            gone += all.dropFirst().map(\.localId)
            gone.removeAll { $0 == all.first?.localId }
        }
        for id in Set(gone) { engine.cancel(id) }
        // a group that waits to be made keeps all its settings and people, in order: nobody else can have
        // changed it, and it must not arrive open although its maker closed it (§16.6)
        func group(_ o: OutboxItem) -> String? { o.tags.first { $0.count > 1 && $0[0] == "h" }?[1] }
        let made = Set(jobs.filter { $0.kind == 9007 && $0.target == .groups }.compactMap(group))
        let withGroup = Set(jobs.filter { [9000, 9001, 9002].contains($0.kind) && group($0).map(made.contains) == true }.map(\.localId))
        for o in jobs where o.dm == nil && o.http == nil && o.signed == nil && !withGroup.contains(o.localId) && now - o.createdAt >= DirectMessages.anewWithin
            && ![9, 1111].contains(o.kind) && !DirectMessages.mayGoLate(o.kind, asShown[o.localId] ?? o.tags, me: me, target: { named[$0] }) { engine.dropWithRecord(o, reason: DirectMessages.staleState) }
        for var o in jobs where o.dm == nil && o.target == .groups && [9, 1111].contains(o.kind) && o.status == .queued && now - o.createdAt >= DirectMessages.anewWithin {
            o.status = .failed
            o.error = DirectMessages.tooOld
            engine.put(o)
            lost += 1
        }
        db.set("dm-file-queue", files)
        db.set("dm-anew", list)
        save()
        let waiting = Set(engine.outboxItems().compactMap(\.dm)).union(list.keys).union(files.values.filter { $0.old != true }.map(\.key))
        var late = lock.withLock { items.values.filter { $0.mine && ($0.failed == DirectMessages.sealAgain || ($0.pending == true && waiting.contains($0.rid))) }.count }
        late += engine.outboxItems().filter { $0.dm == nil && $0.target == .groups && [9, 1111].contains($0.kind) && $0.status == .queued }.count
        return (lost, late)
    }
    var waitingAnew: Set<String> { lock.withLock { Set(anew.keys) } }

    /// Each as at its first send, with every check; what can't go yet waits for the next change.
    private func sendAnew() {
        lock.lock()
        guard !anew.isEmpty, !anewRunning else { lock.unlock(); return }
        anewRunning = true
        let list = anew.compactMap { NostrEvent.from(json: $0.value) }.sorted { $0.createdAt < $1.createdAt }
        lock.unlock()
        Task {
            for r in list {
                let others = Array(Set(r.tags.filter { $0.count > 1 && $0[0] == "p" }.map { $0[1] })).filter { $0 != me && isHex64($0) }.sorted()
                let conv = item(r.id)?.conv ?? MailThreads.nostrConv(author: me, pTags: others.isEmpty ? [me] : others, me: me)
                let silent: ((String) -> Bool)? = PersonalTodos.kinds.contains(r.kind) ? { p in ConvTodos.silentCopy(r, recipient: p) } : nil
                do { try await deliver(r, to: others, conv: conv, silentFor: silent) } catch { continue }
                let left = lock.withLock { () -> [String: String] in anew[r.id] = nil; return anew }
                db.set("dm-anew", left)
            }
            lock.withLock { anewRunning = false }
        }
    }

    /// Delete on a message that was never sent: gone from this device.
    public func dropUnsent(_ d: Dm) {
        guard heldByEncryption(d) else { return }
        lock.lock(); items[d.rid] = nil; lock.unlock()
        save()
    }

    /// An e-mail's events as they went out (kept for UI-69's Try again).
    private lazy var mailSent: [String: [NostrEvent]] = (db.get("dm-mail-sent", as: [String: [String]].self) ?? [:])
        .mapValues { $0.compactMap(NostrEvent.from(json:)) }

    /// UI-69: Try again on an e-mail the belfry didn't confirm publishes the same events again
    /// (same ids: the belfry sends a mail once per event). False: nothing kept to publish.
    @discardableResult
    public func republishUnconfirmed(_ d: Dm) -> Bool {
        lock.lock()
        let evs = mailSent[d.rid] ?? []
        guard d.kind == 1301, !evs.isEmpty else { lock.unlock(); return false }
        items[d.rid]?.pending = true
        if let e = d.emailId { reports[e] = DeliveryReport.next(reports[e], "queued", "Sending again…") }
        lock.unlock()
        for ev in evs { _ = engine.enqueueSigned(ev, target: .main, dm: d.rid) }
        save()
        return true
    }

    public func retry(_ d0: Dm) {
        var d = d0
        // MSG-82: an e-mail an earlier version kept without anything to send: made again first
        if let n = rebuildMail(d) { d = n }
        resetStale(d.rid)
        lock.lock()
        let triedBefore = items[d.rid]?.tries ?? 0
        items[d.rid]?.tries = triedBefore + 1
        lock.unlock()
        if d.kind == 1301, let e = d.emailId, lock.withLock({ reports[e]?.status }) == "unconfirmed", republishUnconfirmed(d) { return }
        if heldByEncryption(d), let rj = d.rumor, let rumor = NostrEvent.from(json: rj) {
            lock.lock(); items[d.rid]?.failed = nil; items[d.rid]?.pending = true; lock.unlock()
            save()
            if let e = d.emailId { lock.lock(); reports[e] = DeliveryReport.next(reports[e], "queued", "Sending…"); lock.unlock() }
            Task {
                do {
                    if d.kind == 1301 {
                        // an e-mail: to the bridge as when it was written (format 3: the belfry key, §10)
                        guard let b = bridge else { throw BelfryError.invalid("This belfry does not send e-mail yet.") }
                        try await deliver(rumor, to: [b], mail: true)
                    } else if Outside.isOutside(d.conv) {
                        try await deliverOutside(rumor)
                    } else {
                        try await deliver(rumor, to: MailThreads.peers(d.conv).filter { $0 != me }, conv: d.conv)
                    }
                    if let since = lock.withLock({ heldSince.removeValue(forKey: d.rid) }) {
                        engine.trace.note("held message out after \(SendTrace.secs(Date().timeIntervalSince(since)))")
                    }
                } catch {
                    if let h = error as? EncEngine.Held { engine.trace.note("still held · \(h.code)") }
                    let why = d.kind == 1301 ? DirectMessages.mailWhy(error) : ((error as? LocalizedError)?.errorDescription ?? "Not sent")
                    lock.lock()
                    items[d.rid]?.failed = why; items[d.rid]?.pending = false
                    if let e = d.emailId { reports[e] = DeliveryReport.next(reports[e], "failed", why) }
                    lock.unlock()
                    save()
                }
            }
            return
        }
        if d.kind == DmFiles.kind, d.failed == DirectMessages.tooOld, let json = d.rumor, !lock.withLock({ queue.values.contains { $0.key == d.rid } }) {
            // uploaded before this phone was signed out: only its rumor is sealed again
            lock.lock()
            items[d.rid]?.failed = nil; items[d.rid]?.pending = true
            anew[d.rid] = json
            let list = anew
            lock.unlock()
            db.set("dm-anew", list)
            save()
            sendAnew()
            return
        }
        if d.kind == DmFiles.kind { retryFile(d) }
        let jobs = engine.outboxItems().filter { $0.dm == d.rid }
        // nothing on this phone can send it (MSG-82): said so, never "Sending…" with nothing going
        if jobs.isEmpty, d.kind != DmFiles.kind {
            // its send is under way (made from its rumor a moment ago): counted, nothing more
            if d.rumor != nil, lock.withLock({ items[d.rid]?.pending == true }) { save(); return }
            lock.lock()
            items[d.rid]?.failed = DirectMessages.noCopy; items[d.rid]?.pending = false
            if let e = d.emailId { reports[e] = DeliveryReport.next(reports[e], "failed", DirectMessages.noCopy) }
            lock.unlock()
            save()
            return
        }
        for o in jobs { engine.retry(o.localId) }
        lock.lock()
        items[d.rid]?.failed = nil
        items[d.rid]?.pending = true
        if let e = d.emailId { reports[e] = DeliveryReport.next(reports[e], "queued", "Waiting for the connection") }
        lock.unlock()
        save()
    }

    /// Delivery reports (kind 7679) for my e-mails that have none yet.
    public func checkReports() async {
        await checkOutsideReports()
        guard let b = bridge, !engine.localOnly else { return }
        lock.lock()
        var open = items.values.filter { $0.mine && $0.emailId != nil && ["queued", "unconfirmed", nil].contains(reports[$0.emailId!]?.status) }.compactMap(\.emailId)
        // a channel's answers by e-mail, still waiting (sent: past the relay)
        let mine = Set(open)
        open += Set(channelMail.values).filter { !mine.contains($0) && reports[$0]?.sentAt != nil && ["queued", "unconfirmed"].contains(reports[$0]?.status) }
        lock.unlock()
        guard !open.isEmpty else { await checkOpened(); return }
        let found = await engine.query(.main, [["kinds": [7679], "authors": [b], "#r": Array(open.suffix(50))]])
        var changed = false
        for e in found {
            // a report sealed to my letterbox opens here; an old-style one through the signer
            let opened: String?
            if e.tag("lb") != nil { opened = sealed?.openReport(e) }
            else if let eph = e.tag("ephemeral-pubkey") { opened = try? await engine.signer.nip44Decrypt(peer: eph, payload: e.content) }
            else { opened = nil }
            guard let r = e.tag("r"), let text = opened,
                  let obj = JSON.parse(text) as? [String: Any], let status = obj["status"] as? String,
                  ["delivered", "failed", "delayed", "queued"].contains(status) else { continue }
            let fixed: String
            switch status {
            case "delivered": fixed = "Delivered."
            case "failed": fixed = "Not delivered: the receiving server refused it."
            case "delayed": fixed = "Delayed: the receiving server will be tried again."
            default: fixed = "Sent: waiting for the delivery report…"
            }
            lock.lock()
            let had = reports[r]
            let first = had?.reportAt == nil || had?.status != status
            reports[r] = DeliveryReport.next(had, status, fixed)
            if first { reports[r]?.reportAt = e.createdAt; reports[r]?.seenAt = Int.now }
            let rep = reports[r]
            lock.unlock()
            changed = true
            // where a wait was (MSG-82): accepted by the relay, the report written, and seen here
            if first, let rep { engine.trace.note("e-mail · report \(status): " + DeliveryReport.times(rep)) }
        }
        if changed { save() }
        await checkOpened()
    }

    /// The addresses an e-mail of mine went to (its rcpt-to tags), lower case, never my own.
    public func mailRecipients(_ rid: String) -> [String] {
        lock.lock(); let d = items[rid]; lock.unlock()
        guard let tags = d?.rumor.flatMap({ NostrEvent.from(json: $0) })?.tags else { return [] }
        let from = tags.first { $0.first == "mail-from" && $0.count > 1 }?[1].lowercased()
        return Array(Set(tags.filter { $0.first == "rcpt-to" && $0.count > 1 }.map { $0[1].lowercased() }.filter { $0 != from })).sorted()
    }

    /// The belfry's opened reports (kind 8577, docs/receipts.md §4) for my delivered e-mails of the
    /// last 30 days not yet opened by all: read like the 7679, one per recipient, first opening only.
    func checkOpened() async {
        let authors = Array(Set([bridge, engine.config.belfryKey].compactMap { $0 }.filter(isHex64)))
        guard !authors.isEmpty, !engine.localOnly, !receiptsOff else { return }
        let since = Int.now - 30 * 86400
        lock.lock()
        let ids = items.values.filter { d in
            guard d.mine, d.kind == 1301, d.at > since, let e = d.emailId, let r = reports[e], r.status == "delivered" else { return false }
            let n = d.rumor.flatMap { NostrEvent.from(json: $0) }?.tags.filter { $0.first == "rcpt-to" }.count ?? 1
            return (r.opened?.count ?? 0) < max(1, n)
        }.compactMap(\.emailId)
        lock.unlock()
        guard !ids.isEmpty else { return }
        let found = await engine.query(.main, [["kinds": [Receipts.openedKind], "authors": authors, "#r": Array(ids.suffix(50))]])
        var changed = false
        for e in found {
            let opened: String?
            if e.tag("lb") != nil { opened = sealed?.openReport(e) }
            else if let eph = e.tag("ephemeral-pubkey") { opened = try? await engine.signer.nip44Decrypt(peer: eph, payload: e.content) }
            else { opened = nil }
            guard let r = e.tag("r"), let text = opened, let obj = JSON.parse(text) as? [String: Any],
                  obj["status"] as? String == "opened", let who = (obj["recipient"] as? String)?.lowercased(), !who.isEmpty else { continue }
            let at = (obj["opened_at"] as? NSNumber)?.intValue ?? e.createdAt
            lock.lock()
            if var rep = reports[r], rep.opened?[who] == nil {
                var o = rep.opened ?? [:]
                o[who] = at
                rep.opened = o
                reports[r] = rep
                changed = true
            }
            lock.unlock()
        }
        if changed { save() }
    }

    /// Where a new conversation goes: a member (name, nip05, hex key) or an e-mail address.
    /// A name at this belfry's own domain is a member until the belfry itself says there is no
    /// such name: while that lookup fails (offline, an error), nothing is opened as e-mail (it
    /// would leave unsealed, through the bridge, to somebody who has a letterbox): it throws,
    /// and the text typed stays.
    public static let cantLookUp = "This address could not be checked just now. Try again."
    /// The lead, 2026-12-08: until outside DMs exist (10050 delivery and a way back), a key this
    /// belfry doesn't know opens nothing that could never arrive.
    public static let notMember = "Messages to people outside this belfry aren't possible yet."
    /// MSG-94: does this belfry know KEY (member, agent or guest)? What the phone knows first, then
    /// POST /whois; nil = no answer (never a guess). Set by the app; unset (tests): known.
    public var isKnown: ((String) async -> Bool?)?
    func known(_ pk: String) async -> Bool? {
        if pk == me { return true }
        guard let ask = isKnown else { return true }
        // nil stays nil: no answer is never read as "known"
        return await ask(pk)
    }
    var lookUp: (String, String) async -> Discovery.Nip05Answer = { await Discovery.nip05Answer(name: $0, domain: $1, session: DirectMessages.quick) }
    /// This belfry's names: its domain, the name it goes by and those it still answers under.
    var ownDomains: Set<String> {
        let c = engine.config
        return Set(([c.domain] + [c.primary].compactMap { $0 } + (c.also ?? [])).map { $0.lowercased() })
    }

    /// A NIP-05 lookup made while someone waits on Next: an answer in 6 s or none.
    static let quick: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 6
        c.timeoutIntervalForResource = 8
        return URLSession(configuration: c)
    }()

    public func conv(for input: String, people: [(pubkey: String, name: String, nip05: String?)]) async throws -> String? {
        let v = input.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let hit = people.first(where: { $0.nip05?.lowercased() == v || $0.name.lowercased() == v }) { return "n:" + hit.pubkey }
        // MSG-94 (the lead, 2026-12-08): a key from anywhere but this belfry's own names opens a
        // direct message only when this belfry knows it (member, agent or guest)
        if let pk = isHex64(v) ? v : Bech32.pubkey(npub: v) {
            switch await known(pk) {
            case true?: return "n:" + pk
            case false?: throw BelfryError.invalid(DirectMessages.notMember)
            case nil: throw BelfryError.invalid(DirectMessages.cantLookUp)
            }
        }
        // a bare domain is its NIP-05 "_" name (xavierdamman.com = _@xavierdamman.com): a direct message or nothing
        if Rx("^[a-z0-9-]+(\\.[a-z0-9-]+)+$").test(v) {
            guard !engine.localOnly else { return nil }
            switch await lookUp("_", v) {
            case .key(let pk):
                if ownDomains.contains(v) { return "n:" + pk }
                switch await known(pk) {
                case true?: return "n:" + pk
                case false?: throw BelfryError.invalid(DirectMessages.notMember)
                case nil: throw BelfryError.invalid(DirectMessages.cantLookUp)
                }
            case .none: return nil
            case .failed: throw BelfryError.invalid(DirectMessages.cantLookUp)
            }
        }
        guard let m = Rx("^([^@\\s]+)@([^@\\s]+\\.[^@\\s]+)$").first(v), let name = m[1], let domain = m[2] else { return nil }
        guard !engine.localOnly else { return "m:" + v }
        // name@domain: a NIP-05 name there opens a direct message (Xavier, 2026-12-08), else it is an e-mail
        switch await lookUp(name, domain) {
        case .key(let pk) where ownDomains.contains(domain): return "n:" + pk
        case .key(let pk):
            // a name elsewhere: a direct message only to someone this belfry knows, else an e-mail
            switch await known(pk) {
            case true?: return "n:" + pk
            case false?: break
            case nil: throw BelfryError.invalid(DirectMessages.cantLookUp)
            }
        // this belfry's own names are never e-mailed by mistake when the lookup fails
        // (its other names too: belfry.json domains, primary and also)
        case .failed where ownDomains.contains(domain): throw BelfryError.invalid(DirectMessages.cantLookUp)
        case .failed, .none: break
        }
        return "m:" + v
    }

    /// Demo mode: an e-mail arrives from SENDER as the belfry would deliver it.
    public func demoMail(bridgeSecret: Data, sender: String, subject: String, text: String, at: Int, files: [MailPart] = []) async throws {
        let bridgeSigner = try LocalSigner(secret: bridgeSecret)
        bridge = bridgeSigner.pubkey
        let head = "From: \(sender)\r\nTo: \(myAddress ?? "me@demo")\r\nSubject: \(subject)\r\nMessage-ID: <\(UUID().uuidString)@example.org>\r\n"
        var raw = head + "Content-Type: text/plain; charset=utf-8\r\n\r\n\(text)\r\n"
        if !files.isEmpty {
            // attachments: a multipart/mixed, each file base64
            raw = head + "MIME-Version: 1.0\r\nContent-Type: multipart/mixed; boundary=\"demo-b\"\r\n\r\n--demo-b\r\nContent-Type: text/plain; charset=utf-8\r\n\r\n\(text)\r\n"
            for f in files {
                raw += "--demo-b\r\nContent-Type: \(f.type); name=\"\(f.name)\"\r\nContent-Disposition: attachment; filename=\"\(f.name)\"\r\nContent-Transfer-Encoding: base64\r\n\r\n"
                raw += f.data.base64EncodedString(options: [.lineLength76Characters, .endLineWithCarriageReturn, .endLineWithLineFeed]) + "\r\n"
            }
            raw += "--demo-b--\r\n"
        }
        var tags: [Tag] = [["email-id", UUID().uuidString], ["mail-from", MIME.address(sender).address], ["p", me], ["subject", subject], ["belfry-auth", "pass"]]
        // with files it is a large e-mail (too big for a gift wrap): the rumor is empty and names
        // the stored copy, which the demo keeps on the device instead of a file server
        let large = !files.isEmpty
        if large {
            tags += [["x", Crypto.sha256(Data(raw.utf8)).hex], ["url", "https://blossom.demo.belfry.sh/" + Crypto.sha256(Data(raw.utf8)).hex],
                     ["decryption-key", Data(repeating: 1, count: 32).base64EncodedString()], ["decryption-nonce", Data(repeating: 2, count: 12).base64EncodedString()]]
        }
        let rumor = GiftWrap.rumor(kind: 1301, pubkey: bridgeSigner.pubkey, tags: tags, content: large ? "" : raw, createdAt: at)
        if large { keepMail(raw, for: rumor.id) }
        let w = try await GiftWrap.wrap(rumor, to: me, signer: bridgeSigner)
        engine.add([w], verify: false)
    }

    /// The large e-mails not opened yet (the newest ten): fetched and opened, so the list shows
    /// their text and they open offline afterwards.
    public func openLargeMails() async {
        lock.lock()
        let list = items.values.filter { $0.large != nil && $0.raw == nil && $0.attachments == nil }.sorted { $0.at > $1.at }.prefix(10)
        lock.unlock()
        for d in list { _ = await mail(d) }
    }

    /// Demo mode: a message of mine in CONV that is not out yet (the send line's screenshots).
    public func demoPending(conv: String, text: String, at: Int) {
        let rumor = GiftWrap.rumor(kind: 14, pubkey: me, tags: [["p", String(conv.dropFirst(2))]], content: text, createdAt: at)
        var d = Dm(rid: rumor.id, conv: conv, from: me, mine: true, at: at, kind: 14, text: text)
        d.pending = true
        lock.lock(); items[rumor.id] = d; lock.unlock()
        save()
    }

    /// Demo mode: a NIP-17 message from FROM.
    @discardableResult
    public func demoDM(from: LocalSigner, text: String, at: Int, reaction: String? = nil, others: [String] = [], root: String? = nil) async throws -> String {
        let rumor = GiftWrap.rumor(kind: 14, pubkey: from.pubkey, tags: ([me] + others).map { ["p", $0] } + (root.map { [DmThreads.rootTag($0)] } ?? []), content: text, createdAt: at)
        let w = try await GiftWrap.wrap(rumor, to: me, signer: from)
        engine.add([w], verify: false)
        // the demo's own reaction to it (wrapped to me like any other)
        if let reaction {
            let r = GiftWrap.rumor(kind: 7, pubkey: me, tags: DmReactions.addTags(message: rumor.id, author: from.pubkey, participants: [from.pubkey, me], me: me), content: reaction, createdAt: at + 60)
            engine.add([try await GiftWrap.wrap(r, to: me, signer: engine.signer)], verify: false)
        }
        return rumor.id
    }

    /// Demo mode: the messages of CONV as history shared by BY.
    public func demoShared(conv: String, by: String) {
        lock.lock()
        for (k, d) in items where d.conv == conv { items[k]?.sharedBy = by }
        lock.unlock()
        save()
    }

    /// Demo mode: the message TEXT of CONV came the old way after the conversation was sealed.
    public func demoUnsealed(conv: String, text: String) {
        lock.lock()
        for (k, d) in items where d.conv == conv && d.text == text { items[k]?.unsealed = true }
        lock.unlock()
        save()
    }

    /// Demo mode: a conversation's to-do rumor by anyone of its people (CH-103 boards), kept as if
    /// it had come in its 8572.
    public func demoTodo(_ r: NostrEvent) {
        guard keepTodo(r) else { return }
        lock.lock(); personal[r.id] = Sealed.json(r); lock.unlock()
        save()
    }

    /// Demo mode: a NIP-17 message of mine to TO (my own copy of it).
    public func demoSent(to: String, text: String, at: Int, others: [String] = [], root: String? = nil) async throws {
        let rumor = GiftWrap.rumor(kind: 14, pubkey: me, tags: ([to] + others).map { ["p", $0] } + (root.map { [DmThreads.rootTag($0)] } ?? []), content: text, createdAt: at)
        engine.add([try await GiftWrap.wrap(rumor, to: me, signer: engine.signer)], verify: false)
    }
}
