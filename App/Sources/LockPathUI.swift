import BelfryCore
import SwiftUI

// The lock sheets (APPROVED 14 Dec, "Lock sheet still."; boards messages/outside-lock-sheet,
// messages/e2e-lock-sheet, email/thread-lock-sheet, messages/email-lock-sheet; note n-lockpath).
// One drawing for every level: the stops from them to you, each saying who can read it (green
// "Can't read it", orange when it can, the belfry's stop highlighted when it reads), a small lock
// on each stretch, then at most two short lines. No sentence built from the person's name.

enum LockPath {
    enum Kind {
        /// An outside Nostr conversation.
        case nostr(name: String)
        /// A member's own e-mail conversation (Messages). `team` / `address` are kept for callers.
        case mail(name: String, address: String, team: Bool)
        /// An e-mail thread in a channel (#contact…): every member's devices, or only its people's (private).
        case channelMail(channel: String, itsPeople: Bool)
        /// With an agent the belfry runs (docs/belfry-agents.md §13): it reads the conversation.
        case agents([Agent], many: Bool)
        /// Between members (end-to-end).
        case e2e
    }

    struct Agent { let id: String; let name: String; let model: String? }

    /// "Lou", "Lou and Scout", "Lou, Scout and Mia".
    static func listOf(_ names: [String]) -> String {
        names.count < 2 ? names.first ?? "" : names.dropLast().joined(separator: ", ") + " and " + names.last!
    }

    /// "<community> Belfry"; a name that already ends in "Belfry" alone (never "… Belfry Belfry").
    static func belfryTitle(_ community: String) -> String {
        let n = community.trimmingCharacters(in: .whitespaces)
        if n.isEmpty { return "Your belfry" }
        return n.lowercased().hasSuffix("belfry") ? n : n + " Belfry"
    }

    enum Reads { case cannot, can, passes, toAnswer }

    struct Stop: Identifiable {
        let id: String
        let icon: String
        let title: String
        var key: String? = nil
        var sub: String? = nil
        var reads: Reads? = nil
        var lit = false
    }

    struct Drawing {
        let title: String
        let e2e: Bool
        /// The stops, and the words on each stretch between two of them (one fewer).
        let stops: [Stop]
        let stretches: [String]
        let line: String
        let second: String
    }

    static func drawing(_ kind: Kind, community: String) -> Drawing {
        let belfry = belfryTitle(community)
        switch kind {
        case .nostr:
            return Drawing(title: "Through your belfry", e2e: false, stops: [
                Stop(id: "app", icon: "iphone", title: "Their Nostr app", sub: "Damus, Primal or another"),
                Stop(id: "relays", icon: "globe", title: "Public Nostr relays", sub: "Keep it, encrypted", reads: .cannot),
                Stop(id: "belfry", icon: "bell", title: belfry, key: "Holds your Nostr key.",
                     sub: "Opens it, encrypts it again for your devices, keeps no copy.", reads: .passes, lit: true),
                Stop(id: "mine", icon: "laptopcomputer.and.iphone", title: "Your devices"),
            ], stretches: ["Encrypted", "Encrypted", "Encrypted"],
            line: "Like e-mail, it’s not end-to-end encrypted.", second: "Messages between members are.")
        case .mail:
            return Drawing(title: "Through your belfry", e2e: false, stops: [
                Stop(id: "server", icon: "envelope", title: "Their mail server", reads: .can),
                Stop(id: "belfry", icon: "bell", title: belfry, sub: "Encrypts it for your devices at once, keeps no copy.", reads: .passes, lit: true),
                Stop(id: "mine", icon: "laptopcomputer.and.iphone", title: "Your devices"),
            ], stretches: ["Usually encrypted", "Encrypted"],
            line: "Like any e-mail, it’s not end-to-end encrypted.", second: "Messages between members are.")
        case .channelMail(let channel, let itsPeople):
            return Drawing(title: "Through your belfry", e2e: false, stops: [
                Stop(id: "server", icon: "envelope", title: "Their mail server", reads: .can),
                Stop(id: "belfry", icon: "bell", title: belfry, sub: "Keeps it in \(channel), like any channel message.", reads: .can, lit: true),
                Stop(id: "team", icon: "laptopcomputer.and.iphone", title: itsPeople ? "Your team’s devices" : "Every member’s devices",
                     sub: itsPeople ? nil : "Each member of \(community) can read it.", reads: itsPeople ? nil : .can),
            ], stretches: ["Usually encrypted", "Encrypted"],
            line: "Like any e-mail, it’s not end-to-end encrypted.", second: itsPeople ? "Comments for the team never leave the belfry." : "Comments aren’t e-mailed. Every member can read them.")
        case .agents(let agents, let many):
            // the readers: the people, the belfry, every such agent by its own name (its model under
            // it), never the provider (docs/panes.md, MSG-110); MANY: a group
            let names = listOf(agents.map(\.name)), several = agents.count > 1
            return Drawing(title: "Your belfry can read this", e2e: false, stops: [
                Stop(id: "mine", icon: "laptopcomputer.and.iphone", title: many ? "The devices of the people here" : "Your devices"),
                Stop(id: "belfry", icon: "bell", title: belfry, key: "Runs \(names)",
                     sub: "and passes \(many ? "the" : "your") messages to \(several ? "them" : "it").", reads: .passes, lit: true),
            ] + agents.map { Stop(id: $0.id, icon: "sparkles", title: $0.name, sub: $0.model, reads: many ? .can : .toAnswer) },
            // one stretch fewer than stops: between two agents there is no way to draw
            stretches: ["Encrypted", "Encrypted on the way (HTTPS)"],
            line: many ? "Not end-to-end encrypted: \(names) \(several ? "are" : "is") here too." : "Not end-to-end encrypted: \(names) has to read it to answer.",
            second: many ? "Only the people here see this conversation." : "No other member sees this conversation.")
        case .e2e:
            return Drawing(title: "End-to-end encrypted", e2e: true, stops: [
                Stop(id: "theirs", icon: "laptopcomputer.and.iphone", title: "Their devices"),
                Stop(id: "belfry", icon: "bell", title: belfry, sub: "Stores it and delivers it.", reads: .cannot),
                Stop(id: "mine", icon: "laptopcomputer.and.iphone", title: "Your devices"),
            ], stretches: ["Encrypted on their device", "Still encrypted"],
            line: "Only the devices in this conversation can read it.", second: "Each device has its own key. The belfry holds none.")
        }
    }
}

extension View {
    /// The lock sheet of KIND; WHO (end-to-end): its last row pushes that conversation's
    /// who-can-read (Encryption) screen.
    func lockPathSheet(_ kind: LockPath.Kind, isPresented: Binding<Bool>, who: String? = nil) -> some View {
        sheet(isPresented: isPresented) {
            LockPathSheet(kind: kind, who: who)
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
        }
    }
}

struct LockPathSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let kind: LockPath.Kind
    var who: String? = nil
    /// A screen of its own (a menu's row), not the sheet.
    var pushed = false

    var body: some View {
        if pushed { content } else if who != nil { NavigationStack { content.toolbar(.hidden, for: .navigationBar) } } else { content }
    }

    private var content: some View {
        let d = LockPath.drawing(kind, community: model.config.name)
        return ScrollView {
            VStack(spacing: 0) {
                Group {
                    if d.e2e { DoubleLockIcon(size: 34) } else { BelfryLockIcon(size: 34) }
                }
                .padding(.top, 28)
                Text(d.title).font(.title2.weight(.bold)).padding(.top, 10).padding(.bottom, 18)
                    .accessibilityAddTraits(.isHeader)
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(d.stops.enumerated()), id: \.element.id) { i, stop in
                        StopRow(stop: stop)
                        if i < d.stretches.count { Stretch(words: d.stretches[i], e2eStretch: d.e2e) }
                    }
                }
                VStack(alignment: .leading, spacing: 6) {
                    Text(d.line).font(.body)
                    Text(d.second).font(.body).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 20)
                if let who {
                    // MSG-104: the sheet's one row, to the existing who-can-read screen
                    NavigationLink { EncryptionScreen(conv: who) } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "laptopcomputer.and.iphone").foregroundStyle(.secondary)
                            Text("See who can read it").foregroundStyle(.primary)
                            Spacer()
                            Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                        }
                        .padding(.horizontal, 16).frame(minHeight: 48)
                        .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .padding(.top, 20)
                    .accessibilityIdentifier("lock-sheet-more")
                }
            }
            .padding(.horizontal, 18)
            .padding(.bottom, 24)
        }
        .accessibilityIdentifier("belfry-lock-sheet")
    }

    private struct StopRow: View {
        let stop: LockPath.Stop
        var body: some View {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: stop.icon)
                    .font(.system(size: 17, weight: .regular))
                    .frame(width: 36, height: 36)
                    .background(stop.lit ? Color(uiColor: .systemBackground) : Color(uiColor: .secondarySystemFill), in: Circle())
                VStack(alignment: .leading, spacing: 3) {
                    Text(stop.title).font(.headline)
                    if stop.key != nil || stop.sub != nil { detail.font(.subheadline) }
                    if let r = stop.reads { ReadsPill(reads: r).padding(.top, 3) }
                }
                .padding(.top, stop.sub == nil && stop.reads == nil ? 7 : 0)
                Spacer(minLength: 0)
            }
            .padding(stop.lit ? 10 : 0)
            .padding(.horizontal, stop.lit ? 0 : 10)
            .background {
                if stop.lit {
                    RoundedRectangle(cornerRadius: 14).fill(LockColors.orange.opacity(0.12))
                    RoundedRectangle(cornerRadius: 14).strokeBorder(LockColors.orange.opacity(0.55), lineWidth: 1)
                }
            }
            .accessibilityElement(children: .combine)
        }

        private var detail: Text {
            let sub = Text(stop.sub ?? "").foregroundColor(.secondary)
            guard let key = stop.key else { return sub }
            return Text(Image(systemName: "key.horizontal")) + Text(" " + key + " ").bold() + sub
        }
    }

    private struct Stretch: View {
        let words: String
        var e2eStretch = false
        var body: some View {
            HStack(spacing: 12) {
                ZStack {
                    Rectangle().stroke(style: StrokeStyle(lineWidth: 1.5, dash: [3, 3]))
                        .frame(width: 0.5).foregroundStyle(.quaternary)
                    (e2eStretch ? AnyView(DoubleLockIcon(size: 13)) : AnyView(BelfryLockIcon(size: 12))).foregroundStyle(.secondary)
                        .padding(.vertical, 2).background(Color(uiColor: .systemBackground))
                }
                .frame(width: 36, height: 30)
                Text(words).font(.footnote).foregroundStyle(.secondary)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .accessibilityElement(children: .combine)
        }
    }

    private struct ReadsPill: View {
        let reads: LockPath.Reads
        var body: some View {
            let green = reads == .cannot
            Label(reads == .cannot ? "Can’t read it" : reads == .can ? "Can read it" : reads == .toAnswer ? "Reads it to answer" : "Reads it as it passes",
                  systemImage: green ? "eye.slash" : "eye")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(green ? LockColors.green : LockColors.orange)
                .padding(.horizontal, 8).padding(.vertical, 3)
                .background((green ? LockColors.green : LockColors.orange).opacity(0.14), in: Capsule())
        }
    }
}

enum LockColors {
    static let green = Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? .systemGreen : UIColor(red: 0.10, green: 0.45, blue: 0.20, alpha: 1) })
    static let orange = Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? .systemOrange : UIColor(red: 0.62, green: 0.34, blue: 0.0, alpha: 1) })
}

// MSG-104 (board messages/lock-shapes, 14 Dec): the same paths on every platform, 24-unit box,
// round 2-unit strokes. Through the belfry = the plain single lock; end-to-end = the double lock
// (the gap between the two locks kept: the back one is cut where the front one stands).

private struct LockShape: Shape {
    let body: CGRect, r: CGFloat, shackle: (from: CGPoint, center: CGPoint, radius: CGFloat, to: CGPoint)
    func path(in rect: CGRect) -> Path {
        let k = min(rect.width, rect.height) / 24
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: rect.minX + x * k, y: rect.minY + y * k) }
        var path = Path(roundedRect: CGRect(x: rect.minX + body.minX * k, y: rect.minY + body.minY * k, width: body.width * k, height: body.height * k), cornerRadius: r * k)
        path.move(to: p(shackle.from.x, shackle.from.y))
        path.addLine(to: p(shackle.center.x - shackle.radius, shackle.center.y))
        path.addArc(center: p(shackle.center.x, shackle.center.y), radius: shackle.radius * k, startAngle: .degrees(180), endAngle: .degrees(360), clockwise: false)
        path.addLine(to: p(shackle.to.x, shackle.to.y))
        return path
    }
}

private enum LockPaths {
    // <rect x="5" y="11" width="14" height="10" rx="2"/><path d="M8 11V7a4 4 0 0 1 8 0v4"/>
    static let plain = LockShape(body: CGRect(x: 5, y: 11, width: 14, height: 10), r: 2,
                                 shackle: (CGPoint(x: 8, y: 11), CGPoint(x: 12, y: 7), 4, CGPoint(x: 16, y: 11)))
    // back: <rect x="1.5" y="7.5" width="10" height="8" rx="1.7"/><path d="M4 7.5V5.5a2.5 2.5 0 0 1 5 0v2"/>
    static let back = LockShape(body: CGRect(x: 1.5, y: 7.5, width: 10, height: 8), r: 1.7,
                                shackle: (CGPoint(x: 4, y: 7.5), CGPoint(x: 6.5, y: 5.5), 2.5, CGPoint(x: 9, y: 7.5)))
    // front: <rect x="10.5" y="13" width="12" height="9" rx="1.8"/><path d="M13.3 13v-2.5a3.2 3.2 0 0 1 6.4 0V13"/>
    static let front = LockShape(body: CGRect(x: 10.5, y: 13, width: 12, height: 9), r: 1.8,
                                 shackle: (CGPoint(x: 13.3, y: 13), CGPoint(x: 16.5, y: 10.5), 3.2, CGPoint(x: 19.7, y: 13)))
}

/// The plain single lock (through the belfry: outside Nostr, e-mail).
struct PlainLockIcon: View {
    var size: CGFloat = 13
    var body: some View {
        LockPaths.plain.stroke(style: StrokeStyle(lineWidth: 2 * size / 24 * strokeBoost, lineCap: .round, lineJoin: .round))
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
    /// Small sizes read thin with the board's 2-unit stroke: thicker under 20 pt.
    private var strokeBoost: CGFloat { size < 20 ? 1.25 : 1 }
}

/// The double lock (end-to-end: people, private groups, Notes).
struct DoubleLockIcon: View {
    var size: CGFloat = 13
    var body: some View {
        let w = 2 * size / 24 * (size < 20 ? 1.25 : 1)
        let k = size / 24
        let style = StrokeStyle(lineWidth: w, lineCap: .round, lineJoin: .round)
        ZStack {
            LockPaths.back.stroke(style: style)
                .mask {
                    // <mask>: everything but the front lock's body (rx 3) and its shackle at 4.4
                    ZStack {
                        Rectangle()
                        RoundedRectangle(cornerRadius: 3 * k).frame(width: 15 * k, height: 12 * k)
                            .position(x: (9 + 7.5) * k, y: (11.5 + 6) * k).blendMode(.destinationOut)
                        LockShape(body: .zero, r: 0, shackle: (CGPoint(x: 13.3, y: 13), CGPoint(x: 16.5, y: 10.5), 3.2, CGPoint(x: 19.7, y: 13)))
                            .stroke(style: StrokeStyle(lineWidth: 4.4 * k, lineCap: .round, lineJoin: .round)).blendMode(.destinationOut)
                    }
                    .compositingGroup()
                }
            LockPaths.front.stroke(style: style)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}
