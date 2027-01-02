import BelfryCore
import PhotosUI
import SwiftUI

// A channel: one shape's header (its name, then the icon row; tap: the
// pull-down, whose rows push the channel's screens), the feed (day
// separators, blocks per author, cards, reactions, inline threads, resurfaced threads, join
// lines, activity previews), the composer. Holding a message opens its menu (a Discord-style list).

struct ThreadRoute: Hashable { let group: String; let root: String; var reply = false; /** A reply to centre and flash (a message link). */ var focus: String? = nil }

extension ChannelView {
    /// CH-100: where a public channel or group is public, short ("riversidecommons.org/garden"):
    /// the belfry's primary name and the page's slug (the web's ChannelMenu, chat 1327039). Nil when
    /// it is members only or has no slug.
    static func publicAddress(_ model: AppModel, _ g: BelfryCore.Group?) -> String? {
        guard let g, model.derive.isPublic(g), let w = model.derive.webPage(g), !w.slug.isEmpty else { return nil }
        return (model.config.primary ?? model.config.domain) + "/" + w.slug
    }
}

struct ChannelView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.openChannel) private var openChannel
    let id: String
    var focus: String?
    /// Inside the event screen (its Chat tab): the feed and the composer only; the event screen
    /// has the header, the bar and the pull-down.
    var embedded = false
    /// Without its field: an event is written with the round plus.
    var field = true
    /// One topic only, with no way out of it here (an event's Updates).
    var only: String? = nil
    /// Pushed on the main stack (an archived group opened from its card or the Archived list):
    /// the back button instead of ☰.
    var pushed = false
    /// In Town: the chips over the feed (no button top left then).
    var townPick: ((String?) -> Void)? = nil
    @State private var plus: PlusStart?
    @State private var openThreads = Set<String>()
    @State private var pull: PullLevel = .closed
    /// A screen of the channel pushed from its pull-down (Members, To-dos, Settings…).
    @State private var place: ChannelPlace?
    @State private var invite = false
    /// The Notifications row's sheet (the one row that opens a sheet: the owner's Notif-C).
    @State private var notify = false
    @State private var settingsIssue = false
    @State private var clash: OutboxItem?
    /// Settings changes of this channel refused for good (SPEC 19.37).
    private var failedSettings: [OutboxItem] { model.failedSettings(id) }
    @State private var didLaunch = false
    @State private var pendingThreadLaunch = false
    @State private var pickedTopic: String?
    /// What is typed in an event's Updates is not a draft of its chat.
    private var draftKey: String { "c:" + id + (only.map { ":" + $0 } ?? "") }
    private var topic: String? {
        get { only ?? pickedTopic }
        nonmutating set { pickedTopic = newValue }
    }
    @State private var actionsFor: Message?
    @State private var editing: Message?
    @State private var flash: String?
    @State private var scrollTarget: String?
    @State private var pendingFocus: String?
    @State private var thread: ThreadRoute?
    @State private var podAsk = false
    @State private var proposeSite: Message?
    /// The feed shows its last rows: it stays there when its height changes (keyboard, header).
    /// Where the feed stands, written from layout callbacks. A reference, not view state: writing
    /// @State from onScrollGeometryChange / onGeometryChange re-rendered the feed while it was
    /// being laid out, and with the lazy rows' estimates and the keyboard that never settled
    /// (the event chat froze when its composer was focused, 2026-11-16).
    @State private var feedPos = FeedPosition()
    /// CH-85: the activity runs opened here; they fold again when the channel is left.
    @State private var openRuns = Set<String>()

    var body: some View {
        let _ = LoopWatch.tick("ChannelView " + (embedded ? "embedded" : id))
        let _ = model.version
        let d = model.derive
        let g = model.group(id)
        // activity lines (d): collapsed only in 0.8.0 (the lead): a tap opens the item
        let rows = d.feedRows(id, topic: topic, openThreads: openThreads, actions: true)
        let threads = d.threadsOf(id)
        let reactions = d.reactions(id)
        let todos = d.todosBySource(id)
        let pinnedIds = Set(d.pinned(id).map(\.id))
        // archived (SPEC 19.30): everything is readable, every write action is hidden
        let locked = d.isArchived(id)
        // UI-87: the community's own backdrop behind an empty channel, header and composer on glass
        let backdrop = rows.isEmpty && !embedded && topic == nil && model.config.backdrop.drawnHere
        ScrollViewReader { proxy in
            ScrollView {
                // an event's chat (embedded) is a plain stack: it is short, and a lazy stack's
                // estimated rows kept the main thread re-laying out the feed when the keyboard and
                // the event's header moved (samples of the freeze, 2026-11-16). (The meeting hang
                // seen with a plain stack came from view state written in layout callbacks, gone.)
                FeedStack(lazy: !embedded) {
                    // EV-96: an application's group / a hosts' group says why it exists, always, at its top
                    if AppGroups.isAppGroup(id), topic == nil { AppGroupContext(id: id) }
                    if rows.isEmpty, !AppGroups.isAppGroup(id) || topic != nil {
                        if (model.guestReading || locked) && topic == nil {
                            Text("No messages here yet.").foregroundStyle(.secondary).padding(32).frame(maxWidth: .infinity)
                        } else if topic == nil, let ev = model.derive.eventOfChat(id), !ev.meeting {
                            // an event's chat with nothing said yet: the short menu
                            EventQuickMenu(e: ev)
                        } else {
                            EmptyChannel(name: g?.named == true ? g!.name : BelfryCore.Group.neutral(id, capital: true), filtered: topic != nil, updates: only == Derive.announcement, onBackdrop: backdrop) { invite = true }
                        }
                    }
                    // CH-85: four or more similar activity lines in a row fold into one
                    ForEach(ActivityRuns.fold(rows)) { entry in
                      switch entry {
                      case .run(let run):
                        if run.newDay { DaySeparator(at: run.rows[0].item.at) }
                        ActivityRunView(run: run, group: id, openRuns: $openRuns).id(run.id)
                      case .row(let row):
                        if row.newDay { DaySeparator(at: row.item.at) }
                        switch row.item {
                        case .message(let m):
                            if let invited = model.derive.invitedLine(m.ev, in: id) {
                                // "‹host› invited ‹names›": a system line, when its author may invite
                                InvitedLine(by: m.ev.pubkey, people: invited, at: m.ev.createdAt).id(m.id)
                            } else {
                            MessageRow(m: m, group: id, first: row.first, reactions: reactions[m.id] ?? [], thread: threads[m.id],
                                       threadOpen: openThreads.contains(m.id), announce: row.announcement,
                                       todo: todos[m.id], pinned: pinnedIds.contains(m.id), openTopic: topic, flash: flash == m.id,
                                       onThread: { toggle(m.id) }, onOpenThread: { thread = ThreadRoute(group: id, root: m.id) },
                                       onReply: { thread = ThreadRoute(group: id, root: m.id, reply: true) },
                                       onHold: { hold(m) }, onTopic: { t in withAnimation { topic = t } })
                                .id(m.id)
                            if openThreads.contains(m.id) {
                                InlineThread(group: id, root: m, onOpen: { thread = ThreadRoute(group: id, root: m.id) },
                                             onHold: { hold($0) }) { toggle(m.id) }
                            }
                            }
                        case .join(let j):
                            JoinLine(join: j)
                        case .mailThread(let t):
                            // one row per e-mail thread (SPEC 19.33): it opens the thread
                            // swipes (Xavier, 2026-12-01): right Assign to me / Someone else…, left Close / Delete
                            MailFeedRow(t: t, group: id) { thread = ThreadRoute(group: id, root: t.id) }
                                .id("mail:" + t.id)
                        case .action(let a):
                            ActivityPreviewRow(a: a, group: id).id("do:" + a.id)
                        case .activity(let root, let last):
                            let key = "act:" + root.id
                            ThreadActivity(root: root, last: last, open: false, toggle: { thread = ThreadRoute(group: id, root: root.id) }, group: id, onHold: { hold(last) })
                            if openThreads.contains(key) {
                                InlineThread(group: id, root: root, onOpen: { thread = ThreadRoute(group: id, root: root.id) },
                                             onHold: { hold($0) }) { toggle(key) }
                            }
                        }
                      }
                    }
                    // inline writing bubble at the end of the feed (canvas msgf_writing-channel)
                    if !embedded {
                        TypingBubble(center: model.typing, place: Typing.place(group: id, root: nil), faces: true) { active in
                            if active && feedPos.atBottom { feedPos.toEnd(animated: true) }
                        }
                        .padding(.horizontal, 16)
                    }
                    // the end of the feed: the composer is a safe-area inset of this scroll view, so
                    // scrolling here with .bottom stops right above it (no padding: it showed as a gap)
                    Color.clear.frame(height: 1).id("bottom")
                }
                .padding(.vertical, 8)
                // the scroll view itself, for `FeedPosition.settleAtEnd`
                .background(ScrollViewFinder { feedPos.scrollView = $0 })
            }
            // the end at the first frame only: the size-change anchor fought the lazy rows'
            // estimates while the keyboard and the event's header moved (a feedback loop)
            .initialScrollAnchorBottom()
            .feedScroll(feedPos, proxy)
            .trackAtBottom(feedPos)
            .stickToEnd(feedPos) { focus == nil && scrollTarget == nil && pendingFocus == nil }
            // back to the end once a height change has settled (keyboard, the event's header), if
            // the feed showed its end; nothing here writes view state
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { _ in
                LoopWatch.tick("feedHeight")
                feedPos.holdOn()
                guard feedPos.atBottom && focus == nil && scrollTarget == nil else { return }
                feedPos.settle { feedPos.toEnd() }
            }
            .plusRoom(townPick != nil && AddHereItems.offered(model, id))
            .scrollDismissesKeyboard(.interactively)
            // focusing the composer shows the latest messages (iMessage)
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidShowNotification)) { _ in
                LoopWatch.mark("keyboardDidShow \(embedded ? "embedded" : id)")
                if focus == nil && scrollTarget == nil && model.visibleChannel == id { feedPos.toEnd(animated: true, mine: true) }
            }
            .refreshable { await model.refresh() }
            .onAppear {
                model.markSeen(id)
                model.markChannelRead(id)
                model.visibleChannel = id
                if g == nil { model.lookFor(id) }
                takeThread()
                if let focus {
                    pendingFocus = focus
                    tryJump(rows: rows, proxy)
                } else if !opened {
                    // UI-99: only when the channel opens. Back from a screen pushed over it (a place
                    // of the pull-down, a thread, a profile) the feed is where it was left.
                    toEnd(proxy)
                }
                opened = true
                applyLaunch()
                if pendingThreadLaunch { openBusiestThread(proxy) }
            }
            .onChange(of: focus) { _, next in
                guard let next else { return }
                // a message link opened from a thread here: the thread goes, the message shows
                thread = nil
                pendingFocus = next
                tryJump(rows: rows, proxy)
            }
            .onChange(of: rows.count) { old, new in
                if UIApplication.shared.applicationState == .active { model.markChannelRead(id) }
                if pendingFocus != nil {
                    tryJump(rows: rows, proxy)
                } else if new < old || Date() < model.quietFeedUntil {
                    // a row went (an e-mail thread deleted) or changed under a swipe: the feed stays
                    // where it is (Xavier, 2026-12-08)
                } else if focus == nil && scrollTarget == nil {
                    // a new message: glide to it; the first load (or many at once): jump and settle
                    // never under someone reading further up (they scrolled away from the end): the
                    // feed stays where they put it
                    if old > 0 && !feedPos.atBottom {
                    } else if old > 0 && new - old <= 3 { feedPos.toEnd(animated: true) } else { toEnd(proxy) }
                }
                if pendingThreadLaunch { openBusiestThread(proxy) }
            }
            .onChange(of: scrollTarget) { _, t in if let t { jump(to: t, proxy); scrollTarget = nil } }
            .onChange(of: model.feedToEnd) { _, _ in if model.visibleChannel == id, !embedded || !field { feedPos.toEnd(animated: true, mine: true) } }
            .onChange(of: model.openThread) { _, _ in takeThread() }
            .onChange(of: model.closePlaces) { _, _ in place = nil; closePull() }
            .onAppear {
                if let g, g.type == .channel, !embedded, !model.guestReading, !model.derive.amGuest, !model.inMenu(id) { model.previewing.insert(id) }
            }
            // the first open after starting it from a printed card: half pulled down, with the
            // welcome over the composer (canvas cards/claim-done)
            .task(id: model.cardWelcome) {
                guard model.cardWelcome == id, !embedded, pull == .closed else { return }
                try? await Task.sleep(nanoseconds: 700_000_000)
                if model.cardWelcome == id { withAnimation(.snappy(duration: 0.3)) { pull = .short } }
            }
            .onChange(of: model.version) { _, _ in
                model.previewCheck(id)
                if pendingFocus != nil { tryJump(rows: rows, proxy) }
            }
            .onChange(of: model.myPins) { _, _ in model.previewCheck(id) }
            .onDisappear { openRuns = []; if model.visibleChannel == id { model.visibleChannel = nil }; if model.missingMessage == id { model.missingMessage = nil } }
            .onUserScroll { if model.missingMessage == id { withAnimation { model.missingMessage = nil } } }
            .modifier(TownPlus(id: townPick == nil ? nil : id, open: $plus))
            .bottomBar {
                VStack(spacing: 0) {
                if model.guestReading, model.guestCardTopic == id, !embedded, !locked {
                    // a topic reached through a printed card: share at once, save the account after
                    GuestTopicComposer(group: id) { feedPos.toEnd(animated: true, mine: true) }
                } else if model.guestReading {
                    // guest mode: reading only; Join opens the sheet (SPEC 19.26)
                    GuestBar(group: id)
                } else if locked {
                    if !embedded { ArchivedFooter() }
                } else if model.appGroupReadOnly(id) {
                    // nothing is written from this phone here yet: no composer that would do nothing
                    if !embedded { AppGroupFooter(id: id) }
                } else {
                if model.cardWelcome == id { CardWelcome(group: id) }
                if model.unsavedGuest && d.messages(id).contains(where: { $0.pubkey == model.me }) {
                    SaveAccountCard(compact: true).padding(.horizontal).padding(.vertical, 8).background(.bar)
                }
                if let g, d.needsJoinBar(g) {
                    // not in it: Ask to join (or Join) where the composer would be, as on the
                    // boards, the web and Android (ce1146f2)
                    PodJoinBar(group: g, asked: g.applications.contains { $0.pubkey == model.me }) { podAsk = true }
                } else if let g, d.readOnlyClosed(g) {
                    EmptyView()
                } else if !field {
                    EmptyView()
                } else if townPick != nil, AddHereItems.offered(model, id) {
                    // the round plus writes (TownPlus)
                    if model.previewing.contains(id) { PreviewBar(label: model.derive.label(id)) }
                } else if only == Derive.announcement, !(g?.admins.contains(model.me) ?? false) {
                    // an event's Updates: its hosts write them (what is sent there carries the tag)
                    EmptyView()
                } else {
                    // which kinds of post the channel takes (its Settings' four switches; the rule
                    // shared with Android): Messages on = the composer; Messages off and Threads
                    // on = the composer stays and starts a thread; both off = a button per kind on
                    let takes = d.webPage(g)?.takes ?? Set(WebPage.kinds)
                    // Navigation v2 (nav2/channel-preview): a channel not in my menu
                    if model.previewing.contains(id) { PreviewBar(label: model.derive.label(id)) }
                    if takes.contains("message") {
                        Composer(group: id, placeholder: composerPlaceholder(g), canAnnounce: d.runsGroup(g), topic: topic, draftKey: draftKey) { text, attachments, announce in
                            model.post(text, in: id, attachments: attachments, announce: announce, topic: topic)
                            feedPos.toEnd(animated: true, mine: true)
                        }
                    } else if takes.contains("thread") {
                        Composer(group: id, placeholder: "Start a thread", topic: topic, draftKey: draftKey) { text, attachments, _ in
                            // the first line is the thread's title, the rest its text
                            let lines = text.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
                            model.postThread(title: lines.first ?? text, text: lines.count > 1 ? lines[1] : "", in: id, attachments: attachments)
                            feedPos.toEnd(animated: true, mine: true)
                        }
                    } else {
                        OnlyBar(id: id, kinds: ["event", "proposal"].filter(takes.contains), isPublic: d.isPublic(g))
                    }
                }
                }
                }
            }
            .topBar {
                if !embedded {
                VStack(spacing: 0) {
                    if let townPick { TownChips(on: id, pick: townPick) }
                    if locked { ArchivedBanner(id: id) }
                    // a message link whose message is deleted, unknown or not readable: until the feed is scrolled
                    if model.missingMessage == id { MissingMessageLine().onTapGesture { withAnimation { model.missingMessage = nil } } }
                    // one shape (2026-11-22): the counts live in the header's icon row and actions
                    // show as previews in the feed; the line stays only for a topic filter
                    if topic != nil, let line = d.attentionLine(id, now: .now, topic: topic, hiddenPins: model.hiddenPins) {
                        ChannelLineBar(id: id, line: line, open: { togglePull() }, showAll: { withAnimation { topic = nil } },
                                       review: { model.openGroup = id }, todos: { closePull(); place = .todos },
                                       pulled: pull != .closed, pull: { openPull() })
                        // a vote waiting comes first, the to-dos' line under it
                        if line.icon == .proposal, let todos = d.todoLine(id, now: .now) {
                            ChannelLineBar(id: id, line: todos, open: { togglePull() }, showAll: {}, review: {},
                                           todos: { closePull(); place = .todos }, pulled: pull != .closed, pull: { openPull() })
                        }
                    }
                    if model.offerPush && pull == .closed && !locked { PushOffer() }
                    if let g, g.isEvent, let e = d.eventOfGroup(id) {
                        Button { model.openEvent = e.coord } label: {
                            HStack(spacing: 8) {
                                Image(systemName: "calendar").foregroundStyle(Color.brand)
                                Text(e.title).font(.footnote.weight(.semibold)).lineLimit(1)
                                Text(d.lineDay(e.start, now: .now)).font(.footnote).foregroundStyle(.secondary)
                                Spacer()
                                Text("The event").font(.caption.weight(.semibold)).foregroundStyle(Color.brand)
                                Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.secondary)
                            }
                            .padding(.horizontal).padding(.vertical, 7)
                            .floatingBar()
                        }
                        .buttonStyle(.plain)
                    }
                }
                }
            }
        }
        // the pull-down: one surface with the navigation bar, over the line and the feed
        .overlay(alignment: .top) {
            if !embedded {
            PullDownPanel(id: id, level: $pull, topic: $pickedTopic,
                          // UI-99 (Xavier, 21 Dec): the menu stays open under the screen it pushed; back shows it again
                          openPlace: { p in hideKeyboard(); place = p },
                          showMessage: { mid in closePull(); scrollTarget = mid },
                          invite: { hideKeyboard(); invite = true })
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        // a decoration under everything (nothing is measured from it: CLAUDE.md's layout rules)
        .background { if backdrop { BackdropLayer().ignoresSafeArea() } }
        // Town opened with a channel picked: its bar as low as every place's
        .background { if townPick != nil { BarRoom() } }
        .toolbarBackground(backdrop ? .visible : .automatic, for: .navigationBar)
        .toolbar {
            // Town with a chip picked: Town's own bar stays as it is; what this channel has is behind …
            if townPick != nil {
                ToolbarItem(placement: .principal) {
                    PlaceHeader(title: "Town", id: "town-channel-title", buttons: 2, writing: Typing.place(group: id, root: nil))
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button { togglePull() } label: {
                        Image(systemName: pull == .closed ? "ellipsis" : "chevron.up")
                            .overlay(alignment: .topTrailing) { if !failedSettings.isEmpty { RefusedMark().font(.caption2).offset(x: 6, y: -6) } }
                    }
                    .accessibilityLabel(headerLabel)
                    .accessibilityHint("Shows more about this channel")
                    .accessibilityIdentifier("channel-header")
                }
                ToolbarItem(placement: .topBarTrailing) { AccountButton() }
            } else if !embedded {
            ToolbarItem(placement: .principal) {
                HStack(spacing: 6) {
                // one shape: the title, then the icon row (people, pinned, to-dos, files, events)
                // not a Button: the public address inside it is a link of its own (CH-100)
                SwiftUI.Group {
                    // everything from the left, the caret at the right end (Xavier, 2026-12-08)
                    HStack(spacing: 6) {
                    VStack(alignment: .leading, spacing: 1) {
                        HStack(spacing: 4) {
                            if let g, g.type != .channel { ChannelGlyph(group: g, size: 16) }
                            if g?.named == true { Text(titleText(g)).font(.headline).foregroundStyle(.primary).lineLimit(1) }
                            else { GroupTitle(group: g, id: id).font(.headline).foregroundStyle(.primary).lineLimit(1) }
                        }
                        if g != nil {
                            // who writes here, in place of the icon row (board messages/writing-channel)
                            WritingSwitch(center: model.typing, place: Typing.place(group: id, root: nil)) {
                                ChannelHeaderLine(id: id, group: g, line: OneHeader.gap(leading: 1, trailing: 0) - 24 - (failedSettings.isEmpty ? 0 : 30))
                            }
                        }
                    }
                    // the title and its line take their width first; the spacer only gets what is left
                    // (sharing it evenly gave the title ~88 pt: '#Repair c…')
                    .layoutPriority(1)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.down").font(.caption.weight(.bold)).foregroundStyle(.secondary)
                        .rotationEffect(.degrees(pull == .closed ? 0 : 180))
                    }
                    .contentShape(Rectangle())
                    .onTapGesture { togglePull() }
                }
                .frame(width: OneHeader.gap(leading: 1, trailing: 0) - (failedSettings.isEmpty ? 0 : 30), alignment: .leading)
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isButton)
                .accessibilityIdentifier("channel-header")
                .accessibilityLabel(headerLabel)
                .accessibilityHint("Shows more about this conversation")
                .accessibilityAction { togglePull() }
                .accessibilityAction(named: "Open the public page") {
                    if let page = ChannelView.publicAddress(model, g), let u = URL(string: "https://" + page) { UIApplication.shared.open(u) }
                }
                // a settings change refused for good (SPEC 19.37): tap for what failed
                if !failedSettings.isEmpty {
                    Button {
                        clash = failedSettings.first { $0.error == SyncEngine.changed }
                        settingsIssue = clash == nil
                    } label: {
                        Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.red).font(.body)
                    }
                    .accessibilityLabel("A change wasn't saved")
                    .accessibilityIdentifier("settings-failed")
                }
                }
            }
            if !pushed { ToolbarItem(placement: .topBarLeading) { AllChannelsButton() } }
            // nothing top right (UI-116): Search and Notifications are rows of the menu
            }
        }
        .alert("Not saved", isPresented: $settingsIssue) {
            Button("Try again") { model.retrySettings(id) }
            Button("Discard", role: .destructive) { model.discardSettings(id) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(failedSettings.map(SettingsQueue.message).first ?? "")
        }
        .sheet(item: $clash) { ConflictSheet(item: $0) }
        .navigationDestination(item: $thread) { r in
            ThreadView(group: r.group, rootId: r.root, focusReply: r.reply, focusId: r.focus).overRoot()
                // a link tapped in the thread (a message box, a channel) closes the thread first, then
                // opens it: pushed over a thread shown by this item, the chat never showed (Home,
                // Calendar, Groups: "Tapping on the preview of the message linked doesn't do
                // anything", Xavier 2026-12-09)
                .environment(\.openChannel) { gid, mid in
                    thread = nil
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { openChannel(gid, mid) }
                }
        }
        .navigationDestination(item: $place) { p in
            ChannelPlaceView(id: id, place: p, go: { g in back(to: g) }, filter: { t in place = nil; closePull(); withAnimation { topic = t } }).overRoot()
        }
        .environment(\.messageMenu, MessageMenuHandlers(
            reply: { m in thread = ThreadRoute(group: id, root: Derive.rootOf(m.ev) ?? m.id, reply: true) },
            openThread: { m in thread = ThreadRoute(group: id, root: Derive.rootOf(m.ev) ?? m.id) },
            edit: { m in editing = m },
            sheet: { m, delete in model.launchDelete = delete; actionsFor = m },
            proposeSite: { m in hideKeyboard(); proposeSite = m }))
        .sheet(item: $proposeSite) { m in
            if let ref = MessageActions.nsiteRef(m.text) {
                CreateSheet(kind: .proposal, parent: model.group("website") != nil ? "website" : id, website: (ref, model.name(m.ev.pubkey)))
            }
        }
        // no keyboard over a sheet
        .onChange(of: place != nil || invite || podAsk || actionsFor != nil || editing != nil) { _, open in if open { hideKeyboard() } }
        .sheet(isPresented: $invite) { InviteSheet(id: id, external: model.launch.screen == "inviteexternal") }
        .sheet(isPresented: $notify) { NotifySheet(id: id) }
        .sheet(item: $actionsFor) { m in
            MessageActions(m: m, group: id, onReply: { thread = ThreadRoute(group: id, root: Derive.rootOf(m.ev) ?? m.id, reply: true) },
                           onOpenThread: { thread = ThreadRoute(group: id, root: Derive.rootOf(m.ev) ?? m.id) },
                           onEdit: { editing = m })
        }
        .sheet(item: $editing) { m in EditSheet(m: m, group: id) }
        .sheet(isPresented: $podAsk) { if let g { PodApplySheet(group: g) } }
        .environment(\.openURL, OpenURLAction { url in
            if url.scheme == "belfry-channel", let gid = url.pathComponents.last?.removingPercentEncoding {
                openChannel(gid, nil)
                return .handled
            }
            if url.scheme == "belfry-event", let c = url.pathComponents.last?.removingPercentEncoding { model.openEvent = c; return .handled }
            if url.scheme == "belfry-user", let pk = url.pathComponents.last, isHex64(pk) {
                model.openProfile = pk
                return .handled
            }
            if model.openRef(url, openChannel: openChannel) { return .handled }
            switch Links.target(url, domain: model.config.domain) {
            case .channel(let gid): openChannel(gid, nil); return .handled
            case .message(let gid, let mid): openChannel(gid, mid); return .handled
            case .app: model.handle(url: url); return .handled
            case .browser: return .systemAction
            }
        })
    }

    /// "Message Town square" for #general under its default name, "Message #name" for a channel, "Message <name>" for a group.
    func composerPlaceholder(_ g: Channel?) -> String {
        guard let g, g.named else { return "Message " + BelfryCore.Group.neutral(id) }
        if PlaceNames.defaults[g.id] == g.name { return "Message " + g.name }
        return "Message " + g.label
    }

    func titleText(_ g: Channel?) -> String {
        guard let g, g.named else { return BelfryCore.Group.kindTitle(id) }
        // the town's default places read as places (board iOS-Town: "Townsquare", not "#Townsquare")
        return g.label
    }

    /// From a pushed screen of the channel (Pinned, Log) back to the channel at a message or a thread.
    private var headerLabel: String {
        let items = model.group(id) == nil ? [] : ChannelHeaderItems.items(model, id)
        return ([model.derive.label(id)] + items.map(\.label)).joined(separator: ", ")
    }

    func back(to g: LogGo) {
        place = nil
        closePull() // going to a message or a thread: the menu is not what they came back for
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
            switch g {
            case .message(let mid): scrollTarget = mid
            case .thread(let root): thread = ThreadRoute(group: id, root: root)
            case .todos: place = .todos
            case .members: place = .members
            }
        }
    }

    /// The pull-down opens as tall as its menu (up to the screen): a menu cut at half hid its rows.
    /// The channel has been on screen once (its feed went to its end then, and not again).
    @State private var opened = false
    func openPull() { hideKeyboard(); withAnimation(.snappy(duration: 0.3)) { pull = .full } }
    func closePull() { withAnimation(.snappy(duration: 0.25)) { pull = .closed } }
    func togglePull() { if pull == .closed { openPull() } else { closePull() } }

    /// Holding a message: its menu; in guest mode the Join sheet instead.
    func hold(_ m: Message) {
        if model.guestReading { model.joinAsked = true } else if !model.locked(id), !model.appGroupReadOnly(id) { actionsFor = m }
    }

    func takeThread() {
        guard let t = model.openThread, t.group == id else { return }
        model.openThread = nil
        thread = t
    }

    /// Opening a channel: its end, once the lazy rows are laid out (twice: they settle).
    func toEnd(_ proxy: ScrollViewProxy) {
        feedPos.userTook = false
        DispatchQueue.main.async { feedPos.toEnd() }
        // lazy rows are estimated first: scroll again once they are measured; no more once the
        // person has put a finger on the feed (they are reading: it is theirs)
        for t in [0.2, 0.5, 1.0, 2.0] {
            DispatchQueue.main.asyncAfter(deadline: .now() + t) { if scrollTarget == nil && focus == nil && !feedPos.userTook { feedPos.toEnd() } }
        }
    }

    func tryJump(rows: [FeedRow], _ proxy: ScrollViewProxy) {
        guard let mid = pendingFocus else { return }
        if case .reply(let root) = model.derive.messagePlace(id, mid) {
            pendingFocus = nil
            thread = ThreadRoute(group: id, root: root, focus: mid)
            return
        }
        for row in rows {
            switch row.item {
            case .message(let m) where m.id == mid:
                pendingFocus = nil
                jump(to: m.id, proxy)
                return
            case .mailThread(let t) where t.id == mid || t.root?.id == mid:
                pendingFocus = nil
                jump(to: "mail:" + t.id, proxy)
                return
            default: break
            }
        }
    }

    func jump(to mid: String, _ proxy: ScrollViewProxy) {
        feedPos.leaveEnd()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
            withAnimation { proxy.scrollTo(mid, anchor: .center) }
            feedPos.hold { proxy.scrollTo(mid, anchor: .center) }
            flash = mid
            // the flash fades after about 2 s (board channels/message-link)
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { if flash == mid { withAnimation(.easeOut(duration: 0.5)) { flash = nil } } }
        }
    }

    /// Screenshots: unfold the thread with the most replies once the demo data is there.
    func openBusiestThread(_ proxy: ScrollViewProxy) {
        guard let root = model.derive.threadsInOrder(id).max(by: { $0.info.count < $1.info.count })?.root else { return }
        pendingThreadLaunch = false
        openThreads.insert(root)
        feedPos.leaveEnd()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { proxy.scrollTo(root, anchor: .top) }
    }

    func toggle(_ key: String) {
        withAnimation(.snappy) {
            if openThreads.contains(key) { openThreads.remove(key) } else { openThreads.insert(key) }
        }
    }

    func applyLaunch() {
        guard !didLaunch else { return }
        didLaunch = true
        switch model.launch.screen {
        case "thread":
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                if let root = model.derive.threadsInOrder(id).max(by: { $0.info.count < $1.info.count })?.root { thread = ThreadRoute(group: id, root: root) }
            }
        case "details": DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { openPull() }
        case "members", "membersinvitech": DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { place = .members }
        case "todos", "todo", "todoassign": DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { place = .todos }
        case "photos": DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { place = .photos }
        case "files", "filesimages", "filesfiles": DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { place = .files }
        case "log": DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { place = .log }
        case "grouptags", "grouptagstyping": DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { place = .settings }
        case "chsettings", "chsettingsend", "chvisibility", "chpublic", "channelpin": DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { place = .settings }
        case "closedrequests": DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { place = .members }
        case "conflictone": DispatchQueue.main.asyncAfter(deadline: .now() + 2) { clash = failedSettings.first }
        case "settingsfailedalert": DispatchQueue.main.asyncAfter(deadline: .now() + 2) { settingsIssue = true }
        case "pinned": DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { place = .pinned }
        case "notify": DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { notify = true }
        case "pullempty": DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { openPull() }
        case "stewardoutside", "stewardnone", "stewardhold", "stewarddelete":
            // a belfry steward and a closed group: once the demo has the group and its messages (a busy
            // simulator had them late and the shot caught "This group is new"), the pull-down, or
            // Emma's message with its actions (and the question)
            let screen = model.launch.screen
            Task { @MainActor in
                for _ in 0..<50 where model.group(id) == nil || model.derive.messages(id).isEmpty && screen != "stewardnone" {
                    try? await Task.sleep(nanoseconds: 100_000_000)
                }
                try? await Task.sleep(nanoseconds: 400_000_000)
                if screen == "stewardoutside" || screen == "stewardnone" { openPull(); return }
                if screen == "stewarddelete" { model.launchDelete = true }
                actionsFor = model.derive.messages(id).last { $0.pubkey != model.me && $0.text.contains("bike") }
            }
        case "invite", "invitesearch", "inviteexternal": invite = true
        case "pulldown", "proposal": DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { openPull() }
        case "inboxpull": DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { openPull() }
        case "inboxemails": DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { place = .emails }
        case "unverified", "unverifiedthread": DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { place = .unverified }
        case "pullfull": DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { withAnimation(.snappy) { pull = .full } }
        case "menu":
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                actionsFor = model.derive.messages(id).last { $0.pubkey == model.me && model.derive.canEdit($0) }
            }
        case "delete":
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                model.launchDelete = true
                actionsFor = model.derive.messages(id).last { $0.pubkey == model.me && model.derive.canEdit($0) }
            }
        case "edit":
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                editing = model.derive.messages(id).last { $0.pubkey == model.me && model.derive.canEdit($0) }
            }
        case "threadscreen":
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                if let root = model.derive.threadsInOrder(id).max(by: { $0.info.count < $1.info.count })?.root { thread = ThreadRoute(group: id, root: root) }
            }
        case "reflink":
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
                if let root = model.derive.messages("general").last(where: { $0.text.hasPrefix("Who waters the garden") }) {
                    model.openThread = ThreadRoute(group: "general", root: root.id)
                }
            }
        case "threadlong":
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                if let root = model.derive.messages(id).last(where: { $0.text.contains("change the discounts") }) { thread = ThreadRoute(group: id, root: root.id) }
            }
        case "chsearch": DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { place = .search }
        case "bellsheet": DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { place = .notifications }
        case "groupcards":
            // the cards of the demo's deleted and archived groups (SPEC 19.30)
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
                scrollTarget = model.derive.messages(id).first { $0.special == .podCard(podId: Demo.archivedGroup) }?.id
            }
        case "add": DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { model.launchAdd = true }
        default: break
        }
    }
}

/// In Town the picked channel is written with the round plus.
private struct TownPlus: ViewModifier {
    let id: String?
    @Binding var open: PlusStart?
    func body(content: Content) -> some View {
        if let id { content.roundPlus(.message, place: id, open: $open) } else { content }
    }
}

/// The feed's stack: lazy for a channel, plain for an event's chat.
struct FeedStack<Content: View>: View {
    let lazy: Bool
    @ViewBuilder let content: () -> Content
    var body: some View {
        if lazy {
            LazyVStack(alignment: .leading, spacing: 0, content: content)
        } else {
            VStack(alignment: .leading, spacing: 0, content: content)
        }
    }
}

struct DaySeparator: View {
    let at: Int
    var body: some View {
        HStack {
            VStack { Divider() }
            Text(Format.day(at)).font(.caption.weight(.semibold)).foregroundStyle(.secondary).fixedSize()
            VStack { Divider() }
        }
        .padding(.horizontal)
        .padding(.vertical, 10)
        .accessibilityAddTraits(.isHeader)
    }
}

enum Format {
    static func day(_ at: Int) -> String {
        let d = Date(timeIntervalSince1970: TimeInterval(at))
        if Calendar.current.isDateInToday(d) { return "Today" }
        if Calendar.current.isDateInYesterday(d) { return "Yesterday" }
        if Calendar.current.component(.year, from: d) != Calendar.current.component(.year, from: Date()) {
            return d.formatted(.dateTime.weekday(.wide).day().month(.wide).year())
        }
        return d.formatted(.dateTime.weekday(.wide).day().month(.wide))
    }

    static func time(_ at: Int) -> String {
        Date(timeIntervalSince1970: TimeInterval(at)).formatted(date: .omitted, time: .shortened)
    }

    static func ago(_ at: Int) -> String {
        Date(timeIntervalSince1970: TimeInterval(at)).formatted(.relative(presentation: .named))
    }

    /// "now", "12 min", "2 h", "Mon", "Nov 6": a list row's time (board home/messages).
    static func brief(_ at: Int, now: Int = Int(Date().timeIntervalSince1970)) -> String {
        let d = max(0, now - at)
        if d < 60 { return "now" }
        if d < 3600 { return "\(d / 60) min" }
        if d < 86400 { return "\(d / 3600) h" }
        let date = Date(timeIntervalSince1970: TimeInterval(at))
        if d < 6 * 86400 { return date.formatted(.dateTime.weekday(.abbreviated)) }
        return date.formatted(.dateTime.month(.abbreviated).day())
    }

    static func short(_ at: Int) -> String {
        let d = Date(timeIntervalSince1970: TimeInterval(at))
        if Calendar.current.isDateInToday(d) { return time(at) }
        return d.formatted(.dateTime.day().month(.abbreviated))
    }
}

/// Wraps its children on several lines.
struct FlowRow: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, line: CGFloat = 0, maxX: CGFloat = 0
        for v in subviews {
            let s = v.sizeThatFits(.unspecified)
            if x > 0, x + s.width > width { x = 0; y += line + spacing; line = 0 }
            x += s.width + spacing
            maxX = max(maxX, x)
            line = max(line, s.height)
        }
        return CGSize(width: min(maxX, width), height: y + line)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, line: CGFloat = 0
        for v in subviews {
            let s = v.sizeThatFits(.unspecified)
            if x > bounds.minX, x + s.width > bounds.maxX { x = bounds.minX; y += line + spacing; line = 0 }
            v.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(width: min(s.width, bounds.width), height: s.height))
            x += s.width + spacing
            line = max(line, s.height)
        }
    }
}

/// Where the composer would be in an application's thread or a hosts' group: this phone writes
/// nothing there yet. The lead's words (23 Dec, the same as Android's), and Open for the
/// conversation in the web chat, in Safari's own view. Above it, what an older build left
/// queued: each message as not sent, its text to copy, Discard.
struct AppGroupFooter: View {
    @EnvironmentObject var model: AppModel
    let id: String

    var body: some View {
        let _ = model.version
        VStack(spacing: 0) {
            ForEach(model.appGroupUnsent(id)) { item in
                VStack(alignment: .leading, spacing: 6) {
                    Label("Not sent", systemImage: "exclamationmark.circle").font(.footnote.weight(.semibold)).foregroundStyle(.red)
                    Text(item.content).font(.subheadline).lineLimit(4).frame(maxWidth: .infinity, alignment: .leading)
                    HStack(spacing: 10) {
                        CopyRow(text: item.content, title: "Copy text", wide: true)
                        Button(role: .destructive) { model.discardUnsent(item.localId) } label: { Text("Discard").frame(maxWidth: .infinity) }
                            .buttonStyle(.bordered).tint(.red)
                            .accessibilityIdentifier("appgroup-discard")
                    }
                }
                .padding(.horizontal).padding(.vertical, 10)
                .accessibilityIdentifier("appgroup-unsent")
                Divider()
            }
            HStack(spacing: 12) {
                Text("Answer in the web chat for now")
                    .font(.footnote).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button("Open") {
                    if let u = URL(string: model.config.channelLink(id)) { openWebPage(u) }
                }
                .buttonStyle(.brand).controlSize(.small)
                .accessibilityIdentifier("appgroup-open-web")
            }
            .padding(.horizontal).padding(.vertical, 10)
        }
        .background(.bar)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("appgroup-readonly")
    }
}

/// What an application's group (pod-apply-…) or a hosts' group (pod-hosts-…) is for (EV-96,
/// Xavier 21 Dec), in place of "… is new · Invite people" and at the top of the group always.
/// From the application's record on this phone (EV-94); until it is known, the plain sentence.
/// "View application" (the answers) is not here: this app does not read an application's answers yet.
struct AppGroupContext: View {
    @EnvironmentObject var model: AppModel
    let id: String

    var body: some View {
        let rec = model.appGroups[id]
        let hosts = AppGroups.isHosts(id)
        let event = model.derive.shownWords((rec?.title ?? "").jsTrim())
        VStack(alignment: .leading, spacing: 8) {
            Text(AppGroupWords.lines(hosts: hosts, event: event, who: who(rec), mine: rec?.applicant == model.me))
                .font(.subheadline).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            // the event's hosts read the application and its answers (step 1: reading only)
            if !hosts, rec?.applicant != model.me, model.hostsEvent(of: id) != nil {
                NavigationLink(value: ApplicationRoute(thread: id)) {
                    HStack(spacing: 6) {
                        Text("View application").font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                    }
                    .frame(minHeight: 36)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("appgroup-application")
            }
            if let link = rec?.link, !link.isEmpty {
                // CH-129 (Xavier, 22 Dec): one link per line, each with ›
                Button { hideKeyboard(); model.openEvent = link } label: {
                    HStack(spacing: 6) {
                        Text("View event").font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                    }
                    .frame(minHeight: 36)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("appgroup-event")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .padding(.horizontal, 16).padding(.vertical, 8)
        .accessibilityIdentifier("appgroup-context")
    }

    /// The applicant's name: their profile's, else the one the belfry gave.
    private func who(_ rec: AppGroup?) -> String {
        guard let rec, rec.kind == .thread else { return "" }
        if let a = rec.applicant, model.profiles[a] != nil { return model.name(a) }
        return (rec.person ?? "").jsTrim()
    }
}

struct EmptyChannel: View {
    let name: String
    var filtered = false
    /// An event's Updates.
    var updates = false
    /// Over the community's backdrop (UI-87): on a glass card so it reads on any picture.
    var onBackdrop = false
    let invite: () -> Void
    var body: some View {
        if onBackdrop {
            words.glass(in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                .padding(.horizontal, 24).padding(.vertical, 16)
        } else {
            words
        }
    }

    private var words: some View {
        VStack(spacing: 10) {
            if updates {
                Text("No updates yet").font(.title3.bold())
                Text("The hosts post them.").foregroundStyle(.secondary)
            } else if filtered {
                Text("Nothing with this topic yet").font(.title3.bold())
            } else {
                Text("\(name) is new").font(.title3.bold())
                Text("No messages yet. Bring the people who belong here, then say hi.").multilineTextAlignment(.center).foregroundStyle(.secondary)
                Button("Invite people", action: invite).buttonStyle(.brand)
            }
        }
        .padding(32)
        .frame(maxWidth: .infinity)
    }
}

/// A channel that takes one type of post (its settings): a line saying so and the one button
/// (New thread / New proposal / New event) where the message box would be.
struct OnlyBar: View {
    @EnvironmentObject var model: AppModel
    let id: String
    /// The kinds that are on while plain messages and threads are off: a button each.
    let kinds: [String]
    let isPublic: Bool
    @State private var thread = false
    @State private var proposal: CreateKind?
    @State private var event = false

    private var only: String { kinds.first ?? "event" }

    var body: some View {
        HStack(spacing: 12) {
            if kinds.count == 1 {
                Text(line).font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 4)
            ForEach(kinds, id: \.self) { k in
                Button(k == "thread" ? "New thread" : k == "proposal" ? "New proposal" : "New event") {
                    hideKeyboard()
                    switch k {
                    case "thread": thread = true
                    case "proposal": proposal = .proposal
                    default: event = true
                    }
                }
                .buttonStyle(.brand).controlSize(.small)
                .accessibilityIdentifier("only-" + k)
            }
            if kinds.count > 1 { Spacer(minLength: 4) }
        }
        .padding(.horizontal).padding(.vertical, 10)
        .floatingBar()
        .sheet(isPresented: $thread) { NewThreadSheet(group: id) }
        .sheet(item: $proposal) { k in CreateSheet(kind: k, parent: id) }
        .sheet(isPresented: $event) { EventFormSheet(editing: nil, channel: id) }
        // the new event's address goes into the channel as its card (no message box here)
        .onChange(of: model.composerPrefill[id]) { _, v in
            guard let v else { return }
            model.composerPrefill[id] = nil
            model.post(v, in: id)
        }
    }

    var line: String {
        switch only {
        case "thread": return isPublic ? "Threads only, public: every post has a title; talk goes in its thread." : "Threads only: every post has a title; talk goes in its thread."
        case "proposal": return isPublic ? "Public proposals: anyone on the web sees them." : "Members only: proposals to discuss and vote on."
        default: return isPublic ? "Public: anyone on the web sees these events." : "Members only: internal bookings."
        }
    }
}

/// A post in a threads-only channel: a title and what it is about.
struct NewThreadSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let group: String
    @State private var title = ""
    @State private var text = ""
    @FocusState private var field: Field?
    private enum Field { case title, details }
    var body: some View {
        NavigationStack {
            Form {
                Section("Title") {
                    TextField("In a few words", text: $title).font(.body)
                        .focused($field, equals: .title)
                        .submitLabel(.next)
                        .onSubmit { field = .details }
                }
                Section {
                    TextField("Details", text: $text, axis: .vertical).lineLimit(4...12).font(.body)
                        .focused($field, equals: .details)
                } header: { Text("Details") } footer: { Text("Markdown works. Talk goes in its thread.") }
            }
            .onAppear {
                let f = Drafts.getForm("thread:" + group)
                if title.isEmpty { title = f["title"] ?? ""; text = f["text"] ?? "" }
                focusSoon(model) { field = .title }
            }
            .onChange(of: [title, text]) { _, v in Drafts.setForm("thread:" + group, ["title": v[0], "text": v[1]]) }
            .navigationTitle("New thread")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    BusyButton("Post") { model.postThread(title: title, text: text, in: group); Drafts.setForm("thread:" + group, [:]); dismiss() }.disabled(title.jsTrim().isEmpty)
                }
            }
        }
        .presentationDetents([.medium, .large])
        .solidSheet()
    }
}

/// In place of the composer for someone not in a group: Join (open) or Ask to join (closed), one
/// full-width button (boards groups/steward-outside, web, Android ce1146f2); once asked, Pending.
/// Where the field would be on a thread or a to-do of a closed place I'm not in: Ask to join.
struct AskToJoinFoot: View {
    @EnvironmentObject var model: AppModel
    let group: Channel
    @State private var asking = false
    var body: some View {
        PodJoinBar(group: group, asked: group.applications.contains { $0.pubkey == model.me }) { asking = true }
            .background(.bar)
            .sheet(isPresented: $asking) { PodApplySheet(group: group) }
    }
}

struct PodJoinBar: View {
    @EnvironmentObject var model: AppModel
    let group: Channel
    let asked: Bool
    let ask: () -> Void
    var body: some View {
        let what = group.isPod ? "group" : "channel"
        SwiftUI.Group {
            if asked {
                HStack(spacing: 10) {
                    Image(systemName: "clock").foregroundStyle(.secondary).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Pending").font(.subheadline.weight(.semibold))
                        Text(group.vouches > 0 ? "Its members vouch, or its stewards answer." : "The \(what)'s stewards will answer.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    Spacer()
                }
            } else if group.closed {
                Button(action: ask) { Text(group.followsIt ? "Ask to follow" : "Ask to join").frame(maxWidth: .infinity) }
                    .buttonStyle(.brand).controlSize(.large).accessibilityIdentifier("ask-to-join")
            } else {
                BusyButton { model.join(group.id) } label: { Text(group.followsIt ? "Follow" : "Join").frame(maxWidth: .infinity) }
                    .buttonStyle(.brand).controlSize(.large)
            }
        }
        .padding(.horizontal).padding(.vertical, 8)
        .accessibilityIdentifier("join-bar")
    }
}

/// Asking to join a closed pod: the pod's question and an answer.
struct PodApplySheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let group: Channel
    @State private var answer = ""
    @FocusState private var focused: Bool
    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text(group.prompt ?? Actions.defaultPrompt).font(.headline)
                    TextField("Your answer", text: $answer, axis: .vertical).lineLimit(3...8).font(.body)
                        .focused($focused)
                } footer: { Text(group.vouches > 0 ? "Its members see your answer and vouch for you, or a steward lets you in." : "The \(group.isPod ? "group" : "channel")'s stewards see your answer and let you in, or not.") }
            }
            .onAppear { focusSoon(model) { focused = true } }
            .navigationTitle((group.followsIt ? "Ask to follow " : "Ask to join ") + group.label)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    BusyButton("Send") { model.apply(group.id, answer: answer.jsTrim()); dismiss() }
                        .disabled(answer.jsTrim().isEmpty)
                }
            }
        }
        .presentationDetents([.medium])
        .solidSheet()
    }
}

/// "This message isn't available": a message link led to a message that is deleted, unknown or
/// not readable for this person (board channels/message-link). Fixed words, never the link.
struct MissingMessageLine: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "questionmark.circle").foregroundStyle(.secondary)
            Text(model.missingText).font(.subheadline).foregroundStyle(.secondary)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14))
        .padding(.horizontal).padding(.vertical, 6)
        .accessibilityIdentifier("missing-message")
    }
}

extension Color {
    /// The flash on a message a link or a search result led to.
    static let flash = Color.yellow.opacity(0.28)
}

extension View {
    /// Runs ACTION when the person starts scrolling this scroll view (iOS 18+; before, nothing:
    /// a drag gesture beside a scroll view's own can stop it from scrolling).
    @ViewBuilder func onUserScroll(_ action: @escaping () -> Void) -> some View {
        if #available(iOS 18.0, *) {
            onScrollPhaseChange { _, phase in if phase == .interacting { action() } }
        } else {
            self
        }
    }
}

/// The channel header's second line (CH-100): a public channel's globe and address (a link of its
/// own, opening the page), then the icon row with what fits in LINE points.
struct ChannelHeaderLine: View {
    @EnvironmentObject var model: AppModel
    let id: String
    let group: BelfryCore.Group?
    let line: CGFloat

    /// A toolbar lays its content out at its natural width, so nothing here may count on SwiftUI
    /// truncating: the address is shortened by hand to the room the icons leave.
    static let charW: CGFloat = 6.4

    static func fitted(_ page: String, room: CGFloat) -> String {
        let n = Int((room - 16) / charW)
        if page.count <= n { return page }
        return n < 6 ? "" : String(page.prefix(n - 1)) + "…"
    }

    var body: some View {
        let items = ChannelHeaderItems.items(model, id)
        let page = ChannelView.publicAddress(model, group)
        let need: CGFloat = page.map { CGFloat($0.count) * Self.charW + 16 } ?? 0
        // the icons get what the whole address leaves, at least 40 % of the line
        let iconBudget: CGFloat = page == nil ? line : max(line * 0.4, line - need - 6)
        let keep = Set(HeaderRow.fit(items.map { (key: $0.key, width: IconRow.width($0)) }, budget: Double(iconBudget), gap: 8))
        let iconsW: CGFloat = CGFloat(items.filter { keep.contains($0.key) }.map(IconRow.width).reduce(0, +)) + CGFloat(max(0, keep.count - 1)) * 8
        let shown = page.map { Self.fitted($0, room: line - iconsW - (iconsW > 0 ? 6 : 0)) } ?? ""
        HStack(spacing: 6) {
            if let page, !shown.isEmpty, let url = URL(string: "https://" + page) {
                Link(destination: url) {
                    HStack(spacing: 3) {
                        Image(systemName: "globe").font(.caption2)
                        Text(shown).font(.caption2).lineLimit(1).fixedSize()
                    }
                }
                .foregroundStyle(.secondary)
                .accessibilityLabel(page)
                .accessibilityIdentifier("channel-public-address")
            }
            if !items.isEmpty { IconRow(items: items, font: .caption2, budget: iconBudget) }
        }
    }
}
