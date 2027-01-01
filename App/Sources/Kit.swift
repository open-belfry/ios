import BelfryCore
import SwiftUI

// Shared pieces that carry the owner's UI rules (CLAUDE.md "UI rules"):
// - every button locks the moment it is tapped and shows progress until its work is done
//   (BusyButton; a second tap within 600 ms is swallowed even after the work ended);
// - menus and sheets are Discord-style grouped lists with a line icon (ActionRow);
// - a pod's mark is a polygon with one side per member (PodShape).

/// A button that runs ACTION once: disabled with a spinner until it returns.
struct BusyButton<Label: View>: View {
    var role: ButtonRole?
    let action: () async -> Void
    @ViewBuilder let label: () -> Label
    @State private var busy = false
    @State private var lastTap = Date.distantPast

    init(role: ButtonRole? = nil, action: @escaping () async -> Void, @ViewBuilder label: @escaping () -> Label) {
        self.role = role
        self.action = action
        self.label = label
    }

    var body: some View {
        Button(role: role) {
            guard !busy, Date().timeIntervalSince(lastTap) > 0.6 else { return }
            lastTap = Date()
            busy = true
            Task { @MainActor in
                await action()
                busy = false
            }
        } label: {
            HStack(spacing: 8) {
                label()
                if busy { ProgressView().controlSize(.small) }
            }
        }
        .disabled(busy)
    }
}

extension BusyButton where Label == Text {
    init(_ title: String, role: ButtonRole? = nil, action: @escaping () async -> Void) {
        self.init(role: role, action: action) { Text(title) }
    }
}

/// One row of a Discord-style action list: a line icon, a title, an optional detail.
struct ActionRow: View {
    let icon: String
    let title: String
    var detail: String?
    var destructive = false
    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: icon)
                .font(.body)
                .frame(width: 24)
                .foregroundStyle(destructive ? Color.red : Color.secondary)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).foregroundStyle(destructive ? Color.red : Color.primary)
                if let detail { Text(detail).font(.caption).foregroundStyle(.secondary) }
            }
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
    }
}

/// A row that runs an action once (locks with a spinner).
struct ActionButtonRow: View {
    let icon: String
    let title: String
    var detail: String?
    var destructive = false
    let action: () async -> Void
    var body: some View {
        BusyButton(role: destructive ? .destructive : nil, action: action) {
            ActionRow(icon: icon, title: title, detail: detail, destructive: destructive)
        }
        .buttonStyle(.plain)
    }
}

/// A regular polygon with SIDES sides, point up (3: a triangle a little lower), or a circle.
struct PodShape: Shape {
    let members: Int
    func path(in rect: CGRect) -> Path {
        let s = min(rect.width, rect.height)
        let scale = s / 24
        if PodShapes.isCircle(members) {
            return Path(ellipseIn: CGRect(x: rect.midX - 9 * scale, y: rect.midY - 9 * scale, width: 18 * scale, height: 18 * scale))
        }
        let n = PodShapes.sides(members)
        let r = 9.5 * scale
        let cx = rect.midX
        let cy = rect.midY + (n == 3 ? 1.5 * scale : 0)
        var p = Path()
        for i in 0..<n {
            let a = CGFloat(-Double.pi / 2 + Double(i) * 2 * Double.pi / Double(n))
            let pt = CGPoint(x: cx + r * cos(a), y: cy + r * sin(a))
            if i == 0 { p.move(to: pt) } else { p.addLine(to: pt) }
        }
        p.closeSubpath()
        return p
    }
}

/// A channel's mark: #, 📅, 📝 or the pod's shape.
struct ChannelGlyph: View {
    let group: Channel
    var size: CGFloat = 20
    var body: some View {
        if group.isPod {
            PodShape(members: group.members.count)
                .stroke(Color.secondary, style: StrokeStyle(lineWidth: 1.6, lineJoin: .round))
                .frame(width: size, height: size)
                .accessibilityLabel("Group")
        } else {
            Text(group.icon).font(.system(size: size * 0.85, weight: .semibold)).frame(width: size, height: size)
                .accessibilityHidden(true)
        }
    }
}

/// A small rounded label.
struct Chip: View {
    let text: String
    var icon: String?
    var tint: Color = .secondary
    var body: some View {
        HStack(spacing: 4) {
            if let icon { Image(systemName: icon) }
            Text(text)
        }
        .font(.caption2.weight(.semibold))
        .padding(.horizontal, 7).padding(.vertical, 2)
        .background(tint.opacity(0.12), in: Capsule())
        .foregroundStyle(tint)
    }
}

/// Focuses a sheet's first input once the presentation transition settles (never during screenshot runs).
@MainActor
func focusSoon(_ model: AppModel, when condition: Bool = true, _ set: @escaping @MainActor () -> Void) {
    guard condition, model.launch.screen == nil, model.launch.signin == nil, model.launch.guest == nil, model.launch.card == nil else { return }
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { set() }
}

/// A QR code on a white card (scannable in dark mode too), backed by `QR`'s shared cache.
struct QRCodeImage: View {
    let text: String
    var size: CGFloat? = 220
    var maxWidth: CGFloat? = nil
    var padding: CGFloat = 12
    var cornerRadius: CGFloat = 16
    var accessibilityLabel: String = "QR code"

    var body: some View {
        if let img = QR.image(text) {
            Image(uiImage: img)
                .interpolation(.none)
                .resizable()
                .scaledToFit()
                .frame(width: size, height: size)
                .frame(maxWidth: maxWidth)
                .padding(padding)
                .background(Color.white, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                .accessibilityLabel(accessibilityLabel)
        }
    }
}

/// An icon-only copy button with checkmark + haptic feedback for two seconds.
struct CopyIconButton: View {
    let text: String
    var label = "Copy the address"
    @State private var copied = false

    var body: some View {
        Button {
            guard !copied else { return }
            UIPasteboard.general.string = text
            copied = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { copied = false }
        } label: {
            Image(systemName: copied ? "checkmark" : "doc.on.doc")
                .contentTransition(.symbolEffect(.replace))
        }
        .sensoryFeedback(.success, trigger: copied) { _, new in new }
        .accessibilityLabel(copied ? "Copied" : label)
    }
}

/// A circular avatar face from a name, optional HTTPS picture URL, and deterministic color seed.
struct FaceCircle: View {
    let name: String
    let picture: String?
    let seed: String
    var size: CGFloat = 36

    var body: some View {
        ZStack {
            Circle().fill(color)
            if let pic = picture, pic.hasPrefix("https://"), let url = URL(string: pic) {
                CachedImage(url: url) { $0.resizable().scaledToFill() } placeholder: { initials }
                    .clipShape(Circle())
            } else {
                initials
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    private var initials: some View {
        Text(String((name.isEmpty ? "?" : name).prefix(1)).uppercased())
            .font(.system(size: size * 0.42, weight: .semibold))
            .foregroundStyle(.white)
    }

    private var color: Color {
        let palette: [Color] = [.blue, .teal, .indigo, .orange, .pink, .green, .purple, .brown]
        let n = seed.utf8.prefix(6).reduce(0) { $0 &+ Int($1) }
        return palette[n % palette.count]
    }
}

struct Avatar: View {
    @EnvironmentObject var model: AppModel
    let pubkey: String
    var size: CGFloat = 36

    var body: some View {
        FaceCircle(name: Derive.realName(pubkey, model.profiles), picture: model.profiles[pubkey]?.picture, seed: pubkey, size: size)
    }
}

struct CountBadge: View {
    let n: Int
    var tint: Color? = nil
    var body: some View {
        Text(n > 99 ? "99+" : "\(n)").font(.caption.weight(.bold)).monospacedDigit()
            .padding(.horizontal, 7).frame(minWidth: 22, minHeight: 22)
            .background(tint ?? Theme.accent, in: Capsule())
            .foregroundStyle(tint == nil ? Theme.onAccent : .white)
            .accessibilityLabel("\(n) new")
    }
}

/// The open channel or message, from anywhere (search results, cards, links).
struct OpenChannelKey: EnvironmentKey { static let defaultValue: (String, String?) -> Void = { _, _ in } }

extension EnvironmentValues {
    var openChannel: (String, String?) -> Void {
        get { self[OpenChannelKey.self] }
        set { self[OpenChannelKey.self] = newValue }
    }
}

/// A group's name where a list row or a header shows it (SPEC 19.42, the lead 2026-11-18): the
/// name; while it has not arrived, no text but the system's placeholder bar (about 40% of the row,
/// the text's height, read as "Loading"); still unknown after ~5 s online, the kind's word
/// ("Channel", "Group", "Event", "Proposal"). Never any part of the id. PREFIX ("#") only with a name.
struct GroupTitle: View {
    @EnvironmentObject var model: AppModel
    let group: BelfryCore.Group?
    let id: String
    var prefix = ""
    @State private var gaveUp = false

    var body: some View {
        if let g = group, g.named {
            Text(prefix + g.name)
        } else if AppGroups.isAppGroup(id) {
            // what it is, from its id, until the record says whose and for which event (never a grey bar)
            Text(AppGroups.isHosts(id) ? "Hosts of an event" : "Application to an event")
        } else if gaveUp {
            Text(BelfryCore.Group.kindTitle(id))
        } else {
            Text("Loading the name")
                .redacted(reason: .placeholder)
                .containerRelativeFrame(.horizontal, alignment: .leading) { w, _ in w * 0.4 }
                .accessibilityLabel("Loading")
                .task(id: id) {
                    // ~5 s online without a name: the kind's word, so nothing shimmers forever
                    var online = 0
                    while !Task.isCancelled && online < 10 {
                        try? await Task.sleep(for: .milliseconds(500))
                        if model.online { online += 1 }
                    }
                    if !Task.isCancelled { gaveUp = true }
                }
        }
    }
}

/// A screen pushed by a view's own `navigationDestination(item:)` / `(isPresented:)`: swiping from
/// the left edge goes back to its parent (Xavier, 2026-11-20: on a thread the swipe opened the
/// drawer, whose edge strip only knew the place's path).
private struct OverRoot: ViewModifier {
    @EnvironmentObject var model: AppModel
    @State private var counted = false
    func body(content: Content) -> some View {
        content
            .coversTabBar()
            .onAppear { if !counted { counted = true; model.pushedOverRoot += 1 } }
            .onDisappear { if counted { counted = false; model.pushedOverRoot = max(0, model.pushedOverRoot - 1) } }
    }
}

extension View {
    func overRoot() -> some View { modifier(OverRoot()) }
}

/// CH-121 (Xavier, 21 Dec): a tap on a message's face opens that person's profile, in a thread, a
/// to-do's feed and an e-mail thread as in a channel.
private struct FaceOpens: ViewModifier {
    @EnvironmentObject var model: AppModel
    let pubkey: String
    func body(content: Content) -> some View {
        content
            .contentShape(Circle())
            .onTapGesture { hideKeyboard(); model.openProfile = pubkey }
            .accessibilityAddTraits(.isButton)
            .accessibilityHint("Opens the profile")
    }
}
extension View {
    func faceOpens(_ pubkey: String) -> some View { modifier(FaceOpens(pubkey: pubkey)) }
}

/// A filter chip as the Messages list has them (boards messages/filter-*): Groups (CH-123) and
/// Files (CH-122) use the same.
struct FilterChip: View {
    let title: String
    let on: Bool
    let id: String
    let pick: () -> Void
    var body: some View {
        chip
        .accessibilityAddTraits(on ? .isSelected : [])
        .accessibilityIdentifier(id)
    }
    /// The system's bordered button, filled when picked.
    @ViewBuilder private var chip: some View {
        let b = Button(action: pick) { Text(title).font(.subheadline).lineLimit(1) }
        if on { b.buttonStyle(.brand) } else { b.buttonStyle(.bordered).buttonBorderShape(.capsule).tint(.secondary).foregroundStyle(.primary) }
    }
}

/// A row of filter chips; more than fit scroll sideways inside the row (the screen never does).
struct FilterChipRow<Key: Hashable>: View {
    let chips: [(key: Key, title: String, id: String)]
    @Binding var picked: Key
    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(Array(chips.enumerated()), id: \.offset) { _, c in
                    FilterChip(title: c.title, on: picked == c.key, id: c.id) { picked = c.key }
                }
            }
            .padding(.horizontal, 16)
        }
    }
}

/// A list's own search field, its first row. Not the navigation bar's: that one stayed in place
/// over the page underneath during a back swipe (Xavier, 2026-12-07).
struct ListSearchField: View {
    @Binding var text: String
    var prompt = "Search"
    let id: String
    /// Asks for the keyboard when the screen has come in.
    var focusOnOpen = false
    @FocusState private var focused: Bool
    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField(prompt, text: $text).font(.body)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
                .submitLabel(.search)
                .focused($focused)
                .accessibilityIdentifier(id)
            if !text.isEmpty {
                Button { text = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                    .buttonStyle(.plain).accessibilityLabel("Clear the search")
            }
        }
        .padding(.horizontal, 12).frame(height: 40)
        .background(Color(uiColor: .tertiarySystemFill), in: Capsule())
        .task {
            guard focusOnOpen, text.isEmpty else { return }
            try? await Task.sleep(nanoseconds: 500_000_000)
            focused = true
        }
    }
}
