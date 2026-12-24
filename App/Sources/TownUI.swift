import BelfryCore
import SwiftUI

// Town (docs/panes.md, "Town"): chips on top (All, every channel, All channels ›). All = one
// conversation of every channel, the newest at the bottom next to the field, which writes in the
// Town square. A chip = that channel itself (ChannelView under the same chips).

extension AppModel {
    /// The town's channels in the belfry's order: the Town square, then the categories'.
    var townChannelsInOrder: [Channel] {
        let d = derive
        if d.amGuest || guestReading { return guestChannels.filter { $0.type == .channel } + openToEveryone }
        let known = Dictionary(d.readableChannels().filter { !d.isArchived($0.id) }.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return ([generalId] + d.channelCategories().flatMap(\.channels)).compactMap { known[$0] }
    }

    /// The Town square's name on the panes version (two words). A name the belfry's admins chose stays.
    static let townSquare = "Town square"
    func townName(_ g: Channel) -> String {
        if g.id == generalId, !g.named || g.name == PlaceNames.defaults[generalId] { return AppModel.townSquare }
        return g.named ? "#" + g.name : BelfryCore.Group.kindTitle(g.id)
    }

    /// Messages of CHANNEL up to AT stood on show in the town's feed.
    func markTownRead(_ channel: String, upTo at: Int) {
        guard at > 0, let rs = readSync, readState.readUpTo("c", channel, now: Int.now) < at else { return }
        rs.mark("c", channel, at)
    }
}

/// The chips: one picked at a time; the picked one tapped again goes back to All.
struct TownChips: View {
    @EnvironmentObject var model: AppModel
    /// The channel picked; nil: All.
    let on: String?
    let pick: (String?) -> Void

    var body: some View {
        let _ = model.version
        let list = model.townChannelsInOrder
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    FilterChip(title: "All", on: on == nil, id: "town-chip-all") { pick(nil) }.id("all")
                    ForEach(list) { g in
                        FilterChip(title: model.townName(g), on: on == g.id, id: "town-chip-" + g.id) { pick(on == g.id ? nil : g.id) }
                            .overlay(alignment: .topTrailing) {
                                if on != g.id, model.unread(g.id) > 0 {
                                    Circle().fill(.red).frame(width: 8, height: 8).offset(x: 1, y: -1).accessibilityLabel("Something new")
                                }
                            }
                            .id(g.id)
                    }
                    Button { hideKeyboard(); model.pushRoute = .allChannels } label: {
                        HStack(spacing: 4) { Text("All channels"); Image(systemName: "chevron.right").font(.caption2.weight(.semibold)) }
                            .font(.subheadline).foregroundStyle(.secondary).frame(minHeight: 32).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("all-channels")
                }
                .padding(.horizontal, 16).padding(.vertical, 6)
            }
            .onAppear { proxy.scrollTo(on ?? "all", anchor: .center) }
            .onChange(of: on) { _, v in withAnimation { proxy.scrollTo(v ?? "all", anchor: .center) } }
        }
        .background(.bar)
    }
}

/// Which messages stand on show, and since when. A plain reference: writing it never redraws.
@MainActor final class TownReader {
    private var shown = [String: (channel: String, at: Int, since: Date)]()
    /// The messages that were on show long enough (one that names me counts as seen).
    private var seen = Set<String>()

    func show(_ r: TownRow, _ on: Bool) {
        if on { shown[r.id] = (r.channel, r.message.at, Date()) } else { shown[r.id] = nil }
    }

    /// Every second while Town is on screen; MOVING: the feed is scrolling, nothing counts.
    func check(_ model: AppModel, moving: Bool) {
        let now = Date()
        if moving || UIApplication.shared.applicationState != .active {
            for k in shown.keys { shown[k]?.since = now }
            return
        }
        let stood = shown.filter { now.timeIntervalSince($0.value.since) >= 1 }
        guard !stood.isEmpty else { return }
        seen.formUnion(stood.keys)
        var newest = [String: Int]()
        for x in stood.values { newest[x.channel] = max(newest[x.channel] ?? 0, x.at) }
        let read = model.readState, t = Int.now
        for (c, at) in newest where at > read.readUpTo("c", c, now: t) {
            model.markTownRead(c, upTo: model.derive.townMark(c, shown: at, seen: seen, read: read, now: t))
        }
    }
}

private struct OnShow: ViewModifier {
    /// A long message can't be half on the screen: a part of it is enough.
    let long: Bool
    let change: (Bool) -> Void
    func body(content: Content) -> some View {
        if #available(iOS 18, *) {
            content.onScrollVisibilityChange(threshold: long ? 0.2 : 0.5) { change($0) }
        } else {
            content.onAppear { change(true) }.onDisappear { change(false) }
        }
    }
}

struct TownFeed: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.openChannel) private var openChannel
    let pick: (String?) -> Void
    static let page = 150
    @State private var limit = TownFeed.page
    @State private var feedPos = FeedPosition()
    @State private var reader = TownReader()
    @State private var opened = false
    @State private var thread: ThreadRoute?
    @State private var actionsFor: Message?
    @State private var editing: Message?
    @State private var proposeSite: Message?

    var body: some View {
        let _ = LoopWatch.tick("TownFeed")
        let _ = model.version
        let d = model.derive
        let channels = model.townChannelsInOrder
        let names = Dictionary(channels.map { ($0.id, model.townName($0)) }, uniquingKeysWith: { a, _ in a })
        let feed = d.townFeed(channels.map(\.id), limit: limit)
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if feed.more {
                        Button("Show earlier messages") { earlier(feed.rows.first?.id, proxy) }
                            .font(.subheadline).frame(maxWidth: .infinity).padding(.vertical, 12)
                            .accessibilityIdentifier("town-earlier")
                    }
                    if feed.rows.isEmpty {
                        Text(channels.isEmpty ? "No channels yet." : "Nothing said here yet.").foregroundStyle(.secondary)
                            .padding(32).frame(maxWidth: .infinity)
                    }
                    ForEach(feed.rows) { r in
                        if r.newDay { DaySeparator(at: r.message.at) }
                        row(r, d, names)
                    }
                    Color.clear.frame(height: 1).id("bottom")
                }
                .padding(.vertical, 8)
                .background(ScrollViewFinder { feedPos.scrollView = $0 })
            }
            .initialScrollAnchorBottom()
            .feedScroll(feedPos, proxy)
            .trackAtBottom(feedPos)
            .stickToEnd(feedPos) { true }
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { _ in
                guard feedPos.atBottom else { return }
                feedPos.settle { feedPos.toEnd() }
            }
            .scrollDismissesKeyboard(.interactively)
            .refreshable { await model.refresh() }
            .onAppear {
                model.townFeedChannels = channels.map(\.id)
                if !opened { toEnd() }
                opened = true
            }
            .onDisappear { model.townFeedChannels = [] }
            .onChange(of: channels.map(\.id)) { _, ids in model.townFeedChannels = ids }
            .onChange(of: feed.rows.last?.id) { old, _ in
                // a new message: to it, never under someone reading further up
                if old == nil { toEnd() } else if feedPos.atBottom { feedPos.toEnd(animated: true) }
            }
            .onChange(of: model.feedToEnd) { _, _ in feedPos.toEnd(animated: true, mine: true) }
            .bottomBar { composer(d) }
            .topBar {
                VStack(spacing: 0) {
                    TownChips(on: nil, pick: pick)
                    if model.offerPush { PushOffer() }
                }
            }
        }
        // what counts as read: only while this screen is in front (a pushed one cancels it)
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                if Task.isCancelled { return }
                if thread == nil, actionsFor == nil, editing == nil { reader.check(model, moving: feedPos.moving) }
            }
        }
        .navigationTitle(AppModel.townSquare)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                VStack(spacing: 0) {
                    Text(AppModel.townSquare).font(.headline)
                    Text(model.config.name).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("town-title")
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button { hideKeyboard(); model.pushRoute = .search } label: { Image(systemName: "magnifyingglass") }.accessibilityLabel("Search")
            }
        }
        .navigationDestination(item: $thread) { r in
            ThreadView(group: r.group, rootId: r.root, focusReply: r.reply, focusId: r.focus).overRoot()
                .environment(\.openChannel) { gid, mid in
                    thread = nil
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { openChannel(gid, mid) }
                }
        }
        .environment(\.messageMenu, MessageMenuHandlers(
            reply: { m in open(m, reply: true) }, openThread: { m in open(m) }, edit: { m in editing = m },
            sheet: { m, delete in model.launchDelete = delete; actionsFor = m },
            proposeSite: { m in hideKeyboard(); proposeSite = m }))
        .onChange(of: actionsFor != nil || editing != nil) { _, on in if on { hideKeyboard() } }
        .sheet(item: $actionsFor) { m in
            MessageActions(m: m, group: place(m), onReply: { open(m, reply: true) }, onOpenThread: { open(m) }, onEdit: { editing = m })
        }
        .sheet(item: $editing) { m in EditSheet(m: m, group: place(m)) }
        .sheet(item: $proposeSite) { m in
            if let ref = MessageActions.nsiteRef(m.text) {
                CreateSheet(kind: .proposal, parent: model.group("website") != nil ? "website" : place(m), website: (ref, model.name(m.ev.pubkey)))
            }
        }
    }

    private func row(_ r: TownRow, _ d: Derive, _ names: [String: String]) -> some View {
        let m = r.message, c = r.channel
        return MessageRow(m: m, group: c, first: r.first, reactions: d.reactions(c)[m.id] ?? [], thread: d.threadsOf(c)[m.id],
                          threadOpen: false, announce: r.announcement, todo: d.todosBySource(c)[m.id],
                          place: names[c], onPlace: { pick(c) },
                          onThread: { open(m) }, onOpenThread: { open(m) }, onReply: { open(m, reply: true) },
                          onHold: { if model.guestReading { model.joinAsked = true } else if !model.locked(c) { actionsFor = m } })
            .modifier(OnShow(long: m.text.count > 700) { reader.show(r, $0) })
            .id(m.id)
    }

    @ViewBuilder private func composer(_ d: Derive) -> some View {
        let g = model.group(generalId)
        if model.guestReading {
            GuestBar(group: generalId)
        } else if let g, d.inChannel(g, model.me), !model.locked(generalId), (d.webPage(g)?.takes ?? Set(WebPage.kinds)).contains("message") {
            Composer(group: generalId, placeholder: "Message " + model.townName(g), canAnnounce: d.runsGroup(g), draftKey: "c:" + generalId,
                     kinds: d.webPage(g)?.takes ?? Set(WebPage.kinds)) { text, attachments, announce in
                model.post(text, in: generalId, attachments: attachments, announce: announce, topic: nil)
                feedPos.toEnd(animated: true, mine: true)
            }
        }
    }

    /// The channel a message was said in.
    private func place(_ m: Message) -> String { m.ev.tag("h") ?? generalId }

    private func open(_ m: Message, reply: Bool = false) {
        thread = ThreadRoute(group: place(m), root: Derive.rootOf(m.ev) ?? m.id, reply: reply)
    }

    /// Older ones above, the row that was on top stays where it is.
    private func earlier(_ top: String?, _ proxy: ScrollViewProxy) {
        feedPos.leaveEnd()
        limit += TownFeed.page
        guard let top else { return }
        DispatchQueue.main.async { proxy.scrollTo(top, anchor: .top) }
    }

    /// Opening: the end, again once the lazy rows are measured; no more once a finger took the feed.
    private func toEnd() {
        feedPos.userTook = false
        DispatchQueue.main.async { feedPos.toEnd() }
        for t in [0.2, 0.5, 1.0, 2.0] {
            DispatchQueue.main.asyncAfter(deadline: .now() + t) { if !feedPos.userTook { feedPos.toEnd() } }
        }
    }
}
