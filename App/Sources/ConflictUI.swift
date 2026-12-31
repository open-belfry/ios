import BelfryCore
import SwiftUI

/// A change of mine was not saved: somebody changed the same meanwhile (boards local/conflict-*). Theirs and mine, one above the other
/// (several fields: side by side, a pair each), and the person keeps one. Closed without an answer, the red ! stays.
struct ConflictSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let item: OutboxItem
    @State private var found: Found?
    @State private var saving = false
    /// What there is to compare, and the buttons: the sheet is as high as both.
    @State private var tall: CGFloat = 220
    @State private var foot: CGFloat = 84

    /// WHO: nil for another device of mine, which is never named.
    private struct Found { var who: String?; var by: String; var at: Int; var keys: [String]; var theirs: [String: Any]; var mine: [String: Any] }

    var body: some View {
        ScrollView {
            if let f = found { VStack(alignment: .leading, spacing: 12) { content(f) }.padding(16).padding(.top, 8).onGeometryChange(for: CGFloat.self) { $0.size.height.rounded(.up) } action: { tall = $0 } }
        }
        .safeAreaInset(edge: .bottom) { if let f = found { buttons(f).onGeometryChange(for: CGFloat.self) { $0.size.height.rounded(.up) } action: { foot = $0 } } }
        .background(Color(uiColor: .systemGroupedBackground))
        .presentationDetents([.height(tall + foot)])
        .presentationDragIndicator(.visible)
        .task { await load() }
    }

    @ViewBuilder private func content(_ f: Found) -> some View {
        let several = f.keys.count > 1, when = "\(Format.time(f.at)), saved"
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            SendMarkGlyph(mark: .failed, font: .title3.weight(.semibold))
            VStack(alignment: .leading, spacing: 4) {
                Text(title(f)).font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader).accessibilityIdentifier("conflict-title")
                Text(place + " · " + (several ? when : "pick the one to keep")).font(.subheadline).foregroundStyle(.secondary)
            }
        }
        ForEach(f.keys, id: \.self) { k in
            if several {
                Text(label(k).trimmingCharacters(in: ["“", "”"])).font(.footnote.weight(.semibold)).foregroundStyle(.secondary).padding(.horizontal, 4)
                card { HStack(alignment: .top, spacing: 12) { side(f, whose(f), "", k, f.theirs); Divider(); side(f, "Yours", "", k, f.mine) } }
            } else {
                card { side(f, f.who ?? "From another device", " · " + when, k, f.theirs) }
                card { side(f, "Yours", " · not saved", k, f.mine) }
            }
        }
        if several {
            Text("Keep mine saves only what you changed; the rest of \(f.who == nil ? "the other one" : whose(f)) stays. \(keep(f)) drops all of this change of yours.")
                .font(.footnote).foregroundStyle(.secondary).padding(.horizontal, 4)
        }
    }

    private func card<V: View>(@ViewBuilder _ inside: () -> V) -> some View {
        inside().fixedSize(horizontal: false, vertical: true).padding(14).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
    }

    private func side(_ f: Found, _ from: String, _ more: String, _ k: String, _ all: [String: Any]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                if from == f.who, f.who != "The belfry" { Avatar(pubkey: f.by, size: 20) }
                (Text(from).fontWeight(.semibold) + Text(more).foregroundColor(.secondary)).font(.footnote)
            }
            if k == "picture" { picture(all[k] as? String ?? "") } else { Text(words(k, all)) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    /// Mine may still be a file on this phone.
    @ViewBuilder private func picture(_ v: String) -> some View {
        if v.hasPrefix("file:"), let a = item.attachments.first, let img = UIImage(contentsOfFile: AppModel.attachmentsDir.appendingPathComponent(a.file).path) {
            Image(uiImage: img).resizable().scaledToFill().frame(width: 72, height: 72).clipShape(Circle()).accessibilityLabel("Your new picture")
        } else if v.isEmpty { Text("None") } else { FaceCircle(name: model.realName(model.me), picture: v, seed: model.me, size: 72) }
    }

    private func buttons(_ f: Found) -> some View {
        HStack(spacing: 10) {
            Button {
                model.discard(item.localId)
                // my pins as they are there count again
                if item.tags.contains(["d", Pins.d]) { model.pinsState?.at = 0; model.pinsCheck() }
                dismiss()
            } label: { wide(keep(f)) }.buttonStyle(.bordered).buttonBorderShape(.capsule).tint(.primary).disabled(saving).accessibilityIdentifier("conflict-theirs")
            BusyButton { await keepMine() } label: { wide(saving ? "Saving…" : "Keep mine") }.buttonStyle(.brand).accessibilityIdentifier("conflict-mine")
        }
        .controlSize(.large).padding(16).background(Color(uiColor: .systemGroupedBackground))
    }
    private func wide(_ s: String) -> some View { Text(s).fontWeight(.semibold).lineLimit(1).minimumScaleFactor(0.7).frame(maxWidth: .infinity) }

    private func load() async {
        // nothing stands against it any more: it goes
        guard let c = await model.engine?.conflict(item) else { model.engine?.retry(item.localId); dismiss(); return }
        let name = model.realName(c.by)
        let who = c.by == model.me ? nil : channel.map { $0.admins.contains(c.by) } == false ? "The belfry" : name.isEmpty ? "Somebody" : name
        // one thing to the person may be written in several fields: said once
        var said = Set<String>()
        found = Found(who: who, by: c.by, at: c.at, keys: c.keys.filter { said.insert(label($0)).inserted }, theirs: c.theirs, mine: c.mine)
    }

    /// Closes when it is saved; somebody was quicker again: both are said anew.
    private func keepMine() async {
        saving = true
        model.engine?.retry(item.localId, anyway: true)
        for _ in 0..<80 where model.engine?.pending(item.localId)?.status == .queued { try? await Task.sleep(nanoseconds: 100_000_000) }
        saving = false
        if model.engine?.pending(item.localId)?.error == SyncEngine.changed { await load() } else { dismiss() }
    }

    // ---- words -----------------------------------------------------------------------------------

    private var channel: BelfryCore.Group? { item.tags.first { $0.first == "h" && $0.count > 1 }.flatMap { model.group($0[1]) } }
    private var place: String { channel.map { "Settings of " + $0.label } ?? model.config.name }
    private func whose(_ f: Found) -> String { f.who.map { ($0 == "The belfry" ? $0 : $0.components(separatedBy: " ")[0]) + "’s" } ?? "The other one" }
    private func keep(_ f: Found) -> String { "Keep " + (f.who == "The belfry" ? "the belfry’s" : f.who == nil ? "the other one" : whose(f)) }

    private func title(_ f: Found) -> String {
        let one = label(f.keys.first ?? ""), several = f.keys.count > 1
        let what = several ? "\(f.keys.count) " + (channel == nil ? "things in your profile" : "settings") : one
        if let who = f.who { return "\(who) changed \(what.hasPrefix("The ") ? "the " + what.dropFirst(4) : what) meanwhile" }
        return "\(what) \(several || ["Your tags", "Your pins", "The pinned channels", "The categories", "Posts"].contains(one) ? "were" : "was") changed meanwhile"
    }

    private func label(_ k: String) -> String {
        switch k {
        case "name", "display_name": return "Your name"
        case "about": return "“About you”"
        case "picture": return "Your picture"
        case "nip05": return "Your address"
        case "tags": return "Your tags"
        case "place": return "Your place"
        case "share": return "What to share of your place"
        case "visibility", "periods": return "Who can read it"
        case "accepts", "posts": return "Posts"
        case "on": return "E-mails from anyone"
        case "c": return "Your pins"
        case "pinned": return "The pinned channels"
        case "order": return "The order of the channels"
        case "categories": return "The categories"
        default: return "A setting"
        }
    }

    private func words(_ k: String, _ all: [String: Any]) -> String {
        let v = all[k], s = v as? String ?? "", l = v as? [String] ?? []
        let kinds = ["city": "My city", "country": "Only my country", "none": "Nothing"]
        switch k {
        case "on": return v as? Bool == true ? "On" : "Off"
        case "visibility": return s == "public" ? "Public" : "Members only"
        case "periods": return ((v as? [Any])?.last as? [Any])?.last is NSNull ? "Public" : "Members only"
        case "place": return (v as? [String: Any]).map { People.placeLabel(People.parsePlace($0)) } ?? "None"
        case "categories": return ((v as? [[String: Any]])?.compactMap { $0["name"] as? String } ?? []).joined(separator: ", ")
        case "c", "pinned", "order": return l.isEmpty ? "None" : l.map { model.derive.label($0) }.joined(separator: ", ")
        case "accepts", "posts": return WebPage.takesWords(accepts: all["accepts"] as? [String], posts: all["posts"] as? String)
        case "share": return kinds[s] ?? "My city"
        default: return l.isEmpty ? (s.isEmpty ? "Nothing" : s) : l.joined(separator: ", ")
        }
    }
}
