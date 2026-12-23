import BelfryCore
import SwiftUI

// Buttons on a message (SPEC 19.36, collective-belfry docs/actions.md): native bordered buttons
// under the text (primary = prominent, danger = destructive), all locked with a spinner after a
// tap until the answer (or 20 s: "No answer yet."), my answer as a line under them, and for
// everyone the closing answer instead of the buttons. The press is published at once, not
// through the outbox.

struct MessageButtonsView: View {
    @EnvironmentObject var model: AppModel
    let m: Message
    let group: String
    /// In a channel's feed (MSG-113, Xavier 2026-12-22: "to avoid overwhelming the interface"): no
    /// buttons, only a finished action's words; the buttons show when the message is opened.
    var feed = false
    @State private var sending: String?
    @State private var unsent = false
    @State private var asking: MessageButton?
    /// The ⓘ of "Waiting for a decision" was tapped.
    @State private var whoDecides = false
    /// Bumped when a press's 20 seconds are up, so the view reads the state again.
    @State private var waited = 0

    var body: some View {
        let d = model.derive
        let buttons = d.buttons(m)
        let state = buttons.isEmpty ? ButtonState() : d.buttonState(m)
        // the belfry's own actions are decided by its stewards (docs/actions.md): everyone reads
        // that it waits, only a steward gets the buttons
        let belfrys = !buttons.isEmpty && buttons.allSatisfy(\.isBelfry)
        let onlyClose = belfrys && buttons.allSatisfy { $0.action == Buttons.requestClose }
        // the belfry's stewards (belfry.json `admins`, without agents) decide all three known
        // actions. The buttons are hidden only when that is certain: the list is here and I am not
        // in it; not loaded: shown as before.
        let stewards = d.communityAdmins.filter { !d.isAgent($0) }
        let mayDecide = !belfrys || stewards.isEmpty || stewards.contains(model.me)
        // an action this app doesn't know: the line, no ⓘ (who decides it is not known here)
        let known = buttons.allSatisfy(\.known)
        if belfrys, !state.closed {
            Button { hideKeyboard(); whoDecides = true } label: {
                HStack(spacing: 4) {
                    Text(onlyClose ? "Open" : "Waiting for a decision")
                    if known { Image(systemName: "info.circle") }
                }
                .font(.footnote).foregroundStyle(.secondary)
                .padding(.vertical, 4).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!known)
            .accessibilityHint(known ? "Says who can decide" : "")
            .accessibilityIdentifier("buttons-waiting")
            .sheet(isPresented: $whoDecides) {
                WhoDecidesSheet(onlyClose: onlyClose, opened: !feed)
            }
            // screenshots: the sheet of the request that waits for a decision
            .task {
                guard model.launch.screen == "waitingsheet", feed, !onlyClose else { return }
                try? await Task.sleep(for: .seconds(2))
                whoDecides = true
            }
        }
        if !buttons.isEmpty, feed, !state.closed {
            // my own press that failed: a short line for me, without the reason (it is in the
            // opened message, with another try)
            if state.mine?.status == .error, let b = buttons.first(where: { $0.id == state.mine?.button }) {
                Label("Couldn't " + b.label.prefix(1).lowercased() + String(b.label.dropFirst()), systemImage: "exclamationmark.circle")
                    .font(.footnote).foregroundStyle(.red)
                    .accessibilityIdentifier("buttons-failed-short")
            }
        } else if !buttons.isEmpty, state.closed || mayDecide {
            let st = state
            let _ = waited
            let now = Int.now
            VStack(alignment: .leading, spacing: 6) {
                if st.closed {
                    // "✓ Approved by …" in green, "× Closed by …" in grey; opened: its time after it
                    let tone = st.closedTone(buttons)
                    let words = st.closedLine + (feed ? "" : (st.closedAt.map { " · " + Format.time($0) } ?? ""))
                    SwiftUI.Group {
                        // a press this phone doesn't know: the words alone, no mark
                        if tone == .unknown { Text(words) } else { Label(words, systemImage: tone == .good ? "checkmark" : "xmark") }
                    }
                    .font(.footnote).foregroundStyle(tone == .good ? Color.green : Color.secondary)
                    .accessibilityIdentifier("buttons-closed")
                } else {
                    let locked = sending != nil || st.locked(now: now) || model.locked(group)
                    FlowRow(spacing: 8) {
                        ForEach(buttons) { b in button(b, st: st, locked: locked, now: now) }
                    }
                    if buttons.contains(where: { !$0.known }) {
                        Text(Buttons.unknownActionText).font(.caption).foregroundStyle(.secondary)
                    }
                    if unsent {
                        Label(Buttons.unsentText, systemImage: "exclamationmark.circle").font(.footnote).foregroundStyle(.red)
                    } else if let mine = st.mine {
                        result(mine, timedOut: st.timedOut(now: now))
                    }
                }
            }
            .padding(.top, 2)
            .task(id: st.mine?.press) {
                // the 20 seconds of my latest press: then "No answer yet." and the buttons unlock
                guard let p = st.mine, p.status == .waiting else { return }
                let left = Buttons.answerWait - (Int.now - p.pressedAt)
                guard left > 0 else { return }
                try? await Task.sleep(nanoseconds: UInt64(left) * 1_000_000_000 + 200_000_000)
                waited += 1
            }
            .confirmationDialog(asking.map { Buttons.confirmParts(question($0)).title } ?? "", isPresented: Binding(get: { asking != nil }, set: { if !$0 { asking = nil } }),
                                titleVisibility: .visible, presenting: asking) { b in
                Button(verb(b), role: b.style == .danger ? .destructive : nil) { press(b) }
                Button("Cancel", role: .cancel) {}
            } message: { b in
                Text(Buttons.confirmParts(question(b)).detail)
            }
            .onAppear {
                // the screenshot job: the question of the one open request card
                if model.launch.screen == "reqcloseconfirm", !feed, !st.closed, let b = buttons.first(where: { $0.action == Buttons.requestClose }) {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { asking = b }
                }
            }
        }
    }

    @ViewBuilder
    func button(_ b: MessageButton, st: ButtonState, locked: Bool, now: Int) -> some View {
        let spinning = sending == b.id || (st.locked(now: now) && st.mine?.button == b.id)
        let label = HStack(spacing: 6) {
            Text(spinning ? (Buttons.busyLabel(b.action) ?? b.label) : b.label).lineLimit(1)
            if spinning { ProgressView().controlSize(.mini) }
        }
        SwiftUI.Group {
            if b.style == .primary {
                // the app's own filled button: its text reads on the tint in dark mode too
                // (borderedProminent drew white on white there)
                Button(role: nil) { tap(b) } label: { label }.buttonStyle(.brand)
            } else {
                Button(role: b.style == .danger ? .destructive : nil) { tap(b) } label: { label }.buttonStyle(.bordered)
            }
        }
        .controlSize(.small)
        .disabled(locked || !b.known)
        .accessibilityIdentifier("button-" + b.id)
    }

    @ViewBuilder
    func result(_ mine: ButtonState.Mine, timedOut: Bool) -> some View {
        switch mine.status {
        case .ok:
            if !mine.text.isEmpty { Label(mine.text, systemImage: "checkmark").font(.footnote).foregroundStyle(.secondary) }
        case .error:
            Label(mine.text, systemImage: "exclamationmark.circle").font(.footnote).foregroundStyle(.red)
                .accessibilityIdentifier("buttons-error")
        case .waiting:
            if timedOut { Text(Buttons.timeoutText).font(.footnote).foregroundStyle(.secondary) }
        }
    }

    func question(_ b: MessageButton) -> String {
        if b.isBelfry { return Buttons.confirmText(b.action, domain: model.config.domain,
                                                          paths: m.ev.tags.compactMap { $0.count >= 2 && $0[0] == "path" ? $0[1] : nil }) ?? b.label + "?" }
        return b.label + "?"
    }

    func verb(_ b: MessageButton) -> String { b.isBelfry ? Buttons.confirmVerb(b.action) : b.label }

    func tap(_ b: MessageButton) {
        // a reading guest: the Join sheet (SPEC 19.26)
        if model.guestReading { model.joinAsked = true; return }
        hideKeyboard()
        if b.isBelfry || b.style == .danger { asking = b } else { press(b) }
    }

    func press(_ b: MessageButton) {
        guard sending == nil else { return }
        sending = b.id
        unsent = false
        Task { @MainActor in
            let ok = await model.pressButton(m, in: group, b)
            sending = nil
            unsent = !ok
        }
    }
}

extension AppModel {
    /// Publishes my press of B on M at once (not through the outbox): false when it couldn't be sent.
    func pressButton(_ m: Message, in group: String, _ b: MessageButton) async -> Bool {
        guard let engine else { return false }
        let d = Buttons.press(messageId: m.ev.id, author: m.ev.pubkey, group: group, button: b.id)
        let encrypted = engine.writeMode(EventTemplate(kind: d.kind, content: d.content, tags: d.tags, createdAt: 0)) == .enc
        guard let press = try? await engine.publishNow(d) else { return false }
        // §24 (format 3): a belfry: action pressed in a private group also goes to the groups key,
        // as a people conversation it can read (the belfry acts on it)
        if encrypted, b.isBelfry, !((try? await pressToGroupsKey(press, m.ev, b)) ?? false) { return false }
        if isDemo { demoAnswer(m, group: group, b, press: press) }
        return true
    }

    /// §24: the press as a people message to the groups key: the message it is on (its files'
    /// decryption keys left out), the press's id, the button and the message's kind.
    private func pressToGroupsKey(_ press: NostrEvent, _ e: NostrEvent, _ b: MessageButton) async throws -> Bool {
        guard let enc = encEngine, let engine, let gk = config.groupsKeyHex ?? groupsKey, isHex64(gk) else { return false }
        let tags = e.tags.map { t in t.first == "imeta" ? t.enumerated().filter { $0.offset == 0 || !($0.element.hasPrefix("decryption-key ") || $0.element.hasPrefix("decryption-nonce ")) }.map(\.element) : t }
        let body: [String: Any] = ["id": e.id, "pubkey": e.pubkey, "created_at": e.createdAt, "kind": e.kind, "content": e.content, "tags": tags]
        guard let data = try? JSONSerialization.data(withJSONObject: body, options: [.sortedKeys, .withoutEscapingSlashes]), let content = String(data: data, encoding: .utf8) else { return false }
        let bt = e.tags.first { $0.count > 1 && $0[0] == "button" && $0[1] == b.id } ?? ["button", b.id]
        let rTags = press.tags.filter { $0.first != "p" } + [["p", gk], ["e", press.id, "", "press"], bt, ["k", String(e.kind)]]
        let rumor = Enc.withId(NostrEvent(pubkey: me, createdAt: press.createdAt, kind: press.kind, tags: rTags, content: content))
        guard let out = try await enc.encrypt(rumor, people: [gk]) else { return false }
        for ev in out.events { try await engine.publishSigned(ev, .main); enc.confirmed(ev.id) }
        return true
    }

    /// The demo's belfry (or the message's made-up author) answers a moment later.
    private func demoAnswer(_ m: Message, group: String, _ b: MessageButton, press: NostrEvent) {
        let who: LocalSigner
        if b.isBelfry { who = Demo.signer("groups") }
        else if let k = (Demo.people.map { $0.0 } + ["helper"]).first(where: { Demo.signer($0).pubkey == m.ev.pubkey }) { who = Demo.signer(k) }
        else { return }
        let publish = b.action == Buttons.websitePublish
        let close = b.action == Buttons.requestClose
        var tags: [Tag] = [["L", Buttons.resultNS], ["l", "ok", Buttons.resultNS], ["e", m.ev.id], ["press", press.id], ["p", press.pubkey], ["h", group]]
        if publish || close { tags.append(["closed", "1"]) }
        let text = publish ? "Published by \(realNameOrKey(me))." : close ? "Closed by \(realNameOrKey(me))." : "Noted."
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
            guard let self, let e = try? who.signNow(EventTemplate(kind: 1985, content: text, tags: tags, createdAt: Int.now)) else { return }
            self.engine?.add([e], verify: false)
        }
    }
}


/// MSG-113 (board channels/actions-waiting-sheet): who can decide, by role and by name; a tap on
/// a steward opens their profile; a steward reads "That includes you".
struct WhoDecidesSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let onlyClose: Bool
    /// The message is open already: nothing to open.
    let opened: Bool
    var body: some View {
        let d = model.derive
        let stewards = d.communityAdmins.filter { !d.isAgent($0) }.sorted { a, b in
            if (a == model.me) != (b == model.me) { return b == model.me }
            return d.displayName(a).localizedCaseInsensitiveCompare(d.displayName(b)) == .orderedAscending
        }
        let name = model.config.name.isEmpty ? "this community" : model.config.name
        NavigationStack {
            List {
                Section {
                    ForEach(stewards, id: \.self) { pk in
                        Button {
                            dismiss()
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { model.openProfile = pk }
                        } label: {
                            HStack(spacing: 12) {
                                Avatar(pubkey: pk, size: 32)
                                // my own name, not "You": the line already says "(you)"
                                Text(pk != model.me ? model.name(pk) : d.realName(pk).isEmpty ? "You" : d.realName(pk) + " (you)").foregroundStyle(.primary)
                                Spacer(minLength: 0)
                                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                } header: {
                    Text("A steward of \(name) can \(onlyClose ? "close this" : "approve or decline this"):").textCase(nil)
                } footer: {
                    if stewards.contains(model.me) {
                        Text(opened ? "That includes you." : "That includes you. Open the message to decide.")
                    }
                }
            }
            .navigationTitle(onlyClose ? "Open" : "Waiting for a decision")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
    }
}
