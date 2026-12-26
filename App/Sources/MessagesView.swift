import BelfryCore
import SwiftUI

// Messages: NIP-17 conversations and e-mail threads (one per subject), SPEC 10.

struct ConvRoute: Hashable { let conv: String }

struct MessagesView: View {
    @EnvironmentObject var model: AppModel
    @State private var newOne = false
    @State private var didLaunch = false
    @State private var how = false
    /// All · Agents (boards messages/filter-*, Messages v32; Xavier, 2026-12-07). A hashtag chip
    /// each comes later.
    @AppStorage private var filterKey: String
    @State private var noAgentsShot = false
    /// UI-113: the search, hidden until the list is pulled down.
    @State private var query = ""
    @State private var searching = false

    init() { _filterKey = AppStorage(wrappedValue: "all", AppModel.perAccount("messages-filter")) }

    private var agentsOnly: Bool { filterKey == "agents" }
    private var groupsOnly: Bool { filterKey == "groups" }
    @Environment(\.openChannel) private var openChannel

    /// A row of the list: a conversation, or a group I'm in.
    private enum Row: Identifiable {
        case thread(DmThread), group(Channel)
        var id: String { switch self { case .thread(let t): return "t:" + t.conv; case .group(let g): return "g:" + g.id } }
        var at: Int { switch self { case .thread(let t): return t.last.at; case .group(let g): return g.lastActivity } }
    }

    /// A conversation with agents only (the community's too, as the board shows Scout).
    private func withAgents(_ conv: String) -> Bool {
        guard !MailThreads.isMail(conv) else { return false }
        let others = MailThreads.peers(conv).filter { $0 != model.me }
        return !others.isEmpty && others.allSatisfy { model.derive.isAgent($0) }
    }

    var body: some View {
        let _ = model.version
        // Notes to myself is its own first row, always (one-shape.md; boards messages/notes-list)
        let all = model.dms?.threads() ?? []
        let notes = Notes.conv(model.me)
        let q = query.jsTrim()
        let found: Set<String> = q.isEmpty ? [] : (model.dms?.conversations(saying: q) ?? [])
        let everything = all.filter { $0.conv != notes && (q.isEmpty || found.contains($0.conv) || convName(model, $0.conv).localizedStandardContains(q)) }
        let threads = noAgentsShot ? [] : agentsOnly ? everything.filter { withAgents($0.conv) }
            : groupsOnly ? [] : filterKey == "direct" ? everything.filter { !withAgents($0.conv) } : everything
        let groups = (filterKey == "all" || groupsOnly ? model.myGroups : []).filter { q.isEmpty || $0.label.localizedStandardContains(q) }
        // the chip Groups: mine, then every other one I may see, with Join on the open ones
        let mineIds = Set(groups.map(\.id))
        let otherGroups = groupsOnly ? model.derive.groups().filter { $0.isPod && !mineIds.contains($0.id) && !model.derive.isArchived($0.id) && (q.isEmpty || $0.label.localizedStandardContains(q)) }
            .sorted { $0.lastActivity > $1.lastActivity } : []
        let rows = (threads.map(Row.thread) + groups.map(Row.group)).sorted { $0.at > $1.at }
        // my agents I have not written with yet: a row each, so the filter shows every one of mine
        let quiet = agentsOnly && !noAgentsShot ? model.derive.agentsOf(model.me).filter { a in !everything.contains { $0.conv == "n:" + a } }
            // the demo's agent is a channel's guest, not listed as mine: shown for the board's screenshot
            + (model.isDemo && model.launch.screen == "messagesagents" ? [Demo.signer("helper").pubkey] : []) : []
        let mayAdd = !model.derive.amGuest && !model.derive.isAgent(model.me)
        let reqs = model.outsideHere && !agentsOnly && !groupsOnly ? (model.dms?.requests() ?? []) : []
        List {
            if searching || !q.isEmpty {
                ListSearchField(text: $query, prompt: "Search messages", id: "messages-search")
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
            }
            filterChips
                .listRowSeparator(.hidden)
                .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 2, trailing: 16))
            // a device added without a prompt here: said on top until answered (sealed.md 5.2 step 2a)
            if !model.sealed.added.isEmpty {
                AddedSessionsBubble()
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 4, trailing: 16))
            }
            // format 3: the warnings that don't go away (§17.7) and twenty devices (§17.4)
            if model.sealed.enc3Fork || model.sealed.enc3Strange || model.sealed.enc3Full {
                Enc3Warning().listRowSeparator(.hidden).listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 4, trailing: 16))
            }
            // format 3: a device of mine added since this one: Share or Remove (encrypted/card)
            ForEach(model.sealed.enc3Added) { a in
                Enc3DeviceCard(added: a)
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
            }
            // this device is not allowed yet (whether or not anything arrived), or holds messages
            // it has no key for: the banner says how many wait. My devices not read yet and
            // messages kept meanwhile: "Checking your devices…". Never "No messages" under it.
            let st = model.sealed
            let locked = st.notAllowed || st.missingKeys || threads.contains(where: { model.lockedHere($0.conv) })
            let checking = !locked && st.checkingCount > 0
            if locked || checking {
                LockedHereBanner(waiting: locked ? st.waitingCount : st.checkingCount, checking: checking, asked: st.askedAt, devices: st.unlockers) { how = true }
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 4, trailing: 16))
            }
            // messages/outside-requests-row: first messages from people outside, on top (MSG-99)
            if !reqs.isEmpty {
                Button { navigate(OutsideRequestsScreen.route) } label: { OutsideRequestsRow(list: reqs).contentShape(Rectangle()) }
                    .buttonStyle(.plain)
            }
            if !model.me.isEmpty, !agentsOnly, !groupsOnly, q.isEmpty || found.contains(notes) || Notes.title.localizedStandardContains(q) {
                Button { navigate(notes) } label: { NotesRow(last: all.first { $0.conv == notes }?.last).contentShape(Rectangle()) }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("notes-row")
            }
            if agentsOnly {
                if threads.isEmpty && quiet.isEmpty {
                    NoAgentsYet(mayAdd: mayAdd).listRowSeparator(.hidden)
                }
            } else if groupsOnly {
                if groups.isEmpty && otherGroups.isEmpty {
                    Text("No groups yet.").font(.subheadline).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity).padding(.vertical, 24).listRowSeparator(.hidden)
                }
            } else if rows.isEmpty && !locked && !checking && model.sealed.added.isEmpty {
                Text(q.isEmpty ? "No other messages yet. Write to anyone in the town with the pen." : "Nothing found.")
                    .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity).padding(.vertical, 24)
                    .listRowSeparator(.hidden)
            }
            ForEach(rows) { r in
                // a row opens its conversation or its group; no chevron (the board has none)
                switch r {
                case .thread(let t):
                    Button { navigate(t.conv) } label: { ThreadRow(thread: t).contentShape(Rectangle()) }.buttonStyle(.plain)
                case .group(let g):
                    Button { openChannel(g.id, nil) } label: { PlaceLine(group: g, subtitle: model.derive.appGroupEvent(g.id).map { "in " + $0.title }).contentShape(Rectangle()) }.buttonStyle(.plain)
                        .accessibilityIdentifier("messages-group-" + g.id)
                }
            }
            if groupsOnly {
                ForEach(otherGroups) { g in GroupRow(group: g) }
            }
            if agentsOnly {
                ForEach(quiet, id: \.self) { a in
                    Button { navigate("n:" + a) } label: { QuietAgentRow(pubkey: a).contentShape(Rectangle()) }
                        .buttonStyle(.plain)
                }
                // with agents: Add an agent at the end of the list (who may: as on Me → Agents)
                if !(threads.isEmpty && quiet.isEmpty), mayAdd, model.derive.agentsOf(model.me).isEmpty || model.derive.isCommunityAdmin {
                    Button { hideKeyboard(); model.showAddAgent = true } label: { Label("Add an agent", systemImage: "plus") }
                        .accessibilityIdentifier("messages-add-agent")
                }
            }
            // format 3: where the earlier messages are, at the bottom with the oldest (encrypted/new-list)
            if !agentsOnly, !groupsOnly, model.sealed.format3, model.sealed.earlier > 0 {
                Enc3EarlierLine(list: true).listRowSeparator(.hidden)
            }
        }
        .listStyle(.plain)
        .pullForSearch($searching)
        .scrollDismissesKeyboard(.immediately)
        // large e-mails (kept on the file server) are fetched and opened when the list shows
        .task(id: threads.count) { await model.dms?.openLargeMails() }
        .navigationTitle("Messages")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await model.refresh() }
        .toolbar {
            // my address small under the title, a tap copies it (Xavier, 2026-11-23: "instead of
            // the message Your address: xxx just put the address in the header"; Home canvas v4)
            ToolbarItem(placement: .principal) {
                VStack(spacing: 0) {
                    Text("Messages").font(.headline)
                    if let a = model.dms?.myAddress, !a.isEmpty {
                        Button {
                            UIPasteboard.general.string = a
                            UINotificationFeedbackGenerator().notificationOccurred(.success)
                            model.showToast("Address copied")
                        } label: { Text(a).font(.caption2).foregroundStyle(.secondary).lineLimit(1) }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Your address: \(a). Copy.")
                            .accessibilityIdentifier("messages-address")
                    }
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                if groupsOnly {
                    Button { hideKeyboard(); model.pushRoute = .newGroup } label: { Image(systemName: "plus") }.accessibilityLabel("New group")
                } else {
                    Button { hideKeyboard(); newOne = true } label: { Image(systemName: "square.and.pencil") }.accessibilityLabel("New message")
                }
            }
        }
        .allChannelsItem()
        .sheet(isPresented: $newOne) { NewConversation() }
        .navigationDestination(isPresented: $how) { UnlockHowScreen() }
        .onDisappear { model.messagesOpen = false; if query.isEmpty { searching = false } }
        .onAppear {
            model.messagesOpen = true
            guard !didLaunch else { return }
            didLaunch = true
            let screen = model.launch.screen ?? ""
            // boards messages/filter-*
            if model.isDemo { filterKey = ["messagesagents", "messagesnoagent"].contains(screen) ? "agents" : "all" }
            if screen == "messagesnoagent" { noAgentsShot = true }
            if screen == "newmessage" || screen == "outsidenew" { newOne = true }
            // boards messages/outside-*: the requests, a request opened, the conversation
            if screen.hasPrefix("outside") { Task { @MainActor in await Demo.openOutside(screen, model: model, requests: { navigate(OutsideRequestsScreen.route) }, open: { navigate($0) }) } }
            if ["conversation", "mail", "maillock", "encmail", "encmaildevices", "sendstill", "sendnotyet", "sendwhy", "tickssheet", "dmfiles", "dmfilessending", "ogdm"].contains(screen) {
                // the demo's e-mail may still be on its way in: look a few times
                Task { @MainActor in
                    for _ in 0..<6 {
                        try? await Task.sleep(nanoseconds: 700_000_000)
                        let list = model.dms?.threads() ?? []
                        let wantsMail = ["mail", "maillock", "encmail", "encmaildevices"].contains(screen)
                        // the send screens: the conversation holding the demo's message not out yet (Ana's)
                        let sending = ["sendstill", "sendnotyet", "sendwhy"].contains(screen)
                        let pick = wantsMail ? list.first { MailThreads.isMail($0.conv) }
                            : sending ? list.first { t in (model.dms?.thread(t.conv) ?? []).contains { $0.pending == true } }
                            : list.first { !MailThreads.isMail($0.conv) }
                        if let pick { navigate(pick.conv); return }
                    }
                }
            }
            // boards messages/email-pictures: the e-mail with pictures
            if screen == "mailpictures" {
                Task { @MainActor in
                    for _ in 0..<8 {
                        try? await Task.sleep(nanoseconds: 700_000_000)
                        let pick = (model.dms?.threads() ?? []).first { t in (model.dms?.thread(t.conv) ?? []).contains { $0.subject == "Photos of the repair café" } }
                        if let pick { navigate(pick.conv); return }
                    }
                }
            }
            // boards messages/encryption-*: Lina's conversation, the group's, the three steps
            if screen == "encshared" || screen == "encsharedwhy" { DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { navigate("n:" + Demo.signer("dev").pubkey) } }
            // board one-shape/dm-thread: Ana's conversation holds the demo's thread
            // board messages/writing-dm: Ana writes in her conversation
            if screen == "typingdm" { DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { navigate("n:" + Demo.signer("ana").pubkey) } }
            if screen == "dmthread" { DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { navigate("n:" + Demo.signer("ana").pubkey) } }
            // boards one-shape/notes-empty, notes-unsealed
            // CH-103 boards messages/dm-todos-*: Lina's conversation, the group's, the agent's
            if screen == "agentlock" { DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { navigate("n:" + Demo.signer("helper").pubkey) } }
            if screen.hasPrefix("dmtodos") {
                // the demo's conversations and their to-dos may still be on their way in: look a few times
                Task { @MainActor in
                    let want: Set<String> = screen.hasPrefix("dmtodosgroup") ? [Demo.signer("lina").pubkey, Demo.signer("ben").pubkey]
                        : screen.hasPrefix("dmtodosagent") ? [Demo.signer("helper").pubkey] : [Demo.signer("lina").pubkey]
                    for _ in 0..<40 {
                        try? await Task.sleep(nanoseconds: 150_000_000)
                        let pick = (model.dms?.threads() ?? []).first { !MailThreads.isMail($0.conv) && Set(MailThreads.peers($0.conv).filter { $0 != model.me }) == want }?.conv
                        // and its people's names are in (else "Somebody")
                        if let pick, !model.convTodos(pick).isEmpty, want.allSatisfy({ !model.realName($0).isEmpty }) { navigate(pick); return }
                    }
                }
            }
            if ["notesempty", "notesunsealed"].contains(screen) { DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { navigate(Notes.conv(model.me)) } }
            if screen == "enclocked" { DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { navigate("n:" + Demo.signer("ana").pubkey) } }
            // format 3 (Encrypted canvas): Notes to myself, Lina's conversation
            if ["e3notes", "e3noteswho"].contains(screen) { DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { navigate(Notes.conv(model.me)) } }
            if ["e3who", "e3earlierthread", "e3asked"].contains(screen) { DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { navigate("n:" + Demo.signer("lina").pubkey) } }
            if ["encthread", "e2elock", "encdevices", "encdeviceswaiting", "encshare", "encwaiting", "encheld"].contains(screen) {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { navigate("n:" + Demo.signer("lina").pubkey) }
            }
            if screen == "encgroup" { DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { navigate(Demo.groupConv(me: model.me)) } }
            if ["enchow", "encfresh", "encfreshconfirm"].contains(screen) { DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { how = true } }
        }
    }

    @Environment(\.openConversation) private var navigate
}

private struct OpenConversationKey: EnvironmentKey {
    static let defaultValue: (String) -> Void = { _ in }
}

extension EnvironmentValues {
    var openConversation: (String) -> Void {
        get { self[OpenConversationKey.self] }
        set { self[OpenConversationKey.self] = newValue }
    }
}

/// "Notes to myself": the first row of Messages, pinned for good, never unread (boards
/// messages/notes-list). My own face with a small lock when the notes are sealed.
struct NotesRow: View {
    @EnvironmentObject var model: AppModel
    let last: Dm?

    var body: some View {
        let conv = Notes.conv(model.me)
        let sealed = model.notesLocked
        HStack(alignment: .top, spacing: 12) {
            Avatar(pubkey: model.me, size: 40)
                .overlay(alignment: .bottomTrailing) {
                    if sealed {
                        Image(systemName: "lock.fill").font(.system(size: 9, weight: .bold)).foregroundStyle(.secondary)
                            .frame(width: 18, height: 18)
                            .background(Color(.systemBackground), in: Circle())
                            .offset(x: 3, y: 3)
                            .accessibilityHidden(true)
                    }
                }
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Text(Notes.title).font(.body.weight(.semibold)).lineLimit(1)
                    Image(systemName: "pin.fill").font(.caption2).foregroundStyle(.secondary).accessibilityLabel("Pinned")
                    Spacer()
                    if let last { Text(Format.brief(last.at)).font(.caption).foregroundStyle(.secondary) }
                }
                // (never "Locked on this device" for Notes)
                Text(last.map { $0.kind == DmFiles.kind ? DmFiles.lastLine([$0.file].compactMap { $0 }) : $0.text } ?? Notes.emptyLine)
                    .font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

extension MessagesView {
    /// All · Direct · Groups · Agents (web Messages.tsx, panes version).
    var filterChips: some View {
        HStack(spacing: 8) {
            chip("All", "all")
            chip("Direct", "direct")
            chip("Groups", "groups")
            chip("Agents", "agents")
            Spacer(minLength: 0)
        }
    }

    private func chip(_ title: String, _ key: String) -> some View {
        FilterChip(title: title, on: filterKey == key, id: "messages-filter-" + key) { filterKey = key }
    }
}

/// Agents with none yet: what an agent is, and the way to add one (board messages/filter-agents-empty).
struct NoAgentsYet: View {
    @EnvironmentObject var model: AppModel
    let mayAdd: Bool
    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "sparkles").font(.system(size: 30)).foregroundStyle(.secondary).padding(.bottom, 2)
            Text("No agents yet").font(.headline)
            Text("An agent is an AI assistant, like Claude or ChatGPT, that joins \(model.config.name) as yours. It reads the channels you choose, answers you here, and can take notes or keep to-dos. Everyone sees it is your agent.")
                .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
            if mayAdd {
                Button { hideKeyboard(); model.showAddAgent = true } label: { Label("Add an agent", systemImage: "plus") }
                    .buttonStyle(.borderedProminent).tint(.primary).foregroundStyle(Color(.systemBackground))
                    .padding(.top, 4)
                    .accessibilityIdentifier("messages-add-agent")
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 12).padding(.vertical, 36)
    }
}

/// One of my agents I have not written with yet.
struct QuietAgentRow: View {
    @EnvironmentObject var model: AppModel
    let pubkey: String
    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Avatar(pubkey: pubkey, size: 40)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(model.name(pubkey)).font(.body.weight(.semibold)).lineLimit(1)
                    Chip(text: "Agent", icon: "sparkles")
                }
                Text("No messages yet").font(.subheadline).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }
}

struct ThreadRow: View {
    @EnvironmentObject var model: AppModel
    let thread: DmThread

    var body: some View {
        let mail = MailThreads.isMail(thread.conv)
        HStack(alignment: .top, spacing: 12) {
            if mail {
                // a face, not an envelope (board home/messages): their picture, else initials
                MailFace(address: MailThreads.address(thread.conv), name: mailName)
            } else if Outside.isOutside(thread.conv) {
                OutsideFace(pk: Outside.key(thread.conv), size: 40)
            } else {
                Avatar(pubkey: MailThreads.peers(thread.conv).first ?? "", size: 40)
            }
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text(title).font(.body.weight(.semibold)).lineLimit(1)
                    // a conversation with an agent carries the Agent chip (board messages/filter-all)
                    if !mail, let other = MailThreads.peers(thread.conv).first(where: { $0 != model.me }), MailThreads.peers(thread.conv).filter({ $0 != model.me }).count == 1, model.derive.isAgent(other) {
                        Chip(text: "Agent", icon: "sparkles")
                    }
                    // not allowed yet: every conversation and e-mail thread carries the lock (the lead, 2026-11-22)
                    if model.sealed.notAllowed, !model.lockedHere(thread.conv) {
                        Image(systemName: "lock.fill").font(.caption2).foregroundStyle(.secondary).accessibilityLabel("This device can't read new messages here yet")
                    }
                    Spacer(minLength: 0)
                }
                if model.lockedHere(thread.conv) {
                    HStack(spacing: 4) {
                        Image(systemName: "lock.fill").font(.caption)
                        Text("Locked on this device").font(.subheadline)
                    }
                    .foregroundStyle(.secondary)
                } else if !mail, !Notes.isNotes(thread.conv, me: model.me), !Outside.isOutside(thread.conv) {
                    // "writing…" in blue in place of the last message; observes TypingCenter live (board msgf_writing-list)
                    WritingRowSwitch(center: model.typing, place: Typing.place(conv: thread.conv),
                                     oneToOne: MailThreads.peers(thread.conv).filter({ $0 != model.me }).count == 1) {
                        Text(oneLine(mail)).font(.subheadline).foregroundStyle(thread.unread > 0 ? .primary : .secondary).lineLimit(1)
                    }
                } else {
                    // one line: an e-mail thread's subject, else the last message
                    Text(oneLine(mail)).font(.subheadline).foregroundStyle(thread.unread > 0 ? .primary : .secondary).lineLimit(1)
                }
            }
            // UI-104 (Xavier, 22 Dec; board home/messages): the times in one column at the right, with
            // or without something new; the number of new messages below the time (it was a dot)
            VStack(alignment: .trailing, spacing: 4) {
                Text(Format.brief(thread.last.at)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    .accessibilityIdentifier("thread-time")
                if thread.unread > 0 { CountBadge(n: thread.unread).accessibilityIdentifier("thread-count") }
            }
            .padding(.top, 2)
            .fixedSize()
        }
        .accessibilityElement(children: .combine)
    }

    var title: String { convName(model, thread.conv) }

    /// The correspondent's name as their mail gave it (for the initials), when one did.
    private var mailName: String? {
        (model.dms?.thread(thread.conv) ?? []).last { !$0.mine && $0.fromName != nil }?.fromName
    }

    /// The row's one line: an e-mail thread's subject, else the last message ("You: " for mine).
    private func oneLine(_ mail: Bool) -> String {
        if mail, let subject = model.dms?.threadName(thread.conv), !subject.isEmpty { return subject }
        let first = lastLine(mail).split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        return (thread.last.mine ? "You: " : "") + first
    }

    /// "Picture", "3 pictures", "File: Garden plan 2027.pdf", "Audio recording · 0:42"; else the text.
    private func lastLine(_ mail: Bool) -> String {
        let last = thread.last
        if mail { return last.text }
        if let g = last.group, last.kind == DmFiles.kind || last.kind == 14 {
            let files = (model.dms?.thread(thread.conv) ?? []).filter { $0.group == g && $0.from == last.from }.compactMap(\.file)
            if last.kind == 14 { return model.derive.plainLine(last.text) }
            return DmFiles.lastLine(files)
        }
        return last.kind == DmFiles.kind ? last.text : model.derive.plainLine(last.text)
    }
}

@MainActor func convName(_ model: AppModel, _ conv: String) -> String {
    if MailThreads.isMail(conv) {
        let a = MailThreads.address(conv)
        return model.mailSenderName(for: a) ?? a
    }
    if Notes.isNotes(conv, me: model.me) { return Notes.title }
    if Outside.isOutside(conv) { return model.outsideName(Outside.key(conv)) }
    return MailThreads.peers(conv).map(model.name).joined(separator: ", ")
}

struct ConversationView: View {
    @EnvironmentObject var model: AppModel
    /// The conversation opened; a new e-mail moves to its thread once sent (`moved`).
    private let opened: String
    /// A new e-mail's thread (address + subject), from its first send on: the screen shows it.
    @State private var moved: String?
    var conv: String { moved ?? opened }
    init(conv: String) { opened = conv }
    @State private var subject = ""
    @State private var error: String?
    @State private var sending = 0
    /// The Encryption screen, pushed by the lock and by a device line.
    @State private var encryption = false
    /// The end-to-end lock sheet (MSG-104: it opens first; its last row pushes `encryption`'s screen).
    /// The amber line's sheet: share history with someone's new device.
    @State private var sharing: DeviceNotice?
    @State private var how = false
    /// A message's thread (one shape: Reply starts it), pushed.
    @State private var threadOf: DmThreadRoute?
    /// The menu pulled down from the bar; a to-do pushed; New to-do, Assign to.
    @State private var pull: PullLevel = .closed
    /// A screen of the menu, pushed.
    @State private var place: ConvPlace?
    @State private var todoOpen: ConvTodoRoute?
    /// The runs of to-do steps opened here (CH-85); they fold again when the conversation is left.
    @State private var openRuns = Set<String>()
    @State private var addingTodo = false
    @State private var addingFor = ""

    /// Messages and device lines, in the order they happened.
    private enum Row: Identifiable {
        case dm(Dm), files([Dm]), notice(DeviceNotice), todo(TodoTask)
        /// CH-103: a to-do made (its line and card), any other step as one quiet line
        case made(ConvTodos.Step, TodoTask), steps([ConvTodos.Step], now: Bool)
        var id: String {
            switch self {
            case .dm(let d): return d.rid
            case .files(let f): return "files:" + (f.first?.rid ?? "")
            case .notice(let n): return "notice:" + n.id
            case .todo(let t): return "todo:" + t.id
            case .made(let s, _): return "made:" + s.id
            case .steps(let s, _): return "steps:" + (s.first?.id ?? "")
            }
        }
        var at: Int {
            switch self {
            case .dm(let d): return d.at
            case .files(let f): return f.first?.at ?? 0
            case .notice(let n): return n.at
            case .todo(let t): return t.madeAt
            case .made(let s, _): return s.at
            case .steps(let s, _): return s.first?.at ?? 0
            }
        }
    }

    private func focus(_ list: [Dm], _ main: [Dm], _ sealed: SealedConv?, threads: Bool, _ proxy: ScrollViewProxy) async {
        guard let id = model.dmFocus, let m = list.first(where: { $0.rid == id }) else { return }
        try? await Task.sleep(nanoseconds: 700_000_000)
        guard !Task.isCancelled else { return }
        if threads, let root = m.root, root != id, list.contains(where: { $0.rid == root }) {
            threadOf = DmThreadRoute(conv: conv, root: root)
        } else {
            let row = rows(main, sealed).first { (r: Row) -> Bool in
                switch r {
                case .dm(let d): return d.rid == id
                case .files(let f): return f.contains { $0.rid == id }
                default: return false
                }
            }
            if let row { withAnimation { proxy.scrollTo(row.id, anchor: .center) } }
        }
        model.dmFocus = nil
    }

    /// An empty conversation's line: a promise only when it holds.
    static func emptyLine(_ r: BelfryConfig.Reads) -> String {
        switch r {
        case .theyAlone: return "No messages yet. Only you two can read them."
        case .belfry: return "No messages yet. Your belfry can read what is written here."
        case .unknown: return "No messages yet."
        }
    }

    /// The first message of each block of shared history (a block = one sharer's run of messages).
    static func blockStarts(_ list: [Dm]) -> Set<String> {
        var out = Set<String>()
        var last: String?
        for d in list {
            if let by = d.sharedBy, by != last { out.insert(d.rid) }
            last = d.sharedBy
        }
        return out
    }

    /// Files sent together are one row (vectors/dm-files.json "bubbles"), their caption the next.
    private func rows(_ list: [Dm], _ sealed: SealedConv?) -> [Row] {
        var out = [Row]()
        for b in DmBlocks.of(list) {
            if !b.files.isEmpty { out.append(.files(b.files)) }
            if let c = b.caption { out.append(.dm(c)) }
        }
        // Notes to myself: my personal to-dos as cards at their 2100's time (CH-102)
        let todos = Notes.isNotes(conv, me: model.me) ? model.personalTodos : []
        let notices = sealed?.notices ?? []
        let steps = convStepRows()
        guard !notices.isEmpty || !todos.isEmpty || !steps.isEmpty else { return out }
        let all = (out + notices.map { Row.notice($0) } + todos.map { Row.todo($0) } + steps).sorted { $0.at < $1.at }
        // from four similar steps in a row, with nothing between them, one line (CH-85); NOW stays by itself
        func one(_ r: Row) -> ConvTodos.Step? { if case .steps(let s, now: false) = r { return s.first }; return nil }
        return ConvTodos.runs(all, step: one).map { $0.count == 1 ? $0[0] : .steps($0.compactMap(one), now: false) }
    }

    /// CH-103: a card where each to-do was made, a quiet line per step; `rows` folds them from
    /// four on (CH-85). An agent's claim of a to-do it is still on says NOW.
    private func convStepRows() -> [Row] {
        guard model.convTodosOffered(conv) else { return [] }
        let todos = Dictionary(model.convTodos(conv).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let agent = model.convAgent(conv)
        var out = [Row]()
        let all = model.convSteps(conv)
        let madeAt = Dictionary(all.filter { $0.verb == "made" }.map { ($0.task, $0) }, uniquingKeysWith: { a, _ in a })
        for s in all {
            if s.verb == "made" {
                if let t = todos[s.task] { out.append(.made(s, t)) }
                continue
            }
            if s.verb == "working" || s.verb == "idle" { continue }
            // given by its maker as it was made (or to themselves): the card already says who is on it
            if s.verb == "assign", s.to == s.who || madeAt[s.task].map({ $0.who == s.who && s.at - $0.at < 60 }) == true { continue }
            // taken by its maker as it was made: the card says "on it"
            if s.verb == "claim", madeAt[s.task].map({ $0.who == s.who && s.at - $0.at < 120 }) == true { continue }
            let t = todos[s.task]
            let now = agent != nil && s.who == agent && s.verb == "claim" && t?.done == false && t?.assignee == agent
            out.append(.steps([s], now: now))
        }
        return out
    }

    var body: some View {
        let _ = model.version
        // a device nobody allowed yet reads no sealed message, old or new: what was written before
        // the conversation was sealed, then the amber block; no composer
        // (Notes is never "locked": on a device that is not added yet, what it wrote is kept and
        // shown as waiting, and it can go on writing; Xavier, 2026-11-23)
        let locked = model.lockedHere(conv) && !Notes.isNotes(conv, me: model.me)
        let since = model.sealedConv(conv)?.since
        // (my own messages held while locked stay, with the locked line's words: never sent, never lost)
        let list = (model.dms?.thread(conv) ?? []).filter { d in !locked || (d.mine && d.pending == true) || since.map { d.at < $0 } ?? false }
        let mail = MailThreads.isMail(conv)
        // a sealed conversation has the lock by its name; one that is not sealed has none
        let sealed = model.sealedConv(conv)
        let firstShared = ConversationView.blockStarts(list)
        // replies sit under their root (one-shape.md §3); one whose root isn't here shows in line
        let split = DmThreads.split(list)
        // an outside conversation (docs/outside-messages.md): text only, no threads, no typing
        let outside = Outside.isOutside(conv)
        let canThread = !mail && !locked && !outside
        let notes = Notes.isNotes(conv, me: model.me)
        ScrollViewReader { proxy in
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 10) {
                // Notes: one fixed first line, sealed or not (boards one-shape/notes-empty, notes-unsealed)
                // format 3: the first line is the header's subline (encrypted/notes-self); the line
                // for earlier messages tops the history (encrypted/new-thread)
                if model.sealed.format3, model.sealed.earlier > 0 { Enc3EarlierLine() }
                if notes, !locked, !model.sealed.format3 {
                    Label(model.notesLocked ? Notes.sealedLine : Notes.plainLine, systemImage: model.notesLocked ? "lock.fill" : "person.crop.circle")
                        .font(.footnote).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.vertical, 8)
                        .accessibilityIdentifier("notes-line")
                    // this device is not among my devices yet: said plainly, nothing is locked away
                    if model.sealed.notAllowed {
                        Text("This device isn’t added to your devices yet. What you write here is kept on this phone and joins your notes as soon as it is. " + LockedHereBanner.openLine(model.sealed.unlockers))
                            .font(.footnote).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .accessibilityIdentifier("notes-waiting")
                    }
                    if list.isEmpty, model.personalTodos.isEmpty {
                        Text(Notes.emptyHint).font(.footnote).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .center)
                            .accessibilityIdentifier("notes-hint")
                    }
                } else if notes, list.isEmpty, model.personalTodos.isEmpty {
                    // format 3: the header says who can read them (encrypted/notes-self)
                    Text(Notes.emptyHint).font(.footnote).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .accessibilityIdentifier("notes-hint")
                } else if list.isEmpty, !locked {
                    Text(mail ? "A new e-mail to \(MailThreads.address(conv)): its subject names the thread. It goes out from \(model.dms?.myAddress ?? "your address here"); answers land in the thread."
                         : outside ? "No messages yet. They travel through your belfry." : ConversationView.emptyLine(model.reads(conv)))
                        .font(.callout).foregroundStyle(.secondary).padding()
                }
                // format 3: where the messages from before encryption end (encrypted/not-before)
                let firstEnc: String? = model.sealed.format3 ? since.flatMap { s in split.main.contains { $0.at < s } ? split.main.first { $0.at >= s }?.rid : nil } : nil
                let rowList = rows(split.main, locked ? nil : sealed)
                // MSG-107: the date line between days, as in a channel (Notes and threads too)
                let dayStarts = DayStarts.of(rowList.map { ($0.id, $0.at) })
                ForEach(rowList) { r in
                    if dayStarts.contains(r.id) { DaySeparator(at: r.at) }
                    row(r, firstEnc: firstEnc, firstShared: firstShared, canThread: canThread, replies: split.replies)
                }
                if locked { LockedThreadBlock(since: since, showHow: { how = true }, devices: model.sealed.unlockers) }
                // iOS Messages-style incoming bubble where the next message will appear (canvas msgf_writing-dm)
                if !mail, !notes, !locked, !outside {
                    TypingBubble(center: model.typing, place: Typing.place(conv: conv),
                                 faces: MailThreads.peers(conv).filter({ $0 != model.me }).count > 1) { active in
                        if active { DispatchQueue.main.async { withAnimation(.snappy) { proxy.scrollTo("conv-end", anchor: .bottom) } } }
                    }
                }
            }
            .padding()
            // the end, outside the lazy stack: what arrives after the screen opened (files, my
            // own send) still ends the conversation above the composer
            Color.clear.frame(height: 1).id("conv-end")
        }
        .defaultScrollAnchor(.bottom)
        .onChange(of: list.count) { _, _ in DispatchQueue.main.async { withAnimation(.snappy) { proxy.scrollTo("conv-end", anchor: .bottom) } } }
        .onAppear { DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { proxy.scrollTo("conv-end", anchor: .bottom) } }
        // a link to one of its messages: its thread, or the message (after the first scroll to the end)
        .task(id: model.dmFocus) { await focus(list, split.main, locked ? nil : sealed, threads: canThread, proxy) }
        }
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle(mail && !MailThreads.isNewMail(conv) ? (model.dms?.threadName(conv) ?? "") : convName(model, conv))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            bar(mail: mail, notes: notes, outside: outside, sealed: sealed)
        }
        .navigationDestination(item: $threadOf) { r in DmThreadView(conv: r.conv, root: r.root) }
        .navigationDestination(item: $todoOpen) { r in ConvTodoScreen(conv: conv, task: r.id) }
        .overlay(alignment: .top) {
            if hasMenu {
                PullPanel(level: $pull) { _, close in
                    // the menu stays open under the screen it pushed; back shows it again (UI-99)
                    ConvMenuList(conv: conv, close: close) { p in hideKeyboard(); place = p }
                }
            }
        }
        .navigationDestination(item: $place) { p in ConvPlaceScreen(conv: conv, place: p) }
        .sheet(isPresented: $addingTodo) { NewConvTodoSheet(conv: conv, preset: addingFor) }
        .alert("Not saved", isPresented: Binding(get: { model.personalError != nil && !Notes.isNotes(conv, me: model.me) }, set: { if !$0 { model.personalError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(model.personalError ?? "") }
        .task {
            // CH-103 screenshots: pulled, New to-do, Assign to
            let screen = model.launch.screen ?? ""
            guard screen.hasPrefix("dmtodos") else { return }
            try? await Task.sleep(nanoseconds: 900_000_000)
            if screen.hasSuffix("pulled") || screen == "dmtodosgroupfilter" { place = .todos }
            if screen.hasSuffix("add") { addingTodo = true }
            if screen == "dmtodosassign" { place = .todos }
        }
        .navigationDestination(isPresented: $encryption) { EncryptionScreen(conv: conv) }
        .navigationDestination(isPresented: $how) { UnlockHowScreen() }
        .sheet(item: $sharing) { n in ShareHistorySheet(conv: conv, notice: n) }
        .task {
            // screenshots (boards messages/encryption-*)
            let screen = model.launch.screen ?? ""
            // a send that was refused (board messages/encryption-held): the text kept, the grey line
            if screen == "encheld" { model.composerRestore["d:" + conv] = "I'll bring the ladder at 8:30."; error = DirectMessages.cantCheck }
            // one shape (board one-shape/dm-thread): the first message with replies, its thread
            if screen == "dmthread" {
                try? await Task.sleep(nanoseconds: 700_000_000)
                if let r = DmThreads.split(model.dms?.thread(conv) ?? []).replies.keys.sorted().first { threadOf = DmThreadRoute(conv: conv, root: r) }
                return
            }
            if screen == "e2elock" { try? await Task.sleep(nanoseconds: 900_000_000); place = .who; return }
            guard ["encdevices", "encdeviceswaiting", "encgroup", "encmaildevices", "encshare", "e3noteswho", "e3who"].contains(screen) else { return }
            try? await Task.sleep(nanoseconds: 700_000_000) // after the push: the picture is taken 6 s after launch
            if screen == "encshare" { sharing = sealed?.notices.first { $0.what == .locked } } else { encryption = true }
        }
        .onAppear { model.markConversationRead(conv); model.visibleConversation = conv }
        // a sealed conversation opened: its people's device lists as the relay has them now
        // Notes on an account that can seal and has no lock yet: the first-device path runs now
        .task { if notes, sealed == nil, let se = model.sealedEngine, se.mayStart { await se.maintain(); model.refreshSealed() } }
        .task { if sealed != nil, let se = model.sealedEngine { await se.refresh(MailThreads.peers(conv)); model.refreshSealed() } }
        .onDisappear { if model.visibleConversation == conv { model.visibleConversation = nil } }
        .onChange(of: list.count) { _, _ in model.markConversationRead(conv) }
        .bottomBar {
            foot(locked: locked, sealed: sealed, mail: mail, notes: notes, outside: outside)
        }
    }

    /// One row of the conversation (out of `body`: one long body was more than Xcode 26 could
    /// type-check in time, 2026-12-22; nothing here changes what is shown).
    @ViewBuilder private func row(_ r: Row, firstEnc: String?, firstShared: Set<String>, canThread: Bool, replies allReplies: [String: [Dm]]) -> some View {
        switch r {
        case .dm(let d):
            if d.rid == firstEnc {
                Label("Messages after this are encrypted. Earlier ones are not.", systemImage: "lock.fill")
                    .font(.footnote).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .center).padding(.vertical, 6)
                    .accessibilityIdentifier("enc3-not-before")
            }
            if let by = d.sharedBy {
                // shared history: one line per block, the block marked by a rule on its left
                if firstShared.contains(d.rid) { SharedByLine(by: by) }
                Bubble(dm: d)
                    .padding(.leading, 10)
                    .overlay(alignment: .leading) { Rectangle().fill(Color.secondary.opacity(0.35)).frame(width: 2) }
            } else {
                Bubble(dm: d, reply: canThread ? ({ openThread(d) } as () -> Void) : nil)
                if let replies = allReplies[d.rid], !replies.isEmpty {
                    RepliesLine(dm: d, replies: replies) { openThread(d) }
                }
            }
        case .files(let f):
            DmFilesBlock(files: f)
        case .todo(let t):
            PersonalTodoCard(t: t)
        case .made(let s, let t):
            ConvTodoStepLine(conv: conv, steps: [s]) { todoOpen = ConvTodoRoute(id: t.id) }
            ConvTodoCard(conv: conv, t: t) { hideKeyboard(); todoOpen = ConvTodoRoute(id: t.id) }
        case .steps(let st, let now):
            if st.count > 1 {
                ConvTodoRunLine(steps: st, isOpen: openRuns.contains(st[0].id)) {
                    withAnimation(.snappy(duration: 0.2)) { if openRuns.remove(st[0].id) == nil { openRuns.insert(st[0].id) } }
                }
                if openRuns.contains(st[0].id) {
                    ForEach(st) { s in ConvTodoStepLine(conv: conv, steps: [s]) { hideKeyboard(); todoOpen = ConvTodoRoute(id: s.task) } }
                }
            } else {
                ConvTodoStepLine(conv: conv, steps: st, now: now) { hideKeyboard(); todoOpen = ConvTodoRoute(id: st[0].task) }
            }
        case .notice(let n):
            // the amber line opens the sheet; every other line the Encryption screen
            // one to one: nothing about the other person's devices (Xavier, 2026-12-07:
            // "That's the problem of the other person. Not yours."); a group keeps its lines
            if n.who == model.me || MailThreads.peers(conv).filter({ $0 != model.me }).count > 1 {
                DeviceNoticeLine(notice: n) { hideKeyboard(); if n.what == .locked { sharing = n } else { encryption = true } }
            }
        }
    }

    /// The navigation bar's middle: who this is, the lock, the to-dos (out of `body`, as `row`).
    /// What the bar's middle shows; nil: the plain title.
    private enum BarKind { case outside, person(String), groupTodos, notes3, title }

    /// A lock stands by the name: the conversation is encrypted, this device is not allowed yet, or
    /// the belfry reads it (always said, encrypted here or not).
    private func showsLock(_ sealed: SealedConv?) -> Bool {
        if case .belfry = model.reads(conv) { return true }
        return sealed != nil || model.sealed.notAllowed
    }

    /// Which one (plain code: the same chain written as one toolbar builder could not be
    /// type-checked in reasonable time, Xcode 26.6 and 27; 2026-12-23).
    private func barKind(mail: Bool, notes: Bool, outside: Bool, sealed: SealedConv?) -> BarKind? {
        // someone outside: face, name, the through-the-belfry lock next to it (MSG-103)
        if outside { return .outside }
        let peers = MailThreads.peers(conv)
        if !mail, !notes, peers.count == 1, let peer = peers.first, isHex64(peer) { return .person(peer) }
        // CH-103: a group's names, the lock, then the to-dos on the same line (board dm-todos-group)
        if !mail, !notes, model.convTodosOffered(conv), !model.convTodos(conv).isEmpty { return .groupTodos }
        // format 3: "Encrypted for your N devices" under the name; a tap: Who can read this
        if notes, model.sealed.format3 { return .notes3 }
        // a group, an e-mail thread: its title with the lock (always while this device is not allowed);
        // an e-mail thread names the address its replies go to under the subject (Xavier,
        // 2026-12-01: replies went to the thread's Gmail address and nothing said so)
        let mailThread = mail && !MailThreads.isNewMail(conv)
        if showsLock(sealed) || (notes && model.notesLocked) || mailThread || !mail { return .title }
        return nil
    }

    @ToolbarContentBuilder private func bar(mail: Bool, notes: Bool, outside: Bool, sealed: SealedConv?) -> some ToolbarContent {
        if let kind = barKind(mail: mail, notes: notes, outside: outside, sealed: sealed) {
            ToolbarItem(placement: .principal) { barMiddle(kind, mail: mail, notes: notes, sealed: sealed) }
        }
    }

    @ViewBuilder private func barMiddle(_ kind: BarKind, mail: Bool, notes: Bool, sealed: SealedConv?) -> some View {
        switch kind {
        case .outside: OutsideHeader(conv: conv)
        case .person(let peer): barPerson(peer, sealed)
        case .groupTodos: barGroupTodos(sealed)
        case .notes3: Enc3NotesHeader { togglePull() }
        case .title: barTitle(mail: mail, notes: notes, sealed: sealed)
        }
    }

    /// One other person: the face and the name push the profile, the lock, the to-dos, "writing…".
    @ViewBuilder private func barPerson(_ peer: String, _ sealed: SealedConv?) -> some View {
        // the face and the name push the profile; the small lock by the name of a sealed
        // conversation pushes the Encryption screen (board messages/encryption-thread)
        VStack(spacing: 1) {
            // avatar stays visible; "writing…" in blue sits under the name (canvas msgf_writing-dm)
            WritingGate(center: model.typing, place: Typing.place(conv: conv)) { writing in
                HStack(spacing: 6) {
                    // the whole bar opens the menu; the profile is its last row
                    Button { togglePull() } label: { Avatar(pubkey: peer, size: 28) }
                        .buttonStyle(.plain)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 0) {
                        HStack(spacing: 0) {
                            Button { togglePull() } label: {
                                Text(convName(model, conv)).font(.subheadline.weight(.semibold)).foregroundStyle(.primary).lineLimit(1)
                            }
                            .buttonStyle(.plain)
                            .accessibilityHint("Opens the menu")
                            .accessibilityIdentifier("dm-header")
                            if showsLock(sealed) { ConvLock(conv: conv) { hideKeyboard(); place = .who }.frame(width: 18, height: 16) }
                            menuCaret.padding(.leading, 4)
                        }
                        if writing {
                            Text("writing…").font(.caption2.weight(.medium)).foregroundStyle(.blue).accessibilityIdentifier("writing-header")
                        }
                    }
                }
            }
        }
    }

    /// ⌄, with the open to-dos before it when there are any.
    @ViewBuilder private var menuCaret: some View {
        Button { togglePull() } label: {
            if model.convTodosOffered(conv), model.convTodoCount(conv) != nil, !model.convTodos(conv).isEmpty { ConvTodoHeaderLine(conv: conv) }
            else { Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold)).foregroundStyle(.secondary).frame(width: 20, height: 18).contentShape(Rectangle()) }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Menu")
        .accessibilityIdentifier("conv-menu")
    }

    /// A group with to-dos: faces, names, the lock, the to-dos.
    @ViewBuilder private func barGroupTodos(_ sealed: SealedConv?) -> some View {
        HStack(spacing: 6) {
            // the others' faces, each with its open to-dos (Xavier, 16 Dec; board dm-todos-group)
            ConvTodoFaces(conv: conv)
            // the names, the lock, then the to-dos on one line (Xavier, 17 Dec)
            HStack(spacing: 0) {
                Text(convName(model, conv)).font(.subheadline.weight(.semibold)).lineLimit(1)
                    .contentShape(Rectangle()).onTapGesture { togglePull() }
                    .accessibilityAddTraits(.isButton).accessibilityIdentifier("dm-header")
                if showsLock(sealed) { ConvLock(conv: conv) { hideKeyboard(); place = .who }.frame(width: 18, height: 16) }
                menuCaret.padding(.leading, 4).fixedSize()
            }
        }
    }

    /// A sealed group, Notes, an e-mail thread: the title with its lock, the address under it.
    @ViewBuilder private func barTitle(mail: Bool, notes: Bool, sealed: SealedConv?) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                Text(mail && !MailThreads.isNewMail(conv) ? (model.dms?.threadName(conv) ?? "") : convName(model, conv))
                    .font(.headline).lineLimit(1)
                    .contentShape(Rectangle()).onTapGesture { if hasMenu { togglePull() } }
                if mail, !MailThreads.isNewMail(conv), !model.sealed.notAllowed {
                    // MSG-103: an e-mail thread carries the through-the-belfry lock, never the end-to-end one
                    BelfryLockButton(kind: .mail(name: convName(model, conv), address: MailThreads.address(conv), team: false), size: 12,
                                     openAtStart: model.launch.screen == "maillock")
                } else if showsLock(sealed) || (notes && model.notesLocked) {
                    ConvLock(conv: conv) { hideKeyboard(); place = .who }.frame(width: 24, height: mail ? 22 : 30)
                }
                if hasMenu { menuCaret }
            }
            if mail, !MailThreads.isNewMail(conv), !MailThreads.address(conv).isEmpty {
                Text(MailThreads.address(conv)).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    .accessibilityIdentifier("mail-thread-address")
            } else if !mail, !notes {
                WritingSwitch(center: model.typing, place: Typing.place(conv: conv)) { EmptyView() }
            }
        }
    }

    /// The foot: a line when nothing can be written here, else the one composer (out of `body`, as `row`).
    @ViewBuilder private func foot(locked: Bool, sealed: SealedConv?, mail: Bool, notes: Bool, outside: Bool) -> some View {
        if outside && !model.outsideHere {
            Text("Messages to people outside are off on this belfry.")
                .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                .frame(maxWidth: .infinity).padding(.horizontal, 16).padding(.vertical, 14)
                .composerBackground(compact: false)
        } else if outside, model.dms?.isRequest(conv) == true {
            OutsideRequestBar(conv: conv).composerBackground(compact: false)
        } else if locked || (sealed != nil && model.sealed.waitingForKey) {
            // not allowed yet: a plain grey line. Allowed, the key not here yet: the same line
            // with a small spinner (board messages/encryption-waiting); it clears by itself
            VStack(spacing: 4) {
                HStack(spacing: 8) {
                    if !locked { ProgressView().controlSize(.small) }
                    Text(locked ? "You can write here once this device is added." : LockedHereBanner.addedLine(model.sealed.addedAt))
                        .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                }
                // after a day without an answer (the way out, starting fresh, is not built yet)
                if !locked, model.sealed.waitingLong {
                    Text("None of your other devices has answered.").font(.footnote).foregroundStyle(.secondary)
                }
            }
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 16).padding(.vertical, 14)
                .composerBackground(compact: false)
        } else {
            // the one composer (UI-84): what this conversation's wire can carry (the lead, 2026-12-14)
            let rich = !mail && !outside
            Composer(group: "", placeholder: mail ? (MailThreads.isNewMail(conv) ? "Write an e-mail" : "Reply by e-mail") : notes ? "Note to myself" : "Message",
                     draftKey: "d:" + conv, typing: rich, files: rich, mentions: rich, channels: rich,
                     mentionable: MailThreads.peers(conv),
                     plusMenu: rich ? AnyView(DmAddMenu(conv: conv, error: $error,
                                                        onTodo: model.convTodosOffered(conv) ? { addingFor = ""; addingTodo = true } : nil)) : nil,
                     preview: rich ? .encrypted(conv: conv) : .off,
                     typingPlace: rich ? Typing.place(conv: conv) : nil,
                     fieldId: "dm-field",
                     above: AnyView(composerAbove)) { t, files, _ in send(t, files) }
        }
    }

    /// A conversation between people or with my own notes has the menu; an e-mail thread and
    /// someone outside don't.
    private var hasMenu: Bool { !MailThreads.isMail(conv) && !Outside.isOutside(conv) }

    private func togglePull() {
        if pull == .closed { hideKeyboard() }
        withAnimation(.snappy(duration: 0.28)) { pull = pull == .closed ? .full : .closed }
    }

    private func openThread(_ d: Dm) {
        hideKeyboard()
        threadOf = DmThreadRoute(conv: conv, root: d.rid)
    }

    /// Over the composer: a refusal (grey) or a failure (red); a new e-mail's subject.
    @ViewBuilder private var composerAbove: some View {
        if let error { Text(error).font(.caption).foregroundStyle([DirectMessages.cantCheck, Sealed.tooLong, Notes.notYet].contains(error) ? Color.secondary : Color.red).multilineTextAlignment(.center) }
        if MailThreads.isNewMail(conv) {
            TextField("Subject", text: $subject).font(.body)
                .padding(.horizontal, 14).frame(minHeight: 38)
                .composerField()
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// TEXT and FILES from the composer: an e-mail, an outside answer, files (encrypted, kind 15) or a message.
    func send(_ text: String, _ attached: [Attachment]) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let files = OutgoingFile.from(attached)
        guard (!t.isEmpty || !files.isEmpty), let dms = model.dms else { return }
        let key = "d:" + conv
        if MailThreads.isNewMail(conv), subject.trimmingCharacters(in: .whitespaces).isEmpty {
            error = "Give it a subject: it names the thread."
            model.putBack(t, key, model.fieldOwner)
            return
        }
        error = nil
        sending += 1
        let preview = model.takePreview(conv)
        // a new e-mail lives in the thread its subject names (Xavier, 2026-12-08: after Send the
        // subject stayed and the e-mail wasn't there): the screen moves to it at once
        let fresh = MailThreads.isNewMail(conv)
        let at = conv
        if fresh {
            let s = subject.trimmingCharacters(in: .whitespaces)
            moved = MailThreads.thread(address: MailThreads.address(conv), subject: s.isEmpty ? "(no subject)" : s)
        }
        let owner = model.fieldOwner
        Task {
            do {
                if MailThreads.isMail(at) {
                    let target = try await dms.sendMail(t, in: at, subject: subject, fromName: model.realName(model.me))
                    if fresh { moved = target; subject = "" }
                } else if Outside.isOutside(at) {
                    try await dms.sendOutside(t, in: at)
                } else if !files.isEmpty {
                    if let big = files.first(where: { $0.data.count > (model.derive.amGuest ? DmFiles.guestMaxBytes : DmFiles.maxBytes) }) {
                        _ = big; throw BelfryError.invalid(DmFiles.tooLarge(guest: model.derive.amGuest))
                    }
                    try await dms.sendFiles(files, caption: t.isEmpty ? nil : t, in: at, guest: model.derive.amGuest)
                } else {
                    try await dms.send(t, in: at, preview: preview)
                }
            } catch {
                // refused before it was kept (no address, no bridge): back on the new e-mail, text kept
                if fresh { moved = nil }
                model.putBack(t, "d:" + at, owner)
                self.error = (error as? BelfryError)?.errorDescription ?? "Not sent. Try again."
            }
        }
    }
}

struct Bubble: View {
    @EnvironmentObject var model: AppModel
    let dm: Dm
    /// Reply (one shape): opens the message's thread. Nil where there is no thread (e-mail).
    var reply: (() -> Void)? = nil
    @State private var moreEmoji = false

    /// A direct message that went out or came in (never an e-mail, never one still sending).
    private var canReact: Bool { dm.kind == 14 && dm.pending != true && dm.failed == nil && !model.guestReading && !Outside.isOutside(dm.conv) }

    private func react(_ emoji: String) {
        EmojiUsage.used(emoji)
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        Task { try? await model.dms?.react(emoji, on: dm) }
    }

    var body: some View {
        let report = model.dms?.report(dm.emailId)
        VStack(alignment: dm.mine ? .trailing : .leading, spacing: 4) {
            if !dm.mine, dm.kind == 1301 {
                HStack(spacing: 4) {
                    Text(dm.fromName ?? dm.from).font(.caption.weight(.semibold))
                    if dm.verified == true { Image(systemName: "checkmark.seal.fill").font(.caption2).foregroundStyle(.green).accessibilityLabel("Verified sender") }
                }
            }
            // the subject only when it differs from the thread's, already in the header (Xavier, 2026-12-01)
            if dm.kind == 1301, let s = dm.subject, MailThreads.baseSubject(s).lowercased() != MailThreads.baseSubject(model.dms?.threadName(dm.conv)).lowercased() {
                Text(s).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            }
            // a direct message ends with a reference: its box under the bubble's text (not in e-mails)
            VStack(alignment: .leading, spacing: 6) {
                if dm.kind == 1301 { MarkdownText(text: dm.text.isEmpty ? " " : dm.text) } else {
                    LongMessage(id: dm.rid, text: dm.text, part: { AnyView(MessageText(text: $0)) }) { MessageText(text: dm.text.isEmpty ? " " : dm.text) }
                    AuthorFoldButton(id: dm.rid, text: dm.text)
                }
            }
                .padding(10)
                .background(dm.mine ? Color.brand.opacity(0.14) : Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                // the red ! is the mark after the time (ticks-dm: one mark, no second one beside the bubble)
                .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: 18, style: .continuous))
                .contextMenu {
                    // the reactions row, then the menu (board home/conversation); not on e-mails
                    if canReact {
                        // as on a channel's message: the four I use most, then the larger choice
                        ControlGroup {
                            ForEach(EmojiUsage.top(4), id: \.self) { e in
                                Button { DispatchQueue.main.asyncAfter(deadline: .now() + MessageMenu.closeDelay) { react(e) } } label: { Text(e) }.accessibilityLabel("React with \(e)")
                            }
                            Button { moreEmoji = true } label: { Label("More reactions", systemImage: "face.smiling") }
                        }
                        .controlGroupStyle(.compactMenu)
                    }
                    // one shape, this build in a DM: Reply · Copy text (no to-do, no Pin: sealed
                    // rules first)
                    if let reply, canReact {
                        Button(action: reply) { Label("Reply", systemImage: "arrowshape.turn.up.left") }
                    }
                    Button {
                        UIPasteboard.general.string = dm.text
                        UINotificationFeedbackGenerator().notificationOccurred(.success)
                    } label: { Label("Copy text", systemImage: "doc.on.doc") }
                    // CH-135: opens only for the people of the conversation; it says nothing about them
                    if dm.kind == 14, !Outside.isOutside(dm.conv) {
                        Button {
                            UIPasteboard.general.string = model.derive.privateMessageURL(dm.rid)
                            UINotificationFeedbackGenerator().notificationOccurred(.success)
                        } label: { Label("Copy link", systemImage: "link") }
                    }
                }
            // the link's preview its sender built (canvas channels/og-dm): under the bubble
            if let p = model.preview(of: dm) { LinkPreviewCard(p: p) }
            // reactions under the bubble, on its side: the same chips as in channels
            if canReact {
                let chips = model.dms?.chips(dm.rid) ?? []
                if !chips.isEmpty {
                    ReactionBar(reactions: chips.map { Reaction(emoji: $0.emoji, who: $0.who, mine: $0.mine ? dm.rid : nil, at: $0.at) }) { e in react(e) }
                        .accessibilityIdentifier("dm-reactions")
                }
            }
            HStack(spacing: 6) {
                Text(Format.time(dm.at)).font(.caption2).foregroundStyle(.secondary)
                if dm.failed != nil, model.dms?.heldByEncryption(dm) == true {
                    // format 3: held here, never sent unencrypted (encrypted/state-held): the red !,
                    // its sheet says why, with Try again and Discard (ticks-sheet-failed)
                    SendMarkButton(mark: .failed, id: dm.rid, tries: model.dmTries(dm.rid),
                                   retry: { model.sendClock.restart(dm.rid); model.dms?.retry(dm) },
                                   discard: { model.dms?.dropUnsent(dm); model.version += 1 })
                } else if dm.failed != nil {
                    FailedSendLine(id: dm.rid, tries: model.dmTries(dm.rid), font: .caption2, retry: { model.sendClock.restart(dm.rid); model.dms?.retry(dm) }) {
                        model.dms?.discard(dm.rid); model.version += 1
                    }
                } else if dm.pending == true, model.lockedHere(dm.conv) {
                    // held while this device is out of my head: the locked line's words (board messages/encryption-locked-thread, v123)
                    Label("You can write here once this device is added.", systemImage: "lock.fill").font(.caption2).foregroundStyle(.secondary)
                } else if dm.pending == true {
                    SendLineView(id: dm.rid, tries: model.dmTries(dm.rid), font: .caption2, icon: false) { model.dms?.discard(dm.rid); model.version += 1 }
                } else if dm.clear == true {
                    // §17.2: came clear into a conversation encrypted before it (format 3)
                    Text("Not encrypted").font(.caption2).foregroundStyle(.secondary).accessibilityIdentifier("dm-clear")
                } else if let missing = dm.missing, !missing.isEmpty {
                    // §17.5: someone with no device here won't get it
                    Text("\(missing.map { model.firstName($0) }.joined(separator: ", ")) won’t get this").font(.caption2).foregroundStyle(.secondary)
                } else if dm.mine, Outside.isOutside(dm.conv) {
                    // outside (§4): ✓ the belfry took it, grey ✓✓ an outside relay accepted it, never
                    // read; ! with fixed words per code, Discard only (never sent twice)
                    let r = model.dms?.outsideReport(dm.rid)
                    SendMarkButton(mark: r?.status == "delivered" ? .two : r?.status == "failed" ? .failed : .one, id: dm.rid, tries: model.dmTries(dm.rid),
                                   canRetry: false, discard: { model.dms?.discard(dm.rid); model.version += 1 },
                                   openAtStart: OutsideShots.marks(model.launch.screen, dm))
                } else if dm.mine, let r = report {
                    // an e-mail out: ✓ the belfry got it, grey ✓✓ delivered, ! not sent (ticks-email); not
                    // confirmed (UI-69): ✓, its sheet has Try again (the same event again) and Discard
                    SendMarkButton(mark: SendMark.email(pending: false, failed: false, report: r, recipients: model.dms?.mailRecipients(dm.rid) ?? [], off: model.readReceiptsOff), id: dm.rid, tries: model.dmTries(dm.rid),
                                   retry: { model.dms?.retry(dm) },
                                   // a mail the provider refused: Discard and Copy details only (ruling 1)
                                   canRetry: r.status != "failed",
                                   discard: { model.dms?.discard(dm.rid); model.version += 1 })
                } else if dm.mine {
                    // its receipts (receipts.md §3): one tick until someone's app says more
                    SendMarkButton(mark: dm.kind == 1301 ? .one : model.dmReceiptMark(dm), id: dm.rid, tries: model.dmTries(dm.rid), openAtStart: TicksScreen.take(model.launch.screen))
                }
            }
            // an e-mail's pictures show in the message; its other files are rows (PicturesUI)
            if dm.kind == 1301, !(dm.attachments ?? []).isEmpty || dm.large != nil { MailAttachments(dm: dm) }
        }
        .frame(maxWidth: .infinity, alignment: dm.mine ? .trailing : .leading)
        .onAppear { StartMarks.reached(.message) }
        .accessibilityElement(children: .combine)
        .sheet(isPresented: $moreEmoji) {
            ReactionPicker { e in
                moreEmoji = false
                react(e)
            }
        }
    }
}

struct NewConversation: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openConversation) private var navigate
    @State private var to = ""
    @State private var error: String?
    /// The belfry's member directory (kept from the last answer, refreshed on open)
    @State private var directory: [DirMember]?
    /// Next is checking the address (NIP-05, /whois: up to ~6 s): locked, with progress
    @State private var checking = false
    @State private var cachedLists: (agents: [Pick], recent: [Pick], members: [Pick])?
    @FocusState private var toFocused: Bool
    /// messages/outside-new-message: who an address is on Nostr, asked of the belfry.
    struct Found: Equatable { let q: String; let p: OutsideProfile?; let err: String? }
    @State private var found: Found?

    /// Someone in the list: a name (never a key) and a second line.
    struct Pick: Identifiable, Hashable {
        let pubkey: String
        let name: String
        let line: String?
        var id: String { pubkey }
    }

    var body: some View {
        let lists = cachedLists ?? NewConversation.lists(model, directory: directory ?? model.storedDirectory)
        let q = to.lowercased().trimmingCharacters(in: .whitespaces)
        let agents = lists.agents.filter { NewConversation.hit($0, q) }
        let recent = q.isEmpty ? lists.recent : []
        let members = lists.members.filter { NewConversation.hit($0, q) }
        let askable = model.outsideHere && Outside.looksOutside(q) && !model.config.ownDomains.contains(String(q.split(separator: "@").last ?? ""))
        NavigationStack {
            List {
                Section {
                    TextField(model.outsideHere ? "A member, an e-mail or a Nostr address" : "A name, name@\(model.config.domain) or an e-mail address", text: $to)
                        .font(.body)
                        .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.emailAddress)
                        .submitLabel(.go)
                        .focused($toFocused)
                        .onSubmit(go)
                        .disabled(checking)
                        .accessibilityIdentifier("new-message-to")
                    if let error { Text(error).font(.caption).foregroundStyle(.red) }
                }
                // Xavier, 2026-12-08: my agents first, then the people I wrote with last, then every
                // member (no guests, no one else's agents); all of them, not the first eight
                if askable, let f = found, f.q == q {
                    Section("On Nostr") {
                        if let p = f.p {
                            Button { open((p.inside == true ? "n:" : "x:") + p.pubkey) } label: {
                                HStack(spacing: 12) {
                                    if p.inside == true { Avatar(pubkey: p.pubkey, size: 30) } else { OutsideFace(pk: p.pubkey, size: 30) }
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(Outside.name(p))
                                        Text(p.inside == true ? (p.nip05 ?? "") : "On Nostr" + (p.nip05.map { " · " + $0 } ?? ""))
                                            .font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("new-message-outside")
                        } else if let e = f.err {
                            Text(e).font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                }
                if !agents.isEmpty { Section("Your agents") { rows(agents) } }
                if !recent.isEmpty { Section("Recent") { rows(recent) } }
                if !members.isEmpty { Section("Members") { rows(members) } }
            }
            .navigationTitle("New message")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                // buttons lock and show progress (Xavier's rule)
                ToolbarItem(placement: .confirmationAction) {
                    if checking { ProgressView().accessibilityLabel("Checking the address") }
                    else { Button("Next", action: go).disabled(to.isEmpty) }
                }
            }
            .onAppear {
                cachedLists = NewConversation.lists(model, directory: directory ?? model.storedDirectory)
                focusSoon(model) { toFocused = true }
            }
            .onChange(of: model.version) { _, _ in
                cachedLists = NewConversation.lists(model, directory: directory ?? model.storedDirectory)
            }
            .onChange(of: directory?.count) { _, _ in
                cachedLists = NewConversation.lists(model, directory: directory ?? model.storedDirectory)
            }
            .task(id: askable ? q : "") {
                guard askable else { found = nil; return }
                try? await Task.sleep(nanoseconds: 500_000_000)
                guard !Task.isCancelled else { return }
                do { let p = try await model.lookupOutside(q); found = Found(q: q, p: p, err: nil) }
                catch { found = Found(q: q, p: nil, err: (error as? BelfryError)?.errorDescription ?? Outside.lookupWords("")) }
            }
            .task {
                if model.isDemo, model.launch.screen == "outsidenew" { to = "noor@harbor.example" }
                guard !model.isDemo, model.engine != nil else { return }
                if let l = await model.fetchDirectory("New message") {
                    directory = l
                    cachedLists = NewConversation.lists(model, directory: l)
                }
            }
        }
    }

    /// Typed text Q (lowercased) finds P by name or by its second line (an address).
    static func hit(_ p: Pick, _ q: String) -> Bool { q.isEmpty || p.name.lowercased().contains(q) || (p.line?.lowercased().contains(q) ?? false) }

    @ViewBuilder private func rows(_ list: [Pick]) -> some View {
        ForEach(list) { p in
            Button { open("n:" + p.pubkey) } label: {
                HStack(spacing: 12) {
                    Avatar(pubkey: p.pubkey, size: 30)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(p.name)
                        if let l = p.line { Text(l).font(.caption).foregroundStyle(.secondary) }
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("new-message-person")
        }
    }

    /// The three lists: my agents, the people of my latest one-to-one conversations (at most 5),
    /// and every member of the belfry: the directory (members only), plus any profile known here
    /// that is neither a guest nor an agent. Never me, never someone taken out, never a nameless key.
    static func lists(_ model: AppModel, directory: [DirMember]?) -> (agents: [Pick], recent: [Pick], members: [Pick]) {
        let d = model.derive
        let me = model.me
        let gone = d.removed
        let profiles = model.profiles
        func name(_ pk: String, _ fallback: String = "") -> String {
            let n = d.realName(pk)
            return n.isEmpty ? fallback : n
        }
        func pick(_ pk: String, _ fallback: String = "", line: String? = nil) -> Pick? {
            let n = name(pk, fallback)
            guard !n.isEmpty, pk != me, !gone.contains(pk) else { return nil }
            return Pick(pubkey: pk, name: n, line: line ?? profiles[pk]?.nip05)
        }
        let byName: (Pick, Pick) -> Bool = { a, b in
            a.name.lowercased() != b.name.lowercased() ? a.name.lowercased() < b.name.lowercased() : a.pubkey < b.pubkey
        }
        let mine = d.agentsOf(me)
        let dirAgents = directory?.first { $0.pubkey == me }?.agents ?? []
        let agentKeys = Array(Set(mine + dirAgents.map(\.pubkey)))
        let agents = agentKeys.compactMap { pk in pick(pk, dirAgents.first { $0.pubkey == pk }?.name ?? "", line: "Your agent") }.sorted(by: byName)

        var seen = Set<String>()
        var memberList = [Pick]()
        for m in directory ?? [] where !seen.contains(m.pubkey) && !d.isGuest(m.pubkey) && !d.isAgent(m.pubkey) && d.agentOwner(m.pubkey) == nil {
            if let p = pick(m.pubkey, m.name) { memberList.append(p); seen.insert(m.pubkey) }
        }
        for (pk, prof) in profiles where !seen.contains(pk) && (prof.name != nil || prof.nip05 != nil) {
            guard !d.isGuest(pk), !d.isAgent(pk), !prof.bot, !d.onlyReading.contains(pk) else { continue }
            if let p = pick(pk) { memberList.append(p); seen.insert(pk) }
        }
        memberList.sort(by: byName)

        let notes = Notes.conv(me)
        let recentKeys = (model.dms?.threads() ?? [])
            .filter { $0.conv != notes && !MailThreads.isMail($0.conv) }
            .sorted { $0.last.at > $1.last.at }
            .compactMap { t -> String? in
                let others = MailThreads.peers(t.conv).filter { $0 != me }
                return others.count == 1 ? others[0] : nil
            }
            .filter { !agentKeys.contains($0) }
        var recent = [Pick]()
        for pk in recentKeys where !recent.contains(where: { $0.pubkey == pk }) {
            if let p = pick(pk) { recent.append(p) }
            if recent.count == 5 { break }
        }
        return (agents, recent, memberList)
    }

    func go() {
        guard !checking, !to.isEmpty else { return }
        let gone = model.derive.removed
        let people = model.profiles.filter { !gone.contains($0.key) }.map { (pubkey: $0.key, name: $0.value.name ?? "", nip05: $0.value.nip05) }
        checking = true
        error = nil
        Task {
            defer { checking = false }
            do {
                if let c = try await model.dms?.conv(for: to, people: people) { open(c) } else { error = "That's not a member nor an e-mail address." }
            } catch {
                // its own words (outside this belfry, can't check); what was typed stays
                self.error = (error as? BelfryError)?.errorDescription ?? DirectMessages.cantLookUp
            }
        }
    }

    func open(_ conv: String) {
        dismiss()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { navigate(conv) }
    }
}
