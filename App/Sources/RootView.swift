import BelfryCore
import SwiftUI

// iPhone: the web's phone layout. The open channel (or Messages, @Mentions) fills the screen; ☰
// (or a swipe from the left edge) slides it to the right and shows the channel drawer under it:
// the belfry's name, Upcoming events, @Mentions, Direct messages, Public channels and Members
// only in the admins' order, and you at the bottom. iPad: the same list as a split view's sidebar.

enum SidebarItem: Hashable {
    case channel(String)
    case messages
    case mentions
    case requests
    case members
    case events
    case settings
    /// The archived channels and groups (the last row of the channel list, SPEC 19.30).
    case archived
    /// The charter's agreements (Town drawer, SPEC 19.32).
    case charter
}

extension SidebarItem {
    var key: String {
        switch self {
        case .channel(let id): return "c:" + id
        case .messages: return "messages"
        case .mentions: return "mentions"
        case .requests, .members: return "members"
        case .events: return "events"
        case .settings: return "settings"
        case .archived: return "archived"
        case .charter: return "charter"
        }
    }

    /// The screen a stored key names (a channel only while it is still there).
    init?(key: String, groups: [Channel]) {
        switch key {
        case "messages": self = .messages
        case "mentions": self = .mentions
        case "members": self = .members
        case "events": self = .events
        case "settings": self = .settings
        case "archived": self = .archived
        case "charter": self = .charter
        default:
            guard key.hasPrefix("c:") else { return nil }
            let id = String(key.dropFirst(2))
            guard groups.isEmpty || groups.contains(where: { $0.id == id }) else { return nil }
            self = .channel(id)
        }
    }
}

struct SearchTarget: Hashable { let channel: String; let message: String }
struct EventKey: Identifiable { let key: String; var id: String { key } }

/// Opens the channel drawer (iPhone); nil where there is none (iPad's sidebar is always there).
struct OpenDrawerKey: EnvironmentKey { static let defaultValue: (() -> Void)? = nil }
extension EnvironmentValues {
    var openDrawer: (() -> Void)? {
        get { self[OpenDrawerKey.self] }
        set { self[OpenDrawerKey.self] = newValue }
    }
}

struct RootView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.horizontalSizeClass) private var hSize
    @State private var selection: SidebarItem?
    @State private var newChannel = false
    /// The category a new channel goes into (the ＋ of a category header).
    @State private var newChannelCategory: String?
    @State private var account = false
    /// The accounts on this phone (behind "you" at the drawer's bottom, SPEC 19.24).
    @State private var switcher = false
    @State private var notifications = false
    @State private var applying = false
    @State private var focus: SearchTarget?
    @State private var visibility = NavigationSplitViewVisibility.automatic
    /// Town's stack (and the iPad's detail).
    @State private var path = NavigationPath()
    @State private var homePath = NavigationPath()
    @State private var calendarPath = NavigationPath()
    @State private var groupsPath = NavigationPath()
    @State private var messagesPath = NavigationPath()
    @State private var drawer = false

    private var phone: Bool { hSize != .regular }
    /// The stack of the place on screen (Town's on iPad).
    private var current: Binding<NavigationPath> {
        guard phone else { return $path }
        switch model.tab {
        case .home: return $homePath
        case .calendar: return $calendarPath
        case .groups: return $groupsPath
        case .messages: return $messagesPath
        case .town: return $path
        }
    }

    private func push<V: Hashable>(_ v: V) { current.wrappedValue.append(v) }

    var body: some View {
        withSheets
            // "Give your new device … access?" over whatever screen is open (board messages/encryption-allow)
            .overlay { if let ask = model.sealed.ask { AllowPrompt(ask: ask) } }
            // board messages/encryption-fresh-elsewhere: over any screen until a button is tapped
            .overlay {
                if model.sealed.freshElsewhere != nil || model.sealed.signedOutOthers != nil || model.launch.screen?.hasPrefix("encelsewhere") == true {
                    FreshElsewherePrompt()
                }
            }
            .fullScreenCover(item: $model.lightbox) { box in
                // UI-103: "Go to the message ›" opens the post where it is (a to-do's picture: the to-do)
                LightboxView(box: box) { s in
                    model.closePlaces += 1
                    if let t = s.todo { model.openTodo = TodoKey(group: s.group, task: t) } else { openChat(s.group, s.message) }
                }
            }
            .sheet(isPresented: $model.joinAsked) { JoinSheet() }
            .sheet(isPresented: $newChannel) {
                NewChannelSheet(category: newChannelCategory) { id in
                    if phone { model.tab = .town }
                    selection = .channel(id)
                }
            }
            .sheet(isPresented: $account) { AccountSheet() }
            .sheet(item: $model.todoDraft) { t in CreateSheet(kind: .todo, parent: t.group, todoFrom: t) }
            .sheet(isPresented: $switcher) {
                AccountsSheet { switcher = false; DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { openMe() } }
            }
            .onChange(of: model.showAccounts) { _, on in if on { model.showAccounts = false; openAccounts() } }
            .onChange(of: model.sealed.openDevices) { _, on in if on { model.sealed.openDevices = false; closeDrawer(); push(PlaceRoute.devices) } }
            .onChange(of: model.showAlmostIn) { _, on in if on { model.showAlmostIn = false; closeDrawer(); push(PlaceRoute.almostIn) } }
            .sheet(isPresented: $model.showCreate) {
                CreateMenuSheet(start: model.tab == .town ? model.townChannel : generalId, first: model.createFirst) { id in
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { openFromCreate(id) }
                }
            }
            .fullScreenCover(isPresented: $model.addingAccount) {
                SignInView(domainHint: nil, onCancel: { model.cancelAddingAccount() })
            }
            .sheet(isPresented: $notifications) { NavigationStack { NotificationsView() } }
            .sheet(isPresented: $applying) { BecomeMemberSheet() }
            .sheet(isPresented: $model.showAddAgent) { AddAgentSheet() }
            .sheet(item: $model.fullMail) { FullMailSheet(ref: $0) }
            .fullScreenCover(isPresented: $model.welcomeShown) { WelcomeFlow() }
            .fullScreenCover(item: $model.nameAsked) { a in WelcomeNameScreen(email: a.email) }
            .onChange(of: model.nameAsked) { _, a in if a == nil { DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { checkWelcome() } } }
            // a new member's first minutes (web welcomeDue): checked on start and when a guest becomes a member
            .onChange(of: model.derive.amGuest) { _, _ in checkWelcome() }
            .onChange(of: model.charterRules.count) { _, _ in checkWelcome() }
            .task { try? await Task.sleep(nanoseconds: 1_500_000_000); checkWelcome() }
    }

    private func openChat(_ id: String, _ linked: String?) {
        closeDrawer()
        // a message link (board channels/message-link): a message of the feed is scrolled to; a
        // thread reply opens its thread; anything else says "This message isn't available"
        var message = linked
        if let mid = linked {
            switch model.derive.messagePlace(id, mid) {
            case .message: break
            case .reply(let root):
                message = nil
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { model.openThread = ThreadRoute(group: id, root: root, focus: mid) }
            case .missing:
                message = nil
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { withAnimation { model.missingMessage = id } }
            }
        }
        // a chat pushes over the place it was opened from (Home, Calendar, Groups)
        if phone && model.tab != .town {
            pushChat(id, message)
            return
        }
        focus = message.map { SearchTarget(channel: id, message: $0) }
        if selection == .channel(id) { path = NavigationPath() } else { selection = .channel(id) }
    }

    private var routed: some View {
        layout
        .environment(\.openChannel) { id, message in openChat(id, message) }
        // links in people's text (SPEC 19.36 note): this belfry's channel / guest / event links
        // open here, the rest in the browser
        .environment(\.openURL, OpenURLAction { url in
            if url.scheme == "belfry-channel", let gid = url.pathComponents.last?.removingPercentEncoding { openChat(gid, nil); return .handled }
            if url.scheme == "belfry-event", let c = url.pathComponents.last?.removingPercentEncoding { model.openEvent = c; return .handled }
            if url.scheme == "belfry-user", let pk = url.pathComponents.last, isHex64(pk) { model.openProfile = pk; return .handled }
            if model.openRef(url, openChannel: { id, m in openChat(id, m) }) { return .handled }
            switch Links.target(url, domain: model.config.domain) {
            case .channel(let gid): openChat(gid, nil); return .handled
            case .message(let gid, let mid): openChat(gid, mid); return .handled
            case .app: model.handle(url: url); return .handled
            case .browser: return .systemAction
            }
        })
        .onChange(of: model.pushRoute) { _, r in
            guard let r else { return }
            model.pushRoute = nil
            push(r)
        }
        .onChange(of: model.tabReselected) { _, _ in current.wrappedValue = NavigationPath(); closeDrawer() }
        .onChange(of: model.townTapped) { _, _ in
            closeDrawer()
            if model.townTapOnTown, selection == .channel(generalId), path.isEmpty {
                model.feedToEnd += 1
            } else {
                // Town stays built behind the other places: it still opens on the newest message
                if selection != .channel(generalId) { selection = .channel(generalId) } else if path.isEmpty { model.feedToEnd += 1 }
                path = NavigationPath()
            }
        }
        .onChange(of: model.tab) { _, t in
            closeDrawer()
            if !model.isDemo { UserDefaults.standard.set(t.rawValue, forKey: AppModel.perAccount("belfry-last-tab")) }
        }
        .onChange(of: selection) { _, v in
            if case .channel(let id) = v { model.townChannel = id }
            path = NavigationPath()
            // offline first: the next start opens here, from disk, before any network work
            if let v, !model.isDemo { UserDefaults.standard.set(v.key, forKey: AppModel.perAccount("belfry-last-screen")) }
        }
        .onChange(of: model.messageAuthor) { _, pk in
            guard let pk else { return }
            model.messageAuthor = nil
            let conv = MailThreads.nostrConv(author: pk, pTags: [], me: model.me)
            if phone {
                // MSG-112 (Xavier, 21 Dec): back goes where you came from. The conversation is pushed
                // on the place on screen (over the profile, the channel…), not opened on Messages.
                push(ConvRoute(conv: conv))
                return
            }
            selection = .messages
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                var p = NavigationPath()
                p.append(ConvRoute(conv: conv))
                path = p
            }
        }
    }

    private var withSheets: some View {
        withLife
        // an event slides in on the main screen's stack (its screen: header, chat, photos, people)
        .onChange(of: model.openEvent) { _, k in
            guard let k else { return }
            model.openEvent = nil
            let ticket = model.openEventTicket
            model.openEventTicket = nil
            closeDrawer()
            push(EventRoute(key: k, ticket: ticket))
        }
        .sheet(item: Binding(get: { model.showEvents.map { EventKey(key: $0) } }, set: { model.showEvents = $0?.key })) { k in
            EventsList(channel: k.key.isEmpty ? nil : k.key)
        }
        // a group's page slides in on the main screen's stack, never a bottom sheet; an archived
        // group opens read only; a deleted one says so (SPEC 19.30)
        .onChange(of: model.openGroup) { _, id in
            guard let id else { return }
            model.openGroup = nil
            hideKeyboard()
            closeDrawer()
            if model.derive.isArchived(id) { push(ChannelRoute(id: id)) } else { push(GroupRoute(id: id)) }
        }
        // a profile slides in on the main screen's stack (Contacts), never a bottom sheet
        .onChange(of: model.openProfile) { _, pk in
            guard let pk else { return }
            model.openProfile = nil
            closeDrawer()
            push(ProfileKey(pubkey: pk))
        }
        // a to-do named in a message opens its own screen
        .onChange(of: model.openTodo) { _, k in
            guard let k else { return }
            model.openTodo = nil
            hideKeyboard()
            closeDrawer()
            push(k)
        }
        .sheet(item: Binding(get: { model.guestReading || model.pendingCard != nil ? nil : model.pendingInvite }, set: { if $0 == nil { model.pendingInvite = nil } })) { inv in
            JoinWithAccountSheet(invite: inv)
        }
        // a printed card scanned while signed in: start its group or topic (a short task: a sheet)
        .sheet(isPresented: Binding(get: { model.pendingCard != nil }, set: { if !$0 { model.cardDone() } })) {
            if let c = model.pendingCard { CardScreen(card: c).id(c.key) }
        }
    }

    private func applyPush(_ p: PushOpen) {
        closeDrawer()
        if let id = p.channel {
            if phone { model.tab = .town }
            focus = p.message.map { SearchTarget(channel: id, message: $0) }
            if let root = p.thread { model.openThread = ThreadRoute(group: id, root: root) }
            if selection == .channel(id) { path = NavigationPath() } else { selection = .channel(id) }
        } else if let from = p.dmFrom {
            let conv = MailThreads.nostrConv(author: from, pTags: [], me: model.me)
            if phone {
                var np = NavigationPath()
                np.append(ConvRoute(conv: conv))
                messagesPath = np
                model.tab = .messages
            } else {
                selection = .messages
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                    var np = NavigationPath()
                    np.append(ConvRoute(conv: conv))
                    path = np
                }
            }
        } else if phone {
            // Navigation v2: Messages is a place of the bar
            model.tab = .messages
            messagesPath = NavigationPath()
        } else {
            selection = .messages
        }
    }

    private var withPush: some View {
        routed
        .onChange(of: model.pushOpen) { _, p in
            guard let p else { return }
            model.pushOpen = nil
            applyPush(p)
        }
        .onChange(of: model.joinedChannel) { _, id in
            guard let id else { return }
            model.joinedChannel = nil
            if phone { model.tab = .town }
            selection = .channel(id)
        }
    }

    private var withLife: some View {
        withPush
        // no keyboard over a sheet
        .onChange(of: model.openProfile) { _, v in if v != nil { hideKeyboard() } }
        .onChange(of: model.openEvent) { _, v in if v != nil { hideKeyboard() } }
        .onChange(of: model.joinAsked) { _, v in if v { hideKeyboard() } }
        .alert("This device was removed", isPresented: Binding(get: { model.removedNotice != nil }, set: { if !$0 { model.removedNotice = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(model.removedNotice ?? "") }
        .alert(model.website ?? "", isPresented: Binding(get: { model.website != nil }, set: { if !$0 { model.website = nil } })) {
            Button("OK") { model.website = nil }
        }
        .onAppear {
            if selection == nil, !model.isDemo, let k = UserDefaults.standard.string(forKey: AppModel.perAccount("belfry-last-screen")) {
                selection = SidebarItem(key: k, groups: model.groups)
            }
            if selection == nil { selection = firstChannel() }
            if !model.isDemo, let t = UserDefaults.standard.string(forKey: AppModel.perAccount("belfry-last-tab")).flatMap(AppTab.init(rawValue:)) {
                model.tab = t
            }
            if model.guestReading || model.derive.amGuest, model.tab == .groups || model.tab == .messages { model.tab = .home }
            applyLaunchScreen()
            // a guest link's channel, set while the loading screen stood here
            if let id = model.joinedChannel {
                model.joinedChannel = nil
                // from a printed card: straight to its topic or group (anyone else starts on Home)
                if phone, model.guestCardTopic == id || model.cardWelcome == id { model.tab = .town }
                selection = .channel(id)
            }
            // a notification tap that arrived on cold launch or right after switching accounts
            if let p = model.pushOpen {
                model.pushOpen = nil
                applyPush(p)
            }
        }
        .onChange(of: model.version) { _, _ in if selection == nil { selection = firstChannel() } }
    }

    @ViewBuilder private var layout: some View {
        if hSize == .regular {
            NavigationSplitView(columnVisibility: $visibility) {
                drawerList(inDrawer: false)
            } detail: {
                detail
            }
        } else {
            // one menu around the system's tab bar; a place is built when first opened and stays
            DrawerContainer(open: $drawer, edgeSwipe: current.wrappedValue.isEmpty && model.pushedOverRoot == 0) {
                drawerList(inDrawer: true)
            } main: {
                let guest = model.derive.amGuest || model.guestReading
                TabView(selection: Binding(get: { model.tab }, set: { model.tabTapped($0) })) {
                    NavigationStack(path: $homePath) { HomeView().placeDestinations() }.place(.home, model)
                    NavigationStack(path: $calendarPath) { CalendarView().placeDestinations() }.place(.calendar, model)
                    if !guest {
                        NavigationStack(path: $messagesPath) { MessagesView().placeDestinations() }.place(.messages, model)
                        NavigationStack(path: $groupsPath) { GroupsView().placeDestinations() }.place(.groups, model)
                    }
                    detail.place(.town, model)
                }
                .environment(\.openDrawer) { openDrawer() }
                // co-host invitations for Calendar's count, before Calendar is ever opened (not for guests)
                .task { if !guest { await model.loadCohostInvites() } }
            }
            .environment(\.openConversation) { conv in push(ConvRoute(conv: conv)) }
        }
    }

    /// A channel, group or event's chat pushed on the place on screen.
    private func pushChat(_ id: String, _ message: String?) {
        if Channel.typeOf(id) == .event, let e = model.derive.eventOfGroup(id), e.isNew {
            push(EventRoute(key: e.coord, focus: message))
        } else {
            push(ChatRoute(id: id, focus: message))
        }
    }

    /// Create → Message: the channel with the keyboard up.
    private func openFromCreate(_ id: String) {
        model.focusComposer = id
        if phone && model.tab != .town { pushChat(id, nil) } else { selection = .channel(id) }
    }

    private func checkWelcome() {
        // the name step of a member invitation comes first; the charter after it
        if model.nameAsked == nil && !model.welcomeShown && model.welcomeDue() { hideKeyboard(); model.welcomeShown = true }
    }

    /// Accounts: a screen pushed on the place on screen (iPhone; rows open screens, never sheets),
    /// the sheet on iPad.
    private func openAccounts() {
        closeDrawer()
        if phone { push(PlaceRoute.accounts) } else { switcher = true }
    }

    /// Me: pushed on the place on screen (phone), the sheet on iPad.
    private func openMe() {
        closeDrawer()
        if phone { push(PlaceRoute.me) } else { account = true }
    }

    private var detail: some View {
        NavigationStack(path: $path) {
            SwiftUI.Group {
            switch selection {
            case .channel(let id):
                // an event's group opens as the event (Your events in the drawer)
                if Channel.typeOf(id) == .event, let e = model.derive.eventOfGroup(id), e.isNew {
                    EventScreen(key: e.coord, focus: focus?.channel == id ? focus?.message : nil, root: true).id(id + (focus?.channel == id ? focus?.message ?? "" : ""))
                } else {
                    // the channel, or "This group has been deleted"
                    ChannelScreen(id: id, focus: focus?.channel == id ? focus?.message : nil)
                }
            case .messages: MessagesView()
            case .mentions: MentionsView()
            case .requests: MembersDirectory()
            case .members: MembersDirectory()
            case .events: EventsScreen()
            case .settings: BelfrySettings(screen: true)
            case .archived: ArchivedScreen()
            case .charter: CharterView().toolbar { ToolbarItem(placement: .topBarLeading) { DrawerButton() } }
            case nil: ContentUnavailableView("Pick a channel", systemImage: "number", description: Text("Your community's channels are in the list."))
                    .toolbar { ToolbarItem(placement: .topBarLeading) { DrawerButton() } }
            }
            }
            .placeDestinations()
        }
        .environment(\.openConversation) { conv in
            if phone { path.append(ConvRoute(conv: conv)); return }
            var p = NavigationPath()
            p.append(ConvRoute(conv: conv))
            path = p
        }
    }

    private func drawerList(inDrawer: Bool) -> some View {
        ChannelDrawer(current: model.tab != .town && phone ? nil : selection, inDrawer: inDrawer,
                      onHome: phone && model.tab == .home,
                      select: { item in
                          // from the drawer of Home, Calendar or Groups: the row opens in Town
                          if phone && model.tab != .town {
                              path = NavigationPath()
                              selection = item
                              model.tab = .town
                              return
                          }
                          if selection == item { path = NavigationPath() } else { selection = item }
                          closeDrawer()
                      },
                      today: {
                          homePath = NavigationPath()
                          if model.tab == .home { closeDrawer() } else { model.tab = .home }
                      },
                      newChannel: { hideKeyboard(); newChannelCategory = nil; newChannel = true },
                      newChannelIn: { c in hideKeyboard(); newChannelCategory = c; newChannel = true },
                      account: { hideKeyboard(); openAccounts() },
                      openMe: { hideKeyboard(); openMe() },
                      apply: { hideKeyboard(); applying = true },
                      open: { target in
                          focus = target
                          selection = .channel(target.channel)
                          closeDrawer()
                      },
                      go: { t in
                          closeDrawer()
                          if model.tab == t { current.wrappedValue = NavigationPath() } else { model.tab = t }
                      },
                      push: { r in closeDrawer(); push(r) },
                      newGroup: { hideKeyboard(); closeDrawer(); push(PlaceRoute.newGroup) })
    }

    private func openDrawer() {
        hideKeyboard()
        withAnimation(.snappy(duration: 0.25)) { drawer = true }
    }

    private func closeDrawer() {
        guard drawer else { return }
        withAnimation(.snappy(duration: 0.2)) { drawer = false }
    }

    /// Where the app opens: #general, else the first channel.
    private func firstChannel() -> SidebarItem? {
        let chans = model.groups.filter { $0.type == .channel }
        guard let g = chans.first(where: { $0.name == "general" }) ?? chans.first else { return nil }
        return .channel(g.id)
    }

    private func applyLaunchScreen() {
        // screenshots: the earlier screens are Town's; the places of the bottom bar have their own
        if model.launch.screen != nil { model.tab = .town }
        switch model.launch.guest {
        case "home": model.tab = .home
        case "calendar": model.tab = .calendar
        case "applied":
            model.tab = .home
            model.applyState = ApplyStatus(application: MyApplication(id: 1, state: "new", vouches: 1, needed: 2,
                                                                      vouchedBy: [.init(pubkey: Demo.signer("dev").pubkey, name: "Dev Patel")]),
                                           until: Int.now + 7 * 86400, accept: "vouches")
        case "apply":
            model.tab = .home
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { applying = true }
        case "drawer":
            model.tab = .town
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { openDrawer() }
        case .some: model.tab = .town
        case nil: break
        }
        switch model.launch.screen {
        case "home", "homecalm", "todaysheet", "todaypopover", "todaymenu2", "longfeedhome": model.tab = .home
        case "calendar", "cohostcalmany", "cohostlist", "cohostundo": model.tab = .calendar
        // board events/cohost-list-open: Invited, then its first co-host row's event (demo invitations)
        case "cohostopen": model.tab = .calendar   // CalendarView opens the event once the demo has it
        case "groups": model.tab = .groups
        // boards groups/new, groups/new-pick (canvas v183)
        case "groupnew":
            model.tab = .groups
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { groupsPath.append(PlaceRoute.newGroup) }
        case "groupnewpick":
            model.tab = .groups
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { groupsPath.append(GroupPick(id: "pod-seed-swap-5e1d")) }
        case "grouptags", "grouptagstyping":
            // a group's Settings with its tags (boards groups/settings-tags, -tags-typing)
            model.tab = .groups
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { groupsPath.append(ChatRoute(id: "pod-garden-crew-8a1c")) }
        case "groupsall", "groupstag":
            model.tab = .groups // groupstag: GroupsView picks the #garden chip
        case "create":
            model.tab = .home
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { model.createFirst = .message; model.showCreate = true }
        case "town": selection = .channel(generalId)
        case "towndrawer":
            selection = .channel(generalId)
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { openDrawer() }
        case "mytodos", "mytodosadd":
            model.tab = .home
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { homePath.append(PlaceRoute.todos) }
        case "charter": selection = .charter
        case "charterhome":
            model.tab = .home
        case "whoagreed": selection = .charter // CharterView opens the first rule's list
        case "agreement": selection = .charter // CharterView opens the new agreement form
        case "myprofile", "profileqr", "profileqremail":
            selection = .channel(generalId)
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { model.openProfile = model.me }
        case "addagent":
            selection = .channel(generalId)
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { model.openProfile = model.me } // ProfileView opens the sheet
        case "mailfeed", "inboxpull", "inboxemails", "unverified", "unverifiedthread": selection = .channel("hello-79f0")
        case "mailthread", "mailreply", "mailcomment", "mailpulled", "mailthreadlock":
            selection = .channel("hello-79f0")
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                if let t = model.derive.shownMailThreads("hello-79f0").first { model.openThread = ThreadRoute(group: "hello-79f0", root: t.id) }
            }
        case "fullmail":
            selection = .channel(generalId)
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                let m = model.derive.messages(generalId).last { if case .memberMail = $0.special { return true } else { return false } }
                if let m, case .memberMail(let subject, let o?) = m.special { model.fullMail = FullMailRef(subject: subject, original: o) }
            }
        case "meplace", "typingsetting", "enconlydevice", "outsideprivacy":
            selection = .channel(generalId)
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { path.append(PlaceRoute.me) }
        case "composerattach", "feed", "bellsheet", "belleverything", "activityfolded", "activityopen", "reactors", "thread", "details", "invite", "invitesearch", "inviteexternal", "actions", "pulldown", "pullfull", "menu", "delete", "edit", "threadscreen", "threadlong", "reflink", "chsearch", "add", "composer", "composermention", "encelsewhere", "encelsewheredone", "typing", "typingtwo", "typingmany": selection = .channel(generalId)
        case "drawer", "channels":
            selection = .channel(generalId)
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { openDrawer() }
        // a branded belfry: the channel (title, +, a mention), the New channel sheet (Cancel, Create off)
        case "brandfeed": selection = .channel(generalId)
        case "brandnewchannel":
            selection = .channel(generalId)
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { newChannel = true }
        case "pod": selection = .channel("pod-seed-swap-5e1d")
        case "linkboxes": selection = .channel("garden-3f2a")
        case "pullempty", "pullemptyclosed": selection = .channel("kitchen-7d10")
        case "group":
            selection = .channel(generalId)
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { model.openGroup = "pod-seed-swap-5e1d" }
        // SPEC 19.30: the cards of a deleted and an archived group, a link to the deleted one,
        // the archived one read only, the Archived list
        case "groupcards": selection = .channel(generalId) // ChannelView scrolls to the cards
        case "groupdeleted": selection = .channel(Demo.deletedGroup)
        case "grouparchived":
            selection = .channel(generalId)
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { model.openGroup = Demo.archivedGroup }
        case "archivedlist": selection = .archived
        case "mycard":
            selection = .members
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { model.openProfile = model.me }
        case "rolepicker":
            selection = .members
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { model.openProfile = Demo.signer("dev").pubkey }
        case "myagent", "agentrename", "agentprompt", "agentpromptedit", "agentprompterror", "agentpromptlong", "agentpromptdiscard", "agentpromptempty", "agentpromptemptyedit":
            // UI-65: my agent's profile (Name, Prompt, Remove), its Rename screen; SPEC 19.79: its Prompt
            // screen (the profile pushes it for `agentprompt…edit/error/long/discard`)
            selection = .members
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { model.openProfile = Demo.signer("helper").pubkey }
        case "guestprofile", "guestagentprofile":
            // a guest's card (board home/profile-guest): Lou, with the tags the register holds; the guest agent
            selection = .channel(generalId)
            let who = Demo.signer(model.launch.screen == "guestprofile" ? "guest" : "helper").pubkey
            model.guestTags[Demo.signer("guest").pubkey] = ["repair", "sewing", "bikes"]
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { model.openProfile = who }
        case "profile":
            selection = .channel(generalId)
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { model.openProfile = Demo.signer("ana").pubkey }
        // boards todo-column/phone-profile, -phone-one-person: Lina's profile with its To-dos card;
        // its All to-dos pushed (ProfileView pushes it)
        case "profiletodos", "profiletodosall":
            selection = .channel(generalId)
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { model.openProfile = Demo.signer("lina").pubkey }
        case "notifications":
            selection = .channel(generalId)
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { notifications = true }
        case "accounts", "about", "diagnostics":
            selection = .channel(generalId)
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { openAccounts(); if (model.launch.screen == "about" || model.launch.screen == "diagnostics") && phone { push(PlaceRoute.about) } }
        case "editprofile", "me":
            selection = .channel(generalId)
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { account = true }
        case "members", "todos", "todo", "todoassign", "photos", "log", "chsettings", "pinned", "membersinvitech": selection = .channel(generalId)
        // the end of a channel's Settings (E-mail, Pin): the garden, which Sam does not administer
        // by role but the demo's steward edits
        case "chsettingsend": selection = .channel("garden-3f2a")
        // files: #website holds pictures of four shapes and a PDF (CH-122)
        case "website", "websitethread", "notify", "chvisibility", "chpublic", "files", "filesimages", "filesfiles": selection = .channel("website")
        case "reqclose", "reqcloseconfirm", "waitingsheet": selection = .channel("requests")
        // UI-100 / PRIV-54: the tall field in a published channel (focused, with lines, its sheet)
        case "publicline", "publiclines", "publicsheet", "publicchannel", "publiclong": selection = .channel("repair-cafe-91bc")
        case "ogpreview", "ogcomposer", "longfeed", "longfeedseen", "longfeedhome": selection = .channel("tools-2b8e")
        case "closedask", "closedpending", "closedrequests": selection = .channel("board-5d1e")
        case "settingsfailed", "settingsfailedalert": selection = .channel("garden-3f2a")
        // Navigation v2 (2026-11-22)
        case "messagestab": model.tab = .messages
        case "addchannel", "addchanneltyping":
            selection = .channel(generalId)
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { path.append(PlaceRoute.addChannel) }
        case "channelpreview": selection = .channel("repair-cafe-91bc")
        case "receiptssome", "receiptsall", "receiptsoff":
            if model.launch.screen == "receiptsoff" { model.receiptSettings.readReceipts = false }
            selection = .channel("repair-cafe-91bc")
        case "channelpin": selection = .channel("repair-cafe-91bc")
        case "reflinkhome":
            // a thread of #general opened over the chat pushed on Home (the message-link fix's test)
            model.tab = .home
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { homePath.append(ChatRoute(id: generalId)) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 3.5) {
                if let root = model.derive.messages(generalId).last(where: { $0.text.hasPrefix("Who waters the garden") }) {
                    model.openThread = ThreadRoute(group: generalId, root: root.id)
                }
            }
        case "homemessages":
            // Home's Messages tile: Messages pushed on Home (‹ only, no ☰)
            model.tab = .home
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { homePath.append(PlaceRoute.messages) }
        case "homedrawer":
            model.tab = .home
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { openDrawer() }
        case "calendardrawer":
            model.tab = .calendar
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { openDrawer() }
        case "settingschannels", "channelend", "channelendconfirm", "channelarchive":
            selection = .settings
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { path.append(PlaceRoute.channels) }
        case "proposal", "proposalup", "proposalfull": selection = .channel("prop-quiet-hours-after-22-00-7f3a2b")
        case "events": selection = .events
        // the hosts' Asking and Earlier rows: the event once the demo has it (opened too early it
        // read "There is no such event here", run 51296637495)
        case "applications":
            selection = .channel(generalId)
            Task { @MainActor in
                for _ in 0..<80 where model.derive.eventByKey("2026-gwday1") == nil { try? await Task.sleep(nanoseconds: 100_000_000) }
                try? await Task.sleep(nanoseconds: 500_000_000)
                model.openEvent = "2026-gwday1"
            }
        // the garden work day, its place changed and Save tapped: "Save changes?" (testTellThePeopleGoing)
        case "eventsave":
            selection = .channel(generalId)
            Task { @MainActor in
                for _ in 0..<80 where model.derive.eventByKey("2026-gwday1") == nil { try? await Task.sleep(nanoseconds: 100_000_000) }
                try? await Task.sleep(nanoseconds: 500_000_000)
                model.openEvent = "2026-gwday1"
            }
        case "eventhost", "eventtickets", "eventticket", "eventticketedit":
            selection = .channel(generalId)
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { model.openEvent = "2026-gwday1" }
        // discount codes (EV-73): the garden work day Sam hosts; EventScreen and CodesUI open the rest
        // the hosts' screens: the list (and the code) pushed straight onto Town's stack as soon as
        // the demo has the event; pushes chained through the event screen were missed (runs
        // 49883554363, 49892314491). CodesUI opens New code itself.
        // a belfry with application threads: Apply opens the event's web page inside the app
        case "applyweb":
            selection = .channel(generalId)
            model.config.eventApplications = "thread"
            // once: this runs again when the screen comes back from under Safari's view, and
            // opened the page again each time it was closed (run 51371416498)
            guard !LaunchOnce.webPage else { break }
            LaunchOnce.webPage = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                if let u = EventApply.page(chat: model.config.chatURL, link: "2026-gwday1") { openWebPage(u) }
            }
        // an application's thread as a host, the hosts' group, and my own application, on a belfry
        // with sealed threads: read only, and opening one sends nothing (the lead, 23 Dec)
        case "appthread", "apphosts", "appmine":
            selection = .channel(generalId)
            let which = model.launch.screen ?? ""
            Task { @MainActor in
                for _ in 0..<80 where model.derive.eventByKey("2026-gwday1") == nil { try? await Task.sleep(nanoseconds: 100_000_000) }
                try? await Task.sleep(nanoseconds: 300_000_000)
                if let e = model.derive.eventByKey("2026-gwday1") {
                    model.appGroups[Demo.appThread] = AppGroup(kind: .thread, d: e.d, link: e.link, title: e.title,
                                                               applicant: DemoApplication.lena, person: "Lena Fischer")
                    model.appGroups[Demo.appHosts] = AppGroup(kind: .hosts, d: e.d, link: e.link, title: e.title)
                }
                model.appGroups[Demo.appMine] = AppGroup(kind: .thread, d: "2026-rpcafe", link: "2026-rpcafe", title: "Repair café", applicant: model.me)
                model.version += 1
                selection = .channel(which == "appthread" ? Demo.appThread : which == "apphosts" ? Demo.appHosts : Demo.appMine)
            }
        // news in a conversation and in a group I'm in: the bar's counts (testNativeTabBar)
        case "barcounts":
            model.tab = .home
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 2_500_000_000)
                try? await model.dms?.demoDM(from: Demo.signer("lina"), text: "Are you there?", at: Int.now)
                _ = model.engine?.add([NostrEvent(id: String(format: "%064x", 910_001), pubkey: Demo.signer("ben").pubkey, createdAt: Int.now, kind: 9,
                                                  tags: [["h", "pod-garden-crew-8a1c"]], content: "The hose is fixed")], verify: false)
                _ = model.engine?.add([NostrEvent(id: String(format: "%064x", 910_002), pubkey: Demo.signer("ben").pubkey, createdAt: Int.now, kind: 9,
                                                  tags: [["h", generalId]], content: "Soup at seven")], verify: false)
            }
        // 50 messages by someone else in the channel on screen, in one second; then how many
        // snapshots the main thread built for them (testABurstInTheApp)
        case "burst", "burstlater":
            selection = .channel(generalId)
            Task { @MainActor in
                // "burstlater": time for the test to scroll up first
                try? await Task.sleep(nanoseconds: model.launch.screen == "burst" ? 5_000_000_000 : 14_000_000_000)
                FeedPosition.trace = []
                let before = Derive.builtOnMain, ben = Demo.signer("ben").pubkey
                for i in 0..<50 {
                    _ = model.engine?.add([NostrEvent(id: String(format: "%064x", 900_000 + i), pubkey: ben, createdAt: Int.now, kind: 9,
                                                  tags: [["h", generalId]], content: "Burst \(i)")], verify: false)
                    try? await Task.sleep(nanoseconds: 20_000_000)
                }
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                model.toast = "Built on main: \(Derive.builtOnMain - before)"
            }
        // an application with its answers, as a host of the garden work day reads it
        case "application":
            selection = .channel(generalId)
            Task { @MainActor in
                for _ in 0..<80 where model.derive.eventByKey("2026-gwday1") == nil { try? await Task.sleep(nanoseconds: 100_000_000) }
                try? await Task.sleep(nanoseconds: 300_000_000)
                guard let e = model.derive.eventByKey("2026-gwday1") else { return }
                model.appGroups[DemoApplication.thread] = AppGroup(kind: .thread, d: e.d, link: e.link, title: e.title,
                                                                   applicant: DemoApplication.lena, person: "Lena Fischer")
                push(ApplicationRoute(thread: DemoApplication.thread))
            }
        case "codes", "codesempty", "codesnew", "codesnewtaken", "codesdetail", "codespaused", "codesdelete":
            selection = .channel(generalId)
            let s = model.launch.screen ?? ""
            Task { @MainActor in
                for _ in 0..<80 where model.derive.eventByKey("2026-gwday1") == nil { try? await Task.sleep(nanoseconds: 100_000_000) }
                try? await Task.sleep(nanoseconds: 300_000_000)
                push(CodesRoute(event: "2026-gwday1"))
                let code = s == "codespaused" ? "EARLYMILL" : ["codesdetail", "codesdelete"].contains(s) ? "NEIGHBOUR10" : nil
                if let code { push(CodesRoute(event: "2026-gwday1", code: code)) }
            }
        // the buyer: the event (the sheet's host) as soon as the demo has it; EventScreen opens Your order
        case "checkoutcode", "checkoutcodeapplied", "checkoutcodepaused":
            selection = .channel(generalId)
            Task { @MainActor in
                for _ in 0..<80 where model.derive.eventByKey("2026-gwday1") == nil { try? await Task.sleep(nanoseconds: 100_000_000) }
                model.openEvent = "2026-gwday1"
            }
        case "meeting", "meetingpeople":
            selection = .channel(generalId)
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { model.openEvent = "2026-mtg001" }
        case "meetingform":
            selection = .channel(generalId)
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { model.launchMeetingForm = true }
        case "eventform":
            selection = .channel(generalId)
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { model.launchEventForm = true }
        case "event", "eventup", "eventtiny", "eventfull", "eventsignup", "eventsignuppass", "eventsignupused", "eventapplyticket", "eventaddress", "eventqr", "eventinvite", "eventphotos", "eventpeople", "ticket", "checkin", "eventrole", "eventonline":
            selection = .channel(generalId)
            // eventonline: the demo's online event (0.8.0, one-shape/event-default-online)
            let soon = ["eventaddress", "eventqr"].contains(model.launch.screen ?? "") ? 1.0 : 2.0
            // a belfry with application threads, and a ticket by application (the demo adds one for
            // this screen): its Apply opens the event's web page
            if model.launch.screen == "eventapplyticket" { model.config.eventApplications = "thread" }
            DispatchQueue.main.asyncAfter(deadline: .now() + soon) { model.openEvent = model.launch.screen == "eventonline" ? "garden-planning" : "repair-cafe" }
        case "stewardoutside", "stewardhold", "stewarddelete": selection = .channel("pod-seed-swap-5e1d")
        case "stewardnone": selection = .channel(Demo.orphanGroup)
        case "cohostbanner", "cohostaccepted":
            // the garden planning event, as soon as the demo has it (the shot is taken at ~6 s)
            selection = .channel(generalId)
            Task { @MainActor in
                for _ in 0..<40 where model.derive.eventByLink("garden-planning") == nil { try? await Task.sleep(nanoseconds: 100_000_000) }
                model.openEvent = "garden-planning"
            }
        case "checkincard":
            // a ticket link opened by Sam (the café's steward): the check-in card for Chloé's ticket
            selection = .channel(generalId)
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                if let e = model.derive.eventByLink("repair-cafe") {
                    model.openEventTicket = AppModel.demoTicketCode(e.d, Demo.signer("chloe").pubkey)
                }
                model.openEvent = "repair-cafe"
            }
        case "membersinvite": selection = .members
        case "messages", "newmessage", "messagesagents", "messagesnoagent", "notesempty", "notesunsealed", "conversation", "ogdm", "mail", "mailpictures", "sendstill", "sendnotyet", "sendwhy", "tickssheet", "dmfiles", "dmfilessending", "typingdm", "typinglist", "dmthread", "outsiderow", "outsiderequests", "outsiderequest", "outsideblock", "outsidethread", "outsidethreaddark", "outsidemarks", "outsidefailed", "outsidelock", "outsidenew", "maillock": selection = .messages
        // boards messages/encryption-*: MessagesView and ConversationView open the rest
        case "agentlock", "dmtodos", "dmtodospulled", "dmtodosadd", "dmtodosassign", "dmtodosgroup", "dmtodosgrouppulled", "dmtodosgroupadd", "dmtodosagent", "dmtodosagentpulled", "dmtodosgroupfilter": selection = .messages
        case "e3notes", "e3noteswho", "e3who", "e3card", "e3cardunnamed", "e3cardremove", "e3earlier", "e3earlierthread", "e3asked", "e3fork", "e3strange", "e3full": selection = .messages
        case "encthread", "e2elock", "encdevices", "encgroup", "encmail", "encmaildevices", "encnewdevice", "encdeviceadded", "encdeviceswaiting", "encwaitinglist", "encchecking", "enchow", "encfresh", "encfreshconfirm", "encallow", "encallowfull", "encallowwaiting", "encwaiting", "encheld", "encshare", "enclocked", "encshared", "encsharedwhy": selection = .messages
        // boards home/mail-client-*: Me (the Apps row), the Mail client screen and its steps, Devices
        case "mailclientaccount":
            selection = .channel(generalId)
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { push(PlaceRoute.me) }
        case "mailclientoff", "mailclienton", "mailclientname", "mailclientmore", "mailclientpassword", "mailclientcopied", "mailclientsetup", "mailclientturnoff", "mailclientdetails", "mailclientunlockwrong", "mailclientremove", "mailclientremovelast":
            selection = .channel(generalId)
            // the demo state first, then the whole stack in one push (Mail client and the step on
            // it), as Devices: steps chained at fixed delays were caught before or mid-slide
            let screen = model.launch.screen ?? ""
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                if model.isDemo, model.mailClient == nil { model.mailClient = model.demoMailClient() }
                var p = current.wrappedValue
                p.append(PlaceRoute.mailClient)
                for step in MailShotRoute.steps(screen) { p.append(step) }
                current.wrappedValue = p
            }
        // UI-87 boards branding/backdrop-*: an empty channel over the backdrop; Belfry settings ›
        // Branding › Backdrop and its screens, pushed in one go over Belfry settings
        case "backdropchannel", "backdroplivechannel": selection = .channel("tools-2b8e")
        case "backdroprow", "backdropkind", "backdroppicture", "backdroppicturecustom", "backdropsaving", "backdropvideo", "backdroplive", "backdroppreview":
            selection = .settings
            let screen = model.launch.screen ?? ""
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                var p = current.wrappedValue
                for step in BackdropShotRoute.steps(screen) { p.append(step) }
                current.wrappedValue = p
            }
        case "mailclientdevices":
            selection = .channel(generalId)
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { push(PlaceRoute.devices) }
        case "encremove", "encdevicesnotallowed", "encdevicesadded":
            selection = .channel(generalId)
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { push(PlaceRoute.devices) }
        case "enclinked":
            selection = .channel(generalId)
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { push(PlaceRoute.linked) }
        case "mentions": selection = .mentions
        case "requests", "requestopen", "requestundo", "requestaccepted", "requestfailed", "vouchwho", "requestthread", "requestlist": selection = .requests
        case "directory", "membersagents", "memberssearch": selection = .members
        case "settings":
            selection = .channel(generalId)
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { openDrawer() }
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { selection = .settings; closeDrawer() }
        case "search":
            selection = .channel(generalId)
            model.drawerQuery = "ladder"
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { openDrawer() }
        default: break
        }
    }
}

/// ☰ at the top left of the screen under the drawer, with the count of what waits for me.
struct DrawerButton: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.openDrawer) private var openDrawer
    var body: some View {
        if let openDrawer {
            // Navigation v2 (board nav2/drawer): the new items across the menu's rows (channels,
            // groups, messages), a black total; the red count is on Mentions
            let n = model.menuUnread
            Button(action: openDrawer) {
                // the count stays inside the label's own frame: drawn outside it, the bar's glass
                // circle cut it for a second while a screen came in (Xavier, 20 Dec)
                Image(systemName: "line.3.horizontal")
                    .frame(width: 40, height: 36)
                    .overlay(alignment: .topTrailing) {
                        if n > 0 {
                            Text(n > 99 ? "99+" : "\(n)")
                                .font(.caption2.weight(.bold)).monospacedDigit()
                                .foregroundStyle(Color(uiColor: .systemBackground))
                                .padding(.horizontal, 4).frame(minWidth: 16, minHeight: 16)
                                .background(Color.primary, in: Capsule())
                                .offset(x: 2, y: 0)
                        }
                    }
            }
            .accessibilityLabel(n > 0 ? "Menu, \(n) new" : "Menu")
            .accessibilityIdentifier("drawer-button")
        }
    }
}

/// ☰ top left only at the root of a stack: a screen pushed on a place (Home → Messages,
/// Mentions, Members, Archived) shows only ‹, never both (Xavier, 2026-11-22).
struct DrawerItem: ViewModifier {
    @Environment(\.isPresented) private var pushed
    func body(content: Content) -> some View {
        content.toolbar { if !pushed { ToolbarItem(placement: .topBarLeading) { DrawerButton() } } }
    }
}

extension View {
    func drawerItem() -> some View { modifier(DrawerItem()) }
}

/// The phone's drawer: under the page, which slides right (250 ms) to show it; follows a finger
/// from the left edge (at the root of the stack) and back; a tap on the page's visible strip,
/// or a drag to the left, closes it (web Phone.tsx / drawer.ts).
struct DrawerContainer<Drawer: View, Main: View>: View {
    @Binding var open: Bool
    var edgeSwipe: Bool
    @ViewBuilder var drawer: () -> Drawer
    @ViewBuilder var main: () -> Main
    @State private var drag: CGFloat = 0
    @State private var dragging = false
    /// The menu is still under the page sliding back over it.
    @State private var lingers = false
    /// False again by itself when an edge or shade drag ends or is CANCELLED (no `onEnded` then:
    /// `dragging` stayed true and the page under it took no touch at all).
    @GestureState private var fingerDown = false

    var body: some View {
        page
        .onChange(of: open || dragging) { _, on in
            if on { lingers = true; return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { if !open, !dragging { lingers = false } }
        }
        .onChange(of: fingerDown) { _, on in
            guard !on else { return }
            // after `onEnded`, when there is one; a cancelled drag: back to where the drawer was
            DispatchQueue.main.async { if !fingerDown, dragging { finish(open) } }
        }
    }

    private var page: some View {
        GeometryReader { geo in
            let width = min(geo.size.width * 0.86, 360)
            let x = max(0, min(width, (open ? width : 0) + drag))
            let p = x / width
            ZStack(alignment: .leading) {
                // built only while it shows (2026-12-23: closed, it was worked out again with every
                // message); it stays until the page has slid back over it
                if open || dragging || drag != 0 || lingers {
                    drawer()
                        .frame(width: width)
                        .offset(x: (p - 1) * width * 0.25)
                        .allowsHitTesting(open)
                        .accessibilityHidden(!open)
                        .transition(.identity)
                }
                main()
                    .frame(width: geo.size.width)
                    .allowsHitTesting(!open && !dragging)
                    .accessibilityHidden(open)
                    .overlay {
                        // always in the tree: a shade put in mid-animation appears at the page's
                        // final place (a grey strip) instead of riding with it
                        Color.black.opacity(0.28 * p)
                            .ignoresSafeArea()
                            .contentShape(Rectangle())
                            .onTapGesture { setOpen(false) }
                            .gesture(closeDrag(width))
                            .allowsHitTesting(p > 0)
                            .accessibilityHidden(p == 0)
                            .accessibilityAddTraits(.isButton)
                            .accessibilityLabel("Close the channels")
                    }
                    .shadow(color: .black.opacity(0.18 * p), radius: 16)
                    .offset(x: x)
                if !open && edgeSwipe {
                    // a thin strip on the left edge, clear of the top bar (☰) and the composer (＋)
                    Color.clear
                        .frame(width: 14)
                        .frame(maxHeight: .infinity)
                        .contentShape(Rectangle())
                        .gesture(openDrag(width))
                        .padding(.top, 110)
                        .padding(.bottom, 130)
                        .accessibilityHidden(true)
                }
            }
        }
    }

    private func openDrag(_ width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 8, coordinateSpace: .global)
            .updating($fingerDown) { _, on, _ in on = true }
            .onChanged { v in
                guard v.translation.width > 0 else { return }
                if !dragging { dragging = true; hideKeyboard() }
                drag = v.translation.width
            }
            .onEnded { v in
                let go = v.translation.width > width / 3 || v.predictedEndTranslation.width > width / 2
                finish(go)
            }
    }

    private func closeDrag(_ width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 8, coordinateSpace: .global)
            .updating($fingerDown) { _, on, _ in on = true }
            .onChanged { v in
                dragging = true
                drag = min(0, v.translation.width)
            }
            .onEnded { v in
                let close = v.translation.width < -width / 3 || v.predictedEndTranslation.width < -width / 2
                finish(!close)
            }
    }

    private func finish(_ isOpen: Bool) {
        withAnimation(.snappy(duration: isOpen ? 0.25 : 0.2)) {
            open = isOpen
            drag = 0
        }
        dragging = false
    }

    private func setOpen(_ v: Bool) { finish(v) }
}

/// The channel list: the drawer on iPhone, the sidebar on iPad.
struct ChannelDrawer: View {
    @EnvironmentObject var model: AppModel
    let current: SidebarItem?
    let inDrawer: Bool
    var onHome = false
    let select: (SidebarItem) -> Void
    var today: () -> Void = {}
    let newChannel: () -> Void
    var newChannelIn: (String) -> Void = { _ in }
    let account: () -> Void
    var openMe: () -> Void = {}
    var apply: () -> Void = {}
    let open: (SearchTarget) -> Void
    var go: (AppTab) -> Void = { _ in }
    var push: (PlaceRoute) -> Void = { _ in }
    var newGroup: () -> Void = {}
    @FocusState private var searching: Bool
    @State private var settings = false

    var body: some View {
        if inDrawer { TownDrawer(current: current, onHome: onHome, select: select, today: today, newChannel: newChannelIn, account: account, me: openMe, apply: apply, open: open, go: go, push: push, newGroup: newGroup) } else { sidebar }
    }

    /// iPad's sidebar: the list as it was before the bottom bar (Members, events, mentions,
    /// messages, the channels).
    @ViewBuilder private var sidebar: some View {
        let _ = model.version
        let d = model.derive
        let s = d.channelSections()
        let next = d.eventsIn(.upcoming, now: .now, channel: nil).first
        let nextLine: String = next.map { d.lineDay($0.start, now: .now) + " · " + $0.title } ?? "Upcoming, yours, the ones you host"
        let dmLine: String = "And e-mail" + (model.myAddress.map { " · " + $0 } ?? "")
        VStack(spacing: 0) {
            header
            if let cover = model.config.branding?.cover, !cover.isEmpty, let u = URL(string: cover) {
                CachedImage(url: u) { $0.resizable().scaledToFill() } placeholder: { Color.secondary.opacity(0.1) }
                    .frame(height: 96).frame(maxWidth: .infinity).clipped()
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .padding(.horizontal, 16).padding(.bottom, 8)
                    .accessibilityHidden(true)
            }
            searchField
            List {
                if !model.drawerQuery.isEmpty {
                    SearchResults(query: model.drawerQuery, open: open)
                } else {
                    if model.access == .denied {
                        Section {
                            Label("You’re logged in, but not a member of \(model.config.name) yet.", systemImage: "lock")
                                .font(.callout)
                            Button("Apply to join") { model.showAlmostIn = true }
                        }
                    }
                    Section {
                        if !d.amGuest {
                            // Members first; what waits for me sits at the top of it (web 98c33fc)
                            let n = model.requestCount
                            DrawerRow(icon: "person.3", title: "Members",
                                      detail: n > 0 ? "\(n) \(n == 1 ? "request" : "requests") waiting for you" : "Everyone in \(model.config.name)",
                                      badge: n, on: current == .members || current == .requests) { select(.members) }
                        }
                        DrawerRow(icon: "calendar", title: "Upcoming events",
                                  detail: nextLine,
                                  on: current == .events) { select(.events) }
                        DrawerRow(icon: "at", title: "@Mentions", detail: "Where people named you, in every channel",
                                  badge: model.newMentions, on: current == .mentions) { select(.mentions) }
                        DrawerRow(icon: "envelope", title: "Direct messages",
                                  detail: dmLine,
                                  badge: model.unreadDMs, on: current == .messages) { select(.messages) }
                    }
                    if !s.pub.isEmpty {
                        Section {
                            ForEach(s.pub) { g in tree(g, nested: s.nested) }
                        } header: { sectionTitle("Public channels", s.pub.count) }
                    }
                    if !s.members.isEmpty || !s.orphans.isEmpty {
                        Section {
                            ForEach(s.members) { g in tree(g, nested: s.nested) }
                            ForEach(s.orphans) { g in row(g, depth: 0) }
                        } header: { sectionTitle("Members only", s.members.count + s.orphans.count) }
                    }
                    let mine = d.yourEvents(now: .now)
                    if !mine.isEmpty {
                        Section {
                            ForEach(mine) { e in
                                Button { select(.channel(e.groupId)) } label: {
                                    HStack(spacing: 12) {
                                        DateChip(at: e.start).scaleEffect(0.75).frame(width: 34, height: 34)
                                        VStack(alignment: .leading, spacing: 1) {
                                            Text(e.title).font(.body.weight(.medium)).lineLimit(1)
                                            Text(model.derive.stateLabel(e) ?? d.lineDay(e.start, now: .now)).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                                        }
                                    }
                                }
                                .buttonStyle(.plain)
                                .listRowBackground(current == .channel(e.groupId) ? Color.primary.opacity(0.08) : Color.clear)
                            }
                        } header: { sectionTitle("Your events", mine.count) }
                    }
                    Section {
                        Button(action: newChannel) { Label("Create a channel", systemImage: "plus") }
                            .listRowBackground(Color.clear)
                    }
                    // the very last row, only while something is archived: it opens a screen
                    let archived = d.myArchived()
                    if !archived.isEmpty {
                        Section {
                            DrawerRow(icon: "archivebox", title: "Archived",
                                      detail: archived.count == 1 ? "1 channel or group, read only" : "\(archived.count) channels and groups, read only",
                                      on: current == .archived) { select(.archived) }
                                .accessibilityIdentifier("drawer-archived")
                        }
                    }
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .scrollDismissesKeyboard(.immediately)
            .refreshable { await model.refresh(); await model.loadRequests(force: true) }
            .task { await model.loadRequests() }
            Divider()
            me
        }
        .background(Color(uiColor: inDrawer ? .secondarySystemBackground : .systemBackground).ignoresSafeArea())
        .sheet(isPresented: $settings) { BelfrySettings() }
        .onChange(of: model.launchSettings) { _, on in if on { model.launchSettings = false; settings = true } }
        .toolbar(.hidden, for: .navigationBar)
    }

    private var header: some View {
        let brand = model.config.branding
        return HStack(spacing: 10) {
            if let logo = brand?.logo, !logo.isEmpty, let url = URL(string: logo) {
                CachedImage(url: url) { $0.resizable().scaledToFill() } placeholder: { Color.secondary.opacity(0.15) }
                    .frame(width: 32, height: 32).clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .accessibilityHidden(true)
            }
            if model.derive.isCommunityAdmin {
                // the belfry's admins: its name opens the settings, as in Discord
                Button { hideKeyboard(); select(.settings) } label: {
                    HStack(spacing: 4) {
                        Text(model.config.name).font(.title2.bold()).lineLimit(1).minimumScaleFactor(0.7)
                        Image(systemName: "chevron.down").font(.footnote.weight(.bold)).foregroundStyle(.secondary)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(model.config.name) settings")
            } else {
                Text(model.config.name).font(.title2.bold()).lineLimit(1).minimumScaleFactor(0.7)
                    .accessibilityAddTraits(.isHeader)
            }
            Spacer(minLength: 8)
            Button(action: newChannel) {
                Image(systemName: "plus").font(.body.weight(.semibold)).frame(width: 24, height: 24)
            }
            .glassButton()
            .accessibilityLabel("New channel")
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 6)
    }

    private var searchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Search all channels", text: $model.drawerQuery).font(.body).focused($searching)
                .submitLabel(.search)
            if !model.drawerQuery.isEmpty {
                Button { model.drawerQuery = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                    .buttonStyle(.plain).accessibilityLabel("Clear the search")
            }
        }
        .padding(.horizontal, 10).frame(height: 38)
        .background(Color(uiColor: .tertiarySystemFill), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .padding(.horizontal, 16).padding(.bottom, 8)
    }

    private var me: some View {
        Button(action: account) {
            HStack(spacing: 10) {
                Avatar(pubkey: model.me, size: 36)
                VStack(alignment: .leading, spacing: 1) {
                    Text(model.realName(model.me).isEmpty ? "You" : model.realName(model.me)).font(.body.weight(.semibold)).lineLimit(1)
                    Text(model.myAddress ?? model.config.primaryDomain).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 4)
                ConnectionDot()
                Image(systemName: "gearshape").foregroundStyle(.secondary)
            }
            .padding(.horizontal, 16).padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Me: your profile and settings")
    }

    private func sectionTitle(_ t: String, _ n: Int) -> some View {
        HStack { Text(t); Spacer(); Text("\(n)").monospacedDigit() }
            .font(.footnote.weight(.semibold)).foregroundStyle(.secondary).textCase(nil)
    }

    private func tree(_ g: BelfryCore.Group, nested: [String: [BelfryCore.Group]], depth: Int = 0) -> AnyView {
        AnyView(SwiftUI.Group {
            row(g, depth: depth)
            if depth < 4 {
                ForEach(nested[g.id] ?? []) { c in tree(c, nested: nested, depth: depth + 1) }
            }
        })
    }

    private func row(_ g: BelfryCore.Group, depth: Int) -> some View {
        Button { select(.channel(g.id)) } label: { ChannelRow(group: g, isPublic: model.derive.isPublic(g)) }
            .buttonStyle(.plain)
            .padding(.leading, CGFloat(depth) * 18)
            .listRowBackground(current == .channel(g.id) ? Color.primary.opacity(0.08) : Color.clear)
    }
}

/// A row at the top of the drawer: icon, title, a line, a count.
struct DrawerRow: View {
    let icon: String
    let title: String
    let detail: String
    var badge = 0
    let on: Bool
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: icon).font(.body.weight(.medium)).frame(width: 32, height: 32)
                    .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(.body.weight(.medium)).lineLimit(1)
                    Text(detail).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 4)
                if badge > 0 { CountBadge(n: badge) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .listRowBackground(on ? Color.primary.opacity(0.08) : Color.clear)
    }
}

/// Green when the relays answer, grey offline, a spinner while connecting; nothing in demo mode.
struct ConnectionDot: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        let _ = model.version
        if model.isDemo {
            Text("Demo").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                .padding(.horizontal, 6).padding(.vertical, 2).background(Color.secondary.opacity(0.12), in: Capsule())
        } else if !model.online {
            Image(systemName: "wifi.slash").foregroundStyle(.secondary).accessibilityLabel("Offline: messages wait on this phone")
        } else if model.engine?.relaysUp != true {
            ProgressView().controlSize(.mini).accessibilityLabel("Connecting")
        }
    }
}

struct ChannelRow: View {
    @EnvironmentObject var model: AppModel
    let group: Channel
    var isPublic = false

    var unreadN: Int { model.unread(group.id) }

    var body: some View {
        let last = model.derive.messages(group.id).last
        HStack(spacing: 12) {
            SwiftUI.Group {
                if isPublic && group.type == .channel {
                    Image(systemName: "globe").font(.body.weight(.medium)).accessibilityLabel("Public")
                } else if group.type == .channel {
                    Image(systemName: "number").font(.body.weight(.medium))
                } else {
                    ChannelGlyph(group: group, size: 22)
                }
            }
            .frame(width: 32, height: 32)
            .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                GroupTitle(group: group, id: group.id).font(.body.weight(unreadN > 0 ? .bold : .medium)).lineLimit(1)
                if let last {
                    Text("\(model.name(last.ev.pubkey)): \(preview(last.text))")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 4)
            if unreadN > 0 {
                Text(unreadN > 99 ? "99+" : "\(unreadN)").font(.caption.weight(.semibold)).monospacedDigit().foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(unreadN > 0 ? "\(group.named ? group.name : "Unnamed") channel, \(unreadN) unread" : "\(group.named ? group.name : "Unnamed") channel")
    }

    func preview(_ t: String) -> String {
        return model.derive.plainLine(Markdown.beforeFold(t))
    }
}

struct SearchResults: View {
    @EnvironmentObject var model: AppModel
    let query: String
    let open: (SearchTarget) -> Void

    var body: some View {
        let words = fold(query).split(separator: " ").map(String.init)
        let hits = results(words)
        Section(hits.isEmpty ? "Nothing found" : "\(hits.count == 200 ? "200+" : String(hits.count)) \(hits.count == 1 ? "result" : "results")") {
            ForEach(hits) { hit in
                let gid = hit.channel, m = hit.message
                Button { open(SearchTarget(channel: gid, message: m.id)) } label: {
                    HStack(alignment: .top, spacing: 10) {
                        Avatar(pubkey: m.ev.pubkey, size: 32)
                        VStack(alignment: .leading, spacing: 2) {
                            HStack {
                                Text(model.name(m.ev.pubkey)).font(.subheadline.bold())
                                Text(model.group(gid).map { $0.named ? $0.icon + $0.name : model.derive.label(gid) } ?? model.derive.label(gid)).font(.caption).foregroundStyle(.secondary)
                            }
                            Text(model.derive.plainLine(m.text)).font(.subheadline).lineLimit(3).foregroundStyle(.primary)
                        }
                    }
                }
            }
        }
    }

    struct Hit: Identifiable { let channel: String; let message: Message; var id: String { message.id } }

    func results(_ words: [String]) -> [Hit] {
        guard !words.isEmpty else { return [] }
        return model.derive.search(query).map { Hit(channel: $0.groupId, message: $0.m) }
    }
}

struct NewChannelSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var about = ""
    @FocusState private var field: Field?
    private enum Field { case name, about }
    /// The category it goes into (a category's ＋; by a belfry admin the order event follows).
    var category: String? = nil
    let created: (String) -> Void

    var body: some View {
        NavigationStack {
            Form {
                TextField("Name", text: $name).font(.body)
                    .focused($field, equals: .name)
                    .submitLabel(.next)
                    .onSubmit { field = .about }
                TextField("What is it about?", text: $about, axis: .vertical).lineLimit(2...5).font(.body)
                    .focused($field, equals: .about)
                if let category, let c = model.derive.channelCategories().first(where: { $0.id == category }) {
                    Section { Label(c.name, systemImage: "folder") } header: { Text("Category") }
                }
            }
            .onAppear { focusSoon(model) { field = .name } }
            .navigationTitle("New channel")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    BusyButton("Create") {
                        let id = model.createChannel(name: name.trimmingCharacters(in: .whitespaces), about: about.trimmingCharacters(in: .whitespaces), category: category)
                        dismiss()
                        created(id)
                    }.disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
        // full height: at half height, over the open drawer and with the keyboard up, the drawer
        // showed through above it (Xavier, 2026-11-20)
        .presentationDetents([.large])
        .solidSheet()
    }
}

/// What a launch screen does once per run of the app.
@MainActor enum LaunchOnce {
    static var webPage = false
}
