import BelfryCore
import SwiftUI

// CH-96 (Xavier, 2026-12-07 and 2026-12-08): an e-mail whose sender could not be checked never
// shows in the channel; it is only in the channel's menu, under "Unverified senders" (canvas
// email/unverified-menu, -list, -thread). The list, and one of them opened: the e-mail, why it is
// here, Delete for those who may. No conversation and no reply there.
// Not built: "Move to #channel" (the board has it; nothing on the wire says a thread was accepted
// yet: asked of the lead).

struct UnverifiedKey: Hashable, Identifiable {
    let thread: String
    var id: String { thread }
}

/// The channel's unverified e-mails, newest first.
struct UnverifiedScreen: View {
    @EnvironmentObject var model: AppModel
    let id: String
    @State private var open: UnverifiedKey?

    var body: some View {
        let _ = model.version
        let d = model.derive
        let list = d.unverifiedMail(id)
        let name = model.group(id).map { "#" + $0.label } ?? "the channel"
        List {
            Section {
                if list.isEmpty { Text("Nothing here.").foregroundStyle(.secondary) }
                ForEach(list) { t in
                    Button { open = UnverifiedKey(thread: t.id) } label: {
                        HStack(spacing: 10) {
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
                }
            } footer: {
                Text("The sender's address couldn't be checked, so these aren't in \(name). "
                     + (d.canAdmin(id) ? "Open one to read it or delete it." : "Open one to read it."))
            }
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
            if let t = d.mailThread(group, of: threadId) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        why(t)
                        ForEach(t.mails, id: \.m.id) { it in
                            MailCard(it: it, alias: d.mailLocal(group), canReply: false) {}
                        }
                        if d.canAdmin(group), !model.locked(group), let root = t.root {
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
