import BelfryCore
import SwiftUI

// The views of JoinRequests.swift: a request as a message row (with the swipes), the 👍 chip and
// who vouched, the opened request (Accept / Decline there only), the Undo bar, the accepted row.

/// One request in a list: the face, who and what they ask, their words, the 👍 chip, a ›. A tap
/// opens it; a swipe right accepts, left declines (for who decides), with Undo 8 s.
struct JoinRequestRow: View {
    @EnvironmentObject var model: AppModel
    let r: JoinRequest
    let open: () -> Void

    var body: some View {
        // not a Button: the 👍 chip inside is a button of its own (and its sheet would never show
        // from inside another button's label); their words are plain text, no links to eat
        content
            .onTapGesture(perform: open)
            .accessibilityElement(children: .contain)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction(named: "Open the request", open)
            .accessibilityLabel("\(r.name), \(r.asks.lowercased()). Open the request")
            .accessibilityIdentifier("request-row")
            .modifier(RequestSwipes(r: r))
    }

    private var content: some View {
        HStack(alignment: .top, spacing: 10) {
            JoinRequestFace(r: r, size: 36)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(verbatim: r.name).font(.body.weight(.semibold)).lineLimit(1)
                    if let tag = r.tag { Chip(text: tag) }
                }
                Text(JoinRequestUI.asksLine(r)).font(.footnote).foregroundStyle(.secondary).lineLimit(2)
                if let g = r.guestLine { Text(g).font(.footnote).foregroundStyle(.secondary) }
                if let q = r.question { Text(verbatim: q).font(.subheadline).foregroundStyle(.secondary) }
                if !r.text.isEmpty { Text(verbatim: r.text).font(.subheadline).foregroundStyle(.primary).lineLimit(4) }
                if let v = r.vouch, v.count > 0 || v.canVouch {
                    HStack(spacing: 8) {
                        VouchChip(r: r, v: v)
                        if let n = v.needed, v.count < n { Text("Needs \(n) to join").font(.footnote).foregroundStyle(.secondary) }
                    }
                    .padding(.top, 2)
                }
                if let why = model.refusal(r) { RefusedLine(text: why) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                .padding(.top, 4).accessibilityHidden(true)
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
    }
}

/// The list's swipe actions on a request (UI-78): right = Accept (green; "Let in" for an agent),
/// left = Decline (red); a full swipe does it.
struct RequestSwipes: ViewModifier {
    @EnvironmentObject var model: AppModel
    let r: JoinRequest
    func body(content: Content) -> some View {
        if r.canDecide {
            content
                .swipeActions(edge: .leading, allowsFullSwipe: true) {
                    Button { withAnimation { model.decide(r, approve: true) } } label: {
                        Label(r.isAgent ? "Let in" : "Accept", systemImage: "checkmark")
                    }
                    .tint(.green)
                    .accessibilityIdentifier("request-swipe-accept")
                }
                .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                    Button { withAnimation { model.decide(r, approve: false) } } label: {
                        Label("Decline", systemImage: "xmark")
                    }
                    .tint(.red)
                    .accessibilityIdentifier("request-swipe-decline")
                }
        } else {
            content
        }
    }
}

enum JoinRequestUI {
    /// "Asks to join Riverside Commons · 9:40"
    static func asksLine(_ r: JoinRequest) -> String {
        guard let at = r.at else { return r.asks }
        return r.asks + " · " + Format.short(Int(at.timeIntervalSince1970))
    }
}

struct JoinRequestFace: View {
    let r: JoinRequest
    var size: CGFloat
    var body: some View {
        if r.isAgent { BotMark(size: size) }
        else if let pk = r.pubkey { Avatar(pubkey: pk, size: size) }
        else { LetterFace(name: r.name, size: size) }
    }
}

/// The red mark and its words: "Could not be accepted" (board home/members-failed).
struct RefusedLine: View {
    let text: String
    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.red)
            Text(text).font(.footnote.weight(.semibold)).foregroundStyle(.red)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("request-refused")
    }
}

/// The 👍 chip (ONB-84): the count; tap vouches or takes the vouch back; a long press shows who
/// vouched and when (as a message's reactions, MSG-23).
struct VouchChip: View {
    @EnvironmentObject var model: AppModel
    let r: JoinRequest
    let v: JoinRequest.Vouches
    @MainActor static var launched = false

    var body: some View {
        Button { if v.canVouch { model.toggleVouch(r) } else { show() } } label: {
            HStack(spacing: 5) {
                Text("👍").font(.body)
                if v.count > 0 { Text("\(v.count)").font(.subheadline.weight(.semibold)).monospacedDigit() }
            }
            .padding(.horizontal, 10).padding(.vertical, 5)
            .frame(minHeight: 32)
            .background(v.mine ? Color.brand.opacity(0.15) : Color.secondary.opacity(0.12), in: Capsule())
            .overlay(Capsule().stroke(v.mine ? Color.brand : .clear, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .contextMenu {
            ForEach(v.who.prefix(10), id: \.self) { pk in
                Button { model.openProfile = pk } label: { Text(pk == model.me ? "You" : model.name(pk)) }
            }
            if !v.who.isEmpty { Divider() }
            Button { show() } label: { Label("Who vouched", systemImage: "hand.thumbsup") }
        }
        .accessibilityLabel(spoken)
        .accessibilityAddTraits(v.mine ? .isSelected : [])
        .accessibilityAction(named: "Who vouched") { show() }
        .accessibilityIdentifier("vouch-chip")
        // screenshots: who vouched for the first request (demo)
        .task {
            guard model.launch.screen == "vouchwho", r.key == "p:1", !VouchChip.launched else { return }
            VouchChip.launched = true
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            show()
        }
    }

    private func show() { hideKeyboard(); model.vouchersFor = JoinRequestKey(key: r.key) }

    private var spoken: String {
        var s = "👍 \(v.count): " + (v.count == 1 ? "a vouch" : "vouches")
        if v.mine { s += ", yours among them" }
        if v.canVouch { s += ". Tap to " + (v.mine ? "take back your vouch" : "vouch") }
        return s + ". Long press to see who"
    }
}

/// Who vouched, and when (board home/members-vouch-who): "👍 1 vouch", the request under it, one
/// row per person newest first, then "👍 Vouch too" (or take it back).
struct VouchersSheet: View {
    @EnvironmentObject var model: AppModel
    let key: String

    var body: some View {
        let _ = model.version
        if let r = model.joinRequest(key), let v = r.vouch { VouchersList(r: r, v: v) }
        else { ContentUnavailableView("This request is answered or gone.", systemImage: "hand.thumbsup") }
    }
}

/// A modifier for the screens around a request list: the who-vouched sheet.
struct VouchersSheetHost: ViewModifier {
    @EnvironmentObject var model: AppModel
    func body(content: Content) -> some View {
        content.sheet(item: $model.vouchersFor) { k in
            VouchersSheet(key: k.key)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
    }
}

struct VouchersList: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let r: JoinRequest
    let v: JoinRequest.Vouches

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if v.who.isEmpty {
                        Text(v.count > 0 ? "Who vouched shows once the belfry tells." : "Nobody has vouched yet.").foregroundStyle(.secondary)
                    }
                    ForEach(Reaction(emoji: "👍", who: v.who, at: v.at).newestFirst, id: \.pubkey) { p in
                        Button {
                            dismiss()
                            if p.pubkey != model.me { DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { model.openProfile = p.pubkey } }
                        } label: {
                            HStack(spacing: 12) {
                                Avatar(pubkey: p.pubkey, size: 36)
                                Text(p.pubkey == model.me ? "You" : model.name(p.pubkey)).lineLimit(1)
                                Spacer(minLength: 8)
                                if let at = p.at, at > 0 { Text(ReactorsSheet.when(at)).font(.subheadline).foregroundStyle(.secondary) }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                } header: {
                    Text(subline).textCase(nil)
                }
                if v.canVouch {
                    Section {
                        Button {
                            model.toggleVouch(r)
                            dismiss()
                        } label: {
                            Text(v.mine ? "Take back my vouch" : "👍 Vouch too").frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.brand)
                        .listRowBackground(Color.clear)
                        .listRowInsets(EdgeInsets())
                        .accessibilityIdentifier("vouch-too")
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("👍 \(v.count) \(v.count == 1 ? "vouch" : "vouches")")
            .navigationBarTitleDisplayMode(.inline)
        }
        .accessibilityIdentifier("vouchers-sheet")
    }

    /// "Dev Patel asks to join Garden crew · needs 2"
    private var subline: String {
        var s = r.name + " " + r.asks.prefix(1).lowercased() + r.asks.dropFirst()
        if let n = v.needed { s += " · needs \(n)" }
        return s
    }
}

/// The opened request (boards home/members-request-open, groups/request-thread): who asks, when,
/// their words, the 👍 chip; Accept / Decline for who decides, with the error line's space kept
/// under them. A decision goes back to the list, where its Undo shows.
struct JoinRequestScreen: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let key: String
    @State private var error: String?

    var body: some View {
        let _ = model.version
        SwiftUI.Group {
            if let r = model.joinRequest(key) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        HStack(alignment: .top, spacing: 10) {
                            JoinRequestFace(r: r, size: 40)
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(spacing: 6) {
                                    Text(verbatim: r.name).font(.body.weight(.semibold))
                                    if let tag = r.tag { Chip(text: tag) }
                                    if let at = r.at { Text(Format.short(Int(at.timeIntervalSince1970))).font(.footnote).foregroundStyle(.secondary) }
                                }
                                if let g = r.guestLine { Text(g).font(.footnote).foregroundStyle(.secondary) }
                                if case .belfry(let p) = r.kind {
                                    let who = p.whoLine(showEmail: model.derive.isCommunityAdmin)
                                    if !who.isEmpty { Text(verbatim: who).font(.footnote).foregroundStyle(.secondary) }
                                }
                                if let q = r.question { Text(verbatim: q).font(.subheadline).foregroundStyle(.secondary) }
                                Text(verbatim: r.text.isEmpty ? "(no message)" : r.text).font(.body)
                                    .foregroundStyle(r.text.isEmpty ? .secondary : .primary)
                                    .textSelection(.enabled)
                                if let v = r.vouch, v.count > 0 || v.canVouch {
                                    HStack(spacing: 8) {
                                        VouchChip(r: r, v: v)
                                        if let n = v.needed, v.count < n { Text("Needs \(n) to join").font(.footnote).foregroundStyle(.secondary) }
                                    }
                                    .padding(.top, 2)
                                }
                            }
                        }
                        if r.canDecide {
                            VStack(alignment: .leading, spacing: 6) {
                                HStack(spacing: 10) {
                                    BusyButton {
                                        model.decide(r, approve: true)
                                        dismiss()
                                    } label: { Text(r.isAgent ? "Let it in as my agent" : "Accept").frame(maxWidth: .infinity) }
                                    .buttonStyle(.brand)
                                    .accessibilityIdentifier("request-accept")
                                    BusyButton(role: .destructive) {
                                        model.decide(r, approve: false)
                                        dismiss()
                                    } label: { Text("Decline").frame(maxWidth: .infinity) }
                                    .buttonStyle(.bordered)
                                    .accessibilityIdentifier("request-decline")
                                }
                                // the error line's place, always kept (nothing moves when it shows)
                                SwiftUI.Group {
                                    if let why = error ?? model.refusal(r) { RefusedLine(text: why) }
                                    else { Text(" ").font(.footnote) }
                                }
                                .accessibilityAddTraits(.updatesFrequently)
                            }
                        }
                    }
                    .padding()
                }
                .toolbar {
                    ToolbarItem(placement: .principal) {
                        VStack(spacing: 0) {
                            Text("Request").font(.headline)
                            Text(r.to).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
            } else {
                ContentUnavailableView("This request is answered or gone.", systemImage: "person.badge.clock")
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        // its who-vouched sheet: the host of the list under it (one host per stack)
        .accessibilityIdentifier("request-screen")
    }
}

/// The Undo bar for the newest decision held (board home/members-request-undo): "Lina Moreau
/// accepted" · "Undo · 8", counting down.
struct DecisionUndoBar: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        if let h = model.heldDecisions.values.max(by: { $0.until < $1.until }) {
            TimelineView(.periodic(from: .now, by: 0.5)) { ctx in
                let left = max(1, Int(ceil(h.until.timeIntervalSince(ctx.date))))
                HStack(spacing: 12) {
                    Text(verbatim: h.label).font(.subheadline).foregroundStyle(.white).lineLimit(1)
                    Spacer(minLength: 8)
                    Button { withAnimation(.snappy) { model.undoDecision(h.key) } } label: {
                        Text("Undo · \(left)").font(.subheadline.weight(.bold)).monospacedDigit()
                            .foregroundStyle(Color(red: 0.49, green: 0.71, blue: 1))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Undo, \(left) seconds left")
                    .accessibilityIdentifier("request-undo")
                }
                .padding(.horizontal, 16).padding(.vertical, 12)
                .background(Color(red: 0.11, green: 0.11, blue: 0.12), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .padding(.horizontal, 12).padding(.bottom, 8)
            }
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }
}

/// Someone just accepted here: in the list at once, "Accepted by you", with the decision's mark
/// (boards home/members-accepted, -accepted-offline, groups/requests-accepted).
struct AcceptedRow: View {
    @EnvironmentObject var model: AppModel
    let a: AcceptedHere
    var size: CGFloat = 40

    var body: some View {
        HStack(spacing: 10) {
            if let pk = a.pubkey { Avatar(pubkey: pk, size: size) } else { LetterFace(name: a.name, size: size) }
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: a.name).font(.body)
                HStack(spacing: 4) {
                    Text("Accepted by you").font(.footnote).foregroundStyle(.secondary)
                    if let mark = model.acceptedMark(a) { SendMarkGlyph(mark: mark) }
                }
            }
            Spacer()
        }
        .contentShape(Rectangle())
        .onTapGesture { if let pk = a.pubkey { model.openProfile = pk } }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("accepted-row")
    }
}
