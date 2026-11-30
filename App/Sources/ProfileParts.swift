import BelfryCore
import SwiftUI

// UI-68 (open-belfry/server 9a7dc85; Home canvas v28–v29, boards home/profile-activity-ios,
// profile-own-ios, agent-profile-ios, profile-activity-all-ios, profile-channels-all-ios,
// profile-activity-ios-empty, profile-qr-ios, profile-qr-email-ios, me-agents-ios): the header's
// line of place, role and tags with no labels; Active in; the two pushed lists; the QR sheet.

/// One or two centred lines, no labels: a pin and the place, the role chip (blue: Steward or
/// Member; green: an agent, with its model), then the tags (#gardening).
struct ProfileMetaLine: View {
    @EnvironmentObject var model: AppModel
    let pubkey: String
    let place: Place?
    let tags: [String]
    let model_: String?
    /// An admin changes the role from its chip.
    var roleAction: (() -> Void)? = nil

    var body: some View {
        let d = model.derive
        FlowRow(spacing: 6) {
            if let place {
                Label(People.placeLabel(place), systemImage: "mappin").font(.subheadline).foregroundStyle(.secondary).labelStyle(.titleAndIcon)
            }
            if let owner = d.agentOwner(pubkey) {
                RoleChip(text: owner == model.me ? "Your agent" : "Agent of \(model.firstName(owner))", color: .green)
                if let m = model_ { RoleChip(text: m, color: .secondary) }
            } else if d.isGuest(pubkey) && !d.isBelfryAdmin(pubkey) {
                EmptyView()
            } else if let roleAction {
                Button(action: roleAction) { RoleChip(text: roleLabel(d), color: .blue) }
                    .buttonStyle(.plain)
                    .accessibilityHint("Changes the role")
                    .accessibilityIdentifier("profile-role")
            } else {
                RoleChip(text: roleLabel(d), color: .blue)
            }
            ForEach(tags, id: \.self) { t in TagChip(text: "#" + t) }
        }
        .frame(maxWidth: .infinity)
    }

    private func roleLabel(_ d: Derive) -> String {
        if d.isBelfryAdmin(pubkey) { return model.roles.role(Role.admin)?.label ?? "Steward" }
        return model.roles.role(model.roles.members[pubkey] ?? Role.member)?.label ?? "Member"
    }
}

struct RoleChip: View {
    let text: String
    let color: Color
    var body: some View {
        Text(text).font(.caption.weight(.semibold)).lineLimit(1)
            .foregroundStyle(color == .secondary ? Color.secondary : color)
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background(color.opacity(0.15), in: Capsule())
    }
}

struct TagChip: View {
    let text: String
    var body: some View {
        Text(text).font(.caption).lineLimit(1).foregroundStyle(.primary)
            .padding(.horizontal, 8).padding(.vertical, 3)
            .overlay(Capsule().strokeBorder(Color.secondary.opacity(0.4)))
    }
}

/// A place in Active in: its icon (# a channel, a calendar an event, people a group), its name,
/// when on the right.
struct ActiveInRow: View {
    @EnvironmentObject var model: AppModel
    let group: String
    let at: Int
    var chevron = false

    var body: some View {
        let g = model.group(group)
        HStack(spacing: 12) {
            Image(systemName: g?.isEvent == true ? "calendar" : (g?.isPod == true ? "person.3" : "number")).foregroundStyle(.secondary).frame(width: 22)
                .accessibilityHidden(true)
            Text(name(g)).lineLimit(1).foregroundStyle(.primary)
            Spacer(minLength: 8)
            Text(ReactorsWhen.text(at)).font(.subheadline).foregroundStyle(.secondary)
            if chevron { Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary) }
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private func name(_ g: BelfryCore.Group?) -> String {
        guard let g, g.named else { return "a group" }
        return g.name
    }
}

/// "Ana's activity" (board home/profile-activity-all-ios): all of it, newest first, by day:
/// Today, Yesterday, Earlier; a row opens the item.
struct ProfileActivityAll: View {
    @EnvironmentObject var model: AppModel
    let pubkey: String
    let items: [PersonActivity]
    let me: Bool
    let open: (PersonActivity) -> Void

    var body: some View {
        let cal = Calendar.current
        let today = items.filter { cal.isDateInToday(Date(timeIntervalSince1970: TimeInterval($0.at))) }
        let yesterday = items.filter { cal.isDateInYesterday(Date(timeIntervalSince1970: TimeInterval($0.at))) }
        let earlier = items.filter { let d = Date(timeIntervalSince1970: TimeInterval($0.at)); return !cal.isDateInToday(d) && !cal.isDateInYesterday(d) }
        List {
            section("Today", today)
            section("Yesterday", yesterday)
            section("Earlier", earlier)
        }
        .listStyle(.insetGrouped)
        .navigationTitle(me ? "Your activity" : "\(model.firstName(pubkey))'s activity")
        .navigationBarTitleDisplayMode(.large)
    }

    @ViewBuilder private func section(_ title: String, _ rows: [PersonActivity]) -> some View {
        if !rows.isEmpty {
            Section(title) {
                ForEach(rows) { a in Button { open(a) } label: { ActivityRow(a: a, me: me) }.buttonStyle(.plain) }
            }
        }
    }
}

/// "Ana is active in" (board home/profile-channels-all-ios): every place, most recent first;
/// a row opens it.
struct ProfileChannelsAll: View {
    @EnvironmentObject var model: AppModel
    let pubkey: String
    let places: [(group: String, at: Int)]
    let open: (String) -> Void

    var body: some View {
        List {
            ForEach(places, id: \.group) { p in
                Button { open(p.group) } label: { ActiveInRow(group: p.group, at: p.at, chevron: true) }.buttonStyle(.plain)
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(pubkey == model.me ? "You are active in" : "\(model.firstName(pubkey)) is active in")
        .navigationBarTitleDisplayMode(.large)
    }
}

/// The QR code sheet (boards home/profile-qr-ios, profile-qr-email-ios): Profile link | E-mail,
/// the code, the text under it with Copy ("Copied"). The link is https://chat.<domain>/u/<username>,
/// never an npub.
struct ProfileQRSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let pubkey: String
    @State private var email = false
    @State private var copied = false

    var body: some View {
        let address = model.derive.profiles()[pubkey]?.nip05.flatMap { $0.contains("@") ? $0.lowercased() : nil } ?? ""
        let user = ProfileLink.username(address: address, domain: model.config.domain) ?? ""
        let text = email ? address : ProfileLink.url(domain: model.config.domain, username: user)
        NavigationStack {
            VStack(spacing: 20) {
                Picker("Show", selection: $email) {
                    Text("Profile link").tag(false)
                    Text("E-mail").tag(true)
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("profile-qr-switch")
                if let img = QR.image(text) {
                    Image(uiImage: img).interpolation(.none).resizable().scaledToFit()
                        .frame(width: 220, height: 220).padding(8)
                        .background(Color.white, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .accessibilityLabel(email ? "QR code of the e-mail address" : "QR code of the profile link")
                }
                HStack(spacing: 10) {
                    Text(text).font(.subheadline).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                    Spacer(minLength: 4)
                    Button {
                        UIPasteboard.general.string = text
                        UINotificationFeedbackGenerator().notificationOccurred(.success)
                        copied = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { copied = false }
                    } label: {
                        Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "link")
                    }
                    .buttonStyle(.brand)
                    .accessibilityIdentifier("profile-qr-copy")
                }
                Text(email ? "Scanning it starts an e-mail to this address." : "Opens this profile in the belfry's chat. Anyone with the link sees what the profile shows to them.")
                    .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                Spacer(minLength: 0)
            }
            .padding(20)
            .navigationTitle(model.name(pubkey))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .onChange(of: email) { _, _ in copied = false }
        }
        .presentationDetents([.large])
        .onAppear { if model.launch.screen == "profileqremail" { email = true } }
    }
}
