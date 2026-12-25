import Foundation

// When this device asks for somebody's lists of devices because something of theirs waits for them
// (docs/encrypted.md §28). At once the first time; one read answers for everything that waits at
// that moment, of every author in it. A device on no list never makes the phone ask without end:
// the reads for one author come further and further apart until their list changes, and all reads
// together keep a distance, whoever sends how much.

struct ListAsks: Sendable {
    /// Seconds after the first, second, third… read of an author's lists that changed nothing.
    static let gaps: [Double] = [10, 30, 120, 600]
    static let atOnce = 200, mostWaiting = 2000, apart = 1.0

    private struct Read { var last: Double, times: Int, newest: String? }
    private var reads = [String: Read]()
    private var due = [String: (at: Double, newest: String?)]()
    private var lastBatch = -Double.infinity

    /// Something of ACCOUNT waits. NEWEST: the id of their newest list held here.
    mutating func want(_ account: String, newest: String?, now: Double) {
        guard due[account] != nil || due.count < ListAsks.mostWaiting else { return }
        var at = now
        if let r = reads[account] {
            if r.newest != newest || now - r.last > 3600 { reads[account] = nil } // their list changed: at once again
            else { at = max(now, r.last + ListAsks.gaps[min(r.times, ListAsks.gaps.count) - 1]) }
        }
        due[account] = (min(at, due[account]?.at ?? at), newest)
    }
    /// The relay did not answer.
    mutating func failed(_ accounts: [String], now: Double) {
        for a in accounts { due[a] = (max(now + 30, due[a]?.at ?? 0), reads[a]?.newest) }
    }
    /// The accounts to read now, in one question; they count as read from now on.
    mutating func next(now: Double) -> [String] {
        guard now >= lastBatch + ListAsks.apart else { return [] }
        let list = Array(due.filter { $0.value.at <= now }.keys.sorted().prefix(ListAsks.atOnce))
        guard !list.isEmpty else { return [] }
        lastBatch = now
        for a in list { reads[a] = Read(last: now, times: (reads[a]?.times ?? 0) + 1, newest: due[a]?.newest); due[a] = nil }
        if reads.count > 5000 { reads = reads.filter { now - $0.value.last < 3600 } }
        return list
    }
    /// When `next` has something, nil when nothing waits.
    var nextAt: Double? { due.values.map(\.at).min().map { max($0, lastBatch + ListAsks.apart) } }
}
