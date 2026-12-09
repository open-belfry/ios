import Foundation

// A request to join is a message (ONB-85, ONB-86; collective-belfry docs/join-requests.md, the
// web's src/core/joining.ts at chat 14e6efc, Android 322c12b4). The belfry's group `joining`
// holds one kind 9 per request, signed as the person asking; members react (a 👍 by a member is a
// vouch, ONB-84) and reply in its thread; the groups key writes the outcome (1985 belfry/request).
// `joining` is never listed as a place: Members shows its content.

public extension Derive {
    static let joiningId = "joining"
    static let requestOutcomeNS = "belfry/request"

    /// Groups never listed as places: the charter and `joining`.
    static func hiddenPlace(_ id: String) -> Bool { id == charterId || id == joiningId }

    /// "+" and an empty reaction are 👍; a skin tone is left out (§3).
    static func requestEmoji(_ content: String) -> String {
        let c = content.jsTrim()
        if c.isEmpty || c == "+" { return "👍" }
        return String(String.UnicodeScalarView(c.unicodeScalars.filter { !(0x1F3FB...0x1F3FF).contains($0.value) }))
    }

    /// The request message ID in GROUP (`joining`, or a group's own 9021) and what was said and done
    /// on it; nil when it isn't here (yet).
    /// THUMB_IS_VOUCH false (a group that asks no vouches, ONB-89): a 👍 is a reaction like any other.
    func requestThread(_ id: String, in group: String = Derive.joiningId, thumbIsVouch: Bool = true) -> RequestThread? {
        guard let root = inGroupSorted(group).first(where: { $0.id == id && ($0.kind == 9 || $0.kind == 9021) }),
              !deleted().contains(id) else { return nil }
        var per = [(emoji: String, who: [String: Int], mine: String?)]()
        for r in reactions(group)[id] ?? [] {
            let em = Derive.requestEmoji(r.emoji)
            if let i = per.firstIndex(where: { $0.emoji == em }) {
                for p in r.who { per[i].who[p] = max(per[i].who[p] ?? 0, r.at[p] ?? 0) }
                if per[i].mine == nil { per[i].mine = r.mine }
            } else {
                var who = [String: Int]()
                for p in r.who { who[p] = r.at[p] ?? 0 }
                per.append((em, who, r.mine))
            }
        }
        let thumbs = thumbIsVouch ? per.first { $0.emoji == "👍" } : nil
        let vouchers = (thumbs?.who ?? [:]).filter { p, _ in p != root.pubkey && !isGuest(p) && !isAgent(p) }
        let others = per.filter { !thumbIsVouch || $0.emoji != "👍" }
            .map { x in Reaction(emoji: x.emoji, who: x.who.sorted { $0.value < $1.value }.map(\.key), mine: x.mine, at: x.who) }
            .sorted { $0.who.count > $1.who.count }
        var outcome: String?
        var at = 0
        let key = ctx.groupsKey ?? ""
        for e in inGroupSorted(group) where e.kind == 1985 && e.tag("L") == Derive.requestOutcomeNS && e.tag("e") == id {
            if !key.isEmpty && e.pubkey != key { continue }
            let l = e.tags.first { $0.count >= 2 && $0[0] == "l" }?[1]
            if (l == "accepted" || l == "declined") && e.createdAt >= at { outcome = l; at = e.createdAt }
        }
        return RequestThread(id: id, group: group, author: root.pubkey, kind: root.kind, vouchers: vouchers,
                             mineThumb: thumbs?.mine, others: others, replies: threadReplies(group, id), outcome: outcome)
    }

    /// The `joining` message for application ID (its `application` tag), for the demo and for a list
    /// that doesn't name it yet.
    func requestMessage(application id: Int) -> String? {
        inGroupSorted(Derive.joiningId).last { $0.kind == 9 && $0.tag("request") == "join" && $0.tag("application") == String(id) }?.id
    }
}

/// A request's message and what was said and done on it.
public struct RequestThread: Hashable, Sendable {
    public let id: String
    public let group: String
    public let author: String
    public let kind: Int
    /// Members whose 👍 is there now (never the asker's own, a guest's or an agent's), with when.
    public let vouchers: [String: Int]
    /// My 👍's event id.
    public let mineThumb: String?
    /// Every emoji but 👍, most first.
    public let others: [Reaction]
    public let replies: [Message]
    /// "accepted" | "declined" (the groups key's 1985), or nil.
    public let outcome: String?
}
