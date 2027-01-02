import BelfryCore
import Foundation
import SwiftUI
import UIKit
import UserNotifications

// The app's state: the session (Keychain), the sync engine and direct messages, and a cached
// Derive over the event log that views read. Every user action goes through here into the outbox.

struct StoredSession: Codable, Equatable {
    var domain: String
    var bunkerURL: String?
    var clientSecret: String // hex, this device's key for the bunker
    var pubkey: String?
    var demo: Bool = false
    /// Guest mode (SPEC 19.26): this session opened a guest link and reads until it joins.
    var reading: Bool? = nil
    /// The channel the guest link opened.
    var guestChannel: String? = nil
    /// The link was a belfry member link (SPEC 19.43): joining makes this key a member.
    var memberLink: MemberLinkInfo? = nil
    /// The topic this guest reached through a printed card (docs/cards.md §3): while reading
    /// they may post a plain message with photos there.
    var cardTopic: String? = nil
}

@MainActor
final class AppModel: ObservableObject {
    enum Phase: Equatable { case signedOut, ready }

    @Published var phase: Phase = .signedOut
    @Published var version = 0 { didSet { LoopWatch.tick("model.version") } }
    /// Who types where (SPEC 19.66): its own object, so a typing event redraws only its lines.
    let typing = TypingCenter()
    /// When each send began to wait with nothing working on it (UI-66).
    let sendClock = SendClock()
    /// A guest link waiting to be used (kept through sign-in; only its domain and token).
    @Published var pendingInvite: PendingInvite? = (UserDefaults.standard.data(forKey: "belfry-invite")).flatMap { try? JSONDecoder().decode(PendingInvite.self, from: $0) } {
        didSet { UserDefaults.standard.set(pendingInvite.flatMap { try? JSONEncoder().encode($0) }, forKey: "belfry-invite") }
    }
    /// Someone's profile to show, from a face, a name or a mention anywhere.
    @Published var openProfile: String?
    /// A to-do to open on the main screen's stack (a to-do's link or box in a message).
    @Published var openTodo: TodoKey?
    /// The channel a guest link just brought me into (opened once).
    @Published var joinedChannel: String?
    /// Link previews built by the sender (SPEC 19.69).
    lazy var linkPreviews: LinkPreviewCenter = { let c = LinkPreviewCenter(); c.model = self; return c }()
    /// The preview tags of the message the composer is sending now (set just before its send).
    var outgoingPreview: (group: String, tags: [Tag])?
    /// A printed card scanned (https://chat.<domain>/g/<id>): only its domain and id are kept.
    @Published var pendingCard: PendingCard? = (UserDefaults.standard.data(forKey: "belfry-card")).flatMap { try? JSONDecoder().decode(PendingCard.self, from: $0) } {
        didSet { UserDefaults.standard.set(pendingCard.flatMap { try? JSONEncoder().encode($0) }, forKey: "belfry-card") }
    }
    /// The demo's cards claimed in this run (id → group).
    var demoCards = [String: String]()
    /// The guest links of the cards opened in this run (token → what the card started): an older
    /// belfry's join answer does not say `card`.
    var cardInvites = [String: CardKind]()
    /// The group or topic I just started from a card: its first open welcomes me (once).
    @Published var cardWelcome: String?
    /// A co-host link used by someone new: once their e-mail is proven, the link is used again.
    @Published var coHostToken: String?
    var demoFollows = [String: String]()
    /// Push notifications on this phone (AppModel+Push).
    @Published var pushState: PushState = .unknown
    /// A tapped notification to open (a channel at a message, or Messages).
    @Published var pushOpen: PushOpen?
    /// Something from outside the app is opened: a card of the plus over the screen goes (its words are kept).
    @Published var leavePlus = 0
    /// The message a private link names: its conversation scrolls to it once (CH-135).
    @Published var dmFocus: String?
    var demoNotifications = NotificationSettings()
    /// What is on screen (foreground notifications stay quiet for it).
    var visibleConversation: String?
    var visibleChannel: String?
    /// The channels Town's feed shows now (empty: it isn't on screen): their rows are prepared off
    /// the main thread too. Kept, not asked for: asking would build a snapshot on the main thread.
    var townFeedChannels: [String] = []
    var messagesOpen = false
    /// A thread to open in its channel (a tapped thread-reply notification).
    @Published var openThread: ThreadRoute?
    /// "Turn into a to-do" on a message whose text is over the limit: the New to-do form with it.
    @Published var todoDraft: TodoDraft?
    /// The channel a message link led to without finding its message ("This message isn't available").
    @Published var missingMessage: String?
    /// Its words: the relay said it isn't there, or nothing is known.
    var missingText = "This message isn’t available"
    /// What links point to and this phone does not hold (`findRef`): said missing by the relay, when; being asked.
    var refsMissing = [String: Date]()
    var refsAsked = [String: Task<RefFinder.Found, Never>]()
    /// Events read through the belfry's API, by link (a minute).
    var remoteEvents = [String: (at: Date, event: ApiEvent)]()
    /// Text to put in a channel's composer (an event's URL after making it from the channel's ＋).
    @Published var composerPrefill = [String: String]()
    /// A composer's text to put back, by its draft key (a conversation's send refused after it left the box).
    @Published var composerRestore = [String: String]()
    /// A person to @mention in a channel's composer (CH-86: Reply on an activity line).
    @Published var composerMention = [String: String]()
    @Published var config: BelfryConfig = .defaults(domain: "belfry.sh") {
        didSet {
            if config.branding != oldValue.branding { Theme.branding = config.branding }
            if config.outsideMessages != oldValue.outsideMessages { syncOutside() }
            // the belfry's stewards arrived or changed: what they may decide is worked out again
            // (a proposal's status counted only on the next event; the lead, 21 Dec)
            if config.admins != oldValue.admins { version += 1 }
        }
    }
    /// Outside people as the belfry described them (GET /outside-profile, POST /outside-lookup), by key.
    @Published var outsideProfiles = [String: OutsideProfile]()
    var outsideAsking = Set<String>()
    /// The belfry's roles and membership settings (docs/roles.md, docs/membership.md).
    @Published var roles = RolesInfo()
    var rolesAt: Date?
    @Published var membership = MembershipSettings()
    /// Requests waiting (Requests screen): people and agents asking to join the belfry.
    @Published var belfryRequests = [BelfryRequest]()
    @Published var agentRequests = [AgentRequest]()
    /// Requests decided on this device (UI-71): kept out of a refreshed list until the server
    /// lists them again with "failed": true.
    var decidedApplications = Set<Int>()
    /// UI-78: decisions shown at once and held 8 s for Undo before they go to the outbox (key → it).
    @Published var heldDecisions = [String: HeldDecision]()
    var holdTasks = [String: Task<Void, Never>]()
    /// UI-71: decisions the belfry refused for good (key → whether it was an accept): the row is back
    /// with a red mark ("Could not be accepted").
    @Published var refusedDecisions = [String: Bool]()
    /// UI-71: people I accepted here lately, in the list at once ("Accepted by you"), kept a day.
    @Published var acceptedHere = [AcceptedHere]()
    /// Who vouched for this request (its key): the sheet, shown by the screen around the list
    /// (a sheet inside a list row never showed)
    @Published var vouchersFor: JoinRequestKey?
    /// Until when a channel's feed must not move to its end by itself (a row was just swiped).
    var quietFeedUntil = Date.distantPast
    /// The notification settings as last read or set in this run: what a channel's bell draws from, so
    /// it changes the moment the sheet's choice does (Xavier, 2026-12-07).
    @Published var liveNotifications: NotificationSettings?
    var decidedAgentRequests = Set<Int>()
    var demoRequestsSeeded = false
    var requestsAt: Date?
    /// Photos full screen (a message's photos, swiped through).
    @Published var lightbox: Lightbox?
    /// UI-103: "Go to the message" from a channel's pushed screen (Files): the channel closes it.
    @Published var closePlaces = 0
    /// CH-128: the belfry's last word on a channel's e-mail (address, on, may_turn), by channel.
    @Published var mailSwitch = [String: MailAlias]()
    /// A group's page to show (its card in the parent channel): pushed on the main stack.
    @Published var openGroup: String?
    /// Groups the relay said it does not have (SPEC 19.30; stored as `groups-absent`).
    @Published var groupsAbsent = [String: Int]()
    /// When each group was last put to the relay (SPEC 19.30; memory only).
    var presenceAsked = [String: Int]()
    var presenceAt: Date?
    /// The drawer's search field (all channels).
    @Published var drawerQuery = ""
    /// When I last opened @Mentions (the badge counts the ones after).
    @Published var mentionsSeenAt = UserDefaults.standard.integer(forKey: AppModel.perAccount("belfry-mentions-seen"))
    /// The accounts on this device (SPEC 19.24, AppModel+Accounts).
    @Published var accounts = AccountList()
    /// The active account's slot: RootView is keyed on this so switching accounts resets all stacks.
    @Published var activeSlot: String = Keychain.slot
    /// "Add an account": the sign-in over the app; the open account stays until the new one is in.
    @Published var addingAccount = false
    /// A community's QR code: its Welcome, shown by the sign-in screen (signed out or adding an account).
    @Published var pendingWelcome: BelfryConfig?
    /// The bunker key of a session a sign-in made for an account that was already here: to be
    /// ended through that account (`revokeStraySession`). Kept across the switch to it.
    var straySession: String?
    /// End-to-end encrypted conversations: what their screens show (Sealed.swift; demo data only
    /// until the lead's contract).
    @Published var sealed = SealedState()
    /// Screens pushed over a place's root by a view's own destination (a thread, a channel's
    /// screen…): they are not in the place's path, and while one is up the drawer's edge strip
    /// must give way to the system's swipe back (`overRoot()`).
    @Published var pushedOverRoot = 0
    /// iPhone: the bottom bar's place (Navigation v2: Today · Calendar · Messages · Groups · Town).
    @Published var tab: AppTab = .home
    /// A channel's address as the belfry gives it (POST /mail-alias), kept per account: what the
    /// app shows and answers from. A channel not in here: the address worked out on the device.
    @Published var channelAddresses: [String: String] = (UserDefaults.standard.dictionary(forKey: AppModel.perAccount("belfry-channel-addresses")) as? [String: String]) ?? [:]
    /// CH-128: channels the belfry says are not reachable by e-mail (kept per account): their
    /// address and the e-mail reply are hidden.
    @Published var mailOffChannels: Set<String> = Set(UserDefaults.standard.stringArray(forKey: AppModel.perAccount("belfry-mail-off")) ?? [])
    /// How many members the belfry has, from its directory (the menu's header): the last answer,
    /// kept per account. Never the Townsquare's own list (members read it without being in it).
    @Published var directoryCount: Int?
    var directoryCountAt = Date.distantPast
    /// Members' list as kept on this account's device (kv `directory`), read once per engine.
    var directoryKept: (engine: ObjectIdentifier, list: [DirMember]?)?
    /// Pinned for me (kind 30078 d=belfry:pins, NIP-44 to myself; AppModel+Nav).
    @Published var myPins: [String] = []
    var pinsState: MyPinsState?
    var menuCache: (version: Int, outbox: Int, pins: [String], value: (pinned: [String], recent: [String]))?
    /// Channels opened in preview this session (the bar shows; "in your menu" when that changes).
    @Published var previewing = Set<String>()
    /// The Create sheet (the bar's ＋).
    @Published var showCreate = false
    /// The selected place's bar item tapped again: back to its root.
    @Published var tabReselected = 0
    /// The Town tab was tapped (Xavier 2026-11-19: it always brings you back to the belfry's main
    /// channel); `townTapOnTown`: it was the open tab already. `feedToEnd`: glide to the newest message.
    @Published var townTapped = 0
    var townTapOnTown = false
    @Published var feedToEnd = 0
    /// The accounts / belfries switcher (the belfry's name at the top of a place, ⇅ in the drawer).
    @Published var showAccounts = false
    /// An e-mail typed on the first screen: the belfry's Log in takes it and asks the code at once.
    var wayInPrefill: String?
    /// A member invitation was just confirmed: the name and username are asked, once.
    @Published var nameAsked: NameAsked?
    /// A login link ("Link your phone") whose code is on its way.
    @Published var loginLink: LoginLinkState?
    /// A line over the app for 3 s ("Signed in as …").
    @Published var toast: String?
    /// All communities at once (AllCommunities.swift): what the accounts that aren't open kept.
    @Published var others = [OtherPlace]()
    /// The places (AppTab) where the open community alone was picked; each keeps its own choice (UI-117).
    @Published var onePicked = Set(UserDefaults.standard.stringArray(forKey: AppModel.oneKey) ?? [])
    var keepTask: Task<Void, Never>?
    func showToast(_ text: String) {
        toast = text
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in if self?.toast == text { self?.toast = nil } }
    }
    /// The drawer's "Apply to join" while the relay doesn't let this key in.
    @Published var showAlmostIn = false
    /// A channel whose composer takes the keyboard when it appears (Create → Message).
    @Published var focusComposer: String?
    /// A guest's request to become a member as the belfry last told it (stored per account).
    @Published var applyState: ApplyStatus? = AppModel.loadStored(ApplyStatus.self, "belfry-apply-status")
    /// The charter for people who can't read its group (GET /charter), stored per account.
    @Published var publicCharter: [PublicAgreement] = AppModel.loadStored([PublicAgreement].self, "belfry-public-charter") ?? []
    /// The belfry's public events (GET /events?visibility=public) as the API gives them, stored.
    @Published var publicEventsRaw: Data? = UserDefaults.standard.data(forKey: AppModel.perAccount("belfry-public-events"))
    /// A new member's first minutes are on screen (Welcome → charter → name and photo).
    @Published var welcomeShown = false
    /// A screen to push on the place on screen (Home's tiles).
    @Published var pushRoute: PlaceRoute?
    /// The Add an agent sheet (own profile).
    @Published var showAddAgent = false
    /// "Full e-mail": the whole message on Blossom.
    @Published var fullMail: FullMailRef?
    /// The Create sheet's first row (Calendar: Event; Groups: Group; else Message).
    @Published var createFirst: CreateWhat = .message
    /// The channel open in Town (Create's "Where" starts there when Town is the place).
    var townChannel = generalId
    private var cachedMentions: (Int, Int, [NostrEvent])?
    var mentions: [NostrEvent] {
        let ev = engine?.outboxVersion ?? -1
        if let c = cachedMentions, c.0 == version, c.1 == ev { return c.2 }
        let m = derive.mentionsOfMe()
        cachedMentions = (version, ev, m)
        return m
    }
    var newMentions: Int { freshMentions.count }
    /// The mentions not seen yet, on any of my devices.
    var freshMentions: [NostrEvent] {
        let since = mentionsSeenAt
        guard let r = readSync?.state else { return mentions.prefix(99).filter { $0.createdAt > since } }
        let now = Int.now
        return mentions.prefix(99).filter { $0.createdAt > since && Derive.mentionIsNew(r, $0, now: now) }
    }

    /// The shared read state (SPEC 19.27), per session.
    var readSync: ReadSync?
    var readState: ReadState { readSync?.state ?? .empty }
    /// Receipts (docs/receipts.md): the pending write, active pass guard, the last write per group, the channel on screen.
    var receiptTimer: Task<Void, Never>?
    var receiptWriting = false
    var receiptDirty = false
    var receiptWrites = [String: Date]()
    var encNewsRunning = false
    var encNewsAgain = false
    var openChannelId: String?
    /// My settings across devices (§5): read receipts on by default.
    @Published var receiptSettings = MySettings() { didSet { dms?.receiptsOff = !receiptSettings.readReceipts; syncOutside() } }

    /// Unread top-level messages of a channel (the drawer's count).
    func unread(_ groupId: String) -> Int { readSync == nil ? 0 : derive.unreadIn(groupId, readState, now: Int.now) }

    /// A channel on screen at its newest message: read up to it; its notifications go away.
    func markChannelRead(_ groupId: String) {
        if openChannelId != groupId { openChannelId = groupId; watchReceipts() }
        guard let rs = readSync, let at = derive.channelMark(groupId) else { return }
        rs.mark("c", groupId, at)
    }

    func markThreadRead(_ groupId: String, _ rootId: String) {
        guard let rs = readSync, let at = derive.threadMark(groupId, rootId) else { return }
        rs.mark("t", rootId, at)
    }

    func markConversationRead(_ conv: String) {
        dms?.markRead(conv)
        if let at = dms?.thread(conv).last?.at { readSync?.mark("d", conv, at) }
    }

    /// A mark arrived (here or from another device): counts follow, delivered notifications of
    /// what is read now go away — only for this account/server (never another community's #general).
    func readChanged(_ r: ReadState) {
        version += 1
        receiptsChanged()
        let now = Int.now
        let mySlot = Keychain.slot
        let myDomain = config.domain.lowercased()
        let center = UNUserNotificationCenter.current()
        center.getDeliveredNotifications { list in
            var gone = [String]()
            for n in list {
                let info = n.request.content.userInfo
                if let s = info["account"] as? String, s != mySlot { continue }
                if let d = (info["domain"] as? String)?.lowercased(), d != myDomain { continue }
                let ch: String
                if let c = info["channel"] as? String, !c.isEmpty {
                    ch = c
                } else {
                    let tid = n.request.content.threadIdentifier
                    let raw = tid.split(separator: "|", maxSplits: 1).last.map(String.init) ?? tid
                    guard raw != "dm", raw != "belfry", !raw.isEmpty else { continue }
                    ch = raw
                }
                if Int(n.date.timeIntervalSince1970) <= r.readUpTo("c", ch, now: now) { gone.append(n.request.identifier) }
            }
            if !gone.isEmpty { center.removeDeliveredNotifications(withIdentifiers: gone) }
        }
    }

    func markMentionsSeen() {
        if let newest = mentions.first?.createdAt { readSync?.mark("m", "", newest) }
        mentionsSeenAt = Int.now
        UserDefaults.standard.set(mentionsSeenAt, forKey: AppModel.perAccount("belfry-mentions-seen"))
    }
    @Published var signInError: String?
    /// The native sign-in waiting for its code (SPEC 19.20): screen 2. Kept in the Keychain by
    /// `nativeFlow`, so it is back after the app was killed while the person read the e-mail.
    @Published var pendingCode: PendingCode?
    let nativeFlow = NativeSignInFlow(vault: KeychainVault())
    @Published var busy = false
    /// Guest mode (SPEC 19.26): reading only; the composer's place says so, with Join.
    @Published var guestReading = false
    /// The Join sheet (the guest bar's Join, or anything that writes while reading).
    @Published var joinAsked = false
    /// One loading screen from a guest link to its channel; nothing else is drawn meanwhile.
    @Published var opening: Opening?
    /// A guest link that can't be used: its own screen (fixed messages).
    @Published var inviteProblem: InviteProblem?
    /// "I have an account: sign in" on that screen: the sign-in first, the link after.
    @Published var inviteSignInFirst = false
    /// A belfry member link opened signed out, not used yet (SPEC 19.43): "You're invited to …"
    /// with Sign up / Log in, no channel behind it.
    @Published var memberInvite: MemberInvite?
    /// Sign up from a member invite is under way: the Join sheet opens as soon as the link is used.
    var signUpForMember = false
    /// The domain to suggest on the sign-in screen (after "Sign in instead").
    @Published var signInDomainHint: String?
    /// An event link opened signed out: checked, then the members screen (or the browser, or nothing).
    @Published var pendingEvent: PendingEvent?
    /// A fixed line on the sign-in screen after "Sign in instead" (no address to prefill).
    @Published var signInNote: String?
    var openingToken: String?

    private(set) var engine: SyncEngine?
    private(set) var dms: DirectMessages?
    /// Sealed conversations (docs/sealed.md): this device's keys and its account's roster. Only
    /// for a member's own session (never the demo, never a guest reading).
    private(set) var sealedEngine: SealedEngine?
    /// Format 3 (docs/encrypted.md): this device's encryption engine, once the session's key is known.
    var encEngine: EncEngine?
    /// The secret of the login link being used to sign in (`#l=`), until the session opens.
    var pendingLinkSecret: String?
    var sealedTimer: Timer?
    var sealedStore: OwnedKeyStore?
    var sealedSaveToldOnce = false
    /// The names of devices that started my account fresh elsewhere, from the session list.
    var freshDeviceNames = [String: String]()
    /// My sessions as the belfry last listed them: the one source of every list of my devices
    /// (UI-67). Kept for the next launch (kv `my-sessions`), read again when a list opens.
    @Published var mySessions: [SessionInfo]?
    /// My sign-ins on the community's website, for the same lists (kv `my-websites`).
    @Published var myWebsites: [WebsiteSignIn] = []
    /// Every key the belfry ever named as one of them (kv `my-website-keys`): no card, no Share (ENC-112).
    var websiteKeys = Set<String>()
    var websitesRead: [WebsiteSignIn] = []
    /// Keys new on my list: how often their name was asked for, and those an answer came for.
    var nameAsks = [String: (n: Int, at: Date)]()
    var nameAnswered = Set<String>()
    /// Mail client access as the belfry last said (SPEC 19.78; kv `imap-status`, nothing secret in
    /// it): Me's row, the Mail client screen and Devices draw from it at once.
    @Published var mailClient: MailClientStatus?
    /// EV-94: the application threads and hosts' groups this device knows (id → record; kv `appgroups`).
    var appGroups: [String: AppGroup] = [:]
    var appGroupsAt: Date?
    var appGroupsAsked: [String: Date] = [:]
    var freshNameAsked = Set<String>()
    /// The session names of my head's devices, while this device waits to be allowed.
    var unlockerNames = [String]()
    func adoptSealed(_ se: SealedEngine) { sealedEngine = se }
    private(set) var session: StoredSession?
    /// (model version, the engine's outbox version, snapshot): the outbox's too, so a screen opened
    /// right after my own action (a group I just made, a saved setting) sees it in the same frame
    /// (the model's own bump is debounced; incoming events only bump the model).
    private var cachedDerive: (Int, Int, Derive)?
    /// The engine, its data version and the time of `cachedDerive`.
    private var deriveKey: (engine: SyncEngine?, data: Int, at: Date)?
    private let line = SnapshotLine()
    private var cachedGroups: (Int, Int, [BelfryCore.Group])?
    private var cachedProfiles: (Int, Int, [String: Profile])?
    var mailNamesCache: (version: Int, outbox: Int, map: [String: String])?
    var channelCountsCache: (version: Int, outbox: Int, map: [String: ChannelCounts])?
    var receiptPeopleCache: (version: Int, outbox: Int, map: [String: (people: [String], count: Int)])?
    var myGroupsCache: (version: Int, outbox: Int, list: [Channel])?
    /// CH-109: to-dos on their way to another place (old id → the new place), until the old
    /// place's "moved" is out; in memory only (the outbox itself survives a restart).
    var movingTodos = [String: String]()
    var myTodosCache: (version: Int, outbox: Int, day: Int, value: (onMe: [TodoRef], open: [TodoRef], doneToday: [TodoRef]))?
    var guestUntilCache: (version: Int, outbox: Int, date: Date?)?
    var whoisAnsweredCache: (engine: ObjectIdentifier, set: Set<String>)?
    var settingsSeenCache: (engine: ObjectIdentifier, id: String?)?
    private var seenSentHere = [String: Int]()
    /// `_groups@<domain>`: posts e-mail cards, answers sent as the channel, guest joins.
    @Published var groupsKey: String?
    /// What the register says people are (`POST /whois`), this session.
    @Published var kinds = [String: String]()
    /// The belfry's last answer about me, asked because I am taken for a guest here, left me out.
    var leftOut = false
    /// The belfry said who I am here since this account was opened (its last word is kept in `kinds`).
    var roleAnswered = false
    /// Guests' tags, as the belfry's register gave them with /whois (a guest edits them on the website).
    @Published var guestTags = [String: [String]]()
    private var whoisAsked = Set<String>()
    /// UI-65: names I gave my agents in this session (the belfry's answer), shown until its own lists say so.
    var agentNames = [String: String]()
    /// SPEC 19.79: my agents' prompts as last read (kept per account in kv `agent-prompt:<pubkey>`).
    @Published var agentPrompts = [String: AgentPromptState]()
    /// Keys the register has answered for (kept per account): an encrypted send to a guest is never
    /// decided before (format 3, §25).
    var whoisAnswered: Set<String> {
        get {
            guard let engine else { return [] }
            let id = ObjectIdentifier(engine)
            if let c = whoisAnsweredCache, c.engine == id { return c.set }
            let set = engine.db.get("whois-answered", as: Set<String>.self) ?? []
            whoisAnsweredCache = (id, set)
            return set
        }
        set {
            if let engine { whoisAnsweredCache = (ObjectIdentifier(engine), newValue) }
            engine?.db.set("whois-answered", newValue)
        }
    }

    func mailSenderName(for address: String) -> String? {
        let ev = engine?.outboxVersion ?? -1
        if let c = mailNamesCache, c.version == version, c.outbox == ev { return c.map[address] }
        let map = dms?.mailSenderNames() ?? [:]
        mailNamesCache = (version, ev, map)
        return map[address]
    }

    func channelCounts(_ id: String) -> ChannelCounts {
        let ev = engine?.outboxVersion ?? -1
        if let c = channelCountsCache, c.version == version, c.outbox == ev {
            if let hit = c.map[id] { return hit }
            var map = c.map
            let v = ChannelCounts(self, id)
            map[id] = v
            channelCountsCache = (version, ev, map)
            return v
        }
        let v = ChannelCounts(self, id)
        channelCountsCache = (version, ev, [id: v])
        return v
    }
    private var configCheckedAt = Date.distantPast
    /// SRV-78: a reopen on moved relays, once per account per run (never reset with the session).
    private var relayMoves = RelayMoves()
    /// When belfry.json was last read successfully (a 304 counts): the format is fresh for 5 minutes.
    var configReadAt = Date.distantPast
    /// Format 3: when the removed check last ran, and what to say after a removal (encrypted/removed-device)
    var encRemovedCheckedAt = Date.distantPast
    /// When the accounts that are not open were last asked about (§16.6).
    var othersAskedAt = Date.distantPast
    /// The closed account being cleared (`dropClosed` keeps any other whose key is still here).
    var clearing: String?
    /// Accounts signed out elsewhere, put away (`ClosedPlace`). Their list is read once, before anything opens.
    @Published var closedPlaces: [ClosedPlace] = (UserDefaults.standard.data(forKey: "belfry-closed")).flatMap { try? JSONDecoder().decode([ClosedPlace].self, from: $0) } ?? [] {
        didSet { UserDefaults.standard.set(try? JSONEncoder().encode(closedPlaces), forKey: "belfry-closed") }
    }
    /// The one whose screen shows.
    @Published var closedShown: String? = UserDefaults.standard.string(forKey: "belfry-closed-shown") {
        didSet { UserDefaults.standard.set(closedShown, forKey: "belfry-closed-shown") }
    }
    /// "Log in" was tapped on the screen of an account signed out elsewhere.
    @Published var closedLogin = false
    /// After signing in again (encrypted/signed-out-unsent): messages that could not be sealed again,
    /// and those written before that go now.
    @Published var lostAnew = 0
    @Published var lateAnew = 0
    var encRemovedAsking = false
    var encRemovedTask: Task<Void, Never>?
    @Published var removedNotice: String?
    private var bump: DispatchWorkItem?
    /// Something arrived and the next snapshot has not been started yet, since when.
    private var dueSince: Date?
    var myRoleAskedAt = Date.distantPast
    var myRoleDue = false
    /// How often it is still asked by itself while the answer stays "guest" or none comes.
    var myRoleTries = 0
    /// This session was a guest's at some moment and nobody has said "member" yet: the lines on the relay
    /// may already read so (then `amGuest` is over), the word is the register's.
    var seenAsGuest = false
    /// The last snapshot took me for a guest.
    var linesSaidGuest = false
    let launch = LaunchOptions()

    static let redirectScheme = "sh.belfry.app"
    static let redirectURI = "sh.belfry.app://connect"

    private var watchChanges: Any?

    init() {
        // ENC-17: a session made here is named by the phone's model
        NativeSignIn.deviceModel = AppModel.deviceModel
        StoreSeed.close = { $0.closeAccount("", .belfry) }
        StoreSeed.schedule(self)
        #if targetEnvironment(simulator)
        PretendBelfry.schedule(self)
        #endif
        if LoopWatch.on { watchChanges = objectWillChange.sink { _ in LoopWatch.tick("model.objectWillChange") } }
        // screenshots and tests start clean: a card left from another launch never shows
        if launch.card == nil, launch.demo || launch.guest != nil || launch.signin != nil || ProcessInfo.processInfo.arguments.contains("-join") { pendingCard = nil }
        if let g = launch.guest {
            pendingInvite = nil
            if g == "opening" { opening = Opening(channel: "garden-3f2a", name: "Garden") } else { startDemo(reader: true) }
            if g == "join" || g == "code" { DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { self.joinAsked = true } }
        } else if let c = launch.card, !launch.demo {
            // a printed card scanned signed out (screenshots: `-card K7Q2MX`, `-card T9PC4H`, …)
            pendingInvite = nil
            pendingCard = PendingCard(domain: "demo.belfry.sh", id: c, confirm: launch.screen == "cardconfirmed" ? "demo-confirm-token" : nil)
        } else if ProcessInfo.processInfo.arguments.contains("-join") {
            pendingInvite = PendingInvite(domain: "demo.belfry.sh", token: "demoinvite0123456789abcd")
        } else if launch.demo {
            pendingInvite = nil
            startDemo()
            // `-demo -card <id>`: a printed card scanned while signed in
            pendingCard = nil
            if let c = launch.card { DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self.pendingCard = PendingCard(domain: AppModel.demoDomain, id: c) } }
        } else if launch.signin == "code" {
            pendingInvite = nil
            pendingCode = PendingCode(address: "maya@riverside.example", to: "m\u{2022}\u{2022}\u{2022}@example.org")
        } else if launch.signin == "members" {
            // a members-only event link opened signed out (board events/members-only-join)
            pendingInvite = nil
            pendingEvent = PendingEvent(domain: "riverside.example", link: "repair-cafe", answer: .membersOnly, community: .shot)
        } else if launch.signin != nil {
            // a screenshot of screen 1
            pendingInvite = nil
        } else if let s = restoreAccounts() {
            open(s)
            Task { await askOtherAccounts() }
        } else {
            Task { await askOtherAccounts() }
            pendingCode = nativeFlow.pending
            // a guest link kept from before: the loading screen at once
            if pendingCode == nil, let inv = pendingInvite { openInvite(inv) }
        }
    }

    // ---- reading -----------------------------------------------------------------------------------

    var me: String { engine?.me ?? "" }
    var isDemo: Bool { session?.demo ?? false }

    /// What the app knows besides the log, for a snapshot.
    private func worldContext() -> WorldContext {
        let pendingIds = Set((engine?.outboxItems() ?? []).filter { $0.signed == nil }.map(\.localId))
        var ctx = WorldContext(me: me, domain: config.domain, communityName: config.name, communityAdmins: Set(config.admins),
                               groupsKey: groupsKey, bridgeKey: dms?.bridge, groupsRelay: config.groupsRelay,
                               agents: config.agents, kinds: kinds, pending: pendingIds, groupsAbsent: groupsAbsent)
        ctx.belfryKey = isDemo ? Demo.signer("belfry").pubkey : config.belfryKey
        ctx.placeNames = true // #general reads Townsquare (SPEC 19.31)
        ctx.appGroups = appGroups // EV-94
        ctx.hideUnverifiedMail = true // CH-96: only in the channel's "Unverified senders"
        return ctx
    }

    /// The snapshot every screen reads. What arrives is worked out off the main thread
    /// (`prepareNext`); here only my own action (the outbox changed: shown in the same frame), or
    /// a changed context, builds one at once.
    var derive: Derive {
        let ev = engine?.outboxVersion ?? -1
        if let c = cachedDerive, c.0 == version, c.1 == ev { return c.2 }
        let data = engine?.dataVersion ?? -1
        let ctx = worldContext()
        // the same log and the same context (a read mark, a setting of this phone…): the same
        // snapshot. Not past ten minutes or midnight: some views are about today and now.
        // What arrived since never builds one here, on the main thread: this one is kept and the new
        // events come with the next (testABurstInTheApp). The log is ahead of the word that it changed
        // (`onChange` comes over the main queue), so a redraw in between asks for the next one itself.
        if let c = cachedDerive, let k = deriveKey, k.engine === engine, k.data == data || c.1 == ev, c.2.ctx == ctx,
           Date().timeIntervalSince(k.at) < 600, Calendar.current.isDate(k.at, inSameDayAs: Date()) {
            if k.data != data, !line.building, dueSince == nil { changed() }
            return install(c.2, ev: ev, data: k.data, at: k.at)
        }
        let d = Derive(events: engine?.snapshot() ?? [], context: ctx)
        // offline first: the channels nothing arrived in keep what the last snapshot worked out
        // (both sides counted after older copies of replaceable events were dropped: Derive.current)
        if let prev = cachedDerive?.2 { d.carryNew(from: prev) }
        return install(d, ev: ev, data: data, at: Date())
    }

    /// The data version `derive` was built from.
    var deriveData: Int { deriveKey?.data ?? -1 }

    @discardableResult private func install(_ d: Derive, ev: Int, data: Int, at: Date) -> Derive {
        cachedDerive = (version, ev, d)
        deriveKey = (engine, data, at)
        // format 3: the engine's view of the groups follows every snapshot
        updateGuestSession(d, data: data)
        if encEngine != nil { updateEncWorld(d, data: data) }
        // nothing is queued for an archived or deleted group (SPEC 19.30)
        engine?.setLocked(d.lockedGroups)
        return d
    }

    /// Something arrived: the next snapshot is built on another thread, from a frozen copy of this
    /// one, then the screens change once. One at a time; what arrives meanwhile makes one more.
    private func prepareNext() {
        guard let engine else { bumped(); return }
        let ev = engine.outboxVersion, data = engine.dataVersion, ctx = worldContext()
        let channels = townFeedChannels + [visibleChannel].compactMap { $0 }, pins = myPins
        // a frozen copy, and only when a job really starts
        let prev = line.building ? nil : cachedDerive.map { Derive(frozen: $0.2) }
        line.run({ Derive.prepared(events: engine.snapshot(), context: ctx, after: prev, channels: channels, pinsMine: pins) }, done: { [weak self] d in
            guard let self, self.engine === engine else { return }
            // still true now (nothing of mine was queued, the context is the same): used as it is;
            // else `derive` builds one the direct way. DATA is from before the snapshot was taken:
            // at worst it reads as changed once more.
            guard engine.outboxVersion == ev, self.worldContext() == ctx else { self.bumped(); return }
            self.version += 1
            self.install(d, ev: ev, data: data, at: Date())
            self.afterChange()
        }, again: { [weak self] in self?.changed() })
    }

    private func bumped() { version += 1; afterChange() }
    private func afterChange() { keepListsSoon(); refreshSealed(); pinsCheck(); settingsCheck(); receiptsChanged() }

    var groups: [BelfryCore.Group] {
        let ev = engine?.outboxVersion ?? -1
        if let c = cachedGroups, c.0 == version, c.1 == ev { return c.2 }
        let g = derive.groups()
        cachedGroups = (version, ev, g)
        return g
    }

    var profiles: [String: Profile] {
        let ev = engine?.outboxVersion ?? -1
        if let c = cachedProfiles, c.0 == version, c.1 == ev { return c.2 }
        let p = derive.profiles()
        cachedProfiles = (version, ev, p)
        return p
    }

    /// Any group that is there, archived ones too (`groups` has only the listed ones).
    func group(_ id: String) -> BelfryCore.Group? { derive.group(id) }
    func name(_ pk: String) -> String { agentNames[pk] ?? derive.displayName(pk, profiles) }
    func realName(_ pk: String) -> String { Derive.realName(pk, profiles) }
    func pending(_ id: String) -> OutboxItem? { engine?.pending(id) }
    var online: Bool { engine?.online ?? true }
    var access: AccessState { engine?.access ?? .unknown }
    var unreadDMs: Int { dms?.unreadTotal ?? 0 }

    private func changed() {
        // what keeps arriving puts the next snapshot off, but not for long
        if let s = dueSince, Date().timeIntervalSince(s) > 0.2 { return }
        if dueSince == nil { dueSince = Date() }
        bump?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.dueSince = nil; self?.prepareNext() }
        bump = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05, execute: w)
    }

    // ---- session -----------------------------------------------------------------------------------

    func signIn(domain raw: String, auth: WebAuth) async {
        let domain = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        signInError = nil
        guard Discovery.isDomain(domain) else { signInError = "Type your community's address, like belfry.sh."; return }
        busy = true
        defer { busy = false }
        let cfg = (try? await Discovery.fetch(domain: domain)) ?? .defaults(domain: domain)
        let flow = SignIn(config: cfg, redirectURI: AppModel.redirectURI)
        do {
            let callback = try await auth.start(url: flow.authorizeURL, scheme: AppModel.redirectScheme)
            let code = try flow.code(from: callback)
            let token = try await flow.exchange(code: code)
            guard BunkerURL(token.bunkerURL) != nil else { throw SignIn.Failure.refused }
            let s = StoredSession(domain: domain, bunkerURL: token.bunkerURL, clientSecret: Keys.generateSecret().hex, pubkey: token.pubkey)
            guard store(s, names: cfg.ownDomains) else { return }
            config = cfg
            open(s, config: cfg)
        } catch let f as SignIn.Failure {
            signInError = f.message
        } catch WebAuth.Cancelled.cancelled {
            signInError = SignIn.Failure.cancelled.message
        } catch {
            signInError = SignIn.Failure.unknown.message
        }
    }

    func open(_ s: StoredSession, config cfg: BelfryConfig? = nil) {
        if engine != nil { closeLive() } // another account was open (added or switched to)
        session = s
        activeSlot = s.demo ? "demo" : Keychain.slot
        mentionsSeenAt = UserDefaults.standard.integer(forKey: AppModel.perAccount("belfry-mentions-seen"))
        channelAddresses = s.demo ? [:] : (UserDefaults.standard.dictionary(forKey: AppModel.perAccount("belfry-channel-addresses")) as? [String: String]) ?? [:]
        hiddenPins = Set(UserDefaults.standard.stringArray(forKey: AppModel.perAccount("belfry-pins-hidden")) ?? [])
        directoryCount = s.demo ? nil : (UserDefaults.standard.object(forKey: AppModel.perAccount("belfry-directory-count")) as? Int)
        // this account's stored copies (offline first)
        applyState = s.demo ? nil : AppModel.loadStored(ApplyStatus.self, "belfry-apply-status")
        publicCharter = s.demo ? [] : AppModel.loadStored([PublicAgreement].self, "belfry-public-charter") ?? []
        publicEventsRaw = s.demo ? nil : UserDefaults.standard.data(forKey: AppModel.perAccount("belfry-public-events"))
        let db: Database
        if s.demo {
            db = (try? .memory())!
        } else {
            let file = AppModel.dbURL(s.domain, slot: Keychain.slot)
            AppModel.keepOutOfBackups()
            db = (try? Database(path: file.path)) ?? (try! .memory())
            AppModel.protect(file)
        }
        config = cfg ?? db.get("config", as: BelfryConfig.self) ?? .defaults(domain: s.domain)
        db.set("config", config)
        let signer: Signer
        #if targetEnvironment(simulator)
        let pretend = PretendBelfry.signer(s)
        #else
        let pretend: Signer? = nil
        #endif
        if s.demo {
            signer = try! LocalSigner(secretHex: s.clientSecret)
        } else if let pretend {
            signer = pretend
        } else if let b = s.bunkerURL.flatMap(BunkerURL.init), let secret = Data(hex: s.clientSecret),
                  let bs = try? BunkerSigner(bunker: b, clientSecret: secret, pubkey: s.pubkey ?? db.get("pubkey", as: String.self)) {
            signer = bs
        } else {
            signOut()
            return
        }
        let e = SyncEngine(config: config, db: db, signer: signer, localOnly: s.demo, attachmentsDir: AppModel.attachmentsDir)
        #if targetEnvironment(simulator)
        PretendBelfry.wire(e)
        #endif
        // UI tests: the demo with a belfry that does not answer (what was done must show anyway)
        let launchArgs = ProcessInfo.processInfo.arguments
        e.localHold = s.demo && launchArgs.contains("-holdsends")
        // `-holdsends 40`: for 40 seconds from the first thing held, then everything is accepted
        if let i = launchArgs.firstIndex(of: "-holdsends"), i + 1 < launchArgs.count, let n = TimeInterval(launchArgs[i + 1]) { e.localHoldSeconds = n }
        let d = DirectMessages(engine: e)
        // signed in again on what this account kept here: nothing sealed by the old device key is sent
        if !s.demo, let key = Data(hex: s.clientSecret), let device = try? Keys.publicKeyHex(secret: key) {
            if RemovedDevice.renew(db, device: device) {
                let n = d.sealAnew()
                db.set("anew-lost", n.lost); db.set("anew-late", n.late)
            }
            lostAnew = db.get("anew-lost", as: Int.self) ?? 0
            lateAnew = db.get("anew-late", as: Int.self) ?? 0
        }
        e.onChange = { [weak self] in DispatchQueue.main.async { self?.changed() } }
        e.onCallDone = { [weak self] call, _ in DispatchQueue.main.async { self?.callDone(call) } }
        d.onChange = { [weak self] in DispatchQueue.main.async { self?.changed() } }
        // read state across devices (SPEC 19.27): guests, guest mode and the demo keep it here
        let rs = ReadSync(engine: e, seedD: { d.readMarks })
        rs.shared = { [weak e] in !s.demo && s.reading != true && !(e?.guestMode.reading ?? false) }
        rs.onChange = { [weak self] r in DispatchQueue.main.async { self?.readChanged(r) } }
        d.readFloor = { [weak rs] conv in rs?.state.readUpTo("d", conv, now: Int.now) ?? 0 }
        readSync = rs
        let tc = typing
        if !s.demo, s.reading != true, let secret = Data(hex: s.clientSecret), let dev = try? Keys.publicKeyHex(secret: secret) {
            // the relay is asked for the sealed kinds from the first connection; the engine itself
            // starts once the account's key is known (`ensureSealed`)
            e.sealedDevice = dev
            // before the engine starts: no queued wrap leaves until the sealed engine can check it
            d.sealedExpected = true
        }
        // one unified handler so real signed-in members keep typing-clear AND sealed/enc updates
        e.onNewEvents = { [weak d, weak rs, weak self, weak e] list in
            // my own membership line: a guest may be a member now
            if let me = e?.me, list.contains(where: { [9000, 9001, 1985].contains($0.kind) && $0.hasTag("p", me) }) {
                let member = list.contains { Derive.saysMember($0, me) }
                Task { @MainActor in self?.askMyRole(nudged: member) }
            }
            if list.contains(where: { $0.kind == 1059 || $0.kind == 4 }) { Task { await d?.process() } }
            // a message landing ends its author's typing there (and in the group's threads)
            let said = list.filter { [9, 1111].contains($0.kind) }.compactMap { ev in ev.tag("h").map { (h: $0, author: ev.pubkey, root: ev.tags.first { $0.count >= 2 && $0[0] == "e" }?[1]) } }
            if !said.isEmpty {
                Task { @MainActor in
                    for x in said {
                        tc.message(place: Typing.place(group: x.h, root: nil), author: x.author)
                        if let r = x.root { tc.message(place: Typing.place(group: x.h, root: r), author: x.author) }
                    }
                }
            }
            rs?.offer(list)
            // (a reader who became a member while the app is open has one from then on)
            if let dev = e?.sealedDevice {
                if list.contains(where: { SealedEngine.concerns($0) || ($0.kind == 1059 && $0.hasTag("p", dev)) }) { Task { @MainActor in self?.sealedNews(list) } }
                // format 3: lists, keys, messages, packs, asks and answers
                if list.contains(where: { (Enc.list...Enc.answer).contains($0.kind) }) { Task { @MainActor in self?.encNews() } }
            }
        }
        e.onEOSE = { [weak rs, weak self, weak e] t in
            // online: who I am is asked now if the start could not
            Task { @MainActor in if let self, !self.roleAnswered { self.askMyRole(nudged: true) } }
            if t == .main {
                rs?.relayAnswered()
                if e?.sealedDevice != nil {
                    Task { @MainActor in
                        self?.sealedNews([])
                        self?.encNews()
                    }
                }
            }
            // the groups relay answered: does it still have the groups this device knows?
            if t == .groups {
                Task { @MainActor in
                    self?.releaseWayInKey()
                    await self?.checkGroups()
                    if e?.sealedDevice != nil { self?.encNews() }
                }
            }
        }
        e.onSent = { [weak d] item, ev in d?.outboxSent(item, event: ev) }
        typing.model = self
        e.onTyping = { ev in tc.receive(ev) }
        d.onMessage = { conv, author in Task { @MainActor in tc.message(place: Typing.place(conv: conv), author: author) } }
        e.onFailed = { [weak d, weak self] item in
            d?.outboxFailed(item)
            DispatchQueue.main.async { self?.decisionRefused(item) }
        }
        // a receipt opened in a people conversation (receipts.md §3): into the book the ticks read
        d.onReceipt = { [weak self, weak e] conv, author, r, at in
            if e?.receipts.take(conv: conv, author: author, receipt: r, at: at) == true { DispatchQueue.main.async { self?.changed() } }
        }
        d.onSend = { Push.markSent() }
        // MSG-94: a key from elsewhere is a direct message only for someone this belfry knows
        d.isKnown = { [weak self] pk in
            guard let self else { return nil }
            if await self.knowsHere(pk) { return true }
            do { return try await self.api.whois([pk])[pk] != nil } catch { return nil }
        }
        // SPEC 19.114: who is a guest, asked again before anything goes out unencrypted for their sake
        d.guestWord = GuestWord(ask: { [weak self, weak e] keys in
            guard let self, let e else { return nil }
            return await self.guestRoles(keys, e)
        })
        // guest mode: nothing is sent until joining; a refused write opens the Join sheet
        e.guestMode.reading = s.reading == true
        e.guestMode.cardTopic = s.cardTopic
        e.guestMode.onRefused = { [weak self] in DispatchQueue.main.async { self?.joinAsked = true } }
        guestReading = s.reading == true
        seenAsGuest = guestReading
        linesSaidGuest = false
        roleAnswered = false
        myRoleAskedAt = .distantPast; myRoleTries = 0
        if let ch = UserDefaults.standard.string(forKey: AppModel.openAfterSignInKey) {
            // signed in after guest mode said "this address has an account": the channel they read
            UserDefaults.standard.removeObject(forKey: AppModel.openAfterSignInKey)
            joinedChannel = ch
        }
        engine = e
        dms = d
        loadSettings()
        d.receiptsOff = !receiptSettings.readReceipts
        outsideProfiles = db.get("outside-profiles", as: [String: OutsideProfile].self) ?? [:]
        outsideAsking = []
        syncOutside()
        // offline first: the last copies at once (including groupsKey and pins), refreshed in the background
        groupsKey = s.demo ? nil : (config.groupsKeyHex ?? db.get("groups-key", as: String.self))
        roles = db.get("roles", as: RolesInfo.self) ?? RolesInfo()
        kinds = s.demo ? [:] : db.get("kinds", as: [String: String].self) ?? [:]
        guestTags = s.demo ? [:] : db.get("guest-tags", as: [String: [String]].self) ?? [:]
        groupsAbsent = db.get("groups-absent", as: [String: Int].self) ?? [:]
        presenceAt = nil
        membership = db.get("membership", as: MembershipSettings.self) ?? MembershipSettings()
        // UI-72: what waits for me is drawn from the last answer, a decision still queued kept out
        if !s.demo {
            let items = e.outboxItems()
            let hideA = Decisions.hidden(decided: [], items: items, path: Decisions.applications)
            let hideG = Decisions.hidden(decided: [], items: items, path: Decisions.agentRequests)
            belfryRequests = (db.get("requests", as: [BelfryRequest].self) ?? []).filter { $0.failed || !hideA.contains($0.id) }
            agentRequests = (db.get("agent-requests", as: [AgentRequest].self) ?? []).filter { $0.failed || !hideG.contains($0.id) }
            // Devices: the last list at once (it was stored and never read back), refreshed on open
            mySessions = db.get("my-sessions", as: [SessionInfo].self)
            myWebsites = db.get("my-websites", as: [WebsiteSignIn].self) ?? []
            websiteKeys = db.get("my-website-keys", as: Set<String>.self) ?? []
            mailClient = db.get(AppModel.mailClientKey, as: MailClientStatus.self)
            appGroups = db.get(AppModel.appGroupsKey, as: [String: AppGroup].self) ?? [:]
            appGroupsAt = nil; appGroupsAsked = [:]
        }
        pinsCheck()
        phase = .ready
        StartMarks.reached(.ready)
        if !s.demo {
            Task {
                if let bs = signer as? BunkerSigner, s.pubkey == nil, let pk = try? await bs.ensurePubkey() {
                    guard self.engine === e else { return }
                    db.set("pubkey", pk)
                }
                guard self.engine === e else { return }
                if let pk = s.pubkey ?? db.get("pubkey", as: String.self) { self.accountKnown(pk) }
                await self.revalidateConfig(force: true)
                guard self.engine === e else { return }
                // belfry.json `groups_key` first; `_groups@domain` for a belfry not yet updated
                if let k = self.config.groupsKeyHex {
                    db.set("groups-key", k)
                    self.groupsKey = k
                } else if let k = await Discovery.nip05(name: "_groups", domain: s.domain) {
                    guard self.engine === e else { return }
                    db.set("groups-key", k)
                    self.groupsKey = k
                }
                guard self.engine === e else { return }
                self.version += 1
                await self.askWhois()
                guard self.engine === e else { return }
                await d.loadBridge()
                guard self.engine === e else { return }
                await self.nameThisSession()
                guard self.engine === e else { return }
                self.updateAddress()
                self.describeAccount()
                await self.mergeDuplicateAccounts()
                guard self.engine === e else { return }
                await d.process()
                guard self.engine === e else { return }
                // files of direct messages that were not out when the app last stopped
                d.resumeFiles()
            }
        }
        // a store that never had a member's view (it was a guest's, or older than round 7): the
        // rest of the history once, from the start (SPEC 19.42); a guest's store waits for becameMember
        if !s.demo, s.reading != true, s.guestChannel == nil, kinds[e.me] != "guest" { e.catchUpOnceAsMember() }
        e.start()
        if !s.demo { watchRemoved(e) }
        updateAddress()
        Task { await self.checkPush() }
    }

    /// belfry.json again (ETag, no-cache; SPEC 19.15): at start, after an admin / agent change, and
    /// when a profile or members list opens (at most every 30 s unless FORCE).
    func revalidateConfig(force: Bool = false) async {
        guard let engine, !engine.localOnly else { return }
        if !force && Date().timeIntervalSince(configCheckedAt) < 30 { return }
        configCheckedAt = Date()
        let current = config
        do {
            if let fresh = try await Discovery.revalidate(domain: current.domain, etag: current.reading == BelfryConfig.reading ? current.etag : nil, current: current) {
                guard self.engine === engine else { return }
                engine.db.set("config", fresh)
                // SRV-78: other relays: the session again on them (same store, same outbox)
                if !fresh.sameRelays(engine.config), let s = session, relayMoves.mayReopen("\(Keychain.slot)|\(current.domain)") {
                    configReadAt = Date()
                    open(s, config: fresh)
                    return
                }
                config = fresh
                version += 1
                updateAddress()
                describeAccount()
                encEngine?.setConfigFormat(fresh.encryptedFormat)
            }
            if self.engine === engine {
                configReadAt = Date()
                engine.configRead = true
                if EncEngine.expected(db: engine.db, config: config) { engine.encExpected = true }
                encEngine?.formatRead(config.encryptedFormat, at: configReadAt)
                dms?.retryHeld() // messages that waited for this read
            }
        } catch {}
    }

    /// Ask the register who the people brought in by links or as agents are (once per session per
    /// key; KEYS again when a profile or members list opens).
    /// The answer, once taken in; nil: none.
    @discardableResult
    func askWhois(_ keys: [String]? = nil) async -> [String: String]? {
        guard let engine, !engine.localOnly else { return nil }
        let list = (keys ?? derive.guestJoinKeys + [me]).filter { keys != nil || !whoisAsked.contains($0) }
        guard !list.isEmpty else { return nil }
        whoisAsked.formUnion(list)
        guard let full = try? await api.whoisFull(list) else {
            if self.engine === engine { whoisAsked.subtract(list) }
            return nil
        }
        guard self.engine === engine else { return nil }
        do {
            whoisAnswered = whoisAnswered.union(list)
            let got = full.kinds
            if list.contains(me) { roleAnswered = true }
            let wasGuest = list.contains(me) && seenAsGuest
            // the answer is the whole truth for the keys asked: tags taken off go here too
            var t = guestTags
            for p in list { t[p] = full.tags[p] }
            if t != guestTags { guestTags = t; engine.db.set("guest-tags", t) }
            var k = kinds
            for p in list { k[p] = got[p] }
            // what I became through a member link stays until the register says otherwise
            if got[me] == nil, list.contains(me), kinds[me] == "member" { k[me] = "member" }
            kinds = k
            engine.db.set("kinds", k)
            version += 1
            // still holding a guest record while the register says member: drop it (SPEC 19.43)
            if let mine = got[me], mine == "member" || mine == "agent",
               session?.reading == true || session?.guestChannel != nil || session?.memberLink != nil || applyState != nil {
                becameMember()
            } else if wasGuest, got[me] == "member" {
                // a guest with an ordinary sign-in, no guest record to drop
                engine.catchUpFromStart()
                startAsMember()
            }
        }
        return full.kinds
    }

    /// The belfry's HTTP API, signed as me.
    var api: BelfryAPI {
        let trace = engine?.trace, e = engine
        return BelfryAPI(config: config, signer: engine?.signer, guestMode: engine?.guestMode, onFail: { trace?.note($0) }, open: { e?.isStopped != true })
    }

    /// My address here as it is shown and written: my name + "@" + the name this belfry goes by
    /// (belfry.json `domains.primary`), whatever name my profile's nip05 or this session still
    /// carries (Xavier, 2026-12-03: xavier@belfry.sh shown after the move to openbelfry.org).
    var myAddress: String? { derive.myAddress.map { config.shownAddress($0) } }

    func updateAddress() {
        guard let dms else { return }
        if let a = myAddress { dms.myAddress = a }
        else if isDemo { dms.myAddress = "you@\(config.domain)" }
    }

    /// Signs out of the open account only (its session, store, drafts, push key are forgotten) and
    /// opens the next one on the device; the sign-in screen only when none is left.
    func signOut() {
        engine?.stop()
        if let b = engine?.signer as? BunkerSigner { b.disconnect() }
        let slot = Keychain.slot
        let wasDemo = session?.demo ?? false
        if let s = session, !s.demo {
            let cfg = config
            Task.detached {
                var req = URLRequest(url: URL(string: cfg.revoke)!, timeoutInterval: 3)
                req.httpMethod = "POST"
                req.setValue("application/json", forHTTPHeaderField: "Content-Type")
                req.httpBody = try? JSONSerialization.data(withJSONObject: ["client_id": SignIn.clientId])
                _ = try? await URLSession.shared.data(for: req)
            }
            // the demo is not in the list and has no Keychain item: never clear the real account's
            Keychain.clear(slot: slot)
            // signing out wipes this device's letterbox keys (sealed.md 5.6); whatever the engine
            // still had under way saves and publishes nothing more
            sealedEngine?.wipe()
            KeychainSecret(slot: slot).delete()
        }
        nativeFlow.cancel()
        pendingCode = nil
        resetLive()
        var next: AccountEntry?
        if !wasDemo {
            next = accounts.remove(slot)
            saveAccounts()
            // after its engine and screens are gone: nothing writes there any more
            AppModel.emptyPlace(slot, strays: true)
            AppModel.forgetTraces(slot, last: accounts.accounts.isEmpty)
        } else {
            next = accounts.open
        }
        if let next, let s = Keychain.load(slot: next.slot) {
            Keychain.slot = next.slot
            open(s)
            return
        }
        // one signed out elsewhere waits here: its screen, not an empty sign-in
        if !wasDemo, let p = closedPlaces.first { showClosed(p); return }
        Keychain.slot = ""
        activeSlot = ""
        phase = .signedOut
        version += 1
    }

    /// Changes the open session and keeps it (the Keychain copy of the open slot).
    func updateSession(_ change: (inout StoredSession) -> Void) {
        guard var s = session else { return }
        change(&s)
        session = s
        if !s.demo { Keychain.save(s) }
    }

    /// Forgets what the open session held in memory (its engine, caches, guest state, per-account UI state).
    func resetLive() {
        receiptTimer?.cancel()
        receiptTimer = nil
        receiptWriting = false
        receiptDirty = false
        receiptWrites = [:]
        encNewsRunning = false
        encNewsAgain = false
        readSync?.flush()
        readSync = nil
        engine = nil
        dms = nil
        // an account switched away from: whatever its engine had under way saves and publishes nothing more
        sealedEngine?.close()
        sealedEngine = nil
        encEngine = nil
        sealedStore = nil
        sealedSaveToldOnce = false
        sealedTimer?.invalidate()
        sealedTimer = nil
        sealed = SealedState()
        session = nil
        cachedDerive = nil
        groupsKey = nil
        kinds = [:]
        guestTags = [:]
        whoisAsked = []
        cachedGroups = nil
        cachedProfiles = nil
        cachedMentions = nil
        mailNamesCache = nil
        channelCountsCache = nil
        receiptPeopleCache = nil
        myGroupsCache = nil
        myTodosCache = nil
        guestUntilCache = nil
        whoisAnsweredCache = nil
        leftOut = false
        roleAnswered = false
        settingsSeenCache = nil
        roles = RolesInfo()
        rolesAt = nil
        membership = MembershipSettings()
        belfryRequests = []
        agentRequests = []
        liveNotifications = nil
        decidedApplications = []
        decidedAgentRequests = []
        for t in holdTasks.values { t.cancel() }
        holdTasks = [:]
        heldDecisions = [:]
        refusedDecisions = [:]
        acceptedHere = []
        demoRequestsSeeded = false
        requestsAt = nil
        groupsAbsent = [:]
        presenceAsked = [:]
        presenceAt = nil
        channelAddresses = [:]
        directoryCount = nil
        directoryCountAt = .distantPast
        directoryKept = nil
        myPins = []
        pinsState = nil
        menuCache = nil
        previewing = []
        eventViewers = [:]
        attendeeLists = [:]
        eventCodeLists = [:]
        eventCodeDetails = [:]
        eventSales = [:]
        remoteEvents = [:]
        composerPrefill = [:]
        // a text put back waits as a draft of its own account too (`putBack`)
        composerRestore = [:]
        composerMention = [:]
        seenSentHere = [:]
        configCheckedAt = .distantPast
        configReadAt = .distantPast
        encRemovedCheckedAt = .distantPast
        lostAnew = 0; lateAnew = 0
        encRemovedAsking = false
        encRemovedTask?.cancel(); encRemovedTask = nil
        agentNames = [:]
        agentPrompts = [:]
        freshDeviceNames = [:]
        mySessions = nil
        myWebsites = []; websiteKeys = []; websitesRead = []
        nameAsks = [:]; nameAnswered = []
        mailClient = nil
        appGroups = [:]; appGroupsAt = nil; appGroupsAsked = [:]
        mailSwitch = [:]
        freshNameAsked = []
        unlockerNames = []
        drawerQuery = ""
        outgoingPreview = nil
        openChannelId = nil
        visibleChannel = nil
        visibleConversation = nil
        messagesOpen = false
        openProfile = nil
        openEvent = nil
        openEventTicket = nil
        openGroup = nil
        openTodo = nil
        dmFocus = nil
        openThread = nil
        fullMail = nil
        messageAuthor = nil
        showEvents = nil
        missingMessage = nil
        refsMissing = [:]
        refsAsked = [:]
        todoDraft = nil
        guestReading = false
        joinAsked = false
        version += 1
    }

    static var supportDir: URL {
        let u = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    /// The folder of the databases (and of files waiting to be sent) is never in a backup:
    /// whatever is created in it later (a write-ahead file) is excluded with it.
    static func keepOutOfBackups() {
        var dir = supportDir
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var v = URLResourceValues()
        v.isExcludedFromBackup = true
        try? dir.setResourceValues(v)
        // new files in it are unreadable until the phone was unlocked once after a restart
        try? FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: dir.path)
    }

    /// The database holds what was read (messages opened on this device): protected until the
    /// first unlock, file by file for the ones that exist already.
    static func protect(_ file: URL) {
        for suffix in ["", "-wal", "-shm"] where FileManager.default.fileExists(atPath: file.path + suffix) {
            try? FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: file.path + suffix)
        }
    }

    static func dbURL(_ domain: String, slot: String) -> URL { supportDir.appendingPathComponent(AccountList.dbName(domain: domain, slot: slot)) }

    static var attachmentsDir: URL {
        let u = supportDir.appendingPathComponent("attachments", isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    // ---- demo --------------------------------------------------------------------------------------

    /// READER: as someone who opened a guest link of #general (guest mode), not as Sam.
    func startDemo(reader: Bool = false) {
        Drafts.clearAll() // the demo starts empty (only offered signed out, where drafts are gone already)
        let s = StoredSession(domain: "demo.belfry.sh", bunkerURL: nil, clientSecret: (reader ? Demo.readerSecret : Demo.meSecret).hex, pubkey: nil, demo: true,
                              reading: reader ? true : nil, guestChannel: reader ? generalId : nil)
        var cfg = BelfryConfig.defaults(domain: "demo.belfry.sh")
        cfg.name = "Riverside Commons"
        cfg.reading = BelfryConfig.reading // as if read: who runs which agent is known
        // Sam administers the demo belfry (settings, roles, requests, the charter show); the reader is a guest
        // `-member`: the same demo as a plain member (no Belfry settings, no dragging)
        cfg.admins = launch.member ? [Demo.signer("ana").pubkey] : [(try! LocalSigner(secret: Demo.meSecret)).pubkey]
        // screenshots `members…`: the helper agent is Sam's own (it folds into Sam's row in Members)
        // `myprofile`: the agents list (UI-63) with its name, model and what it does
        if ["membersagents", "memberssearch", "myprofile", "profileqr", "profileqremail", "myagent", "agentrename"].contains(launch.screen ?? "") || launch.screen?.hasPrefix("agentprompt") == true {
            cfg.agentsMap = [Demo.signer("helper").pubkey: (try! LocalSigner(secret: Demo.meSecret)).pubkey]
        }
        // screenshot `agentlock`: the belfry runs the helper agent
        if launch.screen == "agentlock" {
            cfg.agentsRun = [Demo.signer("helper").pubkey]
            cfg.agentsRunModels = [Demo.signer("helper").pubkey: "Claude Haiku through OpenRouter"]
        }
        // screenshots `brand…`: a belfry with a dark brand colour (the colours it serves per appearance)
        if launch.screen?.hasPrefix("brand") == true {
            cfg.branding = Branding(primary: "#2b402e", secondary: "#ad6e21",
                                    colors: .init(light: .init(accent: "#2b402e", onAccent: "#ffffff"), dark: .init(accent: "#608f67", onAccent: "#111111")))
        }
        // boards branding/backdrop-*: the demo belfry's own backdrop (a valley drawn on the phone)
        if let s = launch.screen, s.hasPrefix("backdrop") {
            cfg.branding = Branding(backdrop: AppModel.demoBackdrop(screen: s, me: (try! LocalSigner(secret: Demo.meSecret)).pubkey))
        }
        // boards messages/outside-*: a belfry with outside messages, its key the demo's belfry
        let outsideShot = launch.screen?.hasPrefix("outside") == true
        if outsideShot { cfg.outsideMessages = true; cfg.belfryKey = Demo.signer("belfry").pubkey }
        // boards home/mail-client-*: the demo belfry has mail clients on (Me › Apps › Mail client)
        cfg.imap = MailClientConfig(host: "demo.belfry.sh")
        open(s, config: cfg)
        if launch.all { others = AppModel.demoOthers() }
        groupsKey = Demo.signer("groups").pubkey
        groupsAbsent = [Demo.deletedGroup: 0] // what the relay's answer would leave (SPEC 19.30)
        if reader { joinedChannel = generalId }
        if let e = engine, let d = dms {
            Task {
                await Demo.seed(engine: e, dms: d)
                if outsideShot {
                    self.outsideProfiles = Demo.outsideProfiles()
                    self.syncOutside()
                    Demo.seedOutside(dms: d, screen: self.launch.screen ?? "")
                }
                self.updateAddress()
                if !reader { self.sealed = Demo.sealed(me: e.me, dms: d, screen: self.launch.screen) }
                Demo.conflict(e, self.launch.screen ?? "")
                // SPEC 19.37: a settings change the relay refused (the mark by the channel's name)
                if self.launch.screen?.hasPrefix("settingsfailed") == true {
                    e.demoPut(OutboxItem(target: .groups, kind: 9002, content: "",
                                         tags: [["h", "garden-3f2a"], ["name", "Garden & orchard"], ["about", "Beds, seeds, fruit trees and the watering rota"], ["open"], SyncEngine.clientTag],
                                         createdAt: Int.now - 30, status: .failed, tries: 1, error: "restricted: not an admin of this group"))
                }
            }
        }
    }

    // ---- actions -----------------------------------------------------------------------------------

    func post(_ text: String, in group: String, attachments: [Attachment] = [], announce: Bool = false, topic: String? = nil) {
        let tags = derive.eventTagsFor(text, mainRelay: config.mainRelay)
        var d = Actions.postMessage(group, text: text, topic: topic, announce: announce, eventTags: tags)
        d.tags += takePreview(group)
        engine?.enqueue(d, attachments: attachments)
    }

    /// The composer's preview tags for GROUP, once.
    func takePreview(_ group: String) -> [Tag] {
        defer { outgoingPreview = nil }
        guard let o = outgoingPreview, o.group == group else { return [] }
        return o.tags
    }

    /// The admins' categories (SPEC 19.34): the same event, with `categories` and the flattened order.
    func setChannelLayout(_ cats: [ChannelCategory], extra: Set<String> = []) {
        let d = derive, was = d.channelOrderObject()
        // the channel-order writer keeps every key it doesn't set ("pinned", one-shape.md)
        engine?.enqueue(Actions.keepingOtherKeys(Actions.channelLayout(cats, previous: d.channelLayout(), known: Set(d.townChannels().map(\.id)).union(extra)), previous: was),
                        over: JSON.encode(was), by: d.communityAdmins.sorted())
    }

    /// A post in a threads-only channel: a bold title line and the details, with a `subject` tag
    /// (as the web's New thread, so the channel's page and the chat read it the same).
    func postThread(title: String, text: String, in group: String, attachments: [Attachment] = []) {
        let t = String(title.jsTrim().split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(140))
        guard !t.isEmpty else { return }
        let body = "**\(t)**" + (text.jsTrim().isEmpty ? "" : "\n\n" + text.jsTrim())
        var d = Actions.postMessage(group, text: body)
        d.tags.append(["subject", t])
        engine?.enqueue(d, attachments: attachments)
    }

    /// Edit my own message or thread reply (kind 1010; SPEC 19.1).
    func edit(_ m: Message, in group: String, text: String) {
        guard derive.canEdit(m) else { return }
        engine?.enqueue(Actions.editMessage(group, m, text: text))
    }

    func pin(_ m: Message, in group: String, _ on: Bool) {
        engine?.enqueue(Actions.pinMessage(group, messageId: m.id, pin: on))
    }

    /// "Turn into a to-do" (SPEC 19.11).
    func makeTodo(_ m: Message, in group: String) {
        guard derive.canMakeTodo(group, m) else { return }
        let text = derive.todoText(m)
        // too long for a to-do: the form opens with the whole text and says how far over it is
        if Actions.taskOver(text) > 0 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self.todoDraft = TodoDraft(group: group, text: text, from: m.id) }
            return
        }
        engine?.enqueue(Actions.addTask(group, title: text, from: m.id))
    }

    /// FOR: the person it goes on at once (the column's face picked, board todo-column/add-person).
    /// false: refused, nothing was made (a personal one says so by itself).
    @discardableResult
    func addTodo(_ title: String, in group: String, from: String? = nil, for who: String? = nil, files: [Attachment] = [], due: Int? = nil) -> Bool {
        let t = title.jsTrim()
        guard !t.isEmpty, Actions.taskOver(t) == 0 else { return false }
        if PersonalTodos.isPlace(group) {
            Task { await sendPersonal(PersonalTodos.create(title: t, me: me, at: dms?.personalAt(after: nil) ?? .now, due: due)) }
            return true
        }
        guard let id = engine?.enqueue(Actions.addTask(group, title: t, from: from, due: due), attachments: files), !id.isEmpty else { return false }
        // queued behind it, naming it by its local id: the outbox puts the signed id in when its turn comes
        if let who, !who.isEmpty {
            engine?.enqueue(Actions.assignTask(group, taskId: id, to: who, me: me))
        }
        return true
    }

    /// ACTION: claim | unclaim | done | undone | delete
    func todo(_ t: TodoTask, in group: String, _ action: String) {
        guard !readsOnly(group) else { return }
        if PersonalTodos.isPlace(group) {
            Task { await sendPersonal(PersonalTodos.action(t.id, action, me: me, at: dms?.personalAt(after: t.id) ?? .now)) }
            return
        }
        if let conv = AppModel.convOf(place: group) {
            Task { await convTodo(t.id, conv: conv, action) }
            return
        }
        engine?.enqueue(Actions.taskAction(group, taskId: t.id, action: action))
    }

    /// My personal to-dos (CH-102, encrypted.md §30): rumors in Notes to myself.
    var personalTodos: [TodoTask] { dms?.personalTodos() ?? [] }

    /// A personal to-do's step, into Notes to myself; refused: said in the toast line, nothing kept.
    /// true: kept, it goes out by itself.
    @discardableResult
    func sendPersonal(_ r: NostrEvent) async -> Bool {
        guard let dms else { return false }
        var kept = true
        do { try await dms.sendPersonal(r) } catch {
            kept = false
            personalError = (error as? EncEngine.Held)?.errorDescription ?? "Your to-do could not be saved. Try again."
        }
        objectWillChange.send()
        return kept
    }

    /// Who a to-do is on (SPEC 19.41): TO = me claims it; nil lets it go / unassigns it.
    /// I can read GROUP but not write in it: a closed one I'm not in (a link to a message or a
    /// to-do opens it for every member; "Ask to join" stands where the field would be).
    func readsOnly(_ group: String) -> Bool { derive.group(group).map { derive.readOnlyClosed($0) } ?? false }

    func assignTodo(_ t: TodoTask, in group: String, to: String?) {
        guard !readsOnly(group) else { return }
        if let conv = AppModel.convOf(place: group) { Task { await assignConvTodo(t, conv: conv, to: to) }; return }
        engine?.enqueue(Actions.assignTask(group, task: t, to: to, me: me))
    }

    /// Given to everybody of the place (CH-118); channels and groups only.
    func assignTodoEverybody(_ t: TodoTask, in group: String) {
        guard AppModel.convOf(place: group) == nil, !PersonalTodos.isPlace(group), !readsOnly(group) else { return }
        engine?.enqueue(Actions.assignEverybody(group, taskId: t.id))
    }

    func commentTodo(_ t: TodoTask, in group: String, text: String, attachments: [Attachment] = []) {
        guard !readsOnly(group) else { return }
        // as a kind 9 (CH-101): the a of a named event / proposal, the composer's preview (none in a private group)
        var d = Actions.commentTask(group, taskId: t.id, text: text, eventTags: derive.eventTagsFor(text.sliceUnits(2000), mainRelay: config.mainRelay))
        d.tags += takePreview(group)
        engine?.enqueue(d, attachments: attachments)
    }

    func createPod(name: String, about: String, parent: String, closed: Bool, prompt: String) -> String {
        let id = Actions.newPodId(name)
        for d in Actions.createPod(id: id, name: name, about: about, parent: parent, access: PodAccess(closed: closed, prompt: prompt)) { engine?.enqueue(d) }
        return id
    }

    /// New group (the form: Open / Closed / Private), under the main channel.
    func createGroup(name: String, about: String, access: GroupAccess) -> String {
        let id = Actions.newPodId(name)
        for d in Actions.createGroup(id: id, name: name, about: about, access: access) { engine?.enqueue(d) }
        return id
    }

    /// The people picked after the form: one 9000 each.
    func addPeople(_ pubkeys: [String], to id: String) {
        for d in Actions.addPeople(id, pubkeys) { engine?.enqueue(d) }
    }

    func editPod(_ id: String, name: String, about: String, closed: Bool, prompt: String) {
        editGroupMeta(id, name: name, about: about, closed: closed, prompt: prompt)
    }

    func createProposal(_ n: NewProposal, parent: String) -> String {
        let (id, drafts) = Actions.createProposal(n, parent: parent, me: me, groupsRelay: config.groupsRelay, mainRelay: config.mainRelay, now: .now)
        for d in drafts { engine?.enqueue(d) }
        return id
    }

    func reviseProposal(_ p: Proposal, title: String, summary: String, text: String, note: String) {
        for d in Actions.reviseProposal(p, title: title, summary: summary, text: text, note: note, groupsRelay: config.groupsRelay, mainRelay: config.mainRelay, now: .now) { engine?.enqueue(d) }
    }

    func vote(_ p: Proposal, _ option: String) {
        if let d = Actions.vote(p, option: option) { engine?.enqueue(d) }
    }

    func setStatus(_ p: Proposal, _ status: ProposalStatus) {
        for d in Actions.setProposalStatus(p, status) { engine?.enqueue(d) }
    }

    func apply(_ id: String, answer: String) { engine?.enqueue(Actions.join(id, answer: answer)) }
    func leave(_ id: String) { engine?.enqueue(Actions.leave(id)) }
    func admit(_ id: String, _ pk: String) { engine?.enqueue(Actions.admit(id, pubkey: pk)) }

    /// Accept or decline a request to a closed channel or group: my own 9000/9001 when the relay
    /// lets me, else POST /group-requests/decide queued through the outbox with an optimistic
    /// 9000/9001 display so the decision is immediate and offline-first. Nil = queued.
    func decideGroupRequest(_ g: Channel, _ pk: String, approve: Bool) async -> String? {
        guard let engine else { return "That did not work. Try again." }
        let display = approve ? Actions.admit(g.id, pubkey: pk) : Actions.decline(g.id, pubkey: pk)
        if engine.localOnly || derive.mayModerate(g) {
            engine.enqueue(display)
            return nil
        }
        engine.enqueueCall(HttpCall(url: config.apiBase + "/group-requests/decide",
                                    json: ["channel": g.id, "pubkey": pk, "action": approve ? "approve" : "decline"]),
                           display: display)
        return nil
    }

    func pinTopic(_ topic: String, in group: String, _ on: Bool) {
        engine?.enqueue(Actions.pinTopic(group, pinned: derive.pinnedTopics(group), topic: topic, pin: on))
    }

    func setMemberLabels(_ pk: String, in group: String, labels: [String]) {
        engine?.enqueue(Actions.setMemberLabels(group, pubkey: pk, labels: labels))
    }

    /// Drop a message that could not be sent (its outbox item).
    func discard(_ localId: String) { engine?.cancel(localId) }

    func assignCard(_ card: Message, in group: String, to assignee: String) {
        engine?.enqueue(Actions.assignCard(group, card: card.id, assignee: assignee))
    }

    /// CH-96 "Not spam": a steward lets an unverified sender's thread into the channel (outbox).
    func markNotSpam(_ t: InboxThread, in group: String) {
        guard let root = t.root else { return }
        engine?.enqueue(Actions.acceptMailSender(group, card: root.id))
        UINotificationFeedbackGenerator().notificationOccurred(.success)
    }

    func setCard(_ card: Message, in group: String, closed: Bool) {
        engine?.enqueue(Actions.setCardStatus(group, card: card.id, closed: closed))
    }

    /// Answer an inbox card by e-mail as the channel (after the 8 s undo). Fixed messages only.
    /// "Re: <the subject of the latest e-mail received>" (as mail programs do).
    static func replySubject(_ t: InboxThread) -> String {
        let base = MailThreads.baseSubject(t.lastIn?.subject)
        return "Re: " + (base.isEmpty ? (t.subject.isEmpty ? "(no subject)" : t.subject) : base)
    }

    /// "Kofi", or "Somebody" (never "You", never a key).
    func realNameOrKey(_ pk: String) -> String {
        let n = realName(pk)
        return n.isEmpty ? derive.nameless(pk) : n
    }

    /// Someone to write to (a NIP-17 conversation), from a message menu or a profile.
    @Published var messageAuthor: String?
    /// The last "Make this the website" answer (a fixed message), shown once.
    @Published var website: String?

    func publishWebsite(ref: String, message: String) async -> String {
        guard let engine, !engine.localOnly else { return "Demo mode publishes nothing." }
        do {
            try await api.publishWebsite(ref: ref, messageId: message)
            return "Published: it is the website now."
        } catch let e as ApiError {
            return e.message
        } catch {
            return BelfryAPI.generic
        }
    }

    /// Bring someone who is here already into a channel (SPEC 19.15): a guest becomes its guest
    /// (`/channel-guests`); a member gets a direct message with the link (in a closed group I
    /// administer they are let in first). Returns a fixed line saying what happened.
    func inviteHere(_ pk: String, to groupId: String) async -> String {
        let d = derive
        let g = d.group(groupId)
        if d.isGuest(pk) {
            if engine?.localOnly == true { return "Added as a guest (demo)." }
            do {
                let r = try await api.addChannelGuest(channel: groupId, pubkey: pk)
                if !r.member { return r.already ? "They're in already." : "Added as a guest." }
            } catch let e as ApiError {
                return e.message
            } catch {
                return BelfryAPI.generic
            }
        }
        var asked = false
        if let g, g.closed {
            if d.runsGroup(g) { engine?.enqueue(Actions.admit(groupId, pubkey: pk)) } else { asked = true }
        }
        guard let dms else { return "Not signed in." }
        do {
            try await dms.send(d.inviteText(groupId, asked: asked), in: MailThreads.nostrConv(author: pk, pTags: [], me: me))
            return asked ? "Sent: they can ask to join." : "Invited: they got a message with the link."
        } catch {
            return "The invite could not be sent. Try again."
        }
    }

    /// RSVP: a member's on the community relay, a guest's on the groups relay (SPEC 19.18).
    func rsvp(_ e: CalEvent, _ r: Rsvp) {
        let d = derive
        let ticket = e.isNew ? d.eventPeople(e).holders[me] : nil
        engine?.enqueue(EventActions.rsvp(e, r, me: me, ticketD: ticket, onGroups: e.remote || d.maybeGuest, eventPending: d.isPending(e.ev.id)))
    }

    /// Opens a channel's events list (All events of that channel), from the pull-down.
    @Published var showEvents: String?

    /// An event to show (its coordinate or link), from a card anywhere: pushed on the main stack.
    @Published var openEvent: String?
    /// Asked by an event's Lock Screen card (EventLive.swift): my ticket, or the recorder in its chat.
    @Published var eventAsk: EventAsk?
    /// The channel whose composer opens the recorder now (the card's microphone).
    @Published var recordIn: String?
    /// Picked under "Add…" in the menu under a bar: that place's composer opens it (MSG-117).
    @Published var addHere: AddAsk?
    var liveSyncWork: DispatchWorkItem?
    /// With `openEvent`: a ticket's code from a scanned / opened ticket link (never shown).
    var openEventTicket: String?
    /// What the belfry said about me per event (`viewer`), kept on the phone (SPEC 19.29).
    @Published var eventViewers = [String: EventViewer]()
    /// The belfry's word on a group I look at as a belfry steward from outside (`/group-powers`).
    @Published var groupPowers = [String: GroupPowers]()
    /// Events whose co-host invitation I accepted in this run (the banner reads "You're a co-host").
    @Published var cohostAccepted = Set<String>()
    /// My pending co-host invitations (GET /me/cohost-invites) and the account they belong to.
    @Published var cohostInvites = [CohostInviteItem]()
    /// A personal to-do that could not be saved (shown on My to-dos).
    @Published var personalError: String?
    var cohostInvitesOf = ""
    /// The check-in list per event (its d), from the last answer.
    @Published var attendeeLists = [String: AttendeeList]()
    /// An event's discount codes (its d) and each code's page (`<d>:<CODE>`), as the belfry last
    /// gave them; kept on the phone (docs/sales.md §18, SPEC 19.80, AppModel+Codes).
    @Published var eventCodeLists = [String: [EventCode]]()
    @Published var eventCodeDetails = [String: EventCodeDetail]()
    /// Per event (its d): the tickets this viewer can buy through the checkout and whether a code
    /// works, from `GET /events/<link>` (kv `event-sales:<d>`; members' events too, SPEC 19.80).
    @Published var eventSales = [String: EventSales]()
    /// Screenshots: the event screen's level / tab / sheet to show.
    var launchEventDone = false
    /// Screenshots: the codes screens' sheet / code / question, once (CodesUI).
    var launchCodesDone = false
    var launchCodeDeleteDone = false
    /// Screenshots: open the delete confirmation / the ＋ menu once.
    var demoShareFailed = false
    @Published var launchDelete = false
    @Published var launchAdd = false
    @Published var launchSettings = false
    @Published var launchMeetingForm = false
    @Published var launchEventForm = false

    // ---- pins I hid on this phone ("Got it, hide"; at most 200; SPEC 19.10) ---------------------

    @Published private(set) var hiddenPins: Set<String> = Set(UserDefaults.standard.stringArray(forKey: AppModel.perAccount("belfry-pins-hidden")) ?? [])

    func hidePin(_ id: String) {
        let key = AppModel.perAccount("belfry-pins-hidden")
        var list = UserDefaults.standard.stringArray(forKey: key) ?? []
        list.removeAll { $0 == id }
        list.append(id)
        list = Array(list.suffix(200))
        UserDefaults.standard.set(list, forKey: key)
        hiddenPins = Set(list)
    }

    func reply(_ text: String, in group: String, to root: Message, attachments: [Attachment] = []) {
        var d = Actions.postThreadReply(group, rootId: root.ev.id, rootPubkey: root.ev.pubkey, rootKind: root.ev.kind, text: text)
        d.tags += takePreview(group)
        engine?.enqueue(d, attachments: attachments)
    }

    func toggleReaction(_ emoji: String, on m: Message, in group: String) {
        guard let engine, !readsOnly(group) else { return }
        let mine = derive.reactions(group)[m.id]?.first { $0.emoji == emoji }?.mine
        if let mine {
            if engine.pending(mine) != nil { engine.cancel(mine); return }
            engine.enqueue(Actions.unreact(group, reactionId: mine))
        } else {
            EmojiUsage.used(emoji)
            engine.enqueue(Actions.react(group, messageId: m.ev.id, author: m.ev.pubkey, emoji: emoji, kind: m.ev.kind))
        }
    }

    func delete(_ m: Message, in group: String) {
        if let p = engine?.pending(m.id) { engine?.cancel(p.localId); return }
        if m.pubkey != me && derive.mayDeleteOthers(m, in: group) { deleteForEveryone(m, in: group); return }
        engine?.enqueue(Actions.deleteMessage(group, id: m.id))
    }

    /// A steward deletes someone else's message (docs/moderation.md): POST /message-delete through
    /// the outbox, shown gone at once (the belfry's 9005 follows); the demo keeps it on the phone.
    func deleteForEveryone(_ m: Message, in group: String) {
        guard let engine else { return }
        let display = Draft(kind: 9005, tags: [["h", group], ["e", m.id]])
        if engine.localOnly { engine.enqueue(display); return }
        _ = engine.enqueueCall(HttpCall(url: config.apiBase + "/message-delete", json: ["channel": group, "id": m.id]), display: display)
    }

    func retry(_ localId: String) { engine?.retry(localId) }

    func createChannel(name: String, about: String, category: String? = nil) -> String {
        let id = Actions.newChannelId(name)
        for d in Actions.createChannel(id: id, name: name, about: about) { engine?.enqueue(d) }
        // made with a category's ＋ by a belfry admin: the order event puts it at the end of that
        // category (queued after the channel's own events; an id not yet known is kept, not lost)
        if let category, derive.isCommunityAdmin {
            setChannelLayout(Categories.put(id, in: category, derive.channelCategories()), extra: [id])
        }
        return id
    }

    func editChannel(_ id: String, name: String, about: String, inbox: Bool?) {
        editGroupMeta(id, name: name, about: about)
        if let inbox, inbox != derive.isInbox(group(id)) { editChannelInbox(id, inbox) }
    }

    func join(_ id: String) { engine?.enqueue(Actions.join(id)) }
    func editChannelInbox(_ id: String, _ on: Bool) {
        let g = group(id), was = derive.inboxContent(g)
        engine?.enqueue(Actions.setInbox(id, on: on, was: was), over: was, by: g?.admins.sorted())
    }

    /// Public or members only (SPEC 19.38): the channel's web settings, never retroactive.
    func setVisibility(_ id: String, public pub: Bool) {
        guard let g = group(id), let d = Actions.setVisibility(g, public: pub, derive: derive, now: .now) else { return }
        engine?.enqueue(d, over: JSON.encode(derive.webContent(g)), by: derive.webAuthors(g), fills: ["slug"])
    }

    /// What can be posted in the channel: anything (nil), or one kind of post.
    /// The kinds of post a channel takes (its Settings' four switches).
    func setAccepts(_ id: String, _ takes: Set<String>) {
        guard let g = group(id), let d = Actions.setAccepts(g, takes: takes, derive: derive) else { return }
        engine?.enqueue(d, over: JSON.encode(derive.webContent(g)), by: derive.webAuthors(g), fills: ["on", "visibility", "slug"])
    }

    func setPosts(_ id: String, _ posts: String?) {
        guard let g = group(id), let d = Actions.setPosts(g, posts: posts, derive: derive) else { return }
        engine?.enqueue(d, over: JSON.encode(derive.webContent(g)), by: derive.webAuthors(g), fills: ["on", "visibility", "slug"])
    }

    /// Opening a channel tells it, at most every 6 hours.
    func markSeen(_ id: String) {
        if guestReading { return } // guest mode: reading leaves no trace
        if appGroupReadOnly(id) { return } // nothing is written there from this phone
        guard let g = group(id), !(g.type == .pod && g.closed && !g.members.contains(me)) else { return }
        let now = Int.now
        guard Actions.shouldMarkSeen(now: now, mySeen: derive.mySeen(id), lastSentHere: seenSentHere[id] ?? 0) else { return }
        seenSentHere[id] = now
        engine?.enqueue(Actions.seen(id))
    }

    func refresh() async {
        await engine?.refresh()
        await dms?.process()
    }

    func wake() {
        engine?.wake()
        // an account the belfry left out of its last answer: asked about again now (SPEC 19.114)
        if let w = dms?.guestWord, let e = engine { Task { if await w.askAgain() { e.flushSoon() } } }
        // removed while the app slept (§16.6): iOS keeps it for days without a new start
        Task { await checkEncRemoved(gap: 15); await askOtherAccounts() }
        askMyRole()
        if engine?.online == true {
            dms?.retryHeld()
            dms?.resumeFiles()
        }
    }

    private var bgTask: UIBackgroundTaskIdentifier = .invalid

    private func endBgTask() {
        guard bgTask != .invalid else { return }
        let id = bgTask
        bgTask = .invalid
        UIApplication.shared.endBackgroundTask(id)
    }

    /// Entering background: queue pending read state synchronously and ask iOS for brief
    /// background execution time so outbox items finish sending before suspension.
    func backgroundFlush() {
        keepLists()
        readSync?.flush()
        guard let engine, !engine.localOnly, engine.outboxItems().contains(where: { $0.status == .queued }) else { return }
        endBgTask()
        bgTask = UIApplication.shared.beginBackgroundTask(withName: "belfry-outbox-flush") { [weak self] in
            Task { @MainActor in self?.endBgTask() }
        }
        guard bgTask != .invalid else { return }
        Task { [weak self] in
            await engine.flush()
            await MainActor.run { self?.endBgTask() }
        }
    }

    // ---- attachments -------------------------------------------------------------------------------

    func saveAttachment(_ data: Data, name: String, mime: String, width: Int?, height: Int?) -> Attachment? {
        let file = Crypto.random(8).hex + "-" + name.replacingOccurrences(of: "/", with: "_")
        do { try data.write(to: AppModel.attachmentsDir.appendingPathComponent(file)) } catch { return nil }
        return Attachment(file: file, name: name, mime: mime, size: data.count, width: width, height: height)
    }
}

/// The emojis you use most come first.
enum EmojiUsage {
    static let key = "belfry-emoji-usage"
    static func used(_ e: String) {
        var u = UserDefaults.standard.dictionary(forKey: key) as? [String: Int] ?? [:]
        u[e, default: 0] += 1
        UserDefaults.standard.set(u, forKey: key)
    }
    static func top(_ n: Int = 6) -> [String] {
        let u = UserDefaults.standard.dictionary(forKey: key) as? [String: Int] ?? [:]
        var out = [String]()
        for e in u.sorted(by: { $0.value > $1.value }).map(\.key) + Actions.defaultEmojis where !out.contains(e) { out.append(e) }
        return Array(out.prefix(n))
    }
}

/// Launch arguments for tests and screenshots: -demo, -screen <name>.
struct LaunchOptions {
    let demo: Bool
    /// `-all`: the demo with two other communities.
    let all: Bool
    let screen: String?
    /// `-signin code` / `-signin older`: the sign-in screens with made-up state, for screenshots.
    let signin: String?
    /// `-guest opening|feed|join|code`: guest mode's screens in demo mode (SPEC 19.26).
    let guest: String?
    /// `-member`: the demo's Sam is not an admin of the belfry (the member's drawer).
    let member: Bool
    /// `-join member`: the demo invite is a belfry member link (SPEC 19.43).
    let joinMember: Bool
    /// `-card <id>`: a printed card scanned (the demo's cards, `AppModel+Cards`).
    let card: String?

    init() {
        let args = ProcessInfo.processInfo.arguments
        demo = args.contains("-demo")
        all = args.contains("-all")
        member = args.contains("-member")
        if let i = args.firstIndex(of: "-join"), i + 1 < args.count { joinMember = args[i + 1] == "member" } else { joinMember = false }
        if let i = args.firstIndex(of: "-screen"), i + 1 < args.count { screen = args[i + 1] } else { screen = nil }
        if let i = args.firstIndex(of: "-signin"), i + 1 < args.count { signin = args[i + 1] } else { signin = nil }
        if let i = args.firstIndex(of: "-guest"), i + 1 < args.count { guest = args[i + 1] } else { guest = nil }
        if let i = args.firstIndex(of: "-card"), i + 1 < args.count { card = args[i + 1] } else { card = nil }
    }
}

/// A to-do to finish in the form: the message's whole text, and the message it comes from.
struct TodoDraft: Identifiable, Hashable {
    let group: String
    let text: String
    let from: String
    var id: String { from }
}

extension AppModel {
    /// MSG-94: what this phone already knows of KEY: a member, agent or guest here (the register's
    /// word, the directory, a group's members, an agent of a member, a guest's join).
    @MainActor func knowsHere(_ pk: String) -> Bool {
        let d = derive
        if d.ctx.kinds[pk] != nil || d.agentOwner(pk) != nil || d.isGuest(pk) { return true }
        if storedDirectory?.contains(where: { $0.pubkey == pk || $0.agents.contains { $0.pubkey == pk } }) == true { return true }
        return d.groups().contains { $0.members.contains(pk) || $0.admins.contains(pk) }
    }
}
