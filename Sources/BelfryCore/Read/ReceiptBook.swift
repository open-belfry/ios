import Foundation

// The channels' receipts (open-belfry/server docs/receipts.md §2): every 38576 the groups relay
// gives, kept per group and author at the highest values ever seen (two devices can race: a
// lower copy is never a step back), in the store so the ticks show at once offline. Also what this
// device last wrote per group, so an equal receipt is never sent again (kept across restarts).

public final class ReceiptBook: @unchecked Sendable {
    public static let kBook = "receipts-book"
    public static let kSent = "receipts-sent"
    /// Debounce, gap per group, gap between groups (§2).
    public static let debounce: TimeInterval = 3
    public static let groupGap: TimeInterval = 10
    public static let anyGap: TimeInterval = 1
    /// Only groups with messages of someone else in the last 7 days get a receipt (§2).
    public static let recent = 7 * 86400

    /// R: the highest values; AT: the newest copy's date; DS / RS: [value, date of the copy that
    /// first carried it] for delivered and read (the times the sheet shows: when a value covering a
    /// message first came, the newest 40 steps).
    struct Entry: Codable, Equatable {
        var r: Receipt; var at: Int
        var ds: [[Int]]? = nil
        var rs: [[Int]]? = nil
    }

    private let db: Database?
    private let lock = NSLock()
    private var book: [String: [String: Entry]]
    private var sent: [String: Receipt]
    private var dirty = false
    /// Told with the group whose receipts changed (any thread).
    public var onChange: ((String) -> Void)?

    public init(db: Database?) {
        self.db = db
        book = db?.get(ReceiptBook.kBook, as: [String: [String: Entry]].self) ?? [:]
        sent = db?.get(ReceiptBook.kSent, as: [String: Receipt].self) ?? [:]
    }

    /// Takes the 38576 of LIST (h = d, values it can use); returns the groups that changed.
    @discardableResult
    public func take(_ list: [NostrEvent]) -> Set<String> {
        var changed = Set<String>()
        lock.lock()
        for e in list {
            // a private group's receipt (§3): the 8576 opened from its 8572, never one the relay
            // gave in the clear (an opened rumor has no signature; relay events always have one)
            let g: String
            if let x = Receipts.groupOf(e) { g = x }
            else if e.kind == Receipts.privateKind, e.sig.isEmpty, let h = e.tag("h"), !h.isEmpty { g = h }
            else { continue }
            guard let r = Receipts.receipt(of: e.tags) else { continue }
            if put(g, e.pubkey, r, e.createdAt) { changed.insert(g) }
        }
        let snapshot = changed.isEmpty ? nil : book
        lock.unlock()
        if let snapshot { db?.set(ReceiptBook.kBook, snapshot) }
        for g in changed { onChange?(g) }
        return changed
    }

    /// Under the lock: R of AUTHOR in KEY, dated AT; true when it changed something.
    private func put(_ g: String, _ author: String, _ r: Receipt, _ at: Int) -> Bool {
        let had = book[g]?[author]
        let newer = had.map { at >= $0.at } ?? true
        let merged = Receipts.merge(had?.r, r, nextIsNewer: newer)
        var next = Entry(r: merged, at: max(had?.at ?? 0, at), ds: had?.ds, rs: had?.rs)
        if merged.delivered > (had?.r.delivered ?? 0) { next.ds = Array(((had?.ds ?? []) + [[merged.delivered, at]]).suffix(40)) }
        if case .at(let v) = merged.read, v > (had?.r.read.value ?? 0) { next.rs = Array(((had?.rs ?? []) + [[v, at]]).suffix(40)) }
        if next == had { return false }
        book[g, default: [:]][author] = next
        return true
    }

    /// A people conversation's key in the book (never a group's id: those have no colon first).
    public static func conv(_ conv: String) -> String { "d|" + conv }

    /// A receipt opened from people conversation CONV (§3), written by AUTHOR at AT.
    @discardableResult
    public func take(conv: String, author: String, receipt r: Receipt, at: Int) -> Bool {
        let key = ReceiptBook.conv(conv)
        lock.lock()
        let changed = put(key, author, r, at)
        let snapshot = changed ? book : nil
        lock.unlock()
        if let snapshot { db?.set(ReceiptBook.kBook, snapshot) }
        if changed { onChange?(key) }
        return changed
    }

    /// Everyone's receipt in GROUP, by author (the caller keeps only the group's members).
    public func receipts(_ group: String) -> [String: Receipt] {
        lock.lock(); defer { lock.unlock() }
        return (book[group] ?? [:]).mapValues(\.r)
    }

    /// AUTHOR has written a receipt somewhere: their app sends them ("Not picked up yet" only then).
    /// When AUTHOR's receipt in GROUP first reached AT (delivered, or read): the date of the copy
    /// that carried the first value at or past it; nil when unknown.
    public func reached(_ group: String, _ author: String, _ at: Int, read: Bool) -> Int? {
        lock.lock(); defer { lock.unlock() }
        guard let e = book[group]?[author] else { return nil }
        return (read ? e.rs : e.ds)?.first { $0.count == 2 && $0[0] >= at }?[1]
    }

    /// (AUTHOR's own receipts of people conversations count too.)
    public func hasWritten(_ author: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return book.values.contains { $0[author] != nil }
    }

    /// What this device should write for GROUP now: my values (LOCAL) over the highest copy the
    /// relay holds of mine (another device may be ahead); nil when nothing moved forward since the
    /// last one this device sent.
    public func due(_ group: String, me: String, local: Receipt) -> Receipt? {
        lock.lock(); defer { lock.unlock() }
        let mine = Receipts.merge(book[group]?[me]?.r, local)
        return Receipts.movesForward(sent: sent[group], now: mine) ? mine : nil
    }

    /// GROUP's receipt R was queued.
    public func didSend(_ group: String, _ r: Receipt) {
        lock.lock()
        sent[group] = r
        let s = sent
        lock.unlock()
        db?.set(ReceiptBook.kSent, s)
    }
}

public extension Receipts {
    /// My receipt for GROUP from what this device holds: delivered = the newest event of the group
    /// it received, read = the read state's mark for the channel (`c`), threads = its marks of the
    /// group's threads (the 20 most recent); `off` when my read receipts are off (§5).
    static func mine(newest: Int, read: Int, threads: [String: Int], off: Bool) -> Receipt {
        let top = threads.filter { $0.value > 0 }.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }.prefix(20)
        return Receipt(delivered: newest, read: off ? .off : .at(read), threads: off ? [:] : Dictionary(uniqueKeysWithValues: top.map { ($0.key, $0.value) }))
    }
}
