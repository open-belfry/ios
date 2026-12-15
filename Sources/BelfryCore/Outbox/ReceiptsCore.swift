import Foundation

// The ticks' rule (open-belfry/server docs/receipts.md, MSG-80…86), pure: a port of the web's
// src/core/receiptscore.ts (open-belfry/chat d64633e), checked by vectors/receipts.json. No I/O:
// the app gathers the receipts and calls `Receipts.mark`.

/// One person's receipt for one group or conversation: the highest values ever seen (§2 "up to").
public struct Receipt: Hashable, Sendable, Codable {
    public enum Read: Hashable, Sendable, Codable {
        case at(Int)
        case off
        var value: Int { if case .at(let v) = self { return v }; return 0 }
    }
    public var delivered: Int
    public var read: Read
    public var threads: [String: Int]

    public init(delivered: Int = 0, read: Read = .at(0), threads: [String: Int] = [:]) {
        self.delivered = delivered; self.read = read; self.threads = threads
    }
}

public struct ReceiptMarkInput: Sendable {
    public enum Where: String, Sendable { case channel, people, privateGroup = "private-group", note, email }
    public enum Sent: String, Sendable { case queued, ok, failed }
    public struct Email: Sendable {
        public var status: String?
        public var recipients: [String]
        public var opened: [String]
        public init(status: String?, recipients: [String], opened: [String] = []) {
            self.status = status; self.recipients = recipients; self.opened = opened
        }
    }
    public var `where`: Where
    public var sent: Sent
    public var at: Int
    public var threadRoot: String?
    public var others: [String]
    public var agents: [String] = []
    public var reading: [String] = []
    public var members: Int?
    public var receipts: [String: Receipt] = [:]
    public var myReceiptsOff = false
    public var email: Email?
    /// Notes (MSG-106): the device that sealed the note; `receipts` are keyed by device there.
    public var sentBy: String?
    /// Notes: the devices on my CURRENT list; a receipt sealed by any other device (one removed)
    /// never counts. nil: not given (vectors written before this rule); the app always gives it.
    public var myDevices: Set<String>?

    public init(where w: Where, sent: Sent, at: Int, others: [String]) {
        self.where = w; self.sent = sent; self.at = at; self.others = others
    }
}

public enum Receipts {
    /// The groups relay's receipt (§2): one addressable event per person per group.
    public static let groupKind = 38576
    /// A private receipt's rumor (§3).
    public static let privateKind = 8576
    /// The gate of receipts.md §3 on SENDING 8576 (people conversations and private groups).
    /// Open since 2026-12-04, the owner's word ("It's turn on by default so yes i expect it to
    /// work"). Reading is always on. Nothing else reads this switch.
    public static var privateSending = true
    /// The outer tag of every event that carries a receipt (§3), beside ["silent", "1"].
    public static let outerTag: Tag = ["receipt", "1"]

    /// The outer tags of a receipt's copy from those the same copy of a message has (§3;
    /// vectors/receipt-copies.json): the same tags in the same order, then ["silent", "1"] unless
    /// it is there already (my own copy of a message is silent too), then ["receipt", "1"].
    public static func outerTags(_ message: [Tag]) -> [Tag] {
        message + (message.contains(Sealed.silentTag) ? [] : [Sealed.silentTag]) + [outerTag]
    }

    /// A private receipt's rumor tags (§3): the conversation's own tags as on a message (the p
    /// tags; in a private group the h tag), then the values.
    public static func rumorTags(place: [Tag], _ r: Receipt) -> [Tag] { place + valueTags(r) }

    /// The values of a private receipt (§3): delivered and read, no threads.
    public static func valueTags(_ r: Receipt) -> [Tag] {
        var t: [Tag] = [["delivered", String(r.delivered)]]
        switch r.read {
        case .off: t.append(["read", "off"])
        case .at(let v): t.append(["read", String(v)])
        }
        return t
    }

    /// §3: the people conversation a receipt belongs to, as this device names it: its people are
    /// exactly the p tags plus the author, I am one of them, and it is one of HAVE (a receipt never
    /// creates a conversation). Not Notes, not e-mail.
    public static func peopleConv(_ rumor: NostrEvent, me: String, have: Set<String>) -> String? {
        guard rumor.kind == privateKind, rumor.tag("h") == nil else { return nil }
        let p = rumor.tagValues("p")
        let all = Set(p + [rumor.pubkey])
        guard all.contains(me), all.count > 1, all.allSatisfy(isHex64) else { return nil }
        let conv = MailThreads.nostrConv(author: rumor.pubkey, pTags: p, me: me)
        return have.contains(conv) && !MailThreads.isMail(conv) ? conv : nil
    }
    /// A Notes receipt (§3, MSG-106): written by me, its one p = me, no h.
    public static func isNoteReceipt(_ rumor: NostrEvent, me: String) -> Bool {
        rumor.kind == privateKind && rumor.pubkey == me && rumor.tag("h") == nil && rumor.tagValues("p") == [me]
    }

    /// What THIS device answers in Notes (MSG-106): delivered = the newest note it has from my other
    /// devices; read = the newest of those at or before SHOWN, this device's own mark of what it
    /// put on screen (never the synced read state: one device reading is not every device reading).
    /// nil: nothing from another device here.
    public static func noteReceipt(notes: [(at: Int, device: String?)], myDevice: String, shown: Int) -> Receipt? {
        let theirs = notes.filter { $0.device != nil && $0.device != myDevice }.map(\.at)
        guard let delivered = theirs.max() else { return nil }
        return Receipt(delivered: delivered, read: .at(theirs.filter { $0 <= shown }.max() ?? 0))
    }

    /// The belfry's e-mail opened report (§4).
    public static let openedKind = 8577
    public static let maxMembers = SendMark.receiptsLimit

    /// MSG-109 (receipts.md §1, server da0ab86): in a people conversation whose other participants
    /// are all agents, the agents' receipts count for the ticks. Groups and channels: never.
    public static func agentsCount(_ m: ReceiptMarkInput) -> Bool {
        // a reading guest never makes it mixed (Android's reading, the web's since chat a10a571)
        let agents = Set(m.agents), reading = Set(m.reading)
        let others = m.others.filter { !reading.contains($0) }
        return m.where == .people && !others.isEmpty && others.allSatisfy { agents.contains($0) }
    }

    public static func mark(_ m: ReceiptMarkInput) -> SendMark {
        switch m.sent {
        case .failed: return .failed
        case .queued: return .clock
        case .ok: break
        }
        if m.where == .note {
            // MSG-106 (receipts.md §3): per device of mine; the sending device never counts; the
            // Read receipts setting does not apply. Two = another device has it, blue = one showed it.
            // a note whose device isn't known (kept before this was read) shows no more than one tick
            guard let by = m.sentBy else { return .one }
            let others = m.receipts.filter { $0.key != by && (m.myDevices?.contains($0.key) ?? true) }.values
            let read = others.contains { $0.read.value >= m.at }
            if read { return .read }
            return others.contains { $0.delivered >= m.at } ? .two : .one
        }
        if m.where == .email {
            guard let e = m.email else { return .one }
            if e.status == "failed" { return .failed }
            if e.status != "delivered" { return .one }
            if m.myReceiptsOff { return .two }
            let to = e.recipients.map { $0.lowercased() }
            let opened = Set(e.opened.map { $0.lowercased() })
            let n = to.filter { opened.contains($0) }.count
            return !to.isEmpty && n == to.count ? .read : n > 0 ? .someRead : .two
        }
        if (m.where == .channel || m.where == .privateGroup) && (m.members ?? 0) > maxMembers { return .one }
        // MSG-109 (§1): agents never count, except in a people conversation where every other
        // participant is an agent (a DM with an agent): there they count like people
        let skip = Set((Receipts.agentsCount(m) ? [] : m.agents) + m.reading)
        let people = m.others.filter { !skip.contains($0) }
        let delivered = people.filter { (m.receipts[$0]?.delivered ?? 0) >= m.at }
        if delivered.isEmpty { return .one }
        if m.myReceiptsOff { return .two }
        // "everyone": those who share read receipts; someone never seen counts as not read (§2)
        let everyone = people.filter { m.receipts[$0]?.read != .off }
        if everyone.isEmpty { return .two }
        func upTo(_ p: String) -> Int {
            guard let r = m.receipts[p], r.read != .off else { return 0 }
            if let root = m.threadRoot { return r.threads[root] ?? 0 }
            return r.read.value
        }
        let read = everyone.filter { upTo($0) >= m.at }.count
        return read == everyone.count ? .read : read > 0 ? .someRead : .two
    }

    /// The values a 38576 / 8576 carries (§2, §3); nil when it carries none it could use.
    public static func receipt(of tags: [Tag]) -> Receipt? {
        func num(_ v: String?) -> Int? {
            guard let v, (1...12).contains(v.count), v.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
            return Int(v)
        }
        let d = num(tags.first { $0.first == "delivered" && $0.count > 1 }?[1])
        let rv = tags.first { $0.first == "read" && $0.count > 1 }?[1]
        let read: Receipt.Read? = rv == "off" ? .off : num(rv).map { .at($0) }
        var threads = [String: Int]()
        for t in tags where t.first == "thread" && t.count > 2 && isHex64(t[1]) && threads.count < 20 {
            if let v = num(t[2]) { threads[t[1]] = v }
        }
        if d == nil && read == nil && threads.isEmpty { return nil }
        return Receipt(delivered: d ?? 0, read: read ?? .at(0), threads: threads)
    }

    /// Readers keep, per author, the highest values ever seen (§2: two devices can race; a lower
    /// value is never a step back). `read: off` from the NEWER copy wins (a setting, not a value).
    public static func merge(_ had: Receipt?, _ next: Receipt, nextIsNewer: Bool = true) -> Receipt {
        guard let had else { return next }
        var threads = had.threads
        for (k, v) in next.threads { threads[k] = max(threads[k] ?? 0, v) }
        let read: Receipt.Read
        switch (had.read, next.read) {
        case (_, .off): read = nextIsNewer ? .off : had.read
        case (.off, .at): read = nextIsNewer ? next.read : .off
        case (.at(let a), .at(let b)): read = .at(max(a, b))
        }
        return Receipt(delivered: max(had.delivered, next.delivered), read: read, threads: threads)
    }

    /// A device writes when a value moves forward, never an equal receipt again (§2, §3).
    public static func movesForward(sent: Receipt?, now: Receipt) -> Bool {
        guard let sent else { return now.delivered > 0 || now.read == .off || now.read.value > 0 || !now.threads.isEmpty }
        if now.delivered > sent.delivered { return true }
        if now.read != sent.read && (now.read == .off || sent.read == .off || now.read.value > sent.read.value) { return true }
        return now.threads.contains { $0.value > (sent.threads[$0.key] ?? 0) }
    }

    /// Only a message from someone else moves my receipt (kind 9 or 1111 not mine) (§2).
    public static func triggers(kind: Int, mine: Bool) -> Bool { !mine && (kind == 9 || kind == 1111) }

    /// §3: a private receipt belongs to the conversation whose people are exactly its p tags plus
    /// its author; it never creates one. That conversation's key ("a,b,c" sorted) or nil.
    public static func conversation(p: [String], author: String, known: [[String]]) -> String? {
        func key(_ l: [String]) -> String { Set(l).sorted().joined(separator: ",") }
        let want = key(p + [author])
        return known.contains { key($0) == want } ? want : nil
    }

    /// §2: a 38576 counts only with h = d (a copy without h, or with another h, is ignored).
    public static func groupOf(_ e: NostrEvent) -> String? {
        guard e.kind == groupKind, let d = e.tag("d"), !d.isEmpty, e.tag("h") == d else { return nil }
        return d
    }

    /// The tags of my 38576 for GROUP (§2): d and h always, then the values.
    public static func groupTags(_ group: String, _ r: Receipt) -> [Tag] {
        var t: [Tag] = [["d", group], ["h", group], ["delivered", String(r.delivered)]]
        switch r.read {
        case .off: t.append(["read", "off"])
        case .at(let v): t.append(["read", String(v)])
        }
        for (root, v) in r.threads.sorted(by: { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }).prefix(20) {
            t.append(["thread", root, String(v)])
        }
        return t
    }
}
