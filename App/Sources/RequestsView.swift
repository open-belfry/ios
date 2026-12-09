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
    /// Opens a request (pushed: its screen has Accept / Decline)
    let open: (String) -> Void

    var body: some View {
        let _ = model.version
        let list = model.waitingRequests()
        SwiftUI.Group {
            if let error { Section { Label(error, systemImage: "exclamationmark.circle").foregroundStyle(.red) } }
            if !list.isEmpty {
                // one section for everything that waits for me (board home/members-request-post):
                // each request a message row, no buttons; a tap opens it, a swipe decides (UI-78)
                Section {
                    ForEach(list) { r in JoinRequestRow(r: r) { open(r.key) } }
                } header: {
                    let count = model.requestCount
                    Text(count > 0 ? "Waiting for you · \(count)" : "Waiting for you")
                } footer: {
                    Text("Stewards see every request to join the belfry. Everyone sees requests for groups they are in, and vouches when the group asks for vouches.")
                }
            }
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
