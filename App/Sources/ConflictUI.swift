import BelfryCore
import SwiftUI

/// The red ! of a change that was not saved: somebody changed the same meanwhile (boards local/conflict-*). A tap says what is there and what is mine.
struct ConflictMark: View {
    @EnvironmentObject var model: AppModel
    let item: OutboxItem
    @State private var open = false
    @State private var both = ""

    var body: some View {
        Button { Task { await ask() } } label: { SendMarkGlyph(mark: .failed).frame(minWidth: 22, minHeight: 22).contentShape(Rectangle()) }
            .buttonStyle(.plain)
            .accessibilityLabel("Not saved: somebody changed this meanwhile")
            .alert("Somebody changed this meanwhile", isPresented: $open) {
                Button("Keep mine") { model.engine?.retry(item.localId, anyway: true) }
                Button("Keep the other one") {
                    model.discard(item.localId)
                    // my pins as they are there count again
                    if item.tags.contains(["d", Pins.d]) { model.pinsState?.at = 0; model.pinsCheck() }
                }
                Button("Cancel", role: .cancel) {}
            } message: { Text(both) }
    }

    private func ask() async {
        // nothing stands against it any more: it goes
        guard let c = await model.engine?.conflict(item) else { model.engine?.retry(item.localId); return }
        let h = item.tags.first { $0.first == "h" && $0.count > 1 }?[1]
        let who = c.by == model.me ? "Your other device" : h != nil && model.group(h ?? "")?.admins.contains(c.by) != true ? "The belfry" : model.realName(c.by)
        var said = [String]()
        both = c.keys.compactMap { k in
            guard let label = Self.labels[k], !said.contains(label) else { return nil }
            said.append(label)
            return "\(label)\n\(who.isEmpty ? "Somebody" : who), \(Format.time(c.at)): \(words(k, c.theirs[k]))\nYours: \(words(k, c.mine[k]))"
        }.joined(separator: "\n\n")
        open = true
    }

    /// What is one thing to the person is written in several fields: said once.
    private static let labels = ["name": "Name", "display_name": "Name", "about": "About you", "picture": "Picture", "nip05": "Address", "tags": "Tags", "place": "Place",
                                 "share": "What to share of your place", "visibility": "Who can read it", "periods": "Who can read it", "accepts": "What can be posted",
                                 "posts": "What can be posted", "on": "E-mails from anyone", "c": "Your pins", "pinned": "Pinned for everyone",
                                 "order": "The order of the channels", "categories": "The categories"]

    private func words(_ k: String, _ v: Any?) -> String {
        let s = v as? String ?? "", l = v as? [String] ?? []
        switch k {
        case "picture": return s.isEmpty ? "None" : "Another picture"
        case "on": return v as? Bool == true ? "On" : "Off"
        case "visibility": return s == "public" ? "Public" : "Members only"
        case "periods": return ((v as? [Any])?.last as? [Any])?.last is NSNull ? "Public" : "Members only"
        case "place": return People.placeLabel((v as? [String: Any]).flatMap { People.parsePlace($0) })
        case "categories": return ((v as? [[String: Any]])?.compactMap { $0["name"] as? String } ?? []).joined(separator: ", ")
        case "c", "pinned", "order": return l.isEmpty ? "None" : l.map { model.derive.label($0) }.joined(separator: ", ")
        default: return l.isEmpty ? (s.isEmpty ? "Nothing" : s) : l.joined(separator: ", ")
        }
    }
}
