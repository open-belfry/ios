import BelfryCore
import SwiftUI

// Typing indicators (SPEC 19.66; boards messages/typing-channel, typing-dm, typing-thread,
// typing-texts, typing-list, typing-setting). One line under the last message, above the composer,
// laid over the feed so it never moves it; three dots that animate in turn (still under Reduce
// Motion); "typing…" in a one-to-one conversation's row; Me → Privacy → "Show others when I'm typing".

@MainActor final class TypingCenter: ObservableObject {
    @Published private(set) var version = 0
    private var board = TypingBoard()
    private var senders = [String: TypingSender]()
    private var expiry: Task<Void, Never>?
    weak var model: AppModel?

    static let shareKey = "typing-share"
    /// The device's setting, on by default.
    static var share: Bool {
        get { UserDefaults.standard.object(forKey: shareKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: shareKey) }
    }

    private var now: TimeInterval { Date().timeIntervalSince1970 }

    func typers(_ place: String) -> [String] {
        if let s = model?.launch.screen, s.hasPrefix("typing") { return demo(place, s) }
        return board.typers(place, now: now)
    }

    // ---- sending ----------------------------------------------------------------------------------

    /// A keystroke in the composer of PLACE left TEXT in it.
    func key(place: String, text: String, restored: Bool = false, editing: Bool = false) {
        guard TypingCenter.share, let m = model, !m.isDemo, !m.guestReading else { return }
        var s = senders[place] ?? TypingSender()
        let out = s.key(text, now: now, restored: restored, editing: editing)
        senders[place] = s
        if let out { send(place, stop: out == .stop) }
    }

    /// The composer of PLACE was emptied without sending.
    func cleared(place: String) {
        guard TypingCenter.share, let m = model, !m.isDemo else { return }
        var s = senders[place] ?? TypingSender()
        let out = s.cleared(now: now)
        senders[place] = s
        if out == .stop { send(place, stop: true) }
    }

    /// The message went: it clears the indicator by itself.
    func sent(place: String) { senders[place]?.sent() }

    private func send(_ place: String, stop: Bool) {
        guard let m = model, let e = m.engine else { return }
        if place.hasPrefix("dm:") {
            let conv = String(place.dropFirst(3))
            Task { await m.dms?.sendTyping(in: conv, stop: stop) }
            return
        }
        // "h:<group>" or "h:<group>/e:<root>"
        let body = place.dropFirst(2)
        let parts = body.components(separatedBy: "/e:")
        let group = parts[0], root = parts.count > 1 ? parts[1] : nil
        if m.locked(group) { return }
        // a private group: kind 28572 with the group key held here, or nothing (docs/typing.md §7).
        // Private is decided from the log as it is now, off the main thread (`EncEngine.freshen`):
        // the screen's snapshot can be a moment behind, and typing must not slow the keyboard.
        let shownPrivate = m.derive.group(group).map { $0.isPod && $0.isPrivate } ?? false
        let enc = m.dms?.enc, me = m.me
        let tags = Typing.tags(group: group, root: root, stop: stop)
        Task.detached(priority: .utility) {
            let t: EventTemplate
            if shownPrivate || enc?.groupEncrypts(group) == true {
                let rumor = NostrEvent(pubkey: me, createdAt: .now, kind: Typing.kind, tags: tags, content: "")
                guard let sealed = enc?.typingForGroup(group, rumor: rumor) else { return }
                t = sealed
            } else {
                t = EventTemplate(kind: Typing.kind, content: "", tags: tags, createdAt: .now)
                if e.writeMode(t) != .plain { return }
            }
            guard let ev = await e.signTyping(t) else { return }
            await e.publishTyping(ev, to: .groups)
        }
    }

    // ---- receiving --------------------------------------------------------------------------------

    /// A kind 20100 from the groups relay or a 21059 wrap from the community relay.
    nonisolated func receive(_ ev: NostrEvent) {
        Task { @MainActor in
            guard let m = self.model else { return }
            if ev.kind == Typing.kind, let h = ev.tag("h") {
                // people not in the group (or removed) never show
                // and nothing in a private group (MSG-43: no typing where everything is encrypted)
                guard let g = m.derive.group(h), !(g.isPod && g.isPrivate), m.derive.inChannel(g, ev.pubkey) else { return }
                self.take(place: Typing.place(group: h, root: ev.tag("e")), author: ev.pubkey, createdAt: ev.createdAt, stop: Typing.isStop(ev.tags))
            } else if ev.kind == Enc.typing, let h = ev.tag("h") {
                // a private group's 28572: opened with its key held here, else dropped
                guard let g = m.derive.group(h), let o = m.dms?.enc?.openTyping(ev), m.derive.inChannel(g, o.seen.from) else { return }
                self.take(place: Typing.place(group: h, root: o.seen.root), author: o.seen.from, createdAt: o.seen.at, stop: o.seen.stop)
            } else if ev.kind == Typing.wrapKind || ev.kind == Enc.typing, let t = await m.dms?.openTyping(ev) {
                self.take(place: Typing.place(conv: t.conv), author: t.author, createdAt: t.createdAt, stop: t.stop)
            }
        }
    }

    private func take(place: String, author: String, createdAt: Int, stop: Bool) {
        guard let me = model?.me else { return }
        if board.event(place: place, author: author, createdAt: TimeInterval(createdAt), stop: stop, now: now, me: me) { changed() }
    }

    /// A message of AUTHOR landed in PLACE (or in any thread of the group, for a channel message).
    func message(place: String, author: String) {
        board.message(place: place, author: author)
        changed()
    }

    private func changed() {
        version += 1
        expiry?.cancel()
        let t = now
        board.prune(now: t)
        guard let next = board.nextExpiry(now: t) else { expiry = nil; return }
        let wait = max(0.05, next - t + 0.05)
        expiry = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self?.changed()
        }
    }

    /// The screenshots' made-up typers.
    private func demo(_ place: String, _ screen: String) -> [String] {
        guard let m = model else { return [] }
        let ana = Demo.signer("ana").pubkey, ben = Demo.signer("ben").pubkey, chloe = Demo.signer("chloe").pubkey
        switch screen {
        case "typingdm", "typinglist": return place.hasPrefix("dm:") && place.contains(ana) ? [ana] : []
        case "typingtwo": return place.hasPrefix("h:") && !place.contains("/e:") ? [ana, ben] : []
        case "typingmany": return place.hasPrefix("h:") ? [ana, ben, chloe] : []
        default: return place.hasPrefix("h:") && m.isDemo ? [ana] : []
        }
    }
}

/// The words for who writes (boards messages/writing-*, Messages v32; Xavier, 2026-12-07: "like
/// WhatsApp"): one "Lina Moreau is writing…", two "Lina and Ben are writing…", more "3 people are
/// writing…".
enum WritingWords {
    @MainActor static func line(_ model: AppModel, _ who: [String]) -> String {
        switch who.count {
        case 0: return ""
        case 1: return model.name(who[0]) + " is writing…"
        case 2: return model.firstName(who[0]) + " and " + model.firstName(who[1]) + " are writing…"
        default: return "\(who.count) people are writing…"
        }
    }

    @MainActor static func list(_ model: AppModel, _ who: [String], oneToOne: Bool) -> String {
        if who.isEmpty { return "" }
        if oneToOne { return "writing…" }
        switch who.count {
        case 1: return model.firstName(who[0]) + " is writing…"
        case 2: return model.firstName(who[0]) + " and " + model.firstName(who[1]) + " are writing…"
        default: return "\(who.count) people are writing…"
        }
    }

    @MainActor static func names(_ model: AppModel, _ who: [String]) -> String {
        if who.count <= 2 { return who.map(model.name).joined(separator: ", ") }
        return who.prefix(2).map(model.name).joined(separator: ", ") + " +\(who.count - 2)"
    }
}

/// A header's second line: who writes here, in blue, in place of what it shows otherwise.
struct WritingSwitch<Idle: View>: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject var center: TypingCenter
    let place: String
    /// A person's conversation says only "writing…".
    var short = false
    var font: Font = .caption2.weight(.medium)
    @ViewBuilder var idle: () -> Idle

    var body: some View {
        let who = center.typers(place)
        if who.isEmpty { idle() } else {
            Text(short ? "writing…" : WritingWords.line(model, who))
                .font(font).foregroundStyle(.blue).lineLimit(1)
                .accessibilityIdentifier("writing-header")
        }
    }
}

/// A Messages-list row's second line: blue "writing…" when someone writes in PLACE, else IDLE.
/// Observes TypingCenter directly so typing redraws the row without bumping AppModel.version.
struct WritingRowSwitch<Idle: View>: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject var center: TypingCenter
    let place: String
    let oneToOne: Bool
    @ViewBuilder var idle: () -> Idle

    var body: some View {
        let who = center.typers(place)
        if who.isEmpty { idle() } else {
            Text(WritingWords.list(model, who, oneToOne: oneToOne))
                .font(.subheadline.weight(.medium)).foregroundStyle(.blue).lineLimit(1)
                .accessibilityIdentifier("row-typing")
        }
    }
}

/// Draws CONTENT knowing whether someone writes in PLACE (redrawn when that changes).
struct WritingGate<Content: View>: View {
    @ObservedObject var center: TypingCenter
    let place: String
    @ViewBuilder var content: (Bool) -> Content
    var body: some View { content(!center.typers(place).isEmpty) }
}

/// Inline feed writing bubble (canvas msgf_writing-dm, msgf_writing-channel, msgf_writing-channel-several):
/// collapses to zero height when nobody writes; in a 1:1 DM shows an iOS Messages-style incoming grey
/// pill bubble with three bouncing 8pt dots; in channels/group DMs shows full avatar(s), writer name(s),
/// and the bouncing dots pill where the next message will appear.
struct TypingBubble: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject var center: TypingCenter
    let place: String
    var faces = true
    var onAppearChange: ((Bool) -> Void)? = nil
    @State private var said = ""

    var body: some View {
        let who = center.typers(place)
        let line = WritingWords.line(model, who)
        SwiftUI.Group {
            if !who.isEmpty {
                if faces {
                    HStack(alignment: .top, spacing: 10) {
                        if who.count == 1 {
                            Avatar(pubkey: who[0], size: 36)
                        } else {
                            ZStack {
                                Avatar(pubkey: who[0], size: 24)
                                    .overlay(Circle().strokeBorder(Color(.systemBackground), lineWidth: 2))
                                    .frame(width: 36, height: 36, alignment: .topLeading)
                                Avatar(pubkey: who[1], size: 24)
                                    .overlay(Circle().strokeBorder(Color(.systemBackground), lineWidth: 2))
                                    .frame(width: 36, height: 36, alignment: .bottomTrailing)
                            }
                            .frame(width: 36, height: 36)
                        }
                        VStack(alignment: .leading, spacing: 4) {
                            Text(WritingWords.names(model, who))
                                .font(.subheadline.weight(.semibold))
                                .lineLimit(1)
                            TypingDots()
                                .padding(.horizontal, 12)
                                .padding(.vertical, 10)
                                .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.vertical, 4)
                } else {
                    HStack {
                        TypingDots()
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)
                            .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                        Spacer(minLength: 0)
                    }
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(line)
        .accessibilityHidden(who.isEmpty)
        .accessibilityIdentifier("typing-line")
        .onChange(of: !who.isEmpty) { _, active in onAppearChange?(active) }
        .onChange(of: line) { _, l in
            guard !l.isEmpty, l != said else { return }
            said = l
            let a = NSAttributedString(string: l, attributes: [.accessibilitySpeechAnnouncementPriority: UIAccessibilityPriority.low])
            UIAccessibility.post(notification: .announcement, argument: a)
        }
    }
}

/// Three 8pt dots that smoothly bounce and brighten in a 1.2s wave (canvas msgf_writing-dm .bdots);
/// still when the system asks for reduced motion.
struct TypingDots: View {
    @Environment(\.accessibilityReduceMotion) private var still
    var body: some View {
        TimelineView(.animation(paused: still)) { ctx in
            let now = ctx.date.timeIntervalSinceReferenceDate
            HStack(spacing: 4) {
                ForEach(0..<3, id: \.self) { i in
                    let phase = ((now - Double(i) * 0.15).truncatingRemainder(dividingBy: 1.2) + 1.2)
                        .truncatingRemainder(dividingBy: 1.2) / 1.2
                    // 0..0.6 smooth sine arch peaking at 0.3, resting 0.6..1.0 (matches CSS @keyframes bd)
                    let wave: Double = (still || phase >= 0.6) ? 0 : sin((phase / 0.6) * .pi)
                    Circle()
                        .fill(Color(uiColor: .secondaryLabel))
                        .frame(width: 8, height: 8)
                        .opacity(still ? 0.55 : (0.35 + 0.65 * wave))
                        .offset(y: still ? 0 : CGFloat(-3.0 * wave))
                }
            }
            .frame(height: 20)
        }
        .accessibilityHidden(true)
    }
}

/// Me → Privacy: "Show others when I'm typing", per device.
struct PrivacyScreen: View {
    @EnvironmentObject var model: AppModel
    @State private var share = TypingCenter.share
    var body: some View {
        Form {
            // canvas messages/ticks-setting: on by default, off works both ways (docs/receipts.md §5)
            Section {
                Toggle("Read receipts", isOn: Binding(get: { model.receiptSettings.readReceipts }, set: { model.setReadReceipts($0) }))
                    .tint(Theme.toggle)
                    .accessibilityIdentifier("receipts-toggle")
            } footer: {
                Text("People see when you read their messages, and you see when they read yours (blue ticks).")
            }
            Section {
                Toggle("Show others when I'm typing", isOn: $share)
                    .tint(Theme.toggle)
                    .accessibilityIdentifier("typing-toggle")
            } footer: {
                Text("When this is off, this phone doesn't tell anyone you're typing. You still see when others are.")
            }
            // messages/outside-privacy: only where the belfry has outside messages for me
            if model.outsideHere { OutsidePrivacySection() }
        }
        .navigationTitle("Privacy")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: share) { _, v in TypingCenter.share = v }
    }
}
