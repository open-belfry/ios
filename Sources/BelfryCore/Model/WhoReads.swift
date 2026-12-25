import Foundation

// Who can read a channel or a group (the lead, 2026-12-25): the groups relay hides ONLY the groups
// that carry `private`. Closed ("Members apply to join") limits who joins, not who reads: every
// member of the belfry can read an open or a closed one. Every sentence about it comes from here.

public enum WhoReads: Sendable, Equatable {
    /// Its own people only (the tag `private`).
    case itsPeople
    /// Every member of the belfry.
    case members

    public init(_ g: Group?) { self = g?.isPrivate == true ? .itsPeople : .members }

    /// Who can read this, as its own sentence.
    public func reads(community: String) -> String {
        self == .itsPeople ? "The people in this group can read it." : "Every member of \(community) can read it."
    }
    /// The choice in New group and in a group's Settings: Open, Closed, Private.
    public init(_ a: GroupAccess) { self = a == .private ? .itsPeople : .members }
    /// The line under that choice; it changes with it (the lead, 2026-12-25, all three apps).
    public func choice(community: String) -> String {
        self == .itsPeople ? "Only the people in it can read it." : "Every member of \(community) can read it."
    }

    /// Under the choice of a place: who sees what is put there.
    public func sees(_ place: String, community: String) -> String {
        self == .itsPeople ? "Everyone in \(place) sees it." : "Every member of \(community) can see it."
    }
    /// An e-mail's draft kept in a channel.
    public func draft(_ place: String, community: String) -> String {
        self == .itsPeople ? "A draft is internal: only the members of \(place) see it."
            : "A draft is internal: it isn't sent to anyone, but every member of \(community) can see it."
    }
}
