import BelfryCore
import SwiftUI

// The channel's pull-down (2026-11-17, the owner: no summary line under the header any more;
// the subtitle under the name says lock/globe, "N active", photos, groups). It comes from the top
// (one surface with the navigation bar): the description, the channel's address, the pinned
// message I haven't hidden, then a menu of rows that push the channel's screens
// (ChannelPlaces.swift). Tap the title, drag the handle or tap outside to close.
// ChannelLineBar shows under the header only while something asks for attention (a topic filter,
// a vote, people asking to join, an unanswered event, a pinned message, to-dos on me or free).

/// The line under the header, only while something asks for my attention (Derive.attentionLine).
struct ChannelLineBar: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.openChannel) private var openChannel
    let id: String
    let line: ChannelLine
    let open: () -> Void
    let showAll: () -> Void
    let review: () -> Void
    var todos: () -> Void = {}
    var pulled = false
    var pull: () -> Void = {}

    var body: some View {
        HStack(spacing: 8) {
            Button { line.action == .todos ? todos() : open() } label: {
                HStack(spacing: 6) {
                    LineIconView(line: line)
                    VStack(alignment: .leading, spacing: 1) {
                        (Text(line.bold).fontWeight(.semibold) + Text(line.text))
                            .font(.footnote)
                            .foregroundStyle(line.quiet ? Color.secondary : Color.primary)
                            .lineLimit(1)
                        // the to-dos' parts: they may wrap
                        if let detail = line.detail {
                            Text(detail).font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    Spacer(minLength: 4)
                    if line.detail != nil { Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary) }
                    ForEach(line.counts, id: \.kind) { c in
                        HStack(spacing: 2) {
                            Image(systemName: countIcon(c.kind)).font(.caption2)
                            Text(c.plus ? "+\(c.n)" : "\(c.n)").font(.caption2.weight(.semibold))
                        }
                        .foregroundStyle(.secondary)
                        .accessibilityLabel("\(c.n) \(c.label)")
                    }
                }
            }
            .buttonStyle(.plain)
            if let pill = line.pill {
                Button { act(line.action) } label: {
                    Text(pill).font(.caption.weight(.semibold))
                        .padding(.horizontal, 10).padding(.vertical, 4)
                        .background(line.ask ? Color.brand : Color.secondary.opacity(0.15), in: Capsule())
                        .foregroundStyle(line.ask ? Theme.onAccent : Color.primary)
                }
                .buttonStyle(.plain)
                .disabled(line.action == nil)
            }
        }
        .padding(.horizontal).padding(.vertical, 8)
        .lineBackground()
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 12).onEnded { v in
            if v.translation.height > 24, !pulled { pull() }
        })
        .accessibilityElement(children: .contain)
    }

    func act(_ a: LineAction?) {
        switch a {
        case .showAll?: showAll()
        case .open?: open()
        case .review?: review()
        case .openProposal(let g)?: openChannel(g, nil)
        case .openEvent(let c)?: model.openEvent = c
        case .todos?: todos()
        case nil: break
        }
    }

    func countIcon(_ k: String) -> String {
        switch k {
        case "events": return "calendar"
        case "proposals": return "doc.text"
        case "pods": return "hexagon"
        default: return "checklist"
        }
    }
}

struct LineIconView: View {
    let line: ChannelLine
    var body: some View {
        switch line.icon {
        case .pod:
            PodShape(members: line.podMembers).stroke(Color.secondary, lineWidth: 1.4).frame(width: 14, height: 14)
        default:
            Image(systemName: symbol).font(.caption).foregroundStyle(line.ask ? Color.brand : Color.secondary)
        }
    }
    var symbol: String {
        switch line.icon {
        case .people: return "person.2"
        case .topic: return "number"
        case .proposal: return "doc.text"
        case .pod: return "hexagon"
        case .event: return "calendar"
        case .pin: return "pin"
        case .todo: return "checklist"
        }
    }
}

enum PullLevel { case closed, short, full }

extension View {
    /// The line's bar: iOS 26 lets the scroll edge effect show it; before, a bar material.
    func lineBackground() -> some View {
        background(.bar).overlay(alignment: .bottom) { Divider() }
    }
}

/// The panel that comes down from under the navigation bar (one surface with it): a short level
/// and a full one; the handle follows the finger and snaps (up past the short level closes it).
/// Backdrop and panel stay in the tree while they animate (drawer fix 4c549e1).
struct PullDownPanel: View {
    let id: String
    @Binding var level: PullLevel
    @Binding var topic: String?
    let openPlace: (ChannelPlace) -> Void
    let showMessage: (String) -> Void
    var invite: (() -> Void)? = nil

    var body: some View {
        PullPanel(level: $level) { full, close in
            PullDownList(id: id, topic: $topic, full: full, close: close, openPlace: openPlace, showMessage: showMessage, invite: invite)
        }
    }
}

/// The panel itself, whatever it holds (a channel's menu, an e-mail thread's e-mails): the one
/// pull-down of the app (Xavier, 2026-12-08: "reuse the usual component of a drawer"). CONTENT
/// scrolls by itself and reports its height with `PDHeightKey`.
struct PullPanel<Content: View>: View {
    @Binding var level: PullLevel
    @ViewBuilder let content: (_ full: Bool, _ close: @escaping () -> Void) -> Content
    @State private var drag: CGFloat = 0
    @State private var contentH: CGFloat = 0

    var body: some View {
        GeometryReader { geo in
            // the panel's colour also fills the navigation bar's area above it (one surface)
            let top = max(0, geo.frame(in: .global).minY)
            // the panel is as tall as its rows when they are few (an empty channel: four rows)
            let natural = contentH > 0 ? contentH + 24 : .infinity
            let full = min(geo.size.height - 24, natural)
            let short = min(full, max(200, geo.size.height * 0.5))
            let base: CGFloat = level == .full ? full : level == .short ? short : 0
            let h = max(0, min(full, base + drag))
            ZStack(alignment: .top) {
                Color.black.opacity(level == .closed && drag == 0 ? 0 : 0.18 * min(1, h / max(1, short)))
                    .ignoresSafeArea(edges: .bottom)
                    .contentShape(Rectangle())
                    .onTapGesture { close() }
                    .allowsHitTesting(level != .closed)
                    .accessibilityHidden(level == .closed)
                    .accessibilityAddTraits(.isButton)
                    .accessibilityLabel("Close")
                PDSurface.color.frame(height: top).offset(y: -top)
                    .opacity(level == .closed ? 0 : 1)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                VStack(spacing: 0) {
                    // always there (measured, clipped to nothing while closed): nothing pops in
                    content(level == .full, close)
                        .frame(maxHeight: .infinity, alignment: .top)
                    handle(short: short, full: full)
                }
                .frame(height: h, alignment: .top)
                .frame(maxWidth: .infinity)
                .background(PDSurface.color)
                .clipShape(UnevenRoundedRectangle(bottomLeadingRadius: 14, bottomTrailingRadius: 14, style: .continuous))
                .overlay(alignment: .bottom) { Divider().opacity(h > 0 ? 1 : 0) }
                .accessibilityHidden(level == .closed)
            }
        }
        .allowsHitTesting(level != .closed)
        .onPreferenceChange(PDHeightKey.self) { contentH = $0 }
    }

    private func handle(short: CGFloat, full: CGFloat) -> some View {
        Capsule().fill(Color.secondary.opacity(0.45)).frame(width: 36, height: 5)
            .frame(maxWidth: .infinity, minHeight: 24)
            .contentShape(Rectangle())
            .gesture(DragGesture(coordinateSpace: .global)
                .onChanged { v in drag = v.translation.height }
                .onEnded { v in
                    let base: CGFloat = level == .full ? full : short
                    let end = base + v.predictedEndTranslation.height
                    let next: PullLevel = end < short * 0.55 ? .closed : end < (short + full) / 2 ? .short : .full
                    withAnimation(.snappy(duration: 0.28)) { level = next; drag = 0 }
                })
            .onTapGesture { withAnimation(.snappy(duration: 0.28)) { level = level == .full ? .short : .full } }
            .accessibilityElement()
            .accessibilityLabel(level == .full ? "Show less" : "Show everything")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { withAnimation { level = level == .full ? .short : .full } }
    }

    private func close() { withAnimation(.snappy(duration: 0.25)) { level = .closed; drag = 0 } }
}

/// A pull-down row's look (system metrics: 44 pt, a 28 pt symbol column, body title, optional subtitle, value, chevron).
struct PDRowLabel<Icon: View>: View {
    @ViewBuilder let icon: () -> Icon
    let title: String
    var subtitle: String? = nil
    var value: String? = nil
    var chevron = false
    var destructive = false

    var body: some View {
        HStack(spacing: 12) {
            icon().font(.body).foregroundStyle(destructive ? Color.red : Color.secondary).frame(width: 28)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.body).foregroundStyle(destructive ? Color.red : Color.primary).lineLimit(2)
                // a row's subtext is ONE line, always (Xavier, 2026-12-20)
                if let subtitle { Text(subtitle).font(.footnote).foregroundStyle(.secondary).lineLimit(1) }
            }
            Spacer(minLength: 8)
            if let value { Text(value).font(.body).foregroundStyle(.secondary).monospacedDigit() }
            if chevron { Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary) }
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 44)
        .padding(.vertical, subtitle == nil ? 0 : 4)
        .contentShape(Rectangle())
    }
}

extension PDRowLabel where Icon == Image {
    init(symbol: String, title: String, subtitle: String? = nil, value: String? = nil, chevron: Bool = false, destructive: Bool = false) {
        self.init(icon: { Image(systemName: symbol) }, title: title, subtitle: subtitle, value: value, chevron: chevron, destructive: destructive)
    }
}

/// One plain row of the pull-down (system metrics: 44 pt, a 28 pt symbol column, body title,
/// a secondary value, a chevron where it navigates).
struct PDRow<Icon: View>: View {
    @ViewBuilder let icon: () -> Icon
    let title: String
    var subtitle: String? = nil
    var value: String? = nil
    var chevron = true
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            PDRowLabel(icon: icon, title: title, subtitle: subtitle, value: value, chevron: chevron)
        }
        .buttonStyle(.plain)
    }
}

extension PDRow where Icon == Image {
    init(symbol: String, title: String, subtitle: String? = nil, value: String? = nil, chevron: Bool = true, action: @escaping () -> Void) {
        self.init(icon: { Image(systemName: symbol) }, title: title, subtitle: subtitle, value: value, chevron: chevron, action: action)
    }
}

enum PDSurface {
    static let color = Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? .secondarySystemBackground : .systemBackground })
}

struct PDHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

/// A hairline inset to the rows' text.
struct PDDivider: View {
    var body: some View { Divider().padding(.leading, 56) }
}

/// A small uppercase label over a section of several rows (as in Settings).
struct PDHeader: View {
    let text: String
    var body: some View {
        Text(text.uppercased()).font(.footnote).foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 4)
            .accessibilityAddTraits(.isHeader)
    }
}

struct PullDownList: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.openChannel) private var openChannel
    let id: String
    @Binding var topic: String?
    var full = false
    let close: () -> Void
    let openPlace: (ChannelPlace) -> Void
    let showMessage: (String) -> Void
    var invite: (() -> Void)? = nil
    @State private var leaving = false

    private func dismiss() { close() }
    /// "Everything" / "For me" / "Nothing" (docs/panes.md).
    private var notifyWord: String {
        let c = NotifyChoice.of(level: model.notifyLevel(id) ?? "default")
        return c == .forMe ? "For me" : c.title
    }

    var body: some View {
        let _ = model.version
        let d = model.derive
        let g = model.group(id)
        let c = model.channelCounts(id)
        let own = g?.isProposal == true ? d.proposalFor(id) : nil
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if let about = g?.about, !about.isEmpty {
                    MarkdownText(text: about).font(.subheadline).foregroundStyle(.primary)
                        .lineLimit(full ? nil : 4)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 16).padding(.top, 12)
                }
                // a channel that takes e-mails from anyone says so; the address is under who can read it
                if d.isInbox(g), !model.guestReading {
                    Label("Anyone can write to this channel by e-mail; each e-mail opens its own thread here.", systemImage: "tray")
                        .font(.footnote).foregroundStyle(.secondary).lineLimit(3)
                        .padding(.horizontal, 16).padding(.top, 6)
                }
                Color.clear.frame(height: 8)
                // EV-96: an application's or a hosts' group has no "Group in Townsquare" row
                if let g, let p = g.isPod ? g.knownParent : g.parent, let parent = model.group(p), !AppGroups.isAppGroup(id) {
                    PDRow(symbol: "arrow.up.left", title: (g.isProposal ? "Proposal in " : "Group in ") + parent.label + (!g.isPod ? "" : g.isPrivate ? " · private" : g.closed ? " · by request" : " · open")) { dismiss(); openChannel(p, nil) }
                    PDDivider()
                }
                if let p = own { ProposalBlock(p: p); PDDivider() }
                if let g, g.isPod, !g.archived, d.runsGroup(g), !g.applications.isEmpty {
                    PDRow(symbol: "person.crop.circle.badge.questionmark", title: "Asking to join", value: "\(g.applications.count)") { dismiss(); model.openGroup = id }
                    PDDivider()
                }
                // MSG-117: what can be added here besides a message, first in the menu
                if AddHereItems.offered(model, id) {
                    Menu { AddHereItems(id: id, close: dismiss) } label: { PDRowLabel(symbol: "plus", title: "Add…") }
                        .menuOrder(.fixed).tint(.primary)
                        .accessibilityIdentifier("pd-add")
                    PDDivider()
                }
                ForEach(places(c, g), id: \.place) { item in
                    row(item, g)
                    PDDivider()
                    if item.place == .members, let invite, model.mayInvite(id), !AppGroups.isAppGroup(id) {
                        PDRow(symbol: "person.badge.plus", title: "Invite people", chevron: false) { invite() }.accessibilityIdentifier("pd-invite")
                        PDDivider()
                    }
                }
                if let g, g.isPod, g.members.contains(model.me), !g.archived, !AppGroups.isAppGroup(id) {
                    Button { leaving = true } label: { PDRowLabel(symbol: "rectangle.portrait.and.arrow.right", title: "Leave \(g.named ? g.name : "the group")…", destructive: true) }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("pd-leave")
                }
                // a belfry steward outside a closed group: the safety actions only (two-part stewards)
                if let g, d.stewardOutside(g), !model.guestReading {
                    StewardOutsideRows(g: g) { openPlace(.members) }
                }
            }
            .padding(.bottom, 4)
            .background(GeometryReader { g in Color.clear.preference(key: PDHeightKey.self, value: g.size.height) })
        }
        .scrollBounceBehavior(.basedOnSize)
        // the choice its Notifications row says (the bell in the bar used to read it)
        .task(id: id) { if !model.isDemo, !model.guestReading, !model.derive.amGuest { _ = await model.loadNotificationSettings() } }
        .confirmationDialog("Leave \(g?.named == true ? g!.name : "the group")?", isPresented: $leaving, titleVisibility: .visible) {
            Button("Leave", role: .destructive) { dismiss(); model.leave(id) }
            Button("Stay", role: .cancel) {}
        }
    }

    @ViewBuilder private func row(_ item: PDPlace, _ g: Channel?) -> some View {
        let title = item.title ?? (item.place == .members ? (g?.peopleTitle ?? item.place.title) : item.place.title)
        SwiftUI.Group {
            if item.place == .who, let r = model.channelRead(id) {
                PDRow(icon: { r.icon }, title: title, subtitle: item.subtitle) { openPlace(.who) }
            } else {
                PDRow(symbol: item.place.symbol, title: title, subtitle: item.subtitle, value: item.value) { openPlace(item.place) }
            }
        }
        .accessibilityIdentifier("pd-" + item.place.rawValue)
    }

    /// The menu: Members always; Settings for those who may edit the channel; the rest only with something in it.
    private func places(_ c: ChannelCounts, _ g: Channel?) -> [PDPlace] {
        let locked = g?.archived == true
        let guest = model.guestReading || model.derive.amGuest
        // the order of docs/panes.md (docs in open-belfry/chat), the same on every app
        var out = [PDPlace]()
        // an application's thread or a hosts' group: who is in it, nothing that writes there or
        // leads nowhere (to-dos, files, settings; the lead, 23 Dec). The application and the
        // event are on the card at the top of the group.
        if AppGroups.isAppGroup(id) {
            var rows = [PDPlace(place: .search, value: nil)]
            if !guest && !locked { rows.append(PDPlace(place: .notifications, value: notifyWord)) }
            return rows + [PDPlace(place: .members, value: "\(c.members)")]
        }
        let outsider = model.derive.stewardOutside(g) && g?.members.contains(model.me) != true
        if let r = model.channelRead(id), !outsider { out.append(PDPlace(place: .who, value: nil, subtitle: r.address, title: r.words)) }
        if !outsider { out.append(PDPlace(place: .search, value: nil)) }
        // an inbox: its e-mails
        if model.derive.isInbox(g) {
            let open = model.derive.shownMailThreads(id).filter { $0.state.status == .open }.count
            out.append(PDPlace(place: .emails, value: open > 0 ? "\(open) open" : nil))
        }
        if !outsider {
            // one short line (Xavier, 2026-12-20): "1/67 done, 8 in progress"
            let parts = c.todos > 0 ? model.derive.todoCounts(id, dayStart: Derive.midnight(before: .now)).short : ""
            out.append(PDPlace(place: .todos, value: c.todos - c.todosDone > 0 ? "\(c.todos - c.todosDone)" : nil, subtitle: parts.isEmpty ? nil : parts))
        }
        if c.pins > 0 { out.append(PDPlace(place: .pinned, value: "\(c.pins)")) }
        // Photos and Files: two rows or one, waiting for Xavier (boards panes/channel-menu-*)
        if c.photos > 0 { out.append(PDPlace(place: .photos, value: "\(c.photos)")) }
        // CH-122: Files holds the images too (its Images chip): the row is there for either
        if c.files + c.photos > 0 { out.append(PDPlace(place: .files, value: "\(c.files + c.photos)")) }
        if c.events > 0 { out.append(PDPlace(place: .events, value: "\(c.events)")) }
        if c.groups > 0 { out.append(PDPlace(place: .groups, value: "\(c.groups)")) }
        if c.proposals > 0 { out.append(PDPlace(place: .proposals, value: "\(c.proposals)")) }
        if c.topics > 0 { out.append(PDPlace(place: .topics, value: "\(c.topics)")) }
        if model.derive.isInbox(g) {
            // CH-96: what never showed in the channel (canvas email/unverified-menu)
            let unverified = model.derive.unverifiedMail(id).count
            if unverified > 0, !model.guestReading, model.derive.runsGroup(id) { out.append(PDPlace(place: .unverified, value: "\(unverified)")) }
        }
        if !guest && !locked && !outsider {
            out.append(PDPlace(place: .notifications, value: notifyWord))
        }
        out.append(PDPlace(place: .members, value: "\(c.members)"))
        if !model.guestReading { out.append(PDPlace(place: .log, value: nil)) }
        // Settings for every member (Pin for me, the bell; the channel's own settings for admins):
        // not in a group I'm not in
        if !guest && !locked && (g?.isPod != true || model.derive.runsGroup(g) || g?.members.contains(model.me) == true) && !outsider {
            out.append(PDPlace(place: .settings, value: nil))
        }
        return out
    }
}

struct PDPlace: Hashable {
    let place: ChannelPlace
    let value: String?
    var subtitle: String? = nil
    /// In place of the place's own title.
    var title: String? = nil
}

/// A proposal's own state in its pull-down: title, status, the vote while it is open.
struct ProposalBlock: View {
    @EnvironmentObject var model: AppModel
    let p: Proposal
    @State private var revise = false
    var body: some View {
        let d = model.derive
        let mine = d.myVote(p)
        VStack(alignment: .leading, spacing: 8) {
            Text(p.title).font(.headline)
            Text("\(p.status.label) · version \(p.version) · by \(model.name(p.author))").font(.footnote).foregroundStyle(.secondary)
            if p.votingNow {
                Text("\(p.tally["yes"] ?? 0) yes · \(p.tally["no"] ?? 0) no · \(p.tally["abstain"] ?? 0) abstain").font(.footnote).foregroundStyle(.secondary)
                HStack {
                    ForEach(Proposal.voteOptions, id: \.id) { o in
                        if mine == o.id {
                            BusyButton(o.label) { model.vote(p, o.id) }.buttonStyle(.brand)
                        } else {
                            BusyButton(o.label) { model.vote(p, o.id) }.buttonStyle(.bordered)
                        }
                    }
                }
                .controlSize(.small)
            }
            if let w = p.website, let link = websitePreviewLink(w, domain: model.config.domain), let u = URL(string: link) {
                Link(destination: u) { Label("Preview this version", systemImage: "safari") }.font(.subheadline)
            }
            HStack(spacing: 16) {
                if d.canDecide(p) {
                    Menu {
                        ForEach(ProposalStatus.allCases.filter { $0 != p.status }, id: \.self) { s in Button(s.label) { model.setStatus(p, s) } }
                    } label: { Label("Status", systemImage: "flag") }
                }
                if p.author == model.me { Button { revise = true } label: { Label("New version", systemImage: "doc.badge.plus") } }
            }
            .font(.subheadline)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .sheet(isPresented: $revise) { ReviseProposalSheet(p: p) }
    }
}

/// A photo filling its cell; a tap opens the lightbox.
struct MediaThumb: View {
    @EnvironmentObject var model: AppModel
    let media: Media
    var all: [Media] = []
    var body: some View {
        CachedImage(url: URL(string: media.url)) { $0.resizable().scaledToFill() } placeholder: { Color.secondary.opacity(0.12) }
            .contentShape(Rectangle())
            .onTapGesture {
                let urls = (all.isEmpty ? [media] : all).map(\.url)
                model.lightbox = Lightbox(urls: urls, index: urls.firstIndex(of: media.url) ?? 0)
            }
            .accessibilityLabel(media.name ?? "Photo")
            .accessibilityAddTraits(.isButton)
    }
}

/// Someone is on this todo now: a ring filling clockwise with the minutes of the current
/// stretch, "1h", "2h"… in it past an hour (web d6cfae1).
struct WorkingRing: View {
    let since: Int
    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { ctx in
            let mins = max(0, (Int(ctx.date.timeIntervalSince1970) - since) / 60)
            ZStack {
                Circle().stroke(Color.secondary.opacity(0.25), lineWidth: 2)
                // CH-130: a quarter filled from the first minute, so a stretch just started is seen
                Circle().trim(from: 0, to: max(0.25, CGFloat(mins % 60) / 60)).stroke(Color.green, style: StrokeStyle(lineWidth: 2, lineCap: .round)).rotationEffect(.degrees(-90))
                if mins >= 60 { Text("\(mins / 60)h").font(.system(size: 7, weight: .bold)) }
            }
            .frame(width: 16, height: 16)
            .accessibilityLabel("Being worked on for \(mins) minutes")
        }
    }
}

/// A new version of my proposal: the text replaced, a note in its chat, a new vote while under vote.
struct ReviseProposalSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let p: Proposal
    @State private var title = ""
    @State private var summary = ""
    @State private var text = ""
    @State private var note = ""
    @State private var loaded = false
    @FocusState private var titleFocused: Bool
    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Title", text: $title).font(.body).focused($titleFocused)
                    TextField("In one line", text: $summary).font(.body)
                    TextField("The proposal (Markdown)", text: $text, axis: .vertical).lineLimit(4...14).font(.body)
                }
                Section { TextField("What changed (optional)", text: $note, axis: .vertical).lineLimit(1...4).font(.body) } footer: { Text(p.status == .voting ? "A new vote opens for version \(p.version + 1)." : "Everyone in its chat sees the new version.") }
            }
            .navigationTitle("Version \(p.version + 1)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    BusyButton("Publish") { model.reviseProposal(p, title: title.jsTrim(), summary: summary.jsTrim(), text: text.jsTrim(), note: note); dismiss() }
                        .disabled(title.jsTrim().isEmpty)
                }
            }
            .onAppear {
                guard !loaded else { return }
                loaded = true
                title = p.fullTitle; summary = p.summary; text = p.text
                focusSoon(model) { titleFocused = true }
            }
        }
    }
}

/// The channel's topics: pinned first, then by use; tap filters the channel, Pin / Unpin.
struct TopicsSection: View {
    @EnvironmentObject var model: AppModel
    let id: String
    @Binding var topic: String?
    let done: () -> Void
    var body: some View {
        let d = model.derive
        let pinned = d.pinnedTopics(id).filter { $0 != Derive.announcement }
        let counts = d.topicCounts(id)
        let rest = counts.filter { !pinned.contains($0.topic) }
        if !pinned.isEmpty || !rest.isEmpty || d.hasAnnouncements(id) {
            Section("Topics") {
                if d.hasAnnouncements(id) {
                    Button { topic = Derive.announcement; done() } label: { ActionRow(icon: "megaphone", title: "Announcements") }
                }
                ForEach(pinned, id: \.self) { t in row(t, counts.first { $0.topic == t }?.count ?? 0, pinned: true) }
                ForEach(rest.prefix(12), id: \.topic) { c in row(c.topic, c.count, pinned: false) }
            }
        }
    }

    func row(_ t: String, _ n: Int, pinned: Bool) -> some View {
        HStack {
            Button { topic = t; done() } label: { ActionRow(icon: pinned ? "pin" : "number", title: "#" + t, detail: "\(n) \(n == 1 ? "message" : "messages")") }
                .buttonStyle(.plain)
            BusyButton(pinned ? "Unpin" : "Pin") { model.pinTopic(t, in: id, !pinned) }.font(.caption).buttonStyle(.borderless)
        }
    }
}

/// A belfry steward looking at a closed group they don't run (boards groups/steward-outside,
/// groups/steward-none): "No steward left" with Appoint a steward when nobody runs it, then "As a
/// steward of <community>": Remove someone, Archive this group, Delete this group; a quiet line
/// says who runs it.
struct StewardOutsideRows: View {
    @EnvironmentObject var model: AppModel
    let g: Channel
    let openMembers: () -> Void
    @State private var askArchive = false
    @State private var askDelete = false
    @State private var appointing = false
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        let d = model.derive
        let none = model.mayAppoint(g)
        let word = g.isPod ? "group" : "channel"
        VStack(alignment: .leading, spacing: 0) {
            if none {
                VStack(alignment: .leading, spacing: 6) {
                    Label("No steward left", systemImage: "person.crop.circle.badge.exclamationmark").font(.body.weight(.semibold))
                    Text("\(g.label) has nobody to run it. Pick one of its members.").font(.subheadline).foregroundStyle(.secondary)
                    // appointing needs the belfry's fresh word (/group-powers): never queued offline
                    Button { appointing = true } label: { Text(model.online ? "Appoint a steward" : "Appoint a steward needs a connection").frame(maxWidth: .infinity) }
                        .buttonStyle(.brand).controlSize(.large).padding(.top, 6)
                        .disabled(!model.online)
                        .accessibilityIdentifier("steward-appoint")
                }
                .padding(14)
                .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .padding(.horizontal, 16).padding(.top, 12)
                .accessibilityElement(children: .contain)
            }
            PDHeader(text: "As a steward of \(d.ctx.communityName.isEmpty ? "the belfry" : d.ctx.communityName)")
            PDRow(symbol: "person.badge.minus", title: "Remove someone") { openMembers() }
                .accessibilityIdentifier("steward-remove")
            PDDivider()
            if d.mayArchive(g) {
                PDRow(symbol: g.archived ? "tray.and.arrow.up" : "archivebox", title: g.archived ? "Unarchive this \(word)" : "Archive this \(word)", chevron: false) { askArchive = true }
                    .disabled(busy)
                    .accessibilityIdentifier("steward-archive")
                PDDivider()
            }
            Button(role: .destructive) { askDelete = true } label: {
                HStack(spacing: 12) {
                    Image(systemName: "trash").font(.body).frame(width: 28)
                    Text("Delete this \(word)").font(.body)
                    Spacer(minLength: 8)
                    if busy { ProgressView().controlSize(.small) }
                }
                .foregroundStyle(.red)
                .padding(.horizontal, 16).frame(minHeight: 44).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(busy)
            .accessibilityIdentifier("steward-delete-group")
            if let error { Text(error).font(.footnote).foregroundStyle(.red).padding(.horizontal, 16).padding(.top, 4) }
            Text(footer(d, none: none)).font(.footnote).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 8)
        }
        .task(id: g.id) { await model.loadGroupPowers(g.id) }
        .alert(g.archived ? "Unarchive \(g.label)?" : "Archive \(g.label)?", isPresented: $askArchive) {
            Button(g.archived ? "Unarchive" : "Archive") { run { await model.setArchived(g.id, !g.archived) } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(g.archived ? "It comes back to the lists and people can post again." : "It leaves the lists and nobody can post in it. You can unarchive it later.")
        }
        .alert("Delete \(g.label)?", isPresented: $askDelete) {
            Button("Delete", role: .destructive) { run { await model.deleteChannel(g.id) } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Only while nobody wrote in it. It goes for everyone, with its settings. This can’t be undone.")
        }
        .sheet(isPresented: $appointing) { AppointStewardSheet(g: g) }
    }

    private func footer(_ d: Derive, none: Bool) -> String {
        if none { return "Once appointed, the new steward runs the \(g.isPod ? "group" : "channel"): settings, requests to join and invites." }
        let names = (model.groupPowers[g.id]?.stewards ?? Array(g.ownStewards)).map { model.name($0) }.sorted()
        let who = names.isEmpty ? "" : ": " + ListFormatter.localizedString(byJoining: names)
        return "Settings, requests to join and invites are up to the \(g.isPod ? "group" : "channel")'s stewards\(who)."
    }

    private func run(_ work: @escaping () async -> String?) {
        guard !busy else { return }
        busy = true; error = nil
        Task { @MainActor in
            let e = await work()
            busy = false
            withAnimation { error = e == ChannelEnd.notEmpty ? "People wrote in this \(g.isPod ? "group" : "channel"): archive it instead." : e }
        }
    }
}

/// Appoint a steward: one of the group's members (POST /group-roles admin, MOD-11).
struct AppointStewardSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let g: Channel
    @State private var error: String?

    var body: some View {
        let d = model.derive
        let people = d.appointable(g)
        NavigationStack {
            List {
                if let error { Section { Label(error, systemImage: "exclamationmark.circle").foregroundStyle(.red) } }
                Section {
                    ForEach(people, id: \.self) { pk in
                        BusyButton {
                            if let e = await model.appointSteward(g.id, pk) { withAnimation { error = e } } else { dismiss() }
                        } label: {
                            HStack(spacing: 12) {
                                Avatar(pubkey: pk, size: 36)
                                Text(model.name(pk)).foregroundStyle(.primary)
                                Spacer()
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    if people.isEmpty { Text("Nobody is in \(g.label) yet.").foregroundStyle(.secondary) }
                } footer: {
                    Text("They run \(g.label) from then on: settings, requests to join and invites.")
                }
            }
            .navigationTitle("Appoint a steward")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
        .presentationDragIndicator(.visible)
    }
}
