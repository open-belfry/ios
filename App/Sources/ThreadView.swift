import BelfryCore
import SwiftUI

// A thread's own screen ("Open thread"; Reply opens it with its box focused, as the web chat
// does since chat-source 85ede89), and the search sheet of a channel (this channel or all).

struct ThreadView: View {
    @EnvironmentObject var model: AppModel
    let group: String
    let rootId: String
    var focusReply = false
    /// A reply to centre and flash: a message link led to it (board channels/message-link).
    var focusId: String? = nil
    @State private var flash: String?
    /// Layout callbacks write here, never view state (see ChannelView).
    @State private var feedPos = FeedPosition()
    @State private var actionsFor: Message?
    @State private var editing: Message?
    @State private var focusBox = 0

    var body: some View {
        // an e-mail of a shared inbox: its thread's own screen (SPEC 19.33)
        if let t = model.derive.mailThread(group, of: rootId) {
            MailThreadView(group: group, threadId: t.id, focusReply: focusReply)
        } else {
            plain
        }
    }

    @ViewBuilder private var plain: some View {
        let _ = model.version
        let d = model.derive
        let root = d.message(group, rootId)
        let replies = d.threadReplies(group, rootId)
        ScrollViewReader { proxy in
            ScrollView {
                // MSG-107: the date line between days
                let dayStarts = DayStarts.of(([root].compactMap { $0 } + replies).map { ($0.ev.id, $0.ev.createdAt) })
                LazyVStack(alignment: .leading, spacing: 10) {
                    if let root {
                        if dayStarts.contains(root.ev.id) { DaySeparator(at: root.ev.createdAt) }
                        MessageRow(m: root, group: group, first: true, reactions: d.reactions(group)[root.id] ?? [], thread: nil, threadOpen: false,
                                   announce: d.isAnnouncement(root, d.group(group)), todo: d.todosBySource(group)[root.id], opened: true,
                                   onThread: {}, onOpenThread: {}, onReply: {}, onHold: { hold(root) })
                        HStack {
                            Text(replies.isEmpty ? "No replies yet" : "\(replies.count) \(replies.count == 1 ? "reply" : "replies")")
                                .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                            VStack { Divider() }
                        }
                        .padding(.horizontal)
                    } else {
                        ContentUnavailableView("This message is gone", systemImage: "bubble.left")
                    }
                    ForEach(replies) { r in
                        if dayStarts.contains(r.ev.id) { DaySeparator(at: r.ev.createdAt) }
                        ReplyRow(group: group, r: r, flash: flash == r.id) { hold(r) }.padding(.horizontal).id(r.id)
                    }
                    TypingBubble(center: model.typing, place: Typing.place(group: group, root: rootId), faces: true) { active in
                        if active && feedPos.atBottom { feedPos.toEnd(animated: true) }
                    }
                    .padding(.horizontal, 16)
                    // the end (the composer sits under the scroll view)
                    Color.clear.frame(height: 1).id("bottom")
                }
                .padding(.vertical, 8)
                // the scroll view itself, for `FeedPosition.settleAtEnd`
                .background(ScrollViewFinder { feedPos.scrollView = $0 })
            }
            .initialScrollAnchorBottom()
            .feedScroll(feedPos, proxy)
            // as the channel: never resting below the last reply. Typing "@" opened the picker
            // over the composer and the thread went blank (Xavier's recording, 2026-12-07).
            .trackAtBottom(feedPos)
            .stickToEnd(feedPos) { focusId == nil }
            // scrolling takes the keyboard away, as in the channel (Xavier, 2026-12-08)
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: replies.count) { _, _ in
                if flash != nil { return }
                feedPos.toEnd(animated: true)
                model.markThreadRead(group, rootId)
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { _ in
                // no atBottom check here: the keyboard shrinks the feed first, which already reads as "not at the end"
                if focusId == nil { feedPos.settle { feedPos.toEnd() } }
            }
            .onAppear {
                model.markThreadRead(group, rootId)
                if let focusId, replies.contains(where: { $0.id == focusId }) {
                    // the reply the link names: centred, flashed for about 2 s
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                        feedPos.leaveEnd()
                        withAnimation { proxy.scrollTo(focusId, anchor: .center) }
                        flash = focusId
                        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { withAnimation(.easeOut(duration: 0.5)) { flash = nil } }
                    }
                } else {
                    DispatchQueue.main.async { feedPos.toEnd() }
                }
            }
        }
        .bottomBar {
            if model.guestReading {
                GuestBar(group: group)
            } else if model.locked(group) {
                ArchivedFooter()
            } else if model.readsOnly(group), let g = model.group(group) {
                AskToJoinFoot(group: g)
            } else if let root {
                Composer(group: group, placeholder: replies.isEmpty ? "Reply (starts a thread)" : "Reply in the thread", autoFocus: focusReply, threadMode: true, focusTrigger: focusBox, draftKey: "t:\(group):\(rootId)", typingRoot: rootId) { text, files, _ in
                    model.reply(text, in: group, to: root, attachments: files)
                }
            }
        }
        .navigationTitle("Thread")
        // one shape: two lines, the beginning of the first message, then 👥 · 💬
        .toolbar {
            ToolbarItem(placement: .principal) {
                OneHeader(title: ChannelHeaderItems.threadTitle(model, group: group, root: rootId),
                          items: ChannelHeaderItems.thread(model, group: group, root: rootId), chevron: false,
                          typingPlace: Typing.place(group: group, root: rootId))
                    .allowsHitTesting(false)
                    .accessibilityIdentifier("thread-header")
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $actionsFor) { m in
            MessageActions(m: m, group: group, onReply: {}, onOpenThread: {}, onEdit: { editing = m })
        }
        .sheet(item: $editing) { m in EditSheet(m: m, group: group) }
        .environment(\.messageMenu, MessageMenuHandlers(
            reply: { _ in focusBox += 1 },
            openThread: { _ in },
            edit: { m in editing = m },
            sheet: { m, delete in model.launchDelete = delete; actionsFor = m }))
        .onChange(of: actionsFor != nil || editing != nil) { _, open in if open { hideKeyboard() } }
    }

    func hold(_ m: Message) { if model.guestReading { model.joinAsked = true } else if !model.locked(group) { actionsFor = m } }
}

/// Search this channel or all (accent-folded words; tap a result to see it in its channel).
struct ChannelSearch: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let channel: String
    /// A screen (the menu's row): its field is the list's first row; else the magnifier's sheet.
    var pushed = false
    let open: (String, String) -> Void
    @State private var query = ""
    @State private var everywhere = false
    @State private var searchPresented = false

    var body: some View {
        if pushed {
            results.navigationTitle("Search").navigationBarTitleDisplayMode(.inline)
        } else {
            NavigationStack {
                results
                    .searchable(text: $query, isPresented: $searchPresented, placement: .navigationBarDrawer(displayMode: .always), prompt: everywhere ? "Search all channels" : "Search this channel")
                    .navigationTitle("Search")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
                    .onAppear {
                        if model.launch.screen == "chsearch" && query.isEmpty { query = "ladder" }
                        focusSoon(model) { searchPresented = true }
                    }
            }
        }
    }

    private var results: some View {
        let hits = model.derive.search(query, channel: everywhere ? nil : channel)
        let words = fold(query).split(whereSeparator: { $0.isWhitespace }).map(String.init)
            return List {
                if pushed {
                    ListSearchField(text: $query, prompt: everywhere ? "Search all channels" : "Search this channel", id: "channel-search", focusOnOpen: true)
                        .listRowBackground(Color.clear).listRowInsets(EdgeInsets())
                }
                Section {
                    Picker("Where", selection: $everywhere) {
                        Text("This channel").tag(false)
                        Text("All channels").tag(true)
                    }
                    .pickerStyle(.segmented)
                }
                if !words.isEmpty {
                    Section(hits.isEmpty ? "Nothing found" : "\(hits.count == 200 ? "200+" : String(hits.count)) \(hits.count == 1 ? "result" : "results")") {
                        ForEach(hits, id: \.m.id) { h in
                            Button { open(h.groupId, h.m.id) } label: {
                                HStack(alignment: .top, spacing: 10) {
                                    Avatar(pubkey: h.m.pubkey, size: 30).faceOpens(h.m.pubkey)
                                    VStack(alignment: .leading, spacing: 2) {
                                        HStack {
                                            Text(model.name(h.m.pubkey)).font(.subheadline.bold())
                                            if everywhere, let g = model.group(h.groupId) { Text(g.label).font(.caption).foregroundStyle(.secondary) }
                                            Spacer()
                                            Text(Format.short(h.m.at)).font(.caption2).foregroundStyle(.secondary)
                                        }
                                        Text(marked(model.derive.plainLine(h.m.text), words)).font(.subheadline).lineLimit(3)
                                    }
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .scrollDismissesKeyboard(.immediately)
    }

    /// The words found, marked (bold, bronze), accents and case ignored.
    func marked(_ text: String, _ words: [String]) -> AttributedString {
        var a = AttributedString(text)
        let folded = fold(text)
        guard folded.count == text.count else { return a }
        for w in words where !w.isEmpty {
            var from = folded.startIndex
            while let r = folded.range(of: w, range: from..<folded.endIndex) {
                let lo = folded.distance(from: folded.startIndex, to: r.lowerBound)
                let len = folded.distance(from: r.lowerBound, to: r.upperBound)
                let s = a.index(a.startIndex, offsetByCharacters: lo)
                let e = a.index(s, offsetByCharacters: len)
                a[s..<e].foregroundColor = .brand
                a[s..<e].inlinePresentationIntent = .stronglyEmphasized
                from = r.upperBound
            }
        }
        return a
    }
}
