import Foundation

// Activity runs (CH-85, Channels canvas v30: channels/activity-folded, activity-expanded; note
// n-ch-activity): FOUR or more similar lines in a row by one author fold into one line ("Dev's agent
// made 27 to-dos", "Ben marked 4 to-dos done"); joins by anyone fold the same way ("5 people
// joined"). One, two or three stay plain lines. A message in between, or a new day, ends the run.
// On the device only: nothing new on the wire.

public struct ActivityRun: Hashable, Sendable, Identifiable {
    public enum Kind: Hashable, Sendable {
        /// one author, one verb (Activity.madeTodo, .finished, .going, .maybe, .voted)
        case actions(who: String, verb: String)
        case joins
    }
    public let kind: Kind
    public let rows: [FeedRow]
    public var id: String { "run:" + (rows.first?.id ?? "") }
    public var newDay: Bool { rows.first?.newDay ?? false }
    public var at: Int { rows.last?.item.at ?? 0 }
    public var count: Int { rows.count }
    public var activities: [Activity] { rows.compactMap { if case .action(let a) = $0.item { return a } else { return nil } } }
}

public enum FeedEntry: Hashable, Sendable, Identifiable {
    case row(FeedRow)
    case run(ActivityRun)
    public var id: String {
        switch self {
        case .row(let r): return r.id
        case .run(let r): return r.id
        }
    }
}

public enum ActivityRuns {
    public static let min = 4

    static func key(_ r: FeedRow) -> ActivityRun.Kind? {
        switch r.item {
        case .action(let a) where a.own == nil && !a.verb.isEmpty: return .actions(who: a.who, verb: a.verb)
        case .join: return .joins
        default: return nil
        }
    }

    /// ROWS with every run of at least MIN similar lines folded into one entry.
    public static func fold(_ rows: [FeedRow], min: Int = ActivityRuns.min) -> [FeedEntry] {
        var out = [FeedEntry]()
        var i = 0
        while i < rows.count {
            guard let k = key(rows[i]) else { out.append(.row(rows[i])); i += 1; continue }
            var j = i + 1
            while j < rows.count, !rows[j].newDay, key(rows[j]) == k { j += 1 }
            if j - i >= min {
                out.append(.run(ActivityRun(kind: k, rows: Array(rows[i..<j]))))
            } else {
                out += rows[i..<j].map { .row($0) }
            }
            i = j
        }
        return out
    }

    /// The folded line's words: (who, "made", "27 to-dos") → "Dev made **27 to-dos**".
    public static func words(_ run: ActivityRun) -> (lead: String, count: String, tail: String) {
        let n = run.count
        switch run.kind {
        case .joins: return ("", "\(n) people", " joined")
        case .actions(_, let verb):
            switch verb {
            case Activity.madeTodo: return (" made ", "\(n) to-dos", "")
            case Activity.finished: return (" marked ", "\(n) to-dos done", "")
            case Activity.took: return (" took ", "\(n) to-dos", "")
            case Activity.gave: return (" gave ", "\(n) to-dos", " to others")
            case Activity.going: return (" is going to ", "\(n) events", "")
            case Activity.maybe: return (" might go to ", "\(n) events", "")
            case Activity.voted: return (" voted on ", "\(n) proposals", "")
            default: return (" ", "\(n) times", "")
            }
        }
    }

    /// The kind of an activity line's event, for a reaction's `k` (CH-86: e = the line's event).
    public static func eventKind(_ a: Activity) -> Int {
        switch a.item {
        case .todo: return a.verb == Activity.madeTodo ? 2100 : 2101
        case .event: return 31925
        case .proposal: return 1018
        }
    }
}
