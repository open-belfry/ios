import Foundation

// The channel list's order and sections (web src/core/order.ts, model.ts webPage /
// isPublicChannel) and the @Mentions list (web src/ui/Mentions.tsx).

/// A channel's web settings: 30078 d=belfry:web:<id> with h=<id>, by one of its admins or the
/// relay's key (which set up the default channels). Absent = members only.
public struct WebPage: Hashable, Sendable {
    public var on: Bool
    public var slug: String
    /// "public" or "members"
    public var visibility: String
    /// thread | event | proposal | request: the channel takes this one type of post (nil = any).
    public var posts: String?
    /// The kinds of post it takes, as written (one-shape.md "A channel's Settings", 2026-11-22):
    /// any non-empty subset of message, thread, event, proposal; nil = not written.
    public var accepts: [String]? = nil

    public static let kinds = ["message", "thread", "event", "proposal"]

    /// What it takes: `accepts` when written, else from `posts` (nothing or "anything" = all
    /// four; a single kind = that one alone; "request" keeps the old behaviour: all four).
    public var takes: Set<String> {
        if let a = accepts { let s = Set(a).intersection(WebPage.kinds); if !s.isEmpty { return s } }
        if let p = posts, ["thread", "event", "proposal"].contains(p) { return [p] }
        return Set(WebPage.kinds)
    }

    /// `takes` in words: "Threads, Events"; all four, whether written or not, is "Anything".
    public static func takesWords(accepts: [String]?, posts: String?) -> String {
        let t = WebPage(on: false, slug: "", visibility: "members", posts: posts, accepts: accepts).takes
        let names = ["message": "Messages", "thread": "Threads", "event": "Events", "proposal": "Proposals"]
        return t.count == kinds.count ? "Anything" : kinds.filter(t.contains).compactMap { names[$0] }.joined(separator: ", ")
    }

    /// Plain messages are off: the composer gives way to the first kind that is on.
    public var only: String? {
        let t = takes
        return t.contains("message") ? nil : ["thread", "event", "proposal"].first { t.contains($0) }
    }

    /// The `posts` an older app reads for TAKES: one of thread / event / proposal alone, else
    /// "anything".
    public static func legacyPosts(_ takes: Set<String>) -> String {
        takes.count == 1 && takes != ["message"] ? takes.first! : "anything"
    }
}

/// One stretch of time a channel was public, in seconds; `to` nil = still public.
public struct PublicPeriod: Hashable, Sendable {
    public var from: Int
    public var to: Int?
    public init(from: Int, to: Int?) { self.from = from; self.to = to }

    /// web cleanPeriods: [number, number | null] pairs (floored), sorted by start, the last 100.
    static func clean(_ raw: [Any]) -> [PublicPeriod] {
        func num(_ x: Any?) -> Int? {
            guard let n = x as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() else { return nil }
            let d = n.doubleValue
            return d.isFinite ? Int(d.rounded(.down)) : nil
        }
        let list = raw.compactMap { x -> PublicPeriod? in
            guard let a = x as? [Any], a.count >= 2, let f = num(a[0]) else { return nil }
            if a[1] is NSNull { return PublicPeriod(from: f, to: nil) }
            guard let t = num(a[1]) else { return nil }
            return PublicPeriod(from: f, to: t)
        }
        return Array(list.enumerated().sorted { $0.element.from != $1.element.from ? $0.element.from < $1.element.from : $0.offset < $1.offset }.map(\.element).suffix(100))
    }

    var json: [Any] { [from, to.map { $0 as Any } ?? NSNull()] }
}

/// Who reads a channel: the three choices of its Settings (SPEC 19.38).
public enum ChannelAccess: String, Sendable, CaseIterable {
    case members, `public`, closed
}

public extension Derive {
    static let webD = "belfry:web:"
    static let orderD = "belfry:channel-order"
    static let postTypes = ["thread", "event", "proposal", "request"]

    func webPage(_ g: Group?) -> WebPage? {
        guard let g else { return nil }
        if let c = webCache[g.id] { return c }
        let w = computeWebPage(g)
        webCache[g.id] = w
        return w
    }

    private func computeWebPage(_ g: Group) -> WebPage? {
        let relayKey = metaAuthors[g.id]
        let own = (webEvents[Derive.webD + g.id] ?? []).filter {
            $0.tag("h") == g.id && (g.admins.contains($0.pubkey) || $0.pubkey == relayKey)
        }.sorted(by: Derive.byTime)
        guard let last = own.last else { return nil }
        let c = (try? JSONSerialization.jsonObject(with: Data((last.content.isEmpty ? "{}" : last.content).utf8))) as? [String: Any] ?? [:]
        let vis = c["visibility"] as? String
        let members = vis == "members" || (vis == nil && c["list"] as? String == "own")
        let posts = (c["posts"] as? String).flatMap { Derive.postTypes.contains($0) ? $0 : nil }
        let slug = c["slug"].map { "\($0)" } ?? ""
        let accepts = (c["accepts"] as? [Any])?.compactMap { $0 as? String }.filter(WebPage.kinds.contains)
        return WebPage(on: (c["on"] as? Bool) ?? ((c["on"] as? Int).map { $0 != 0 } ?? false), slug: slug, visibility: members ? "members" : "public", posts: posts,
                       accepts: accepts?.isEmpty == false ? accepts : nil)
    }

    /// A public channel: its page is on and anyone on the web reads it. Everything else is members only.
    func isPublic(_ g: Group?) -> Bool {
        guard let w = webPage(g) else { return false }
        return w.on && w.visibility == "public"
    }

    /// The content of the channel's own latest web-settings event (every key kept, to write it
    /// back with a change: web setWebPage writes the whole object), or [:] when there is none.
    func webContent(_ g: Group?) -> [String: Any] {
        guard let g else { return [:] }
        let relayKey = metaAuthors[g.id]
        let own = (webEvents[Derive.webD + g.id] ?? []).filter {
            $0.tag("h") == g.id && (g.admins.contains($0.pubkey) || $0.pubkey == relayKey)
        }.sorted(by: Derive.byTime)
        guard let last = own.last else { return [:] }
        return (JSON.parse(last.content.isEmpty ? "{}" : last.content) as? [String: Any]) ?? [:]
    }

    /// When channel G was public (web publicPeriods): the `periods` of its web settings, oldest
    /// first; a setting from before periods that says public counts as public since ever.
    func publicPeriods(_ g: Group?) -> [PublicPeriod] {
        guard let w = webPage(g) else { return [] }
        if let raw = webContent(g)["periods"] as? [Any] { return PublicPeriod.clean(raw) }
        return w.on && w.visibility == "public" ? [PublicPeriod(from: 0, to: nil)] : []
    }

    /// Who reads channel G (SPEC 19.38): public (its page on and public) wins, then closed (the
    /// group's `closed` flag), else members only.
    func channelAccess(_ g: Group?) -> ChannelAccess {
        if isPublic(g) { return .public }
        return g?.closed == true ? .closed : .members
    }

    /// The bar that asks to join (web Chat.tsx JoinBar): a group I'm not in; a closed channel I'm
    /// not in and don't run (never #general, events, proposals).
    func needsJoinBar(_ g: Group) -> Bool {
        // a closed group's 39001 names every belfry admin: only its own stewards count (MOD-9)
        if g.members.contains(me) || (isClosedGroup(g) ? runsGroup(g) : g.admins.contains(me)) { return false }
        if g.isPod { return true }
        return g.type == .channel && g.closed && g.id != generalId && !runsGroup(g)
    }

    /// Read only (web Conversation readOnly): a closed group or closed channel I'm not in (a
    /// channel's stewards and the belfry's admins still write in it).
    func readOnlyClosed(_ g: Group) -> Bool {
        guard g.closed, !g.members.contains(me), !(isClosedGroup(g) ? runsGroup(g) : g.admins.contains(me)) else { return false }
        if g.isPod { return true }
        return g.type == .channel && g.id != generalId && !runsGroup(g)
    }

    /// May it be closed (SPEC 19.38)? Channels and groups, never #general.
    func mayClose(_ g: Group?) -> Bool { (g?.type == .channel || g?.isPod == true) && g?.id != generalId }

    /// "Public · <domain>/<slug>" or "Members only" (the line under a channel's name).
    func visibilityLine(_ g: Group?) -> String {
        guard let g, let w = webPage(g), w.on else { return "Members only" }
        let slug = w.slug.isEmpty ? g.id : w.slug
        return (w.visibility == "public" ? "Public · " : "Members only · ") + ctx.domain + "/" + slug
    }

    /// The order the belfry's admins dragged the channels into: their latest 30078
    /// d=belfry:channel-order on the community relay, content {"order": [ids]}.
    func channelOrder() -> [String] {
        guard let last = latestChannelOrderEvent,
              let obj = (try? JSONSerialization.jsonObject(with: Data(last.content.utf8))) as? [String: Any],
              let order = obj["order"] as? [Any] else { return [] }
        return Array(order.compactMap { $0 as? String }.prefix(1000))
    }

    /// LIST in the admins' order (stable: channels it doesn't name keep their place, after).
    func inOrder(_ list: [Group], order: [String]? = nil) -> [Group] {
        let o = order ?? channelOrder()
        var at = [String: Int]()
        for (i, id) in o.enumerated() where at[id] == nil { at[id] = i }
        return list.enumerated().sorted { a, b in
            (at[a.element.id] ?? 1_000_000 + a.offset) < (at[b.element.id] ?? 1_000_000 + b.offset)
        }.map(\.element)
    }

    /// The channel list (drawer): public channels, then members-only ones, each in the admins'
    /// order; proposals I am in nest under the channel they were posted in, and one whose parent
    /// is not known is at the top level (`orphans`). No group (CH-124, Xavier, 22 Dec: "groups
    /// should only be in the groups screen. Not on the left."): groups are on the Groups screen.
    func channelSections() -> (pub: [Group], members: [Group], nested: [String: [Group]], orphans: [Group]) {
        if let c = sectionsCache { return c }
        let s = computeSections()
        sectionsCache = s
        return s
    }
    private func computeSections() -> (pub: [Group], members: [Group], nested: [String: [Group]], orphans: [Group]) {
        let all = groups()
        let chans = all.filter { $0.type == .channel && !Derive.hiddenPlace($0.id) }
        let pods = all.filter { $0.isProposal && ($0.members.contains(me) || $0.admins.contains(me)) }
        let ids = Set(all.map(\.id))
        var nested = [String: [Group]]()
        // a parent that is only assumed (EV-97) is not a place to nest under: such a group is at
        // the top level, never under Townsquare
        for p in pods { if let parent = p.knownParent, ids.contains(parent) { nested[parent, default: []].append(p) } }
        let orphans = pods.filter { $0.knownParent == nil || !ids.contains($0.knownParent!) }
        let order = channelOrder()
        return (inOrder(chans.filter { isPublic($0) }, order: order), inOrder(chans.filter { !isPublic($0) }, order: order), nested, orphans)
    }

    /// Messages and thread replies that tag me (p) or name my npub, newest first (web mentions()).
    func mentionsOfMe(limit: Int = 100) -> [NostrEvent] {
        if let c = mentionsCache { return Array(c.prefix(limit)) }
        let all = computeMentions()
        mentionsCache = all
        return Array(all.prefix(limit))
    }
    private func computeMentions() -> [NostrEvent] {
        guard !me.isEmpty else { return [] }
        let npub = Bech32.npub(me).map { "nostr:" + $0 }
        let gone = deleted() // a deleted message is no mention
        var seen = Set<String>()
        var out = [NostrEvent]()
        for list in [ofKind(9), ofKind(1111)] {
            for e in list where e.pubkey != me && !gone.contains(e.id) {
                guard e.tags.contains(where: { $0.count > 1 && $0[0] == "p" && $0[1] == me }) || (npub.map { e.content.contains($0) } ?? false) else { continue }
                guard let h = e.tag("h"), !isDeleted(h), seen.insert(e.id).inserted else { continue }
                out.append(e)
            }
        }
        return out.sorted { $0.createdAt > $1.createdAt }
    }
}

/// The requests to one group that I can act on.
public struct GroupRequests: Identifiable, Hashable, Sendable {
    public let group: Group
    public let list: [Application]
    public var id: String { group.id }
}

// ---- vouches (docs/membership.md "Groups that accept by vouches") ------------------------------

public extension Derive {
    static let vouchNS = "belfry/vouch"

    /// Per request (the 9021's id): each author's latest vouch label ("vouch" / "withdrawn").
    func vouchLabels() -> [String: [String: (v: String, at: Int)]] {
        if let c = vouchLabelsCache { return c }
        var out = [String: [String: (v: String, at: Int)]]()
        for e in ofKind(1985) where e.tag("L") == Derive.vouchNS {
            guard let req = e.tag("e"), let v = e.tag("l") else { continue }
            var m = out[req] ?? [:]
            if let was = m[e.pubkey], was.at > e.createdAt { continue }
            m[e.pubkey] = (v, e.createdAt)
            out[req] = m
        }
        vouchLabelsCache = out
        return out
    }

    /// Who vouches for application A in group G now: members of G (of the belfry: not guests or
    /// agents, where this app knows), never the applicant.
    func vouchesFor(_ g: Group, _ a: Application) -> [String] {
        guard let m = vouchLabels()[a.id] else { return [] }
        return m.filter { pk, x in x.v == "vouch" && pk != a.pubkey && g.members.contains(pk) && !isGuest(pk) && !isAgent(pk) }.map(\.key).sorted()
    }

    /// May I see and decide requests to join closed group G? Only its own stewards (creator, admins
    /// by role; MOD-9…11, Xavier 2026-12-09), never a belfry steward listed in its 39001 who is
    /// neither (the server answers 403 not_allowed). An event's group keeps its rules (its hosts).
    func decidesRequests(_ g: Group) -> Bool {
        // an event's: only its hosts, the creator and co-hosts (EV-14; the belfry answers not_host
        // to anyone else); a closed group's: its own stewards (MOD-9)
        Group.typeOf(g.id) == .event ? (eventOfGroup(g.id).map { $0.creator == me || $0.hosts.contains(me) } ?? g.admins.contains(me)) : g.ownStewards.contains(me)
    }

    /// Requests to group G I can act on: all when I'm one of its admins; while it accepts by
    /// vouches, its members see them to vouch (web groupRequestsFor).
    func groupRequestsFor(_ g: Group) -> [Application] {
        guard g.closed, !g.applications.isEmpty else { return [] }
        if decidesRequests(g) { return g.applications }
        // every member sees them, reacts and replies (ONB-89, the lead 2026-12-09); only its own
        // stewards decide
        if g.members.contains(me) && !isGuest(me) && !isAgent(me) { return g.applications.filter { $0.pubkey != me } }
        return []
    }

    func groupRequests() -> [GroupRequests] {
        groups().map { GroupRequests(group: $0, list: groupRequestsFor($0)) }.filter { !$0.list.isEmpty }
    }

    /// Group requests waiting for me (admins: all; vouchers: the ones I haven't vouched for).
    func groupRequestCount() -> Int {
        groupRequests().reduce(0) { n, x in
            n + (decidesRequests(x.group) ? x.list.count : x.list.filter { !vouchesFor(x.group, $0).contains(me) }.count)
        }
    }
}

public extension Actions {
    /// A vouch (or its withdrawal) for a request to join a closed group.
    static func vouch(_ groupId: String, requestId: String, applicant: String, on: Bool = true) -> Draft {
        Draft(kind: 1985, tags: [["h", groupId], ["L", Derive.vouchNS], ["l", on ? "vouch" : "withdrawn", Derive.vouchNS], ["e", requestId], ["p", applicant]])
    }

    /// A channel's web settings (30078 d=belfry:web:<id> in the group; web setWebPage).
    static func webPage(_ groupId: String, content: [String: Any]) -> Draft {
        Draft(kind: 30078, content: JSON.encode(content), tags: [["d", Derive.webD + groupId], ["h", groupId], ["t", "belfry-web"]])
    }

    /// Public or members only (web setVisibility, SPEC 19.38). Never retroactive: going public
    /// opens a period from NOW (and turns the page on), going members only closes the open one.
    /// The settings' other keys are kept. nil when it is that already.
    static func setVisibility(_ g: Group, public pub: Bool, derive d: Derive, now: Int) -> Draft? {
        if d.isPublic(g) == pub { return nil }
        var c = d.webContent(g)
        let w = d.webPage(g)
        var periods = d.publicPeriods(g)
        let open = periods.last.map { $0.to == nil } ?? false
        if pub && !open { periods.append(PublicPeriod(from: now, to: nil)) }
        if !pub && open { periods[periods.count - 1].to = now }
        let slug = (w?.slug ?? "").isEmpty ? Derive.slugify(g.rawName.isEmpty ? g.name : g.rawName) : w!.slug
        c["on"] = pub ? true : (w?.on ?? false)
        c["visibility"] = pub ? "public" : "members"
        c["periods"] = periods.map(\.json)
        c["slug"] = slug
        return webPage(g.id, content: c)
    }

    /// What can be posted in a channel (board channels/settings "Posts"; the web settings' `posts`):
    /// nil = anything, else one of `Derive.postTypes`. The settings' other keys are kept; a
    /// channel without web settings yet gets them as members only, page off. nil when it is that already.
    /// Which kinds of post the channel takes (its Settings' four switches): `accepts` in the web
    /// setting, and `posts` beside it for older apps. Nil when nothing changes or TAKES is empty.
    static func setAccepts(_ g: Group, takes: Set<String>, derive d: Derive) -> Draft? {
        let want = takes.intersection(WebPage.kinds)
        guard !want.isEmpty else { return nil }
        let w = d.webPage(g)
        if (w?.takes ?? Set(WebPage.kinds)) == want && (w?.accepts != nil || want.count == WebPage.kinds.count) { return nil }
        var c = d.webContent(g)
        c["accepts"] = WebPage.kinds.filter(want.contains)
        // an old `posts` that is none of the kinds (e.g. "request", the requests page) is kept
        // while all four are on; it follows the rule only once a kind is off (one-shape.md d85f408)
        let old = c["posts"] as? String
        let odd = old.map { !["anything", "thread", "event", "proposal"].contains($0) } ?? false
        if !(odd && want.count == WebPage.kinds.count) { c["posts"] = WebPage.legacyPosts(want) }
        if c["on"] == nil { c["on"] = false }
        if c["visibility"] == nil { c["visibility"] = "members" }
        if (c["slug"].map { "\($0)" } ?? "").isEmpty { c["slug"] = Derive.slugify(g.rawName.isEmpty ? g.name : g.rawName) }
        return webPage(g.id, content: c)
    }

    static func setPosts(_ g: Group, posts: String?, derive d: Derive) -> Draft? {
        let want = posts.flatMap { Derive.postTypes.contains($0) ? $0 : nil }
        let w = d.webPage(g)
        if w?.posts == want { return nil }
        var c = d.webContent(g)
        if let want { c["posts"] = want } else { c["posts"] = nil }
        if c["on"] == nil { c["on"] = false }
        if c["visibility"] == nil { c["visibility"] = "members" }
        if (c["slug"].map { "\($0)" } ?? "").isEmpty { c["slug"] = Derive.slugify(g.rawName.isEmpty ? g.name : g.rawName) }
        return webPage(g.id, content: c)
    }
}

public extension Derive {
    /// Whose web settings of G count (`webPage`).
    func webAuthors(_ g: Group) -> [String] { g.admins.union(metaAuthors[g.id].map { [$0] } ?? []).sorted() }
}
