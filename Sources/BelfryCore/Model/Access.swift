import Foundation

// Who someone is here and what they can read (SPEC 19.15, 19.16; the web chat's core/invite.ts
// isGuest / isAgent / inChannel and access.ts agentOwner, village-app 1834584 + 453684b).

extension Derive {
    /// Whose agent PUBKEY is, when it is a member's own agent (belfry.json `agents`).
    public func agentOwner(_ pubkey: String) -> String? { ctx.agents[pubkey] }

    /// Someone who is here only as a channel's guest (a person or an agent), not a member's own agent.
    /// The register's answer (`/whois`) overrules the events; about me nothing else counts (`amGuest`).
    public func isGuest(_ pubkey: String) -> Bool {
        switch ctx.kinds[pubkey] ?? "" {
        case "guest": return true
        case "member", "agent": return false
        default: return pubkey != me && agentOwner(pubkey) == nil && !guestJoinsOf(pubkey).isEmpty
        }
    }

    /// A line of the belfry's saying that ME is a member now (server guests.became_member: a 1985 per channel
    /// of the guest; joined.announce: a 9000 in general). Either may be missing or come first, and it may
    /// come before the register knows: only a reason to ask `/whois`, never the answer itself.
    public static func saysMember(_ e: NostrEvent, _ me: String) -> Bool {
        guard e.hasTag("p", me) else { return false }
        if e.kind == 1985 { return e.tag("L") == guestNS && e.tags.contains { $0.count >= 2 && $0[0] == "l" && $0[1] == "member" } }
        return e.kind == 9000 && e.tag("joined") == "belfry"
    }

    /// An agent (a channel's guest, or a member's own), not a person.
    public func isAgent(_ pubkey: String) -> Bool {
        if agentOwner(pubkey) != nil || ctx.kinds[pubkey] == "agent" { return true }
        return agentGuestPubkeys.contains(pubkey)
    }

    /// Whether PUBKEY can read channel G: an open channel is every member's (and its own guests');
    /// a closed one only its members' and admins'. Unknown channel → true.
    public func inChannel(_ g: Group?, _ pubkey: String) -> Bool {
        guard let g else { return true }
        if g.members.contains(pubkey) || g.admins.contains(pubkey) { return true }
        if g.closed { return false }
        // me: guest mode counts too (a reading guest has no guest join line yet), and the
        // register's word that I am a member wins (SPEC 19.43)
        return pubkey == me ? !amGuest : !isGuest(pubkey)
    }

    /// Whether PUBKEY can READ channel G, in it or not: closed limits who joins and writes, only
    /// `private` who reads (`WhoReads`); a guest reads only their own places.
    public func mayRead(_ g: Group?, _ pubkey: String) -> Bool {
        if inChannel(g, pubkey) { return true }
        return g?.isPrivate == false && (pubkey == me ? !amGuest : !isGuest(pubkey))
    }

    /// What someone is, when not a plain member: "Kofi's agent", "Agent, a guest", "Guest"; nil for a member.
    public func kindLabel(_ pubkey: String) -> String? {
        if let owner = agentOwner(pubkey) { return (owner == me ? "Your" : realNameOr(owner) + "'s") + " agent" }
        if isGuest(pubkey) { return isAgent(pubkey) ? "Agent, a guest" : "Guest" }
        return nil
    }

    /// "Kofi" or "Somebody" (never "You", never a key).
    func realNameOr(_ pubkey: String) -> String {
        let n = realName(pubkey)
        return n.isEmpty ? nameless(pubkey) : n
    }

    /// The people the invite search finds: everyone with a name, me left out; a word of the name
    /// starts with the query; at most 5.
    public func inviteCandidates(_ query: String, limit: Int = 5) -> [String] {
        let q = query.jsTrim().lowercased()
        if q.isEmpty { return [] }
        return Array(people.filter { p in p.name.lowercased().split(whereSeparator: { $0.isWhitespace }).contains { $0.hasPrefix(q) } }.prefix(limit).map(\.pubkey))
    }

    /// Where an invited person stands with a channel: "Already a member" (on its list, or
    /// a member who reads it as an open channel; canvas inviting/sheet-from-channel v48), "Not in this channel".
    public func inviteState(_ g: Group?, _ pubkey: String) -> String {
        guard let g else { return "Not in this channel" }
        if g.members.contains(pubkey) || g.admins.contains(pubkey) { return "Already a member" }
        return inChannel(g, pubkey) ? "Already a member" : "Not in this channel"
    }

    /// The web chat's link to a channel, as a member invite carries it: https://chat.<domain>/#/c/<id>.
    public func channelURL(_ id: String) -> String { "https://chat.\(ctx.domain)/#/c/" + MailThreads.encodeURIComponent(id) }

    /// The link to one message or thread reply: …/#/c/<channel>/m/<event id> ("Copy link").
    public func messageURL(_ group: String, _ messageId: String) -> String { channelURL(group) + "/m/" + messageId }

    /// The link to a to-do: …/#/c/<channel>/todo/<task id> (SPEC 19.61, vectors/references.json).
    public func todoURL(_ group: String, _ taskId: String) -> String { channelURL(group) + "/todo/" + taskId }

    /// CH-135: a comment on a to-do; a message, a to-do and its comment of a private conversation,
    /// by the inner event's id alone (the conversation's own address names its people).
    public func commentURL(_ group: String, _ taskId: String, _ comment: String) -> String { todoURL(group, taskId) + "/c/" + comment }
    public func privateMessageURL(_ id: String) -> String { "https://chat.\(ctx.domain)/#/dm/m/" + id }
    public func privateTodoURL(_ task: String, comment: String? = nil) -> String {
        "https://chat.\(ctx.domain)/#/dm/todo/" + task + (comment.map { "/c/" + $0 } ?? "")
    }

    /// Where a message link leads in a channel this key reads.
    public enum MessagePlace: Equatable, Sendable {
        /// A message of the channel's feed: the channel, scrolled to it.
        case message
        /// A thread reply (1111): the thread of ROOT, that reply centred.
        case reply(root: String)
        /// Deleted, unknown or not readable: "This message isn't available".
        case missing
    }

    public func messagePlace(_ group: String, _ messageId: String) -> MessagePlace {
        guard let g = self.group(group), mayRead(g, me) else { return .missing }
        if messages(group).contains(where: { $0.id == messageId }) { return .message }
        if let r = threadReply(group, messageId), let root = Derive.rootOf(r.ev) { return .reply(root: root) }
        return .missing
    }

    /// The direct message a member invite sends (my name as others know it, never "You"). ASKED: a
    /// closed group I do not administer, they still have to apply.
    public func inviteText(_ groupId: String, asked: Bool) -> String {
        let g = group(groupId)
        let name = g == nil ? groupId : (g!.isPod || g!.isEvent || g!.isProposal) ? g!.name : "# " + g!.name
        let mine = profiles()[me]?.name ?? ""
        let from = mine.isEmpty ? "A member" : mine
        let url = channelURL(groupId)
        return asked ? "\(from) thinks you should join \(name). It takes an application: \(url)" : "\(from) invited you to \(name): \(url)"
    }

    /// A member's agents as belfry.json lists them.
    public func agentsOf(_ member: String) -> [String] { ctx.agents.filter { $0.value == member }.map(\.key).sorted() }
}
