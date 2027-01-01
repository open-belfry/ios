import Foundation

// All communities at once (UI-117): one account is live; of every other one on this phone the places show
// what its lists were when it was last open. Each account writes its own list, whole each time, into its
// OWN database (kv `kept-lists`), so it has the store's protection and goes wherever the store goes:
// signed out, removed, cleared. Short words, names, times and where a row leads; never a key of a group or
// a session, never a whole message.

public struct KeptLists: Codable, Equatable, Sendable {
    public static let key = "kept-lists"
    public static let words = 160
    /// The most rows of each kind.
    public static let most: [Part: Int] = [.todo: 50, .event: 80, .message: 60, .group: 60]

    public enum Part: String, Codable, Sendable { case todo, event, message, group }

    public struct Row: Codable, Equatable, Hashable, Sendable {
        public let part: Part
        /// What a tap opens there: a to-do's id, an event's address, a conversation, a group.
        public let id: String
        /// The group a to-do is in.
        public var group: String?
        public let title: String
        public let line: String
        /// An event's start; else when it last changed.
        public let at: Int
        public var end: Int?
        public var allDay: Bool?
        /// New messages in it.
        public var new: Int?

        public init(part: Part, id: String, group: String? = nil, title: String, line: String, at: Int, end: Int? = nil, allDay: Bool? = nil, new: Int? = nil) {
            self.part = part; self.id = id; self.group = group; self.at = at; self.end = end; self.allDay = allDay; self.new = new
            self.title = KeptLists.short(title); self.line = KeptLists.short(line)
        }
    }

    /// Whose lists they are.
    public let pubkey: String
    /// When they were true.
    public let at: Int
    /// People waiting for an answer there.
    public let asking: Int
    public let rows: [Row]

    public init(pubkey: String, at: Int, asking: Int, rows: [Row]) {
        self.pubkey = pubkey; self.at = at; self.asking = asking
        var n = [Part: Int]()
        self.rows = rows.filter { r in
            n[r.part, default: 0] += 1
            return n[r.part]! <= KeptLists.most[r.part]!
        }
    }

    public func rows(_ p: Part) -> [Row] { rows.filter { $0.part == p } }

    /// One line, cut short.
    static func short(_ t: String) -> String {
        let one = t.split(whereSeparator: \.isNewline).first.map(String.init)?.jsTrim() ?? ""
        return one.count <= words ? one : String(one.prefix(words - 1)) + "…"
    }

    /// What DB keeps of PUBKEY; nil: nothing, or it is somebody else's.
    public static func read(_ db: Database, pubkey: String?) -> KeptLists? {
        guard let pubkey, let k = db.get(key, as: KeptLists.self), k.pubkey == pubkey else { return nil }
        return k
    }

    /// The accounts whose lists stand beside OPEN's, in the list's order: a second account in the same
    /// community too.
    public static func others(_ accounts: [AccountEntry], open: String?) -> [AccountEntry] { accounts.filter { $0.slot != open } }
}
