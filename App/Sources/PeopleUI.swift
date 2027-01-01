import BelfryCore
import PhotosUI
import SwiftUI

// Profiles (SPEC 19.5, 19.16): picture, name, address, about, tags, place, guest / agent chips,
// shared channels, Message; Make it my agent / Remove; the admin switch. Edit my profile
// (username through the belfry, picture ≤ 512 px, tags with suggestions, place from the belfry's
// list). Me: my card, address, key, signed-in devices, outbox, sign out.

/// A profile to push; GROUP: opened from that channel's / group's / event's people (the profile
/// then shows the person's role there, SPEC 19.29).
struct ProfileKey: Identifiable, Hashable {
    let pubkey: String
    var group: String? = nil
    var id: String { pubkey + "|" + (group ?? "") }
}

/// Opens a profile on the stack of the screen or sheet it is tapped in (set by `profileStack()`);
/// the default pushes on the main screen's stack (through `model.openProfile`).
struct ShowProfileKey: EnvironmentKey { static let defaultValue: ((String) -> Void)? = nil }
extension EnvironmentValues {
    var showProfile: ((String) -> Void)? {
        get { self[ShowProfileKey.self] }
        set { self[ShowProfileKey.self] = newValue }
    }
}

/// Opens PK's profile where the tap happened: the sheet's own stack, else the main screen's.
@MainActor struct OpenProfile {
    let env: ((String) -> Void)?
    let model: AppModel
    func callAsFunction(_ pk: String) { if let env { env(pk) } else { model.openProfile = pk } }
}

/// A profile as a contact card (Contacts): the face, the name, the address, round actions, then
/// About, Tags, Place, Role, Agents / Owner, Channels in common. Pushed on a stack (back swipe
/// returns), never a bottom sheet; `pushed: false` only where nothing else can hold it.
struct ProfileView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openChannel) private var openChannel
    let pubkey: String
    var pushed = false
    /// Opened from this group's people: "In <group>" with the role there.
    var group: String? = nil
    @State private var edit = false
    @State private var error: String?
    @State private var confirmRemove = false
    @State private var renaming = false
    /// SPEC 19.79: my agent's Prompt screen, pushed from its row under the header.
    @State private var editingPrompt = false
    @State private var openTodo: TodoKey?
    /// All to-dos: the one-person column pushed (board todo-column/phone-one-person).
    @State private var allTodos = false
    @State private var autoAll = false
    @State private var qr = false
    /// The picture shown large (UI-97); its own cover: the profile may itself be a sheet.
    @State private var bigPicture: Lightbox?
    /// An admin changes the person's role from its chip (the Role section is gone, UI-68).
    @State private var picking = false
    /// Inside a sheet's own stack, a profile opens there.
    @Environment(\.showProfile) private var showProfile

    var body: some View {
        SwiftUI.Group {
            if pushed { card } else { NavigationStack { card.toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } } } } }
        }
        .fullScreenCover(item: $bigPicture) { LightboxView(box: $0) }
    }

    private func shownTags(_ x: Extras?, _ d: Derive) -> [String] {
        if let t = x?.tags, !t.isEmpty { return t }
        return d.isGuest(pubkey) ? (model.guestTags[pubkey] ?? []) : []
    }

    /// "Guest in #garden · invited by Ana Silva (not saved)" under a guest's name, an "agent" chip
    /// for an agent; the inviter's name opens their profile (boards home/profile-guest, v67).
    @ViewBuilder private func guestLine(_ d: Derive) -> some View {
        if d.isGuest(pubkey) {
            let place = d.groups().first { g in d.guestJoins(g.id).contains { $0.pubkey == pubkey && !$0.member } }
            let join = place.flatMap { g in d.guestJoins(g.id).first { $0.pubkey == pubkey } }
            let by = join?.by
            VStack(spacing: 6) {
                if d.isAgent(pubkey) { Chip(text: "agent") }
                Text(guestWords(place, unsaved: by == nil && join?.unsaved == true)).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                if let by {
                    Button { (showProfile ?? { model.openProfile = $0 })(by) } label: {
                        Text("invited by \(by == model.me ? "you" : model.name(by))" + (join?.unsaved == true ? " (not saved)" : ""))
                            .font(.subheadline).underline()
                    }
                    .buttonStyle(.plain).foregroundStyle(.secondary)
                    .accessibilityIdentifier("profile-inviter")
                }
            }
        }
    }

    /// My agent run by this belfry (its prompt is here, SPEC 19.79): no Message for it.
    private func runHere(_ owner: String?) -> Bool {
        guard owner == model.me, case .here? = model.agentPromptNow(pubkey) else { return false }
        return true
    }

    /// A place of Active in: an event opens its screen, a channel or group its conversation.
    private func openPlace(_ h: String) {
        if let g = model.group(h), g.isEvent, let ev = model.derive.eventOfGroup(h) { model.openEvent = ev.coord; return }
        openChannel(h, nil)
    }

    private func openActivity(_ a: PersonActivity) {
        if !pushed { dismiss() }
        switch a.what {
        case .createdEvent, .rsvp: if let t = a.target { model.openEvent = t }
        case .wrote: if !a.group.isEmpty { openChannel(a.group, a.target) }
        default: if !a.group.isEmpty { openChannel(a.group, nil) }
        }
    }

    /// UI-64 (boards home/profile-activity-ios) and board todo-column/phone-profile: a short
    /// summary, at most 3 rows (working on now, on it, done lately; a row opens its to-do), then
    /// All to-dos with today's progress, which pushes the one-person column.
    private func todosSection(_ t: PersonTodos) -> some View {
        let w = Array(t.working.prefix(3))
        let o = Array(t.onIt.prefix(3 - w.count))
        let dn = Array(t.done.prefix(3 - w.count - o.count))
        let p = model.personProgress(pubkey)
        return Section("To-dos") {
            if !w.isEmpty {
                todoLabel("Working on now")
                ForEach(w) { r in
                    let mins = r.task.workingSince.map { max(1, (Int(Date().timeIntervalSince1970) - $0) / 60) }
                    todoRow(r, todoPlace(r) + " · working on it" + (mins.map { " · \($0) min" } ?? ""))
                }
            }
            if !o.isEmpty {
                todoLabel("On it")
                ForEach(o) { r in todoRow(r, todoPlace(r)) }
            }
            if !dn.isEmpty {
                todoLabel("Done lately")
                ForEach(dn) { r in todoRow(r, todoPlace(r) + (r.task.doneAt.map { " · " + ReactorsWhen.text($0) } ?? "")) }
            }
            Button { allTodos = true } label: {
                HStack(spacing: 12) {
                    Image(systemName: "checklist").font(.title3).foregroundStyle(.secondary).frame(width: 32)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("All to-dos").font(.body.weight(.semibold)).foregroundStyle(.primary)
                        Text("\(p.done) of \(p.all) done today").font(.footnote).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                        .accessibilityHidden(true)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("Shows all their to-dos")
            .accessibilityIdentifier("profile-todos-all")
        }
    }

    /// Where a to-do lives: "#garden", "DM with you", a group conversation's people.
    private func todoPlace(_ r: PersonTodo) -> String { model.todoPlaceName(r.group, for: pubkey) }

    private func todoLabel(_ s: String) -> some View {
        Text(s).font(.caption.weight(.semibold)).foregroundStyle(.secondary).textCase(nil)
            .listRowSeparator(.hidden, edges: .bottom)
            .listRowInsets(EdgeInsets(top: 10, leading: 16, bottom: 0, trailing: 16))
    }

    private func todoRow(_ r: PersonTodo, _ sub: String) -> some View {
        TodoRow(t: r.task, group: r.group, subtitle: sub, subtitleOnly: true) { openTodo = TodoKey(group: r.group, task: r.task.id) }
    }

    private func guestWords(_ g: Channel?, unsaved: Bool) -> String {
        var s = "Guest"
        if let g, g.named { s += " in " + g.label }
        return s + (unsaved ? " (not saved)" : "")
    }

    private var card: some View {
        let _ = model.version
        let d = model.derive
        let p = d.profiles()[pubkey]
        let x = d.extras[pubkey]
        let me = pubkey == model.me
        let address = p?.nip05.flatMap { $0.contains("@") ? $0 : nil }
        let owner = d.agentOwner(pubkey)
        return ScrollViewReader { proxy in List {
            // UI-68 (boards home/profile-*-ios): face, name, address; one or two lines of place,
            // role chips and tags, no labels; Message · E-mail · QR code (mine: QR code only)
            Section {
                VStack(spacing: 8) {
                    // UI-97 (Xavier, 21 Dec): the picture tapped shows large; a tap or a swipe down closes it
                    if let pic = p?.picture, !pic.isEmpty, URL(string: pic) != nil {
                        Button { hideKeyboard(); bigPicture = Lightbox(urls: [pic], index: 0, tapCloses: true) } label: { Avatar(pubkey: pubkey, size: 104) }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Profile picture")
                            .accessibilityHint("Shows it large")
                            .accessibilityIdentifier("profile-picture")
                    } else {
                        Avatar(pubkey: pubkey, size: 104)
                    }
                    Text(me ? (model.realName(pubkey).isEmpty ? "You" : model.realName(pubkey)) : model.name(pubkey))
                        .font(.title.bold()).multilineTextAlignment(.center)
                    if let address { Text(address).font(.subheadline).foregroundStyle(.secondary).textSelection(.enabled) }
                    // MSG-118: the community we share stands here, never on the rows of Messages
                    if !me, !model.others.isEmpty, let e = model.liveEntry {
                        CommunityLine(entry: e).accessibilityIdentifier("profile-community")
                    }
                    guestLine(d)
                    ProfileMetaLine(pubkey: pubkey, place: x?.place, tags: shownTags(x, d), model_: p?.model, roleAction: d.isCommunityAdmin && owner == nil ? { picking = true } : nil)
                    HStack(spacing: 12) {
                        // a guest can't receive direct messages; nor an agent this belfry runs (it
                        // answers only in channels, docs/belfry-agents.md §12: known from its prompt)
                        if !me && !d.isGuest(model.me) && !d.isGuest(pubkey) && !runHere(owner) {
                            RoundAction(symbol: "message.fill", title: "Message") { model.messageAuthor = pubkey; if !pushed { dismiss() } }
                        }
                        if let address, !me, owner == nil, !d.isGuest(pubkey) {
                            RoundAction(symbol: "envelope.fill", title: "E-mail") {
                                if let u = URL(string: "mailto:" + address) { UIApplication.shared.open(u) }
                            }
                        }
                        if ProfileLink.username(address: address, domain: model.config.domain) != nil {
                            RoundAction(symbol: "qrcode", title: "QR code") { hideKeyboard(); qr = true }
                                .accessibilityIdentifier("profile-qr")
                        }
                    }
                    .padding(.top, 6)
                    .accessibilityElement(children: .contain)
                }
                .frame(maxWidth: .infinity)
                .listRowBackground(Color.clear)
            }
            if me { WaitingChanges(profileOnly: true) }
            // SPEC 19.79 (board home/agent-prompt): my agent's Name and Prompt, right under the header
            if let owner, owner == model.me {
                AgentOwnerSection(pubkey: pubkey, rename: { hideKeyboard(); renaming = true }, editPrompt: { hideKeyboard(); editingPrompt = true })
            }
            // UI-64: the to-dos first (working on now, on it, done lately)
            let todos = model.personTodoSummary(pubkey)
            if !todos.isEmpty { todosSection(todos) }
            if me && !d.isGuest(model.me) && !d.isAgent(model.me) && !model.guestReading {
                // Me (board home/me-agents-ios): my agents, each opens its profile; Add an agent
                AgentSection()
            }
            if let group, model.group(group) != nil { GroupRoleSection(pubkey: pubkey, groupId: group) }
            // UI-68: Recent activity, the 5 latest, then View all N (a pushed list by day)
            let all = d.personActivity(of: pubkey, limit: 500, skip: todos.ids)
            if !all.isEmpty {
                Section("Recent activity") {
                    ForEach(all.prefix(5)) { a in
                        Button { openActivity(a) } label: { ActivityRow(a: a, me: me) }.buttonStyle(.plain)
                    }
                    if all.count > 5 {
                        NavigationLink { ProfileActivityAll(pubkey: pubkey, items: all, me: me, open: openActivity).overRoot() } label: {
                            Text("View all \(all.count)").foregroundStyle(Color.brand)
                        }
                        .accessibilityIdentifier("profile-activity-all")
                    }
                }
            }
            // UI-68: Active in, the 5 channels with their latest activity, then View all N
            let places = Derive.activeIn(all)
            if !places.isEmpty {
                Section("Active in") {
                    ForEach(places.prefix(5), id: \.group) { pl in
                        Button { if !pushed { dismiss() }; openPlace(pl.group) } label: { ActiveInRow(group: pl.group, at: pl.at, chevron: false) }.buttonStyle(.plain)
                    }
                    if places.count > 5 {
                        NavigationLink { ProfileChannelsAll(pubkey: pubkey, places: places, open: { openPlace($0) }).overRoot() } label: {
                            Text("View all \(places.count)").foregroundStyle(Color.brand)
                        }
                        .accessibilityIdentifier("profile-channels-all")
                    }
                }
            }
            // an agent keeps its own words (UI-68); a person's are on the edit screen only
            if owner != nil, let about = p?.about, !about.isEmpty { Section("About") { MarkdownText(text: about) } }
            if let owner, owner != model.me { Section("Owner") { ProfileRow(pubkey: owner) } }
            if !me, owner == nil {
                let theirs = model.config.agents.filter { $0.value == pubkey }.map(\.key).sorted()
                if !theirs.isEmpty {
                    Section("Agents") { ForEach(theirs, id: \.self) { a in AgentRow(pubkey: a) } }
                }
            }
            if !me, model.mayMakeMine(pubkey) {
                Section {
                    BusyButton { error = await model.setMyAgent(pubkey, mine: true) } label: { Label("Make it my agent", systemImage: "person.badge.key") }
                } footer: { Text("It joins as yours: it stays while you do.") }
            }
            // UI-65: an agent is removed (its owner, or an admin) here only, once its profile has been
            // seen (Xavier, 29 Nov); its owner renames it from the Name row under the header (SPEC 19.79)
            if let owner = d.agentOwner(pubkey), owner == model.me || d.isCommunityAdmin {
                Section {
                    Button(role: .destructive) { confirmRemove = true } label: { Label("Remove this agent…", systemImage: "trash") }
                        .accessibilityIdentifier("agent-remove")
                }
                .id("agent-actions")
            }
            if let error { Section { Label(error, systemImage: "exclamationmark.circle").foregroundStyle(.red) } }
        }
        .listStyle(.insetGrouped)
        // the to-dos' small labels are short rows
        .environment(\.defaultMinListRowHeight, 24)
        .navigationDestination(item: $openTodo) { k in AnyTodoScreen(key: k).overRoot() }
        .navigationDestination(isPresented: $allTodos) { PersonTodosScreen(pubkey: pubkey).overRoot() }
        .navigationDestination(isPresented: $renaming) { RenameAgentSheet(pubkey: pubkey, current: model.name(pubkey), pushed: true).overRoot() }
        .navigationDestination(isPresented: $editingPrompt) { AgentPromptScreen(pubkey: pubkey).overRoot() }
        .sheet(isPresented: $qr) { ProfileQRSheet(pubkey: pubkey) }
        .navigationDestination(isPresented: $picking) { RoleChoiceList(pubkey: pubkey, report: { error = $0 }).overRoot() }
        .onAppear {
            if model.launch.screen == "profileqr" || model.launch.screen == "profileqremail" { DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { qr = true } }
            if model.launch.screen == "rolepicker", model.derive.isCommunityAdmin { DispatchQueue.main.asyncAfter(deadline: .now() + 1) { picking = true } }
            // board todo-column/phone-one-person: All to-dos pushed
            if model.launch.screen == "profiletodosall", !autoAll { autoAll = true; DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { allTodos = true } }
        }
        .onAppear { if model.launch.screen == "agentrename" && !renaming { DispatchQueue.main.asyncAfter(deadline: .now() + 1) { renaming = true } } }
        // screenshots `agentpromptedit` … `agentpromptemptyedit`: the Prompt screen
        .onAppear {
            let pushes = ["agentpromptedit", "agentprompterror", "agentpromptlong", "agentpromptdiscard", "agentpromptemptyedit"]
            if pushes.contains(model.launch.screen ?? ""), !editingPrompt { DispatchQueue.main.asyncAfter(deadline: .now() + 1) { editingPrompt = true } }
        }
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if me {
                ToolbarItem(placement: .topBarTrailing) { Button("Edit") { edit = true } }
                // UI-112: my account's settings, and from there my other accounts
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        hideKeyboard()
                        if pushed { model.pushRoute = .me } else { dismiss(); DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { model.pushRoute = .me } }
                    } label: {
                        Image(systemName: "gearshape")
                            .overlay(alignment: .topTrailing) { if model.somethingRefused { RefusedMark().font(.system(size: 12)).offset(x: 5, y: -5) } }
                    }
                    .accessibilityLabel("Settings").accessibilityIdentifier("profile-settings")
                }
            }
        }
        .sheet(isPresented: $edit) { EditProfileView() }
        .confirmationDialog("Remove this agent?", isPresented: $confirmRemove, titleVisibility: .visible) {
            Button("Remove", role: .destructive) { Task { error = await model.setMyAgent(pubkey, mine: false) } }
        } message: { Text("It is taken out of every channel. This can't be undone.") }
        .task {
            await model.refreshAgentPrompt(pubkey)
            await model.revalidateConfig()
            await model.askWhois([pubkey])
            await model.loadRoles()
        }
        // screenshots `myagent`: down to Rename and Remove
        .onAppear { if model.launch.screen == "myagent" { DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { withAnimation { proxy.scrollTo("agent-actions", anchor: .bottom) } } } }
        }
    }
}

/// A round action under a contact's name (Contacts' Message / Mail / Share).
struct RoundActionLabel: View {
    let symbol: String
    let title: String
    var body: some View {
        VStack(spacing: 4) {
            Image(systemName: symbol).font(.body.weight(.semibold)).frame(width: 52, height: 40)
                .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            Text(title).font(.caption2)
        }
        .foregroundStyle(Color.brand)
        .frame(minWidth: 64)
    }
}

struct RoundAction: View {
    let symbol: String
    let title: String
    let action: () -> Void
    var body: some View {
        Button(action: action) { RoundActionLabel(symbol: symbol, title: title) }.buttonStyle(.plain)
    }
}

/// Someone as a row that opens their profile.
struct ProfileRow: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.showProfile) private var showProfile
    let pubkey: String
    var detail: String?
    var body: some View {
        Button { (showProfile ?? { model.openProfile = $0 })(pubkey) } label: {
            HStack(spacing: 10) {
                Avatar(pubkey: pubkey, size: 32)
                Text(model.name(pubkey)).foregroundStyle(.primary)
                Spacer()
                if let detail { Text(detail).foregroundStyle(.secondary) }
            }
        }
    }
}

/// The role picker (web RolePicker.tsx): the roles with a checkmark on the current one; Admin
/// goes through /admins, any other role through /member-roles; the row locks while it saves.
struct RoleChoiceList: View {
    @EnvironmentObject var model: AppModel
    let pubkey: String
    let report: (String?) -> Void
    @State private var saving: String?
    @State private var error: String?
    /// Steward is asked first (the lead, 2026-11-22: it is the only role with powers and it is the
    /// first row; one tap must never make a Steward).
    @State private var askSteward = false

    var body: some View {
        let d = model.derive
        let current = d.isBelfryAdmin(pubkey) ? Role.admin : (d.isGuest(pubkey) ? nil : (model.roles.members[pubkey] ?? Role.member))
        // Steward · Member · Guest, always in this order; custom roles under them (board Roles)
        let builtin = [Role.admin, Role.member].compactMap { id in model.roles.roles.first { $0.id == id } }
        let custom = model.roles.roles.filter { $0.id != Role.admin && $0.id != Role.member }
        List {
            Section {
                ForEach(builtin) { r in roleRow(r, current: current) }
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(PlaceNames.guest).foregroundStyle(current == nil ? .primary : .secondary)
                        Text("Invited for a while, in the channels they were invited to.").font(.footnote).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if current == nil { Image(systemName: "checkmark").font(.body.weight(.semibold)).foregroundStyle(Color.brand) }
                }
                .accessibilityElement(children: .combine)
            } footer: { Text("Steward is the only role with powers. A guest given a role becomes a member.") }
            if !custom.isEmpty {
                Section("Custom roles") { ForEach(custom) { r in roleRow(r, current: current) } }
            }
            if let error { Section { Label(error, systemImage: "exclamationmark.circle").foregroundStyle(.red) } }
            Section { NavigationLink { RolesSettings() } label: { Label("Edit roles…", systemImage: "pencil") } }
        }
        .navigationTitle("Role")
        .navigationBarTitleDisplayMode(.inline)
        .task { await model.loadRoles() }
        .alert("Make \(model.name(pubkey)) a Steward?", isPresented: $askSteward) {
            Button("Make Steward") { pick(Role.admin, current: current) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Stewards change the belfry's settings, let people in and remove them, and give roles.")
        }
    }

    private func roleRow(_ r: Role, current: String?) -> some View {
        Button {
            if r.id == Role.admin, r.id != current { askSteward = true } else { pick(r.id, current: current) }
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(r.label).foregroundStyle(.primary)
                    if !r.description.isEmpty { Text(r.description).font(.footnote).foregroundStyle(.secondary) }
                }
                Spacer()
                if saving == r.id { ProgressView() } else if r.id == current { Image(systemName: "checkmark").font(.body.weight(.semibold)).foregroundStyle(Color.brand) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(saving != nil)
    }

    private func pick(_ id: String, current: String?) {
        guard saving == nil, id != current else { return }
        saving = id
        error = nil
        Task {
            var e: String?
            if id == Role.admin {
                e = await model.setAdmin(pubkey, true)
            } else if model.engine?.localOnly == true {
                if current == Role.admin { e = await model.setAdmin(pubkey, false) }
                model.roles.members[pubkey] = id
            } else {
                do { try await model.api.setMemberRole(pubkey, role: id); await model.revalidateConfig(force: true) }
                catch let x as ApiError { e = x.message } catch { e = BelfryAPI.network }
            }
            await model.loadRoles(force: true)
            if e == nil { UINotificationFeedbackGenerator().notificationOccurred(.success) }
            error = e
            report(e)
            saving = nil
        }
    }
}

struct EditProfileView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var username = ""
    @State private var about = ""
    @State private var tags = [String]()
    @State private var newTag = ""
    @State private var share: Share = .city
    @State private var place: Place?
    @State private var photo: PhotosPickerItem?
    @State private var picture: Data?
    @State private var previewImage: UIImage?
    @State private var error: String?
    /// What the form was filled with: what still reads so was not touched, and follows my profile as it arrives.
    @State private var shown: Filled?
    @State private var placePicker = false

    private struct Filled: Equatable {
        var name = "", username = "", about = "", tags = [String](), share = Share.city
        var place: Place?
    }

    var body: some View {
        let d = model.derive
        NavigationStack {
            Form {
                Section {
                    HStack {
                        Spacer()
                        PhotosPicker(selection: $photo, matching: .images) {
                            VStack {
                                if let img = previewImage {
                                    Image(uiImage: img).resizable().scaledToFill().frame(width: 80, height: 80).clipShape(Circle())
                                } else {
                                    Avatar(pubkey: model.me, size: 80)
                                }
                                Text("Change picture").font(.caption)
                            }
                        }
                        Spacer()
                    }
                }
                Section("Name") { TextField("Your name", text: $name).font(.body) }
                Section {
                    HStack(spacing: 2) {
                        TextField("username", text: $username).font(.body).textInputAutocapitalization(.never).autocorrectionDisabled()
                        Text("@" + model.config.domain).foregroundStyle(.secondary)
                    }
                } header: { Text("Username") } footer: { Text("Your address here, and your e-mail address.") }
                Section("About") { TextField("A few words about you (Markdown)", text: $about, axis: .vertical).lineLimit(3...8).font(.body) }
                Section("Tags") {
                    if !tags.isEmpty {
                        FlowRow(spacing: 6) {
                            ForEach(tags, id: \.self) { t in
                                Button { tags.removeAll { $0 == t } } label: { Chip(text: "#" + t, icon: "xmark", tint: .brand) }.buttonStyle(.plain)
                                    .accessibilityLabel("Remove \(t)")
                            }
                        }
                    }
                    HStack {
                        TextField("Add a tag", text: $newTag).font(.body).textInputAutocapitalization(.never).onSubmit(addTag)
                        Button("Add", action: addTag).disabled(People.cleanTag(newTag).isEmpty)
                    }
                    let suggestions = d.allTags.map(\.tag).filter { !tags.contains($0) && (newTag.isEmpty || $0.hasPrefix(People.cleanTag(newTag))) }.prefix(8)
                    if !suggestions.isEmpty {
                        FlowRow(spacing: 6) {
                            ForEach(Array(suggestions), id: \.self) { t in
                                Button { tags = People.cleanTags(tags + [t]) } label: { Chip(text: "+ #" + t) }.buttonStyle(.plain)
                            }
                        }
                    }
                }
                Section {
                    Picker("Show", selection: $share) {
                        Text("My city").tag(Share.city)
                        Text("Only my country").tag(Share.country)
                        Text("Nothing").tag(Share.none)
                    }
                    if share != .none {
                        Button { placePicker = true } label: {
                            ActionRow(icon: "mappin.and.ellipse", title: place.map { share == .country ? People.countryName($0.country) : People.placeLabel($0) } ?? "Pick a place")
                        }
                    }
                } header: { Text("Where you are") } footer: { Text("Picked from a list of cities, never from your phone's location.") }
                if let error { Section { Label(error, systemImage: "exclamationmark.circle").foregroundStyle(.red) } }
            }
            .navigationTitle("Edit profile")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { BusyButton("Save") { await save() }.disabled(name.jsTrim().isEmpty) }
            }
            .sheet(isPresented: $placePicker) { PlacePicker { place = $0 } }
            .onChange(of: photo) { _, item in
                guard let item else { return }
                Task {
                    if let data = try? await item.loadTransferable(type: Data.self) {
                        let jpeg = Images.jpeg(data, max: 512)
                        picture = jpeg
                        previewImage = jpeg.flatMap { UIImage(data: $0) }
                    }
                }
            }
            .onAppear(perform: load)
            .onChange(of: model.version) { _, _ in load() }
        }
    }

    var currentUsername: String {
        let n5 = model.derive.profiles()[model.me]?.nip05 ?? ""
        return String(n5.split(separator: "@").first ?? "")
    }

    func load() {
        let d = model.derive, was = shown ?? Filled()
        var now = Filled(name: model.realName(model.me), username: currentUsername, about: d.aboutOf(model.me))
        if let x = d.extras[model.me] { (now.tags, now.share, now.place) = (x.tags, x.share, x.place) }
        guard now != shown else { return }
        if name == was.name { name = now.name }
        if username == was.username { username = now.username }
        if about == was.about { about = now.about }
        if tags == was.tags { tags = now.tags }
        if share == was.share, place == was.place { (share, place) = (now.share, now.place) }
        shown = now
    }

    func addTag() {
        tags = People.cleanTags(tags + [newTag])
        newTag = ""
    }

    func save() async {
        error = nil
        if username.jsTrim().lowercased() != currentUsername, !username.jsTrim().isEmpty {
            if let e = await model.setUsername(username) { error = e; return }
        }
        if let e = await model.saveProfile(name: name, about: about, picture: picture) { error = e; return }
        let was = shown ?? Filled()
        if tags != was.tags || share != was.share || place != was.place {
            model.saveExtras(tags: tags, share: share, place: share == .none ? nil : place)
        }
        dismiss()
    }
}

/// A city from the belfry's list (GET /places), a place a member adds, or a country only.
struct PlacePicker: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let pick: (Place) -> Void
    @State private var query = ""
    @State private var results = [Place]()
    @State private var adding = false
    @State private var newName = ""
    @State private var near: Place?
    @State private var error: String?

    var body: some View {
        NavigationStack {
            List {
                if adding {
                    Section {
                        TextField("The place's name", text: $newName).font(.body)
                        Text(near.map { "Near \(People.placeLabel($0))" } ?? "Search the nearest city above, then pick it").font(.caption).foregroundStyle(.secondary)
                        BusyButton("Add the place") {
                            guard let near else { return }
                            switch await model.addPlace(name: newName.jsTrim(), country: near.country, near: near.placeId ?? "") {
                            case .success(let p): pick(p); dismiss()
                            case .failure(let e): error = e.message
                            }
                        }
                        .disabled(newName.jsTrim().isEmpty || near == nil)
                    }
                }
                Section {
                    ForEach(results) { p in
                        Button {
                            if adding { near = p } else { pick(p); dismiss() }
                        } label: { ActionRow(icon: "mappin", title: p.name ?? p.country, detail: [p.region, People.countryName(p.country)].compactMap { $0 }.joined(separator: ", ")) }
                    }
                }
                if !adding {
                    Section { Button { adding = true } label: { ActionRow(icon: "plus", title: "My place is not in the list") } }
                }
                if let error { Section { Label(error, systemImage: "exclamationmark.circle").foregroundStyle(.red) } }
            }
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: adding ? "Nearest city" : "City")
            .task(id: query) {
                try? await Task.sleep(nanoseconds: 300_000_000)
                results = await model.searchPlaces(query)
            }
            .navigationTitle("Where you are")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
    }
}

/// My own changes that are not out yet (profile, pins, settings): the clock, or "Not sent" with Try again and
/// Discard behind the mark (UI-74).
struct WaitingChanges: View {
    @EnvironmentObject var model: AppModel
    var profileOnly = false

    var body: some View {
        let _ = model.version
        let items = (model.engine?.outboxItems() ?? []).filter { i in
            guard Rebase.name(i) != nil else { return false }
            return !profileOnly || i.kind == 0 || i.tags.contains(["d", Derive.profileD])
        }
        if !items.isEmpty {
            Section {
                ForEach(items) { WaitingRow(i: $0) }
            }
        }
    }
}

private struct WaitingRow: View {
    @EnvironmentObject var model: AppModel
    let i: OutboxItem
    @State private var clash = false

    var body: some View {
        HStack {
            Text(Rebase.name(i) ?? "")
            Spacer()
            Text(i.status == .failed ? "Not sent" : "Waiting").foregroundStyle(.secondary)
            if i.status == .failed, i.error == SyncEngine.changed {
                Button { clash = true } label: { SendMarkGlyph(mark: .failed).frame(minWidth: 22, minHeight: 22).contentShape(Rectangle()) }
                    .buttonStyle(.plain).accessibilityHint("Shows both, to keep one")
            } else if i.status == .failed { FailedSendLine(id: i.localId, tries: i.tries) { model.discard(i.localId) } }
            else { SendLineView(id: i.localId, tries: i.tries, discard: { model.discard(i.localId) }) }
        }
        // on the row, which stays while it is saved again
        .sheet(isPresented: $clash) { ConflictSheet(item: i) }
        .task {
            guard model.launch.screen?.hasPrefix("conflict") == true else { return }
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            clash = true
        }
    }
}

/// Me: my card (edit), address, key, signed-in devices, the outbox, sign out.
struct AccountSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var confirm = false
    @State private var edit = false
    @State private var copied = false
    @State private var privacy = false
    @State private var onlyDevice = false
    /// What signing out would delete that has not gone out, asked when Sign out is tapped.
    @State private var lost: String?
    @State private var linkDevice = false
    /// Pushed from the Town drawer's last row (your face and name): Me as a screen, no Done.
    var pushed = false

    var body: some View {
        if pushed {
            content
                .navigationDestination(isPresented: $privacy) { PrivacyScreen() }
                .onAppear { if ["typingsetting", "outsideprivacy"].contains(model.launch.screen ?? "") { DispatchQueue.main.asyncAfter(deadline: .now() + 1) { privacy = true } } }
        } else {
            NavigationStack { content.toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } } }
        }
    }

    private var connection: String {
        if model.isDemo { return "Demo: nothing leaves this phone" }
        if !model.online { return "Offline. What you write waits on this phone and goes out by itself." }
        return model.engine?.relaysUp == true ? "Connected to \(model.config.name)" : "Connecting to \(model.config.name)…"
    }

    private var content: some View {
        let _ = model.version
        let queued = (model.engine?.outboxItems() ?? []).shown
        return List {
                Section {
                    Button { if pushed { model.openProfile = model.me } else { edit = true } } label: {
                        HStack(spacing: 14) {
                            Avatar(pubkey: model.me, size: 56)
                            VStack(alignment: .leading) {
                                Text(model.realName(model.me).isEmpty ? "You" : model.realName(model.me)).font(.headline)
                                Text(model.myAddress ?? model.config.primaryDomain).font(.subheadline).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if pushed { Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary) } else { Text("Edit").font(.subheadline).foregroundStyle(Color.brand) }
                        }
                    }
                    .buttonStyle(.plain)
                }
                WaitingChanges()
                if model.unsavedGuest {
                    Section { SaveAccountCard() }
                }
                Section("Community") {
                    LabeledContent("Name", value: model.config.name)
                    LabeledContent("Address", value: model.config.domain)
                    if let n = Bech32.npub(model.me) {
                        Button {
                            UIPasteboard.general.string = n
                            copied = true
                        } label: {
                            // never a key as text (Xavier 2026-11-18): the row copies it
                            LabeledContent("Your key") { Text(copied ? "Copied" : "Copy").foregroundStyle(Color.brand) }
                        }
                        .buttonStyle(.plain)
                    }
                }
                if pushed, model.derive.isCommunityAdmin {
                    Section {
                        NavigationLink(value: PlaceRoute.settings) {
                            ActionRow(icon: "gearshape", title: "Settings of the belfry", detail: "Branding, roles, members, e-mail and more")
                        }
                        .accessibilityIdentifier("me-belfry-settings")
                    }
                }
                Section {
                    NavigationLink { NotificationsView() } label: {
                        ActionRow(icon: "bell", title: "Notifications", detail: model.pushState == .on ? "On" : model.pushState == .denied ? "Off in Settings" : "Turn on")
                    }
                    NavigationLink { DevicesView() } label: { ActionRow(icon: "iphone", title: "Devices", detail: "Where you're signed in") }
                    NavigationLink { PrivacyScreen() } label: { ActionRow(icon: "hand.raised", title: "Privacy") }
                        .accessibilityIdentifier("me-privacy")
                    // UI-114: what this phone sent, with the red ! while something was refused
                    NavigationLink { SentScreen() } label: {
                        HStack {
                            ActionRow(icon: "tray.and.arrow.up", title: "Sent to the belfry",
                                      detail: model.somethingRefused ? "Something was refused" : queued.isEmpty ? nil : "\(queued.count) waiting to be sent")
                            if model.somethingRefused { RefusedMark() }
                        }
                    }
                    .accessibilityIdentifier("me-sent")
                }
                if pushed {
                    Section {
                        NavigationLink(value: PlaceRoute.accounts) {
                            ActionRow(icon: "person.2.crop.square.stack", title: "Accounts", detail: "Your other accounts and belfries on this phone")
                        }
                        .accessibilityIdentifier("me-accounts")
                    }
                }
                // board home/mail-client-account: only once the belfry has it on, only for members
                if model.mailClientShown {
                    Section("Apps") {
                        NavigationLink { MailClientScreen() } label: {
                            HStack {
                                ActionRow(icon: "envelope", title: "Mail client")
                                Text(model.mailClientNow.on ? "On" : "Off").foregroundStyle(.secondary)
                            }
                        }
                        .accessibilityIdentifier("me-mailclient")
                    }
                }
                // the version and where updates arrive (Xavier, 2026-12-03: it had moved out of reach,
                // under Today's header → Accounts only)
                Section {
                    NavigationLink { AboutScreen(close: { if !pushed { dismiss() } }) } label: {
                        ActionRow(icon: "info.circle", title: "About Belfry", detail: "Version \(AboutScreen.version)")
                    }
                    .accessibilityIdentifier("me-about")
                    // why a message stays on the clock (it was a mark in the old menu)
                    ActionRow(icon: model.online ? "wifi" : "wifi.slash", title: "Connection", detail: connection)
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("me-connection")
                }
                Section {
                    Button(model.isDemo ? "Leave the demo" : "Sign out", role: .destructive) {
                        // the only device for sealed conversations: asked first (board messages/encryption-only-device)
                        lost = model.lostBySigningOut
                        if model.onlySealedDevice { onlyDevice = true } else { confirm = true }
                    }
                    .accessibilityIdentifier("me-signout")
                } footer: {
                    Text("Signing out ends this phone's session and removes this belfry's messages from it. Your key stays on the belfry.")
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .confirmationDialog("Sign out of \(model.config.name)?", isPresented: $confirm, titleVisibility: .visible) {
                Button("Sign out", role: .destructive) { dismiss(); Task { await model.signOutEverywhere() } }
            } message: {
                if let lost { Text(lost) }
            }
            .alert("This is your only device for sealed conversations", isPresented: $onlyDevice) {
                if model.linkAddress != nil { Button("Link a device") { linkDevice = true } }
                Button("Sign out anyway", role: .destructive) { dismiss(); Task { await model.signOutEverywhere() } }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("If you sign out, your sealed messages can't be opened again, here or on a new device. Only what the people you write with share again comes back.\n\nTo keep them, link another device first." + (lost.map { "\n\n" + $0 } ?? ""))
            }
            .navigationDestination(isPresented: $linkDevice) { if let a = model.linkAddress { LinkDeviceScreen(address: a) } }
            .onAppear { if model.launch.screen == "enconlydevice" { DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { onlyDevice = true } } }
            .sheet(isPresented: $edit) { EditProfileView() }
            .onAppear { if model.launch.screen == "editprofile" { DispatchQueue.main.asyncAfter(deadline: .now() + 1) { edit = true } } }
        }
}

/// Devices (Me → Devices; board messages/encryption-remove-device): the sessions open on my key.
/// Remove asks first; this device is marked and leaves by Sign out.
struct DevicesView: View {
    @EnvironmentObject var model: AppModel
    @State private var how = false

    var body: some View {
        List {
            if !model.sealed.added.isEmpty {
                AddedSessionsBubble(manage: false).listRowInsets(EdgeInsets(top: 4, leading: 4, bottom: 4, trailing: 4)).listRowBackground(Color.clear)
            }
            // this device is signed in but not allowed yet (the lead, 2026-11-22: Devices listed
            // the sessions and said nothing about it)
            if model.sealed.notAllowed || model.launch.screen == "encdevicesnotallowed" {
                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        Label("This device can't read sealed messages yet", systemImage: "lock.fill")
                            .font(.subheadline.weight(.semibold))
                        Text(LockedHereBanner.title(waiting: model.sealed.waitingCount, checking: false) == "Messages are locked on this device"
                             ? LockedHereBanner.openLine(model.sealed.unlockers)
                             : LockedHereBanner.title(waiting: model.sealed.waitingCount, checking: false) + ". " + LockedHereBanner.openLine(model.sealed.unlockers))
                            .font(.subheadline).foregroundStyle(.secondary)
                        Button("No other device?") { how = true }
                            .font(.subheadline.weight(.semibold)).buttonStyle(.borderless)
                            .accessibilityIdentifier("devices-show-how")
                    }
                    .listRowBackground(Color.orange.opacity(0.14))
                }
            }
            Section {
                // one row for every list of my devices (UI-67): the same as Who can read this
                MyDeviceRows(rows: model.deviceRows, canRemove: !model.sealed.notAllowed)
                if model.mySessions == nil { ProgressView() }
            } header: {
                Text("Signed in as \(model.myName)").textCase(nil)
            } footer: {
                Text("To remove this device, sign out on it.")
            }
            // board home/mail-client-devices: the mail-client passwords under the devices
            if model.mailClientShown, model.mailClientNow.on, !model.mailClientNow.passwords.isEmpty {
                Section {
                    MailPasswordRows(passwords: model.mailClientNow.passwords)
                } header: {
                    Text("Mail client passwords")
                } footer: {
                    Text("Read only your mailbox. Remove one and that mail client stops getting mail. Make one in Mail client.")
                }
            }
        }
        .navigationTitle("Devices")
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(isPresented: $how) { UnlockHowScreen() }
        .task { await model.loadSessions() }
        .task { if model.mailClientShown { await model.refreshMailClient() } }
    }
}

/// A guest who joined with a name only (an event's guest, an older link) saves their account:
/// Save opens the same sheet as joining from guest mode, with the e-mail only (SPEC 19.26).
struct SaveAccountCard: View {
    @EnvironmentObject var model: AppModel
    var compact = false
    @State private var open = false
    @State private var savedAs: String?

    var body: some View {
        HStack(spacing: 10) {
            if let savedAs {
                Label("Saved. Sign in with \(savedAs) on any device.", systemImage: "checkmark.circle").foregroundStyle(.green)
                    .font(compact ? .caption : .subheadline)
            } else {
                Text(model.coHostToken != nil ? "To host this event, save your account with your e-mail." : "Save your account: add your e-mail to come back from any device.")
                    .font(compact ? .caption : .subheadline)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button("Save") { open = true }
                    .buttonStyle(.brand)
                    .controlSize(.small)
            }
        }
        .sheet(isPresented: $open) { JoinSheet(saveOnly: true) { savedAs = $0 } }
    }
}

/// One line of a person's recent activity: its icon, what they did, where and when.
struct ActivityRow: View {
    @EnvironmentObject var model: AppModel
    let a: PersonActivity
    let me: Bool
    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon).foregroundStyle(.secondary).frame(width: 22).padding(.top, 2).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(line).font(.subheadline).foregroundStyle(.primary).lineLimit(3)
                Text(sub).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
    private var icon: String {
        switch a.what {
        case .wrote: return "text.bubble"
        case .createdEvent: return "calendar.badge.plus"
        case .rsvp(let r, _): return r == .declined ? "calendar.badge.minus" : "calendar.badge.checkmark"
        case .createdTodo: return "checklist"
        case .completedTodo: return "checkmark.circle"
        case .createdGroup: return "person.3"
        }
    }
    private var line: String {
        switch a.what {
        case .wrote(let t):
            // as the channel list's last line: no markdown marks, mentions and links by name (never an id as text)
            let plain = Rx("\\*\\*|__|~~|`").replace(Markdown.beforeFold(t), with: "")
            // a reference it can't name (a list, a note) is left out: never an id as text
            var named = Rx("nostr:[a-z0-9]+").replace(model.derive.plainRefs(plain), with: "")
            // a link as its site only: an address can carry a key (never an id as text)
            named = Rx("https?://([^/\\s]+)\\S*").replace(named, with: "$1")
            named = Rx("https?://").replace(named, with: "")
            let line = named.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
            return line.isEmpty ? "Shared a link" : line
        case .createdEvent(let t): return "Created the event \(t)"
        case .rsvp(let r, let t): return (r == .accepted ? (me ? "Going to " : "Is going to ") : r == .tentative ? "Might go to " : "Can't go to ") + t
        case .createdTodo(let t): return "Made a to-do: \(t)"
        case .completedTodo(let t): return "Completed a to-do: \(t)"
        case .createdGroup: return "Created " + where_
        }
    }
    private var where_: String {
        guard !a.group.isEmpty, let g = model.group(a.group), g.named else { return "a group" }
        return g.label
    }
    private var sub: String {
        let when = ReactorsWhen.text(a.at)
        if case .wrote = a.what { return where_ + " · " + when }
        if case .createdGroup = a.what { return when }
        return a.group.isEmpty ? when : where_ + " · " + when
    }
}

/// "Just now", "12 min ago", "2 h ago" today, "Yesterday", then a date (as reactions' times).
enum ReactorsWhen {
    static func text(_ at: Int, now: Date = Date()) -> String {
        let d = Date(timeIntervalSince1970: TimeInterval(at))
        let cal = Calendar.current
        let s = Int(now.timeIntervalSince(d))
        if cal.isDateInToday(d) {
            if s < 60 { return "Just now" }
            if s < 3600 { return "\(s / 60) min ago" }
            return "\(s / 3600) h ago"
        }
        if cal.isDateInYesterday(d) { return "Yesterday" }
        return cal.isDate(d, equalTo: now, toGranularity: .year) ? d.formatted(.dateTime.month(.abbreviated).day()) : d.formatted(.dateTime.month(.abbreviated).day().year())
    }
}


/// UI-65 (board home/agent-profile-ios-rename): Cancel · Rename · Save, one Name field. The
/// description is the agent's own (its kind 0 `about`, ONB-75): only the name is the owner's.
struct RenameAgentSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let pubkey: String
    let current: String
    /// SPEC 19.79: pushed from the Name row of my agent's profile (no Cancel: ‹ goes back).
    var pushed = false
    @State private var name = ""
    @State private var error: String?
    @State private var saving = false
    @FocusState private var focused: Bool

    var body: some View {
        if pushed { form } else { NavigationStack { form }.presentationDetents([.medium]) }
    }

    private var form: some View {
        Form {
            Section {
                TextField("Name", text: $name).font(.body).focused($focused)
                    .textInputAutocapitalization(.words).submitLabel(.done)
                    .accessibilityIdentifier("agent-name")
            } footer: {
                Text("1 to 60 characters. What everyone sees for your agent here. Its description is its own: it writes it itself.")
            }
            if let error { Section { Label(error, systemImage: "exclamationmark.circle").foregroundStyle(.red) } }
        }
        .disabled(saving)
        .navigationTitle("Rename")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(saving)
        .toolbar {
            if !pushed { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(saving) } }
            ToolbarItem(placement: .confirmationAction) {
                BusyButton("Save") {
                    saving = true
                    defer { saving = false }
                    error = await model.renameAgent(pubkey, name: name)
                    if error == nil { dismiss() }
                }
                .disabled(!(1...60).contains(name.trimmingCharacters(in: .whitespacesAndNewlines).count) || name == current)
            }
        }
        .onAppear { if name.isEmpty { name = current }; focused = model.launch.screen != "agentrename" }
    }
}
