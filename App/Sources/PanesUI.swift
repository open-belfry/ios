import BelfryCore
import SwiftUI

// The panes version (Xavier, 2026-12-24): the app in the web's five places (Today · Calendar ·
// Messages · Town · Contacts). There is no ☰ any more. What it held is on the places themselves:
// All channels (from Town: every channel, Mentions, the Charter, Archived, ＋), your face on
// Today (accounts, belfries, Me, the belfry's settings), Contacts in the bar.

/// Every channel of the town, pushed from Town's top left: search on top, my channels first
/// (pinned, then recent), then the others by name. A row opens the channel right of this list.
struct AllChannelsScreen: View {
    @EnvironmentObject var model: AppModel
    @State private var query = ""

    var body: some View {
        let _ = model.version
        let d = model.derive
        let guest = d.amGuest || model.guestReading
        let m = model.menu
        let all = guest ? model.guestChannels + model.openToEveryone : d.townChannels().filter { !d.isArchived($0.id) }
        let known = Dictionary(all.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let mineIds = guest ? model.guestChannels.map(\.id) : m.pinned + m.recent
        let mine = mineIds.compactMap { known[$0] }
        let inMine = Set(mine.map(\.id))
        let others = all.filter { !inMine.contains($0.id) }.sorted { title($0).localizedCaseInsensitiveCompare(title($1)) == .orderedAscending }
        let q = query.trimmingCharacters(in: .whitespaces)
        List {
            ListSearchField(text: $query, prompt: "Search channels", id: "channels-search")
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())
            if q.isEmpty {
                Section {
                    if !guest {
                        NavigationLink(value: PlaceRoute.mentions) { place("at", "Mentions", count: model.newMentions) }
                            .accessibilityIdentifier("channels-mentions")
                    }
                    if guest ? !model.charterRules.isEmpty : (d.charterGroup != nil || d.isCommunityAdmin) {
                        NavigationLink(value: PlaceRoute.charter) { place("doc.text", "Charter", count: guest ? 0 : d.charterToAgree().count) }
                            .accessibilityIdentifier("channels-charter")
                    }
                }
                if !mine.isEmpty { Section(guest ? "You were invited to" : "Your channels") { ForEach(mine) { row($0) } } }
                if !others.isEmpty { Section(guest ? "Open to everyone" : mine.isEmpty ? "Channels" : "More channels") { ForEach(others) { row($0) } } }
                if !guest, !d.myArchived().isEmpty {
                    Section {
                        NavigationLink(value: PlaceRoute.archived) { place("archivebox", "Archived", count: 0) }
                            .accessibilityIdentifier("channels-archived")
                    }
                }
            } else {
                let hits = (mine + others).filter { title($0).localizedCaseInsensitiveContains(q) || $0.about.localizedCaseInsensitiveContains(q) }
                if hits.isEmpty { ContentUnavailableView.search(text: q).listRowBackground(Color.clear) }
                ForEach(hits) { row($0) }
            }
        }
        .listStyle(.insetGrouped)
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
        .refreshable { await model.refresh() }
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

/// Search in every channel, pushed from Today's magnifier.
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

/// Today's top right: your face, for the accounts and belfries on this phone, Me and the settings.
struct AccountButton: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        Button { hideKeyboard(); model.pushRoute = .accounts } label: { Avatar(pubkey: model.me, size: 30) }
            .accessibilityLabel("Your account")
            .accessibilityIdentifier("today-account")
    }
}
