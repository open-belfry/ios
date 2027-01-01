import BelfryCore
import SwiftUI

// A thread in a direct message (canvas one-shape/dm-thread, 2026-11-22; one-shape.md §3): Reply
// on a message opens it. Two header lines only: the beginning of the message that started it,
// then the icon row (👥 people · 💬 replies). The message on top, the replies below, then "Reply
// in the thread". A reply is a kind 14 with ["e", root, "", "root"], wrapped like any other 14.

struct DmThreadRoute: Hashable, Identifiable {
    let conv: String
    let root: String
    var id: String { conv + "/" + root }
}

/// "2 replies" under a message that has a thread, with the faces of who replied.
struct RepliesLine: View {
    let dm: Dm
    let replies: [Dm]
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            HStack(spacing: 6) {
                Image(systemName: "bubble.left.and.bubble.right").imageScale(.small)
                Text(replies.count == 1 ? "1 reply" : "\(replies.count) replies").fontWeight(.semibold)
                Image(systemName: "chevron.right").font(.caption2.weight(.bold)).foregroundStyle(.tertiary)
            }
            .font(.caption)
            .foregroundStyle(Color.brand)
            .padding(.horizontal, 10)
            .frame(minHeight: 32)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .frame(maxWidth: .infinity, alignment: dm.mine ? .trailing : .leading)
        .accessibilityIdentifier("dm-replies")
    }
}

struct DmThreadView: View {
    @EnvironmentObject var model: AppModel
    let conv: String
    let root: String
    @State private var error: String?
    @State private var recordingHere = false
    @State private var sending = 0

    var body: some View {
        let _ = model.version
        let list = model.dms?.thread(conv) ?? []
        let top = list.first { $0.rid == root }
        let replies = list.filter { $0.root == root && $0.rid != root }
        let locked = model.lockedHere(conv)
        ScrollViewReader { proxy in
            ScrollView {
                // MSG-107: the date line between days
                let dayStarts = DayStarts.of(([top].compactMap { $0 } + replies).map { ($0.rid, $0.at) })
                LazyVStack(alignment: .leading, spacing: 10) {
                    if let top {
                        if dayStarts.contains(top.rid) { DaySeparator(at: top.at) }
                        Bubble(dm: top)
                        Text(replies.count == 1 ? "1 reply" : "\(replies.count) replies")
                            .font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.vertical, 4)
                            .overlay(alignment: .bottom) { Divider() }
                    }
                    ForEach(replies) { d in
                        if dayStarts.contains(d.rid) { DaySeparator(at: d.at) }
                        Bubble(dm: d)
                    }
                }
                .padding()
                Color.clear.frame(height: 1).id("thread-end")
            }
            .defaultScrollAnchor(.bottom)
            .onChange(of: replies.count) { _, _ in DispatchQueue.main.async { withAnimation(.snappy) { proxy.scrollTo("thread-end", anchor: .bottom) } } }
        }
        .scrollDismissesKeyboard(.interactively)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                OneHeader(title: DmThreadView.title(model.derive.shownWords(top?.text ?? "")), items: items(replies), chevron: false)
                    .allowsHitTesting(false)
                    .accessibilityIdentifier("dm-thread-header")
            }
        }
        .onAppear { model.markConversationRead(conv) }
        .bottomBar {
            if locked {
                Text("You can write here once this device is added.")
                    .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, 16).padding(.vertical, 14)
                    .composerBackground(compact: false)
            } else {
                composer
            }
        }
    }

    /// The beginning of the message that started the thread (thread names: not in this version).
    static func title(_ text: String) -> String {
        let one = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        return one.count > 34 ? String(one.prefix(33)).trimmingCharacters(in: .whitespaces) + "…" : one
    }

    private func items(_ replies: [Dm]) -> [HeaderItem] {
        let people = MailThreads.peers(conv).filter { $0 != model.me }.count + 1
        return [HeaderItem(key: "people", icon: "person.2", text: "\(people)", label: "\(people) people"),
                HeaderItem.count("comments", "bubble.left", replies.count, "reply", "replies")].compactMap { $0 }
    }

    /// The one composer (UI-84): @ people (text only, never a p tag in a rumor), # channels, its
    /// draft, and files (kind 15 with the root's e, the caption a kind 14 with the same e).
    private var composer: some View {
        Composer(group: "", placeholder: "Reply in the thread", draftKey: "dt:\(conv):\(root)", typing: false,
                 mentionable: MailThreads.peers(conv), attach: AnyView(DmAttach(conv: conv, error: $error, recording: $recordingHere, root: root)),
                 record: { hideKeyboard(); recordingHere = true },
                 preview: .off, fieldId: "dm-thread-field",
                 above: AnyView(Group {
                     if let error { Text(error).font(.caption).foregroundStyle([DirectMessages.cantCheck, Sealed.tooLong].contains(error) ? Color.secondary : Color.red).multilineTextAlignment(.center) }
                 })) { t, files, _ in send(t, files) }
            .sensoryFeedback(.impact(weight: .light), trigger: sending)
    }

    /// The text leaves the box at once (a double tap can't send twice); a refusal puts it back.
    private func send(_ typed: String, _ attached: [Attachment]) {
        let t = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        let files = OutgoingFile.from(attached)
        guard !t.isEmpty || !files.isEmpty, let dms = model.dms else { return }
        error = nil
        sending += 1
        let owner = model.fieldOwner
        Task {
            do {
                if files.isEmpty { try await dms.send(t, in: conv, root: root) }
                else { try await dms.sendFiles(files, caption: t.isEmpty ? nil : t, in: conv, root: root, guest: model.derive.maybeGuest) }
            } catch {
                model.putBack(t, "dt:\(conv):\(root)", owner)
                self.error = (error as? BelfryError)?.errorDescription ?? "Not sent. Try again."
            }
        }
    }
}
