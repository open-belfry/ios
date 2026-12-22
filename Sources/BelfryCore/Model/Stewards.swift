import Foundation

// Two-part stewards (docs/checkin.md "Who runs a closed group", MOD-9…11, Xavier 2026-12-09):
// RUNNING a closed group (settings, requests, roles, inviting, mail, its card) belongs to its own
// stewards only: its creator and its stewards by role. KEEPING THE BELFRY SAFE (delete a message,
// remove a person, archive, delete it) stays with the belfry's stewards too. Open channels, open
// groups and events are unchanged.

public extension Derive {
    /// A closed group: any group that is not an event's and whose metadata says `closed` (a group
    /// by application, a closed channel, a private group).
    func isClosedGroup(_ g: Group?) -> Bool {
        guard let g else { return false }
        return g.closed && !g.isEvent
    }

    /// Do I run G: a closed group's own stewards; anything else as before (canAdmin).
    func runsGroup(_ g: Group?) -> Bool {
        guard let g else { return false }
        return isClosedGroup(g) ? g.ownStewards.contains(me) : canAdmin(g)
    }
    func runsGroup(_ id: String) -> Bool { runsGroup(group(id)) }

    /// A belfry steward looking at a closed group they don't run: the safety actions only.
    func stewardOutside(_ g: Group?) -> Bool {
        guard let g, isClosedGroup(g), isCommunityAdmin else { return false }
        return !g.ownStewards.contains(me)
    }

    /// May I take the safety actions in G (delete anyone's message, remove a person, archive,
    /// delete it while empty): whoever runs it, and the belfry's stewards.
    func keepsSafe(_ g: Group?) -> Bool {
        guard let g else { return false }
        return runsGroup(g) || canAdmin(g)
    }
    func keepsSafe(_ id: String) -> Bool { keepsSafe(group(id)) }

    /// Delete someone else's message in GROUP for everyone (POST /message-delete): its stewards and
    /// the belfry's (docs/moderation.md); never a pending one.
    func mayDeleteOthers(_ m: Message, in groupId: String) -> Bool {
        m.ev.pubkey != me && !isPending(m.id) && keepsSafe(groupId)
    }

    /// CH-107: a to-do is deleted by its author and by the place's stewards (the belfry's too);
    /// never a pending one by someone else.
    func mayDeleteTodo(_ t: TodoTask, in groupId: String) -> Bool {
        t.author == me || (!t.pending && keepsSafe(groupId))
    }

    /// A closed group with none of its own stewards here: a belfry steward may appoint one of its
    /// members (MOD-11). The device knows the stewards; whether they still hold a pass is the
    /// belfry's answer (`/group-powers` `appoint`), which wins when it came.
    func noStewardLeft(_ g: Group?) -> Bool {
        guard let g, isClosedGroup(g) else { return false }
        return g.ownStewards.isEmpty
    }

    /// May PK be taken out of G: never its creator, never its last own steward (the belfry answers
    /// 409 anyway; the lead, 2026-12-09).
    func mayBeRemoved(_ pk: String, from g: Group) -> Bool {
        if g.creator == pk { return false }
        return !(g.ownStewards.contains(pk) && g.ownStewards.count <= 1)
    }

    /// The members a steward can be appointed from: people in the group, not guests, not agents.
    func appointable(_ g: Group) -> [String] {
        g.members.filter { !isGuest($0) && !isAgent($0) }.sorted { displayName($0).localizedCaseInsensitiveCompare(displayName($1)) == .orderedAscending }
    }
}
