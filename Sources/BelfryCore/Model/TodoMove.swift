import Foundation

// CH-109: a to-do moved to another place (open-belfry/server docs/requirements/channels.md;
// vectors/todo-move.json = open-belfry/chat, src/core/convtodos.ts, unchanged). No new kind.
// NEW PLACE: a 2100 with the latest version plus ["moved-from", <place>, <first id>], then the
// state as ordinary 2101s each with ["moved","1"]. OLD PLACE: a 2101 ["action","moved"] with one
// ["moved-to", <place>, <new id>]; the earliest valid one wins and everything dated after it is
// ignored there (the to-do stays, read-only).

/// Moved away from here.
public struct TodoMoved: Hashable, Sendable {
    public let by: String
    public let at: Int
    /// "h:<group id>" or "" (not named).
    public let place: String
    /// The new 2100's id; "" when the place is not named.
    public let id: String
    public init(by: String, at: Int, place: String, id: String) { self.by = by; self.at = at; self.place = place; self.id = id }
}

/// It came from another place.
public struct TodoMovedFrom: Hashable, Sendable {
    /// "h:<group id>", "private" (a private conversation or private group) or "" (a personal to-do).
    public let place: String
    /// The to-do's FIRST id (kept when it moves again).
    public let first: String
    public init(place: String, first: String) { self.place = place; self.first = first }
}

public enum TodoMove {
    private static let placeRx = Rx("^h:[A-Za-z0-9_-]{1,100}$")
    private static let hexRx = Rx("^[0-9a-f]{64}$")
    static func isPlace(_ s: String) -> Bool { placeRx.test(s) }
    static func isId(_ s: String) -> Bool { hexRx.test(s) }

    /// The old place's 2101: its one ["moved-to", place, id], both named or both "".
    public static func movedTo(_ tags: [Tag]) -> (place: String, id: String)? {
        let l = tags.filter { $0.first == "moved-to" }
        guard l.count == 1, l[0].count >= 3 else { return nil }
        let place = l[0][1], id = l[0][2]
        return (place.isEmpty && id.isEmpty) || (isPlace(place) && isId(id)) ? (place, id) : nil
    }

    /// The new place's 2100: its one ["moved-from", place, first id]; anything else: an ordinary to-do.
    public static func movedFrom(_ tags: [Tag]) -> TodoMovedFrom? {
        let l = tags.filter { $0.first == "moved-from" }
        guard l.count == 1, l[0].count >= 3 else { return nil }
        let place = l[0][1], first = l[0][2]
        return (place.isEmpty || place == "private" || isPlace(place)) && isId(first) ? TodoMovedFrom(place: place, first: first) : nil
    }

    /// A 2101 the mover sent again in the new place to carry the state over: no activity line for it.
    public static func carried(_ tags: [Tag]) -> Bool { tags.contains { $0.count > 1 && $0[0] == "moved" && $0[1] == "1" } }

    /// A place a to-do lives in. OPEN: a channel or group every member of the belfry may know exists.
    public enum Place: Hashable, Sendable {
        case personal, conv
        case group(id: String, open: Bool)
        /// How it is written in the OTHER place: named only when it is an open channel or group.
        public var named: String? { if case .group(let id, true) = self { return "h:" + id }; return nil }
    }

    /// EVERYBODY: a 2101 assign with ["each","1"] and no p (CH-118), in a channel or group.
    public enum Carried: Hashable, Sendable { case assign(String), everybody, done }

    /// What a move sends; the senders add each place's own tags (h + t, or p).
    public struct Parts: Sendable {
        public let first: String
        public let content: String
        public let tags: [Tag]
        public let state: [Carried]
        let toPlace: String?
        let task: String
        /// The old place's 2101, given the new 2100's id.
        public func old(_ newId: String) -> [Tag] {
            [["e", task], ["action", "moved"], ["moved-to", toPlace ?? "", toPlace == nil ? "" : newId]]
        }
    }

    public static let descriptionMax = 2000

    /// FILES: the latest version's imeta tags, as they stand. MAY READ: who can read the new place.
    public static func parts(id: String, title: String, due: Int?, description: String?, files: [Tag], assignee: String?, done: Bool, everybody: Bool = false,
                             movedFrom: TodoMovedFrom?, from: Place, to: Place, mayRead: (String) -> Bool) -> Parts {
        let first = movedFrom?.first ?? id
        let fromPlace = from.named ?? (from == .personal ? "" : "private")
        let desc = (description ?? "").jsTrim().sliceUnits(descriptionMax)
        var tags = [Tag]()
        if let due, due != 0 { tags.append(["due", String(due)]) }
        if !desc.isEmpty { tags.append(["description", desc]) }
        tags += files
        tags.append(["moved-from", fromPlace, first])
        var state = [Carried]()
        if everybody {
            // given to Everybody: it arrives so in a channel or group, open for all (other people's
            // done marks can't be carried); in a conversation or Just me it is on nobody
            if case .group = to { state.append(.everybody) }
        } else {
            if let a = assignee, !a.isEmpty, mayRead(a) { state.append(.assign(a)) }
            if done { state.append(.done) }
        }
        return Parts(first: first, content: title.jsTrim().sliceUnits(300), tags: tags, state: state, toPlace: to.named, task: id)
    }
}

// What a move between two channels or groups puts in the outbox, in this order: the new place's
// 2100, its state, then the old place's "moved" (the web's todomove.ts). The 2100 is named by its
// local id until it is out (`SyncEngine.resolveLocal`).
public extension Actions {
    static func movedIn(_ p: TodoMove.Parts, to group: String) -> Draft {
        Draft(kind: 2100, content: p.content, tags: taskTags(group) + p.tags)
    }
    static func carried(_ s: TodoMove.Carried, to group: String, task: String) -> Draft {
        var tags: [Tag] = [["e", task]]
        switch s {
        case .assign(let who): tags += [["action", "assign"], ["p", who]]
        case .everybody: tags += [["action", "assign"], ["each", "1"]]
        case .done: tags += [["action", "done"]]
        }
        return Draft(kind: 2101, tags: tags + [["moved", "1"]] + taskTags(group))
    }
    static func movedAway(_ p: TodoMove.Parts, from group: String, new: String) -> Draft {
        Draft(kind: 2101, tags: p.old(new) + taskTags(group) + [[SyncEngine.afterTag, new]])
    }
}
