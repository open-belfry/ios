import BelfryCore
import SwiftUI

// Step 3 of the panes version (docs/panes.md in open-belfry/chat): the menus. A conversation's
// comes down from its bar as a channel's does: who can read it, To-dos, Photos, Files, the
// person's profile. A row with › pushes its screen.

/// A conversation's own screens.
enum ConvPlace: String, Hashable, Identifiable {
    case who, todos, photos, files
    var id: String { rawValue }
}

extension AppModel {
    /// How somebody is called in a sentence: the first name; an agent, and a name whose first word
    /// says something else ("Belfry", the community's), in full.
    func shortName(_ pk: String) -> String {
        let full = realName(pk).isEmpty ? name(pk) : realName(pk)
        return derive.isAgent(pk) ? full : Derive.shortName(full, community: config.name)
    }

    /// "Only Lina and you can read this" / "Your belfry can read this"; nil: nothing can be promised.
    func readLine(_ people: [String], _ reads: BelfryConfig.Reads) -> String? {
        switch reads {
        case .unknown: return nil
        case .belfry: return "Your belfry can read this"
        case .theyAlone:
            let others = Set(people).subtracting([me])
            if others.isEmpty { return "Only you can read this" }
            if others.count == 1 { return "Only \(shortName(others.first!)) and you can read this" }
            return "Only the \(others.count + 1) people here can read this"
        }
    }

    /// A conversation's; nil when it is not encrypted or that can't be said.
    func readLine(conv: String) -> String? {
        let r = reads(conv)
        if case .theyAlone = r, sealedConv(conv) == nil { return nil }
        return readLine(MailThreads.peers(conv), r)
    }

    /// The files sent in CONV that are out, newest first; voice messages aren't files.
    func convMedia(_ conv: String) -> (photos: [Dm], files: [Dm]) {
        let all = (dms?.thread(conv) ?? []).filter { $0.file != nil && $0.pending != true && $0.failed == nil && $0.file?.isAudio != true }.reversed()
        return (all.filter { $0.file?.isPicture == true }, all.filter { $0.file?.isPicture != true })
    }
}

struct ConvMenuList: View {
    @EnvironmentObject var model: AppModel
    let conv: String
    let close: () -> Void
    /// CH-103: a to-do between us; nil where the conversation has none.
    var addTodo: (() -> Void)? = nil
    let open: (ConvPlace) -> Void

    var body: some View {
        let _ = model.version
        let notes = Notes.isNotes(conv, me: model.me)
        let peers = MailThreads.peers(conv).filter { $0 != model.me }
        let media = model.convMedia(conv)
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Color.clear.frame(height: 8)
                // MSG-117: what can be added here besides a message
                if let addTodo {
                    Menu {
                        Button { hideKeyboard(); close(); DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: addTodo) } label: { Label("To-do", systemImage: "checklist") }
                            .accessibilityIdentifier("cm-add-todo")
                    } label: { PDRowLabel(symbol: "plus", title: "Add…") }
                        .tint(.primary)
                        .accessibilityIdentifier("cm-add")
                    PDDivider()
                }
                if let who = model.readLine(conv: conv) {
                    PDRow(icon: { lock }, title: who) { open(.who) }.accessibilityIdentifier("cm-who")
                    PDDivider()
                }
                if notes {
                    let n = model.personalTodos.filter { !$0.done }.count
                    PDRow(symbol: "checklist", title: "To-dos", value: n > 0 ? "\(n)" : nil) { close(); model.pushRoute = .todos }.accessibilityIdentifier("cm-todos")
                } else if model.convTodosOffered(conv) {
                    let n = model.convTodos(conv).filter { !$0.done }.count
                    PDRow(symbol: "checklist", title: "To-dos", value: n > 0 ? "\(n)" : nil) { open(.todos) }.accessibilityIdentifier("cm-todos")
                }
                if !media.photos.isEmpty {
                    PDDivider()
                    PDRow(symbol: "photo.on.rectangle", title: "Photos", value: "\(media.photos.count)") { open(.photos) }.accessibilityIdentifier("cm-photos")
                }
                if !media.files.isEmpty {
                    PDDivider()
                    PDRow(symbol: "doc", title: "Files", value: "\(media.files.count)") { open(.files) }.accessibilityIdentifier("cm-files")
                }
                if !notes, peers.count == 1, let p = peers.first, isHex64(p) {
                    PDDivider()
                    PDRow(icon: { Avatar(pubkey: p, size: 22) }, title: "\(model.shortName(p))’s profile") { model.openProfile = p }.accessibilityIdentifier("cm-profile")
                }
            }
            .padding(.bottom, 4)
            .background(GeometryReader { g in Color.clear.preference(key: PDHeightKey.self, value: g.size.height) })
        }
        .scrollBounceBehavior(.basedOnSize)
    }

    @ViewBuilder private var lock: some View {
        if case .belfry = model.reads(conv) { BelfryLockIcon(size: 18) } else { DoubleLockIcon(size: 18) }
    }
}

/// The screen of a conversation's menu row.
struct ConvPlaceScreen: View {
    @EnvironmentObject var model: AppModel
    let conv: String
    let place: ConvPlace

    var body: some View {
        switch place {
        case .who: ConvWhoScreen(conv: conv)
        case .todos: ConvTodosScreen(conv: conv)
        case .photos: ConvPhotosScreen(conv: conv)
        case .files: ConvFilesScreen(conv: conv)
        }
    }
}

/// The way from their devices to mine, then who can read it (their devices).
struct ConvWhoScreen: View {
    @EnvironmentObject var model: AppModel
    let conv: String
    var body: some View {
        SwiftUI.Group {
            switch model.reads(conv) {
            case .belfry(let agents): LockPathSheet(kind: model.agentLock(agents, others: MailThreads.peers(conv).filter { $0 != model.me }.count), pushed: true)
            case .theyAlone: LockPathSheet(kind: .e2e, who: conv, pushed: true)
            case .unknown: EncryptionScreen(conv: conv)
            }
        }
        .navigationTitle("Who can read this")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// A conversation's to-dos with THE composer at the foot, as a channel's (boards todo-column/*).
struct ConvTodosScreen: View {
    @EnvironmentObject var model: AppModel
    let conv: String
    /// The face picked (a pubkey, "" = Nobody yet, nil = everyone).
    @State private var who: String?
    @State private var open: ConvTodoRoute?

    var body: some View {
        let _ = model.version
        ScrollView {
            ConvTodosPulled(conv: conv, open: { open = ConvTodoRoute(id: $0) },
                            autoAssign: model.launch.screen == "dmtodosassign", autoFilter: model.launch.screen == "dmtodosgroupfilter",
                            onFilter: { who = $0 })
                .padding(.top, 8)
                .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 26, style: .continuous))
                .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
                .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 12)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle("To-dos")
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(item: $open) { r in ConvTodoScreen(conv: conv, task: r.id) }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if !model.lockedHere(conv) {
                Composer(group: "", placeholder: placeholder, threadMode: true, draftKey: "newtodo:d:" + conv, typing: false,
                         audio: false, mentions: false, channels: false, preview: .off, fieldId: "todo-new", todoTitle: true) { text, files, _ in
                    let to = (who ?? "").isEmpty ? nil : who
                    Task { await model.addConvTodo(text, conv: conv, to: to, files: files) }
                }
            }
        }
    }

    /// "New to-do"; a face picked: "New to-do for Ben" / "for you".
    private var placeholder: String {
        guard let f = who, !f.isEmpty else { return "New to-do" }
        return f == model.me ? "New to-do for you" : "New to-do for \(model.firstName(f))"
    }
}

/// Square cells, newest first; opened on this phone, a few at a time; a tap opens the viewer.
struct ConvPhotosScreen: View {
    @EnvironmentObject var model: AppModel
    let conv: String
    var body: some View {
        let _ = model.version
        let files = model.convMedia(conv).photos.compactMap(\.file)
        GeometryReader { geo in
            let side = max(1, (geo.size.width - 2) / 3)
            ScrollView {
                if files.isEmpty { EmptyWords(text: "Pictures sent here show up here.") }
                LazyVGrid(columns: FilesScreen.columns, spacing: 1) {
                    ForEach(Array(files.enumerated()), id: \.element.ox) { i, f in
                        DmPicture(file: f, width: side, height: side, all: files, index: i, radius: 0)
                    }
                }
                .accessibilityIdentifier("conv-photos")
            }
        }
        .navigationTitle("Photos")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// A row each: the file, who sent it and when.
struct ConvFilesScreen: View {
    @EnvironmentObject var model: AppModel
    let conv: String
    var body: some View {
        let _ = model.version
        let list = model.convMedia(conv).files
        ScrollView {
            if list.isEmpty { EmptyWords(text: "Files sent here show up here.") }
            LazyVStack(alignment: .leading, spacing: 14) {
                ForEach(list) { d in
                    if let f = d.file {
                        VStack(alignment: .leading, spacing: 4) {
                            DmFileRow(file: f, mine: false)
                            Text((d.mine ? "You" : model.shortName(d.from)) + " · " + Format.short(d.at)).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .padding(16)
            .accessibilityIdentifier("conv-files")
        }
        .navigationTitle("Files")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct EmptyWords: View {
    let text: String
    var body: some View {
        Text(text).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
            .frame(maxWidth: .infinity).padding(.vertical, 48).padding(.horizontal, 24)
    }
}

// ---- a channel's or a group's "who can read it" -------------------------------------------------

struct ChannelRead {
    let words: String
    /// The channel's public page. Never its e-mail address: that lives in Settings, E-mail only
    /// (Xavier, 2026-11-22; docs/one-shape.md).
    let address: String?
    let icon: AnyView
    /// Encrypted for its members: who reads it.
    let reads: BelfryConfig.Reads?
}

extension AppModel {
    /// Nil for a proposal or an event's chat.
    func channelRead(_ id: String) -> ChannelRead? {
        guard let g = group(id), !g.isProposal, !g.isEvent else { return nil }
        if g.isPod, encEngine?.encryptedGroup(id) == true {
            let people = Array(g.members), r = config.reads(people.filter { $0 != me }) { derive.isAgent($0) }
            guard let words = readLine(people, r) else { return ChannelRead(words: "Who can read this", address: nil, icon: AnyView(Image(systemName: "person.2")), reads: r) }
            let single: Bool = { if case .belfry = r { return true } else { return false } }()
            return ChannelRead(words: words, address: nil, icon: single ? AnyView(BelfryLockIcon(size: 18)) : AnyView(DoubleLockIcon(size: 18)), reads: r)
        }
        if derive.isPublic(g) { return ChannelRead(words: "Public", address: ChannelView.publicAddress(self, g), icon: AnyView(Image(systemName: "globe")), reads: nil) }
        // closed is not private: only `private` hides a group from the other members (`WhoReads`)
        let its = WhoReads(g) == .itsPeople
        return ChannelRead(words: its ? "The people in this group can read it" : "Only members can read this", address: nil,
                           icon: AnyView(Image(systemName: its ? "lock" : "person.2")), reads: nil)
    }

    /// Who may invite here (docs/checkin.md): in a closed group its stewards and members, not a
    /// belfry steward from outside; never a guest.
    func mayInvite(_ id: String) -> Bool {
        guard let g = group(id), !g.archived, !guestReading, !derive.amGuest else { return false }
        return !derive.isClosedGroup(g) || g.members.contains(me) || derive.runsGroup(g)
    }
}

struct ChannelWhoScreen: View {
    @EnvironmentObject var model: AppModel
    let id: String
    var body: some View {
        let r = model.channelRead(id)
        SwiftUI.Group {
            switch r?.reads {
            case .belfry(let agents)?: LockPathSheet(kind: model.agentLock(agents, others: max(2, (model.group(id)?.members.count ?? 1) - 1)), pushed: true)
            case .theyAlone?: LockPathSheet(kind: .e2e, pushed: true)
            default: lines(r)
            }
        }
    }

    private func lines(_ r: ChannelRead?) -> some View {
        let g = model.group(id)
        let inbox = model.derive.isInbox(g)
        return List {
            Section {
                if r?.reads == .unknown {
                    Text("Not known yet if your belfry can read this group. This phone finds out once it reaches the belfry.")
                } else if let g, model.derive.isPublic(g) {
                    Text("Everything posted here is public: anyone can read it" + (r?.address.map { " at " + $0 } ?? "") + ".")
                } else {
                    Text(WhoReads(g).reads(community: model.config.name))
                    if inbox { Text("Anyone can write to it by e-mail: their mail lands here.") }
                }
            }
        }
    }
}
