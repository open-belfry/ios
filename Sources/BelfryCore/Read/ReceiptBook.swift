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

    struct Entry: Codable, Equatable { var r: Receipt; var at: Int }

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
            guard let g = Receipts.groupOf(e), let r = Receipts.receipt(of: e.tags) else { continue }
            let had = book[g]?[e.pubkey]
            let newer = had.map { e.createdAt >= $0.at } ?? true
            let merged = Receipts.merge(had?.r, r, nextIsNewer: newer)
            let next = Entry(r: merged, at: max(had?.at ?? 0, e.createdAt))
            if next != had { book[g, default: [:]][e.pubkey] = next; changed.insert(g) }
        }
        let snapshot = changed.isEmpty ? nil : book
        lock.unlock()
        if let snapshot { db?.set(ReceiptBook.kBook, snapshot) }
        for g in changed { onChange?(g) }
        return changed
    }

    /// Everyone's receipt in GROUP, by author (the caller keeps only the group's members).
    public func receipts(_ group: String) -> [String: Receipt] {
        lock.lock(); defer { lock.unlock() }
        return (book[group] ?? [:]).mapValues(\.r)
    }

    /// AUTHOR has written a receipt somewhere: their app sends them ("Not picked up yet" only then).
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
