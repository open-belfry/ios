import BelfryCore
import SwiftUI

// The panes version (Xavier, 2026-12-24): the app in the web's five places (Today · Calendar ·
// Contacts · Messages · Town). There is no ☰ any more. What it held is on the places themselves:
// All channels (from Town: every channel, the Charter, Archived, ＋), All mentions on Today, your
// face there (accounts, belfries, Me with the belfry's settings), Contacts in the bar.

/// Every channel of the town, pushed from Town (web `[all-channels]`): search on top, the Town
/// square, Contacts and the Charter, then the categories with their channels and a ＋, Archived.
/// A row opens right of this list.
struct AllChannelsScreen: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.openChannel) private var openChannel
    @State private var query = ""
    /// The category a new channel goes into.
    @State private var adding: ChannelCategory?

    var body: some View {
        let _ = model.version
        let guest = model.derive.amGuest || model.guestReading
        let q = query.trimmingCharacters(in: .whitespaces)
        List {
            ListSearchField(text: $query, prompt: "Search channels and messages", id: "channels-search")
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())
            if !q.isEmpty { found(q, guest: guest) } else if guest { guestList } else { memberList }
        }
        .listStyle(.insetGrouped)
        // (right on the list, before any sheet: a sheet opened from inside takes the pull to refresh along)
        .refreshable { await model.refresh() }
        .scrollDismissesKeyboard(.immediately)
        .navigationTitle("All channels")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !guest {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { hideKeyboard(); model.pushRoute = .addChannel } label: { Image(systemName: "plus") }
                        .accessibilityLabel("Add a channel")
                        .accessibilityIdentifier("channels-add")
                }
            }
        }
        .sheet(item: $adding) { c in NewChannelSheet(category: c.id) { id in openChannel(id, nil) } }
    }

    @ViewBuilder private var memberList: some View {
        let d = model.derive
        let known = Dictionary(d.townChannels().filter { !d.isArchived($0.id) }.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        Section {
            if let g = known[generalId] { row(g) }
            if d.charterGroup != nil || d.isCommunityAdmin {
                NavigationLink(value: PlaceRoute.charter) { place("doc.text", "Charter", count: d.charterToAgree().count) }
                    .accessibilityIdentifier("channels-charter")
            }
        } header: { Text("The town") }
        ForEach(d.channelCategories()) { c in
            let list = c.channels.compactMap { known[$0] }
            if !list.isEmpty || d.isCommunityAdmin {
                Section {
                    ForEach(list) { row($0) }
                } header: {
                    HStack {
                        Text(c.name)
                        Spacer()
                        Button { hideKeyboard(); adding = c } label: { Image(systemName: "plus") }
                            .accessibilityLabel("New channel in \(c.name)")
                            .accessibilityIdentifier("channels-new-" + c.id)
                    }
                }
            }
        }
        if !d.myArchived().isEmpty {
            Section {
                NavigationLink(value: PlaceRoute.archived) { place("archivebox", "Archived", count: 0) }
                    .accessibilityIdentifier("channels-archived")
            }
        }
    }

    @ViewBuilder private var guestList: some View {
        if !model.charterRules.isEmpty {
            Section { NavigationLink(value: PlaceRoute.charter) { place("doc.text", "Charter", count: 0) }.accessibilityIdentifier("channels-charter") }
        }
        if !model.guestChannels.isEmpty { Section("You were invited to") { ForEach(model.guestChannels) { row($0) } } }
        if !model.openToEveryone.isEmpty { Section("Open to everyone") { ForEach(model.openToEveryone) { row($0) } } }
    }

    @ViewBuilder private func found(_ q: String, guest: Bool) -> some View {
        let d = model.derive
        let all = guest ? model.guestChannels + model.openToEveryone : d.townChannels().filter { !d.isArchived($0.id) }
        let hits = all.filter { title($0).localizedCaseInsensitiveContains(q) || $0.about.localizedCaseInsensitiveContains(q) }
            .sorted { title($0).localizedCaseInsensitiveCompare(title($1)) == .orderedAscending }
        if !hits.isEmpty { Section(hits.count == 1 ? "1 channel" : "\(hits.count) channels") { ForEach(hits) { row($0) } } }
        // what was said, in every channel and group
        SearchResults(query: q) { t in hideKeyboard(); openChannel(t.channel, t.message) }
    }

    private func title(_ g: Channel) -> String { g.named ? g.name : BelfryCore.Group.kindTitle(g.id) }

    private func place(_ icon: String, _ title: String, count: Int) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon).foregroundStyle(.secondary).frame(width: 24)
            Text(title)
            Spacer(minLength: 4)
            if count > 0 { CountBadge(n: count) }
        }
    }

    private func row(_ g: Channel) -> some View {
        let n = model.unread(g.id)
        return NavigationLink(value: ChatRoute(id: g.id)) {
            HStack(spacing: 12) {
                Image(systemName: "number").foregroundStyle(.secondary).frame(width: 24)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        GroupTitle(group: g, id: g.id).font(.body.weight(n > 0 ? .semibold : .regular)).lineLimit(1)
                        if model.derive.isPublic(g) {
                            Image(systemName: "globe").font(.caption).foregroundStyle(.secondary).accessibilityLabel("public")
                        }
                    }
                    if !g.about.isEmpty { Text(model.derive.plainLine(g.about)).font(.footnote).foregroundStyle(.secondary).lineLimit(1) }
                }
                Spacer(minLength: 4)
                if n > 0 { CountBadge(n: n) }
            }
        }
        .accessibilityIdentifier("channels-row-" + g.id)
    }
}

/// Search in every channel, a screen of its own.
struct SearchScreen: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.openChannel) private var openChannel
    @State private var query = ""

    var body: some View {
        List {
            ListSearchField(text: $query, prompt: "Search all channels", id: "search-field", focusOnOpen: model.launch.screen != "search")
                .listRowSeparator(.hidden)
            if query.trimmingCharacters(in: .whitespaces).isEmpty {
                ContentUnavailableView("Search", systemImage: "magnifyingglass", description: Text("Words from any message in your channels and groups."))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            } else {
                SearchResults(query: query) { t in hideKeyboard(); openChannel(t.channel, t.message) }
            }
        }
        .listStyle(.plain)
        .scrollDismissesKeyboard(.immediately)
        .navigationTitle("Search")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { if model.launch.screen == "search" { query = "ladder" } }
    }
}

/// Today's top right: your face opens your profile; its gear, the settings of your account, your
/// other accounts and belfries (UI-112). A red ! while something of yours was refused (UI-114).
struct AccountButton: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        let refused = model.somethingRefused
        // reading without an account: there is no profile to open
        Button { hideKeyboard(); if model.guestReading || model.me.isEmpty { model.pushRoute = .accounts } else { model.openProfile = model.me } } label: {
            Avatar(pubkey: model.me, size: 30)
                .overlay(alignment: .topTrailing) { if refused { RefusedMark().font(.system(size: 15)).offset(x: 4, y: -4) } }
        }
            .accessibilityLabel(refused ? "Your profile. Something was not sent." : "Your profile")
            .accessibilityIdentifier("today-account")
    }
}
