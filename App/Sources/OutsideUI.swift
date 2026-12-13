import BelfryCore
import SwiftUI

// Outside messages on iPhone (Messages canvas v75, boards messages/outside-*; MSG-98, MSG-99,
// MSG-103). The through-the-belfry lock is one icon next to the name, never the end-to-end lock;
// no chip, no extra line. Requests: Accept · Delete · Block; Block is this phone's (they aren't told).

extension AppModel {
    /// The community's name in the sentences ("outside Riverside Commons").
    var communityName: String { config.name.isEmpty ? "this belfry" : config.name }
}

/// An outside person's face: their picture through the belfry, else their first letter.
struct OutsideFace: View {
    @EnvironmentObject var model: AppModel
    let pk: String
    var size: CGFloat = 40
    var body: some View {
        let p = model.outsideProfile(pk)
        FaceCircle(name: Outside.name(p), picture: p?.picture, seed: pk, size: size)
            .accessibilityHidden(true)
    }
}

/// The through-the-belfry lock (MSG-98, MSG-103): a lock with the belfry's bell in it, never the
/// end-to-end lock. A tap explains it.
struct BelfryLockIcon: View {
    var size: CGFloat = 13
    var body: some View {
        Image(systemName: "lock.fill")
            .font(.system(size: size, weight: .semibold))
            .overlay(alignment: .bottom) {
                Image(systemName: "bell.fill")
                    .font(.system(size: size * 0.36, weight: .bold))
                    .foregroundStyle(Color(uiColor: .systemBackground))
                    .offset(y: -size * 0.12)
            }
            .accessibilityHidden(true)
    }
}

struct BelfryLockButton: View {
    enum Kind { case nostr(name: String), mail(name: String, address: String, team: Bool) }
    let kind: Kind
    var size: CGFloat = 13
    /// Opens by itself (the screenshot `outsidelock`).
    var openAtStart = false
    @State private var open = false
    var body: some View {
        Button { hideKeyboard(); open = true } label: {
            BelfryLockIcon(size: size).foregroundStyle(.secondary)
                .frame(minWidth: 22, minHeight: 22).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Through your belfry: how this conversation travels")
        .accessibilityIdentifier("belfry-lock")
        .sheet(isPresented: $open) { BelfryLockSheet(kind: kind).presentationDetents([.medium, .large]) }
        .task {
            guard openAtStart else { return }
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            open = true
        }
    }
}

/// "Through your belfry" (messages/outside-lock-sheet, e-mail's thread-lock-sheet): the approved
/// words; the path sketch waits for Xavier's choice.
struct BelfryLockSheet: View {
    @Environment(\.dismiss) private var dismiss
    let kind: BelfryLockButton.Kind
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    BelfryLockIcon(size: 30).foregroundStyle(.secondary).padding(.top, 8)
                    Text("Through your belfry").font(.title3.weight(.semibold))
                    Text(sub).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(lines, id: \.self) { Text($0) }
                    }
                    .font(.body)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(20)
            }
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("OK") { dismiss() } } }
            .accessibilityIdentifier("belfry-lock-sheet")
        }
    }

    private var sub: String {
        switch kind {
        case .nostr(let name): return "Conversation with \(name)"
        case .mail(let name, let address, _): return "E-mail with \(name)" + (address.isEmpty || address == name ? "" : " (\(address))")
        }
    }

    private var lines: [String] {
        switch kind {
        case .nostr:
            return ["These messages travel in the standard Nostr format. Your belfry receives them, encrypts them for your devices at once and keeps no readable copy.",
                    "Their app and relays are outside your belfry.",
                    "Read receipts and typing are not sent outside.",
                    "Like e-mail, it’s not end-to-end encrypted. Messages between members are."]
        case .mail(_, _, let team):
            return ["Like any e-mail, it is encrypted on the way, and your belfry’s server can read it as it passes.",
                    "Their mail server is outside your belfry."] + (team ? ["Comments for the team never leave the belfry."] : [])
        }
    }
}

/// An outside conversation's header (messages/outside-thread, APPROVED): picture, name with the
/// lock right next to it, their address under it only when their domain confirmed it.
struct OutsideHeader: View {
    @EnvironmentObject var model: AppModel
    let conv: String
    var body: some View {
        let pk = Outside.key(conv)
        let name = model.outsideName(pk)
        let nip05 = model.outsideProfile(pk)?.nip05
        HStack(spacing: 6) {
            OutsideFace(pk: pk, size: 28)
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 2) {
                    Text(name).font(.subheadline.weight(.semibold)).lineLimit(1).accessibilityIdentifier("outside-header")
                    BelfryLockButton(kind: .nostr(name: name), size: 11, openAtStart: model.launch.screen == "outsidelock")
                }
                if let nip05, nip05 != name {
                    Text(nip05).font(.caption2).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
            }
        }
    }
}

/// messages/outside-requests-row: at the top of Messages while requests wait.
struct OutsideRequestsRow: View {
    @EnvironmentObject var model: AppModel
    let list: [DmThread]
    var body: some View {
        let first = list.first.map { model.outsideName(Outside.key($0.conv)) } ?? ""
        let more = list.count - 1
        HStack(spacing: 12) {
            OutsideFace(pk: list.first.map { Outside.key($0.conv) } ?? "", size: 40)
            VStack(alignment: .leading, spacing: 2) {
                Text("Message requests").font(.body.weight(.semibold))
                Text((more > 0 ? "\(first) and \(more) other\(more > 1 ? "s" : "")" : first) + ", outside \(model.communityName)")
                    .font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
            CountBadge(n: list.count)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("outside-requests-row")
    }
}

/// messages/outside-requests: swipe right Accept, left Delete or Block.
struct OutsideRequestsScreen: View {
    /// Its route: never a conversation ("x:" + a key is; this is no key).
    static let route = "x:requests"
    @EnvironmentObject var model: AppModel
    @Environment(\.openConversation) private var navigate
    @State private var blocking: String?
    var body: some View {
        let _ = model.version
        let list = model.dms?.requests() ?? []
        List {
            if list.isEmpty {
                Text("No message requests.").foregroundStyle(.secondary).listRowSeparator(.hidden)
            }
            ForEach(list) { t in
                let pk = Outside.key(t.conv)
                Button { navigate(t.conv) } label: {
                    HStack(alignment: .top, spacing: 12) {
                        OutsideFace(pk: pk, size: 40)
                        VStack(alignment: .leading, spacing: 2) {
                            HStack {
                                Text(model.outsideName(pk)).font(.body.weight(.semibold)).lineLimit(1)
                                Spacer()
                                Text(Format.brief(t.last.at)).font(.caption).foregroundStyle(.secondary)
                            }
                            Text(t.last.text.split(whereSeparator: \.isNewline).first.map(String.init) ?? "")
                                .font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .swipeActions(edge: .leading) {
                    Button { model.decideOutside(pk, .accepted) } label: { Label("Accept", systemImage: "checkmark") }.tint(.green)
                }
                .swipeActions(edge: .trailing) {
                    Button(role: .destructive) { blocking = pk } label: { Label("Block", systemImage: "hand.raised") }
                    Button { model.decideOutside(pk, .deleted, upto: t.last.at) } label: { Label("Delete", systemImage: "trash") }.tint(.gray)
                }
                .accessibilityIdentifier("outside-request")
            }
            if !list.isEmpty {
                Text("Swipe right to accept, left to delete or block. Open a request to read it all; they don’t know you saw it until you answer.")
                    .font(.footnote).foregroundStyle(.secondary).listRowSeparator(.hidden)
            }
        }
        .listStyle(.plain)
        .navigationTitle("Message requests")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                VStack(spacing: 0) {
                    Text("Message requests").font(.headline)
                    Text("From outside \(model.communityName)").font(.caption2).foregroundStyle(.secondary)
                }
            }
        }
        .blockConfirm(pk: $blocking)
    }
}

/// messages/outside-request-open: in place of the composer while nobody here answered.
struct OutsideRequestBar: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let conv: String
    @State private var blocking: String?
    var body: some View {
        let pk = Outside.key(conv)
        let first = model.outsideName(pk).components(separatedBy: " ").first ?? ""
        VStack(spacing: 10) {
            Text("\(first) isn’t in \(model.communityName). Accept to answer; \(first) only knows once you write back.")
                .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
            HStack(spacing: 10) {
                Button { model.decideOutside(pk, .accepted) } label: { Text("Accept").frame(maxWidth: .infinity) }
                    .buttonStyle(.brand).accessibilityIdentifier("outside-accept")
                Button { model.decideOutside(pk, .deleted, upto: model.dms?.newestShown(conv)); dismiss() } label: { Text("Delete").frame(maxWidth: .infinity) }
                    .buttonStyle(.bordered).accessibilityIdentifier("outside-delete")
                Button(role: .destructive) { blocking = pk } label: { Text("Block").frame(maxWidth: .infinity) }
                    .buttonStyle(.bordered).accessibilityIdentifier("outside-block")
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
        .blockConfirm(pk: $blocking) { dismiss() }
        .task {
            guard model.launch.screen == "outsideblock" else { return }
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            blocking = Outside.key(conv)
        }
    }
}

extension View {
    /// messages/outside-block-confirm: "Block X? You won’t see messages from X. They aren’t told."
    func blockConfirm(pk: Binding<String?>, done: (() -> Void)? = nil) -> some View { modifier(BlockConfirm(pk: pk, done: done)) }
}

private struct BlockConfirm: ViewModifier {
    @EnvironmentObject var model: AppModel
    @Binding var pk: String?
    var done: (() -> Void)?
    func body(content: Content) -> some View {
        let name = pk.map { model.outsideName($0) } ?? ""
        content.confirmationDialog("Block \(name)?", isPresented: Binding(get: { pk != nil }, set: { if !$0 { pk = nil } }), titleVisibility: .visible) {
            Button("Block", role: .destructive) {
                if let k = pk { model.decideOutside(k, .blocked) }
                pk = nil
                done?()
            }
            Button("Cancel", role: .cancel) { pk = nil }
        } message: {
            Text("You won’t see messages from \(name). They aren’t told.")
        }
    }
}

/// messages/outside-privacy: Me › Privacy, only where the belfry has outside messages for me.
struct OutsidePrivacySection: View {
    @EnvironmentObject var model: AppModel
    @State private var state: AppModel.OutsideSwitch?
    @State private var error: String?
    @State private var busy = false
    var body: some View {
        Group {
            if state == nil, error == nil {
                // asked of the belfry: the row with a spinner (a view, so the task runs)
                Section {
                    HStack {
                        Text("People outside \(model.communityName) can message me")
                        Spacer()
                        ProgressView()
                    }
                }
            } else if let s = state, s.available {
                Section {
                    Toggle("People outside \(model.communityName) can message me", isOn: Binding(get: { s.on }, set: { v in
                        busy = true; error = nil
                        Task { @MainActor in
                            do { state = try await model.outsideSwitch(set: v) } catch { self.error = (error as? BelfryError)?.errorDescription ?? "Not done: try again." }
                            busy = false
                        }
                    }))
                    .tint(Theme.toggle)
                    .disabled(busy)
                    .accessibilityIdentifier("outside-toggle")
                } footer: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Your address \(s.address) works in any Nostr app. First messages wait in Message requests.")
                        if let error { Text(error).foregroundStyle(.red) }
                    }
                }
            } else if let error {
                Section { Text(error).font(.footnote).foregroundStyle(.secondary) }
            }
        }
        .task {
            guard model.outsideHere, state == nil else { return }
            do { state = try await model.outsideSwitch() } catch { self.error = "Couldn’t read this setting. Try again later." }
        }
    }
}

/// The screenshots of the outside boards (demo only).
enum OutsideShots {
    static let marked = "Bring the plugs too if you have them."
    static let failed = "And the long cable?"
    /// The tick sheet that opens by itself: `outsidemarks` (a delivered answer), `outsidefailed`.
    static func marks(_ screen: String?, _ d: Dm) -> Bool {
        (screen == "outsidemarks" && d.text == marked) || (screen == "outsidefailed" && d.text == failed)
    }
}

extension Demo {
    static var noor: String { signer("noor").pubkey }
    static var kai: String { signer("kai").pubkey }
    static var ines: String { signer("ines").pubkey }

    /// What the belfry would say of the demo's outside people (made up; no picture).
    static func outsideProfiles() -> [String: OutsideProfile] {
        let at = Int.now
        return [noor: OutsideProfile(pubkey: noor, name: "Noor Haddad", nip05: "noor@harbor.example", at: at),
                kai: OutsideProfile(pubkey: kai, name: "Kai", at: at),
                ines: OutsideProfile(pubkey: ines, name: "Inès Laurent", nip05: "ines@nostr.example", at: at)]
    }

    static func outsideLookup(_ address: String) -> OutsideProfile? {
        address.lowercased().hasPrefix("noor") ? outsideProfiles()[noor] : nil
    }

    /// Outside conversations (boards messages/outside-*): Noor answered (the thread), Kai and Inès
    /// waiting in Message requests. Only for the `outside…` screens.
    static func seedOutside(dms: DirectMessages, screen: String) {
        let belfry = signer("belfry")
        let now = Int.now
        let morning = now - 3600
        dms.demoOutside(belfry: belfry, from: noor, text: "Hi Sam! I saw the repair café poster. Can I bring two lamps on Saturday?", at: morning)
        dms.demoOutsideAnswer(to: noor, text: "Of course, we start at 10 on Mill Street.", at: morning + 480, status: "delivered")
        dms.demoOutsideAnswer(to: noor, text: OutsideShots.marked, at: morning + 540, status: "delivered")
        dms.demoOutsideAnswer(to: noor, text: OutsideShots.failed, at: morning + 600, status: screen == "outsidefailed" ? "failed" : nil, code: "refused")
        dms.demoOutside(belfry: belfry, from: kai, text: "hey, are you selling the bike from the market?", at: now - 86400)
        dms.demoOutside(belfry: belfry, from: ines, text: "Bonjour! Is the tool library open to people from the next village?", at: now - 2 * 3600)
    }

    @MainActor static func openOutside(_ screen: String, model: AppModel, requests: () -> Void, open: (String) -> Void) async {
        // after the demo's seeding: what the screen needs is there
        for _ in 0..<10 where (model.dms?.requests() ?? []).isEmpty { try? await Task.sleep(nanoseconds: 500_000_000) }
        try? await Task.sleep(nanoseconds: 500_000_000)
        switch screen {
        case "outsiderequests": requests()
        case "outsiderequest", "outsideblock": open(Outside.conv(ines))
        case "outsidethread", "outsidethreaddark", "outsidemarks", "outsidefailed", "outsidelock": open(Outside.conv(noor))
        default: break
        }
    }
}
