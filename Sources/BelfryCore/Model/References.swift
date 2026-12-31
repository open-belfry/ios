import Foundation

// References in a message (SPEC 19.49 = Android 19.44; vectors/references.json; the web chat's
// src/core/refs.ts is the reference implementation since 2026-11-20): any address of this
// belfry's chat (a channel and its pages, a to-do, a message, an event, a person), its event
// pages, its drop box links, and nostr:naddr of a group, an event or a proposal. Xavier: links to
// things in the belfry never show as a raw link.
// Inside the text a reference reads as its name; the last one, when the text ends with it, comes
// out of the text and shows as a preview box under it.

/// What a reference points to.
public enum RefTarget: Hashable, Sendable {
    /// A NIP-29 group by its id (a channel, a group, an event's chat, a proposal's chat).
    case group(String)
    /// An event by its page's link (slug or d) or by its coord.
    case event(link: String?, coord: String?)
    /// A proposal by its coord.
    case proposal(String)
    /// A to-do of a channel (its 2100's id).
    case todo(group: String, task: String)
    /// A comment on a channel's to-do (its 2103's id); not found: the to-do (CH-135).
    case comment(group: String, task: String, id: String)
    /// A message, or a to-do (maybe one of its comments), of a private conversation, by the inner
    /// event's id: the link never says whose conversation it is (CH-135).
    case dmMessage(String)
    case dmTodo(task: String, comment: String?)
    /// One message: of a channel (GROUP) or of an event's chat (the event's LINK).
    case message(group: String?, link: String?, id: String)
    /// A person by their key (hex).
    case person(String)
    /// A drop box link by its token.
    case drop(String)
}

public enum RefPart: Hashable, Sendable {
    case text(String)
    /// Inside the text: shown as its name.
    case ref(RefTarget)
    /// The last reference, at the very end: a preview box under the text.
    case box(RefTarget)
}

public enum References {
    static let urlRx = Rx("https?://[^\\s<>()]+[^\\s<>().,;:!?'\"]")
    static let naddrRx = Rx("nostr:(naddr1[02-9ac-hj-np-z]{20,400})")

    /// Any address of the chat: what follows "#/".
    static func hashRx(_ domain: String) -> Rx {
        let d = NSRegularExpression.escapedPattern(for: domain)
        return Rx("^https://(?:chat\\.\(d)|\(d)/chat)/#/([^?#\\s]{1,600})$")
    }

    static func eventRx(_ domain: String) -> Rx {
        let d = NSRegularExpression.escapedPattern(for: domain)
        return Rx("^https://(?:chat\\.\(d)|\(d))/events/([A-Za-z0-9_-]{1,80})/?$")
    }

    static func dropRx(_ domain: String) -> Rx {
        let d = NSRegularExpression.escapedPattern(for: domain)
        return Rx("^https://\(d)/drop/([A-Za-z0-9_-]{8,100})/?$")
    }

    static let hexRx = Rx("^[0-9a-f]{64}$")
    static let linkRx = Rx("^[A-Za-z0-9_-]{1,80}$")
    static let taskRx = Rx("^[A-Za-z0-9_-]{1,100}$")
    static let coordRx = Rx("^3192[23]:[0-9a-f]{64}:[^\\s]{1,200}$")
    /// A channel's pages that show the channel itself.
    static let groupPages: Set<String> = ["group", "info", "about", "members", "images", "photos", "files", "todos", "log", "events"]

    /// A chat route (what follows "#/") as a reference; nil for the app's places, a ticket, …
    /// (refs.ts routeRef, step for step).
    static func route(_ path: String) -> RefTarget? {
        let raw = Rx("/+$").replace(path, with: "").components(separatedBy: "/")
        if raw[0] == "dm" { return privateRoute(Array(raw.dropFirst())) }
        var seg = [String]()
        for x in raw {
            guard let d = x.removingPercentEncoding, !d.isEmpty, d.utf16.count <= 200 else { return nil }
            seg.append(d)
        }
        func at(_ i: Int) -> String? { i < seg.count ? seg[i] : nil }
        let more = Array(seg.dropFirst(4))
        guard let a = at(0), let b = at(1) else { return nil }
        let c = at(2), d = at(3)
        if a == "c", b.utf16.count <= 120 {
            guard let c else { return .group(b) }
            if c == "todo", let d, taskRx.test(d) {
                if more.isEmpty { return .todo(group: b, task: d) }
                if more.count == 2, more[0] == "c", hexRx.test(more[1]) { return .comment(group: b, task: d, id: more[1]) }
                return nil
            }
            if c == "m" || c == "thread", let d, hexRx.test(d), more.isEmpty || more == ["reply"] { return .message(group: b, link: nil, id: d) }
            if groupPages.contains(c), d == nil || (c == "info" && d == "members" && more.isEmpty) { return .group(b) }
            if c == "t", d != nil, more.isEmpty { return .group(b) }
            return nil
        }
        if a == "cal", c == nil, coordRx.test(b) { return .event(link: nil, coord: b) }
        if a == "events", linkRx.test(b) {
            guard let c else { return .event(link: b, coord: nil) }
            if c == "m", let d, hexRx.test(d), more.isEmpty { return .message(group: nil, link: b, id: d) }
            return nil // a ticket (/t/<code>) stays a link
        }
        if a == "u", c == nil {
            if hexRx.test(b) { return .person(b) }
            if let pk = Bech32.pubkey(npub: b) { return .person(pk) }
        }
        return nil
    }

    /// What follows "#/dm/": m/<id>, todo/<id>, todo/<id>/c/<id>, and the older <conv>/todos/<id>.
    private static func privateRoute(_ s: [String]) -> RefTarget? {
        guard s.count >= 2 else { return nil }
        if s.count == 2, hexRx.test(s[1]) {
            if s[0] == "m" { return .dmMessage(s[1]) }
            if s[0] == "todo" { return .dmTodo(task: s[1], comment: nil) }
        }
        if s.count == 4, s[0] == "todo", s[2] == "c", hexRx.test(s[1]), hexRx.test(s[3]) { return .dmTodo(task: s[1], comment: s[3]) }
        if s.count == 3, !s[0].isEmpty, s[1] == "todos", hexRx.test(s[2]) { return .dmTodo(task: s[2], comment: nil) }
        return nil
    }

    /// A private link's name, whatever it points to, for anybody who can't open it.
    public static let privateWord = "a link into a private conversation"
    /// The same words for everybody (CH-135).
    public static let privateMissing = "This link opens only for the people in that conversation. If you are one of them, the message may not have reached this device yet."

    /// What TOKEN (an address, or `nostr:naddr1…`) points to; nil when it isn't a reference: it
    /// stays as written.
    public static func target(_ token: String, domain: String) -> RefTarget? {
        if token.hasPrefix("nostr:") {
            guard let a = Nip19.decodeNaddr(String(token.dropFirst(6))) else { return nil }
            switch a.kind {
            case 39000: return .group(a.identifier)
            case 31922, 31923: return .event(link: nil, coord: "\(a.kind):\(a.pubkey):\(a.identifier)")
            case 30023: return .proposal("\(a.kind):\(a.pubkey):\(a.identifier)")
            default: return nil
            }
        }
        guard !domain.isEmpty else { return nil }
        if let m = hashRx(domain).first(token), let path = m[1] { return route(path) }
        if let m = eventRx(domain).first(token), let link = m[1] { return .event(link: link, coord: nil) }
        if let m = dropRx(domain).first(token), let t = m[1] { return .drop(t) }
        return nil
    }

    /// TEXT as parts: text, a reference inside the text, and the box (the last reference, when
    /// the text trimmed of trailing white space ends with it).
    public static func parts(_ text: String, domain: String) -> [RefPart] {
        let ns = text as NSString
        var found = [(start: Int, end: Int, t: RefTarget)]()
        for re in [naddrRx, urlRx] {
            for m in re.matches(text) {
                if let t = target(m.whole, domain: domain) { found.append((m.range.location, m.range.location + m.range.length, t)) }
            }
        }
        found.sort { $0.start < $1.start }
        var out = [RefPart]()
        func push(_ s: String) {
            if s.isEmpty { return }
            if case .text(let l)? = out.last { out[out.count - 1] = .text(l + s) } else { out.append(.text(s)) }
        }
        let trimmedEnd = (trimEnd(text) as NSString).length
        var last = 0
        for (i, f) in found.enumerated() {
            if f.start < last { continue }
            push(ns.substring(with: NSRange(location: last, length: f.start - last)))
            if i == found.count - 1 && f.end == trimmedEnd {
                if case .text(let l)? = out.last {
                    let t = trimEnd(l)
                    if t.isEmpty { out.removeLast() } else { out[out.count - 1] = .text(t) }
                }
                out.append(.box(f.t))
            } else {
                out.append(.ref(f.t))
            }
            last = f.end
        }
        if case .box? = out.last { return out }
        push(ns.substring(from: last))
        return out
    }

    // ---- plain text (one-line previews: the channel list, notifications, the pinned line, search
    // results, the DM list; SPEC 19.61): every reference reads as the thing's name, never its
    // address; a thing not known on this device reads as a generic word.

    /// The key a name is known by (vectors/references.json `known`).
    public static func refKey(_ r: RefTarget) -> String {
        switch r {
        case .group(let id): return "group:" + id
        case .event(let link, let coord): return "event:" + (coord ?? link ?? "")
        case .proposal(let coord): return "proposal:" + coord
        case .todo(let g, let task), .comment(let g, let task, _): return "todo:\(g)/\(task)"
        case .dmMessage(let id): return "dm_message:" + id
        case .dmTodo(let task, _): return "dm_todo:" + task
        case .message(_, _, let id): return "message:" + id
        case .person(let pk): return "person:" + pk
        case .drop(let token): return "drop:" + token
        }
    }

    /// The word for a thing not known (yet) on this device: never its address. A channel keeps
    /// "#channel", a group "#group" (vectors/channel-refs.json).
    public static func genericWord(_ r: RefTarget) -> String {
        switch r {
        case .group(let id):
            if id.hasPrefix("prop-") { return "a proposal" }
            if id.hasPrefix("pod-") { return "#group" }
            if id.hasPrefix("ev-") || id.hasPrefix("ws-") { return "an event" }
            return "#channel"
        case .event: return "an event"
        case .proposal: return "a proposal"
        case .todo, .comment: return "a to-do"
        case .dmMessage, .dmTodo: return privateWord
        case .message: return "a message"
        case .person: return "someone"
        case .drop: return "a drop box"
        }
    }

    static let npubRx = Rx("nostr:npub1[02-9ac-hj-np-z]+")

    /// TEXT as plain text: mentions as NPUB, each reference as NAME(r), else its generic word. A
    /// box at the end follows the text after one space.
    public static func plain(_ text: String, domain: String, npub: String = "@…", name: (RefTarget) -> String?) -> String {
        var out = ""
        for p in parts(text, domain: domain) {
            switch p {
            case .text(let s): out += npubRx.replace(s, with: NSRegularExpression.escapedTemplate(for: npub))
            case .ref(let r): out += name(r).flatMap { $0.isEmpty ? nil : $0 } ?? genericWord(r)
            case .box(let r):
                if !out.isEmpty, !Rx("\\s$").test(out) { out += " " }
                out += name(r).flatMap { $0.isEmpty ? nil : $0 } ?? genericWord(r)
            }
        }
        return out
    }

    /// A message's text as its box shows it: one line of at most 160 units.
    public static func excerpt(_ text: String) -> String {
        let s = Rx("\\s+").replace(Markdown.beforeFold(text), with: " ").jsTrim()
        let ns = s as NSString
        return ns.length > 160 ? ns.substring(to: 159) + "…" : s
    }

    /// JavaScript's `s.replace(/\s+$/u, '')`.
    static func trimEnd(_ s: String) -> String { Rx("\\s+$").replace(s, with: "") }

    /// The text to draw (the box taken out, the references inside left as written: the text view
    /// names them) and the box, if any.
    public static func split(_ text: String, domain: String) -> (text: String, box: RefTarget?) {
        let ps = parts(text, domain: domain)
        guard case .box(let b)? = ps.last else { return (text, nil) }
        // everything before the box, as written
        let ns = text as NSString
        let trimmed = (trimEnd(text) as NSString).length
        // the box's token is the last reference token: find where it starts
        var start = trimmed
        for re in [naddrRx, urlRx] {
            for m in re.matches(text) where m.range.location + m.range.length == trimmed && target(m.whole, domain: domain) != nil {
                start = min(start, m.range.location)
            }
        }
        return (trimEnd(ns.substring(to: start)), b)
    }
}

/// Where a reference opens.
public enum RefOpen: Hashable, Sendable {
    case channel(String)
    case event(String)
    /// A message of a channel: the channel scrolled to it (or its thread).
    case message(group: String, id: String)
    case todo(group: String, task: String)
    /// A to-do scrolled to one of its comments.
    case comment(group: String, task: String, id: String)
    case dmMessage(String)
    case dmTodo(task: String, comment: String?)
    case person(String)
    /// A page outside the app (a drop box).
    case url(String)
}

/// A reference as it is shown: its name inside the text, and the lines of its box.
public struct RefShown: Hashable, Sendable {
    public enum Kind: String, Sendable { case channel, group, event, proposal, todo, message, person, drop, locked, deleted, unknown }
    public var kind: Kind
    /// Inside the text: "#Garden", "Repair café", "Quiet hours after 22:00"; never an id or a slug.
    public var name: String
    /// The box: its title and the line under it ("Channel · 12 members", "Proposal in #Townsquare").
    public var title: String
    public var line: String
    public var about: String = ""
    /// Nil: nothing to open (not here yet, can't open it, deleted).
    public var open: RefOpen?
    /// An event: the app's own event card is its box.
    public var event: EventRef?
    /// A person, or a message's author: their face is the box's picture.
    public var face: String?
    /// A to-do that is done.
    public var done = false
    /// A drop box: until when it takes files (unix seconds).
    public var until: Int?
}

public extension Derive {
    /// How reference T reads for me (SPEC 19.49): the name, the box's lines, where it opens.
    /// EXCERPT false: a message's text is left out (one-line previews name it only).
    func refShown(_ t: RefTarget, excerpt: Bool = true) -> RefShown {
        switch t {
        case .person(let pk):
            let n5 = profiles()[pk]?.nip05 ?? ""
            let name = displayName(pk)
            return RefShown(kind: .person, name: "@" + (realName(pk).isEmpty ? name : realName(pk)), title: name,
                            line: isGuest(pk) ? "Guest" : n5.contains("@") ? n5 : isAgent(pk) ? "Agent" : "Person",
                            open: .person(pk), face: pk)
        case .drop(let token):
            let url = RefOpen.url(dropURL(token))
            // each person's newest with this token (Android's rule): one that is still there counts, the
            // oldest of them, whatever somebody else wrote or took back
            var each = [String: NostrEvent]()
            for e in ofKind(30078) where e.tag("d") == "drop:" + token {
                if let had = each[e.pubkey], Derive.byTime(e, had) { continue }
                each[e.pubkey] = e
            }
            if each.isEmpty {
                return RefShown(kind: .drop, name: "a drop box", title: "Drop box", line: "Send files without an account", open: url)
            }
            func ends(_ e: NostrEvent) -> Int { Int(Double(e.tag("expiration") ?? "") ?? 0) }
            let gone = deleted(), now = Int.now
            let there = each.values.filter { e in
                !gone.contains(e.id) && !gone.contains("30078:\(e.pubkey):drop:\(token)") && !(ends(e) > 0 && ends(e) <= now)
            }
            guard let e = there.min(by: Derive.byTime) else {
                return RefShown(kind: .deleted, name: "an ended drop box", title: "An ended drop box", line: "")
            }
            let until = ends(e)
            let g = e.tag("h").flatMap { group($0) }
            return RefShown(kind: .drop, name: "the drop box" + (g.flatMap { $0.named ? " of #" + $0.name : nil } ?? ""), title: "Drop box",
                            line: g.map { "Files go to " + $0.label } ?? "Send files without an account", open: url, until: until > 0 ? until : nil)
        case .todo(let gid, let task):
            guard let g = group(gid) else {
                return isDeleted(gid) ? RefShown(kind: .deleted, name: "a deleted to-do", title: "A deleted to-do", line: "")
                    : RefShown(kind: .unknown, name: "To-do", title: "To-do", line: "")
            }
            guard mayRead(g, me) else {
                return RefShown(kind: .locked, name: "a to-do in a closed channel", title: "A to-do in a closed channel", line: g.isPrivate ? "Only its members can open it" : "Only members of \(ctx.communityName.isEmpty ? "this belfry" : ctx.communityName) can open it")
            }
            guard let t = tasksWithMoved(gid).first(where: { $0.id == task }) else { return RefShown(kind: .unknown, name: "To-do", title: "To-do", line: "") }
            return RefShown(kind: .todo, name: (t.done ? "☑ " : "☐ ") + shownWords(t.title), title: shownWords(t.title), line: "To-do in " + g.label + " · " + todoState(t, in: gid),
                            open: .todo(group: gid, task: task), done: t.done)
        case .comment(let gid, let task, let id):
            var s = refShown(.todo(group: gid, task: task))
            if s.open != nil { s.open = .comment(group: gid, task: task, id: id) }
            return s
        case .dmMessage, .dmTodo:
            // whether this device holds it is the messages' to say (`DirectMessages.refShown`)
            return RefShown(kind: .locked, name: References.privateWord, title: "A link into a private conversation", line: References.privateMissing)
        case .message(let group, let link, let id):
            let ev = link.flatMap { eventByLink($0) }
            let gid = group ?? ev?.groupId
            let g = gid.flatMap { self.group($0) }
            if let gid, g == nil, isDeleted(gid) { return RefShown(kind: .deleted, name: "a deleted message", title: "A deleted message", line: "") }
            if let g, !mayRead(g, me) {
                return RefShown(kind: .locked, name: "a message in a closed channel", title: "A message in a closed channel", line: g.isPrivate ? "Only its members can open it" : "Only members of \(ctx.communityName.isEmpty ? "this belfry" : ctx.communityName) can open it")
            }
            if deleted().contains(id) { return RefShown(kind: .deleted, name: "a deleted message", title: "A deleted message", line: "") }
            guard let g, let m = message(g.id, id) else { return RefShown(kind: .unknown, name: "Message", title: "Message", line: "") }
            let e = ev ?? eventOfGroup(g.id)
            let who = m.pubkey == me ? "you" : displayName(m.pubkey)
            return RefShown(kind: .message, name: "a message from " + who, title: displayName(m.pubkey),
                            line: "Message in " + (e?.title ?? g.label), about: excerpt ? References.excerpt(plainRefs(Markdown.unmarked(Markdown.fold(m.text)?.before ?? m.text))) : "",
                            open: .message(group: g.id, id: id), face: m.pubkey)
        case .event(let link, let coord):
            let ref = EventRef(coord: coord, link: link)
            if let e = coord.flatMap({ calEvent($0) }) ?? link.flatMap({ eventByLink($0) }) {
                return RefShown(kind: .event, name: e.title, title: e.title, line: "Event", open: .event(e.coord), event: EventRef(coord: e.coord))
            }
            return RefShown(kind: .unknown, name: "Event", title: "Event", line: "", open: nil, event: ref)
        case .proposal(let coord):
            guard let p = proposals.first(where: { $0.coord == coord }) else {
                return RefShown(kind: .unknown, name: "Proposal", title: "Proposal", line: "")
            }
            return shown(p)
        case .group(let id):
            if isDeleted(id) {
                let w = "a deleted " + Group.kindWord(id)
                return RefShown(kind: .deleted, name: w, title: cap(w), line: "")
            }
            guard let g = group(id) else {
                // not here yet: the kind's word (vectors/channel-refs.json: "#channel")
                let w = "#" + Group.kindWord(id)
                return RefShown(kind: .unknown, name: w, title: w, line: "")
            }
            guard mayRead(g, me) else {
                let w = g.isPod ? "a closed group" : "a members-only channel"
                return RefShown(kind: .locked, name: w, title: cap(w), line: "Only members of \(ctx.communityName.isEmpty ? "this belfry" : ctx.communityName) can open it")
            }
            // an event's chat reads as its event, a proposal's chat as its proposal
            if g.isEvent, let e = eventOfGroup(id) { return refShown(.event(link: nil, coord: e.coord)) }
            if g.isProposal, let p = proposals.first(where: { $0.groupId == id }) { return shown(p) }
            let name = "#" + (g.named ? g.name : Group.kindWord(id))
            let word = g.isPod ? "Group" : "Channel"
            return RefShown(kind: g.isPod ? .group : .channel, name: name, title: name, line: word + " · " + membersWord(g.members.count),
                            about: g.about, open: .channel(id))
        }
    }

    /// A reference's name in plain text, as far as this device knows; nil: its generic word.
    func plainName(_ t: RefTarget) -> String? {
        let s = refShown(t, excerpt: false)
        if s.kind == .unknown { return nil }
        if case .group(let id) = t, let g = group(id), !g.named, s.kind == .channel || s.kind == .group { return nil }
        if s.kind == .drop, s.until == nil, s.name == "a drop box" { return nil }
        return s.name
    }

    private func shown(_ p: Proposal) -> RefShown {
        let parent = group(p.groupId)?.parent.map { label($0) }
        return RefShown(kind: .proposal, name: p.title, title: p.title, line: parent.map { "Proposal in " + $0 } ?? "Proposal", open: .channel(p.groupId))
    }
}
