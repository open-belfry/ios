import BelfryCore
import SwiftUI

// One message in the feed, and what hangs off it: cards (pod, proposal, event, e-mail), the
// "edited" mark, topic chips, the to-do mark, reactions, the thread chip + "Open thread", outbox
// states; the inline thread, resurfaced threads and join lines.

struct MessageRow: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.openChannel) private var openChannel
    let m: Message
    let group: String
    let first: Bool
    let reactions: [Reaction]
    let thread: ThreadInfo?
    let threadOpen: Bool
    let announce: Bool
    var todo: TodoTask?
    var pinned = false
    var openTopic: String?
    var flash = false
    /// The message opened on its own screen (its thread): its action buttons show there, and a tap
    /// on it opens nothing (MSG-113).
    var opened = false
    /// Its channel after the time (the town's feed, where every channel is); a tap picks it.
    var place: String?
    var onPlace: () -> Void = {}
    let onThread: () -> Void
    let onOpenThread: () -> Void
    let onReply: () -> Void
    let onHold: () -> Void
    var onTopic: (String) -> Void = { _ in }
    @Environment(\.messageMenu) private var menu
    @State private var tapped = 0
    /// Where the face, the name and the channel's name are in the row (a reference: writing it
    /// never redraws).
    @State private var zones = TapZones()

    /// My message's mark after its time: clock / ! while it is not out, else ✓ (the receipts come next).
    @ViewBuilder private func ownMark(_ p: OutboxItem?) -> some View {
        if let p {
            if p.status == .failed { FailedSendLine(id: p.localId, tries: p.tries) { model.discard(p.localId) } }
            else { SendLineView(id: p.localId, tries: p.tries) { model.discard(p.localId) } }
        } else {
            SendMarkButton(mark: model.channelReceiptMark(group, m), id: m.id, group: group,
                           openAtStart: ReceiptsScreen.take(model.launch.screen, m))
        }
    }

    /// The line over a group's or a topic's card (canvas Cards onb-town-group / onb-town-topic):
    /// "created the group Sourdough starters", "created the topic #tool-library".
    private func createdLine(_ m: Message) -> String? {
        switch m.special {
        case .topicCard(let c): return "created the topic #" + c
        case .podCard(let p):
            guard let g = model.group(p), g.named else { return nil }
            return "created the group " + g.name
        default: return nil
        }
    }

    var body: some View {
        if case .cardLine(let id) = m.special { cardLine(id) } else { row.onAppear { StartMarks.reached(.message) } }
    }

    /// "You created the group from card K7Q2MX · 9:41 AM" (canvas Cards onb-group-done / onb-topic-done).
    private func cardLine(_ id: String?) -> some View {
        let who = m.pubkey == model.me ? "You" : model.name(m.pubkey)
        let what = BelfryCore.Group.typeOf(group) == .pod ? "group" : "topic"
        return Text(who + " created the \(what)" + (id.map { " from card " + $0 } ?? " from a printed card") + " · " + Format.time(m.at))
            .font(.footnote).foregroundStyle(.secondary)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
            .accessibilityIdentifier("card-line")
    }

    private var row: some View {
        let _ = LoopWatch.tick("MessageRow")
        let d = model.derive
        let pending = model.pending(m.id)
        return HStack(alignment: .top, spacing: 10) {
            if first {
                Avatar(pubkey: m.pubkey, size: 36).tapZone(.person, zones)
            } else { Color.clear.frame(width: 36, height: 1) }
            VStack(alignment: .leading, spacing: 4) {
                if first {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(d.nameOver(m)).font(.subheadline.weight(.semibold)).lineLimit(1).tapZone(.person, zones)
                        AgentTag(pubkey: m.pubkey)
                        Text(Format.time(m.ev.createdAt)).font(.caption).foregroundStyle(.secondary)
                        if let place {
                            Text(place).font(.caption).foregroundStyle(.secondary).lineLimit(1).tapZone(.place, zones)
                        }
                        // the ticks: the time and one mark on my own messages (no mark on activity lines)
                        if m.ev.pubkey == model.me, m.special == .none { ownMark(pending) }
                        if case .memberMail = m.special { Text("via e-mail").font(.caption2).foregroundStyle(.secondary) }
                        if announce { Label("Announcement", systemImage: "megaphone").font(.caption2.weight(.semibold)).foregroundStyle(Color.brand) }
                        if pinned { Image(systemName: "pin").font(.caption2).foregroundStyle(.secondary).accessibilityLabel("Pinned") }
                    }
                }
                if let created = createdLine(m) ?? m.created.map({ "Created " + $0 }) {
                    Text(created).font(.caption).foregroundStyle(.secondary)
                }
                SpecialBody(m: m, group: group)
                MessageButtonsView(m: m, group: group, feed: !opened)
                if !m.eventRefs.isEmpty {
                    ForEach(m.eventRefs, id: \.self) { r in EventCardView(ref: r) }
                }
                MediaBlock(media: m.media).environment(\.pictureBleed, 26)   // the row's 16 + the 10 before its trailing Spacer
                // MSG-111: folded at its author's `---`: the pictures stay, then Show more
                if case .none = m.special { AuthorFoldButton(id: m.id, text: m.text) }
                if let e = m.edited { Text("edited").font(.caption2).foregroundStyle(.secondary).accessibilityLabel("Edited \(Format.ago(e))") }
                let extra = d.extraTopics(m, openTopic: openTopic)
                if !extra.isEmpty {
                    FlowRow(spacing: 4) {
                        ForEach(extra, id: \.self) { t in
                            Button { onTopic(t) } label: { Chip(text: "#" + t, tint: .brand) }.buttonStyle(.plain)
                        }
                    }
                }
                if !reactions.isEmpty {
                    ReactionBar(reactions: reactions) { emoji in
                        if model.locked(group) { return } // archived: read only
                        model.toggleReaction(emoji, on: m, in: group); tapped += 1
                    }
                }
                if let thread, thread.count > 0 {
                    // replies always open the thread's own screen (web 9cbb1cb)
                    Button(action: onOpenThread) {
                        HStack(spacing: 6) {
                            HStack(spacing: -6) {
                                ForEach(thread.who.prefix(3), id: \.self) {
                                    Avatar(pubkey: $0, size: 20).overlay(Circle().stroke(Color(uiColor: .systemBackground), lineWidth: 1.5))
                                }
                            }
                            Text("\(thread.count) \(thread.count == 1 ? "reply" : "replies")").font(.footnote.weight(.semibold)).foregroundStyle(Color.brand)
                            Text(Format.short(thread.last)).font(.footnote).foregroundStyle(.secondary)
                            let fresh = model.readSync == nil ? 0 : d.unreadInThread(group, m.id, model.readState, now: Int.now)
                            if fresh > 0 { Text("· \(fresh) new").font(.footnote.weight(.semibold)).foregroundStyle(.primary) }
                            Image(systemName: "chevron.right").font(.caption2.weight(.semibold)).foregroundStyle(.tertiary)
                        }
                        .padding(.vertical, 2)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(thread.count) \(thread.count == 1 ? "reply" : "replies"). Open the thread")
                }
                // a message under the first of a run has no header: its time and mark here, while it is not out
                if let p = pending, !first || m.ev.pubkey != model.me || m.special != .none {
                    HStack(spacing: 4) {
                        Text(Format.time(m.ev.createdAt)).font(.caption2).foregroundStyle(.secondary)
                        if p.status == .failed {
                            FailedSendLine(id: p.localId, tries: p.tries) { model.discard(p.localId) }
                        } else {
                            SendLineView(id: p.localId, tries: p.tries) { model.discard(p.localId) }
                        }
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal)
        .padding(.top, first ? 8 : 2)
        .padding(.bottom, 2)
        .opacity(pending == nil ? 1 : 0.65)
        .background(flash ? Color.flash : announce ? Color.brand.opacity(0.06) : .clear)
        .contentShape(Rectangle())
        .sensoryFeedback(.selection, trigger: tapped)
        // MSG-113: a tap anywhere on a message opens it, to answer or to act. Links, mentions,
        // pictures, cards, reactions and Show more are controls of their own and keep their tap;
        // the system tells a tap from the end of a scroll and from the long press (the menu).
        // ONE gesture for the row, by where the finger was: with a gesture of their own the small
        // name and channel name took taps meant for the words under them (a profile opened instead
        // of the thread, 2026-12-25; a hold near the name did it on 19 Nov).
        .coordinateSpace(name: TapZones.space)
        .gesture(SpatialTapGesture(coordinateSpace: .named(TapZones.space)).onEnded { tap in
            switch first ? zones.at(tap.location) : nil {
            case .person?: model.openProfile = m.pubkey
            case .place?: onPlace()
            case nil: if !opened, pending == nil { onOpenThread() }
            }
        })
        .accessibilityElement(children: .combine)
        .accessibilityAction(named: "Open the profile") { model.openProfile = m.pubkey }
        .accessibilityAction(named: "Open") { if !opened, pending == nil { onOpenThread() } }
        .messageMenu(m, group: group, handlers: menu, guest: model.guestReading || model.locked(group), hold: onHold)
        .accessibilityIdentifier("message-row")
        .accessibilityHint("Touch and hold for actions")
    }
}

/// The parts of a message's row that do something else than open it, by their exact frames.
@MainActor final class TapZones {
    enum Zone { case person, place }
    static let space = "message-row"
    private var frames = [String: (zone: Zone, frame: CGRect)]()
    func set(_ key: String, _ zone: Zone, _ frame: CGRect) { frames[key] = (zone, frame) }
    /// The zone P is in, no wider than what is drawn.
    func at(_ p: CGPoint) -> Zone? { frames.values.first { $0.frame.contains(p) }?.zone }
}

private struct TapZoneFrame: ViewModifier {
    let zone: TapZones.Zone
    let zones: TapZones
    @State private var key = UUID().uuidString
    func body(content: Content) -> some View {
        content.onGeometryChange(for: CGRect.self) { $0.frame(in: .named(TapZones.space)) } action: { zones.set(key, zone, $0) }
    }
}

private extension View {
    func tapZone(_ zone: TapZones.Zone, _ zones: TapZones) -> some View { modifier(TapZoneFrame(zone: zone, zones: zones)) }
}

/// Next to an agent's name wherever it writes (web 683c974): "<member>'s agent" or "Agent".
struct AgentTag: View {
    @EnvironmentObject var model: AppModel
    let pubkey: String
    var body: some View {
        let d = model.derive
        if let owner = d.agentOwner(pubkey) {
            Chip(text: owner == model.me ? "Your agent" : "\(model.realNameOrKey(owner))'s agent", icon: "sparkles")
        } else if d.isAgent(pubkey) {
            Chip(text: "Agent", icon: "sparkles")
        }
    }
}

/// What the text part of a message shows: plain text, or an e-mail / inbox / sent-as card.
struct SpecialBody: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.openChannel) private var openChannel
    let m: Message
    let group: String

    var body: some View {
        switch m.special {
        case .podCard(let pid):
            // open / archived (greyed, opens read only) / deleted (greyed, not a button), SPEC 19.30
            GroupCard(id: pid, text: m.text)
        case .proposalCard(let pid):
            let p = model.derive.proposalFor(pid)
            Button { openChannel(pid, nil) } label: {
                CardFrame {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack { Image(systemName: "doc.text"); Text(p?.title ?? model.group(pid)?.name ?? "A proposal").font(.subheadline.weight(.semibold)) }
                        if let p, !p.summary.isEmpty { Text(p.summary).font(.caption).foregroundStyle(.secondary).lineLimit(2) }
                        if let p {
                            HStack(spacing: 6) {
                                Chip(text: p.status.label, tint: p.votingNow ? .brand : .secondary)
                                Text("version \(p.version)").font(.caption2).foregroundStyle(.secondary)
                                if p.votingNow { Text("\(p.tally["yes"] ?? 0) yes · \(p.tally["no"] ?? 0) no").font(.caption2).foregroundStyle(.secondary) }
                            }
                        }
                    }
                }
            }.buttonStyle(.plain)
        case .topicCard(let channel):
            TopicCardView(channel: channel, by: m.pubkey, text: m.text)
        case .cardLine:
            EmptyView() // drawn by MessageRow as a line
        case .eventCard(let coord):
            EventCardView(ref: EventRef(coord: coord))
        case .memberMail(let subject, _):
            VStack(alignment: .leading, spacing: 4) {
                if !subject.isEmpty { Text(subject).font(.subheadline.weight(.semibold)) }
                if !m.body.isEmpty { MarkdownText(text: m.body) }
            }
        case .inboxCard, .sentAsChannel:
            InboxCardView(m: m, group: group)
        case .none:
            if !m.text.isEmpty {
                LongMessage(id: m.id, text: m.text, part: { AnyView(MessageText(text: $0, shownEvents: m.eventRefs)) }) { MessageText(text: m.text, shownEvents: m.eventRefs) }
                if let p = model.preview(of: m) { LinkPreviewCard(p: p) }
            }
        }
    }
}

/// An e-mail from outside or what went out, where one shows outside its thread (a search
/// result, an old reply's root): as a message with its tag (SPEC 19.33, round 6).
struct InboxCardView: View {
    @EnvironmentObject var model: AppModel
    let m: Message
    let group: String
    var body: some View {
        let d = model.derive
        if let it = d.mailIn(m) ?? d.mailOut(m) { MailEntryRow(it: it, alias: d.mailLocal(group), group: group).padding(.horizontal, -16) }
    }
}

struct CardFrame<Content: View>: View {
    var tint: Color = .secondary
    @ViewBuilder let content: () -> Content
    var body: some View {
        content()
            .padding(10)
            .frame(maxWidth: 420, alignment: .leading)
            .background(tint.opacity(0.07), in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(tint.opacity(0.25)))
    }
}

/// An event's card (Belfry event or older session): date chip, title, place, my state.
struct EventCardView: View {
    @EnvironmentObject var model: AppModel
    let ref: EventRef

    var body: some View {
        let d = model.derive
        let e = ref.coord.flatMap { d.calEvent($0) } ?? ref.link.flatMap { d.eventByLink($0) }
        Button { model.openEvent = e?.coord ?? ref.link } label: {
            CardFrame {
                if let e {
                    HStack(alignment: .top, spacing: 10) {
                        DateChip(at: e.start)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(e.title).font(.subheadline.weight(.semibold)).lineLimit(2)
                            Text(e.allDay ? "All day" : d.lineWhen(e)).font(.caption).foregroundStyle(.secondary)
                            if let l = e.location, !l.isEmpty { Text(l).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                            HStack(spacing: 6) {
                                if e.status == .cancelled { Chip(text: "Cancelled", tint: .red) }
                                if let s = d.stateLabel(e) { Chip(text: s, tint: .brand) }
                                if e.meeting {
                                    Text("Meeting · \(d.meetingCount(e)) people").font(.caption2).foregroundStyle(.secondary)
                                } else if e.going > 0 {
                                    Text("\(e.going) going").font(.caption2).foregroundStyle(.secondary)
                                }
                            }
                        }
                        Spacer(minLength: 0)
                    }
                } else {
                    Label("An event", systemImage: "calendar").font(.subheadline).foregroundStyle(.secondary)
                }
            }
        }
        .buttonStyle(.plain)
    }
}

struct DateChip: View {
    let at: Int
    var body: some View {
        let date = Date(timeIntervalSince1970: TimeInterval(at))
        VStack(spacing: 0) {
            Text(date.formatted(.dateTime.month(.abbreviated)).uppercased()).font(.caption2.weight(.bold)).foregroundStyle(Color.brand)
            Text(date.formatted(.dateTime.day())).font(.title3.weight(.semibold))
        }
        .frame(width: 44, height: 44)
        .background(.background, in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(.quaternary))
        .accessibilityHidden(true)
    }
}

struct ReactionBar: View {
    @EnvironmentObject var model: AppModel
    let reactions: [Reaction]
    let toggle: (String) -> Void
    /// MSG-23: a long press on a chip shows who reacted with it, and when
    @State private var showing: String?
    @MainActor static var launched = false

    var body: some View {
        FlowRow(spacing: 6) {
            ForEach(reactions, id: \.emoji) { r in
                Button { toggle(r.emoji) } label: {
                    // the emoji at reading size, its count beside it: a chip a thumb can hit
                    HStack(spacing: 5) {
                        Text(r.emoji).font(.body)
                        Text("\(r.who.count)").font(.subheadline.weight(.semibold)).monospacedDigit()
                    }
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .frame(minHeight: 32)
                        .background(r.mine != nil ? Color.brand.opacity(0.15) : Color.secondary.opacity(0.12), in: Capsule())
                        .overlay(Capsule().stroke(r.mine != nil ? Color.brand : .clear, lineWidth: 1))
                }
                .buttonStyle(.plain)
                // the chip's own menu: who reacted (a row opens the profile), then all reactions in the
                // sheet. A menu, not a long-press gesture: the innermost context menu always wins over
                // the message's, a gesture raced it (main run 46259821557 opened the message's menu)
                .contextMenu {
                    ForEach(r.newestFirst.prefix(10).map(\.pubkey), id: \.self) { pk in
                        Button { model.openProfile = pk } label: { Text(pk == model.me ? "You" : model.name(pk)) }
                    }
                    Divider()
                    Button { hideKeyboard(); showing = r.emoji } label: { Label("All reactions", systemImage: "face.smiling") }
                }
                .accessibilityLabel("\(r.emoji), \(r.who.count). \(r.who.map(model.name).joined(separator: ", "))")
                .accessibilityAddTraits(r.mine != nil ? .isSelected : [])
                .accessibilityAction(named: "Who reacted") { showing = r.emoji }
                .accessibilityIdentifier("reaction-chip")
            }
        }
        .sheet(item: Binding(get: { showing.map(ReactorsPick.init) }, set: { showing = $0?.emoji })) { p in
            ReactorsSheet(reactions: reactions, start: p.emoji).noPull()
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        // screenshots: the first message with several reactions shows its sheet (once)
        .task {
            guard model.launch.screen == "reactors", reactions.count > 1, !ReactionBar.launched else { return }
            ReactionBar.launched = true
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            showing = reactions[0].emoji
        }
    }
}

struct ReactorsPick: Identifiable { let emoji: String; var id: String { emoji } }

/// Who reacted with an emoji, and when (MSG-23): one row per person (face, name, the time of their
/// reaction), newest first, me as "You"; the emojis as tabs with their counts when there are several.
struct ReactorsSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let reactions: [Reaction]
    @State var emoji: String

    init(reactions: [Reaction], start: String) {
        self.reactions = reactions
        _emoji = State(initialValue: start)
    }

    var body: some View {
        NavigationStack {
            List {
                if reactions.count > 1 {
                    Picker("Reaction", selection: $emoji) {
                        ForEach(reactions, id: \.emoji) { r in Text("\(r.emoji) \(r.who.count)").tag(r.emoji) }
                    }
                    .pickerStyle(.segmented)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
                    .accessibilityIdentifier("reactors-tabs")
                }
                Section {
                    ForEach((reactions.first { $0.emoji == emoji }?.newestFirst ?? []), id: \.pubkey) { p in
                        Button {
                            dismiss()
                            if p.pubkey != model.me { DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { model.openProfile = p.pubkey } }
                        } label: { row(p.pubkey, p.at) }
                        .buttonStyle(.plain)
                    }
                }
            }
            .listStyle(.insetGrouped)
            // boards channels/react-sheet, react-dm-single: "Reactions" with tabs; one emoji: "❤️ · 2"
            .navigationTitle(reactions.count > 1 ? "Reactions" : "\(emoji) · \(reactions.first?.who.count ?? 0)")
            .navigationBarTitleDisplayMode(.inline)
        }
        .accessibilityIdentifier("reactors-sheet")
    }

    private func row(_ pk: String, _ at: Int?) -> some View {
        HStack(spacing: 12) {
            Avatar(pubkey: pk, size: 36)
            Text(pk == model.me ? "You" : model.name(pk)).font(.body).lineLimit(1)
            Spacer(minLength: 8)
            if let at { Text(ReactorsSheet.when(at)).font(.subheadline).foregroundStyle(.secondary) }
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    /// "Just now", "12 min ago", "2 h ago" today, "Yesterday", then a date ("Nov 27").
    static func when(_ at: Int, now: Date = Date()) -> String { ReactorsWhen.text(at, now: now) }
}

struct MediaView: View {
    @EnvironmentObject var model: AppModel
    let media: Media
    /// The message's media: the lightbox swipes through its photos.
    var all: [Media] = []
    var body: some View {
        if MediaBlock.shows(media), let url = URL(string: media.url) {
            // the size from imeta `dim` when known: no jump when the picture arrives
            let ratio: CGFloat? = (media.w ?? 0) > 0 && (media.h ?? 0) > 0 ? CGFloat(media.w!) / CGFloat(media.h!) : nil
            CachedImage(url: url) { phase in
                switch phase {
                case .success(let img): img.resizable().scaledToFit()
                // a picture that can't be loaded is a file row
                case .failure: fileRow(url)
                default:
                    if ratio != nil { Color.secondary.opacity(0.12) } else { ProgressView().frame(height: 120) }
                }
            }
            .aspectRatio(ratio, contentMode: .fit)
            .frame(maxWidth: 280, maxHeight: 280, alignment: .leading)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .contentShape(Rectangle())
            .onTapGesture {
                let photos = (all.isEmpty ? [media] : all).filter(MediaBlock.shows).map(\.url)
                hideKeyboard()
                model.lightbox = Lightbox(urls: photos, index: photos.firstIndex(of: media.url) ?? 0)
            }
            .accessibilityLabel(media.name ?? "Photo")
            .accessibilityAddTraits(.isButton)
            .accessibilityHint("Opens the photo")
        } else if media.mime.hasPrefix("audio/") {
            AudioRow(media: media)
        } else if let url = URL(string: media.url), url.scheme == "https" {
            fileRow(url)
        } else if media.isImage {
            Label(media.name ?? "Photo", systemImage: "photo").foregroundStyle(.secondary)
        }
    }

    /// A file by its name: a tap opens it (a web address only).
    @ViewBuilder private func fileRow(_ url: URL) -> some View {
        if url.scheme == "https" {
            Link(destination: url) {
                Label(media.isImage ? (media.name.map { $0 + " · " } ?? "") + "Picture · couldn't be opened" : media.name ?? "File", systemImage: media.isImage ? "photo" : "doc")
            }
            .font(.callout)
        } else {
            Label(media.name ?? "Photo", systemImage: "paperclip").font(.callout).foregroundStyle(.secondary)
        }
    }
}

/// The latest three replies under a message, "Show N earlier", a reply box and "Open thread".
struct InlineThread: View {
    @EnvironmentObject var model: AppModel
    let group: String
    let root: Message
    let onOpen: () -> Void
    let onHold: (Message) -> Void
    let onHide: () -> Void
    @State private var all = false

    var body: some View {
        let (shown, hidden) = model.derive.inlineThread(group, root.id, showAll: all)
        VStack(alignment: .leading, spacing: 8) {
            if hidden > 0 {
                Button("Show \(hidden) earlier \(hidden == 1 ? "reply" : "replies")") { withAnimation { all = true } }
                    .font(.caption.weight(.semibold))
            }
            ForEach(shown) { r in ReplyRow(group: group, r: r, feed: true, onHold: { onHold(r) }) }
            if !model.guestReading && !model.locked(group) {
                // a 1111 like a thread reply (the lead, 2026-12-14): files, and the thread's own draft
                Composer(group: group, placeholder: shown.isEmpty ? "Reply (starts a thread)" : "Reply in the thread", compact: true,
                         threadMode: true, draftKey: "t:\(group):\(root.id)") { text, files, _ in
                    model.reply(text, in: group, to: root, attachments: files)
                }
            }
            HStack(spacing: 16) {
                Button("Hide", action: onHide)
                Button(action: onOpen) { HStack(spacing: 2) { Text("Open thread"); Image(systemName: "chevron.right") } }
            }
            .font(.caption.weight(.semibold))
        }
        .padding(10)
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 12))
        .overlay(alignment: .leading) { Rectangle().fill(Color.brand.opacity(0.5)).frame(width: 2).padding(.vertical, 8) }
        .padding(.leading, 56)
        .padding(.trailing)
        .padding(.vertical, 4)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Thread")
    }
}

struct ReplyRow: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.messageMenu) private var menu
    var group = ""
    let r: Message
    /// Under its message in a channel's feed: no action buttons there (MSG-113).
    var feed = false
    /// A message link led here.
    var flash = false
    let onHold: () -> Void
    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            // a reply reads like any message: the same sizes (Xavier, 2026-11-20)
            Avatar(pubkey: r.ev.pubkey, size: 30).faceOpens(r.ev.pubkey)
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(model.name(r.ev.pubkey)).font(.subheadline.weight(.semibold)).lineLimit(1)
                    AgentTag(pubkey: r.ev.pubkey)
                    Text(Format.time(r.ev.createdAt)).font(.caption).foregroundStyle(.secondary)
                    if r.edited != nil { Text("edited").font(.caption2).foregroundStyle(.secondary) }
                    if let p = model.pending(r.id) {
                        if p.status == .failed { FailedSendLine(id: p.localId, tries: p.tries, font: .caption2) { model.discard(p.localId) } }
                        else { SendLineView(id: p.localId, tries: p.tries, font: .caption2, icon: false) { model.discard(p.localId) } }
                    } else if r.ev.pubkey == model.me {
                        let g = group.isEmpty ? (r.ev.tag("h") ?? "") : group
                        SendMarkButton(mark: model.channelReceiptMark(g, r), id: r.id, group: g)
                    }
                }
                if !r.text.isEmpty {
                    LongMessage(id: r.id, text: r.text, part: { AnyView(MessageText(text: $0, shownEvents: r.eventRefs)) }) { MessageText(text: r.text, shownEvents: r.eventRefs) }
                    if let p = model.preview(of: r) { LinkPreviewCard(p: p) }
                }
                MessageButtonsView(m: r, group: group.isEmpty ? (r.ev.tag("h") ?? "") : group, feed: feed)
                MediaBlock(media: r.media)
                AuthorFoldButton(id: r.id, text: r.text)
                // reactions on a reply (Xavier 2026-11-18), as on a message
                let g = group.isEmpty ? (r.ev.tag("h") ?? "") : group
                let reactions = model.derive.reactions(g)[r.id] ?? []
                if !reactions.isEmpty {
                    ReactionBar(reactions: reactions) { emoji in model.toggleReaction(emoji, on: r, in: g) }.padding(.top, 4)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, flash ? 4 : 0)
        .background(flash ? Color.flash : Color.clear, in: RoundedRectangle(cornerRadius: 8))
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .messageMenu(r, group: group.isEmpty ? (r.ev.tag("h") ?? "") : group, handlers: menu, guest: model.guestReading || model.locked(r.ev.tag("h") ?? group), inset: 8, hold: onHold)
    }
}

/// A reply to an older message, where it lands in the feed (Discord's reply): one grey line with
/// the message it answers (small face, name, first words) hooked to the reply by an elbow, then
/// the reply as an ordinary message. A tap opens the thread.
struct ThreadActivity: View {
    @EnvironmentObject var model: AppModel
    let root: Message
    let last: Message
    let open: Bool
    let toggle: () -> Void
    /// Holding the reply: its menu (react, reply, copy…), as on any message (Xavier, 2026-12-19:
    /// "it can't react or open the menu on replies").
    @Environment(\.messageMenu) private var menu
    var group = ""
    var onHold: () -> Void = {}
    private var hasLinks: Bool { !Links.inMarkdown(last.text).isEmpty }

    var body: some View {
        let d = model.derive
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 5) {
                ReplyElbow()
                    .stroke(Color(uiColor: .tertiaryLabel), style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
                    .frame(width: 24, height: 13)
                    .alignmentGuide(VerticalAlignment.center) { _ in 0 }
                    .padding(.leading, 18)
                Avatar(pubkey: root.ev.pubkey, size: 16)
                Text(model.name(root.ev.pubkey)).font(.caption.weight(.semibold)).foregroundStyle(.secondary).lineLimit(1)
                    .layoutPriority(1)
                Text(d.activitySnippet(root)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                if root.text.isEmpty, !root.media.isEmpty { Image(systemName: "photo").font(.caption2).foregroundStyle(.secondary) }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
            .onTapIf(hasLinks, perform: toggle)
            HStack(alignment: .top, spacing: 10) {
                Avatar(pubkey: last.ev.pubkey, size: 36).faceOpens(last.ev.pubkey)
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(model.name(last.ev.pubkey)).font(.subheadline.weight(.semibold)).lineLimit(1)
                        AgentTag(pubkey: last.ev.pubkey)
                        Text(Format.time(last.ev.createdAt)).font(.caption).foregroundStyle(.secondary)
                        if last.edited != nil { Text("edited").font(.caption2).foregroundStyle(.secondary) }
                    }
                    if !last.text.isEmpty { MarkdownText(text: Markdown.fold(last.text)?.before ?? last.text).lineLimit(8) }
                    MediaBlock(media: last.media)
                    let g = group.isEmpty ? (last.ev.tag("h") ?? "") : group
                    let reactions = d.reactions(g)[last.id] ?? []
                    if !reactions.isEmpty {
                        ReactionBar(reactions: reactions) { emoji in model.toggleReaction(emoji, on: last, in: g) }.padding(.top, 4)
                    }
                }
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal)
        .padding(.top, 8)
        .padding(.bottom, 4)
        .contentShape(Rectangle())
        // a tap on the row opens the thread, except on a reply with links: a tap gesture over
        // the whole row took the taps on its links (Xavier, 2026-11-17: "urls always clickable"),
        // so there only the grey line and the names open it
        .onTapIf(!hasLinks, perform: toggle)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(model.name(last.ev.pubkey)) replied to \(model.name(root.ev.pubkey)): \(d.activityReply(last))")
        .accessibilityAddTraits(.isButton)
        .accessibilityHint("Opens the thread")
        .messageMenu(last, group: group.isEmpty ? (last.ev.tag("h") ?? "") : group, handlers: menu,
                     guest: model.guestReading || model.locked(group.isEmpty ? (last.ev.tag("h") ?? "") : group), hold: onHold)
    }
}

/// The hook from a reply's face up to the line of the message it answers.
struct ReplyElbow: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        let c: CGFloat = 6
        p.move(to: CGPoint(x: r.minX, y: r.maxY))
        p.addLine(to: CGPoint(x: r.minX, y: r.minY + c))
        p.addQuadCurve(to: CGPoint(x: r.minX + c, y: r.minY), control: CGPoint(x: r.minX, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX, y: r.minY))
        return p
    }
}

/// "<name> joined as a guest, invited by <name>" (SPEC 13, 19.3, 19.16).
struct JoinLine: View {
    @EnvironmentObject var model: AppModel
    let join: GuestJoin
    var body: some View {
        if join.belfry { joined } else { guest }
    }

    /// Someone joined the belfry (board one-shape/townsquare-join): the face, "Lina Moreau joined
    /// Riverside Commons", the time; a tap opens the profile.
    private var joined: some View {
        Button { model.openProfile = join.pubkey } label: {
            HStack(spacing: 8) {
                Avatar(pubkey: join.pubkey, size: 22)
                Text(LocalizedStringKey(joinedText)).font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.leading)
                Spacer(minLength: 0)
                Text(Format.time(join.at)).font(.caption2).foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal)
        .padding(.vertical, 6)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Opens the profile")
        .accessibilityIdentifier("belfry-join")
    }

    var joinedText: String {
        let who = "**\(model.name(join.pubkey))**"
        if join.agent || model.derive.agentOwner(join.pubkey) != nil {
            guard let owner = model.derive.agentOwner(join.pubkey) else { return "\(who), an agent, joined" }
            return owner == model.me ? "\(who), your agent, joined" : "\(who), **\(model.realNameOrKey(owner))**'s agent, joined"
        }
        return "\(who) joined \(model.config.name)"
    }

    private var guest: some View {
        HStack(spacing: 8) {
            Image(systemName: "arrow.right").foregroundStyle(Color.brand)
            Text(LocalizedStringKey(text)).font(.footnote)
            Spacer(minLength: 0)
            Text(Format.time(join.at)).font(.caption2).foregroundStyle(.secondary)
        }
        .padding(.horizontal)
        .padding(.vertical, 6)
        .accessibilityElement(children: .combine)
    }

    var text: String {
        let who = "**\(model.name(join.pubkey))**"
        if let owner = model.derive.agentOwner(join.pubkey) {
            return owner == model.me ? "\(who) joined as your agent" : "\(who) joined as **\(model.realNameOrKey(owner))**'s agent"
        }
        let what = join.agent ? "an agent" : "a guest"
        guard let by = join.by else { return "\(who) joined as \(what)" }
        return "\(who) joined as \(what), invited by **\(model.name(by))**" + (join.unsaved && !join.agent ? " · not saved" : "")
    }
}

extension View {
    /// A tap gesture only when ON (a tap gesture over text takes the taps on its links).
    @ViewBuilder func onTapIf(_ on: Bool, perform: @escaping () -> Void) -> some View {
        if on { self.onTapGesture(perform: perform) } else { self }
    }
}
