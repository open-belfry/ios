import BelfryCore
import SwiftUI

// The pieces of the channel's screens (ChannelPlaces.swift; Channel info, the tabbed sheet, is
// gone since 2026-11-17): the Log, the follow settings, Members, To-dos, Files (photos, files,
// drop box links), Settings (admins). And the invite sheet: someone who is here already, the member link, a guest link (1 / 50 people; 1 day /
// 1 week / 1 month), "My own agent".


/// Everything that happened in the channel, newest first, a section per day (SPEC 19.23 Log).
struct LogTab: View {
    @EnvironmentObject var model: AppModel
    let id: String
    let go: (LogGo) -> Void
    @State private var open: String?

    var body: some View {
        let d = model.derive
        let items = d.channelLog(id)
        let days = Dictionary(grouping: items) { Calendar.current.startOfDay(for: Date(timeIntervalSince1970: TimeInterval($0.ev.createdAt))) }
        if items.isEmpty { Section { Text("Nothing here yet.").foregroundStyle(.secondary) } }
        ForEach(days.keys.sorted(by: >), id: \.self) { day in
            Section(Format.day(Int(day.timeIntervalSince1970))) {
                ForEach(days[day] ?? []) { it in
                    Button { withAnimation(.snappy) { open = open == it.id ? nil : it.id } } label: {
                        HStack(alignment: .top, spacing: 10) {
                            Text(it.icon).frame(width: 24)
                            VStack(alignment: .leading, spacing: 2) {
                                (Text(d.logWho(id, d.logAuthor(it.ev))).fontWeight(.semibold) + Text(" " + it.text)).font(.subheadline)
                                if let detail = it.detail {
                                    Text(verbatim: detail).font(.footnote).foregroundStyle(.secondary).lineLimit(open == it.id ? nil : 1)
                                }
                                if open == it.id {
                                    Text(Date(timeIntervalSince1970: TimeInterval(it.ev.createdAt)).formatted(date: .complete, time: .standard))
                                        .font(.caption).foregroundStyle(.secondary)
                                    if let g = it.go {
                                        Button("Go there") { go(g) }.font(.footnote.weight(.semibold)).buttonStyle(.borderless)
                                    }
                                }
                            }
                            Spacer(minLength: 4)
                            Text(Format.time(it.ev.createdAt)).font(.caption).foregroundStyle(.secondary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }
}

/// E-mails of this channel's announcements: off / as they happen / weekly / monthly.
struct FollowBell: View {
    @EnvironmentObject var model: AppModel
    let id: String
    @State private var state: String?
    @State private var loaded = false
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        Section {
            Picker(selection: Binding(get: { state ?? "stop" }, set: { set($0) })) {
                Text("Off").tag("stop")
                Text("As they happen").tag("asap")
                Text("Once a week").tag("weekly")
                Text("Once a month").tag("monthly")
            } label: {
                HStack { Label("E-mail me its announcements", systemImage: state == nil ? "bell" : "bell.fill"); if busy { ProgressView().controlSize(.small) } }
            }
            .disabled(busy || !loaded)
            if let error { Text(error).font(.caption).foregroundStyle(.red) }
            if model.pushState == .on { PushLevelPicker(id: id) }
        }
        .task {
            if !loaded, let cached = model.cachedFollow(id) { state = cached; loaded = true }
            state = await model.follow(id)
            loaded = true
        }
    }

    func set(_ choice: String) {
        guard !busy else { return }
        busy = true
        error = nil
        Task {
            switch await model.setFollow(id, choice) {
            case .success(let f): state = f
            case .failure(let e): error = e.message
            }
            busy = false
        }
    }
}

struct MembersTab: View {
    @EnvironmentObject var model: AppModel
    let id: String
    let open: (String) -> Void

    var body: some View {
        let d = model.derive
        let rows = d.memberRows(id)
        let readingN = d.readingCount(id)
        Section {
            // a row: the face, the name, the role here as secondary text when it isn't the
            // default; a tap pushes the profile, which shows (and lets admins change) the role
            ForEach(rows) { r in
                PersonRow(pubkey: r.pubkey, title: r.pubkey == model.me ? "You" : r.name, detail: detail(r, d)) { open(r.pubkey) }
            }
        } header: {
            Text("\(rows.count) \(rows.count == 1 ? "person" : "people")")
        } footer: {
            // guest mode (SPEC 19.26): people who opened an invite link and have not joined are a number
            if readingN > 0 {
                Text("\(readingN == 1 ? "1 guest is reading" : "\(readingN) guests are reading"): they opened an invite link and have not joined yet.")
            }
        }
    }

    /// "Admin", "Guest · invited by Ana", "Ana's agent"… (nil for a plain member).
    private func detail(_ r: MemberRow, _ d: Derive) -> String? {
        var parts = [String]()
        if let w = d.adminWord(id, r.pubkey) { parts.append(w) }
        if let k = d.kindLabel(r.pubkey) { parts.append(k) } else if let c = r.guest?.chip { parts.append(c.prefix(1).uppercased() + c.dropFirst()) }
        if let by = r.guest?.by { parts.append("invited by " + model.name(by)) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

/// A new drop box link: how long (1 day / 1 week / 1 month), who (anyone / signed in), then its QR.
struct DropLinkSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let id: String
    @State private var days = 7
    @State private var login = false
    @State private var token: String?

    var body: some View {
        NavigationStack {
            Form {
                if let token {
                    let url = model.derive.dropURL(token)
                    Section {
                        LinkBlock(url: url, title: "Drop box", message: "Add files to the drop box")
                    }
                } else {
                    Section("Works for") {
                        Picker("Works for", selection: $days) { Text("1 day").tag(1); Text("1 week").tag(7); Text("1 month").tag(30) }.pickerStyle(.segmented)
                    }
                    Section("Who can add files") {
                        Picker("Who", selection: $login) { Text("Anyone with the link").tag(false); Text("Signed-in people").tag(true) }.pickerStyle(.inline).labelsHidden()
                    }
                    Section { BusyButton("Make the link") { token = model.createDropLink(id, days: days, login: login) } }
                }
            }
            .navigationTitle("Drop box link")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .presentationDetents([.large])
    }
}

struct SettingsTab: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let id: String
    @State private var name = ""
    @State private var about = ""
    @State private var inbox = false
    /// The person moved the switch: Save sends it even when the channel already reads the same.
    @State private var inboxTouched = false
    @State private var closed = false
    @State private var prompt = ""
    @State private var loaded = false
    @State private var saved = false
    /// CH-123: the group's hashtags as typed ("garden, tools")
    @State private var tags = [String]()
    @State private var tagTyping = ""
    /// The printed card this group or topic was started from (its stewards and the belfry's admins).
    @State private var card: CardOfGroup?
    /// Who reads it (channels: members only / public / closed; SPEC 19.38)
    @State private var access = ChannelAccess.members
    /// The kinds of post the channel takes (the four switches).
    @State private var takes = Set(WebPage.kinds)
    /// A group's "Who can join" (Open / Closed / Private).
    @State private var join = GroupAccess.open
    @State private var askPublic = false
    @State private var vouches = 0
    /// What can be posted: "" = anything, else thread / event / proposal (/ request when it is set so).
    @State private var posts = ""

    /// The fields as the channel is now, once. Called from the first row too: the list is lazy,
    /// and its last section (where this used to hang alone) is off screen on a phone.
    private func load() {
        let g = model.group(id)
            guard !loaded, let g else { return }
            loaded = true
            name = g.fullName
            about = g.about
            inbox = model.derive.isInbox(g)
            closed = g.closed
            prompt = g.prompt ?? ""
            vouches = g.vouches
            tags = g.tags
            if model.launch.screen == "grouptagstyping" { tagTyping = "seed swap" }
            access = model.derive.channelAccess(g)
            join = g.isPrivate ? .private : g.closed ? .closed : .open
            // a group's page: public or members only (closed or not is "Who can join")
            if g.isPod { access = model.derive.isPublic(g) ? .public : .members }
            posts = model.derive.webPage(g)?.posts ?? ""
            takes = model.derive.webPage(g)?.takes ?? Set(WebPage.kinds)
            if model.launch.screen == "chpublic" { DispatchQueue.main.asyncAfter(deadline: .now() + 1) { askPublic = true } }
    }

    var body: some View {
        let g = model.group(id)
        // started from a printed card: the card, for its stewards (cards/steward)
        if let card { CardSettingsSection(group: id, card: card) }
        Section("Name") { TextField("Name", text: $name).font(.body).onAppear { load() }.task(id: id) { await model.loadMailSwitch(id); card = model.keptGroupCard(id); card = await model.groupCard(id) } }
        Section("Description") { TextField("What is it about? (Markdown)", text: $about, axis: .vertical).lineLimit(3...8).font(.body) }
        // a private group stays private: only invited people, nothing to choose and no question
        // (one-shape.md "Groups: open, closed, private")
        if g?.isPod == true, !AppGroups.isAppGroup(id) {
            // CH-123 (Xavier, 21 Dec): a group's hashtags, the Groups screen filters by them
            // board groups/settings-tags(-typing): a chip per tag with ✕, "Add a tag", gone at ten
            Section {
                GroupTagsEditor(tags: $tags, typing: $tagTyping)
            } header: { Text("Tags") } footer: {
                Text(GroupTags.note + " Up to \(GroupTags.max); they show as chips on Groups.")
            }
        }
        if g?.isPod == true {
            // a group: the same three choices as the New group form (board groups/settings-closed)
            Section {
                // ENC-114: a private group stays private, so it is the only one shown
                ForEach(GroupAccess.allCases.filter { g?.isPrivate != true || $0 == .private }, id: \.self) { a in
                    Button { join = a } label: {
                        HStack(spacing: 12) {
                            Image(systemName: a == .open ? "door.left.hand.open" : a == .closed ? "hand.raised" : "lock").frame(width: 24).foregroundStyle(.primary)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(a.title).foregroundStyle(.primary)
                                Text(a.line).font(.footnote).foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 8)
                            if join == a { Image(systemName: "checkmark").font(.body.weight(.semibold)).foregroundStyle(Color.brand).accessibilityLabel("Selected") }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("join-" + a.rawValue)
                    .accessibilityAddTraits(join == a ? .isSelected : [])
                }
            } header: { Text("Who can join") } footer: {
                Text(WhoReads(join).choice(community: model.config.name)).accessibilityIdentifier("join-who-reads")
            }
            // who can read its page on the web is another setting; a private group has none
            if join != .private {
                Section {
                    accessRow(.members, icon: "lock", title: "Members only", line: "Everyone with a pass in this belfry")
                    accessRow(.public, icon: "globe", title: "Public", line: "Anyone on the web can read it. Only members write.")
                } header: { Text("Who can read it") } footer: {
                    Text("A change counts from now on. Messages keep the visibility they were posted with.")
                }
            }
        } else if g?.type == .channel { whoReads(g) }
        if g?.isPod == true && join == .closed {
            // a closed group's question and how requests are accepted (web ClosedFields)
            Section("Question people answer when they ask") {
                TextField(Actions.defaultPrompt, text: $prompt, axis: .vertical).lineLimit(1...4).font(.body)
            }
            Section {
                Picker("Requests are accepted", selection: Binding(get: { vouches > 0 }, set: { vouches = $0 ? max(vouches, 2) : 0 })) {
                    Text("By its stewards").tag(false)
                    Text("When members vouch").tag(true)
                }
                .pickerStyle(.inline)
                .labelsHidden()
                if vouches > 0 {
                    Stepper(vouches == 1 ? "One vouch" : "\(vouches) vouches", value: $vouches, in: 1...5)
                }
            } header: {
                Text("Requests are accepted")
            } footer: {
                Text(vouches > 0 ? "Once enough of its members vouch (not guests, not agents), they're in. Stewards can still answer." : "A steward accepts or declines each request.")
            }
        }
        // Posts: which kinds this channel takes, a switch each, at least one on (one-shape.md "A
        // channel's Settings", board channels/settings). An old value like "request" is kept while all
        // four are on.
        if g?.type == .channel {
            Section {
                postRow("message", "Messages", "Plain messages, pictures and files")
                postRow("thread", "Threads", "Each post starts its own thread")
                postRow("event", "Events", "Dates people can answer")
                postRow("proposal", "Proposals", "Texts to discuss and decide")
            } header: { Text("Posts") }
        }
        Section {
            // CH-128: one switch; the address and the options under it only when it is on
            if g?.type == .channel || g?.isPod == true { MailSwitchRow(channel: id) }
            if !model.mailOff(id) {
                // the channel's address, from the belfry (docs/mail.md "A channel's address")
                if g?.type == .channel || g?.isPod == true { MailAliasRow(channel: id, fallback: model.derive.mailAddress(id)) }
                Toggle("E-mails from anyone", isOn: Binding(get: { inbox }, set: { inbox = $0; inboxTouched = true })).tint(Theme.toggle)
                // a copy of every e-mail to an outside address (channels only; saved at once, apart from Save)
                if g?.type == .channel, !model.isDemo { MailForwardRow(channel: id) }
            }
        } header: { Text("E-mail") } footer: {
            if !model.mailOff(id) {
                Text(inbox ? "Anyone can e-mail this address. Mails land here as cards and the channel's admins answer as the channel."
                     : "Only members can e-mail this address; their mail shows as their message.")
            }
        }
        // Pin comes right after E-mail (Xavier's order); it applies at once, apart from Save
        PinSection(id: id)
        // Save (SPEC 19.37): applied here at once and queued; back to the channel, which shows the
        // new name and description. Only a final refusal shows (the mark by the channel's name).
        Section {
            Button {
                guard !saved else { return }
                saved = true
                hideKeyboard()
                let n = name.jsTrim(), a = about.jsTrim()
                // it became private while this form was open
                let join = g?.isPrivate == true ? GroupAccess.private : self.join
                if g?.isPod == true {
                    // Open = open + public; Closed = closed + public (its question, who accepts);
                    // Private = closed + private
                    // a word still in the field counts (they tapped Save without Return)
                    let typed = GroupTags.clean(tags + [tagTyping])
                    model.editGroupMeta(id, name: n, about: a, closed: join != .open, prompt: join == .closed ? prompt : "",
                                        vouches: join == .closed ? vouches : 0, isPrivate: join == .private,
                                        tags: AppGroups.isAppGroup(id) || typed == (g?.tags ?? []) ? nil : typed)
                } else if let g, g.type == .channel, (access == .closed) != g.closed {
                    // closed or open again (one 9002 with the name and description)
                    model.editGroupMeta(id, name: n, about: a, closed: access == .closed, prompt: g.prompt ?? "")
                } else { model.editChannel(id, name: n, about: a, inbox: nil) }
                if g?.type == .channel { model.setVisibility(id, public: access == .public) }
                else if g?.isPod == true { model.setVisibility(id, public: access == .public && join != .private) }
                if g?.type == .channel { model.setAccepts(id, takes) }
                if Actions.inboxToSend(chosen: inbox, reads: model.derive.isInbox(g), touched: inboxTouched) { model.editChannelInbox(id, inbox) }
                dismiss()
            } label: {
                Text("Save").frame(maxWidth: .infinity)
            }
            .buttonStyle(.brand)
            .controlSize(.large)
            .disabled(name.jsTrim().isEmpty || saved)
            .accessibilityIdentifier("settings-save")
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
            // archiving sits under Save as a plain centred link (SPEC 19.30)
            if model.derive.mayArchive(g) {
                ArchiveLink(id: id)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 4, trailing: 0))
            }
        }
        .onAppear { load() }
        .alert("Make \(label(g)) public?", isPresented: $askPublic) {
            Button("Make it public") { access = .public }
            Button("Keep it for members", role: .cancel) {}
        } message: {
            Text("From now on, anyone on the web can read what is posted here, with the names of the people who post. Earlier messages stay for members only.")
        }
    }

    private func label(_ g: Channel?) -> String {
        guard let g else { return model.derive.label(id) }
        return g.label
    }

    /// "Who can read it": three choices (the owner's mock-ups Settings-A / B); Public asks first.
    /// One kind of post: a switch and one line. The last one on can't be turned off.
    private func postRow(_ kind: String, _ title: String, _ line: String) -> some View {
        Toggle(isOn: Binding(get: { takes.contains(kind) }, set: { on in
            if on { takes.insert(kind) } else if takes.count > 1 { takes.remove(kind) }
        })) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(line).font(.footnote).foregroundStyle(.secondary)
            }
        }
        .tint(Theme.toggle)
        .disabled(takes == [kind])
        .accessibilityIdentifier("posts-" + kind)
    }

    @ViewBuilder private func whoReads(_ g: Channel?) -> some View {
        Section {
            accessRow(.members, icon: "lock", title: "Members only", line: "Everyone with a pass in this belfry")
            accessRow(.public, icon: "globe", title: "Public", line: "Anyone on the web can read it. Only members write.")
            if model.derive.mayClose(g) {
                accessRow(.closed, icon: "person.badge.plus", title: "Closed", line: "Every member can read it. People ask to join, and a steward approves.")
            }
        } header: {
            Text("Who can read it")
        } footer: {
            Text("A change counts from now on. Messages keep the visibility they were posted with.")
        }
    }

    private func accessRow(_ a: ChannelAccess, icon: String, title: String, line: String) -> some View {
        Button {
            guard access != a else { return }
            if a == .public { hideKeyboard(); askPublic = true } else { access = a }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: icon).font(.body).frame(width: 24).foregroundStyle(.primary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).foregroundStyle(.primary)
                    Text(line).font(.footnote).foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                if access == a { Image(systemName: "checkmark").font(.body.weight(.semibold)).foregroundStyle(Color.brand).accessibilityLabel("Selected") }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("access-" + a.rawValue)
        .accessibilityAddTraits(access == a ? .isSelected : [])
    }
}

/// A link as rows of a list section: its QR code with the address under it, "Copy link"
/// (a checkmark and a tap of the haptic engine) and "Share…" (the system share sheet). Each is its
/// own row, so one tap never reaches the other.
struct LinkBlock: View {
    let url: String
    let title: String
    let message: String
    var body: some View {
        QRRow(url: url)
        CopyRow(text: url, title: "Copy link")
        if let u = URL(string: url) {
            ShareLink(item: u, subject: Text(title), message: Text(message)) {
                Label("Share…", systemImage: "square.and.arrow.up")
            }
        }
    }
}

/// A QR code on white (scannable in dark mode too) and its text.
struct QRRow: View {
    let url: String
    var body: some View {
        VStack(spacing: 10) {
            QRCodeImage(text: url, size: 184, padding: 10, cornerRadius: 14, accessibilityLabel: "QR code of the link")
            Text(url).font(.footnote.monospaced()).foregroundStyle(.secondary)
                .textSelection(.enabled).multilineTextAlignment(.center).lineLimit(3)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 6)
    }
}

/// "Copy …" as a list row: copies at once, turns into a checkmark for two seconds.
struct CopyRow: View {
    let text: String
    var title = "Copy"
    /// Side by side with another button: as wide as it can be (the pair gets equal widths).
    var wide = false
    @State private var copied = false
    var body: some View {
        Button {
            guard !copied else { return }
            UIPasteboard.general.string = text
            copied = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { copied = false }
        } label: {
            Label(copied ? "Copied" : title, systemImage: copied ? "checkmark" : "doc.on.doc")
                .contentTransition(.symbolEffect(.replace))
                .frame(maxWidth: wide ? .infinity : nil, minHeight: wide ? 34 : nil)
        }
        .sensoryFeedback(.success, trigger: copied) { _, new in new }
        .accessibilityLabel(copied ? "Copied" : title)
    }
}

/// A group's hashtags in its Settings (CH-123; boards groups/settings-tags, -tags-typing): one
/// chip per tag with ✕, then "Add a tag" (Return, a comma or a space-less word adds it); no field
/// once there are ten.
struct GroupTagsEditor: View {
    @Binding var tags: [String]
    @Binding var typing: String
    @FocusState private var focused: Bool

    var body: some View {
        FlowRow(spacing: 8) {
            ForEach(tags, id: \.self) { t in
                HStack(spacing: 4) {
                    Text("#" + t).font(.subheadline).lineLimit(1)
                    Button { tags.removeAll { $0 == t } } label: {
                        Image(systemName: "xmark").font(.caption2.weight(.bold)).foregroundStyle(.secondary)
                            .frame(width: 24, height: 32).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Remove \(t)")
                    .accessibilityIdentifier("group-tag-remove-" + t)
                }
                .padding(.leading, 12).padding(.trailing, 4).frame(height: 32)
                .background(Color(.tertiarySystemFill), in: Capsule())
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("group-tag-" + t)
            }
            if tags.count < GroupTags.max {
                TextField("Add a tag", text: $typing).font(.body)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .submitLabel(.done)
                    .focused($focused)
                    .frame(minWidth: 110, maxWidth: 200).frame(height: 32)
                    .onSubmit { add(); focused = tags.count < GroupTags.max }
                    .onChange(of: typing) { _, v in if v.contains(",") || v.contains("\n") { add() } }
                    .accessibilityIdentifier("group-tag-add")
            }
        }
        .padding(.vertical, 2)
    }

    private func add() {
        let merged = GroupTags.clean(tags + GroupTags.typed(typing))
        typing = ""
        if merged != tags { tags = merged }
    }
}
