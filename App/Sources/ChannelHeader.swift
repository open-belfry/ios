import BelfryCore
import SwiftUI

// One shape's header for a channel, a group and a thread (canvas one-shape/anatomy,
// inbox-channel; 2026-11-22): line 1 the title, line 2 the icon row (OneShapeUI.swift). A
// channel's row: 👥 people · 📌 pinned · ✓ open to-dos · 📁 files · 📅 upcoming events, each left
// out at 0, no message count. A channel that takes e-mails from anyone leads in the accent colour
// with ✉ n open and 👤 n on me (only while some are open). A thread: 👥 people · 💬 replies.
// The pull-down of an inbox channel starts with the "E-mails · n open" row (EmailsScreen).

enum ChannelHeaderItems {
    @MainActor static func items(_ model: AppModel, _ id: String) -> [HeaderItem] {
        let d = model.derive
        let g = model.group(id)
        let c = model.channelCounts(id)
        var out = [HeaderItem]()
        if d.isInbox(g) {
            let open = d.shownMailThreads(id).filter { $0.state.status == .open }
            let mine = open.filter { $0.state.assignee == model.me }.count
            if !open.isEmpty {
                out.append(HeaderItem(key: "lead", icon: "envelope", text: "\(open.count) open",
                                      label: "\(open.count) open e-mail\(open.count == 1 ? "" : "s")", accent: true))
                if mine > 0 {
                    out.append(HeaderItem(key: "owner", icon: "person", text: "\(mine) on you",
                                          label: "\(mine) e-mail\(mine == 1 ? "" : "s") on you", accent: true))
                }
            }
        }
        // (a channel stands in Town, whose bar says it)
        if g?.isPod == true, let c = model.writesIn { out.append(HeaderItem(key: "community", icon: nil, text: c, label: "In " + c)) }
        // EV-96 (Xavier, 21 Dec: a header said 11 members, Members said 3): a GROUP's number is its
        // own people, the number Members shows. The larger of members and admins counted everyone
        // who may run the group from outside (the belfry's admins hold the role in every group).
        let people = g?.isPod == true ? c.members : max(c.members, g?.admins.count ?? 0)
        if let p = HeaderItem.count("people", "person.2", people, "person", "people") { out.append(p) }
        if let p = HeaderItem.count("pinned", "pin", c.pins, "pinned", "pinned") { out.append(p) }
        if let p = HeaderItem.count("todos", "checkmark.circle", c.todos - c.todosDone, "open to-do", "open to-dos") { out.append(p) }
        if let p = HeaderItem.count("files", "folder", c.files, "file", "files") { out.append(p) }
        if let p = HeaderItem.count("events", "calendar", c.events, "upcoming event", "upcoming events") { out.append(p) }
        return out
    }

    /// A thread: the people in it and its replies.
    @MainActor static func thread(_ model: AppModel, group: String, root: String) -> [HeaderItem] {
        let d = model.derive
        let replies = d.threadReplies(group, root)
        var people = Set(replies.map(\.pubkey))
        if let r = d.message(group, root) { people.insert(r.pubkey) }
        return [HeaderItem.count("people", "person.2", people.count, "person", "people"),
                HeaderItem.count("comments", "bubble.left", replies.count, "reply", "replies")].compactMap { $0 }
    }

    /// A thread's title: the beginning of its first message (thread names: not in this version).
    @MainActor static func threadTitle(_ model: AppModel, group: String, root: String) -> String {
        guard let r = model.derive.message(group, root) else { return "Thread" }
        // a mention reads as its name, never "@…" (Xavier's recording, 2026-12-07)
        let d = model.derive
        let base = !r.text.isEmpty ? mentionNames(d, Markdown.beforeFold(r.text)) : r.media.isEmpty ? "" : "a photo"
        // its first line, as plain words: no Markdown marks in a bar (Xavier, 2026-12-22)
        let first = base.split(whereSeparator: \.isNewline).first { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.map(String.init) ?? ""
        let line = d.plainLine(first)
        let cut = line.count > 80 ? String(line.prefix(80)).trimmingCharacters(in: .whitespaces) + "…" : line
        return cut.isEmpty ? "Thread" : cut
    }

    private static let mentionRx = Rx("nostr:(npub1[02-9ac-hj-np-z]{58})")

    /// TEXT with each mention as "@Name" (a person without a name here stays "@…").
    @MainActor static func mentionNames(_ d: Derive, _ text: String) -> String {
        let ms = mentionRx.matches(text)
        if ms.isEmpty { return text }
        var out = text
        for m in ms {
            guard let n = m[1], let pk = Bech32.pubkey(npub: n) else { continue }
            let name = d.realName(pk)
            if !name.isEmpty { out = out.replacingOccurrences(of: "nostr:" + n, with: "@" + name) }
        }
        return out
    }
}

/// E-mails (pushed from an inbox channel's pull-down): its threads like to-dos, Open / Mine /
/// Answered / Closed; each row has the subject, sender, time and who has it; Claim takes one tap.
enum MailAssign {
    /// CH-92 (shared ruling): anyone who can write in the channel assigns an inbound e-mail, to
    /// anyone in the channel, as for to-dos (not only the inbox team).
    @MainActor static func mayAssign(_ model: AppModel, _ group: String) -> Bool {
        guard let g = model.derive.group(group) else { return false }
        return !model.locked(group) && !model.guestReading && !model.derive.readOnlyClosed(g) && !model.derive.needsJoinBar(g)
    }

    /// "Has 2 e-mails here" (open threads in GROUP), nil for none.
    static func hasWords(_ d: Derive, _ group: String, _ pk: String) -> String? {
        let n = d.shownMailThreads(group).filter { $0.state.status == .open && $0.state.assignee == pk }.count
        return n == 0 ? nil : n == 1 ? "Has 1 e-mail here" : "Has \(n) e-mails here"
    }

    /// Who has a thread, since when, by whom: the newest "assigned" label that put it on them.
    static func state(_ d: Derive, _ group: String, _ t: InboxThread) -> AssignState {
        guard let who = t.state.assignee else { return AssignState() }
        let last = d.mailActivity(group, t).filter { $0.value == "assigned" && $0.assignee == who }.max { $0.at < $1.at }
        return AssignState(who: who, since: last?.at, by: last.flatMap { $0.by == who ? nil : $0.by })
    }
}

struct EmailsScreen: View {
    @EnvironmentObject var model: AppModel
    let id: String
    let open: (String) -> Void
    @State private var tab: Tab = .open
    @State private var assigning: InboxThread?

    enum Tab: String, CaseIterable, Identifiable {
        case open = "Open", mine = "Mine", answered = "Answered", closed = "Closed"
        var id: String { rawValue }
    }

    var body: some View {
        let _ = model.version
        let all = model.derive.shownMailThreads(id).sorted { $0.last > $1.last }
        let shown = all.filter { pick($0, tab) }
        List {
            Section {
                Picker("Show", selection: $tab) {
                    ForEach(Tab.allCases) { t in
                        let n = all.filter { pick($0, t) }.count
                        Text(n > 0 && (t == .open || t == .mine) ? "\(t.rawValue) \(n)" : t.rawValue).tag(t)
                    }
                }
                .pickerStyle(.segmented)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
            }
            Section {
                if shown.isEmpty {
                    Text("Nothing here.").foregroundStyle(.secondary)
                }
                ForEach(shown) { t in row(t) }
            }
        }
        .navigationTitle("E-mails")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $assigning) { t in
            AssignPickerSheet(subtitle: t.subject.isEmpty ? "(no subject)" : t.subject, group: id, current: t.state.assignee,
                              secondary: { pk in MailAssign.hasWords(model.derive, id, pk) },
                              assign: { pk in if let root = t.root, t.state.assignee != pk { model.assignCard(root, in: id, to: pk) } })
        }
    }

    private func pick(_ t: InboxThread, _ tab: Tab) -> Bool {
        switch tab {
        case .open: return t.state.status == .open
        case .mine: return t.state.status == .open && t.state.assignee == model.me
        case .answered: return t.state.status == .waiting
        case .closed: return t.state.status == .closed
        }
    }

    private func row(_ t: InboxThread) -> some View {
        let from = t.name.isEmpty ? t.address : t.name
        return HStack(alignment: .center, spacing: 10) {
            Button { open(t.id) } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(t.subject.isEmpty ? "(no subject)" : t.subject).font(.body.weight(.semibold)).lineLimit(1)
                    Text(from + " · " + Format.short(t.last)).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                    HStack(spacing: 6) {
                        if let a = t.state.assignee { Avatar(pubkey: a, size: 16) }
                        Text(owner(t)).font(.footnote).foregroundStyle(t.state.assignee == nil ? .secondary : .primary).lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("email-open")
            Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary).accessibilityHidden(true)
        }
        // CH-92: no Claim button; right swipe: Me, further: Someone else… (as a to-do)
        .assignSwipe(t.root != nil && t.state.status != .closed && MailAssign.mayAssign(model, id),
                     me: { if let root = t.root { model.assignCard(root, in: id, to: model.me) } },
                     someoneElse: { assigning = t })
    }

    private func owner(_ t: InboxThread) -> String {
        guard let a = t.state.assignee else { return "Nobody has it yet" }
        return a == model.me ? "You have it" : "\(model.name(a)) has it"
    }
}
