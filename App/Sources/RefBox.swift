import BelfryCore
import SwiftUI

// References in a message (SPEC 19.49; boards channels/link-preview-end, link-preview-inline;
// #issues c92a9f45): a message's text with its last reference, when the text ends with it, taken
// out and shown as a preview box under it. The names inside the text are MarkdownText's.

/// A message's text and, under it, the box of the reference it ends with.
struct MessageText: View {
    @EnvironmentObject var model: AppModel
    let text: String
    /// Event cards the message shows anyway (its event links): the box doesn't repeat them.
    var shownEvents: [EventRef] = []

    var body: some View {
        let s = References.split(text, domain: model.config.domain)
        if !s.text.isEmpty { MarkdownText(text: s.text) }
        if let box = s.box { RefBox(target: box, shownEvents: shownEvents) }
    }
}

/// Long messages seen before on this phone (Xavier, 2026-12-08: "long messages are shortened with
/// show more unless it's the first time we see it"). The first time a long message is drawn it is
/// whole, and stays so until the app is closed; from then on it opens shortened.
enum SeenLong {
    private static let key = "seen-long-messages"
    private static let keep = 3000
    private static let forceSeen = ProcessInfo.processInfo.arguments.contains("longfeedseen")
    private static var fresh = Set<String>()
    private static var seen: [String] = UserDefaults.standard.stringArray(forKey: key) ?? []
    private static var seenSet = Set(seen)
    private static var saveWork: DispatchWorkItem?

    /// Longer than a screen's worth: about 600 characters or 12 lines.
    static func isLong(_ text: String) -> Bool {
        if text.count > 600 { return true }
        var lines = 0
        for c in text where c.isNewline { lines += 1; if lines > 12 { return true } }
        return false
    }

    /// Whether ID is drawn whole: its first time on this phone (and the rest of this run).
    @MainActor static func whole(_ id: String) -> Bool {
        if forceSeen { return false } // the screenshot of a seen one
        if fresh.contains(id) { return true }
        if seenSet.contains(id) { return false }
        fresh.insert(id)
        seen.append(id)
        seenSet.insert(id)
        if seen.count > keep { let cut = seen.count - keep; seenSet.subtract(seen.prefix(cut)); seen.removeFirst(cut) }
        saveWork?.cancel()
        let work = DispatchWorkItem { UserDefaults.standard.set(seen, forKey: key) }
        saveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: work)
        return true
    }
}

/// The messages folded at their author's `---` that were opened (MSG-111): shared, so the
/// "Show more" under a message's pictures and its text agree.
@MainActor final class AuthorFolds: ObservableObject {
    static let shared = AuthorFolds()
    @Published var open = Set<String>()
    func toggle(_ id: String) { if open.contains(id) { open.remove(id) } else { open.insert(id) } }
}

/// "Show more" / "Show less" of a message folded at its `---` line (MSG-111): drawn after the
/// message's pictures; nothing for a message without such a line.
struct AuthorFoldButton: View {
    let id: String
    let text: String
    @ObservedObject private var folds = AuthorFolds.shared

    var body: some View {
        if LongMessage<EmptyView>.authorFold(text) != nil {
            let isOpen = folds.open.contains(id)
            Button(isOpen ? "Show less" : "Show more") { withAnimation(.snappy(duration: 0.2)) { folds.toggle(id) } }
                .font(.subheadline.weight(.semibold))
                .buttonStyle(.borderless)
                .accessibilityIdentifier(isOpen ? "show-less" : "show-more")
        }
    }
}

/// A message's text, shortened to about eight lines with "Show more" when it is long and was seen
/// before; "Show less" puts it back. A line holding only `---` is where its author folds it
/// (MSG-111): what is before it shows, always (also the first time); open, the line is a thin rule.
struct LongMessage<Content: View>: View {
    let id: String
    let text: String
    /// The author's fold draws PART (the text before the line, or after it): given, the message
    /// folds at its `---`; its button is `AuthorFoldButton`, placed by the row after the pictures.
    var part: ((String) -> AnyView)? = nil
    @ViewBuilder var content: () -> Content
    @State private var open: Bool?
    @ObservedObject private var folds = AuthorFolds.shared

    /// Where the author folds it: only when that comes before the place it would fold anyway.
    static func authorFold(_ text: String) -> (before: String, after: String)? {
        guard let f = Markdown.fold(text), !SeenLong.isLong(f.before) else { return nil }
        return f
    }

    /// The whole message; its `---` line, when it has one, is the thin rule and never the three
    /// dashes (also where the length fold cut first: the text before the line was long itself).
    @ViewBuilder private var whole: some View {
        if let part, let f = Markdown.fold(text) {
            part(f.before)
            Divider().padding(.vertical, 4)
            if !f.after.isEmpty { part(f.after) }
        } else {
            content()
        }
    }

    var body: some View {
        if let part, let f = LongMessage.authorFold(text) {
            part(f.before)
            if folds.open.contains(id) {
                Divider().padding(.vertical, 4)
                if !f.after.isEmpty { part(f.after) }
            }
        } else if !SeenLong.isLong(text) { whole } else {
            let isOpen = open ?? SeenLong.whole(id)
            VStack(alignment: .leading, spacing: 4) {
                if isOpen {
                    whole
                } else {
                    VStack(alignment: .leading, spacing: 4) { whole }
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(height: UIFont.preferredFont(forTextStyle: .body).lineHeight * 8, alignment: .top)
                        .clipped()
                        // the cut fades out: a line is never shown sliced in half
                        .mask(LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .black, location: 0.78), .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom))
                }
                // shown only once it was seen before: a message read for the first time has no button
                if !(open == nil && isOpen) {
                    Button(isOpen ? "Show less" : "Show more") { withAnimation(.snappy(duration: 0.2)) { open = !isOpen } }
                        .font(.subheadline.weight(.semibold))
                        .buttonStyle(.borderless)
                        .accessibilityIdentifier(isOpen ? "show-less" : "show-more")
                }
            }
        }
    }
}

/// The links the names inside a text carry for a message and a to-do (the app's own schemes, as
/// belfry-channel / belfry-event / belfry-user).
enum RefLink {
    static func message(_ group: String, _ id: String) -> URL? { URL(string: "belfry-message://open/" + MailThreads.encodeURIComponent(group) + "/" + id) }
    static func todo(_ group: String, _ task: String) -> URL? {
        URL(string: "belfry-todo://open/" + MailThreads.encodeURIComponent(group) + "/" + MailThreads.encodeURIComponent(task))
    }
}

extension AppModel {
    /// Opens what a reference points to; false for a page outside the app (a drop box).
    @discardableResult
    func open(_ o: RefOpen, openChannel: (String, String?) -> Void) -> Bool {
        switch o {
        case .channel(let id): openChannel(id, nil)
        case .event(let coord): openEvent = coord
        case .message(let g, let id): openChannel(g, id)
        case .todo(let g, let task): openTodo = TodoKey(group: g, task: task)
        case .person(let pk): openProfile = pk
        case .url: return false
        }
        return true
    }

    /// A tapped link that is a reference to something of this belfry (a name inside a text, or
    /// its address behind a label): opened here. False: not one, or nothing the app can open.
    func openRef(_ url: URL, openChannel: (String, String?) -> Void) -> Bool {
        if url.scheme == "belfry-message" || url.scheme == "belfry-todo" {
            let p = url.pathComponents
            guard p.count == 3 else { return false }
            return open(url.scheme == "belfry-todo" ? .todo(group: p[1], task: p[2]) : .message(group: p[1], id: p[2]), openChannel: openChannel)
        }
        guard url.scheme == "https", let t = References.target(url.absoluteString, domain: config.domain), let o = derive.refShown(t).open else { return false }
        return open(o, openChannel: openChannel)
    }
}

/// The preview box of a reference: a channel or group (name, "Channel · N members", its about),
/// an event (its card), a proposal (title, "Proposal in #parent"), a to-do (title, "To-do in
/// #channel · who is on it"), a message (its author, "Message in #channel", two lines of it), a
/// person, a drop box; a lock when I can't open it.
struct RefBox: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.openChannel) private var openChannel
    @Environment(\.openURL) private var openURL
    let target: RefTarget
    var shownEvents: [EventRef] = []
    /// Not here yet: a grey bar first, the kind's word after 5 s.
    @State private var waited = false

    var body: some View {
        let d = model.derive
        let s = d.refShown(target)
        if let ev = s.event {
            // the message's own event card is already there for an event link
            let dup = shownEvents.contains { r in
                let a = r.coord.flatMap { d.calEvent($0) } ?? r.link.flatMap { d.eventByLink($0) }
                let b = ev.coord.flatMap { d.calEvent($0) } ?? ev.link.flatMap { d.eventByLink($0) }
                return (a != nil && a?.coord == b?.coord) || (r.link != nil && r.link == ev.link)
            }
            if !dup { EventCardView(ref: ev) }
        } else {
            Button {
                guard let o = s.open else { return }
                if !model.open(o, openChannel: openChannel), case .url(let u) = o, let url = URL(string: u) { openURL(url) }
            } label: {
                CardFrame {
                    HStack(alignment: .top, spacing: 10) {
                        if let pk = s.face {
                            Avatar(pubkey: pk, size: 32)
                        } else {
                            Image(systemName: s.done ? "checkmark.square" : icon(s.kind)).font(.body).foregroundStyle(.secondary).frame(width: 24)
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            if s.kind == .unknown, let words = model.missingWords(target) {
                                Text(words).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary).accessibilityIdentifier("ref-missing")
                            } else if s.kind == .unknown && !waited {
                                RoundedRectangle(cornerRadius: 4).fill(Color.secondary.opacity(0.25)).frame(width: 120, height: 14)
                                    .accessibilityLabel("Loading")
                            } else {
                                Text(s.title).font(.subheadline.weight(.semibold)).foregroundStyle(s.open == nil ? Color.secondary : Color.primary).lineLimit(2)
                            }
                            if !s.line.isEmpty { Text(s.line + until(s.until)).font(.caption).foregroundStyle(.secondary) }
                            if !s.about.isEmpty { Text(s.about).font(.caption).foregroundStyle(.secondary).lineLimit(2) }
                        }
                        Spacer(minLength: 0)
                        if s.open != nil { Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary) }
                    }
                }
            }
            .buttonStyle(.plain)
            .disabled(s.open == nil)
            .accessibilityIdentifier("ref-box")
            .task { if !waited { try? await Task.sleep(nanoseconds: 5_000_000_000); waited = true } }
            .task(id: target) { await look() }
        }
    }

    /// Not on this phone: asked of the relay while the box is on screen, again every 20 s until
    /// there is a complete answer.
    private func look() async {
        let what: (group: String, id: String)
        switch target {
        case .message(let g?, _, let id): what = (g, id)
        case .todo(let g, let id): what = (g, id)
        default: return
        }
        while !Task.isCancelled, model.engine?.localOnly == false, model.derive.refShown(target).kind == .unknown {
            if await model.findRef(group: what.group, id: what.id) != .unknown { return }
            try? await Task.sleep(nanoseconds: 20_000_000_000)
        }
    }

    /// " · until 12 Nov" for a drop box that ends.
    private func until(_ t: Int?) -> String {
        guard let t else { return "" }
        return " · until " + Date(timeIntervalSince1970: TimeInterval(t)).formatted(.dateTime.day().month(.abbreviated))
    }

    private func icon(_ k: RefShown.Kind) -> String {
        switch k {
        case .todo: return "square"
        case .message: return "bubble.left"
        case .person: return "person"
        case .drop: return "tray.and.arrow.down"
        case .channel: return "number"
        case .group: return "hexagon"
        case .event: return "calendar"
        case .proposal: return "doc.text"
        case .locked: return "lock"
        case .deleted: return "trash"
        case .unknown: return "ellipsis"
        }
    }
}
