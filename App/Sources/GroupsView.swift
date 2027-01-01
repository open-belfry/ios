import BelfryCore
import SwiftUI

// Groups (2026-11-16, board iOS-CalGroups; chips since 2026-12-21, CH-123 and EV-94): chips as in
// the Messages list: All, Applications (only when there is one), then the other tags in use. All is
// every group of the belfry, mine first (the ones I'm not in show Join, or "by application" for a
// closed one), newest activity first. A tap pushes the group's chat (or its page when I'm not in
// it). Archived stays one row at the end.

struct GroupsView: View {
    @EnvironmentObject var model: AppModel
    /// "" = All, else a tag.
    @State private var tag = ""

    var body: some View {
        let _ = model.version
        let d = model.derive
        let all = everything()
        let chips = GroupTags.chips(all.map(\.tags))
        let picked = chips.contains(tag) ? tag : ""
        let groups = picked.isEmpty ? all.map(\.group) : all.filter { $0.tags.contains(picked) }.map(\.group)
        let archived = d.myArchived()
        let others = picked.isEmpty ? model.otherRows(.group, in: .groups) : []
        let joined = groups.filter { $0.members.contains(model.me) || $0.admins.contains(model.me) }
        // mine, the other communities' among them by their time; then the ones I'm not in
        let mine = (joined.map { GroupsRow.live($0) } + others.map { GroupsRow.other($0) }).sorted { $0.at > $1.at }
        let rest = groups.filter { g in !joined.contains { $0.id == g.id } }.map { GroupsRow.live($0) }
        let rows = mine + rest
        List {
            Section {
                if rows.isEmpty {
                    Text("No groups yet. Make the first one with ＋.").font(.subheadline).foregroundStyle(.secondary).padding(.vertical, 8)
                }
                ForEach(rows) { r in
                    SwiftUI.Group {
                        switch r {
                        case .live(let g): GroupRow(group: g)
                        case .other(let o): OtherLine(o: o)
                        }
                    }
                    .listRowSeparator(r.id == rows.first?.id ? .hidden : .automatic, edges: .top)
                }
                OthersToOpen(place: .groups)
            }
            if !archived.isEmpty {
                Section {
                    NavigationLink(value: PlaceRoute.archived) {
                        HStack(spacing: 12) {
                            Image(systemName: "archivebox").frame(width: 40, height: 40)
                            Text("Archived")
                            Spacer()
                            Text("\(archived.count)").foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
        .listStyle(.plain)
        .chipsBar {
            if !chips.isEmpty {
                FilterChipRow(chips: [(key: "", title: "All", id: "groups-chip-all")] + chips.map { (key: $0, title: GroupTags.title($0), id: "groups-chip-" + $0) },
                              picked: Binding(get: { picked }, set: { tag = $0 }))
            }
        }
        .placeBar("Groups", id: "groups-title") {
            Button { hideKeyboard(); model.pushRoute = .newGroup } label: { Image(systemName: "plus") }
                .accessibilityLabel("New group")
        }
        .refreshable { await model.refresh() }
        .onAppear { if model.launch.screen == "groupstag" { tag = "garden" } }
    }

    /// Every group with its tags: mine first, then newest activity first.
    private func everything() -> [(group: Channel, tags: [String])] {
        let d = model.derive
        let me = model.me
        func mine(_ g: Channel) -> Bool { g.members.contains(me) || g.admins.contains(me) }
        return d.groups().filter { $0.isPod }
            .sorted { a, b in mine(a) != mine(b) ? mine(a) : a.lastActivity > b.lastActivity }
            .map { ($0, d.groupTags($0)) }
    }
}

/// A group of the open account, or one another community kept.
private enum GroupsRow: Identifiable {
    case live(Channel), other(OtherRow)
    var id: String { switch self { case .live(let g): return g.id; case .other(let o): return o.id } }
    var at: Int { switch self { case .live(let g): return g.lastActivity; case .other(let o): return o.row.at } }
}

struct GroupRow: View {
    @EnvironmentObject var model: AppModel
    let group: Channel

    var body: some View {
        let me = model.me
        let joined = group.members.contains(me) || group.admins.contains(me)
        let applied = group.applications.contains { $0.pubkey == me }
        if joined {
            PlaceLine(group: group, subtitle: line(joined: true)).saysCommunity(52, in: .groups).opens(ChatRoute(id: group.id))
        } else {
            HStack {
                PlaceLine(group: group, subtitle: line(joined: false)).saysCommunity(52, in: .groups).opens(GroupRoute(id: group.id))
                if !group.closed && !model.locked(group.id) {
                    BusyButton { model.join(group.id) } label: { Text("Join") }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                } else if applied {
                    Text("Asked").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func line(joined: Bool) -> String {
        var parts = [String]()
        // EV-97: an application's thread and a hosts' group are in their event; a parent that is
        // not known is not shown (never an assumed Townsquare)
        if let ev = model.derive.appGroupEvent(group.id) { parts.append("in " + ev.title) }
        else if let p = group.knownParent, let g = model.group(p), g.named { parts.append(g.name) }
        let n = group.members.count
        parts.append(n == 1 ? "1 member" : "\(n) members")
        if group.closed && !joined { parts.append("by application") }
        return parts.joined(separator: " · ")
    }
}
