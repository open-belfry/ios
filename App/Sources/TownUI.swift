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

    static let townSquare = PlaceNames.defaults[generalId] ?? "Town square"
    /// "Town square", "#garden"; the kind's word while a name has not arrived.
    func townName(_ g: Channel) -> String { g.named ? g.label : g.id == generalId ? AppModel.townSquare : BelfryCore.Group.kindTitle(g.id) }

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

/// Which messages stand on show (the rule: BelfryCore's OnShow). A plain reference: writing it never
/// redraws. The rows say where they are in the feed, which changes only when it is laid out anew;
/// where the feed is scrolled to is asked at each look.
@MainActor final class TownReader {
    private var rows = [String: (row: TownRow, frame: CGRect)]()
    private var shown = OnShow()
    /// Fills the feed's content: where it lies in the scroll view.
    weak var content: UIView?
    /// `-onshow` (testWhatIsOnShowInTown): what the last look measured, a line per message with
    /// something in sight: its first line, height, visible part, on show (1/0), seen (1/0).
    static let probing = ProcessInfo.processInfo.arguments.contains("-onshow")
    private(set) var measured = ""

    func place(_ r: TownRow, _ f: CGRect) { rows[r.id] = (r, f) }
    func gone(_ r: TownRow) { rows[r.id] = nil }

    /// Twice a second while Town is on screen. COVERED: something of Town's own is over the feed.
    func look(_ model: AppModel, _ scroll: UIScrollView?, covered: Bool) {
        // a sheet, a picture or a menu over the feed, another place or a pushed screen: not in front
        guard !covered, UIApplication.shared.applicationState == .active, let scroll, let content, let window = scroll.window,
              window.rootViewController?.presentedViewController == nil else { return away() }
        // what the bars leave free
        let free = scroll.bounds.inset(by: scroll.adjustedContentInset)
        let origin = content.convert(CGPoint.zero, to: scroll)
        let drawn = rows.values.map { x in
            let f = x.frame.offsetBy(dx: origin.x, dy: origin.y)
            return OnShow.Drawn(id: x.row.id, channel: x.row.channel, at: x.row.message.at, height: f.height,
                                visible: max(0, min(f.maxY, free.maxY) - max(f.minY, free.minY)))
        }
        let more = shown.look(ms: clock, front: true, viewport: free.height, drawn: drawn)
        if TownReader.probing {
            let lines = drawn.filter { $0.visible > 0 }.sorted { $0.at < $1.at }.map { x in
                let words = rows[x.id]?.row.message.text.split(separator: "\n").first.map(String.init) ?? ""
                let on = OnShow.isOnShow(height: x.height, visible: x.visible, viewport: free.height)
                return "\(words)|\(Int(x.height))|\(Int(x.visible))|\(on ? 1 : 0)|\(shown.seen.contains(x.id) ? 1 : 0)"
            }
            measured = (["list|\(Int(free.height))"] + lines).joined(separator: "\n")
        }
        guard !more.isEmpty else { return }
        let d = model.derive, read = model.readState, now = Int.now
        for c in more { if let at = shown.mark(c, d, read: read, now: now) { model.markTownRead(c, upTo: at) } }
    }

    /// The feed is covered or left: every message's second starts again.
    func away() { measured = "covered"; _ = shown.look(ms: clock, front: false, viewport: 0, drawn: []) }

    private var clock: Int { Int(ProcessInfo.processInfo.systemUptime * 1000) }
}

/// Lies behind the feed's rows, as large as all of them.
private struct ContentMark: UIViewRepresentable {
    let made: (UIView) -> Void
    func makeUIView(context: Context) -> UIView {
        let v = UIView()
        v.isUserInteractionEnabled = false
        v.isAccessibilityElement = false
        made(v)
        return v
    }
    func updateUIView(_ v: UIView, context: Context) { made(v) }
}

/// The feed's own place for its rows' frames.
private let townSpace = "town-feed"

struct TownFeed: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.openChannel) private var openChannel
    let pick: (String?) -> Void
    static let page = 150
    @State private var limit = TownFeed.page
    @State private var feedPos = FeedPosition()
    @State private var reader = TownReader()
    @State private var measured = ""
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
                .coordinateSpace(.named(townSpace))
                .background(ScrollViewFinder { feedPos.scrollView = $0 })
                .background(ContentMark { reader.content = $0 })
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
            .bottomBar { composer(d, channels) }
            .topBar {
                VStack(spacing: 0) {
                    TownChips(on: nil, pick: pick)
                    if model.offerPush { PushOffer() }
                }
            }
        }
        // what counts as read: only while this screen is in front (a pushed one cancels it)
        .task {
            reader.away() // back from a pushed screen
            while !Task.isCancelled {
                reader.look(model, feedPos.scrollView, covered: thread != nil || actionsFor != nil || editing != nil || proposeSite != nil)
                if TownReader.probing, measured != reader.measured { measured = reader.measured }
                try? await Task.sleep(nanoseconds: 500_000_000)
            }
        }
        .overlay(alignment: .topLeading) {
            if TownReader.probing {
                Color.clear.frame(width: 1, height: 1).accessibilityElement()
                    .accessibilityIdentifier("town-on-show").accessibilityLabel(measured)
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
            // MSG-117: this screen has no menu under its bar, so what can be added is up here
            if let g = d.townWriteIn(channels.map(\.id)), AddHereItems.offered(model, g.id) {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu { AddHereItems(id: g.id) } label: { Image(systemName: "plus") }
                        .menuOrder(.fixed)
                        .accessibilityLabel("Add…").accessibilityIdentifier("town-add")
                }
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
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(townSpace)) } action: { reader.place(r, $0) }
            .onDisappear { reader.gone(r) }
            .id(m.id)
    }

    @ViewBuilder private func composer(_ d: Derive, _ channels: [Channel]) -> some View {
        if model.guestReading {
            GuestBar(group: channels.first?.id ?? generalId)
        } else if let g = d.townWriteIn(channels.map(\.id)), !model.locked(g.id) {
            Composer(group: g.id, placeholder: "Message " + model.townName(g), canAnnounce: d.runsGroup(g), draftKey: "c:" + g.id) { text, attachments, announce in
                model.post(text, in: g.id, attachments: attachments, announce: announce, topic: nil)
                feedPos.toEnd(animated: true, mine: true)
            }
            .id(g.id) // another channel: its own draft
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
