import BelfryCore
import SwiftUI

// iPhone, Navigation v2 (canvas nav2/channel, approved 2026-11-22; Xavier: "keep the bottom
// buttons but remove the + from there as it is redundant, replace it with Messages"): a bottom
// bar Today · Calendar · Messages · Groups · Town (Xavier, 29 Dec: "Messages then groups at the bottom."). Messages and Groups carry
// red counts; Town has none. Creating is the ＋ by the message box (and the ＋ of GROUPS and
// CHANNELS in the menu). The bar is the system's `TabView` (Xavier, 2026-12-23: "use as much as
// possible the native components"; before, a row of our own buttons on glass, which could not have
// the system's moving selection). Each place has its own navigation stack and stays as it was left;
// a pushed chat, event or profile covers the bar (`coversTabBar`), the keyboard does by itself.
// Guests: Today · Calendar · Town. iPad keeps the split view.

enum AppTab: String, CaseIterable, Hashable {
    // "home" stays the stored name of Today (belfry-last-tab)
    case home, calendar, messages, groups, town

    /// The stored tab (belfry-last-tab); Contacts open from Messages now.
    init?(stored: String) {
        if stored == "contacts" { self = .messages } else { self.init(rawValue: stored) }
    }

    var title: String {
        switch self {
        case .home: return "Today"
        case .calendar: return "Calendar"
        case .messages: return "Messages"
        case .town: return "Town"
        case .groups: return "Groups"
        }
    }

    var icon: String {
        switch self {
        case .home: return "house"
        case .calendar: return "calendar"
        case .messages: return "bubble.left"
        case .town: return "building.columns"
        case .groups: return "hexagon"
        }
    }
}

extension AppModel {
    /// A tap on the bar. Town always opens the belfry's main channel, never the last open one; a
    /// second tap there goes to the newest message. A second tap on another place: its root.
    func tabTapped(_ t: AppTab) {
        if t == .town, !(derive.amGuest || guestReading) {
            townTapOnTown = tab == .town
            if tab != .town { tab = .town }
            townTapped += 1
        } else if tab == t { tabReselected += 1 } else { tab = t }
    }

    /// The bar's counts: conversations with new messages, my groups with news, invitations not
    /// seen on Calendar (board events/cohost-cal-many).
    /// Town and Calendar have a dot (the system's badge without a number), the others a number.
    func tabBadge(_ t: AppTab) -> Text? {
        let n = tabCount(t)
        guard n > 0 else { return nil }
        if t == .town || t == .calendar { return Text(verbatim: " ") }
        return Text(verbatim: n > 99 ? "99+" : "\(n)")
    }

    func tabCount(_ t: AppTab) -> Int {
        switch t {
        case .home: return derive.amGuest || guestReading ? 0 : todayCount
        // the sum of all communities, also while one is picked (UI-117)
        case .messages: return unreadDMs + others.reduce(0) { $0 + ($1.kept?.rows(.message).reduce(0) { $0 + ($1.new ?? 0) } ?? 0) }
        case .groups: return groupsUnread + others.reduce(0) { $0 + ($1.kept?.rows(.group).filter { ($0.new ?? 0) > 0 }.count ?? 0) }
        case .town: return channelsUnread
        case .calendar: return derive.amGuest || guestReading ? 0 : newInvitedCount
        default: return 0
        }
    }
}

extension View {
    /// A place of the system's own tab bar (iOS 26: the glass, and the lens that follows the
    /// finger, are the system's).
    @MainActor func place(_ t: AppTab, _ model: AppModel) -> some View {
        tabItem { Label(t.title, systemImage: t.icon) }
            .badge(model.tabBadge(t))
            .tag(t)
    }
    /// A pushed screen covers the bar (chats have their composer there).
    func coversTabBar() -> some View { toolbar(.hidden, for: .tabBar) }
}

/// The belfry's logo from its branding, else the Arms.
struct BelfryLogo: View {
    @EnvironmentObject var model: AppModel
    var size: CGFloat = 24
    var body: some View {
        if let logo = model.config.branding?.logo, !logo.isEmpty, let url = URL(string: logo), logo.hasPrefix("https://") {
            CachedImage(url: url) { $0.resizable().scaledToFit() } placeholder: { BelfryMark() }
                .frame(width: size, height: size)
                .accessibilityHidden(true)
        } else {
            BelfryMark().frame(width: size, height: size).accessibilityHidden(true)
        }
    }
}

/// The one bar of the five places (web multi, UI-132): the place's name at the left, under it the
/// community with ⌄ (another one, another account), your picture at the right; at most one button
/// between. The same words at the same spot whichever place, or chip of Town, is open.
struct PlaceBar<E: View>: ViewModifier {
    @Environment(\.horizontalSizeClass) private var width
    @Environment(\.isPresented) private var pushed
    let title: String
    let id: String
    let hasExtra: Bool
    let extra: () -> E
    func body(content: Content) -> some View {
        let root = width != .regular && !pushed
        content
            .background { if root { BarRoom() } }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if root { ToolbarItem(placement: .principal) { PlaceHeader(title: title, id: id, buttons: hasExtra ? 2 : 1) } }
                if hasExtra { ToolbarItem(placement: .topBarTrailing) { extra() } }
                if root { ToolbarItem(placement: .topBarTrailing) { AccountButton() } }
                // iPad: the channel list
                if !root, !pushed { ToolbarItem(placement: .topBarLeading) { AllChannelsButton() } }
            }
    }
}

/// Room between the phone's clock and a place's title (Xavier, 2027-01-01): the whole stack's bar stands
/// a little lower, a pushed screen's too, so nothing jumps while one is pushed.
private struct BarRoom: UIViewControllerRepresentable {
    static let room: CGFloat = 10
    func makeUIViewController(context: Context) -> Probe { Probe() }
    func updateUIViewController(_ v: Probe, context: Context) {}
    final class Probe: UIViewController {
        override func viewDidLoad() { super.viewDidLoad(); view.isUserInteractionEnabled = false; view.backgroundColor = .clear }
        override func didMove(toParent parent: UIViewController?) { super.didMove(toParent: parent); lower() }
        override func viewWillAppear(_ animated: Bool) { super.viewWillAppear(animated); lower() }
        private func lower() {
            if let n = navigationController, n.additionalSafeAreaInsets.top != BarRoom.room { n.additionalSafeAreaInsets.top = BarRoom.room }
        }
    }
}

extension View {
    func placeBar(_ title: String, id: String) -> some View {
        modifier(PlaceBar(title: title, id: id, hasExtra: false) { EmptyView() })
    }
    func placeBar<E: View>(_ title: String, id: String, @ViewBuilder extra: @escaping () -> E) -> some View {
        modifier(PlaceBar(title: title, id: id, hasExtra: true, extra: extra))
    }
    /// The chips under a place's bar: they stay while the list moves.
    func chipsBar<V: View>(@ViewBuilder _ chips: @escaping () -> V) -> some View {
        topBar { chips().padding(.vertical, 6).frame(maxWidth: .infinity, alignment: .leading).background(.bar) }
    }
    /// The line under a row starts where its words do (LEADING points in), not under the picture.
    func rowLine(_ leading: CGFloat) -> some View { alignmentGuide(.listRowSeparatorLeading) { _ in leading } }
    /// A row that opens VALUE without the ›: conversations, groups and events, as in the system's lists.
    func opens<V: Hashable>(_ value: V) -> some View {
        ZStack(alignment: .leading) {
            NavigationLink(value: value) { EmptyView() }.opacity(0).accessibilityHidden(true)
            self.accessibilityElement(children: .combine).accessibilityAddTraits(.isButton)
        }
    }
}

/// A group (or proposal) route's chat, pushed over a place (Home, Groups, Calendar): the chat,
/// or "deleted"; a group I'm not in shows its page (Join / Apply).
struct ChatRoute: Hashable { let id: String; var focus: String? = nil }

/// The routes every place's stack knows.
struct PlaceDestinations: ViewModifier {
    @EnvironmentObject var model: AppModel
    func body(content: Content) -> some View {
        content
            .navigationDestination(for: ProfileKey.self) { k in ProfileView(pubkey: k.pubkey, pushed: true, group: k.group).coversTabBar() }
            .navigationDestination(for: EventRoute.self) { r in EventScreen(key: r.key, ticket: r.ticket, focus: r.focus).coversTabBar() }
            .navigationDestination(for: GroupRoute.self) { r in GroupPage(id: r.id).coversTabBar() }
            .navigationDestination(for: ChannelRoute.self) { r in ChannelScreen(id: r.id, pushed: true).coversTabBar() }
            .navigationDestination(for: ChatRoute.self) { r in ChannelScreen(id: r.id, focus: r.focus, pushed: true).coversTabBar() }
            .navigationDestination(for: PlaceRoute.self) { r in r.view.coversTabBar() }
            .navigationDestination(for: MailShotRoute.self) { r in r.view.coversTabBar() }
            .navigationDestination(for: BackdropShotRoute.self) { r in r.view.coversTabBar() }
            .navigationDestination(for: ConvRoute.self) { r in
                // Message requests ride on the conversations' route (pushed like one, from Messages)
                SwiftUI.Group {
                    if r.conv == OutsideRequestsScreen.route { OutsideRequestsScreen() } else { ConversationView(conv: r.conv) }
                }
                .coversTabBar()
            }
            // a private to-do's link leads here too (RefBox): its own screen, not a channel's
            .navigationDestination(for: TodoKey.self) { k in AnyTodoScreen(key: k).coversTabBar() }
            .navigationDestination(for: ApplicationRoute.self) { r in ApplicationScreen(thread: r.thread).coversTabBar() }
            .navigationDestination(for: GroupPick.self) { p in NewGroupPickScreen(group: p.id).coversTabBar() }
            .navigationDestination(for: CodesRoute.self) { r in CodesRouteView(route: r).coversTabBar() }
    }
}

/// Screens a place pushes by name (the Home tiles, the drawer's town rows, the person row).
enum PlaceRoute: Hashable {
    case messages, mentions, todos, openTodos, members, charter, me, settings, archived, events, channels, accounts, about, almostIn, devices, allChannels, search, requests, groups, linked, addChannel, newGroup, mailClient

    @MainActor @ViewBuilder var view: some View {
        switch self {
        case .messages: MessagesView()
        case .devices: DevicesView()
        case .mailClient: MailClientScreen()
        // screenshots: "iPad is linked" (the demo has no address of its own to link)
        case .linked:
            if let a = MemberAddress.parse("sam@demo.belfry.sh") { LinkDeviceScreen(address: a, linked: "iPad") }
        case .mentions: MentionsView()
        case .todos: MyTodosView()
        case .openTodos: MyTodosView(half: .open)
        case .members: MembersDirectory()
        case .charter: CharterView()
        case .me: AccountSheet(pushed: true)
        case .accounts: AccountsSheet(pushed: true, openMe: {})
        case .about: AboutScreen(close: {})
        case .almostIn: AlmostInScreen()
        case .settings: BelfrySettings(screen: true)
        case .allChannels: AllChannelsScreen()
        case .search: SearchScreen()
        case .requests: PendingRequestsScreen()
        case .groups: GroupsView()
        case .archived: ArchivedScreen()
        case .events: EventsScreen()
        case .channels: ChannelsSettings()
        case .addChannel: AddChannelScreen()
        case .newGroup: NewGroupScreen()
        }
    }
}

extension View {
    func placeDestinations() -> some View { modifier(PlaceDestinations()) }
}
