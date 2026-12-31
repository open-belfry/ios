import Foundation

// The events of the actions added since milestone 1 (SPEC 19): edits, pins, to-dos, pods,
// proposals, drop links, profiles, labels, inbox cards, Belfry events. Pure: random ids and the
// time come in as parameters. Port of the web chat's actions.ts / events.ts (Android Actions.kt).

/// Who can join a new group (the New group form).
public enum GroupAccess: String, Hashable, Sendable, CaseIterable {
    case open, closed, `private`
    public var title: String { self == .open ? "Open" : self == .closed ? "Closed" : "Private" }
    public var line: String { self == .open ? "Any member can join" : self == .closed ? "Members apply to join" : "Only invited people" }
}

public struct PodAccess: Hashable, Sendable {
    public var closed = false
    public var prompt = ""
    public init(closed: Bool = false, prompt: String = "") { self.closed = closed; self.prompt = prompt }
}

public struct NewProposal: Hashable, Sendable {
    public var title: String
    public var summary = ""
    public var text = ""
    public var status: ProposalStatus = .draft
    /// A new version of the website (an nsite ref): it goes live once a belfry admin marks the
    /// proposal Passed (web 6d267c1; Belfry's website.py watches the card in #website).
    public var website: String?
    /// The parts of the site it is for (`path` tags, Belfry e598f3f, homepage.md); empty = the whole site.
    public var paths: [String] = []
    public init(title: String, summary: String = "", text: String = "", status: ProposalStatus = .draft, website: String? = nil, paths: [String] = []) {
        self.title = title; self.summary = summary; self.text = text; self.status = status; self.website = website; self.paths = paths
    }
}

/// What the event form says (make or edit).
public struct EventForm: Hashable, Sendable {
    public var title: String
    public var description = ""
    public var allDay = false
    /// Timed: Unix seconds.
    public var start = 0
    public var end: Int?
    /// All day: ISO dates.
    public var startDate = ""
    public var endDate: String?
    /// IANA zone of the times.
    public var tz = "UTC"
    public var location = ""
    public var online = ""
    /// The event's own outside site ("Event website", ["website", url]; canvas Event form), https.
    public var website = ""
    public var visibility: Visibility = .members
    public var slug = ""
    public var cover: String?
    /// Making an event: coming takes an application with this question (one 30402 ticket).
    public var applicationPrompt: String?
    public init(title: String) { self.title = title }
}

public struct TicketForm: Hashable, Sendable {
    public var id: String?
    public var title: String
    public var summary = ""
    /// Digits, or "" for no limit.
    public var quantity = ""
    public var closed = false
    public var prompt = ""
    public var members = false
    public var position = 0
    /// The plain price (SPEC 19.51): a decimal amount, "" = free.
    public var price = ""
    /// "EUR", "USD", "HOUR", or the host's own label.
    public var currency = "EUR"
    /// A VAT rate in percent, "" = none stated (only written on a 3-letter currency).
    public var vat = ""
    public var vatIncluded = false
    /// The ticket as it was: every tag this form does not show goes back as it is (`KeptTags`).
    public var source: [Tag] = []
    public var sourceContent: String?
    public init(id: String? = nil, title: String) { self.id = id; self.title = title }

    /// The form to edit an existing ticket type.
    public init(_ t: Ticket) {
        self.init(id: t.id, title: t.title)
        summary = t.summary; quantity = t.quantity.map(String.init) ?? ""; closed = t.closed; prompt = t.prompt
        members = t.members; position = t.position
        readPrice(t.ev?.tags ?? [])
        source = t.ev?.tags ?? []
        sourceContent = t.ev?.content
    }

    /// Only the price as the form would show it (to see what changed).
    init(source tags: [Tag]) { self.init(title: ""); readPrice(tags) }

    private mutating func readPrice(_ tags: [Tag]) {
        if let p = tags.first(where: { $0.first == "price" }) {
            if p.count > 1 { price = p[1] }
            if p.count > 2, !p[2].isEmpty { currency = p[2] }
        }
        if let v = tags.first(where: { $0.first == "vat" }), v.count > 1 { vat = v[1]; vatIncluded = v.count > 2 && v[2] == "included" }
    }

    /// The price as typed: nil = free; an amount that can't be read is `.invalid`.
    public enum PriceCheck: Equatable { case free, invalid, priced(amount: String, currency: String) }
    public var priceCheck: PriceCheck {
        let raw = price.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: ",", with: ".")
        if raw.isEmpty { return .free }
        guard let got = TicketPrice.amount(raw, currency) else { return .invalid }
        return (Double(got.0) ?? 0) == 0 ? .free : .priced(amount: got.0, currency: got.1)
    }
    public var vatValid: Bool {
        let v = vat.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: ",", with: ".")
        return v.isEmpty || TicketPrice.vatRx.test(v)
    }
}

public extension Actions {
    static let defaultPrompt = "Why do you want to join, and what would you bring?"
    static let suggestedLabels = ["organiser", "speaker", "volunteer", "maintainer", "host", "newcomer"]

    // ---- messages ----

    /// A message with the `a` tags of the events its text links to (SPEC 19.18 cards).
    static func postMessage(_ group: String, text: String, topic: String?, announce: Bool, eventTags: [Tag]) -> Draft {
        var d = postMessage(group, text: text, topic: topic, announce: announce)
        d.tags += eventTags
        return d
    }

    /// Edit my own message or thread reply (SPEC 19.1): kind 1010 naming it, with the new text;
    /// its photos, the topic it was sent in and an announcement mark stay.
    static func editMessage(_ group: String, _ m: Message, text: String) -> Draft {
        let typed = Set(Topics.hashtags(m.text))
        let imeta = m.ev.tags.filter { $0.first == "imeta" }
        let urls = imeta.compactMap { t in t.first(where: { $0.hasPrefix("url ") }).map { String($0.dropFirst(4)) } }.filter { !$0.isEmpty }
        var topics = [String]()
        for t in m.ev.tags where t.count >= 2 && t[0] == "t" && !t[1].isEmpty {
            let n = Topics.norm(t[1])
            if !typed.contains(n), !topics.contains(n) { topics.append(n) }
        }
        for h in Topics.hashtags(text) where !topics.contains(h) { topics.append(h) }
        let content = ([text] + urls).filter { !$0.isEmpty }.joined(separator: "\n")
        let tags: [Tag] = [["h", group], ["e", m.ev.id], ["k", String(m.ev.kind)]] + imeta + topics.map { ["t", $0] } + Mentions.tags(text)
        return Draft(kind: Derive.editKind, content: content, tags: tags)
    }

    /// Pin a message as the channel's notice, or unpin it (SPEC 19.10).
    static func pinMessage(_ group: String, messageId: String, pin: Bool) -> Draft {
        Draft(kind: 1985, tags: [["h", group], ["L", Derive.pinNS], ["l", pin ? "pinned" : "unpinned", Derive.pinNS], ["e", messageId]])
    }

    /// One tap adds, a second removes; nil when my reaction is still in the outbox.
    static func toggleReaction(_ group: String, messageId: String, author: String, emoji: String, mine: String?, minePending: Bool) -> Draft? {
        if let mine { return minePending ? nil : unreact(group, reactionId: mine) }
        return react(group, messageId: messageId, author: author, emoji: emoji)
    }

    // ---- pods ----

    static func newPodId(_ name: String, random: (Int) -> String = { Crypto.random($0).hex }) -> String {
        "pod-" + slug(name, random: { random(3) }).sliceUnits(24) + "-" + random(2)
    }

    static func accessTags(_ a: PodAccess) -> [Tag] {
        if a.closed {
            let p = a.prompt.jsTrim()
            return [["closed"], ["prompt", p.isEmpty ? defaultPrompt : p]]
        }
        return [["open"]]
    }

    /// A new group from the New group form (one-shape.md "Groups: open, closed, private"): Open =
    /// `open`, `public`; Closed = `closed`, `public` (no question yet: that is in its Settings);
    /// Private = `closed`, `private`, and no announcement in its parent (it is in no list).
    static func createGroup(id: String, name: String, about: String, parent: String = generalId, access: GroupAccess) -> [Draft] {
        let tags: [Tag]
        switch access {
        case .open: tags = [["open"], ["public"]]
        case .closed: tags = [["closed"], ["public"]]
        case .private: tags = [["closed"], ["private"]]
        }
        var out = [Draft(kind: 9007, tags: [["h", id]]),
                   Draft(kind: 9002, tags: [["h", id], ["name", name], ["about", about]] + tags)]
        if access != .private {
            out.append(Draft(kind: 9, content: "⬡ New pod: \(name)" + (about.isEmpty ? "" : " · \(about)"), tags: [["h", parent], ["pod", id]]))
        }
        return out
    }

    /// The people the creator picked after the form: one 9000 each, ["p", pubkey, "member"].
    static func addPeople(_ id: String, _ pubkeys: [String]) -> [Draft] {
        var seen = Set<String>()
        return pubkeys.filter { seen.insert($0).inserted }.map { admit(id, pubkey: $0) }
    }

    /// A pod: its own group `pod-…`, announced in its parent by a post with a `pod` tag.
    static func createPod(id: String, name: String, about: String, parent: String = generalId, access: PodAccess = PodAccess()) -> [Draft] {
        [Draft(kind: 9007, tags: [["h", id]]),
         Draft(kind: 9002, tags: [["h", id], ["name", name], ["about", about]] + accessTags(access)),
         Draft(kind: 9, content: "⬡ New pod: \(name)" + (about.isEmpty ? "" : " · \(about)"), tags: [["h", parent], ["pod", id]])]
    }

    static func editPod(_ id: String, name: String, about: String, access: PodAccess) -> Draft {
        Draft(kind: 9002, tags: [["h", id], ["name", name], ["about", about]] + accessTags(access))
    }

    /// A 9002 that changes only what is given and keeps the rest of G's metadata (the relay
    /// replaces the whole metadata on each 9002: one with only a name dropped closed / prompt /
    /// vouches / picture).
    static func groupMeta(_ g: Group, name: String? = nil, about: String? = nil, picture: String? = nil, closed: Bool? = nil, prompt: String? = nil, archived: Bool? = nil, vouches: Int? = nil, isPrivate: Bool? = nil, tags newTags: [String]? = nil) -> Draft {
        // ENC-114: a private group stays private and closed, whatever a form opened before it became so says
        let isPrivate = g.isPrivate && (isPrivate == false || !g.metaExtra.contains(["private"])) ? true : isPrivate
        // a name not known here is left out, never written as "" or the id (Xavier 2026-11-18)
        let n = name ?? g.fullName
        var tags: [Tag] = [["h", g.id]] + (n.isEmpty ? [] : [["name", PlaceNames.wire(id: g.id, name: n)]]) + [["about", about ?? g.about]]
        let pic = picture ?? g.picture ?? ""
        if !pic.isEmpty { tags.append(["picture", pic]) }
        let isClosed = g.isPrivate || (closed ?? g.closed)
        tags.append([isClosed ? "closed" : "open"])
        let p = (prompt ?? g.prompt ?? "").jsTrim()
        if isClosed { tags.append(["prompt", p.isEmpty ? defaultPrompt : p]) }
        let v = max(0, min(5, vouches ?? g.vouches))
        if isClosed && v > 0 { tags.append(["vouches", String(v)]) }
        // archived (SPEC 19.30): said when it changes, kept while it is on
        if let archived { tags.append(["archived", archived ? "1" : "0"]) } else if g.archived { tags.append(["archived", "1"]) }
        // private / public (one-shape.md): kept as the relay has it unless it is being changed
        // (a private group is closed: Private = `closed`, `private`)
        var extra = g.metaExtra
        if g.isPrivate { extra.removeAll { $0 == ["public"] } }
        if let isPrivate {
            extra.removeAll { $0 == ["private"] || $0 == ["public"] }
            tags.append([isPrivate ? "private" : "public"])
        }
        // CH-123: the group's hashtags; kept (they are in `extra`) unless they are being changed
        if let newTags {
            extra.removeAll { $0.first == "t" }
            tags += GroupTags.clean(newTags).map { ["t", $0] }
        }
        tags += extra // what the relay's copy holds that this app doesn't model (web metaTags)
        return Draft(kind: 9002, tags: tags)
    }

    static func admit(_ id: String, pubkey: String) -> Draft { Draft(kind: 9000, tags: [["h", id], ["p", pubkey, "member"]]) }
    static func decline(_ id: String, pubkey: String) -> Draft { Draft(kind: 9001, tags: [["h", id], ["p", pubkey]]) }

    // ---- channel settings ----

    /// Close or reopen an e-mail card.
    static func setCardStatus(_ group: String, card: String, closed: Bool) -> Draft {
        Draft(kind: 1985, tags: [["h", group], ["L", Derive.inboxNS], ["l", closed ? "closed" : "open", Derive.inboxNS], ["e", card]])
    }

    /// CH-96 "Not spam": a steward accepts an unverified sender's thread (CARD = any of its e-mails).
    static func acceptMailSender(_ group: String, card: String) -> Draft {
        Draft(kind: 1985, tags: [["h", group], ["L", Derive.mailSenderNS], ["l", "accepted", Derive.mailSenderNS], ["e", card]])
    }

    /// Who has an e-mail card; ASSIGNEE "" = nobody.
    static func assignCard(_ group: String, card: String, assignee: String) -> Draft {
        Draft(kind: 1985, tags: [["h", group], ["L", Derive.inboxNS], ["l", "assigned", Derive.inboxNS], ["e", card]] + (assignee.isEmpty ? [] : [["p", assignee]]))
    }

    /// A channel's pinned topics: one label event with the whole list (latest wins).
    static func setTopics(_ group: String, _ list: [String]) -> Draft {
        var seen = [String]()
        for t in list.map(Topics.norm) where !seen.contains(t) { seen.append(t) }
        return Draft(kind: 1985, tags: [["h", group], ["L", "#t"]] + seen.map { ["l", $0, "#t"] })
    }

    static func pinTopic(_ group: String, pinned: [String], topic: String, pin: Bool) -> Draft {
        let t = Topics.norm(topic)
        return setTopics(group, pin ? pinned + [t] : pinned.filter { $0 != t })
    }

    static func setMemberLabels(_ group: String, pubkey: String, labels: [String]) -> Draft {
        Draft(kind: 1985, tags: [["h", group], ["L", Derive.labelNS]] + labels.map { ["l", $0, Derive.labelNS] } + [["p", pubkey]])
    }

    // ---- to-dos (tasklist.sh) ----

    static func taskTags(_ group: String) -> [Tag] { [["t", Derive.listIdFor(group)], ["h", group]] }

    /// A to-do's text holds this many UTF-16 units (SPEC 19.8); the forms refuse more, they never cut.
    static let taskLimit = 300
    /// How many units TITLE (trimmed) is over the limit; 0 when it fits.
    static func taskOver(_ title: String) -> Int { max(0, title.jsTrim().utf16.count - taskLimit) }
    /// What a to-do form says under its field: nil while far from the limit.
    static func taskLimitLine(_ title: String) -> String? {
        let n = title.jsTrim().utf16.count
        if n > taskLimit { let o = n - taskLimit; return "\(o) character\(o == 1 ? "" : "s") too long. A to-do holds \(taskLimit); put the rest in a comment on it." }
        return n >= taskLimit - 50 ? "\(n) of \(taskLimit)" : nil
    }

    /// A to-do; FROM = the message it was made from (a `q` tag).
    static func addTask(_ group: String, title: String, from: String? = nil, due: Int? = nil) -> Draft {
        Draft(kind: 2100, content: title.sliceUnits(taskLimit), tags: taskTags(group) + (from.map { [["q", $0]] } ?? []) + (due.map { [["due", String($0)]] } ?? []))
    }

    /// ACTION: claim | unclaim | done | undone | delete
    static func taskAction(_ group: String, taskId: String, action: String) -> Draft {
        Draft(kind: 2101, tags: [["e", taskId], ["action", action]] + taskTags(group))
    }

    /// Who a to-do is on (SPEC 19.41 = Android 19.40). TO = me: `claim`; TO = someone else:
    /// `assign` + `["p", TO]`; nil while it is on me: `unclaim`; nil while it is on someone else:
    /// `unassign` + `["p", <that assignee>]`.
    /// A to-do by its id alone, given to TO (a new one, still queued: its local id, CH-110).
    static func assignTask(_ group: String, taskId: String, to: String, me: String) -> Draft {
        if to == me { return taskAction(group, taskId: taskId, action: "claim") }
        return Draft(kind: 2101, tags: [["e", taskId], ["action", "assign"], ["p", to]] + taskTags(group))
    }

    /// Given to everybody of the place (CH-118, SPEC 19.84): `assign` with `["each","1"]` and no `p`.
    static func assignEverybody(_ group: String, taskId: String) -> Draft {
        Draft(kind: 2101, tags: [["e", taskId], ["action", "assign"], ["each", "1"]] + taskTags(group))
    }

    static func assignTask(_ group: String, task: TodoTask, to: String?, me: String) -> Draft {
        // everybody's, taken off everybody: `unassign` with `each`, no `p`
        if to == nil, task.everybody {
            return Draft(kind: 2101, tags: [["e", task.id], ["action", "unassign"], ["each", "1"]] + taskTags(group))
        }
        if let to {
            if to == me { return taskAction(group, taskId: task.id, action: "claim") }
            return Draft(kind: 2101, tags: [["e", task.id], ["action", "assign"], ["p", to]] + taskTags(group))
        }
        guard let a = task.assignee, a != me else { return taskAction(group, taskId: task.id, action: "unclaim") }
        return Draft(kind: 2101, tags: [["e", task.id], ["action", "unassign"], ["p", a]] + taskTags(group))
    }

    /// A to-do comment (CH-101): as a kind 9 for files and mentions: the file's address in the text +
    /// one `imeta` per file (added at send time by the outbox), `nostr:npub…` + one `p` per person,
    /// channel references in the text; after ["e", task] and the group's tags.
    /// EVENTTAGS: the `a` of an event / proposal named in the text, as a kind 9 carries (CH-101).
    static func commentTask(_ group: String, taskId: String, text: String, eventTags: [Tag] = []) -> Draft {
        let t = text.sliceUnits(2000)
        return Draft(kind: 2103, content: t, tags: [["e", taskId]] + taskTags(group) + Mentions.tags(t) + eventTags)
    }

    // ---- proposals ----

    static func proposalTags(d: String, group: String, title: String, summary: String, version: Int, status: ProposalStatus, groupsRelay: String, now: Int, website: String? = nil, paths: [String] = []) -> [Tag] {
        [["d", d], ["title", title], ["summary", summary], ["t", "proposal"], ["h", group, groupsRelay],
         ["version", String(version)], ["status", status.rawValue], ["published_at", String(now)]]
            + (website.map { [["t", "website"], ["website", $0]] + websitePathTags(paths) } ?? [])
    }

    /// One `["path", p]` per part of the site a website version is for (kept on every version).
    static func websitePathTags(_ paths: [String]) -> [Tag] { paths.map { ["path", $0] } }

    static func openVote(_ group: String, coord: String, title: String, version: Int) -> Draft {
        Draft(kind: 1068, content: "\(title) (version \(version)): do you approve?",
              tags: [["h", group], ["a", coord], ["version", String(version)], ["polltype", "singlechoice"]] + Proposal.voteOptions.map { ["option", $0.id, $0.label] })
    }

    /// A proposal: its own chat, its text (version 1) and a card in the parent. Returns the chat's id and the drafts.
    static func createProposal(_ n: NewProposal, parent: String, me: String, groupsRelay: String, mainRelay: String, now: Int, x: String = Crypto.random(3).hex) -> (String, [Draft]) {
        let group = "prop-" + slug(n.title).sliceUnits(24) + "-" + x
        let d = "proposal-" + x
        let coord = "30023:\(me):\(d)"
        var out = createChannel(id: group, name: n.title, about: n.summary.isEmpty ? "Proposal" : n.summary)
        out.append(Draft(.main, kind: 30023, content: n.text, tags: proposalTags(d: d, group: group, title: n.title, summary: n.summary, version: 1, status: n.status, groupsRelay: groupsRelay, now: now, website: n.website, paths: n.paths)))
        out.append(Draft(kind: 9, content: "📝 Proposal: \(n.title)" + (n.summary.isEmpty ? "" : " · \(n.summary)"),
                         tags: [["h", parent], ["proposal", group], ["a", coord, mainRelay]] + (n.website.map { [["website", $0]] + websitePathTags(n.paths) } ?? [])))
        if n.status == .voting { out.append(openVote(group, coord: coord, title: n.title, version: 1)) }
        return (group, out)
    }

    /// A new version: the text replaced (same d, version + 1), a note in its chat, a new poll while under vote.
    static func reviseProposal(_ p: Proposal, title: String, summary: String, text: String, note: String, groupsRelay: String, mainRelay: String, now: Int) -> [Draft] {
        let version = p.version + 1
        var out = [Draft(.main, kind: 30023, content: text, tags: proposalTags(d: p.d, group: p.groupId, title: title, summary: summary, version: version, status: p.status, groupsRelay: groupsRelay, now: now, website: p.website, paths: p.paths))]
        let nt = note.jsTrim()
        out.append(Draft(kind: 9, content: "📝 Version \(version)" + (nt.isEmpty ? "" : ": \(nt)"), tags: [["h", p.groupId], ["a", p.coord, mainRelay], ["version", String(version)]]))
        if p.status == .voting { out.append(openVote(p.groupId, coord: p.coord, title: title, version: version)) }
        return out
    }

    static func setProposalStatus(_ p: Proposal, _ status: ProposalStatus) -> [Draft] {
        var out = [Draft(kind: 1985, tags: [["h", p.groupId], ["L", Derive.proposalNS], ["l", status.rawValue, Derive.proposalNS], ["a", p.coord]])]
        if status == .voting, p.poll == nil || p.poll!.version != p.version { out.append(openVote(p.groupId, coord: p.coord, title: p.fullTitle, version: p.version)) }
        return out
    }

    /// nil when there is no poll to answer.
    static func vote(_ p: Proposal, option: String) -> Draft? {
        guard let poll = p.poll else { return nil }
        return Draft(kind: 1018, tags: [["h", p.groupId], ["e", poll.ev.id], ["response", option]])
    }

    // ---- drop box links ----

    /// A fresh link token: 16 random bytes, base64url without padding.
    static func newDropToken() -> String { Crypto.base64url(Crypto.random(16)) }

    /// DAYS 1, 7 or 30; LOGIN: uploaders must be signed in.
    static func createDropLink(_ group: String, days: Int, login: Bool, now: Int, token: String = newDropToken()) -> (String, Draft) {
        let expires = now + days * 86400
        return (token, Draft(kind: 30078, tags: [["d", "drop:" + token], ["h", group], ["expiration", String(expires)]] + (login ? [["login"]] : []) +
                             [["alt", "Drop box link: upload photos and files to this channel"]]))
    }

    /// End a drop box link (kind 5 by its author: the event and its address).
    static func endDropLink(_ l: DropLink) -> Draft {
        Draft(kind: 5, tags: [["h", l.groupId], ["e", l.ev.id], ["a", "30078:\(l.ev.pubkey):drop:\(l.token)"]])
    }

    // ---- my profile ----

    /// My tags and place (kind 30078, d = belfry:profile, on the community relay).
    static func saveExtras(tags: [String], share: Share, place: Place?, current: String? = nil) -> Draft {
        Draft(.main, kind: 30078, content: People.extrasContent(tags: tags, share: share, place: place, current: current), tags: [["d", Derive.profileD]])
    }

    /// Name and about in my kind 0, the rest of it (CURRENT) kept.
    static func saveProfile(current: [String: Any], name: String, about: String, nip05: String? = nil, picture: String? = nil) -> Draft {
        var o = current
        let n = name.jsTrim().sliceUnits(100)
        o["name"] = n
        o["display_name"] = n
        o["about"] = about.jsTrim().sliceUnits(2000)
        if let nip05, !nip05.isEmpty { o["nip05"] = nip05 }
        if let picture, !picture.isEmpty { o["picture"] = picture }
        return Draft(.main, kind: 0, content: JSON.encode(o), tags: [])
    }

    // ---- older events (ws- chats) ----

    /// [eventPending]: the event itself is still in my outbox (no `e` tag then).
    static func rsvpLegacy(_ e: CalEvent, _ status: Rsvp, me: String, eventPending: Bool = false) -> Draft {
        EventActions.rsvp(e, status, me: me, eventPending: eventPending)
    }

    static func deleteEvent(_ e: CalEvent) -> Draft { Draft(.main, kind: 5, tags: [["a", e.coord], ["e", e.ev.id]]) }

    static func meetingLabel(_ url: String) -> String {
        let h = URL(string: url.jsTrim())?.host ?? ""
        if h.hasSuffix("meet.google.com") { return "Google Meet" }
        if h == "zoom.us" || h.hasSuffix(".zoom.us") { return "Zoom" }
        if h.hasSuffix("jit.si") || h.contains("jitsi") { return "Jitsi" }
        if h.hasSuffix("teams.microsoft.com") || h.hasSuffix("teams.live.com") { return "Teams" }
        return h.isEmpty ? "Online" : h
    }

    /// A video call link anyone can open straight away: Jitsi Meet.
    static func jitsiLink(_ title: String, random: (Int) -> String = { Crypto.random($0).hex }) -> String {
        let s = slug(title, random: { random(3) })
        return "https://meet.jit.si/" + (s.hasPrefix("channel-") ? "meeting" : s) + "-" + random(5)
    }
}

/// Saving a form over an event that exists (the lead, 2026-12-24: an editor that wrote only the tags
/// it knew cut two events off the one they are part of, and off its discount codes). The form writes
/// what it shows; every other tag goes back exactly as it was, in its order.
enum KeptTags {
    /// About ONE save, never carried to the next version: `notify` (mail the people going) and
    /// `changed` (what is new) would mail them again at every later edit (the lead, 2026-12-24);
    /// `client` is written by the outbox.
    static let thisSave: Set<String> = ["client", "notify", "changed"]
    /// An existing event's tags for a new version of it. Every path that copies them starts here.
    static func carried(_ was: [Tag]) -> [Tag] { was.filter { !thisSave.contains($0.first ?? "") } }

    /// The tags of WAS the form does not write. MINE: one more it does write (by its value).
    static func rest(_ was: [Tag], owned: Set<String>, mine: (Tag) -> Bool = { _ in false }) -> [Tag] {
        var firsts = Set<String>()
        return carried(was).filter { t in
            guard let name = t.first else { return false }
            if mine(t) { return false }
            guard owned.contains(name) else { return true }
            // a second place or picture: the form shows the first one only
            if ["location", "image"].contains(name) { return !firsts.insert(name).inserted }
            return false
        }
    }
    /// NEW with KEPT after it, none twice. A tag whose value did not change is the old one, with the
    /// parts after its value.
    static func merge(_ new: [Tag], was: [Tag], kept: [Tag]) -> [Tag] {
        var out = new.map { t in
            was.first { $0.count > t.count && Array($0.prefix(t.count)) == t } ?? t
        }
        for t in kept where !out.contains(t) { out.append(t) }
        return out
    }
}

/// Belfry events (SPEC 19.18).
public enum EventActions {
    static func versionTags(_ d: String, _ n: EventForm, groupsRelay: String, extra: [Tag] = []) -> (Int, [Tag]) {
        var tags: [Tag] = [["d", d], ["title", n.title.jsTrim()], ["h", "ev-" + d, groupsRelay], ["visibility", n.visibility.rawValue]]
        if n.allDay {
            tags.append(["start", String(n.startDate.prefix(10))])
            if let e = n.endDate, !e.isEmpty { tags.append(["end", String(e.prefix(10))]) }
        } else {
            tags.append(["start", String(n.start)]); tags.append(["start_tzid", n.tz])
            if let e = n.end { tags.append(["end", String(e)]); tags.append(["end_tzid", n.tz]) }
        }
        let place = n.location.jsTrim()
        if !place.isEmpty { tags.append(["location", place]) }
        let online = n.online.jsTrim()
        if online.hasPrefix("https://") { tags.append(["r", online]) }
        let site = n.website.jsTrim()
        if site.hasPrefix("https://") { tags.append(["website", site]) }
        if let c = n.cover, !c.isEmpty { tags.append(["image", c]) }
        if !n.slug.isEmpty { tags.append(["slug", n.slug]) }
        return (n.allDay ? 31922 : 31923, tags + extra)
    }

    static func about(_ description: String) -> String {
        let a = (description.components(separatedBy: "\n").first ?? "").sliceUnits(200)
        return a.isEmpty ? "The event’s chat" : a
    }

    /// A new event: its group (ev-<d>, me as creator), then the NIP-52 event; with an application
    /// question, one ticket that takes applications (and the group closed). No post in any channel.
    public static func create(_ n: EventForm, d: String, me: String, groupsRelay: String, mainRelay: String, ticketId: String = Crypto.random(3).hex) -> [Draft] {
        let group = "ev-" + d
        let closed = n.applicationPrompt != nil
        var out = [Draft(kind: 9007, tags: [["h", group]])]
        out.append(Draft(kind: 9002, tags: [["h", group], ["name", n.title.jsTrim()], ["about", about(n.description)]] +
                         ((n.cover ?? "").isEmpty ? [] : [["picture", n.cover!]]) + [[closed ? "closed" : "open"]]))
        let (kind, tags) = versionTags(d, n, groupsRelay: groupsRelay)
        out.append(Draft(.main, kind: kind, content: n.description, tags: tags))
        if closed {
            var t = TicketForm(id: ticketId, title: "Application")
            t.closed = true
            t.prompt = n.applicationPrompt ?? ""
            t.position = 1
            out.append(ticketDraft(d, coord: "\(kind):\(me):\(d)", group: group, t, mainRelay: mainRelay))
        }
        return out
    }

    /// A host's new version (rule B), and the group's name / picture when they changed. It changes
    /// what the form shows and NOTHING else (`KeptTags`): the event it is part of (`a`), more links,
    /// a meeting's own tags, whatever another client or a later version wrote.
    public static func edit(_ e: CalEvent, _ n: EventForm, group g: Group?, groupsRelay: String, more: [Tag] = []) -> [Draft] {
        let was = e.ev.tags
        var form = n
        // the event stays in its own time zone: the form's is only the phone's (a host abroad)
        if let tz = e.tz, !tz.isEmpty { form.tz = tz }
        let (kind, written) = versionTags(e.d, form, groupsRelay: groupsRelay)
        var tags = written
        if let t = was.first(where: { $0.first == "end_tzid" }), let i = tags.firstIndex(where: { $0.first == "end_tzid" }) { tags[i] = t }
        if e.status == .cancelled { tags.append(["status", "cancelled"]) }
        var owned: Set<String> = ["d", "title", "h", "visibility", "start", "end", "D"]
        if !n.allDay { owned.formUnion(["start_tzid", "end_tzid"]) }
        // a value the form could not read (it showed an empty field) is not one the host removed
        if e.location != nil || !n.location.jsTrim().isEmpty { owned.insert("location") }
        if e.website != nil || !n.website.jsTrim().isEmpty { owned.insert("website") }
        if e.cover != nil || !(n.cover ?? "").isEmpty { owned.insert("image") }
        if e.slug != nil || !n.slug.isEmpty { owned.insert("slug") }
        if n.visibility == e.visibility, let t = was.first(where: { $0.first == "visibility" }), let i = tags.firstIndex(where: { $0.first == "visibility" }) { tags[i] = t }
        // the form shows one online link, the first: the others stay
        let online = e.links.first
        var linkSeen = false
        let kept = KeptTags.rest(was, owned: owned) { t in
            if t.first == "status" { return e.status == .cancelled || (t.count > 1 && t[1] == "cancelled") }
            if t.first == "r", let online, t.count > 1, t[1] == online, !linkSeen { linkSeen = true; return true }
            return false
        }
        // NIP-52's day tags follow the times, when the event had them
        if !n.allDay, was.contains(where: { $0.first == "D" }) {
            let first = n.start / 86400, last = max(first, (n.end ?? n.start) / 86400)
            tags += (first...min(last, first + 60)).map { ["D", String($0)] }
        }
        tags = KeptTags.merge(tags, was: was, kept: kept + more)
        var out = [Draft(.main, kind: kind, content: n.description, tags: tags)]
        if let g, g.fullName != n.title.jsTrim() || (!(n.cover ?? "").isEmpty && g.picture != n.cover) {
            out.append(Draft(kind: 9002, tags: [["h", e.groupId], ["name", n.title.jsTrim()], ["about", g.about]] + ((n.cover ?? "").isEmpty ? [] : [["picture", n.cover!]])))
        }
        return out
    }

    /// Cancel (with a line to the guests) or reopen: a label in the group and a new version.
    public static func setStatus(_ e: CalEvent, _ status: EventStatus, reason: String = "") -> [Draft] {
        let tags = KeptTags.carried(e.ev.tags).filter { $0.first != "status" }
        return [Draft(kind: 1985, content: reason.sliceUnits(500), tags: [["h", e.groupId], ["L", EventLinks.statusNS], ["l", status.rawValue, EventLinks.statusNS], ["a", e.coord]]),
                Draft(.main, kind: e.ev.kind, content: e.ev.content, tags: status == .cancelled ? tags + [["status", "cancelled"]] : tags)]
    }

    static func ticketDraft(_ d: String, coord: String, group: String, _ t: TicketForm, mainRelay: String) -> Draft {
        let id = t.id ?? Crypto.random(3).hex
        let title = t.title.jsTrim()
        var tags: [Tag] = [["d", "\(d):\(id)"], ["a", coord, mainRelay], ["h", group], ["title", title.isEmpty ? "Ticket" : title], ["t", "ticket"], ["position", String(t.position)]]
        let summary = t.summary.jsTrim()
        if !summary.isEmpty { tags.append(["summary", summary]) }
        let q = t.quantity.jsTrim()
        if !q.isEmpty, q.allSatisfy(\.isASCII), q.allSatisfy(\.isNumber) { tags.append(["quantity", q]) }
        if t.closed {
            let p = t.prompt.jsTrim()
            tags.append(["closed"]); tags.append(["prompt", p.isEmpty ? "Why would you like to come?" : p])
        }
        if t.members { tags.append(["members"]) }
        if case .priced(let amount, let cur) = t.priceCheck {
            tags.append(["price", amount, cur])
            let v = t.vat.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: ",", with: ".")
            if !v.isEmpty, TicketPrice.vatRx.test(v), cur.count == 3, cur.allSatisfy(\.isUppercase) {
                tags.append(t.vatIncluded ? ["vat", v, "included"] : ["vat", v])
            }
        }
        guard !t.source.isEmpty else { return Draft(.main, kind: 30402, content: summary, tags: tags) }
        // an existing ticket: what the form does not show stays as it was (`requires`, `price_at`,
        // anything newer), and so does a value it could not read
        let was = t.source
        func old(_ name: String) -> Tag? { was.first { $0.first == name } }
        let before = TicketForm(source: was)
        var owned: Set<String> = ["d", "h", "title", "position", "summary", "members", "closed"]
        if t.closed || old("closed") != nil { owned.insert("prompt") }
        if !q.isEmpty || Int(old("quantity")?.dropFirst().first ?? "").map({ $0 >= 0 }) == true { owned.insert("quantity") }
        // the same price and VAT: the tags themselves, with any part this app does not know
        if t.price == before.price, t.currency == before.currency, t.vat == before.vat, t.vatIncluded == before.vatIncluded {
            tags.removeAll { $0.first == "price" || $0.first == "vat" }
        } else {
            owned.formUnion(["price", "vat"])
        }
        var eventSeen = false
        let kept = KeptTags.rest(was, owned: owned) { x in
            if x.first == "t" { return x.count > 1 && x[1] == "ticket" }
            if x.first == "a", !eventSeen { eventSeen = true; return true } // its event, written above
            return false
        }
        let same = summary == (old("summary")?.dropFirst().first ?? "").jsTrim()
        return Draft(.main, kind: 30402, content: same ? t.sourceContent ?? summary : summary, tags: KeptTags.merge(tags, was: was, kept: kept))
    }

    /// Save a ticket type; a ticket that takes applications closes the event's group.
    public static func saveTicket(_ e: CalEvent, _ t: TicketForm, existing: [Ticket], group g: Group?, mainRelay: String, newId: String = Crypto.random(3).hex) -> [Draft] {
        var form = t
        if form.id == nil { form.id = newId }
        var out = [ticketDraft(e.d, coord: e.coord, group: e.groupId, form, mainRelay: mainRelay)]
        let closing = form.closed || existing.contains { $0.closed && !$0.implicit && $0.id != form.id }
        if let g, g.closed != closing {
            out.append(Draft(kind: 9002, tags: [["h", e.groupId]] + (g.name.isEmpty ? [] : [["name", g.fullName]]) + [["about", g.about], [closing ? "closed" : "open"]]))
        }
        return out
    }

    public static func deleteTicket(_ t: Ticket) -> Draft? {
        guard let x = t.ev else { return nil }
        return Draft(.main, kind: 5, tags: [["a", "30402:\(x.pubkey):\(t.d)"], ["e", x.id]])
    }

    /// RSVP. A member's goes on the community relay; a guest's (or one for an event read from the
    /// API) on the groups relay in the event's group (ONGROUPS).
    public static func rsvp(_ e: CalEvent, _ status: Rsvp, me: String, ticketD: String? = nil, onGroups: Bool = false, eventPending: Bool = false) -> Draft {
        let parts = e.coord.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        let author = parts.count > 1 ? parts[1] : ""
        let d = parts.count > 2 ? parts[2...].joined(separator: ":") : ""
        var tags: [Tag] = [["d", String(Crypto.sha256("\(me):\(author):\(d)").hex.prefix(30))], ["a", e.coord]]
        if !eventPending && !e.remote { tags.append(["e", e.ev.id]) }
        tags.append(["status", status.rawValue]); tags.append(["p", author])
        if let t = ticketD { tags.append(["ticket", t]) }
        if onGroups { tags.append(["h", e.groupId]) }
        return Draft(onGroups ? .groups : .main, kind: 31925, tags: tags)
    }

    /// An application (or a place on the waitlist): kind 9021 in the event's group.
    public static func apply(_ e: CalEvent, _ t: Ticket, answer: String, waitlist: Bool) -> Draft {
        Draft(kind: 9021, content: answer.sliceUnits(2000), tags: [["h", e.groupId], ["ticket", t.d]] + (waitlist ? [["waitlist"]] : []))
    }

    public static func withdraw(_ e: CalEvent) -> Draft { Draft(kind: 9022, tags: [["h", e.groupId]]) }

    /// A host approves (a 9000 with `ticket`) or declines (9001).
    public static func decide(_ e: CalEvent, pubkey: String, approve: Bool, ticketD: String? = nil, application: NostrEvent? = nil) -> Draft {
        if !approve { return Draft(kind: 9001, tags: [["h", e.groupId], ["p", pubkey]]) }
        return Draft(kind: 9000, tags: [["h", e.groupId], ["p", pubkey, "member"], ["ticket", ticketD ?? e.d + ":free"], ["paid", "free"], ["a", e.coord]] +
                     (application.map { [["e", $0.id]] } ?? []))
    }

    /// Make someone a co-host: an admin of the event's group.
    public static func addCoHost(_ e: CalEvent, pubkey: String) -> Draft { Draft(kind: 9000, tags: [["h", e.groupId], ["p", pubkey, "admin"]]) }
}

/// EV-93: a meeting's or an event's video link is any https address (the belfry's Jitsi link is
/// only the proposal); stored where it always was.
public enum VideoLink {
    public static let refusal = "The video link must start with https://"
    public static func ok(_ s: String) -> Bool {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.count <= 2000, !t.contains(where: { $0.isWhitespace }), let u = URL(string: t),
              u.scheme?.lowercased() == "https", let h = u.host, h.contains("."), !h.hasPrefix("."), !h.hasSuffix(".") else { return false }
        return true
    }
}
