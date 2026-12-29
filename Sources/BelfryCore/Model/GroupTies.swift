import Foundation

/// What the groups relay says of a group (39000), when two copies carry the same second. The relay keeps one;
/// which one its ids do not tell. A private one always stands. Between two alike: the one the relay gives to a
/// question asked once both were here; until then the one it sent by itself, else the later one received.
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
    /// Every copy of this second, and when it first came.
    private var seen: [String: UInt64]

    public init(_ e: NostrEvent, _ c: Came) {
        second = e.createdAt; id = e.id; isPrivate = e.hasTag("private"); live = c.live; seen = [e.id: c.at]
    }

    /// Another copy of the same second, or one of them said again.
    public mutating func hear(_ e: NostrEvent, _ c: Came) {
        let all = seen.count > 1 && seen[e.id] != nil && !c.live && c.asked > (seen.values.max() ?? 0)
        if seen[e.id] == nil { seen[e.id] = c.at; settled = false }
        let hidden = e.hasTag("private")
        if e.id != id {
            guard hidden != isPrivate ? hidden : c.live || all || !(live || settled) else {
                if all { settled = true }
                return
            }
            id = e.id; isPrivate = hidden; live = c.live
        } else if c.live { live = true }
        if all { settled = true } else if c.live, seen.count > 1 { settled = false }
    }
}
