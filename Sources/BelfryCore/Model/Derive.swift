import Foundation

// Derived views over the event log (SPEC sections 6-13 and 19): pure functions of the events,
// the queued outbox items and who I am, ported from the web chat's src/core/model.ts (and the
// Android app's World.kt, its second reading) and checked against vectors/.
//
// A Derive is an immutable snapshot: build a new one when the log or the outbox changes. Every
// view is computed on first use and cached (not thread-safe: use one from one actor).

public let generalId = "general"
public let activeDays = 30

/// What a Derive needs to know besides the events.
public struct WorldContext: Hashable, Sendable {
    public var me: String
    public var domain: String
    public var communityName: String
    /// belfry.json `admins` ∪ `access.admins` (64-hex only).
    public var communityAdmins: Set<String>
    /// `_groups@domain`: posts e-mail cards, answers sent as a channel, guest joins.
    public var groupsKey: String?
    /// `_smtp@domain`: the mail bridge.
    public var bridgeKey: String?
    /// The groups relay's address: the relay hint in a channel reference.
    public var groupsRelay: String
    /// belfry.json `agents`: a member's own agent → that member.
    public var agents: [String: String]
    /// What the register says each key is (`POST /whois`): "member", "agent" or "guest".
    public var kinds: [String: String]
    /// Ids of events still in my outbox (queued or failed).
    public var pending: Set<String>
    /// Groups the groups relay said it does not have (SPEC 19.30): id → the newest metadata
    /// (9007 / 9002 / 39000) this device held for it when the relay answered (0: none).
    public var groupsAbsent: [String: Int]
    /// For day separators and all-day calendar events.
    public var timeZone: TimeZone
    /// The on-brand name of the town's default place (SPEC 19.31): general reads "Townsquare"
    /// while the group's own name is still its default. Display only; ids never change. Off in
    /// the shared vectors (vectors/placenames.json tests it on its own).
    public var placeNames: Bool = false
    /// CH-96: an e-mail thread whose sender could not be checked is not in the channel (its feed,
    /// its counts): only in the channel's "Unverified senders" (true in the app).
    public var hideUnverifiedMail: Bool = false
    /// belfry.json `nostr.pubkey`: with the groups key, the handler of `belfry:` buttons.
    public var belfryKey: String?
    /// EV-94: what this device knows of the application threads and hosts' groups (id → record).
    public var appGroups: [String: AppGroup] = [:]

    public init(me: String, domain: String = "", communityName: String = "", communityAdmins: Set<String> = [],
                groupsKey: String? = nil, bridgeKey: String? = nil, groupsRelay: String = "",
                agents: [String: String] = [:], kinds: [String: String] = [:], pending: Set<String> = [],
                groupsAbsent: [String: Int] = [:], timeZone: TimeZone = .current) {
        self.me = me
        self.domain = domain
        self.communityName = communityName
        self.communityAdmins = communityAdmins
        self.groupsKey = groupsKey
        self.bridgeKey = bridgeKey
        self.groupsRelay = groupsRelay
        self.agents = agents
        self.kinds = kinds
        self.pending = pending
        self.groupsAbsent = groupsAbsent
        self.timeZone = timeZone
    }
}

public struct Profile: Hashable, Sendable {
    public var name: String?
    public var picture: String?
    public var nip05: String?
    public var about: String = ""
    public var at: Int = 0
    /// An agent's model ("Claude Opus 5.5", "GPT-5"…), from its profile's `model` (the add-an-agent
    /// instructions ask it to say; Xavier, 29 Nov: to tell agents apart)
    public var model: String?
    /// The profile says it is a bot (an agent's kind 0 `bot: true`, ONB-75).
    public var bot = false
    public init(name: String? = nil, picture: String? = nil, nip05: String? = nil, about: String = "", at: Int = 0) {
        self.name = name
        self.picture = picture
        self.nip05 = nip05
        self.about = about
        self.at = at
    }
}

public enum ChannelType: String, Sendable { case channel, event, pod, proposal }

public struct Application: Hashable, Sendable {
    public let pubkey: String
    public let answer: String
    public let at: Int
    public var id: String = ""
}

public struct Group: Identifiable, Hashable, Sendable {
    public let id: String
    public var name: String
    public var about: String
    public var picture: String?
    public var createdAt: Int
    public var lastActivity: Int
    public var members: Set<String> = []
    /// Guest mode (SPEC 19.26): keys that opened a guest link and have not joined. Left out of
    /// `members` (except me), member lists, counts, "active" and mention pickers.
    public var reading: Set<String> = []
    public var admins: Set<String> = []
    /// Admins the relay itself lets moderate and edit the group: its latest 39001 and the creator
    /// (an admin by role is not one: the belfry acts for them, SPEC 19.29).
    public var relayAdmins: Set<String> = []
    /// Its own stewards (MOD-9…11, Xavier 2026-12-09): the creator (the 9007's author, or its `by`
    /// key when the groups key signed it) and admins by role (latest 9000 / 9001). Never the
    /// relay's 39001, which on a real belfry lists every belfry admin.
    public var ownStewards: Set<String> = []
    /// Who made it (its 9007's author, or the `by` key when the groups key signed).
    public var creator: String?
    public var closed = false
    /// Private (one-shape.md, 2026-11-22): `closed` + `private` on its metadata. Only invited
    /// people: nobody asks to join, and someone who is not in it sees no card and no list entry.
    public var isPrivate = false
    public var prompt: String?
    public var parent: String?
    public var applications: [Application] = []
    public var pending = false
    /// How many members vouching admits an applicant (the `vouches` tag on the 9002, 1–5; 0: its
    /// admins accept). Belfry's vouches.py does the admitting (docs/membership.md).
    public var vouches = 0
    /// Archived (SPEC 19.30): the latest 9002 that says so has `["archived", "1"]`. In no list;
    /// readable from its card, a link, search; nobody writes in it.
    public var archived = false
    /// Tags of the relay's latest copy of the metadata (39000) this app doesn't model; every
    /// 9002 keeps them (zooid replaces the whole metadata with each 9002; web actions.metaTags).
    public var metaExtra: [Tag] = []
    /// `parent` is only where the group is listed (nothing said where it belongs): never shown.
    public var parentAssumed = false
    /// The parent people are told about (EV-97): nil when it is not known.
    public var knownParent: String? { parentAssumed ? nil : parent }
    /// CH-124: the channels (or groups) where a card of this group was posted: where it was
    /// created (the first) and where it was shared.
    public var sharedIn: Set<String> = []
    /// The group's hashtags (CH-123): the `t` tags of its current metadata, cleaned.
    public var tags: [String] { GroupTags.clean(metaExtra.filter { $0.count >= 2 && $0[0] == "t" }.map { $0[1] }) }
    /// The name its metadata gives, before the on-brand names (SPEC 19.31); empty if none.
    public var rawName = ""
    /// The name as it was given when `name` hides a key in it (UI-120).
    var wholeName: String?
    /// For editing and for what is written; `name` is what is drawn.
    public var fullName: String { wholeName ?? name }

    /// Whether its name has arrived (SPEC 19.42, Xavier 2026-11-18): until then `name` is "" and
    /// nothing shows the id, not even part of it. Lists and headers draw a placeholder; sentences say
    /// "this channel" (`Group.neutral`).
    public var named: Bool { !name.isEmpty }

    /// The kind's word: "channel", "group", "event", "proposal".
    public static func kindWord(_ id: String) -> String {
        switch typeOf(id) {
        case .channel: return "channel"
        case .pod: return "group"
        case .event: return "event"
        case .proposal: return "proposal"
        }
    }
    /// In a sentence, for a group whose name has not arrived: "this channel" ("This channel" at the start).
    public static func neutral(_ id: String, capital: Bool = false) -> String {
        (capital ? "This " : "this ") + kindWord(id)
    }
    /// Where a list row or header gave up waiting for the name (~5 s online): "Channel", "Group"…
    public static func kindTitle(_ id: String) -> String { cap(kindWord(id)) }

    /// How a sentence names it: "#Garden" (a channel), "Tools" (a group, an event, a proposal, or
    /// a place with its default name such as Townsquare), "this channel" while the name is unknown.
    public var label: String {
        guard named else { return Group.neutral(id) }
        if type != .channel || PlaceNames.defaults[id] == name { return name }
        return "#" + name
    }

    public static func typeOf(_ id: String) -> ChannelType {
        if id.hasPrefix("ws-") || id.hasPrefix("ev-") { return .event }
        if id.hasPrefix("pod-") { return .pod }
        if id.hasPrefix("prop-") { return .proposal }
        return .channel
    }

    public var type: ChannelType { Group.typeOf(id) }
    public var isPod: Bool { type == .pod }
    public var isEvent: Bool { type == .event }
    public var isProposal: Bool { type == .proposal }
    /// A channel (a topic) has followers; groups, events and proposals keep members (Xavier,
    /// 2026-11-23; web model.ts followsIt). The belfry's own members stay members everywhere.
    public var followsIt: Bool { type == .channel }
    /// "Followers" / "Members": the title of its people.
    public var peopleTitle: String { followsIt ? "Followers" : "Members" }
    /// "12 followers" in a channel, "8 members" elsewhere.
    public func peopleCount(_ n: Int) -> String {
        followsIt ? "\(n) \(n == 1 ? "follower" : "followers")" : "\(n) \(n == 1 ? "member" : "members")"
    }

    public var icon: String {
        switch type {
        case .event: return "📅"
        case .pod: return "⬡"
        case .proposal: return "📝"
        case .channel: return "#"
        }
    }
}

public struct Media: Hashable, Sendable, Codable {
    public let url: String
    public let mime: String
    public let name: String?
    public let w: Int?
    public let h: Int?
    public init(url: String, mime: String, name: String? = nil, w: Int? = nil, h: Int? = nil) {
        self.url = url; self.mime = mime; self.name = name; self.w = w; self.h = h
    }
    /// A picture: by its type, or (no type, or a generic one) by the extension of its name or URL.
    public var isImage: Bool {
        mime.hasPrefix("image/") || MailPictures.isPicture(type: mime, name: name) || MailPictures.isPicture(type: mime, name: URL(string: url)?.path)
    }
}

/// A member's e-mail kept whole on the file server (AES-256-GCM; key and nonce base64).
public struct MailOriginal: Hashable, Sendable { public let url: String; public let key: String; public let nonce: String }

/// What kind of post a message is, beyond plain text (SPEC 19.6).
public enum Special: Hashable, Sendable {
    case none
    /// Links a calendar event (`a` tag 31922/31923, the older 📅 post): shown as the event's card.
    case eventCard(coord: String)
    case podCard(podId: String)
    case proposalCard(groupId: String)
    /// A topic started from a printed card, announced in the Townsquare (`["t","new-topic"]`,
    /// `["channel", <hashtag>]`): the topic's card.
    case topicCard(channel: String)
    /// The first line of a group or topic started from a printed card (the groups key's kind 9
    /// with ["card","1"], Belfry 9b4482b): drawn as a line, "You created the group from card ‹ID›".
    case cardLine(cardId: String?)
    /// A member's e-mail to `<channel>@domain`, posted as their message: "via e-mail".
    case memberMail(subject: String, original: MailOriginal?)
    /// Shared inbox: an e-mail from anyone, posted by the groups key as a card.
    case inboxCard(from: String, name: String, subject: String, messageId: String?, verified: Bool, original: MailOriginal?)
    /// An answer that went out by e-mail as the channel (posted by the groups key).
    case sentAsChannel(to: String, subject: String, by: String)
}

/// An event a message shows as a card under its text: a known coordinate, or a link (d or slug).
public struct EventRef: Hashable, Sendable {
    public var coord: String?
    public var link: String?
    public init(coord: String? = nil, link: String? = nil) { self.coord = coord; self.link = link }
}

public struct Message: Identifiable, Hashable, Sendable {
    /// The original event (its id is what reactions, threads and links hang off).
    public let ev: NostrEvent
    /// The text as it reads now (after the author's latest edit), media URLs cut out.
    public let text: String
    public let media: [Media]
    public let topics: [String]
    /// When its author last edited it (kind 1010), else nil.
    public var edited: Int?
    public var special: Special = .none
    /// Uploaded through a drop box link: named "Drop box" when the key has no profile.
    public var viaDropBox = false
    /// The events it shows as cards under its text (at most three).
    public var eventRefs: [EventRef] = []
    /// The person the groups key signed this for (a printed card's group, docs/cards.md): `by`.
    public var by: String?
    /// Its link preview's tags, of its latest version (SPEC 19.69): `preview` and the preview's `imeta`.
    public var previewTags: [Tag] = []

    public init(ev: NostrEvent, text: String, media: [Media], topics: [String], edited: Int? = nil, special: Special = .none,
                viaDropBox: Bool = false, eventRefs: [EventRef] = [], by: String? = nil, previewTags: [Tag] = []) {
        self.by = by
        self.previewTags = previewTags
        self.ev = ev
        self.text = text
        self.media = media
        self.topics = topics
        self.edited = edited
        self.special = special
        self.viaDropBox = viaDropBox
        self.eventRefs = eventRefs
    }

    public var id: String { ev.id }
    /// Its author: the person behind it when the groups key signed for them.
    public var pubkey: String { by ?? ev.pubkey }
    public var at: Int { ev.createdAt }

    /// Text to show: for e-mails, without the leading `**<subject>**` line the bridge adds.
    public var body: String {
        var subject = ""
        switch special {
        case .memberMail(let s, _): subject = s
        case .inboxCard(_, _, let s, _, _, _): subject = s
        default: break
        }
        let head = "**\(subject)**"
        if !subject.isEmpty, text.hasPrefix(head) { return String(text.dropFirst(head.count)).jsTrimStart() }
        return text
    }

    /// "an event" / "a group" / "a proposal" for the line "Created …" above a card; nil otherwise.
    public var created: String? {
        switch special {
        case .eventCard: return "an event"
        case .podCard: return "a group"
        case .topicCard: return "a topic"
        case .proposalCard: return "a proposal"
        default: return nil
        }
    }

    public var isMail: Bool {
        switch special {
        case .memberMail, .inboxCard, .sentAsChannel: return true
        default: return false
        }
    }
}

public struct Reaction: Hashable, Sendable {
    public let emoji: String
    public var who: [String] // in first-seen order
    public var mine: String? // my reaction event id
    /// When each person reacted with it (their kind 7's created_at; MSG-23: who reacted, and when)
    public var at: [String: Int] = [:]
    public init(emoji: String, who: [String], mine: String? = nil, at: [String: Int] = [:]) { self.emoji = emoji; self.who = who; self.mine = mine; self.at = at }
    /// The people who reacted with it, newest first.
    public var newestFirst: [(pubkey: String, at: Int?)] {
        who.enumerated().sorted { a, b in
            let x = at[a.element] ?? 0, y = at[b.element] ?? 0
            return x != y ? x > y : a.offset > b.offset
        }.map { ($0.element, at[$0.element]) }
    }
}

public struct ThreadInfo: Hashable, Sendable {
    public var count: Int
    public var last: Int
    public var who: [String]
}

/// Who joined a channel as its guest (kind 9000 from the belfry with `invited-by`).
public struct GuestJoin: Hashable, Sendable, Identifiable {
    public let id: String
    public let pubkey: String
    public let by: String?
    public let at: Int
    public var agent = false
    /// No e-mail on the account yet ("guest · not saved").
    public var unsaved = false
    /// A member since (an admin made them one): no longer called a guest.
    public var member = false
    /// Not a guest's line: someone joined the belfry (the belfry's own 9000 in the main channel
    /// with ["joined", "belfry"], one-shape.md). Only in the feed, never among the guests.
    public var belfry = false

    /// The chip next to their name: "agent", "guest · not saved", "guest"; nil once a member.
    public var chip: String? { member ? nil : agent ? "agent" : unsaved ? "guest · not saved" : "guest" }
}

public enum FeedItem: Hashable, Sendable, Identifiable {
    case message(Message)
    case join(GuestJoin)
    /// An older thread back in the feed at its latest reply.
    case activity(root: Message, last: Message)
    /// An e-mail thread of a shared inbox, where its latest activity is (SPEC 19.33).
    case mailThread(InboxThread)
    /// An action about an item (one shape: a to-do made or done, an answer to an event, a vote).
    case action(Activity)

    public var at: Int {
        switch self {
        case .action(let a): return a.at
        case .message(let m): return m.ev.createdAt
        case .join(let j): return j.at
        case .activity(_, let last): return last.ev.createdAt
        case .mailThread(let t): return t.last
        }
    }

    public var id: String {
        switch self {
        case .message(let m): return m.id
        case .join(let j): return "join:" + j.id
        case .activity(let root, _): return "act:" + root.id
        case .mailThread(let t): return "mail:" + t.id
        case .action(let a): return "do:" + a.id
        }
    }

    public var isMessage: Bool { if case .message = self { return true } else { return false } }
}

/// A feed item with what the list needs to lay it out (SPEC 19.7).
public struct FeedRow: Hashable, Sendable, Identifiable {
    public let item: FeedItem
    /// A day separator goes before it.
    public let newDay: Bool
    /// For a message: starts a block (avatar + name + time).
    public let first: Bool
    public var announcement = false
    public var id: String { item.id }
}

public struct ActiveMember: Hashable, Sendable { public let pubkey: String; public let at: Int }

public struct DropLink: Hashable, Sendable, Identifiable {
    public let token: String
    public let groupId: String
    public let expires: Int
    public let login: Bool
    public let author: String
    public let ev: NostrEvent
    public var id: String { token }
}

public enum CardStatus: String, Sendable {
    case open, waiting, closed
    public var label: String { self == .open ? "Open" : self == .waiting ? "Answered" : "Closed" }
}

public struct CardState: Hashable, Sendable {
    public var status: CardStatus = .open
    public var assignee: String?
    public var answered = 0
    public init(status: CardStatus = .open, assignee: String? = nil, answered: Int = 0) {
        self.status = status
        self.assignee = assignee
        self.answered = answered
    }
}

public struct TaskComment: Hashable, Sendable, Identifiable {
    public let author: String
    public let text: String
    public let at: Int
    /// Its pictures and files (imeta).
    public var media: [Media] = []
    /// A conversation's comment: its encrypted files (CH-111), opened as that conversation's message files.
    public var files: [DmFile] = []
    /// Its 2103's id (a private one: the rumor's).
    public var id = ""
}

public struct TodoTask: Hashable, Sendable, Identifiable {
    public let id: String
    /// The title as it stands: the 2100's, or the newest edit's (CH-106: by anyone who may do it).
    public var title: String
    public let author: String
    public var assignee: String?
    /// Who put it on the assignee, when it was someone else (a 2101 `assign`, SPEC 19.41).
    public var assignedBy: String?
    public var done = false
    /// When it was last marked done (the `done` 2101's time); nil while open.
    public var doneAt: Int?
    /// The assignee took it themselves (`claim`), as opposed to being given it (`assign`).
    public var claimed = false
    /// When it came to its assignee (their `claim`, or the `assign`).
    public var takenAt = 0
    /// The assignee put it down (`idle`) since they last claimed or worked on it.
    public var idle = false
    public let pending: Bool
    public var comments: [TaskComment] = []
    /// The message it was made from ("Turn into a to-do"): its `q` tag.
    public let source: String?
    /// The assignee's latest `working` heartbeat (2101 action working), while it is theirs.
    public var beat: Int?
    /// When the current working stretch began (the ring fills with its minutes).
    public var workingSince: Int?
    /// When it is due (one shape: ["due", unix seconds] on the 2100 or the newest 1010, CH-106).
    public var due: Int?
    /// Its description (Markdown, ≤ 2000): ["description", …] on the 2100 or the newest 1010 (CH-106).
    public var about: String?
    /// The time it was made (its 2100).
    public var madeAt = 0
    /// CH-109: moved away from here (read-only from then on).
    public var moved: TodoMoved?
    /// CH-109: it came from another place.
    public var movedFrom: TodoMovedFrom?
    /// Its pictures and files (CH-111): the 2100's `imeta` tags, as on a kind 9.
    public var media: [Media] = []
    /// A conversation's to-do: its encrypted files (key and nonce in the sealed rumor's imeta).
    public var files: [DmFile] = []
    /// Given to everybody of the place (CH-118, SPEC 19.84): a 2101 `assign` with `["each","1"]`
    /// and no `p`. Nobody is its assignee; each person marks it done for themselves.
    public var everybody = false
    /// While it is everybody's: who marked it done for themselves, and when. `done` / `doneAt`
    /// are then the READER's own (the snapshot's `me`).
    public var doneBy: [String: Int] = [:]
    /// Everyone it was ever on by name (a claim, an assign with a p), in that order, once each: a
    /// column keeps their face when their to-do goes to everybody (CH-126).
    public var hadByName: [String] = []
    /// It is PK's to do: on them, or everybody's.
    public func isOn(_ pk: String) -> Bool { everybody || assignee == pk }
    /// Open in PK's list: theirs and not done (everybody's: not done by them).
    public func openFor(_ pk: String) -> Bool { everybody ? doneBy[pk] == nil : !done && assignee == pk }
    /// Everybody's, and every one of PEOPLE (the place's people) has done it.
    public func doneForPlace(_ people: [String]) -> Bool { everybody && !people.isEmpty && people.allSatisfy { doneBy[$0] != nil } }
    /// CH-115: who it is on was changed HERE and that 2101 has not reached the belfry yet: who it
    /// was on before ("" = nobody, "*" = everybody). nil once it has (the app dims the line until then).
    public var whoPendingFrom: String?
    /// "" for nobody, "*" for everybody, else the assignee: the key of a column's face.
    public var whoKey: String { everybody ? TodoTask.everybodyKey : assignee ?? "" }
    /// Everybody, where a person's key stands (a face's key, the recent choices of a swipe).
    public static let everybodyKey = "*"
    /// As PK reads it: everybody's has PK's own done.
    public func seen(by pk: String) -> TodoTask {
        guard everybody else { return self }
        var t = self
        t.doneAt = doneBy[pk]; t.done = t.doneAt != nil
        return t
    }
    /// It carries a picture or a file.
    public var hasFiles: Bool { !media.isEmpty || !files.isEmpty }

    /// Everybody's no longer (someone took it, it was given to one person, or taken off
    /// everybody): the marks each person made are gone and it is open.
    mutating func endEverybody() { everybody = false; doneBy = [:]; done = false; doneAt = nil }

    public static let beatFresh = 300
    /// The one working on it is an agent: only an agent needs its heartbeat.
    public var beatByAgent = false
    /// Someone is on it now: not done, and they started (a `working`). A person stays on it until
    /// Pause (`idle`), Done or a new assignee; an agent only while its heartbeat is under 5 minutes
    /// old (the lead, 2026-12-23, as on the web: Start came back by itself after 5 minutes).
    public func isWorking(now: Int) -> Bool {
        guard !done, let beat else { return false }
        return !beatByAgent || now - beat < TodoTask.beatFresh
    }
}

public struct MemberRow: Hashable, Sendable, Identifiable {
    public let pubkey: String
    public let name: String
    public let place: Place?
    public let guest: GuestJoin?
    public let labels: [String]
    public let isAdmin: Bool
    public var id: String { pubkey }
}

public struct SearchHit: Hashable, Sendable { public let m: Message; public let groupId: String }

public final class Derive {
    public let events: [NostrEvent]
    public let ctx: WorldContext
    public var me: String { ctx.me }
    public var communityAdmins: Set<String> { ctx.communityAdmins }

    public init(events: [NostrEvent], context: WorldContext) {
        self.events = Derive.current(events)
        self.ctx = context
        if Thread.isMainThread { Derive.builtOnMain += 1 }
    }
    /// How many snapshots the main thread built itself, for the tests: what arrives must not add
    /// to it (`testABurstBuildsNothingOnTheMainThread`). Only the main thread writes it.
    nonisolated(unsafe) public private(set) static var builtOnMain = 0

    /// A copy of D's worked-out views, for the next snapshot being built on another thread
    /// (`carry(from:)`): a snapshot fills its caches while the screens read it, so it is never
    /// shared between threads itself. Cheap: the arrays and dictionaries are copy-on-write.
    public init(frozen d: Derive) {
        events = d.events
        ctx = d.ctx
        idSet = d.idSet
        messagesCache = d.messagesCache; messagesByIdCache = d.messagesByIdCache
        reactionsCache = d.reactionsCache
        repliesCache = d.repliesCache; repliesByRootCache = d.repliesByRootCache; repliesByIdCache = d.repliesByIdCache
        threadsCache = d.threadsCache; joinsCache = d.joinsCache; pinnedCache = d.pinnedCache
        tasksCache = d.tasksCache; activitiesCache = d.activitiesCache; mailThreadsCache = d.mailThreadsCache
        webCache = d.webCache; eventPeopleCache = d.eventPeopleCache; stewardsCache = d.stewardsCache
        sortedByH = d.sortedByH; feedRowsCache = d.feedRowsCache
        charterCache = d.charterCache; belfryJoinsCache = d.belfryJoinsCache
        unreadTimesCache = d.unreadTimesCache
    }

    /// The next snapshot, whole, off the main thread: PREV is a frozen copy (`init(frozen:)`);
    /// what the bar, the menu and the channels on screen (CHANNELS) read is worked out here, so
    /// the main thread only looks it up.
    public static func prepared(events: [NostrEvent], context: WorldContext, after prev: Derive?, channels: [String], pinsMine: [String] = []) -> Derive {
        let d = Derive(events: events, context: context)
        if let prev { d.carryNew(from: prev) }
        _ = d.idSet
        _ = d.profiles()
        _ = d.deleted()
        _ = d.channelSections()
        _ = d.mentionsOfMe()
        _ = d.menuChannels(now: Int.now, pinsMine: pinsMine)
        for g in d.groups() { _ = d.unreadIn(g.id, .empty, now: Int.now) }
        for c in channels { _ = d.feedRows(c, actions: true) }
        return d
    }

    /// `carry` with what is new worked out: nothing is kept when something went away.
    public func carryNew(from prev: Derive) {
        guard events.count >= prev.events.count, events.count - prev.events.count < 500 else { return }
        let known = prev.idSet
        let fresh = events.filter { !known.contains($0.id) }
        if fresh.count == events.count - prev.events.count { carry(from: prev, newEvents: fresh) }
    }

    /// Kinds whose older copies stay readable on purpose: a proposal's versions (its Versions tab)
    /// and calendar events (each host's copy; the reader takes the newest of the hosts' copies).
    static let keepsVersions: Set<Int> = [30023, 31922, 31923]

    /// The log keeps every copy it was given, but a replaceable event (0, 3, 10000–19999) or an
    /// addressable one (30000–39999) is only its newest copy per author + kind (+ d): NIP-01, and
    /// the server's rule. Older copies are dropped before any reader sees them, so a setting
    /// replaced by the same author's next one (another channel's, under an old shared d) can never
    /// count again (OSV's #hello, 2026-11-22). Ties: the lower id wins.
    static func current(_ events: [NostrEvent]) -> [NostrEvent] {
        var newest = [String: NostrEvent]()
        var keys = [String?](repeating: nil, count: events.count)
        var replaced = false
        for (i, e) in events.enumerated() {
            guard let k = replaceKey(e) else { continue }
            keys[i] = k
            if let o = newest[k] {
                replaced = true
                if o.createdAt > e.createdAt || (o.createdAt == e.createdAt && o.id < e.id) { continue }
            }
            newest[k] = e
        }
        guard replaced else { return events }
        var out = [NostrEvent]()
        out.reserveCapacity(events.count)
        for (i, e) in events.enumerated() {
            if let k = keys[i] { if newest[k]?.id == e.id { out.append(e) } } else { out.append(e) }
        }
        return out
    }

    static func replaceKey(_ e: NostrEvent) -> String? {
        let k = e.kind
        if k == 0 || k == 3 || (10000..<20000).contains(k) { return "\(k):\(e.pubkey)" }
        if (30000..<40000).contains(k), k != 30023 && k != 31922 && k != 31923 { return "\(k):\(e.pubkey):\(e.tag("d") ?? "")" }
        return nil
    }

    public convenience init(events: [NostrEvent], me: String, communityAdmins: Set<String> = []) {
        self.init(events: events, context: WorldContext(me: me, communityAdmins: communityAdmins))
    }

    public static let editKind = 1010
    public static let inboxNS = "belfry/inbox"
    public static let proposalNS = "belfry/proposal-status"
    public static let guestNS = "belfry/guest"
    public static let pinNS = "belfry/pin"
    public static let profileD = "belfry:profile"
    /// Member labels keep the web chat's namespace so both clients read each other's.
    public static let labelNS = "osv/member-label"

    public static func byTime(_ a: NostrEvent, _ b: NostrEvent) -> Bool {
        a.createdAt != b.createdAt ? a.createdAt < b.createdAt : a.id < b.id
    }

    public func isPending(_ id: String) -> Bool { ctx.pending.contains(id) }

    /// Every calendar event, by start time (Events.swift).
    public private(set) lazy var calendar: [CalEvent] = computeCalendar()
    lazy var calendarByCoord: [String: CalEvent] = Dictionary(calendar.map { ($0.coord, $0) }, uniquingKeysWith: { a, _ in a })
    lazy var calendarByGroup: [String: CalEvent] = Dictionary(calendar.map { ($0.groupId, $0) }, uniquingKeysWith: { a, _ in a })
    lazy var calendarByLink: [String: CalEvent] = {
        var out = [String: CalEvent]()
        for e in calendar {
            if out[e.d] == nil { out[e.d] = e }
            if let s = e.slug, out[s] == nil { out[s] = e }
        }
        return out
    }()
    /// Every proposal (Proposals.swift).
    public private(set) lazy var proposals: [Proposal] = computeProposals()
    lazy var proposalByGroup: [String: Proposal] = Dictionary(proposals.map { ($0.groupId, $0) }, uniquingKeysWith: { a, _ in a })
    /// Latest channel-order event by a community admin (Channels.swift / Categories.swift / OneShape.swift).
    lazy var latestChannelOrderEvent: NostrEvent? = ofKind(30078)
        .filter { $0.tag("d") == Derive.orderD && communityAdmins.contains($0.pubkey) }
        .max(by: Derive.byTime)
    /// Per-group caches populated by extension files (Events.swift / GroupRoles.swift / Channels.swift).
    var eventPeopleCache = [String: EventPeople]()
    var stewardsCache = [String: Set<String>]()
    /// What the bar, ☰ and the menu read on every redraw, worked out once per snapshot: when each
    /// message that can be unread was sent, by channel (`unreadIn`), the messages that name me,
    /// the channel list, the menu's channels (by my pins and the hour).
    var unreadTimesCache = [String: [Int]]()
    var mentionsCache: [NostrEvent]?
    var sectionsCache: (pub: [Group], members: [Group], nested: [String: [Group]], orphans: [Group])?
    var menuCache = [String: (pinned: [String], recent: [String])]()
    var vouchLabelsCache: [String: [String: (v: String, at: Int)]]?
    var belfryJoinsCache: [GuestJoin]?
    /// Cached DateFormatters for ChannelLine.swift (Derive is single-actor).
    lazy var lineDayFmt: DateFormatter = {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_GB"); f.timeZone = ctx.timeZone; f.dateFormat = "EEE d MMM"; return f
    }()
    lazy var lineTimeFmt: DateFormatter = {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_GB"); f.timeZone = ctx.timeZone; f.dateFormat = "HH:mm"; return f
    }()
    var tzCalendars = [String: Calendar]()

    // ---- indexes -------------------------------------------------------------------------------

    public private(set) lazy var sortedEvents: [NostrEvent] = events.sorted(by: Derive.byTime)
    /// Button presses and answers (kind 1985, L belfry/action and belfry/action-result) by the
    /// message they point at (`e`), SPEC 19.36.
    public private(set) lazy var actionLabels: [String: [NostrEvent]] = {
        var out = [String: [NostrEvent]]()
        for e in ofKind(1985) where Buttons.isPress(e) || Buttons.isAnswer(e) {
            if let m = e.tag("e") { out[m, default: []].append(e) }
        }
        return out
    }()
    /// The ids in this snapshot (to tell what the next one adds).
    public private(set) lazy var idSet: Set<String> = Set(events.map(\.id))

    private lazy var byH: [String: [NostrEvent]] = {
        var out = [String: [NostrEvent]]()
        for e in events { if let h = e.tag("h") { out[h, default: []].append(e) } }
        return out
    }()

    private lazy var byKind: [Int: [NostrEvent]] = Dictionary(grouping: events, by: \.kind)
    private var sortedByH = [String: [NostrEvent]]()
    private lazy var authors: [String: String] = {
        var out = [String: String]()
        for e in events { out[e.id] = e.pubkey }
        return out
    }()

    /// Every event of the log by its id (worked out when the channel's log is opened).
    private(set) lazy var heldById: [String: NostrEvent] = Dictionary(events.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })

    /// Events carrying this `h`, in arrival order.
    func inGroup(_ id: String) -> [NostrEvent] { byH[id] ?? [] }
    func inGroupSorted(_ id: String) -> [NostrEvent] {
        if let s = sortedByH[id] { return s }
        let s = inGroup(id).sorted(by: Derive.byTime)
        sortedByH[id] = s
        return s
    }
    func ofKind(_ k: Int) -> [NostrEvent] { byKind[k] ?? [] }

    // ---- deletion ----------------------------------------------------------------------------

    private lazy var deletedSet: Set<String> = {
        var out = Set<String>()
        for e in ofKind(9005) { for t in e.tags where t.first == "e" && t.count > 1 && !t[1].isEmpty { out.insert(t[1]) } }
        for e in ofKind(5) {
            for t in e.tags where t.count > 1 {
                if t[0] == "e", authors[t[1]] == e.pubkey { out.insert(t[1]) }
                if t[0] == "a" {
                    let parts = t[1].split(separator: ":", omittingEmptySubsequences: false)
                    if parts.count > 1, String(parts[1]) == e.pubkey { out.insert(t[1]) }
                }
            }
        }
        return out
    }()

    /// Deleted event ids and addresses: kind 5 by the same author, kind 9005 by a moderator.
    public func deleted() -> Set<String> { deletedSet }

    /// The same, and the to-dos their author deleted (a 2101 `delete`): what nothing shows any more.
    private(set) lazy var gone: Set<String> = {
        var out = deletedSet
        for e in ofKind(2101) where e.tag("action") == "delete" {
            if let t = e.tag("e"), authors[t] == e.pubkey { out.insert(t) }
        }
        return out
    }()

    // ---- profiles ------------------------------------------------------------------------------

    private lazy var profileMap: [String: Profile] = {
        var out = [String: Profile]()
        var profileIds = [String: String]()
        for e in ofKind(0) {
            // the newest wins; a tie of the same second goes to the lower id, as relays keep it
            if let prev = out[e.pubkey], prev.at > e.createdAt || (prev.at == e.createdAt && (profileIds[e.pubkey] ?? "") <= e.id) { continue }
            guard let obj = JSON.parse(e.content) as? [String: Any] else { continue }
            profileIds[e.pubkey] = e.id
            func str(_ k: String) -> String? { obj[k] as? String }
            let dn = str("display_name").flatMap { $0.isEmpty ? nil : $0 }
            var prof = Profile(name: dn ?? str("name"), picture: str("picture"), nip05: str("nip05"), about: str("about") ?? "", at: e.createdAt)
            prof.model = str("model").map { $0.trimmingCharacters(in: .whitespacesAndNewlines).sliceUnits(40) }.flatMap { $0.isEmpty ? nil : $0 }
            prof.bot = obj["bot"] as? Bool ?? false
            out[e.pubkey] = prof
        }
        for e in ofKind(9000) {
            guard let name = e.tag("name"), !name.isEmpty, let pk = e.tag("p"), !pk.isEmpty, (out[pk]?.name ?? "").isEmpty else { continue }
            var p = out[pk] ?? Profile()
            p.name = name.sliceUnits(100)
            out[pk] = p
        }
        return out
    }()

    public func profiles() -> [String: Profile] { profileMap }

    /// The name others know someone by (never "You").
    public static func realName(_ pubkey: String, _ ps: [String: Profile]) -> String {
        let p = ps[pubkey]
        if let n = p?.name, !n.isEmpty { return n }
        if let n5 = p?.nip05, let local = n5.split(separator: "@", omittingEmptySubsequences: false).first, !local.isEmpty { return String(local) }
        return ""
    }

    public func realName(_ pubkey: String) -> String { Derive.realName(pubkey, profileMap) }

    /// Someone whose name is not known here: "Somebody", an agent "An agent"; never their key or
    /// part of it (Xavier, 2026-11-18), never "Unknown" (the canvas's Main board, 2026-11-19). A
    /// list of names says "and one other" / "and N others" for them (`namesLine`).
    public func nameless(_ pubkey: String) -> String { isAgent(pubkey) ? "An agent" : "Somebody" }

    /// "Ana", "Ana and Ben", "Ana, Ben and Chloé"; people with no name here are counted, never
    /// shown by their key: "Ana and one other", "Ana and 2 others", "one person" / "2 people".
    public func namesLine(_ pubkeys: [String]) -> String {
        let known = pubkeys.filter { $0 == me || !realName($0).isEmpty }.map { displayName($0) }
        let unknown = pubkeys.count - known.count
        var parts = known
        if unknown > 0 {
            let others = unknown == 1 ? "one other" : "\(unknown) others"
            if parts.isEmpty { return unknown == 1 ? "one person" : "\(unknown) people" }
            parts.append(others)
        }
        if parts.count <= 1 { return parts.first ?? "" }
        return parts.dropLast().joined(separator: ", ") + " and " + parts.last!
    }

    public func displayName(_ pubkey: String, _ ps: [String: Profile]) -> String {
        if pubkey == me { return "You" }
        let r = Derive.realName(pubkey, ps)
        return r.isEmpty ? nameless(pubkey) : r
    }

    public func displayName(_ pubkey: String) -> String { displayName(pubkey, profileMap) }

    /// The name over a message: "Drop box" for an upload through a drop link by a key without a profile.
    public func nameOver(_ m: Message) -> String {
        if m.viaDropBox, (profileMap[m.pubkey]?.name ?? "").isEmpty { return "Drop box" }
        return displayName(m.pubkey)
    }

    public func aboutOf(_ pubkey: String) -> String { profileMap[pubkey]?.about ?? "" }

    /// My address here (`<username>@<domain>`), from my profile's nip05.
    public var myAddress: String? {
        guard let n = profileMap[me]?.nip05?.lowercased(), n.contains("@") else { return nil }
        return n
    }

    /// My latest kind 0 content (to keep its other fields when saving), or an empty object.
    public lazy var myProfileJSON: [String: Any] = {
        let mine = ofKind(0).filter { $0.pubkey == me }.max { $0.createdAt != $1.createdAt ? $0.createdAt < $1.createdAt : $0.id > $1.id }
        return mine.flatMap { JSON.parse($0.content) as? [String: Any] } ?? [:]
    }()

    /// People who can be mentioned or messaged: (pubkey, name) of everyone with a name, me left out.
    public lazy var people: [(pubkey: String, name: String)] = profileMap
        .compactMap { k, v -> (pubkey: String, name: String, lower: String)? in
            guard k != me, let name = v.name, !name.isEmpty, !onlyReading.contains(k), !removed.contains(k) else { return nil }
            return (k, name, name.lowercased())
        }
        .sorted { $0.lower != $1.lower ? $0.lower < $1.lower : $0.pubkey < $1.pubkey }
        .map { ($0.pubkey, $0.name) }

    // ---- groups --------------------------------------------------------------------------------

    lazy var groupIndex: GroupIndex = computeGroups()
    private lazy var groupList: [Group] = groupIndex.all.filter { !$0.archived && !hiddenPrivate($0) }

    /// A private group I am not in: in no list, no card, no count (one-shape.md).
    func hiddenPrivate(_ g: Group) -> Bool {
        g.isPod && g.isPrivate && !g.members.contains(me) && !g.admins.contains(me)
    }
    private lazy var groupById: [String: Group] = Dictionary(groupIndex.all.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })

    struct GroupIndex {
        /// Every group that is there, archived ones too; `general` first, then by latest activity.
        var all: [Group]
        var deleted: Set<String>
        /// Per group id: its newest 9007 / 9002 / 39000.
        var newestMeta: [String: Int]
    }

    /// The groups in lists: `general` first, then by latest activity. Not the deleted ones, not
    /// the archived ones (SPEC 19.30).
    public func groups() -> [Group] { groupList }
    /// Any group that is there, archived or not (a card, a link, search).
    public func group(_ id: String) -> Group? { groupById[id] }
    /// Every group that is there, archived ones too.
    public func allGroups() -> [Group] { groupIndex.all }

    private struct GroupMetaAt {
        var archived = 0, name = 0, about = 0, picture = 0, closed = 0, isPrivate = 0, prompt = 0, vouches = 0, extra = 0
        /// The relay's newest word (39000) is private.
        var saidPrivate = false
    }

    private func computeGroups() -> GroupIndex {
        var groups = [Group]()
        var idxById = [String: Int]()
        var metas = [GroupMetaAt]()
        var applied = [String: NostrEvent]() // group + pubkey
        var appliedOrder = [String]()
        var decided = [String: Int]()
        var gone = Set<String>()
        var last9007 = [String: Int](), last9008 = [String: Int]()
        var newestMeta = [String: Int]()
        var creatorOf = [String: String]()
        var listedAdmins = [String: Set<String>]()
        var byRole = [String: Bool]() // group id + pubkey → admin by role
        var announces = [(sub: String, h: String)]()
        for e in sortedEvents {
            let gid = (39000...39003).contains(e.kind) ? e.tag("d") : e.tag("h")
            guard let id = gid, !id.isEmpty else { continue }
            let idx: Int
            if let existing = idxById[id] {
                idx = existing
            } else {
                idx = groups.count
                idxById[id] = idx
                groups.append(Group(id: id, name: "", about: "", createdAt: e.createdAt, lastActivity: e.createdAt))
                metas.append(GroupMetaAt())
            }
            switch e.kind {
            case 9:
                if e.createdAt > groups[idx].lastActivity { groups[idx].lastActivity = e.createdAt }
                groups[idx].members.insert(e.pubkey)
                if let sub = Derive.podOf(e) ?? Derive.proposalOf(e), sub != id {
                    announces.append((sub, id))
                }
            case 9007:
                last9007[id] = max(last9007[id] ?? 0, e.createdAt)
                if e.createdAt < groups[idx].createdAt { groups[idx].createdAt = e.createdAt }
                if isPending(e.id) { groups[idx].pending = true }
                if creatorOf[id] == nil { creatorOf[id] = authorOf(e) }
                newestMeta[id] = max(newestMeta[id] ?? 0, e.createdAt)
                applyMeta(e, to: &groups[idx], at: &metas[idx])
            case 9002:
                if let a = e.tag("archived"), id != generalId, metas[idx].archived <= e.createdAt {
                    groups[idx].archived = a == "1"
                    metas[idx].archived = e.createdAt
                }
                newestMeta[id] = max(newestMeta[id] ?? 0, e.createdAt)
                applyMeta(e, to: &groups[idx], at: &metas[idx])
            case 39000:
                newestMeta[id] = max(newestMeta[id] ?? 0, e.createdAt)
                applyMeta(e, to: &groups[idx], at: &metas[idx])
                if metas[idx].extra <= e.createdAt {
                    groups[idx].metaExtra = e.tags.filter { !Derive.metaKnown.contains($0.first ?? "") && !($0.first ?? "").isEmpty }
                    metas[idx].extra = e.createdAt
                }
            case 9008:
                last9008[id] = max(last9008[id] ?? 0, e.createdAt)
            case 39001:
                listedAdmins[id] = Set(e.tags.filter { $0.first == "p" && $0.count > 1 }.map { $0[1] })
            case 39002:
                groups[idx].members = Set(e.tags.filter { $0.first == "p" && $0.count > 1 }.map { $0[1] })
            case 9000, 9001:
                if let p = e.tag("p"), !p.isEmpty {
                    if e.kind == 9000 { groups[idx].members.insert(p) } else { groups[idx].members.remove(p) }
                    decided[id + p] = e.createdAt
                    if e.kind == 9000 && e.tag("reading") == "1" { groups[idx].reading.insert(p) } else { groups[idx].reading.remove(p) }
                    if e.kind == 9000, e.tags.contains(where: { $0.count >= 3 && $0[0] == "p" && $0[1] == p && $0[2] == "admin" }) {
                        byRole[id + p] = true
                    } else if e.kind == 9001 || e.tag("role") == "member" {
                        byRole[id + p] = false
                    }
                }
            case 1985:
                if e.tag("L") == Derive.guestNS, let p = e.tag("p"), !p.isEmpty,
                   e.tags.contains(where: { $0.count >= 2 && $0[0] == "l" && ($0[1] == "saved" || $0[1] == "member") }) {
                    groups[idx].reading.remove(p)
                }
            case 9021:
                if !groups[idx].closed && !e.hasTag("waitlist") && !e.hasTag("ticket") {
                    groups[idx].members.insert(e.pubkey)
                } else {
                    let k = id + e.pubkey
                    if applied[k] == nil { appliedOrder.append(k) }
                    applied[k] = e
                }
            case 9022:
                groups[idx].members.remove(e.pubkey)
                applied[id + e.pubkey] = nil
            default: break
            }
        }
        for i in groups.indices {
            let id = groups[i].id
            var a = listedAdmins[id] ?? []
            if let c = creatorOf[id] {
                a.insert(c)
                groups[i].ownStewards.insert(c)
                groups[i].creator = c
            }
            groups[i].admins = a
            groups[i].relayAdmins = a
        }
        for (k, on) in byRole where on && k.count > 64 {
            let id = String(k.dropLast(64))
            if let i = idxById[id] {
                let pk = String(k.suffix(64))
                groups[i].admins.insert(pk)
                groups[i].ownStewards.insert(pk)
            }
        }
        // a pod or proposal lives where it was announced: the first post carrying its tag
        for (sub, h) in announces {
            if let i = idxById[sub] {
                if groups[i].parent == nil { groups[i].parent = h }
                groups[i].sharedIn.insert(h)
            }
        }
        for i in groups.indices {
            // EV-97 (Xavier, 21 Dec: "They should be in the event they refer to"): an application's
            // thread and a hosts' group belong to their event (their record), never to the Townsquare.
            // The others keep `general` as the place they are LISTED under when nothing announced
            // them, but that is not known: `parentAssumed`, and no screen says "in Townsquare" for it.
            if (groups[i].isPod || groups[i].isProposal) && groups[i].parent == nil && !AppGroups.isAppGroup(groups[i].id) {
                groups[i].parent = generalId
                groups[i].parentAssumed = true
            }
            if ctx.placeNames, let n = PlaceNames.display(id: groups[i].id, name: groups[i].name) { groups[i].name = n }
            // EV-94: an application's thread / a hosts' group reads by its record, never by the relay's word
            if AppGroups.isAppGroup(groups[i].id) {
                let rec = ctx.appGroups[groups[i].id]
                groups[i].name = rec.map { AppGroups.name($0, me: me, profile: $0.applicant.map { Derive.realName($0, profileMap) } ?? "") } ?? ""
            }
            // UI-120. A person's name comes from profiles and invitations only, never from the groups
            if let n = withoutKeys(groups[i].name) { groups[i].wholeName = groups[i].name; groups[i].name = n }
            if !groups[i].reading.isEmpty { groups[i].members.subtract(groups[i].reading.subtracting([me])) }
        }
        for k in appliedOrder {
            guard let e = applied[k] else { continue }
            let gid = String(k.dropLast(e.pubkey.count))
            guard let i = idxById[gid], !groups[i].members.contains(e.pubkey), (decided[k] ?? 0) < e.createdAt else { continue }
            if !groups[i].isPrivate { groups[i].applications.append(Application(pubkey: e.pubkey, answer: e.content, at: e.createdAt, id: e.id)) }
        }
        for (id, at) in last9008 where at >= (last9007[id] ?? 0) { gone.insert(id) }
        for id in ctx.groupsAbsent.keys where Derive.deletableByAbsence(id) && newestMeta[id] == nil && (idxById[id].map { !groups[$0].pending } ?? true) {
            gone.insert(id)
        }
        let all = groups.filter { !gone.contains($0.id) }.enumerated().sorted { x, y in
            let a = x.element, b = y.element
            if a.id == generalId || b.id == generalId { return a.id == generalId && b.id != generalId }
            return a.lastActivity != b.lastActivity ? a.lastActivity > b.lastActivity : x.offset < y.offset
        }.map(\.element)
        return GroupIndex(all: all, deleted: gone, newestMeta: newestMeta)
    }

    private func applyMeta(_ e: NostrEvent, to g: inout Group, at m: inout GroupMetaAt) {
        // of the same second: the relay's word (39000) over the acts it was made from (9002 over 9007)
        let at = e.createdAt * 3 + (e.kind == 39000 ? 2 : e.kind == 9002 ? 1 : 0)
        if let v = e.tag("name"), m.name <= at { g.name = v; g.rawName = v; m.name = at }
        if let v = e.tag("about"), m.about <= at { g.about = v; m.about = at }
        if let v = e.tag("picture"), m.picture <= at { g.picture = v; m.picture = at }
        let access: Bool? = e.hasTag("closed") ? true : e.hasTag("open") ? false : nil
        if let a = access, m.closed <= at { g.closed = a; m.closed = at }
        let hidden: Bool? = e.hasTag("private") ? true : e.hasTag("public") ? false : nil
        // and private, whoever of them says it: a private group never becomes public
        // the relay's private is undone by the relay's word only, never by an act (9002) of a later date: it may
        // still wait here, or have been refused
        if let h = hidden, h || e.kind == 39000 || !m.saidPrivate {
            if m.isPrivate / 3 == e.createdAt, m.isPrivate > 0 { g.isPrivate = g.isPrivate || h } else if m.isPrivate <= at { g.isPrivate = h }
            m.isPrivate = max(m.isPrivate, at)
            if e.kind == 39000 { m.saidPrivate = g.isPrivate }
        }
        if let p = e.tag("prompt"), m.prompt <= at { g.prompt = p; m.prompt = at }
        if (access != nil || e.tag("vouches") != nil) && m.vouches <= at {
            let n = Int(e.tag("vouches") ?? "0") ?? 0
            g.vouches = access == false ? 0 : max(0, min(n, 5))
            m.vouches = at
        }
    }

    /// Who signed each channel's metadata (kind 39000, the relay's key): the author of a channel reference.
    public lazy var metaAuthors: [String: String] = {
        var out = [String: String]()
        for e in ofKind(39000) { if let d = e.tag("d"), !d.isEmpty { out[d] = e.pubkey } }
        return out
    }()

    public static func podOf(_ e: NostrEvent) -> String? { e.tag("pod").flatMap { $0.hasPrefix("pod-") ? $0 : nil } }
    public static func proposalOf(_ e: NostrEvent) -> String? { e.tag("proposal").flatMap { $0.hasPrefix("prop-") ? $0 : nil } }
    /// The calendar event a chat post links to (its first `a` tag), if any.
    public static func eventCoordOf(_ e: NostrEvent) -> String? {
        guard let a = e.tag("a") else { return nil }
        let k = a.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? ""
        return k == "31922" || k == "31923" ? a : nil
    }
    public func podOf(_ e: NostrEvent) -> String? { Derive.podOf(e) }
    public func proposalOf(_ e: NostrEvent) -> String? { Derive.proposalOf(e) }

    /// The groups of this channel or group (CH-124): created from it or shared in it (a card of
    /// theirs was posted here). A group whose place is only assumed is in no channel's list.
    public func pods(_ parent: String) -> [Group] { groupList.filter { $0.isPod && ($0.knownParent == parent || $0.sharedIn.contains(parent)) } }

    // ---- admin rights ---------------------------------------------------------------------------

    /// How a sentence names group ID, known or not ("#Garden", "Tools", "this channel"); never the id.
    public func label(_ id: String) -> String { group(id)?.label ?? Group.neutral(id) }

    public var isCommunityAdmin: Bool { communityAdmins.contains(me) }
    /// "Admin of the belfry" on someone's profile.
    public func isBelfryAdmin(_ pubkey: String) -> Bool { communityAdmins.contains(pubkey) }

    public func canAdmin(_ g: Group?) -> Bool {
        guard let g else { return false }
        return g.admins.contains(me) || isCommunityAdmin
    }

    public func canAdmin(_ groupId: String) -> Bool { canAdmin(group(groupId)) }

    // ---- messages -----------------------------------------------------------------------------

    /// The author's latest edit (kind 1010) per message id. Edits by anyone else are ignored (19.1).
    private lazy var edits: [String: NostrEvent] = {
        var out = [String: NostrEvent]()
        for e in ofKind(Derive.editKind) {
            if deletedSet.contains(e.id) { continue }
            guard let id = e.tag("e"), authors[id] == e.pubkey else { continue }
            if let had = out[id], !(had.createdAt < e.createdAt || (had.createdAt == e.createdAt && had.id < e.id)) { continue }
            out[id] = e
        }
        return out
    }()

    static func mediaOf(_ e: NostrEvent) -> [Media] {
        var media = [Media]()
        // a link preview's picture is the preview's, not an attachment (SPEC 19.69)
        for t in e.tags where t.first == "imeta" && !LinkPreviews.isPreviewImeta(t) {
            var f = [String: String]()
            for p in t.dropFirst() {
                guard let sp = p.firstIndex(of: " ") else { continue }
                f[String(p[..<sp])] = String(p[p.index(after: sp)...])
            }
            guard let url = f["url"], url.hasPrefix("http:") || url.hasPrefix("https:") || url.hasPrefix("idb:") || url.hasPrefix("file:") else { continue }
            let dim = (f["dim"] ?? "").split(separator: "x").map { Int($0) ?? 0 }
            let w = dim.count > 0 && dim[0] > 0 ? dim[0] : nil
            let h = dim.count > 1 && dim[1] > 0 ? dim[1] : nil
            media.append(Media(url: url, mime: f["m"] ?? "", name: f["alt"], w: w, h: h))
        }
        return media
    }

    static func topicsOf(_ e: NostrEvent) -> [String] {
        var topics = [String]()
        for t in e.tags where t.first == "t" && t.count > 1 && !t[1].isEmpty {
            let n = Topics.norm(t[1])
            if !topics.contains(n) { topics.append(n) }
        }
        return topics
    }

    /// A message as its event says (no edits, no specials): previews, search in DMs.
    public static func parseMedia(_ e: NostrEvent) -> Message {
        let media = mediaOf(e)
        var text = e.content
        for m in media { text = text.components(separatedBy: m.url).joined() }
        return Message(ev: e, text: text.jsTrim(), media: media, topics: topicsOf(e))
    }

    /// A message as its author last edited it, with what kind of post it is.
    public func parse(_ e: NostrEvent) -> Message {
        let x = edits[e.id]
        let src = x ?? e
        let media = Derive.mediaOf(src)
        var text = src.content
        for m in media { text = text.components(separatedBy: m.url).joined() }
        let shown = text.jsTrim()
        let links = EventLinks.linksIn(shown, domain: ctx.domain)
        let legacy = links.isEmpty && shown.hasPrefix("📅") && Derive.eventCoordOf(e) != nil
        var refs = [EventRef]()
        if !legacy {
            var seen = Set<String>()
            for c in EventLinks.coordsOf(e) {
                let parts = c.split(separator: ":", omittingEmptySubsequences: false)
                let d = parts.count > 2 ? parts[2...].joined(separator: ":") : ""
                if !seen.insert(d).inserted { continue }
                refs.append(knownCoord(c) ? EventRef(coord: c) : EventRef(link: d))
            }
            for l in links {
                let d = eventD(forLink: l) ?? l
                if !seen.insert(d).inserted { continue }
                refs.append(EventRef(link: l))
            }
        }
        return Message(ev: e, text: shown, media: media, topics: Derive.topicsOf(src), edited: x?.createdAt,
                       special: specialOf(e, legacy: legacy), viaDropBox: e.hasTag("client", "belfry-drop"), eventRefs: Array(refs.prefix(3)),
                       by: signedFor(e), previewTags: LinkPreviews.wireTags(src.tags))
    }

    /// Calendar hooks (filled in by the calendar views; plain lookups here).
    func knownCoord(_ c: String) -> Bool { calendarCoords.contains(c) }
    func eventD(forLink l: String) -> String? { calendarLinks[l] }

    private lazy var calendarCoords: Set<String> = Set(calendar.map(\.coord))
    private lazy var calendarLinks: [String: String] = {
        var out = [String: String]()
        for c in calendar { out[c.d] = c.d; if let s = c.slug { out[s] = c.d } }
        return out
    }()

    // ---- who really made it (docs/cards.md "Who created it"; web model.ts authorOf) -----------------
    // The groups key signs a card's group or topic (9007, 9002, the "New group" post, the first
    // line) and names the person in ["by", <pubkey>]. Honoured only on events whose author is
    // exactly the groups key. Groups claimed before the server wrote `by`: the ["p", …] of the
    // group's kind 9 tagged ["card", "1"] by the groups key.

    /// Group id → the person who claimed its card.
    private lazy var claimers: [String: String] = {
        guard let gk = ctx.groupsKey, !gk.isEmpty else { return [:] }
        var out = [String: String]()
        for e in ofKind(9).sorted(by: Derive.byTime) where e.pubkey == gk && e.hasTag("card", "1") {
            guard let h = e.tag("h"), out[h] == nil, let p = e.tags.first(where: { $0.count > 1 && $0[0] == "p" && isHex64($0[1]) })?[1] else { continue }
            out[h] = p
        }
        return out
    }()

    /// The person an event of the groups key was signed for; nil for anyone's own event.
    public func signedFor(_ e: NostrEvent) -> String? {
        guard let gk = ctx.groupsKey, !gk.isEmpty, e.pubkey == gk else { return nil }
        if let by = e.tags.first(where: { $0.count > 1 && $0[0] == "by" && isHex64($0[1]) })?[1] { return by }
        // older cards: only what the card itself wrote (never the belfry's e-mail posts)
        guard e.tag("client") == nil, let group = e.tag("pod") ?? e.tag("h") else { return nil }
        return claimers[group]
    }

    /// E's real author.
    public func authorOf(_ e: NostrEvent) -> String { signedFor(e) ?? e.pubkey }

    /// The topic a Townsquare post announces.
    public static func newTopicOf(_ e: NostrEvent) -> String? {
        guard e.kind == 9, e.hasTag("t", "new-topic"), let c = e.tag("channel"), !c.isEmpty, c.count <= 120 else { return nil }
        return c
    }

    private func specialOf(_ e: NostrEvent, legacy: Bool) -> Special {
        var mail: Special?
        var mailSubject = ""
        var original: MailOriginal?
        if e.hasTag("client", "belfry-mail") {
            if let o = e.tags.first(where: { $0.count >= 4 && $0[0] == "mail-original" && $0[1].hasPrefix("https://") && !$0[2].isEmpty && !$0[3].isEmpty }) {
                original = MailOriginal(url: o[1], key: o[2], nonce: o[3])
            }
            mailSubject = e.tag("subject") ?? ""
            mail = .memberMail(subject: mailSubject, original: original)
        }
        if let key = ctx.groupsKey, e.pubkey == key {
            if e.hasTag("card", "1"), e.tag("client") == nil {
                return .cardLine(cardId: e.tag("card_id").flatMap { CardLink.isId($0) ? $0 : nil })
            }
            if let from = e.tag("mail-from"), !from.isEmpty, mail != nil {
                return .inboxCard(from: from, name: e.tag("mail-name") ?? "", subject: mailSubject, messageId: e.tag("message-id"),
                                  verified: e.tag("belfry-auth") == "pass", original: original)
            }
            if e.hasTag("client", "belfry-mail-out") {
                return .sentAsChannel(to: e.tag("mail-to") ?? "", subject: e.tag("subject") ?? "", by: e.tag("sent-by") ?? "")
            }
        }
        if legacy, let c = Derive.eventCoordOf(e) { return .eventCard(coord: c) }
        if let p = Derive.podOf(e) { return .podCard(podId: p) }
        if let p = Derive.proposalOf(e) { return .proposalCard(groupId: p) }
        if mail == nil, let t = Derive.newTopicOf(e) { return .topicCard(channel: t) }
        return mail ?? .none
    }

    private var messagesCache = [String: [Message]]()
    private var messagesByIdCache = [String: [String: Message]]()

    /// A channel's messages: kind 9, not deleted, oldest first, each as its author last edited it.
    public func messages(_ groupId: String) -> [Message] {
        if let c = messagesCache[groupId] { return c }
        let out = inGroupSorted(groupId).filter { $0.kind == 9 && !deletedSet.contains($0.id) }.map(parse)
        messagesCache[groupId] = out
        return out
    }

    private func messagesById(_ groupId: String) -> [String: Message] {
        if let c = messagesByIdCache[groupId] { return c }
        let out = Dictionary(messages(groupId).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        messagesByIdCache[groupId] = out
        return out
    }

    public func message(_ groupId: String, _ id: String) -> Message? {
        messagesById(groupId)[id] ?? repliesById(groupId)[id]
    }

    /// My own plain message or reply, already sent, with text (SPEC 19.1).
    public func canEdit(_ m: Message) -> Bool { m.ev.pubkey == me && !isPending(m.id) && !m.text.isEmpty && m.special == .none }
    public func canDelete(_ m: Message) -> Bool { m.ev.pubkey == me && !isPending(m.id) }

    /// What the delete confirmation shows of the message (240 units, mentions hidden; SPEC 19.2).
    public func deletePreview(_ m: Message) -> String {
        let t = !m.text.isEmpty ? m.text : m.media.isEmpty ? "" : m.media.count == 1 ? "A photo or file" : "\(m.media.count) photos or files"
        return plainLine(t).sliceUnits(240)
    }

    /// Every photo and file posted in the channel, newest first.
    public func files(_ groupId: String) -> [Media] { messages(groupId).flatMap(\.media).reversed() }

    // ---- reactions ------------------------------------------------------------------------------

    private var reactionsCache = [String: [String: [Reaction]]]()

    public func reactions(_ groupId: String) -> [String: [Reaction]] {
        if let c = reactionsCache[groupId] { return c }
        var byMsg = [String: [Reaction]]()
        for e in inGroupSorted(groupId) where e.kind == 7 && !deletedSet.contains(e.id) {
            guard let target = e.tags.last(where: { $0.first == "e" && $0.count > 1 })?[1] else { continue }
            let trimmed = (e.content.isEmpty ? "+" : e.content).jsTrim()
            let emoji = trimmed == "+" ? "👍" : trimmed
            guard !emoji.isEmpty, emoji.utf16.count <= 16 else { continue }
            var list = byMsg[target] ?? []
            if let i = list.firstIndex(where: { $0.emoji == emoji }) {
                if !list[i].who.contains(e.pubkey) { list[i].who.append(e.pubkey); list[i].at[e.pubkey] = e.createdAt }
                if e.pubkey == me { list[i].mine = e.id }
            } else {
                list.append(Reaction(emoji: emoji, who: [e.pubkey], mine: e.pubkey == me ? e.id : nil, at: [e.pubkey: e.createdAt]))
            }
            byMsg[target] = list
        }
        let out = byMsg.mapValues { list in
            list.enumerated().sorted { a, b in
                a.element.who.count != b.element.who.count ? a.element.who.count > b.element.who.count : a.offset < b.offset
            }.map(\.element)
        }
        reactionsCache[groupId] = out
        return out
    }

    // ---- threads (NIP-22) -----------------------------------------------------------------------

    public static func rootOf(_ e: NostrEvent) -> String? { e.tags.first { $0.first == "E" && $0.count > 1 }?[1] }

    private var repliesCache = [String: [Message]]()
    private var repliesByRootCache = [String: [String: [Message]]]()
    private var repliesByIdCache = [String: [String: Message]]()

    /// A thread reply of the group by its id.
    public func threadReply(_ groupId: String, _ id: String) -> Message? { repliesById(groupId)[id] }

    private func allReplies(_ groupId: String) -> [Message] {
        if let c = repliesCache[groupId] { return c }
        let out = inGroupSorted(groupId).filter { $0.kind == 1111 && !deletedSet.contains($0.id) }.map(parse)
        repliesCache[groupId] = out
        return out
    }

    private func repliesById(_ groupId: String) -> [String: Message] {
        if let c = repliesByIdCache[groupId] { return c }
        let out = Dictionary(allReplies(groupId).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        repliesByIdCache[groupId] = out
        return out
    }

    public func threadReplies(_ groupId: String, _ rootId: String) -> [Message] {
        if let byRoot = repliesByRootCache[groupId] { return byRoot[rootId] ?? [] }
        var byRoot = [String: [Message]]()
        for m in allReplies(groupId) {
            if let root = Derive.rootOf(m.ev) { byRoot[root, default: []].append(m) }
        }
        repliesByRootCache[groupId] = byRoot
        return byRoot[rootId] ?? []
    }

    /// The inline thread's window: the latest 3 replies and how many earlier ones are hidden.
    public func inlineThread(_ groupId: String, _ rootId: String, showAll: Bool = false) -> (shown: [Message], hidden: Int) {
        let r = threadReplies(groupId, rootId)
        let shown = showAll ? r : Array(r.suffix(3))
        return (shown, r.count - shown.count)
    }

    public func threadsOf(_ groupId: String) -> [String: ThreadInfo] {
        Dictionary(uniqueKeysWithValues: threadsInOrder(groupId).map { ($0.root, $0.info) })
    }

    private var threadsCache = [String: [(root: String, info: ThreadInfo)]]()

    /// Per root, in the order the roots first got a reply in the log.
    public func threadsInOrder(_ groupId: String) -> [(root: String, info: ThreadInfo)] {
        if let c = threadsCache[groupId] { return c }
        var out = [String: ThreadInfo]()
        var order = [String]()
        for e in inGroup(groupId) where e.kind == 1111 && !deletedSet.contains(e.id) {
            guard let root = Derive.rootOf(e) else { continue }
            if out[root] == nil { order.append(root) }
            var t = out[root] ?? ThreadInfo(count: 0, last: 0, who: [])
            t.count += 1
            t.last = max(t.last, e.createdAt)
            if !t.who.contains(e.pubkey) { t.who.append(e.pubkey) }
            out[root] = t
        }
        let list = order.map { (root: $0, info: out[$0]!) }
        threadsCache[groupId] = list
        return list
    }

    // ---- guests (SPEC 13, 19.3) -----------------------------------------------------------------

    private var joinsCache = [String: [GuestJoin]]()

    public func guestJoins(_ groupId: String) -> [GuestJoin] {
        if let c = joinsCache[groupId] { return c }
        let list = inGroup(groupId)
        var saved = Set<String>(), member = Set<String>()
        for e in list where e.kind == 1985 && e.tag("L") == Derive.guestNS {
            let p = e.tag("p") ?? ""
            if e.tags.contains(where: { $0.count >= 2 && $0[0] == "l" && $0[1] == "saved" }) { saved.insert(p) }
            if e.tags.contains(where: { $0.count >= 2 && $0[0] == "l" && $0[1] == "member" }) { member.insert(p) }
        }
        var out = [GuestJoin]()
        var gone = [String: Int]()
        for e in list {
            if e.kind == 9001, let p = e.tag("p"), !p.isEmpty { gone[p] = max(gone[p] ?? 0, e.createdAt) }
            guard e.kind == 9000, let by = e.tag("invited-by"), !by.isEmpty, let p = e.tag("p"), !p.isEmpty else { continue }
            // guest mode: opened the link, not joined: no join line, no guest chip (SPEC 19.26)
            if e.tag("reading") == "1" { continue }
            let isMember: Bool
            switch ctx.kinds[p] ?? "" {
            case "member", "agent": isMember = true
            case "guest": isMember = false
            // the belfry marks a guest's line `guest` (an agent's `agent`); without either it is a member somebody
            // invited, an event's co-host for one (the web's guestJoins)
            default: isMember = member.contains(p) || (e.tag("agent") != "1" && !e.tags.contains { $0.first == "guest" })
            }
            out.append(GuestJoin(id: e.id, pubkey: p, by: by, at: e.createdAt, agent: e.tag("agent") == "1",
                                 unsaved: e.tag("unsaved") == "1" && !saved.contains(p) && !isMember, member: isMember))
        }
        // taken out again after this join: no line, whether or not they wrote (their messages
        // stay, under their name)
        let result = out.filter { (gone[$0.pubkey] ?? 0) < $0.at }
            .enumerated().sorted { $0.element.at != $1.element.at ? $0.element.at < $1.element.at : $0.offset < $1.offset }.map(\.element)
        joinsCache[groupId] = result
        return result
    }

    /// How many guests are reading CHANNEL (guest mode, me left out): "N guests are reading".
    public func readingCount(_ groupId: String) -> Int { group(groupId)?.reading.subtracting([me]).count ?? 0 }

    /// Keys that are reading somewhere and in no channel otherwise (not mentionable, not people).
    public lazy var onlyReading: Set<String> = {
        var reading = Set<String>(), inSome = Set<String>()
        for g in groupList { reading.formUnion(g.reading); inSome.formUnion(g.members); inSome.formUnion(g.admins) }
        return reading.subtracting(inSome).subtracting([me])
    }()

    /// People who were taken out: every group that ever put them in (9000) has since removed them
    /// (the latest of its 9000 / 9001 for them is a 9001) and they are in no group's list now.
    /// The rule (the lead, 2026-11-22, after a belfry showed seven removed guests of the same
    /// name): someone removed who never wrote shows nowhere; one who wrote shows only as the
    /// author of their messages. So they are in no people list, no picker and no join line.
    public lazy var removed: Set<String> = {
        var last = [String: (at: Int, id: String, out: Bool)]()   // group + person → the latest decision
        var who = [String: String]()
        for e in ofKind(9000) + ofKind(9001) {
            guard let h = e.tag("h"), let p = e.tag("p"), !p.isEmpty else { continue }
            let k = h + "|" + p
            if let o = last[k], o.at > e.createdAt || (o.at == e.createdAt && o.id < e.id) { continue }
            last[k] = (e.createdAt, e.id, e.kind == 9001)
            who[k] = p
        }
        var out = Set<String>(), kept = Set<String>()
        for (k, d) in last { if d.out { out.insert(who[k]!) } else { kept.insert(who[k]!) } }
        var inSome = Set<String>()
        for g in groupList { inSome.formUnion(g.members); inSome.formUnion(g.admins) }
        return out.subtracting(kept).subtracting(inSome).subtracting(communityAdmins).subtracting([me])
    }()

    /// Am I reading CHANNEL in guest mode, as the events say (the app's own flag comes first).
    public func amReading(_ groupId: String) -> Bool {
        if let k = ctx.kinds[me], k == "member" || k == "agent" { return false }
        return group(groupId)?.reading.contains(me) ?? false
    }

    /// Everyone brought in by a link or as a member's agent: the keys to ask the register about.
    public lazy var guestJoinKeys: [String] = {
        var out = [String](), seen = Set<String>()
        for e in ofKind(9000) where !(e.tag("invited-by") ?? "").isEmpty {
            if let p = e.tag("p"), !p.isEmpty, seen.insert(p).inserted { out.append(p) }
        }
        for k in ctx.agents.keys.sorted() where seen.insert(k).inserted { out.append(k) }
        return out
    }()

    private lazy var allGuestJoins: [GuestJoin] = groupList.flatMap { guestJoins($0.id) }.filter { !$0.member }
    private lazy var guestJoinsByPubkey: [String: [GuestJoin]] = Dictionary(grouping: allGuestJoins, by: \.pubkey)
    lazy var agentGuestPubkeys: Set<String> = {
        var out = Set<String>()
        for g in groupList { for j in guestJoins(g.id) where j.agent { out.insert(j.pubkey) } }
        return out
    }()

    /// Someone's guest joins across all channels, members-since left out.
    /// "‹name› joined ‹the belfry›" lines of the main channel (one-shape.md, 2026-11-22; Xavier:
    /// "when someone joins the belfry there is a message in town square"): the belfry's 9000 in
    /// `general` with ["joined", "belfry"], by the groups key, once per person. Someone removed
    /// since has no line. A 9000 without the tag draws none (older ones; guests keep their own).
    public func belfryJoins() -> [GuestJoin] {
        if let c = belfryJoinsCache { return c }
        guard let key = ctx.groupsKey, !key.isEmpty else { belfryJoinsCache = []; return [] }
        var out = [GuestJoin](), seen = Set<String>(), gone = [String: Int]()
        let list = inGroup(generalId)
        for e in list where e.kind == 9001 { if let p = e.tag("p"), !p.isEmpty { gone[p] = max(gone[p] ?? 0, e.createdAt) } }
        for e in inGroupSorted(generalId) where e.kind == 9000 && e.pubkey == key && e.tag("joined") == "belfry" {
            guard let p = e.tag("p"), !p.isEmpty, e.tag("reading") != "1", (gone[p] ?? 0) < e.createdAt, seen.insert(p).inserted else { continue }
            out.append(GuestJoin(id: e.id, pubkey: p, by: nil, at: e.createdAt, agent: e.tag("agent") == "1", member: true, belfry: true))
        }
        belfryJoinsCache = out
        return out
    }

    public func guestJoinsOf(_ pubkey: String) -> [GuestJoin] { guestJoinsByPubkey[pubkey] ?? [] }

    /// Am I a guest here, for the screens: only when the belfry itself said so (`/whois`, kept per account).
    /// No answer yet: neither a guest nor "Apply" (SPEC 19.122).
    public var amGuest: Bool { ctx.kinds[me] == "guest" }

    /// Might I be a guest: the belfry said so, or it said nothing and the lines read like it. For what the app
    /// does by itself (sending, keys, what it shares), never for what it shows.
    public var maybeGuest: Bool {
        switch ctx.kinds[me] ?? "" {
        case "guest": return true
        case "member", "agent": return false
        default: return guestJoinsByPubkey[me] != nil || groupList.contains { $0.reading.contains(me) }
        }
    }

    /// Why this person can't be made an admin of the belfry (fixed text), or nil when they can.
    public func noAdminReason(_ pubkey: String) -> String? {
        let joins = guestJoinsOf(pubkey)
        if joins.contains(where: \.agent) { return "An agent cannot be an admin." }
        if !joins.isEmpty && joins.allSatisfy(\.unsaved) { return "This guest has no e-mail yet. Once they save their account, you can make them an admin." }
        return nil
    }

    // ---- the feed ------------------------------------------------------------------------------

    /// A channel's feed: messages, guest joins and resurfaced threads (SPEC 8, 19.7).
    public func feed(_ groupId: String, topic: String? = nil, actions: Bool = false) -> [FeedItem] {
        let g = group(groupId)
        let all = messages(groupId)
        let list: [Message]
        if let t = topic {
            list = all.filter { t == Derive.announcement ? isAnnouncement($0, g) : $0.topics.contains(t) }
        } else {
            list = all
        }
        // a shared inbox's e-mails: one row per thread, where its latest activity is (SPEC 19.33)
        let mt = mailThreads(groupId)
        var items: [FeedItem] = list.filter { mt.of[$0.id] == nil }.map { .message($0) }
        if topic == nil {
            items += shownMailThreads(groupId).map { .mailThread($0) }
            items += guestJoins(groupId).map { .join($0) }
            if groupId == generalId { items += belfryJoins().map { .join($0) } }
            if actions { items += activities(groupId).map { .action($0) } }
            let byId = messagesById(groupId)
            for (rootId, info) in threadsInOrder(groupId) {
                guard mt.of[rootId] == nil, let root = byId[rootId] else { continue }
                var lo = 0, hi = list.count
                let rt = root.ev.createdAt
                while lo < hi {
                    let mid = (lo + hi) >> 1
                    if list[mid].ev.createdAt <= rt { lo = mid + 1 } else { hi = mid }
                }
                let later = lo < list.count && list[lo].ev.createdAt < info.last
                guard later, let last = threadReplies(groupId, rootId).last else { continue }
                items.append(.activity(root: root, last: last))
            }
        }
        // by time; at equal times messages first, otherwise the order they were added in
        return items.enumerated().sorted { a, b in
            if a.element.at != b.element.at { return a.element.at < b.element.at }
            if a.element.isMessage != b.element.isMessage { return a.element.isMessage }
            return a.offset < b.offset
        }.map(\.element)
    }

    public lazy var calendarForDays: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = ctx.timeZone
        return c
    }()

    /// The local day of a time as yyyymmdd, in the context's zone.
    public func dayKey(_ at: Int) -> Int {
        let c = calendarForDays.dateComponents([.year, .month, .day], from: Date(timeIntervalSince1970: TimeInterval(at)))
        return (c.year ?? 0) * 10000 + (c.month ?? 0) * 100 + (c.day ?? 0)
    }

    /// The feed with layout hints (SPEC 19.7): day separators, blocks.
    public func feedRows(_ groupId: String, topic: String? = nil, openThreads: Set<String> = [], actions: Bool = false) -> [FeedRow] {
        let key = groupId + "|" + (topic ?? "") + "|" + openThreads.sorted().joined(separator: ",") + (actions ? "|a" : "")
        if let c = feedRowsCache[key] { return c }
        let rows = computeFeedRows(groupId, topic: topic, openThreads: openThreads, actions: actions)
        feedRowsCache[key] = rows
        return rows
    }
    private var feedRowsCache = [String: [FeedRow]]()

    private func computeFeedRows(_ groupId: String, topic: String?, openThreads: Set<String>, actions: Bool) -> [FeedRow] {
        let g = group(groupId)
        let feedItems = feed(groupId, topic: topic, actions: actions)
        var out = [FeedRow]()
        out.reserveCapacity(feedItems.count)
        var prev: FeedItem?
        var dayStart = Int.max
        var dayEnd = Int.min
        let cal = calendarForDays
        for item in feedItems {
            let newDay: Bool
            if prev == nil {
                newDay = true
                let start = cal.startOfDay(for: Date(timeIntervalSince1970: TimeInterval(item.at)))
                dayStart = Int(start.timeIntervalSince1970)
                dayEnd = cal.date(byAdding: .day, value: 1, to: start).map { Int($0.timeIntervalSince1970) } ?? dayStart
            } else if item.at >= dayStart && item.at < dayEnd {
                newDay = false
            } else {
                let start = cal.startOfDay(for: Date(timeIntervalSince1970: TimeInterval(item.at)))
                let ns = Int(start.timeIntervalSince1970)
                let ne = cal.date(byAdding: .day, value: 1, to: start).map { Int($0.timeIntervalSince1970) } ?? ns
                if ne > ns {
                    newDay = ns != dayStart
                    dayStart = ns
                    dayEnd = ne
                } else {
                    newDay = dayKey(prev!.at) != dayKey(item.at)
                }
            }
            if case .message(let m) = item {
                var p: Message?
                if case .message(let pm)? = prev, !openThreads.contains(pm.id) { p = pm }
                let announce = isAnnouncement(m, g)
                let first = newDay || p == nil || p!.pubkey != m.pubkey || m.at - p!.at > 300 || announce || m.special != .none
                out.append(FeedRow(item: item, newDay: newDay, first: first, announcement: announce))
            } else {
                out.append(FeedRow(item: item, newDay: newDay, first: false))
            }
            prev = item
        }
        return out
    }

    /// A resurfaced thread's first line: the root's text (80 units), mentions hidden.
    public func activitySnippet(_ root: Message) -> String {
        let base = !root.text.isEmpty ? root.text : root.media.isEmpty ? "" : "a photo"
        let line = plainLine(base)
        return line.sliceUnits(80) + (line.utf16.count > 80 ? "…" : "")
    }

    public func activityReply(_ last: Message) -> String { plainLine(last.text.isEmpty ? "a photo" : last.text).sliceUnits(140) }

    /// Topics a message carries that its text doesn't show, except the open one and `announcement`.
    public func extraTopics(_ m: Message, openTopic: String? = nil) -> [String] {
        let inText = Set(Topics.hashtags(m.text))
        return m.topics.filter { !inText.contains($0) && $0 != openTopic && $0 != Derive.announcement }
    }

    // ---- seen and active ------------------------------------------------------------------------

    public static func seenD(_ groupId: String) -> String { "seen:" + groupId }

    public func recentlyActive(_ groupId: String, now: Int = .now) -> [ActiveMember] {
        let since = now - activeDays * 86400
        let g = group(groupId)
        var last = [String: Int]()
        var order = [String]()
        for e in inGroup(groupId) where e.createdAt >= since {
            let seen = e.kind == 30078 && e.tag("d") == Derive.seenD(groupId)
            guard seen || e.kind == 9 || e.kind == 1111 || e.kind == 7 else { continue }
            if last[e.pubkey] == nil { order.append(e.pubkey) }
            if (last[e.pubkey] ?? 0) < e.createdAt { last[e.pubkey] = e.createdAt }
        }
        var known: Set<String>?
        if let g, !g.members.isEmpty { known = g.members.union(g.admins) }
        let reading = g?.reading ?? []
        return order.filter { (known == nil || known!.contains($0)) && !reading.contains($0) }
            .map { ActiveMember(pubkey: $0, at: last[$0]!) }
            .enumerated().sorted { a, b in a.element.at != b.element.at ? a.element.at > b.element.at : a.offset < b.offset }
            .map(\.element)
    }

    public func mySeen(_ groupId: String) -> Int {
        inGroup(groupId).filter { $0.kind == 30078 && $0.pubkey == me && $0.tag("d") == Derive.seenD(groupId) }
            .map(\.createdAt).max() ?? 0
    }

    // ---- shared inbox setting, announcements ----------------------------------------------------

    /// The shared inbox switch (docs/mail.md @73a414f): `belfry:inbox:<group>` with `h` = the group.
    /// Until 2026-11-21 the `d` was `belfry:inbox` alone, so one admin's switch for one channel
    /// replaced theirs for every other (a 30078 is kind + author + d; OSV's #hello lost its inbox).
    public static let inboxD = "belfry:inbox"
    public static func inboxD(_ group: String) -> String { inboxD + ":" + group }

    /// 9002 / 39000 tags the app writes itself (the rest of the relay's copy is kept as it is).
    public static let metaKnown: Set<String> = ["d", "h", "-", "name", "about", "picture", "open", "closed", "prompt", "vouches", "archived", "client"]

    /// The server's rule (collective-belfry mail.md): the group's admins' switches, each only in its
    /// CURRENT version (a 30078 is replaced per author + d, and the log keeps the older copies): the
    /// new d naming the group, or the old d while its h names the group; the newest wins. An old-d
    /// copy that once named this group and was replaced by one for another group counts no more
    /// (OSV's #hello opened ON from a replaced copy, so Save saw no change and sent nothing).
    public func isInbox(_ g: Group?) -> Bool {
        guard let g else { return false }
        guard let last = Derive.inboxSwitch(ofKind(30078), group: g.id, admins: g.admins) else { return false }
        let obj = JSON.parse(last.content.isEmpty ? "{}" : last.content) as? [String: Any]
        return jsTruthy(obj?["on"])
    }

    /// The switch as it stands, as JSON; "{}": none held here.
    public func inboxContent(_ g: Group?) -> String {
        guard let g, let last = Derive.inboxSwitch(ofKind(30078), group: g.id, admins: g.admins) else { return "{}" }
        return JSON.encode(Rebase.object(last.content))
    }

    /// The switch that decides GROUP's inbox among EVENTS (any 30078s), or nil.
    static func inboxSwitch(_ events: [NostrEvent], group: String, admins: Set<String>) -> NostrEvent? {
        let newD = inboxD(group)
        var current = [String: NostrEvent]() // author + d → its newest copy
        for e in events where e.kind == 30078 && admins.contains(e.pubkey) {
            guard let d = e.tag("d"), d == newD || d == inboxD else { continue }
            let k = e.pubkey + "|" + d
            if let o = current[k], o.createdAt > e.createdAt || (o.createdAt == e.createdAt && o.id < e.id) { continue }
            current[k] = e
        }
        let names = { (e: NostrEvent) in e.tags.contains { $0.count >= 2 && $0[0] == "h" && $0[1] == group } }
        return current.values.filter(names)
            .max { ($0.createdAt, $1.id) < ($1.createdAt, $0.id) }
    }

    /// The channel's e-mail address.
    public func mailAddress(_ groupId: String) -> String { channelAddress(groupId) }

    /// A belfry/inbox label (kind 1985: open / closed / answered / assigned).
    public static func isInboxLabel(_ e: NostrEvent) -> Bool {
        e.kind == 1985 && e.tags.contains { $0.count >= 2 && $0[0] == "L" && $0[1] == inboxNS }
    }

    /// Per e-mail card id: open / answered / closed, who has it, how many answers went out.
    /// Only cards this device has: a label of a deleted card counts for nothing.
    public func inboxStates(_ groupId: String) -> [String: CardState] {
        let cards = Set(messages(groupId).map(\.id))
        return inboxStatesAll(groupId).filter { cards.contains($0.key) }
    }

    private func inboxStatesAll(_ groupId: String) -> [String: CardState] {
        var out = [String: CardState]()
        for e in inGroupSorted(groupId) where !deletedSet.contains(e.id) {
            guard let card = e.tag("e"), !card.isEmpty else { continue }
            var c = out[card] ?? CardState()
            if e.kind == 1985, e.tags.contains(where: { $0.count >= 2 && $0[0] == "L" && $0[1] == Derive.inboxNS }) {
                switch e.tags.first(where: { $0.count >= 3 && $0[0] == "l" && $0[2] == Derive.inboxNS })?[1] ?? "" {
                case "open": c.status = .open
                case "closed": c.status = .closed
                case "assigned": c.assignee = e.tag("p").flatMap { $0.isEmpty ? nil : $0 }
                default: break
                }
                out[card] = c
            } else if e.kind == 9, let sender = ctx.groupsKey, e.pubkey == sender, e.hasTag("client", "belfry-mail-out") {
                c.answered += 1
                if c.status == .open { c.status = .waiting }
                out[card] = c
            }
        }
        return out
    }

    public static let announcement = "announcement"

    public func isAnnouncement(_ m: Message, _ g: Group?) -> Bool {
        m.topics.contains(Derive.announcement) && (g?.admins.contains(m.ev.pubkey) ?? false)
    }

    public func hasAnnouncements(_ groupId: String) -> Bool {
        let g = group(groupId)
        return messages(groupId).contains { isAnnouncement($0, g) }
    }

    // ---- topics ---------------------------------------------------------------------------------

    /// A channel's pinned topics: the latest kind 1985 with L = #t.
    public func pinnedTopics(_ groupId: String) -> [String] {
        let latest = inGroupSorted(groupId).last { $0.kind == 1985 && $0.tag("L") == "#t" }
        return latest?.tags.filter { $0.first == "l" && $0.count > 2 && $0[2] == "#t" }.map { Topics.norm($0[1]) } ?? []
    }

    /// The topics a channel's messages carry, most used first (ties: alphabetical).
    public func topicCounts(_ groupId: String) -> [(topic: String, count: Int)] {
        var n = [String: Int]()
        for m in messages(groupId) { for t in m.topics where t != Derive.announcement { n[t, default: 0] += 1 } }
        return n.map { (topic: $0.key, count: $0.value) }.sorted { $0.count != $1.count ? $0.count > $1.count : $0.topic < $1.topic }
    }

    // ---- pinned messages (SPEC 19.10) -----------------------------------------------------------

    /// Who may pin in a channel: its admins and the community's.
    public func mayPin(_ g: Group?, _ pubkey: String) -> Bool {
        guard let g else { return false }
        // a closed group's pins are its own stewards' (running it, not keeping the belfry safe)
        if isClosedGroup(g) { return g.ownStewards.contains(pubkey) }
        return g.admins.contains(pubkey) || isBelfryAdmin(pubkey)
    }

    public func canPin(_ groupId: String) -> Bool { mayPin(group(groupId), me) }

    private var pinnedCache = [String: [Message]]()

    /// A channel's pinned messages, most recently pinned first.
    public func pinned(_ groupId: String) -> [Message] {
        if let c = pinnedCache[groupId] { return c }
        let g = group(groupId)
        var state = [String: (on: Bool, at: Int)]()
        for e in inGroupSorted(groupId) where e.kind == 1985 && e.tag("L") == Derive.pinNS && mayPin(g, e.pubkey) {
            guard let id = e.tag("e") else { continue }
            let l = e.tag("l")
            guard l == "pinned" || l == "unpinned" else { continue }
            if let had = state[id], had.at > e.createdAt { continue }
            state[id] = (l == "pinned", e.createdAt)
        }
        var out = [Message]()
        if !state.isEmpty {
            out = messages(groupId).filter { state[$0.id]?.on == true }
                .enumerated().sorted { a, b in
                    let x = state[a.element.id]!.at, y = state[b.element.id]!.at
                    return x != y ? x > y : a.offset < b.offset
                }.map(\.element)
        }
        pinnedCache[groupId] = out
        return out
    }

    public func isPinned(_ groupId: String, _ messageId: String) -> Bool { pinned(groupId).contains { $0.id == messageId } }

    private static let pinStripRx = Rx("[*_`>]")
    private static let pinHashRx = Rx("(^|\\s)#(?=\\s|$)")
    private static let spacesRx = Rx("\\s+")

    /// A pinned message as one plain line.
    public func pinLine(_ m: Message) -> String {
        var s = plainRefs(!m.text.isEmpty ? m.text : m.media.isEmpty ? "" : "A photo or file")
        s = Derive.pinStripRx.replace(s, with: "")
        s = Derive.pinHashRx.replace(s, with: "$1")
        return s.components(separatedBy: "\n").first ?? ""
    }

    // ---- task list (kinds 2100-2103) and to-dos (SPEC 19.8, 19.11) ------------------------------

    public static func listIdFor(_ groupId: String) -> String { String(Crypto.sha256("osv-village:" + groupId).hex.prefix(16)) }

    private var tasksCache = [String: [TodoTask]]()
    /// Activity.swift: each channel's activity lines.
    var activitiesCache = [String: [Activity]]()
    /// LatestActivity.swift: Today's Latest activity, once per snapshot.
    var latestCache: [LatestActivity]?
    /// Charter.swift: the agreements, worked out once per snapshot.
    var charterCache: [Agreement]?
    /// MailInbox.swift: each channel's e-mail threads.
    var mailThreadsCache = [String: (list: [InboxThread], of: [String: Int])]()

    /// A snapshot built on the one before (SPEC 19.22): when what arrived is only everyday events
    /// (messages without cards, reactions, replies, todos, seen marks, DMs) and the context is the
    /// same, the channels nothing arrived in keep the previous snapshot's worked-out views.
    public func carry(from prev: Derive, newEvents: [NostrEvent]) {
        guard prev.ctx == ctx, !newEvents.isEmpty, newEvents.count < 500 else { return }
        var touched = Set<String>()
        for e in newEvents {
            switch e.kind {
            case 1059, 4: continue
            case 9:
                if e.tag("pod") != nil || e.tag("proposal") != nil || e.tag("a") != nil || e.content.contains("/events/") { return }
            case 7, 1111, 2100, 2101, 2102, 2103: break
            case 30078: if !(e.tag("d") ?? "").hasPrefix("seen:") { return }
            default: return
            }
            guard let h = e.tag("h") else { return }
            touched.insert(h)
        }
        func keep<V>(_ from: [String: V], _ into: inout [String: V]) { for (k, v) in from where !touched.contains(k) && into[k] == nil { into[k] = v } }
        keep(prev.messagesCache, &messagesCache)
        keep(prev.messagesByIdCache, &messagesByIdCache)
        keep(prev.reactionsCache, &reactionsCache)
        keep(prev.repliesCache, &repliesCache)
        keep(prev.repliesByRootCache, &repliesByRootCache)
        keep(prev.repliesByIdCache, &repliesByIdCache)
        keep(prev.threadsCache, &threadsCache)
        keep(prev.joinsCache, &joinsCache)
        keep(prev.pinnedCache, &pinnedCache)
        keep(prev.tasksCache, &tasksCache)
        keep(prev.activitiesCache, &activitiesCache)
        keep(prev.mailThreadsCache, &mailThreadsCache)
        keep(prev.webCache, &webCache)
        keep(prev.eventPeopleCache, &eventPeopleCache)
        keep(prev.stewardsCache, &stewardsCache)
        keep(prev.unreadTimesCache, &unreadTimesCache)
        keep(prev.sortedByH, &sortedByH)
        if !touched.contains(Derive.charterId), let ch = prev.charterCache, charterCache == nil { charterCache = ch }
        if !touched.contains(generalId), let bj = prev.belfryJoinsCache, belfryJoinsCache == nil { belfryJoinsCache = bj }
        for (k, v) in prev.feedRowsCache where !touched.contains(String(k.prefix { $0 != "|" })) && feedRowsCache[k] == nil { feedRowsCache[k] = v }
    }
    /// Channels.swift: each channel's web settings, worked out once per snapshot.
    var webCache = [String: WebPage?]()
    lazy var webEvents: [String: [NostrEvent]] = {
        var out = [String: [NostrEvent]]()
        for e in ofKind(30078) { if let d = e.tag("d"), d.hasPrefix("belfry:web:") { out[d, default: []].append(e) } }
        return out
    }()

    static let whoActions: Set<String> = ["claim", "unclaim", "assign", "unassign"]

    lazy var taskEventsByList: [String: [NostrEvent]] = {
        var out = [String: [NostrEvent]]()
        for k in 2100...2103 {
            for e in ofKind(k) {
                if let t = e.tag("t"), !t.isEmpty { out[t, default: []].append(e) }
            }
        }
        return out.mapValues { $0.sorted(by: Derive.byTime) }
    }()

    /// A place's to-dos, without those moved away (CH-109: a moved one leaves the lists; its own
    /// screen still opens, read-only: `tasksWithMoved`).
    public func tasks(_ groupId: String) -> [TodoTask] {
        let all = tasksWithMoved(groupId)
        return all.contains { $0.moved != nil } ? all.filter { $0.moved == nil } : all
    }

    /// Every to-do of a place, also those moved away (looked up by id: its screen, its lines, a link to it).
    public func tasksWithMoved(_ groupId: String) -> [TodoTask] {
        if let c = tasksCache[groupId] { return c }
        let listId = Derive.listIdFor(groupId)
        guard let listEvents = taskEventsByList[listId], !listEvents.isEmpty else {
            tasksCache[groupId] = []
            return []
        }
        var tasks = [String: TodoTask]()
        var order = [String]()
        var beats = [String: (task: String, at: Int)]() // per person: their latest heartbeat
        var stretch = [String: (start: Int, last: Int)]() // per task + person: the current working stretch
        for e in listEvents {
            if e.kind == 2100 {
                // CH-111: its files ride as imeta, their addresses in the text as on a kind 9: not part of the title
                let (title, media) = Derive.todoTitleAndFiles(e)
                guard !title.isEmpty else { continue }
                // CH-107: a steward deleted it through the belfry (its 9005, docs/moderation.md): gone
                if deleted().contains(e.id) { continue }
                if tasks[e.id] == nil { order.append(e.id) }
                var t = TodoTask(id: e.id, title: title, author: e.pubkey, pending: isPending(e.id), source: e.tag("q"))
                t.media = media
                t.due = TodoDue.parse(e.tags)
                t.about = TodoDue.description(e.tags)
                t.madeAt = e.createdAt
                t.movedFrom = TodoMove.movedFrom(e.tags)
                tasks[e.id] = t
            } else if e.kind != 2102 {
                if e.kind == 2103, deleted().contains(e.id) { continue }
                guard let tid = e.tag("e"), var t = tasks[tid] else { continue }
                // CH-109 (vectors/todo-move.json): once moved, nothing dated after the move counts
                // here (the same second does); the earliest valid moved wins (events come in date order)
                if let m = t.moved, e.createdAt > m.at { continue }
                if e.kind == 2101, e.tag("action") == "moved" {
                    if t.moved == nil, let to = TodoMove.movedTo(e.tags) {
                        t.moved = TodoMoved(by: e.pubkey, at: e.createdAt, place: to.place, id: to.id)
                        tasks[tid] = t
                    }
                    continue
                }
                if e.kind == 2103 {
                    let c = Derive.parseMedia(e)
                    t.comments.append(TaskComment(author: e.pubkey, text: c.text.sliceUnits(2000), at: e.createdAt, media: c.media, id: e.id))
                }
                let action = e.tag("action") ?? ""
                // CH-118 (SPEC 19.84, vectors/todo-everybody.json): `each` and no `p` at all
                let each = e.tag("each") == "1" && e.tag("p") == nil
                let whoWas = t.whoKey
                defer {
                    // CH-115: a change of who, still in the outbox
                    if Derive.whoActions.contains(action), var now = tasks[tid], now.whoKey != whoWas || now.whoPendingFrom != nil {
                        now.whoPendingFrom = now.whoKey != whoWas ? (isPending(e.id) ? whoWas : nil) : now.whoPendingFrom
                        tasks[tid] = now
                    }
                }
                if t.everybody {
                    // everybody's: a done / undone is its sender's own; any taking or giving ends it
                    switch action {
                    case "done": t.doneBy[e.pubkey] = e.createdAt
                    case "undone": t.doneBy[e.pubkey] = nil
                    case "claim": t.endEverybody()
                    case "assign": if !each, let p = e.tag("p"), isHex64(p) { t.endEverybody() }
                    case "unassign": if each { t.endEverybody(); t.assignedBy = nil }
                    default: break
                    }
                    if t.everybody, action != "delete" { tasks[tid] = t; continue }
                } else if action == "assign", each {
                    t.everybody = true; t.doneBy = [:]
                    t.assignee = nil; t.assignedBy = e.pubkey; t.claimed = false; t.idle = false
                    t.done = false; t.doneAt = nil
                    tasks[tid] = t
                    continue
                }
                switch action {
                case "claim":
                    t.assignee = e.pubkey; t.assignedBy = nil; t.claimed = true; t.idle = false; t.takenAt = e.createdAt
                    if !t.hadByName.contains(e.pubkey) { t.hadByName.append(e.pubkey) }
                case "unclaim": if t.assignee == e.pubkey { t.assignee = nil; t.assignedBy = nil; t.claimed = false; t.idle = false }
                case "assign":
                    // SPEC 19.41 (= Android 19.40): someone gives it to `p`; a `p` that is not a key is ignored
                    if let p = e.tag("p"), isHex64(p) {
                        t.assignee = p; t.assignedBy = p == e.pubkey ? nil : e.pubkey; t.claimed = p == e.pubkey; t.idle = false; t.takenAt = e.createdAt
                        if !t.hadByName.contains(p) { t.hadByName.append(p) }
                    }
                case "unassign":
                    // takes `p` off it, only while `p` is the one on it
                    if let p = e.tag("p"), p == t.assignee { t.assignee = nil; t.assignedBy = nil; t.claimed = false; t.idle = false }
                case "done": t.done = true; t.doneAt = e.createdAt
                case "undone": t.done = false; t.doneAt = nil
                case "delete":
                    if e.pubkey == t.author { tasks[tid] = nil; order.removeAll { $0 == tid }; continue }
                case "working":
                    if t.assignee == e.pubkey { t.idle = false }
                    beats[e.pubkey] = (tid, e.createdAt)
                    let k = tid + e.pubkey
                    // an agent's stretch ends with a gap over 5 minutes; a person's only with Pause or Done
                    if let s = stretch[k], e.createdAt - s.last < TodoTask.beatFresh || !isAgent(e.pubkey) { stretch[k] = (s.start, e.createdAt) } else { stretch[k] = (e.createdAt, e.createdAt) }
                case "idle":
                    if t.assignee == e.pubkey { t.idle = true }
                    if beats[e.pubkey]?.task == tid { beats[e.pubkey] = nil }
                    stretch[tid + e.pubkey] = nil
                default: break
                }
                if e.tag("action") == "done" { stretch[tid + e.pubkey] = nil }
                tasks[tid] = t
            }
        }
        for (p, b) in beats {
            guard var t = tasks[b.task], t.assignee == p else { continue }
            t.beat = b.at
            t.beatByAgent = isAgent(p)
            t.workingSince = stretch[b.task + p]?.start ?? b.at
            tasks[b.task] = t
        }
        // the newest 1010 edit, by anyone who may do the to-do (CH-106), is the to-do as it stands:
        // its title and files, its due (none clears it), its description
        let movedAt = Dictionary(tasks.values.compactMap { t in t.moved.map { (t.id, $0.at) } }, uniquingKeysWith: { a, _ in a })
        for (tid, e) in todoEdits(Set(order), upTo: movedAt) {
            guard var t = tasks[tid] else { continue }
            let (title, media) = Derive.todoTitleAndFiles(e)
            t.title = title
            t.media = media
            t.due = TodoDue.parse(e.tags)
            t.about = TodoDue.description(e.tags)
            tasks[tid] = t
        }
        // everybody's: done is the reader's own
        let out: [TodoTask] = order.compactMap { id in
            guard let t = tasks[id] else { return nil }
            return t.seen(by: ctx.me)
        }
        tasksCache[groupId] = out
        return out
    }

    /// A 2100's title and files (CH-111, vectors/todo-files.json): the `imeta` tags are its files;
    /// their addresses leave the text; what is left, trimmed, at most 300 units, is the title. A
    /// to-do that is only files is named after the first one.
    public static func todoTitleAndFiles(_ e: NostrEvent) -> (title: String, media: [Media]) {
        let media = mediaOf(e)
        guard !media.isEmpty else { return (e.content.jsTrim().sliceUnits(300), []) }
        var text = e.content
        for m in media { text = text.components(separatedBy: m.url).joined() }
        var title = text.jsTrim().sliceUnits(300)
        if title.isEmpty { title = (media[0].name ?? "").jsTrim().sliceUnits(300) }
        return (title, media)
    }

    /// The people to-dos were given to lately (CH-112), newest first, without ME: from the 2101
    /// `assign`s this device holds, in every channel and group.
    public func recentAssignees() -> [String] { recentAssigneesOnce.filter { $0 != TodoTask.everybodyKey } }

    /// The same with everybody ("*", `TodoTask.everybodyKey`) in its place by time, once (CH-112,
    /// Xavier 22 Dec: "everybody should be in the latest used"): from the 2101 `assign`s with
    /// ["each","1"] and no p. A to-do just given, still in the outbox, counts already.
    public func recentGiven() -> [String] { recentAssigneesOnce }

    /// Kept per snapshot: every row of a to-dos column asked for it on every redraw, each time
    /// sorting every 2101 this phone holds (the column stopped scrolling, Xavier 2026-12-20).
    private lazy var recentAssigneesOnce: [String] = {
        var seen = Set<String>()
        var out = [String]()
        for e in ofKind(2101).sorted(by: { $0.createdAt > $1.createdAt }) where e.tag("action") == "assign" {
            if e.tag("p") == nil, e.tag("each") == "1" {
                if seen.insert(TodoTask.everybodyKey).inserted { out.append(TodoTask.everybodyKey) }
                continue
            }
            guard let p = e.tag("p"), isHex64(p), p != ctx.me, seen.insert(p).inserted else { continue }
            out.append(p)
        }
        return out
    }()

    /// The to-dos made from messages, by the message's id.
    public func todosBySource(_ groupId: String) -> [String: TodoTask] {
        var out = [String: TodoTask]()
        for t in tasks(groupId) { if let s = t.source, out[s] == nil { out[s] = t } }
        return out
    }

    /// The title a message gives its to-do: its text with each mention as plain words, "@Sam Rivera"
    /// as this device names them then, "@Somebody" when it has no name (never a key, an address or
    /// a p tag; the lead's ruling, 2026-12-22: the stored title keeps what was meant), channels as
    /// "#name", one line, 300 units.
    public func todoTitle(_ m: Message) -> String { todoText(m).sliceUnits(300) }

    /// The same, whole: when it is over the limit the form shows it and the person shortens it
    /// (SPEC 19.46: a to-do's text is never cut silently).
    public func todoText(_ m: Message) -> String {
        let named = ChannelRefs.plain(m.text, person: { pk in
            let r = pk.isEmpty ? "" : self.realName(pk)
            return "@" + (r.isEmpty ? "Somebody" : r)
        }) { self.group($0)?.fullName }
        return Derive.spacesRx.replace(named, with: " ").jsTrim()
    }

    /// "Turn into a to-do" is offered: sent, with a title, and no to-do made from it yet.
    public func canMakeTodo(_ groupId: String, _ m: Message) -> Bool {
        !isPending(m.id) && !todoTitle(m).isEmpty && todosBySource(groupId)[m.id] == nil
    }

    /// What a to-do's mark on its message reads.
    public func todoChip(_ t: TodoTask) -> String {
        if t.done { return "Done" }
        if t.everybody { return "To do · Everybody" }
        if let a = t.assignee { return "To do · " + displayName(a) }
        return "To do"
    }

    /// An everybody's to-do, in words (CH-118; the lead, 21 Dec, the same on Android): a closed or
    /// private group knows its people (its 39002 members): "Everybody · 2 of 4 done"; an open
    /// channel has no total: "Everybody · 2 done" ("Everybody" while nobody has).
    public func everybodyWords(_ t: TodoTask, in groupId: String) -> String {
        if let g = group(groupId), g.isPod || g.closed || g.isPrivate, !g.members.isEmpty {
            return "Everybody · \(t.doneBy.keys.filter { g.members.contains($0) }.count) of \(g.members.count) done"
        }
        return "Everybody" + (t.doneBy.isEmpty ? "" : " · \(t.doneBy.count) done")
    }

    /// Who is on a to-do, as the pull-down says it.
    public func todoWho(_ t: TodoTask, in groupId: String = "") -> String {
        if t.everybody { return everybodyWords(t, in: groupId) }
        guard let a = t.assignee else { return "Nobody on it yet" }
        let who = a == me ? "You are on it" : displayName(a) + " is on it"
        guard let by = t.assignedBy, by != a else { return who }
        return who + " · assigned by " + (by == me ? "you" : displayName(by))
    }

    /// A to-do in one line, for its preview (CH-136): who is on it and whether it is started,
    /// paused or done.
    public func todoState(_ t: TodoTask, in groupId: String, now: Int = .now, working: Bool? = nil) -> String {
        if t.everybody { return everybodyWords(t, in: groupId) }
        guard let a = t.assignee else { return t.done ? "Done" : "Nobody on it yet" }
        if t.done { return "Done · " + (a == me ? "you" : displayName(a)) }
        let who = a == me ? "You are on it" : displayName(a) + " is on it"
        return who + (t.idle ? " · paused" : (working ?? t.isWorking(now: now)) ? " · started" : "")
    }

    // ---- drop box links -------------------------------------------------------------------------

    /// Live drop box links of a channel, newest first.
    public func dropLinks(_ groupId: String, now: Int) -> [DropLink] {
        var out = [DropLink]()
        for e in inGroup(groupId) {
            let d = e.tag("d") ?? ""
            guard e.kind == 30078, d.hasPrefix("drop:") else { continue }
            if deletedSet.contains(e.id) || deletedSet.contains("30078:\(e.pubkey):\(d)") { continue }
            let expires = Int(Double(e.tag("expiration") ?? "") ?? 0)
            guard expires > now else { continue }
            out.append(DropLink(token: String(d.dropFirst(5)), groupId: groupId, expires: expires, login: e.hasTag("login"), author: e.pubkey, ev: e))
        }
        return out.sorted { $0.ev.createdAt > $1.ev.createdAt }
    }

    public func dropURL(_ token: String) -> String { "https://\(ctx.domain)/drop/\(token)" }

    // ---- member labels and the Members tab -----------------------------------------------------

    /// NIP-32 labels per member in a channel (one kind 1985 per member, latest wins).
    public func memberLabels(_ groupId: String) -> [String: [String]] {
        var latest = [String: NostrEvent]()
        for e in inGroupSorted(groupId) where e.kind == 1985 && e.tag("L") == Derive.labelNS {
            if let p = e.tag("p"), !p.isEmpty { latest[p] = e }
        }
        return latest.mapValues { e in e.tags.filter { $0.count >= 3 && $0[0] == "l" && $0[2] == Derive.labelNS }.map { $0[1] } }
    }

    /// Everyone to list in a channel's Members tab.
    public func memberRows(_ groupId: String) -> [MemberRow] {
        let g = group(groupId)
        let labels = memberLabels(groupId)
        var keys = Array(g?.members ?? []).sorted()
        var keySet = Set(keys)
        for k in labels.keys.sorted() where !keySet.contains(k) && !(g?.reading.contains(k) ?? false) {
            keys.append(k)
            keySet.insert(k)
        }
        if g?.isPod != true, !keySet.contains(me) { keys.append(me) }
        var invited = [String: GuestJoin]()
        for j in guestJoins(groupId) where !j.member { invited[j.pubkey] = j }
        return keys.filter { !$0.isEmpty }.map { pk -> (row: MemberRow, lower: String) in
            let name = displayName(pk)
            let row = MemberRow(pubkey: pk, name: name, place: extras[pk]?.place, guest: invited[pk], labels: labels[pk] ?? [], isAdmin: g?.admins.contains(pk) ?? false)
            return (row, name.lowercased())
        }.sorted { a, b in
            if a.row.isAdmin != b.row.isAdmin { return a.row.isAdmin }
            return a.lower < b.lower
        }.map(\.row)
    }

    // ---- people: tags and places (SPEC 19.5) ----------------------------------------------------

    public lazy var extras: [String: Extras] = {
        var out = [String: Extras]()
        for e in ofKind(30078) where e.hasTag("d", Derive.profileD) {
            if let prev = out[e.pubkey], prev.at >= e.createdAt { continue }
            if let x = People.parseExtras(e.content, at: e.createdAt) { out[e.pubkey] = x }
        }
        return out
    }()

    /// My latest `belfry:profile` content as written (newest created_at, my key): what a save keeps.
    public var myExtrasContent: String? {
        ofKind(30078).filter { $0.pubkey == ctx.me && $0.hasTag("d", Derive.profileD) }.max { $0.createdAt < $1.createdAt }?.content
    }

    /// Tags any member uses, most used first (ties alphabetical): the suggestions when you add yours.
    public lazy var allTags: [(tag: String, count: Int)] = {
        var n = [String: Int]()
        for x in extras.values { for t in x.tags { n[t, default: 0] += 1 } }
        return n.map { (tag: $0.key, count: $0.value) }.sorted { $0.count != $1.count ? $0.count > $1.count : $0.tag < $1.tag }
    }()

    // ---- search (SPEC 14) -----------------------------------------------------------------------

    /// Every word must appear (accents and case folded) in the text, the author's name or a file name.
    public func search(_ query: String, channel: String? = nil, limit: Int = 200) -> [SearchHit] {
        let words = fold(query).split(whereSeparator: { $0.isWhitespace }).map(String.init)
        if words.isEmpty { return [] }
        // archived groups stay searchable (SPEC 19.30)
        let scope = channel.map { [$0] } ?? groupIndex.all.map(\.id)
        var out = [SearchHit]()
        for gid in scope {
            // CH-96: an e-mail kept out of the channel is not found there either
            let hidden = hiddenMailIds(gid)
            for m in messages(gid) where !hidden.contains(m.id) {
                let hay = fold("\(m.text) \(displayName(m.pubkey)) \(m.media.map { $0.name ?? "" }.joined(separator: " "))")
                if words.allSatisfy({ hay.contains($0) }) { out.append(SearchHit(m: m, groupId: gid)) }
            }
        }
        return Array(out.sorted { $0.m.at > $1.m.at }.prefix(limit))
    }
}

// ---- small JS-like helpers ----------------------------------------------------------------------

public extension String {
    /// The first N UTF-16 units (JavaScript's slice(0, n)).
    func sliceUnits(_ n: Int) -> String {
        if utf16.count <= n { return self }
        return String(decoding: Array(utf16.prefix(n)), as: UTF16.self)
    }

    /// JavaScript's trim().
    func jsTrim() -> String { trimmingCharacters(in: .whitespacesAndNewlines) }

    func jsTrimStart() -> String {
        var s = Substring(self)
        while let c = s.first, c.isWhitespace { s = s.dropFirst() }
        return String(s)
    }
}

/// JavaScript truthiness of a JSON value.
public func jsTruthy(_ v: Any?) -> Bool {
    switch v {
    case nil: return false
    case is NSNull: return false
    case let b as Bool: return b
    case let n as NSNumber: return n.doubleValue != 0
    case let s as String: return !s.isEmpty
    default: return true
    }
}
