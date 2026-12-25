import BelfryCore
import SwiftUI

// The channel's own screens (2026-11-17, the owner: "show a menu Groups > instead of listing the
// groups… since there is a > I expect the list to slide from the right"). The pull-down is the
// description and a menu of rows; each row pushes one of these screens on the channel's stack:
// Pinned, Events, To decide, To-dos, Photos, Files, Groups, Topics, Members (with Invite),
// Notifications, Log, Settings (those who may edit the channel). Channel info is gone.

enum ChannelPlace: String, Hashable, Identifiable {
    case emails, unverified, pinned, events, proposals, todos, photos, files, groups, topics, members, notifications, log, settings, who, search
    var id: String { rawValue }

    var title: String {
        switch self {
        case .emails: return "E-mails"
        case .unverified: return "Unverified senders"
        case .pinned: return "Pinned"
        case .events: return "Events"
        case .proposals: return "To decide"
        case .todos: return "To-dos"
        case .photos: return "Photos"
        case .files: return "Files"
        case .groups: return "Groups"
        case .topics: return "Topics"
        case .members: return "Members"
        case .notifications: return "Notifications"
        case .log: return "Activity log"
        case .settings: return "Settings"
        case .who: return "Who can read this"
        case .search: return "Search"
        }
    }

    var symbol: String {
        switch self {
        case .emails: return "envelope"
        case .unverified: return "exclamationmark.triangle"
        case .pinned: return "pin"
        case .events: return "calendar"
        case .proposals: return "doc.text"
        case .todos: return "checklist"
        case .photos: return "photo.on.rectangle"
        case .files: return "doc"
        case .groups: return "hexagon"
        case .topics: return "number"
        case .members: return "person.2"
        case .notifications: return "bell"
        case .log: return "clock.arrow.circlepath"
        case .settings: return "gearshape"
        case .who: return "person.2"
        case .search: return "magnifyingglass"
        }
    }
}

/// A channel's screen, pushed from its pull-down.
struct ChannelPlaceView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.openChannel) private var openChannel
    let id: String
    let place: ChannelPlace
    /// Back to the channel, at a message (Pinned, Log) or a thread (Log); a topic filter (Topics).
    let go: (LogGo) -> Void
    let filter: (String) -> Void
    /// A to-do opened from the To-dos screen (its own screen, pushed).
    @State private var todo: TodoKey?
    /// To-dos: the face picked in the column (a pubkey, "" = Nobody yet, nil = everyone).
    @State private var todoFor: String?

    var body: some View {
        let _ = model.version
        SwiftUI.Group {
            switch place {
            case .events: EventsScreen(channel: id, sheet: true)
            case .members: ChannelMembersScreen(id: id)
            case .emails: EmailsScreen(id: id) { tid in go(.thread(tid)) }
            case .unverified: UnverifiedScreen(id: id)
            case .who: ChannelWhoScreen(id: id)
            case .search: ChannelSearch(channel: id, pushed: true) { gid, mid in if gid == id { go(.message(mid)) } else { openChannel(gid, mid) } }
            case .notifications: NotifySheet(id: id, pushed: true)
            case .files: FilesScreen(id: id) // CH-122: its own scroll view (an edge-to-edge grid)
            default: list
            }
        }
        .navigationTitle(place == .members ? (model.group(id)?.peopleTitle ?? place.title) : place.title)
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(item: $todo) { k in TodoScreen(key: k, go: go).overRoot() }
        // To-dos: THE composer at the foot, as everywhere text is written (boards todo-column/add-channel,
        // add-person; Xavier, 17 and 20 Dec).
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if place == .todos, !model.locked(id), !model.guestReading {
                // the one composer (UI-84) with its ＋ for a picture or a file (CH-111): they ride on the 2100
                Composer(group: id, placeholder: todoPlaceholder, threadMode: true, draftKey: "newtodo:\(id)", typing: false,
                         audio: false, mentions: false, channels: false, preview: .off, fieldId: "todo-new", todoTitle: true) { text, files, _ in
                    model.addTodo(text, in: id, for: todoFor, files: files)
                }
            }
        }
        .task {
            // screenshots: a to-do's own screen (and its Assign to…). The demo's to-dos may not be
            // derived yet when this appears (the dark pass of 44337540709 shot the list): wait for them.
            guard place == .todos, ["todo", "todoassign"].contains(model.launch.screen ?? "") else { return }
            for _ in 0..<40 {
                if todo != nil { return }
                // -todo done: the done one (canvas one-shape/todo-done)
                let args = ProcessInfo.processInfo.arguments
                let wantDone = args.firstIndex(of: "-todo").map { $0 + 1 < args.count && args[$0 + 1] == "done" } ?? false
                let list = model.derive.tasks(id)
                // -todo long: the one with the longest title (the bar cuts it, the block under it shows it whole)
                let wantLong = args.firstIndex(of: "-todo").map { $0 + 1 < args.count && args[$0 + 1] == "long" } ?? false
                if wantLong, let t = list.max(by: { $0.title.count < $1.title.count }) {
                    try? await Task.sleep(for: .milliseconds(600))
                    todo = TodoKey(group: id, task: t.id)
                    return
                }
                // CH-125: -todo text | files | everybody (with -open: after "Show more")
                let want = args.firstIndex(of: "-todo").flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil }.map { $0.replacingOccurrences(of: "-open", with: "") }
                if let want, ["text", "files", "everybody", "allopen", "mine"].contains(want) {
                    var special: TodoTask?
                    if want == "text" { special = list.filter { $0.about != nil }.max(by: { ($0.about ?? "").count < ($1.about ?? "").count }) }
                    if want == "files" { special = list.first(where: { $0.media.count == 1 }) }
                    if want == "everybody" { special = list.first(where: { $0.everybody && !$0.doneBy.isEmpty }) }
                    // CH-130: an open one that is on me (Start, then Pause and Done)
                    if want == "mine" { special = list.first(where: { !$0.done && !$0.everybody && $0.assignee == model.me }) }
                    if want == "allopen" { special = list.first(where: { $0.everybody && $0.doneBy.isEmpty }) }
                    if let t = special {
                        try? await Task.sleep(for: .milliseconds(600))
                        todo = TodoKey(group: id, task: t.id)
                        return
                    }
                    try? await Task.sleep(for: .milliseconds(250))
                    continue
                }
                // an open one with a due date shows the mid level (canvas one-shape/todo-mid)
                if let t = (wantDone ? nil : list.first(where: { !$0.done && $0.due != nil })) ?? list.first(where: { $0.done == wantDone }) {
                    try? await Task.sleep(for: .milliseconds(600))
                    todo = TodoKey(group: id, task: t.id)
                    return
                }
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
    }

    /// "New to-do in #garden"; a face picked: "New to-do for Ben" / "for you".
    private var todoPlaceholder: String {
        if let f = todoFor, !f.isEmpty { return f == model.me ? "New to-do for you" : "New to-do for \(model.firstName(f))" }
        return "New to-do in \(model.derive.label(id))"
    }

    /// A channel's To-dos: the column in a plain scroll view. NEVER as one row of a List (it was,
    /// until 2026-12-20): a List row is one self-sizing cell, so the whole column (70 rows on
    /// Xavier's phone, each with its swipe) was measured again on every change and fought the
    /// List's own gestures; scrolling stopped answering.
    private var todosColumn: some View {
        ScrollView {
            ConvTodosPulled(channel: id, onFilter: { todoFor = $0 }) { r in todo = TodoKey(group: id, task: r.task.id) }
                .padding(.top, 8)
                .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 26, style: .continuous))
                .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
                .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 12)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .scrollDismissesKeyboard(.interactively)
    }

    @ViewBuilder private var list: some View {
        if place == .todos { todosColumn } else { otherList }
    }

    private var otherList: some View {
        ScrollViewReader { proxy in
        List {
            switch place {
            case .pinned: PinnedSection(id: id, go: go)
            case .proposals: ProposalsSection(id: id)
            case .todos: EmptyView() // `todosColumn`
            case .photos: PhotosSection(id: id)
            case .files: EmptyView() // `FilesScreen`
            case .groups: GroupsSection(id: id)
            case .topics: TopicsSection(id: id, topic: Binding(get: { nil }, set: { if let t = $0 { filter(t) } }), done: {})
            case .log: LogTab(id: id) { g in go(g) }
            // the order (Xavier, 2026-11-22): what its admins set, then Pin for everyone who is here
            // (an admin's Settings hold the Pin section themselves, before Save and Archive)
            case .settings: if model.derive.runsGroup(model.group(id)) { SettingsTab(id: id) } else { PinSection(id: id) }
            case .events, .members, .emails, .unverified, .who, .search, .notifications: EmptyView()
            }
        }
        // screenshots: the end of Settings (the E-mail and Pin sections)
        .onAppear {
            guard place == .settings, model.launch.screen == "chsettingsend" else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { proxy.scrollTo("settings-pin", anchor: .bottom) }
        }
        }
    }
}

/// The pinned messages: each opens the channel at it; admins unpin.
struct PinnedSection: View {
    @EnvironmentObject var model: AppModel
    let id: String
    let go: (LogGo) -> Void
    var body: some View {
        let d = model.derive
        let pins = d.pinned(id)
        Section {
            if pins.isEmpty { Text("Nothing pinned.").foregroundStyle(.secondary) }
            ForEach(pins) { m in
                Button { go(.message(m.id)) } label: {
                    HStack(alignment: .top, spacing: 10) {
                        Avatar(pubkey: m.pubkey, size: 30)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(d.pinLine(m)).font(.body).foregroundStyle(.primary).lineLimit(3)
                            Text(model.name(m.pubkey) + " · " + Format.day(m.at)).font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .swipeActions {
                    if d.runsGroup(model.group(id)) && !model.locked(id) {
                        Button("Unpin") { model.pin(m, in: id, false) }.tint(.orange)
                    }
                }
            }
        } footer: { Text("Tap one to see it in the channel.") }
    }
}

/// Open proposals made in this channel.
struct ProposalsSection: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.openChannel) private var openChannel
    let id: String
    var body: some View {
        let d = model.derive
        let all = d.proposalsIn(id)
        let props = all.filter { $0.status.isOpen } + all.filter { !$0.status.isOpen }
        Section {
            if props.isEmpty { Text("No proposals here.").foregroundStyle(.secondary) }
            ForEach(props) { p in
                NavigationLink(value: ChatRoute(id: p.groupId)) {
                    HStack {
                        ActionRow(icon: "doc.text", title: p.title, detail: p.status.label)
                        if p.votingNow { Text(d.myVote(p) == nil ? "Vote" : "Voted").font(.subheadline).foregroundStyle(d.myVote(p) == nil ? Color.brand : .secondary) }
                    }
                }
            }
        }
    }
}

/// The groups made in this channel: each pushes its chat (or its page when I'm not in it).
struct GroupsSection: View {
    @EnvironmentObject var model: AppModel
    let id: String
    var body: some View {
        let pods = model.derive.pods(id)
        Section {
            if pods.isEmpty { Text("No groups here yet.").foregroundStyle(.secondary) }
            ForEach(pods) { p in
                let mine = p.members.contains(model.me) || p.admins.contains(model.me)
                SwiftUI.Group {
                    if mine {
                        NavigationLink(value: ChatRoute(id: p.id)) { row(p) }
                    } else {
                        NavigationLink(value: GroupRoute(id: p.id)) { row(p) }
                    }
                }
            }
        }
    }

    private func row(_ p: Channel) -> some View {
        HStack(spacing: 12) {
            PlaceGlyph(group: p)
            VStack(alignment: .leading, spacing: 1) {
                GroupTitle(group: p, id: p.id).font(.body.weight(.medium))
                Text(p.peopleCount(p.members.count)).font(.subheadline).foregroundStyle(.secondary)
            }
        }
    }
}

/// The channel's photos, newest first; a tap opens the lightbox.
struct PhotosSection: View {
    @EnvironmentObject var model: AppModel
    let id: String
    var body: some View {
        let photos = model.derive.files(id).filter(\.isImage)
        Section {
            if photos.isEmpty { Text("No photos yet.").foregroundStyle(.secondary) }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 3), count: 3), spacing: 3) {
                ForEach(photos, id: \.url) { m in
                    Color.clear.aspectRatio(1, contentMode: .fit)
                        .overlay { MediaThumb(media: m, all: photos) }
                        .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                }
            }
            .listRowInsets(EdgeInsets(top: 3, leading: 3, bottom: 3, trailing: 3))
        }
    }
}

/// Members of the channel (＋ top right for whoever may invite), who was active this month,
/// and Join / Leave at the bottom. A row pushes the profile (with the role here).
struct ChannelMembersScreen: View {
    @EnvironmentObject var model: AppModel
    let id: String
    @State private var invite = false
    @State private var asking = false
    @State private var openRequest: JoinRequestKey?
    @State private var profile: ProfileKey?

    var body: some View {
        let _ = model.version
        let d = model.derive
        let g = model.group(id)
        // a closed group: its own stewards and its members invite (docs/checkin.md), not a belfry
        // steward from outside
        let mayInvite = !model.guestReading && g?.archived != true && !(model.derive.isClosedGroup(g) && g?.members.contains(model.me) != true && !model.derive.runsGroup(g))
        let active = d.recentlyActive(id)
        List {
            // people asking to join a closed channel or group: at the top, for its stewards (and,
            // while it accepts by vouches, its members)
            if let g, !g.archived, g.isPod || g.closed {
                // each request a message row: a tap opens it, a swipe decides (UI-78, groups/request-post)
                let reqs = model.groupJoinRequests(g)
                let accepted = model.acceptedShown(group: g.id, members: g.members)
                if !reqs.isEmpty || !accepted.isEmpty {
                    Section {
                        ForEach(reqs) { r in JoinRequestRow(r: r) { openRequest = JoinRequestKey(key: r.key) } }
                        // accepted just now, before the relay lists them (groups/requests-accepted)
                        ForEach(accepted) { a in AcceptedRow(a: a) }
                    } header: { Text((g.followsIt ? "Asking to follow · " : "Asking to join · ") + "\(reqs.count)") }
                    .accessibilityIdentifier("members-requests")
                }
            }
            MembersTab(id: id) { profile = ProfileKey(pubkey: $0, group: id) }
            if !active.isEmpty {
                Section("Active in the last 30 days") {
                    ForEach(active, id: \.pubkey) { a in
                        PersonRow(pubkey: a.pubkey, title: a.pubkey == model.me ? "You" : model.name(a.pubkey), detail: Format.ago(a.at)) {
                            profile = ProfileKey(pubkey: a.pubkey, group: id)
                        }
                    }
                }
            }
            if let g, g.archived != true, !model.guestReading {
                if !g.members.contains(model.me), !g.admins.contains(model.me), !g.isPod {
                    if d.needsJoinBar(g) {
                        // a closed channel: ask, then wait for its stewards
                        if g.applications.contains(where: { $0.pubkey == model.me }) {
                            Section { Label("Pending: the channel's stewards will answer.", systemImage: "clock").foregroundStyle(.secondary) }
                        } else {
                            Section { Button { asking = true } label: { Label(g.followsIt ? "Ask to follow" : "Ask to join", systemImage: "person.crop.circle.badge.questionmark") } }
                        }
                    } else {
                        Section { ActionButtonRow(icon: "person.crop.circle.badge.plus", title: g.followsIt ? "Follow" : "Join") { model.join(id) } }
                    }
                }
                if g.isPod, g.members.contains(model.me) {
                    Section { ActionButtonRow(icon: "rectangle.portrait.and.arrow.right", title: "Leave the group", destructive: true) { model.leave(id) } }
                }
            }
        }
        .navigationTitle(model.group(id)?.peopleTitle ?? "Members")
        .navigationBarTitleDisplayMode(.inline)
        // "add one" is an icon top right, never a first row (Xavier, 2026-11-22)
        .toolbar {
            if mayInvite {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { hideKeyboard(); invite = true } label: { Image(systemName: "plus") }
                        .accessibilityLabel("Invite someone")
                        .accessibilityIdentifier("members-invite")
                }
            }
        }
        .navigationDestination(item: $profile) { ProfileView(pubkey: $0.pubkey, pushed: true, group: $0.group).overRoot() }
        .navigationDestination(item: $openRequest) { k in JoinRequestScreen(key: k.key) }
        .modifier(VouchersSheetHost())
        .safeAreaInset(edge: .bottom) { DecisionUndoBar().animation(.snappy, value: model.heldDecisions.count) }
        .sheet(isPresented: $invite) { InviteSheet(id: id) }
        .sheet(isPresented: $asking) { if let g { PodApplySheet(group: g) } }
        .task {
            await model.revalidateConfig()
            await model.askWhois(Array(g?.members ?? []).filter { model.derive.guestJoinKeys.contains($0) })
        }
        .onAppear { if model.launch.screen == "membersinvitech" { DispatchQueue.main.asyncAfter(deadline: .now() + 1) { invite = true } } }
    }
}

/// The counts the header and the pull-down show (from the local log only).
struct ChannelCounts {
    let active: Int
    let photos: Int
    let groups: Int
    let pins: Int
    let events: Int
    let proposals: Int
    let todos: Int
    let todosDone: Int
    let files: Int
    let topics: Int
    let members: Int

    @MainActor init(_ model: AppModel, _ id: String) {
        let d = model.derive
        let all = d.files(id)
        active = d.recentlyActive(id).count
        photos = all.filter(\.isImage).count
        groups = d.pods(id).count
        pins = d.pinned(id).count
        events = d.upcoming(id, now: .now).count
        proposals = d.proposalsIn(id).filter { $0.status.isOpen }.count
        let t = d.tasks(id)
        todos = t.count
        todosDone = t.filter(\.done).count
        files = all.filter { !$0.isImage }.count + d.dropLinks(id, now: .now).count
        let pinnedTopics = d.pinnedTopics(id).filter { $0 != Derive.announcement }
        topics = Set(pinnedTopics + d.topicCounts(id).map(\.topic)).count + (d.hasAnnouncements(id) ? 1 : 0)
        members = model.group(id)?.members.count ?? 0
    }
}
