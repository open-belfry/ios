import Foundation

/// MSG-107: the rows that open a new local day, where a conversation draws its date line (as a
/// channel does, and as Android does in every conversation): the first row, then each row on
/// another day than the row before it.
public enum DayStarts {
    /// ITEMS as (id, created_at) in the order they are drawn.
    public static func of(_ items: [(id: String, at: Int)], calendar: Calendar = .current) -> Set<String> {
        var out = Set<String>()
        var last: DateComponents?
        for i in items {
            let d = calendar.dateComponents([.year, .month, .day], from: Date(timeIntervalSince1970: TimeInterval(i.at)))
            if d != last { out.insert(i.id) }
            last = d
        }
        return out
    }
}
