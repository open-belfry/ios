import Foundation

/// What the groups relay says of a group (39000, its admins, members and roles 39001-39003), when two copies carry the same second. The relay keeps one;
/// which one its ids do not tell. A private one always stands. Between two alike: the one the relay gives to a
/// question asked once both were here; until then the one it sent by itself, else the one of the later question,
/// else the later one received.
public struct GroupTies: Equatable, Sendable {
    /// How a copy came. AT: when. LIVE: the relay sent it by itself. ASKED: else, when the question went out
    /// it answers (0: not known, it settles nothing). Any clock that only goes forward.
    public struct Came: Equatable, Sendable {
        public var at: UInt64, live: Bool, asked: UInt64
        public init(at: UInt64 = Came.tick, live: Bool = false, asked: UInt64 = 0) { self.at = at; self.live = live; self.asked = asked }
        public static var tick: UInt64 { DispatchTime.now().uptimeNanoseconds }
    }

    public let second: Int
    /// The copy that counts.
    public private(set) var id: String
    public private(set) var isPrivate: Bool
    /// One copy only, or the relay was asked since.
    public private(set) var settled = true
    private var live: Bool
    /// The latest question the one that counts answers.
    private var asked: UInt64
    /// Every copy of this second, and when it first came.
    public private(set) var seen: [String: UInt64]

    public init(_ e: NostrEvent, _ c: Came) {
        second = e.createdAt; id = e.id; isPrivate = GroupTies.hidden(e); live = c.live; asked = c.live ? 0 : c.asked; seen = [e.id: c.at]
    }

    private static func hidden(_ e: NostrEvent) -> Bool { e.kind == 39000 && e.hasTag("private") }

    /// Another copy of the same second, or one of them said again.
    public mutating func hear(_ e: NostrEvent, _ c: Came) {
        let all = seen.count > 1 && seen[e.id] != nil && !c.live && c.asked > (seen.values.max() ?? 0)
        if seen[e.id] == nil { seen[e.id] = c.at; settled = false }
        let hidden = GroupTies.hidden(e)
        if e.id != id {
            guard hidden != isPrivate ? hidden : c.live || all || (!(live || settled) && c.asked >= asked) else {
                if all { settled = true }
                return
            }
            id = e.id; isPrivate = hidden; live = c.live; asked = c.live ? 0 : c.asked
        } else if c.live { live = true } else { asked = max(asked, c.asked) }
        if all { settled = true } else if c.live, seen.count > 1 { settled = false }
    }
}
