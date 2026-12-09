import BelfryCore
import SwiftUI

// Requests (web Requests.tsx `RequestSections`, 98c33fc, docs/membership.md): the sections at the
// top of Members when something waits (no screen of their own any more; their count is on
// Members in the drawer and on ☰). Agents asking to join (belfry admins: "Let it in as my agent" / Decline), people
// asking to join the belfry (admins accept or decline; members vouch while the belfry accepts
// by vouches) and requests to every group I run (Accept / Decline) or am in when it accepts by
// vouches. Askers' words are shown as plain text.

struct RequestSections: View {
    @EnvironmentObject var model: AppModel
    @Binding var error: String?
    /// Opens the list of pending requests (pushed)
    let openList: () -> Void

    var body: some View {
        let _ = model.version
        let list = model.waitingRequests()
        SwiftUI.Group {
            if let error { Section { Label(error, systemImage: "exclamationmark.circle").foregroundStyle(.red) } }
            // one line with the count (Xavier, 2026-12-09: "just a one line with number of pending
            // requests to avoid taking space. Then open the list of pending requests")
            if !list.isEmpty {
                Section {
                    Button(action: openList) {
                        // board home/members-pending-line: person-add, the words, a red count, ›
                        HStack(spacing: 12) {
                            Image(systemName: "person.badge.plus").font(.body).foregroundStyle(.primary)
                                .frame(width: 28)
                            Text("\(list.count) pending \(list.count == 1 ? "request" : "requests")").font(.body)
                            Spacer(minLength: 8)
                            Text("\(list.count)").font(.footnote.weight(.semibold)).monospacedDigit().foregroundStyle(.white)
                                .padding(.horizontal, 7).frame(minWidth: 22, minHeight: 22)
                                .background(Color.red, in: Capsule())
                                .accessibilityHidden(true)
                            Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("requests-pending")
                }
            }
        }
    }
}

/// The pending requests (pushed from Members' one line): the info bubble (dismissed for good),
/// each request a message row, no buttons; a tap opens it, a swipe decides with Undo (UI-78).
struct PendingRequestsScreen: View {
    @EnvironmentObject var model: AppModel
    @AppStorage("belfry-requests-info-dismissed") private var infoDismissed = false
    @State private var openRequest: JoinRequestKey?

    var body: some View {
        let _ = model.version
        let list = model.waitingRequests()
        List {
            if !infoDismissed {
                Section {
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: "info.circle").foregroundStyle(.secondary)
                        Text("Stewards see every request to join the belfry. Everyone sees requests for groups they are in, and vouches when the group asks for vouches.")
                            .font(.subheadline).foregroundStyle(.secondary)
                        Spacer(minLength: 0)
                        Button { withAnimation { infoDismissed = true } } label: {
                            Image(systemName: "xmark").font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                                .frame(width: 28, height: 28)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Dismiss")
                        .accessibilityIdentifier("requests-info-dismiss")
                    }
                }
            }
            Section {
                ForEach(list) { r in JoinRequestRow(r: r) { openRequest = JoinRequestKey(key: r.key) } }
                if list.isEmpty { Text("Nothing waits for you.").foregroundStyle(.secondary) }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Pending requests")
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(item: $openRequest) { k in JoinRequestScreen(key: k.key) }
        .modifier(VouchersSheetHost())
        .safeAreaInset(edge: .bottom) { DecisionUndoBar().animation(.snappy, value: model.heldDecisions.count) }
        .task { await demo(list) }
    }

    /// Screenshots (demo data only): requestopen / requestthread open Nora's request; requestundo
    /// accepts her (the Undo bar); requestfailed: Nora's accept and Scout's decline refused.
    private func demo(_ list: [JoinRequest]) async {
        guard model.engine?.localOnly == true, let nora = list.first(where: { $0.key == "p:1" }) else { return }
        try? await Task.sleep(nanoseconds: 700_000_000)
        switch model.launch.screen {
        case "requestopen", "requestthread": openRequest = JoinRequestKey(key: nora.key)
        case "requestundo": withAnimation { model.decide(nora, approve: true) }
        case "requestfailed": model.refusedDecisions = ["p:1": true, "a:7": false]
        case "vouchwho": model.vouchersFor = JoinRequestKey(key: nora.key)
        default: break
        }
    }
}

/// "Guest in #garden since 12 Nov, invited by Ana" (guestapply.py's card for stewards).
func guestLine(_ p: BelfryRequest) -> String {
    var s = "Guest"
    if !p.channels.isEmpty { s += " in " + p.channels.map { "#" + $0 }.joined(separator: ", ") }
    if p.since.count >= 10 { s += " since " + String(p.since.prefix(10)) }
    if !p.inviter.isEmpty { s += ", invited by " + p.inviter }
    return s
}

/// An agent's face where it has none of its own yet: the bot mark on grey (board home/members).
struct BotMark: View {
    var size: CGFloat = 32
    var body: some View {
        Image(systemName: "cpu").font(.system(size: size * 0.5, weight: .medium)).foregroundStyle(.white)
            .frame(width: size, height: size).background(Color.gray, in: Circle())
            .accessibilityHidden(true)
    }
}

/// The face of someone who has no key here yet (a request by e-mail): their initial on grey.
struct LetterFace: View {
    let name: String
    var size: CGFloat = 32
    var body: some View {
        Text(verbatim: String(name.jsTrim().prefix(1)).uppercased()).font(.system(size: size * 0.42, weight: .semibold)).foregroundStyle(.white)
            .frame(width: size, height: size).background(Color.gray, in: Circle())
            .accessibilityHidden(true)
    }
}
