import BelfryCore
import SwiftUI
import UIKit

// The belfry's homepage (UI-88, SPEC 19.82; boards branding/belfry-home-phone, -phone-visitor and the
// web boards -steward, -member, -edit, -visitor, -visitor-followed for words): pushed from the
// community's name at the top of the Town drawer. One column, a grouped list:
//   the band (the community's BACKDROP, no cover of its own), the logo, the name, the address and
//   member count, the description (✎ for stewards: edited in place, Cancel / Save);
//   steward: Settings (Belfry settings › Branding) and Open the console ↗ (only on the belfry's own
//   names); member: Invite people and Share; visitor (a guest): Apply to join, Follow updates by e-mail;
//   the numbers, Latest updates, Coming up (the calendar the app has), Most active lately, groups
//   (Join on those I'm not in) and channels (what the app has).
// Never a key, an npub or an id as text: authors by name and picture ("Somebody" without a name).

struct BelfryHomeScreen: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.openChannel) private var openChannel
    @State private var editing = false
    @State private var draft = ""
    @State private var saving = false
    @State private var editError: String?
    @State private var applying = false
    @State private var inviting = false
    @State private var branding = false
    @State private var email = ""
    /// The address the confirmation link went to (the green line).
    @State private var followed: String?
    @State private var followError: String?
    @State private var launched = false
    @FocusState private var focus: Field?
    enum Field { case description, email }

    var body: some View {
        let _ = model.version
        let h = model.belfryHomeNow
        SwiftUI.Group {
            if let h { page(h) } else { empty }
        }
        .navigationTitle(h?.name ?? model.config.name)
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(isPresented: $branding) { BrandingSettings() }
        .sheet(isPresented: $applying) { BecomeMemberSheet() }
        .sheet(isPresented: $inviting) { InviteSheet(id: generalId, startAs: .member(role: model.roles.defaultRole, membership: "permanent")) }
        .task {
            shotSetup()
            await model.refreshBelfryHome()
        }
    }

    // ---- nothing kept yet --------------------------------------------------------------------------

    @ViewBuilder private var empty: some View {
        if model.belfryHomeFailed {
            ContentUnavailableView {
                Label("Not available", systemImage: "wifi.slash")
            } description: {
                Text(BelfryHomeWords.notRead)
            } actions: {
                BusyButton("Try again") { await model.refreshBelfryHome() }.buttonStyle(.bordered)
            }
        } else {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    // ---- the page ----------------------------------------------------------------------------------

    private func page(_ h: BelfryHome) -> some View {
        List {
            Section {
                header(h)
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                actions(h)
                    .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                let t = tiles(h)
                if !t.isEmpty {
                    statsRow(t)
                        .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                }
                if model.belfryHomeFailed {
                    Label(BelfryHomeWords.notFresh, systemImage: "wifi.slash")
                        .font(.footnote).foregroundStyle(.secondary)
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                }
            }
            if h.isVisitor { followSection }
            updatesSection(h)
            comingUpSection(h)
            if !h.isVisitor {
                activeSection(h)
                groupsSection
                channelsSection
            }
        }
        .listStyle(.insetGrouped)
        .scrollDismissesKeyboard(.interactively)
        .refreshable { await model.refreshBelfryHome() }
    }

    // ---- the band, the logo, the name, the description ---------------------------------------------

    private func header(_ h: BelfryHome) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HomeBand()
                .frame(height: 130)
                .frame(maxWidth: .infinity)
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(alignment: .bottomLeading) { logo(h).offset(x: 16, y: 34) }
                .padding(.bottom, 40)
            Text(h.name).font(.title2.bold())
                .padding(.top, 6)
                .accessibilityAddTraits(.isHeader)
            let line = BelfryHomeWords.underName(domain: h.domain.isEmpty ? model.config.primaryDomain : h.domain, members: h.stats.members)
            if !line.isEmpty { Text(line).font(.footnote).foregroundStyle(.secondary).padding(.top, 2) }
            description(h).padding(.top, 10).padding(.bottom, 4)
        }
    }

    private func logo(_ h: BelfryHome) -> some View {
        SwiftUI.Group {
            if let l = h.logo, l.hasPrefix("https://"), let u = URL(string: l) {
                CachedImage(url: u) { $0.resizable().scaledToFill() } placeholder: { BelfryMark().padding(14) }
            } else {
                BelfryMark().padding(14)
            }
        }
        .frame(width: 72, height: 72)
        .background(Color(uiColor: .secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Color(uiColor: .systemGroupedBackground), lineWidth: 4))
        .accessibilityHidden(true)
    }

    @ViewBuilder private func description(_ h: BelfryHome) -> some View {
        if editing {
            VStack(alignment: .leading, spacing: 8) {
                TextField("What the community is about", text: $draft, axis: .vertical)
                    .font(.body)
                    .lineLimit(3...8)
                    .focused($focus, equals: .description)
                    .padding(10)
                    .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .disabled(saving)
                    .accessibilityIdentifier("home-description-field")
                HStack(spacing: 12) {
                    Text("\(draft.count)/500").font(.caption).monospacedDigit()
                        .foregroundStyle(draft.count > 500 ? Color.red : Color.secondary)
                    Spacer(minLength: 4)
                    Button("Cancel") { editing = false; editError = nil; focus = nil }
                        .buttonStyle(.bordered)
                        .disabled(saving)
                    BusyButton { await saveDescription() } label: { Text(saving ? "Saving…" : "Save") }
                        .buttonStyle(.brand)
                        .disabled(saving || draft.count > 500)
                        .accessibilityIdentifier("home-description-save")
                }
                if let editError { Text(editError).font(.footnote).foregroundStyle(.red) }
            }
        } else {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                if h.description.isEmpty {
                    if h.isSteward { Text("Add a line about the community").foregroundStyle(.secondary) }
                } else {
                    Text(h.description).font(.body).foregroundStyle(.primary).fixedSize(horizontal: false, vertical: true)
                }
                if h.isSteward {
                    Spacer(minLength: 0)
                    Button {
                        draft = h.description; editError = nil; editing = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { focus = .description }
                    } label: {
                        Image(systemName: "pencil").font(.footnote.weight(.semibold))
                            .frame(width: 30, height: 30)
                            .background(Color.primary.opacity(0.07), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Edit the description")
                    .accessibilityIdentifier("home-description-edit")
                }
            }
        }
    }

    private func saveDescription() async {
        saving = true
        editError = nil
        let e = await model.saveHomeDescription(draft)
        saving = false
        if let e { editError = e; UINotificationFeedbackGenerator().notificationOccurred(.error); return }
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        editing = false
        focus = nil
    }

    // ---- what each one can do ----------------------------------------------------------------------

    @ViewBuilder private func actions(_ h: BelfryHome) -> some View {
        switch h.audience {
        case .steward:
            HStack(spacing: 10) {
                Button { hideKeyboard(); branding = true } label: {
                    Label("Settings", systemImage: "gearshape").frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("home-settings")
                if let u = model.homeConsoleURL(h) {
                    Button { UIApplication.shared.open(u) } label: {
                        Label("Open the console", systemImage: "arrow.up.right.square").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .accessibilityHint("Opens in the browser")
                }
            }
            .lineLimit(1)
            .minimumScaleFactor(0.8)
        case .member:
            HStack(spacing: 10) {
                if model.mayInviteMembers, model.group(generalId) != nil {
                    Button { hideKeyboard(); inviting = true } label: {
                        Label("Invite people", systemImage: "person.badge.plus").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                }
                if let u = model.homeShareURL(h) {
                    ShareLink(item: u, subject: Text(h.name)) {
                        Label("Share", systemImage: "square.and.arrow.up").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                }
            }
            .lineLimit(1)
            .minimumScaleFactor(0.8)
        case .visitor:
            Button { hideKeyboard(); applying = true } label: {
                Text(model.guestApplied ? "Request sent" : "Apply to join").frame(maxWidth: .infinity)
            }
            .buttonStyle(.brand)
            .disabled(model.guestApplied)
            .accessibilityIdentifier("home-apply")
        }
    }

    // ---- the numbers -------------------------------------------------------------------------------

    private struct Tile: Hashable { let value: String; let label: String }

    private func tiles(_ h: BelfryHome) -> [Tile] {
        var t = [Tile]()
        if let n = h.stats.members { t.append(Tile(value: "\(n)", label: n == 1 ? "member" : "members")) }
        if h.isVisitor {
            if let n = h.stats.eventsMonth { t.append(Tile(value: "\(n)", label: "events this month")) }
            if let n = h.stats.openChannels { t.append(Tile(value: "\(n)", label: "open channels")) }
        } else {
            if let n = h.stats.activeMonth { t.append(Tile(value: "\(n)", label: "active this month")) }
            if let n = h.stats.groups { t.append(Tile(value: "\(n)", label: "groups")) }
        }
        return Array(t.prefix(3))
    }

    private func statsRow(_ t: [Tile]) -> some View {
        HStack(alignment: .top, spacing: 8) {
            ForEach(t, id: \.self) { x in
                VStack(alignment: .leading, spacing: 2) {
                    Text(x.value).font(.title3.bold()).monospacedDigit()
                    Text(x.label).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 12).padding(.vertical, 10)
                .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .accessibilityElement(children: .combine)
            }
        }
    }

    // ---- follow updates by e-mail (visitors, guests) -----------------------------------------------

    private var followSection: some View {
        Section {
            if let to = followed {
                VStack(alignment: .leading, spacing: 4) {
                    Label(BelfryHomeWords.checkTitle, systemImage: "checkmark.circle.fill").font(.headline).foregroundStyle(.green)
                    Text(BelfryHomeWords.checkLine(to)).font(.subheadline).foregroundStyle(.secondary)
                }
                .padding(.vertical, 4)
                .accessibilityElement(children: .combine)
            } else {
                TextField("you@example.org", text: $email)
                    .font(.body)
                    .keyboardType(.emailAddress)
                    .textContentType(.emailAddress)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .focused($focus, equals: .email)
                    .submitLabel(.done)
                    .accessibilityLabel("Your e-mail")
                    .accessibilityIdentifier("home-follow-email")
                BusyButton { await follow() } label: { Text("Follow updates") }
                    .disabled(email.trimmingCharacters(in: .whitespaces).isEmpty)
                    .accessibilityIdentifier("home-follow")
                if let followError { Text(followError).font(.footnote).foregroundStyle(.red) }
            }
        } header: {
            Text("Follow updates by e-mail")
        } footer: {
            if followed == nil { Text("The open updates, about once a week. Every e-mail has Unfollow.") }
        }
    }

    private func follow() async {
        followError = nil
        let to = email.trimmingCharacters(in: .whitespacesAndNewlines)
        if let e = await model.followHomeUpdates(to) {
            followError = e
            UINotificationFeedbackGenerator().notificationOccurred(.error)
            return
        }
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        focus = nil
        followed = to
    }

    // ---- latest updates ----------------------------------------------------------------------------

    private func updatesSection(_ h: BelfryHome) -> some View {
        Section {
            if h.updates.isEmpty {
                Text("No updates yet.").foregroundStyle(.secondary)
            }
            ForEach(h.updates) { u in
                if !h.isVisitor, let id = u.eventId, model.group(u.channel) != nil {
                    Button { openChannel(u.channel, id) } label: { updateRow(u).contentShape(Rectangle()) }
                        .buttonStyle(.plain)
                } else {
                    updateRow(u)
                }
            }
        } header: {
            Text("Latest updates")
        } footer: {
            if h.isVisitor { Label("Open to everyone", systemImage: "globe") }
        }
    }

    private func updateRow(_ u: HomeUpdate) -> some View {
        HStack(alignment: .top, spacing: 12) {
            FaceCircle(name: u.author.name, picture: u.author.picture, seed: u.author.pubkey ?? u.author.name, size: 32)
            VStack(alignment: .leading, spacing: 2) {
                Text(BelfryHomeWords.updateLine(u, now: .now)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                Text(u.text).font(.subheadline).foregroundStyle(.primary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }

    // ---- coming up (the calendar the app already has) ----------------------------------------------

    private func comingEvents(_ h: BelfryHome) -> [CalEvent] {
        if h.isVisitor { return Array(model.calendar(.publicEvents).prefix(3)) }
        return Array(model.derive.eventsIn(.upcoming, now: .now).filter { $0.status != .cancelled }.prefix(3))
    }

    @ViewBuilder private func comingUpSection(_ h: BelfryHome) -> some View {
        let events = comingEvents(h)
        if !events.isEmpty {
            Section("Coming up") {
                ForEach(events) { e in
                    NavigationLink(value: EventRoute(key: e.coord)) { HomeEventRow(e: e) }
                }
            }
        }
    }

    // ---- most active lately ------------------------------------------------------------------------

    @ViewBuilder private func activeSection(_ h: BelfryHome) -> some View {
        if !h.mostActive.isEmpty {
            Section {
                ForEach(h.mostActive) { a in
                    if let pk = a.person.pubkey {
                        NavigationLink(value: ProfileKey(pubkey: pk)) {
                            HStack(spacing: 12) {
                                FaceCircle(name: a.person.name, picture: a.person.picture, seed: pk, size: 32)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(a.person.name).lineLimit(1)
                                    Text(BelfryHomeWords.messages(a.messages)).font(.footnote).foregroundStyle(.secondary)
                                }
                            }
                            .accessibilityElement(children: .combine)
                        }
                    }
                }
            } header: {
                Text("Most active lately")
            } footer: {
                Text("The last 30 days, in open channels. Me › Privacy can leave you out.")
            }
        }
    }

    // ---- groups and channels (what the app already has) --------------------------------------------

    private var groups: [Channel] {
        let d = model.derive
        return d.groups().filter { $0.isPod && !d.isArchived($0.id) }
            .sorted { a, b in
                let ai = a.members.contains(model.me) || a.admins.contains(model.me)
                let bi = b.members.contains(model.me) || b.admins.contains(model.me)
                return ai != bi ? ai : a.members.count > b.members.count
            }
    }

    @ViewBuilder private var groupsSection: some View {
        let all = groups
        if !all.isEmpty {
            Section {
                ForEach(all.prefix(4)) { g in
                    let mine = g.members.contains(model.me) || g.admins.contains(model.me)
                    NavigationLink(value: GroupRoute(id: g.id)) {
                        HStack(spacing: 12) {
                            ChannelGlyph(group: g, size: 22).frame(width: 24)
                            GroupTitle(group: g, id: g.id).lineLimit(1)
                            Spacer(minLength: 4)
                            if mine {
                                Text(g.members.count == 1 ? "1 member" : "\(g.members.count) members").font(.footnote).foregroundStyle(.secondary)
                            } else {
                                Text("Join").font(.subheadline.weight(.semibold)).foregroundStyle(Theme.accent)
                            }
                        }
                    }
                }
                if all.count > 4 {
                    Button { model.tab = .groups } label: {
                        Text("All \(all.count) groups").foregroundStyle(Theme.accent)
                    }
                }
            } header: { Text("Groups") }
        }
    }

    @ViewBuilder private var channelsSection: some View {
        let d = model.derive
        let all = d.townChannels()
        if !all.isEmpty {
            Section {
                ForEach(all.prefix(5)) { c in
                    NavigationLink(value: ChatRoute(id: c.id)) {
                        HStack(spacing: 12) {
                            Image(systemName: "number").foregroundStyle(.secondary).frame(width: 24)
                            GroupTitle(group: c, id: c.id).lineLimit(1)
                            Spacer(minLength: 4)
                            Text(d.isPublic(c) ? "everyone" : "\(c.members.count) in it").font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                }
            } header: { Text("Channels") }
        }
    }

    // ---- screenshots (demo only) -------------------------------------------------------------------

    private func shotSetup() {
        guard model.isDemo, !launched else { return }
        launched = true
        let s = model.launch.screen ?? model.launch.guest ?? ""
        switch s {
        case "belfryhomeedit", "belfryhomesaving":
            draft = (model.belfryHomeNow?.description ?? "") + " A choir on Wednesdays."
            editing = true
            if s == "belfryhomesaving" { Task { await saveDescription() } }
        case "belfryhomefollowed":
            email = "you@example.org"
            followed = email
        default: break
        }
    }
}

/// The band at the top of the homepage: the community's backdrop (its wide form for the appearance
/// on screen; a video's still), else the plain grouped background. No cover of its own (Xavier, 16 Dec).
struct HomeBand: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let b = model.config.backdrop
        ZStack {
            Color(uiColor: .secondarySystemGroupedBackground)
            if b.drawnHere, let f = b.form(dark: scheme == .dark, tall: false) {
                if f.isVideo {
                    if let still = b.fallback { BackdropPicture(url: still.url, veil: f.veil) }
                } else {
                    BackdropPicture(url: f.url, veil: f.veil)
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// An event in Coming up: the day in a small calendar box, the title, the time and the place.
struct HomeEventRow: View {
    @EnvironmentObject var model: AppModel
    let e: CalEvent

    var body: some View {
        let date = Date(timeIntervalSince1970: TimeInterval(e.start))
        HStack(spacing: 12) {
            VStack(spacing: 0) {
                Text(date.formatted(.dateTime.month(.abbreviated)).uppercased()).font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                Text(date.formatted(.dateTime.day())).font(.title3.weight(.semibold)).monospacedDigit()
            }
            .frame(width: 44, height: 46)
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Color.secondary.opacity(0.35), lineWidth: 1))
            VStack(alignment: .leading, spacing: 2) {
                Text(e.title).font(.body.weight(.medium)).lineLimit(2)
                Text(line(date)).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func line(_ date: Date) -> String {
        var parts = [date.formatted(.dateTime.weekday(.abbreviated)) + (e.allDay ? "" : " " + Format.time(e.start))]
        if let p = model.eventPlace(e) { parts.append(p) }
        return parts.joined(separator: " · ")
    }
}

/// Me › Privacy: "Show me in Most active lately" (docs/branding.md §3.2), members only. Written
/// directly with a client_id (it needs the belfry's answer; a refusal puts the switch back).
struct MostActivePrivacySection: View {
    @EnvironmentObject var model: AppModel
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        Section {
            Toggle(BelfryHomeWords.privacyToggle, isOn: Binding(get: { model.mostActiveNow }, set: { v in
                guard !busy else { return }
                busy = true
                error = nil
                Task { @MainActor in
                    error = await model.setMostActive(v)
                    busy = false
                }
            }))
            .tint(Theme.toggle)
            .disabled(busy)
            .accessibilityIdentifier("most-active-toggle")
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                Text(BelfryHomeWords.privacyFooter)
                if let error { Text(error).foregroundStyle(.red) }
            }
        }
        .task { await model.refreshMostActive() }
    }
}
