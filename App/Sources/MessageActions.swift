import BelfryCore
import SwiftUI

// The message menu (a Discord-style list: quick reactions, then grouped rows with line icons),
// the in-app delete confirmation showing the message (SPEC 19.2), the edit sheet (19.1) and
// the shared inbox's "Reply by e-mail" with its 8 s Undo.

struct MessageActions: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let m: Message
    let group: String
    let onReply: () -> Void
    let onOpenThread: () -> Void
    let onEdit: () -> Void
    @State private var confirmDelete = false
    @State private var moreEmoji = false
    @State private var copied = false

    var body: some View {
        let d = model.derive
        let pending = model.pending(m.id) != nil
        let isReply = m.ev.kind == 1111
        let outside = model.group(group).map { d.readOnlyClosed($0) } ?? false
        VStack(spacing: 0) {
            if confirmDelete {
                DeleteConfirm(m: m, group: group, cancel: { withAnimation { confirmDelete = false } }) { dismiss() }
            } else {
                List {
                    if outside {
                        // a closed group I'm not in (board groups/steward-outside-hold)
                        Section {
                            if m.pubkey != model.me, !d.isAgent(m.pubkey), m.pubkey != d.ctx.groupsKey {
                                Button { dismiss(); model.messageAuthor = m.pubkey } label: { ActionRow(icon: "message", title: "Message \(d.nameOver(m))") }
                            }
                            if !m.text.isEmpty {
                                Button {
                                    UIPasteboard.general.string = d.plainRefs(m.text, npub: "@…", links: false)
                                    copied = true
                                    dismiss()
                                } label: { ActionRow(icon: "doc.on.doc", title: "Copy text") }
                            }
                            Button {
                                UIPasteboard.general.string = d.messageURL(group, m.id)
                                dismiss()
                            } label: { ActionRow(icon: "link", title: "Copy link") }
                        }
                        if d.mayDeleteOthers(m, in: group) {
                            Section {
                                Button { withAnimation { confirmDelete = true } } label: { ActionRow(icon: "trash", title: "Delete", destructive: true) }
                                    .accessibilityIdentifier("steward-delete")
                            }
                        }
                    }
                    if !pending && !outside {
                        Section {
                            HStack(spacing: 0) {
                                ForEach(EmojiUsage.top(6), id: \.self) { e in
                                    Button {
                                        model.toggleReaction(e, on: m, in: group)
                                        dismiss()
                                    } label: { Text(e).font(.title2).frame(maxWidth: .infinity, minHeight: 44) }
                                    .buttonStyle(.plain)
                                    .accessibilityLabel("React with \(e)")
                                }
                                Button { moreEmoji = true } label: {
                                    Image(systemName: "face.smiling").font(.title3).frame(maxWidth: .infinity, minHeight: 44)
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("More reactions")
                            }
                        }
                    }
                    if !outside {
                    // the same order as the held menu (one shape): Reply, Make a to-do, Copy text,
                    // Copy link, Pin; then Edit, Message …
                    Section {
                        if !pending {
                            Button { dismiss(); onReply() } label: { ActionRow(icon: "arrowshape.turn.up.left", title: "Reply") }
                            if !isReply && d.canMakeTodo(group, m) {
                                ActionButtonRow(icon: "checklist", title: "Make a to-do", detail: d.todoTitle(m)) {
                                    model.makeTodo(m, in: group)
                                    dismiss()
                                }
                            }
                        }
                        if !m.text.isEmpty {
                            Button {
                                UIPasteboard.general.string = d.plainRefs(m.text, npub: "@…", links: false)
                                copied = true
                                dismiss()
                            } label: { ActionRow(icon: "doc.on.doc", title: "Copy text") }
                        }
                        Button {
                            UIPasteboard.general.string = d.messageURL(group, m.id)
                            dismiss()
                        } label: { ActionRow(icon: "link", title: "Copy link") }
                        if !pending && !isReply && d.canPin(group) {
                            let on = d.isPinned(group, m.id)
                            ActionButtonRow(icon: on ? "pin.slash" : "pin", title: on ? "Unpin" : "Pin") {
                                model.pin(m, in: group, !on)
                                dismiss()
                            }
                        }
                    }
                    Section {
                        if d.canEdit(m) {
                            Button { dismiss(); onEdit() } label: { ActionRow(icon: "pencil", title: "Edit message") }
                        }
                    }
                    if d.canDelete(m) || pending && m.pubkey == model.me || d.mayDeleteOthers(m, in: group) {
                        Section {
                            Button { withAnimation { confirmDelete = true } } label: {
                                ActionRow(icon: "trash", title: pending ? "Discard" : "Delete message", destructive: true)
                            }
                        }
                    }
                    }
                }
                .listStyle(.insetGrouped)
            }
        }
        .presentationDetents(confirmDelete ? Set([PresentationDetent.medium]) : Set([PresentationDetent.medium, .large]))
        .solidSheet()
        .presentationDragIndicator(.visible)
        .sheet(isPresented: $moreEmoji) {
            EmojiPicker { e in
                model.toggleReaction(e, on: m, in: group)
                moreEmoji = false
                dismiss()
            }
        }
        .onAppear {
            if model.launchDelete { model.launchDelete = false; confirmDelete = true }
        }
    }

    /// An nsite link in a message: nsite:<npub>[/<name>] (SPEC: "Make this the website").
    func nsiteRef(_ text: String) -> String? { MessageActions.nsiteRef(text) }

    static func nsiteRef(_ text: String) -> String? {
        Rx("nsite:(npub1[02-9ac-hj-np-z]{58}(?:/[a-z0-9-]{1,40})?)").first(text)?[1]
    }
}

/// "Delete this message?" inside the menu, showing the message (SPEC 19.2).
struct DeleteConfirm: View {
    @EnvironmentObject var model: AppModel
    let m: Message
    let group: String
    let cancel: () -> Void
    let done: () -> Void

    var body: some View {
        let pending = model.pending(m.id)
        let others = pending == nil && m.pubkey != model.me
        VStack(alignment: .leading, spacing: 14) {
            Text(pending != nil ? "Discard this message?" : others ? "Delete \(model.derive.nameOver(m))'s message for everyone?" : "Delete this message?").font(.title3.bold())
            HStack(alignment: .top, spacing: 10) {
                Avatar(pubkey: m.pubkey, size: 32)
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.derive.nameOver(m)).font(.subheadline.weight(.semibold))
                    Text(model.derive.deletePreview(m)).font(.subheadline).foregroundStyle(.secondary).lineLimit(6)
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 12))
            Text(pending != nil ? "It was never sent: it disappears from this phone." : others && model.derive.stewardOutside(model.group(group)) ? stewardLine : "It disappears for everyone, with its reactions. This can't be undone.")
                .font(.footnote).foregroundStyle(.secondary)
            HStack {
                Button("Cancel", action: cancel).buttonStyle(.bordered).frame(maxWidth: .infinity)
                BusyButton(role: .destructive) {
                    model.delete(m, in: group)
                    done()
                } label: { Text(pending == nil ? "Delete" : "Discard").frame(maxWidth: .infinity) }
                .buttonStyle(.borderedProminent).tint(.red)
            }
        }
        .padding(20)
    }
}

extension DeleteConfirm {
    /// boards channels/del-ask-steward, groups/steward-outside-delete: whose steward I am, and
    /// that the author is not told but the group's Activity log shows it.
    var stewardLine: String {
        let d = model.derive
        let g = model.group(group)
        let whose = d.runsGroup(g) ? (g?.label ?? d.label(group)) : d.ctx.communityName
        let first = d.nameOver(m).split(separator: " ").first.map(String.init) ?? d.nameOver(m)
        return "You're a steward of \(whose). \(first) is not told; \(g?.label ?? d.label(group))'s Activity log shows that you deleted it."
    }
}

/// The reactions to choose from: the ones I use most on top, then the larger set. The same in a
/// channel ("More reactions") and in a direct message.
struct ReactionPicker: View {
    let pick: (String) -> Void
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                ForEach(EmojiUsage.top(6), id: \.self) { e in
                    Button { pick(e) } label: { Text(e).font(.title).frame(maxWidth: .infinity, minHeight: 52) }
                        .buttonStyle(.plain)
                        .accessibilityLabel("React with \(e)")
                }
            }
            .padding(.horizontal, 12).padding(.top, 18)
            Divider().padding(.top, 6)
            EmojiPicker(pick: pick)
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .solidSheet()
    }
}

struct EmojiPicker: View {
    let pick: (String) -> Void
    static let all = ["👍", "❤️", "😂", "🎉", "🙏", "👀", "🔥", "👏", "😍", "🤔", "😮", "😢",
                      "😅", "🙌", "💪", "✅", "❌", "💯", "🚀", "✨", "🌱", "☕", "🍕", "🍻",
                      "😊", "😎", "🤗", "🥳", "😴", "🤯", "😬", "🙈", "👋", "🤝", "👌", "✌️",
                      "💡", "📌", "📅", "⏰", "🎶", "📷", "🌞", "🌧️", "❄️", "🌈", "🐝", "🌻"]
    var body: some View {
        ScrollView {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 6), spacing: 12) {
                ForEach(EmojiPicker.all, id: \.self) { e in
                    Button { pick(e) } label: { Text(e).font(.largeTitle) }.buttonStyle(.plain)
                }
            }
            .padding()
        }
        .presentationDetents([.medium])
        .solidSheet()
    }
}

/// Edit my message: the text as I wrote it, channel references back as "#name".
struct EditSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let m: Message
    let group: String
    @State private var text = ""
    @State private var picked = [(label: String, ref: String)]()
    @State private var loaded = false
    @FocusState private var focused: Bool

    var body: some View {
        NavigationStack {
            Form {
                TextField("Message", text: $text, axis: .vertical)
                    .lineLimit(3...12)
                    .font(.body)
                    .focused($focused)
            }
            .navigationTitle("Edit message")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    BusyButton("Save") {
                        let sent = ChannelRefs.substitute(text.jsTrim(), picked: picked)
                        model.edit(m, in: group, text: sent)
                        dismiss()
                    }
                    .disabled(text.jsTrim().isEmpty || text.jsTrim() == initial)
                }
            }
            .onAppear {
                guard !loaded else { return }
                loaded = true
                let back = model.derive.unsubstituteChannels(m.text)
                text = back.text
                picked = back.picked
                focused = true
            }
        }
        .presentationDetents([.medium, .large])
        .solidSheet()
    }

    var initial: String { model.derive.unsubstituteChannels(m.text).text }
}

struct MessageMenuHandlers {
    var reply: (Message) -> Void
    var openThread: (Message) -> Void
    var edit: (Message) -> Void
    /// The full list (more reactions, the delete confirmation showing the message).
    var sheet: (Message, _ delete: Bool) -> Void
    /// "Propose as the website" on a message with an nsite link.
    var proposeSite: ((Message) -> Void)? = nil
}

struct MessageMenuKey: EnvironmentKey { static let defaultValue: MessageMenuHandlers? = nil }
extension EnvironmentValues {
    var messageMenu: MessageMenuHandlers? {
        get { self[MessageMenuKey.self] }
        set { self[MessageMenuKey.self] = newValue }
    }
}

/// The native menu of a held message (iMessage / WhatsApp): quick reactions in a row, then the
/// web's message menu as rows with icons, Delete last.
struct MessageMenu: View {
    /// How long the system's context menu takes to put the held row back.
    static let closeDelay = 0.45
    @EnvironmentObject var model: AppModel
    let m: Message
    let group: String
    let h: MessageMenuHandlers

    var body: some View {
        let d = model.derive
        let pending = model.pending(m.id) != nil
        let isReply = m.ev.kind == 1111
        // a closed group I'm not in (a belfry steward reading it): no reactions, Reply, to-do or
        // Pin; Message <name>, Copy text, Copy link, then Delete (board groups/steward-outside-hold)
        let outside = model.group(group).map { d.readOnlyClosed($0) } ?? false
        if outside {
            Section {
                if m.pubkey != model.me, !d.isAgent(m.pubkey), m.pubkey != d.ctx.groupsKey {
                    Button { model.messageAuthor = m.pubkey } label: { Label("Message \(d.nameOver(m))", systemImage: "message") }
                }
                if !m.text.isEmpty {
                    Button {
                        UIPasteboard.general.string = d.plainRefs(m.text, npub: "@…", links: false)
                        UINotificationFeedbackGenerator().notificationOccurred(.success)
                    } label: { Label("Copy text", systemImage: "doc.on.doc") }
                }
                Button {
                    UIPasteboard.general.string = d.messageURL(group, m.id)
                    UINotificationFeedbackGenerator().notificationOccurred(.success)
                } label: { Label("Copy link", systemImage: "link") }
            }
            if d.mayDeleteOthers(m, in: group) {
                Section {
                    Button(role: .destructive) { h.sheet(m, true) } label: { Label("Delete", systemImage: "trash") }
                }
            }
        } else {
            menu(d, pending: pending, isReply: isReply)
        }
    }

    @ViewBuilder private func menu(_ d: Derive, pending: Bool, isReply: Bool) -> some View {
        if !pending {
            ControlGroup {
                ForEach(EmojiUsage.top(4), id: \.self) { e in
                    // after the menu has closed: while iOS animates the held row back, it draws the
                    // row at its old size, so a first reaction landing then was cut off top and
                    // bottom for half a second (Xavier's recording, 2026-12-04)
                    Button {
                        DispatchQueue.main.asyncAfter(deadline: .now() + MessageMenu.closeDelay) { model.toggleReaction(e, on: m, in: group) }
                    } label: { Text(e) }
                        .accessibilityLabel("React with \(e)")
                }
                Button { h.sheet(m, false) } label: { Label("More reactions", systemImage: "face.smiling") }
            }
            .controlGroupStyle(.compactMenu)
        }
        // one shape (canvas one-shape/dm-actions, 2026-11-22): Reply (it starts or opens the
        // thread), Make a to-do, Copy text, Copy link, Pin; then what only some messages have
        Section {
            if !pending {
                Button { h.reply(m) } label: { Label("Reply", systemImage: "arrowshape.turn.up.left") }
                if !isReply && d.canMakeTodo(group, m) {
                    Button { model.makeTodo(m, in: group) } label: { Label("Make a to-do", systemImage: "checklist") }
                }
            }
            if !m.text.isEmpty {
                Button {
                    UIPasteboard.general.string = d.plainRefs(m.text, npub: "@…", links: false)
                    UINotificationFeedbackGenerator().notificationOccurred(.success)
                } label: { Label("Copy text", systemImage: "doc.on.doc") }
            }
            Button {
                UIPasteboard.general.string = d.messageURL(group, m.id)
                UINotificationFeedbackGenerator().notificationOccurred(.success)
            } label: { Label("Copy link", systemImage: "link") }
            if !pending && !isReply && d.canPin(group) {
                let on = d.isPinned(group, m.id)
                Button { model.pin(m, in: group, !on) } label: { Label(on ? "Unpin" : "Pin", systemImage: on ? "pin.slash" : "pin") }
            }
        }
        Section {
            if d.canEdit(m) {
                Button { h.edit(m) } label: { Label("Edit message", systemImage: "pencil") }
            }
            if case .memberMail(let subject, let original?) = m.special {
                Button { model.fullMail = FullMailRef(subject: subject, original: original) } label: { Label("Full e-mail", systemImage: "envelope.open") }
            }
            // "Message …" left the menu (canvas v175–v176): a person's profile has it
            if !pending, MessageActions.nsiteRef(m.text) != nil, !d.amGuest, let propose = h.proposeSite {
                Button { propose(m) } label: { Label("Propose as the website", systemImage: "globe") }
            }
        }
        if d.canDelete(m) || pending && m.pubkey == model.me || d.mayDeleteOthers(m, in: group) {
            Section {
                Button(role: .destructive) { h.sheet(m, true) } label: { Label(pending ? "Discard" : "Delete message", systemImage: "trash") }
            }
        }
    }
}

extension View {
    /// Holding a message: the native menu (signed in), or the Join sheet (guest mode).
    /// INSET: room around the row inside its lifted picture (a row that has no padding of its own).
    @ViewBuilder func messageMenu(_ m: Message, group: String, handlers: MessageMenuHandlers?, guest: Bool, inset: CGFloat = 0, hold: @escaping () -> Void) -> some View {
        if let handlers, !guest {
            // The held row is lifted, and moved when the menu needs the room: without a ground of
            // its own its text was drawn over the rows under it (Xavier's thread, 2026-11-18). The
            // ground is the page's colour, so nothing shows until the row is lifted.
            self.padding(.horizontal, inset).padding(.vertical, inset / 2)
                .background(Color(.systemBackground))
                .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: 14, style: .continuous))
                .contextMenu { MessageMenu(m: m, group: group, h: handlers) }
                .padding(.horizontal, -inset).padding(.vertical, -inset / 2)
                .accessibilityAction(named: "Actions") { hold() }
        } else {
            self.onLongPressGesture(minimumDuration: 0.35) { hold() }
                .accessibilityAction(named: "Actions") { hold() }
        }
    }
}
