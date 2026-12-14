import BelfryCore
import SwiftUI

// One shape (canvas one-shape/anatomy, 2026-11-22): every header is two lines at most, the title
// then one row of one-colour icons with counts (each left out at zero). The lead item is in the
// accent colour (open e-mails, an event's date, "From <sender>"); people come next; no avatars,
// no message count. Nothing clips: when the row is too narrow, items leave in HeaderRow.dropOrder
// (owner, files, to-dos, photos, comments, pinned); the lead and people stay. Every item has a
// spoken label.

/// Whose face leads a header row (CH-99).
struct HeaderFace: Hashable {
    let address: String
    let name: String?
    let unverified: Bool
}

struct HeaderItem: Identifiable, Hashable {
    /// lead, people, owner, pinned, todos, files, photos, comments, events, state, done…
    let key: String
    let icon: String?
    let text: String
    let label: String
    var accent = false
    /// A chip (the e-mail state): text on a tinted capsule.
    var chip = false
    var tint: Color? = nil
    /// A sender's face before the text (CH-99), in place of an icon.
    var face: HeaderFace? = nil
    /// The through-the-belfry lock right after the text (an e-mail thread's sender, MSG-103).
    var lock = false
    var id: String { key }

    static func count(_ key: String, _ icon: String, _ n: Int, _ one: String, _ many: String) -> HeaderItem? {
        n > 0 ? HeaderItem(key: key, icon: icon, text: "\(n)", label: "\(n) \(n == 1 ? one : many)") : nil
    }
}

/// The header's second line. What fits is worked out from estimated widths (HeaderRow.fit):
/// no ViewThatFits in a navigation bar, whose children it measures again and again while the bar
/// and the keyboard move (testKeyboardComposer hung with it, 2026-11-22).
struct IconRow: View {
    let items: [HeaderItem]
    var font: Font = .caption
    /// The width the row may take; nil = a header's (the screen minus the bar's side buttons).
    var budget: CGFloat? = nil
    /// A tap on an item's lock (its sheet); nil: the lock is only drawn.
    var lockTap: (() -> Void)? = nil

    var body: some View {
        line(fitted)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(items.map(\.label).joined(separator: ", "))
    }

    /// Points per character of the row's small type, plus the icon and the chip's padding.
    static func width(_ it: HeaderItem) -> Double {
        Double(it.text.count) * 6.6 + (it.icon == nil && it.face == nil ? 0 : 15) + (it.chip ? 12 : 0) + (it.lock ? 16 : 0)
    }

    private var fitted: [HeaderItem] {
        let room = Double(budget ?? (UIScreen.main.bounds.width - 150))
        let keep = Set(HeaderRow.fit(items.map { (key: $0.key, width: IconRow.width($0)) }, budget: room, gap: 8))
        return items.filter { keep.contains($0.key) }
    }

    private func line(_ list: [HeaderItem]) -> some View {
        HStack(spacing: 8) {
            ForEach(list) { it in cell(it) }
        }
        .font(font).monospacedDigit().lineLimit(1).fixedSize()
    }

    @ViewBuilder private func cell(_ it: HeaderItem) -> some View {
        if it.chip {
            Text(it.text).font(font.weight(.semibold))
                .padding(.horizontal, 6).padding(.vertical, 1)
                .background((it.tint ?? .secondary).opacity(0.15), in: Capsule())
                .foregroundStyle(it.tint ?? .secondary)
        } else {
            HStack(spacing: 3) {
                if let f = it.face { SenderFace(address: f.address, name: f.name, unverified: f.unverified, size: 14) }
                else if let icon = it.icon { Image(systemName: icon).imageScale(.small) }
                if !it.text.isEmpty { Text(it.text) }
                if it.lock {
                    if let lockTap {
                        Button(action: lockTap) {
                            BelfryLockIcon(size: 11).foregroundStyle(.secondary).frame(width: 18, height: 18).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("belfry-lock")
                    } else {
                        BelfryLockIcon(size: 11).foregroundStyle(.secondary)
                    }
                }
            }
            .foregroundStyle(it.tint ?? (it.accent ? Color.brand : Color.secondary))
            .fontWeight(it.accent ? .semibold : .regular)
        }
    }
}

/// The two-line header in a navigation bar's principal slot: the title (one line), then the row.
/// Tapping it opens the expanded level (pull-down).
struct OneHeader: View {
    /// The width a header may take (the same budget as its icon row).
    static var room: CGFloat { UIScreen.main.bounds.width - 150 }

    /// The whole gap between the bar's side buttons (LEADING / TRAILING = how many on each side).
    /// A title view that wide cannot be centred, so the bar lays it out in the gap: it starts right
    /// after the back (or ☰) button and its caret ends right before the trailing buttons (Xavier,
    /// 2026-12-08: "left align every thing in the top header and the carret … right aligned").
    static func gap(leading: Int, trailing: Int) -> CGFloat {
        let left: CGFloat = leading > 0 ? 64 : 16
        let right: CGFloat = trailing == 0 ? 16 : trailing == 1 ? 64 : 120
        return max(120, UIScreen.main.bounds.width - left - right - 12)
    }
    @EnvironmentObject private var model: AppModel
    let title: String
    let items: [HeaderItem]
    var glyph: AnyView? = nil
    var chevron: Bool = true
    var open: Bool = false
    /// The width it takes in the bar (`gap`); nil: its own width, centred.
    var width: CGFloat? = nil
    var typingPlace: String? = nil
    /// A tap on the row's lock (`HeaderItem.lock`): its sheet, not the pull-down.
    var lockTap: (() -> Void)? = nil
    var tap: () -> Void = {}

    var body: some View {
        Button(action: tap) {
            // everything from the left, the caret at the right end (Xavier, 2026-12-08)
            HStack(spacing: 6) {
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 4) {
                        if let glyph { glyph }
                        Text(title).font(.headline).foregroundStyle(.primary).lineLimit(1).truncationMode(.tail)
                    }
                    if let typingPlace {
                        WritingSwitch(center: model.typing, place: typingPlace) {
                            if !items.isEmpty { IconRow(items: items, font: .caption2, lockTap: lockTap) }
                        }
                    } else if !items.isEmpty {
                        IconRow(items: items, font: .caption2, lockTap: lockTap)
                    }
                }
                Spacer(minLength: 0)
                if chevron {
                    Image(systemName: "chevron.down").font(.caption.weight(.bold)).foregroundStyle(.secondary)
                        .rotationEffect(.degrees(open ? 180 : 0))
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        // never wider than the bar between its side buttons: a long title ran under the right edge,
        // cut without "…", and took the icons with it (Xavier's recording, 2026-12-07)
        .frame(width: width ?? OneHeader.gap(leading: 1, trailing: 0), alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Shows more")
        .accessibilityActions {
            if let lockTap { Button("Through your belfry: how it travels", action: lockTap) }
        }
    }
}
