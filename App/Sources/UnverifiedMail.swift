import BelfryCore
import SwiftUI

// CH-96 (Xavier, 2026-12-07 and 2026-12-08): an e-mail whose sender could not be checked never
// shows in the channel; it is only in the channel's menu, under "Unverified senders" (canvas
// email/unverified-menu, -list, -thread). The list, and one of them opened: the e-mail, why it is
// here, Not spam and Delete. No conversation and no reply there. Only the channel's stewards and
// the belfry's admins see any of it (Xavier via the lead, 2026-12-08: "Only stewards see the row
// and yes add a not spam button. And swiping right should mark it as not spam. And swiping left
// to delete it as usual."). Not spam = a belfry/mail-sender "accepted" label (docs/mail.md).

extension AppModel {
    /// An unverified e-mail of GROUP is hidden from me (I am not one of its stewards).
    func hidesUnverified(_ group: String) -> Bool { derive.ctx.hideUnverifiedMail && !derive.runsGroup(group) }
}

struct UnverifiedKey: Hashable, Identifiable {
    let thread: String
    var id: String { thread }
}

/// The channel's unverified e-mails, newest first.
struct UnverifiedScreen: View {
    @EnvironmentObject var model: AppModel
    let id: String
    @State private var open: UnverifiedKey?
    /// Rows on their way out (deleted, waiting for the belfry's answer)
    @State private var going = Set<String>()
    @State private var failed: HttpCall.NowResult?

    var body: some View {
        let _ = model.version
        let d = model.derive
        let list = d.unverifiedMail(id).filter { !going.contains($0.id) }
        let name = model.group(id)?.label ?? "the channel"
        List {
            Section {
                if list.isEmpty { Text("Nothing here.").foregroundStyle(.secondary) }
                ForEach(list) { t in
                    Button { open = UnverifiedKey(thread: t.id) } label: {
                        HStack(spacing: 10) {
                            // CH-99: an unverified sender's face is the grey generic one
                            SenderFace(address: t.address, name: nil, unverified: true, size: 36)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(t.subject.isEmpty ? "(no subject)" : t.subject).font(.body.weight(.semibold)).lineLimit(1)
                                Text(t.address + " · " + Format.short(t.last)).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary).accessibilityHidden(true)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("unverified-open")
                    // right: Not spam; left: Delete (CH-98: nothing asks first)
                    .swipeActions(edge: .leading, allowsFullSwipe: true) {
                        Button { model.markNotSpam(t, in: id) } label: { Label("Not spam", systemImage: "checkmark.shield") }
                            .tint(.green)
                            .accessibilityIdentifier("unverified-swipe-notspam")
                    }
                    .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                        Button(role: .destructive) { delete(t) } label: { Label("Delete", systemImage: "trash") }
                            .accessibilityIdentifier("unverified-swipe-delete")
                    }
                }
            } footer: {
                Text("The sender's address couldn't be checked, so these aren't in \(name). Mark one Not spam to put it there, or delete it.")
            }
        }
        .alert("Couldn't delete", isPresented: Binding(get: { failed != nil }, set: { if !$0 { failed = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(failed == .notAllowed ? "Only the channel's stewards and the belfry's admins can delete an e-mail thread. Nothing was deleted."
                                       : "The belfry didn't answer. Nothing was deleted.")
        }
        .navigationTitle("Unverified senders")
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(item: $open) { k in UnverifiedThreadView(group: id, threadId: k.thread).overRoot() }
        .task {
            // screenshots: the first one opened
            guard model.launch.screen == "unverifiedthread", open == nil else { return }
            try? await Task.sleep(for: .milliseconds(900))
            if let t = model.derive.unverifiedMail(id).last { open = UnverifiedKey(thread: t.id) }
        }
    }
}

extension UnverifiedScreen {
    /// The row leaves at once and comes back with the reason if the belfry refuses or doesn't answer.
    fileprivate func delete(_ t: InboxThread) {
        guard let root = t.root else { return }
        withAnimation { _ = going.insert(t.id) }
        Task {
            let r = await model.deleteMailThread(root, in: id)
            if r != .done { withAnimation { _ = going.remove(t.id) }; failed = r }
        }
    }
}

/// One unverified e-mail thread, opened.
struct UnverifiedThreadView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let group: String
    let threadId: String
    @State private var failed: HttpCall.NowResult?

    var body: some View {
        let _ = model.version
        let d = model.derive
        SwiftUI.Group {
            if let t = d.mailThread(group, of: threadId), d.runsGroup(group) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        why(t)
                        ForEach(t.mails, id: \.m.id) { it in
                            MailCard(it: it, alias: d.mailLocal(group), canReply: false, unverified: true) {}
                        }
                        if t.unverified, !model.locked(group), let root = t.root {
                            HStack(spacing: 10) {
                                BusyButton {
                                    model.markNotSpam(t, in: group)
                                    dismiss()
                                } label: {
                                    Label("Not spam", systemImage: "checkmark.shield").frame(maxWidth: .infinity)
                                }
                                .buttonStyle(.bordered)
                                .tint(.green)
                                .accessibilityIdentifier("unverified-notspam")
                                BusyButton(role: .destructive) {
                                    let r = await model.deleteMailThread(root, in: group)
                                    if r == .done { dismiss() } else { failed = r }
                                } label: {
                                    Label("Delete", systemImage: "trash").frame(maxWidth: .infinity)
                                }
                                .buttonStyle(.bordered)
                                .tint(.red)
                                .accessibilityIdentifier("unverified-delete")
                            }
                        }
                    }
                    .padding()
                }
                .navigationTitle(t.subject.isEmpty ? "E-mail" : t.subject)
            } else {
                ContentUnavailableView("This e-mail is gone", systemImage: "envelope")
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .alert("Couldn't delete", isPresented: Binding(get: { failed != nil }, set: { if !$0 { failed = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(failed == .notAllowed ? "Only the channel's stewards and the belfry's admins can delete an e-mail thread. Nothing was deleted."
                                       : "The belfry didn't answer. Nothing was deleted.")
        }
    }

    private func why(_ t: InboxThread) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text("Unverified sender").font(.subheadline.weight(.semibold))
                Text("The address \(t.address) couldn't be checked. It may not be who it says.")
                    .font(.footnote).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("unverified-why")
    }
}
