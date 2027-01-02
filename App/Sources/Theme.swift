import BelfryCore
import SwiftUI
import UIKit

// The Belfry look, as the web chat's: neutral (near-black on white, near-white on black) unless
// the belfry set branding colours (belfry.json `branding`, web src/core/branding.ts); then its
// primary colour is the tint, with white or near-black text on it, whichever reads better.
// AppModel sets `Theme.branding` when the config changes and bumps `brandKey` to redraw.

enum Theme {
    static var branding: Branding? {
        didSet { cache = nil }
    }
    private static var cache: (Color, Color)?

    private static let ink = UIColor { $0.userInterfaceStyle == .dark ? UIColor(white: 0.96, alpha: 1) : UIColor(red: 0.035, green: 0.035, blue: 0.043, alpha: 1) }
    private static let paper = UIColor { $0.userInterfaceStyle == .dark ? UIColor(red: 0.035, green: 0.035, blue: 0.043, alpha: 1) : .white }

    /// The tint (text buttons, icons, links, mentions, selection): the belfry's accent for the
    /// appearance on screen, else ink. Never the raw primary: a dark brand colour was unreadable
    /// on black (Xavier, 2026-11-20). It follows a change of appearance live.
    static var accent: Color { colors.0 }
    /// Text and icons on a button filled with the tint.
    static var onAccent: Color { colors.1 }
    /// Switches: the accent, else the system green (ink would hide the knob in dark mode).
    static var toggle: Color { branding?.colors == nil ? .green : colors.0 }

    private static func color(_ hex: String, else other: UIColor) -> UIColor {
        guard let (r, g, b) = Branding.rgb(hex) else { return other }
        return UIColor(red: r, green: g, blue: b, alpha: 1)
    }

    private static var colors: (Color, Color) {
        if let c = cache { return c }
        var c = (Color(uiColor: ink), Color(uiColor: paper))
        if let m = branding?.colors {
            let la = color(m.light.accent, else: ink), da = color(m.dark.accent, else: ink)
            let lo = color(m.light.onAccent, else: paper), dk = color(m.dark.onAccent, else: paper)
            c = (Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? da : la }),
                 Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? dk : lo }))
        }
        cache = c
        return c
    }
}

extension Color {
    /// The app's tint (see Theme).
    static var brand: Color { Theme.accent }
}

/// Wires a feed's FeedPosition to its scroll view. iOS 18+: a ScrollPosition scrolled by edge.
/// ScrollViewProxy.scrollTo with the id of the lazy feed's last row had to resolve that row
/// through estimated heights while the keyboard and the event's header resized the feed, and could
/// keep the main thread busy for good (the event-chat freeze of 2026-11-16).
struct FeedScroll: ViewModifier {
    let pos: FeedPosition
    let proxy: ScrollViewProxy

    func body(content: Content) -> some View {
        if #available(iOS 18, *) {
            content.modifier(FeedScroll18(pos: pos))
        } else {
            content.onAppear {
                pos.scrollToEnd = { animated in
                    if animated { withAnimation { proxy.scrollTo("bottom", anchor: .bottom) } } else { proxy.scrollTo("bottom", anchor: .bottom) }
                }
            }
        }
    }
}

@available(iOS 18, *)
private struct FeedScroll18: ViewModifier {
    let pos: FeedPosition
    @State private var position = ScrollPosition(edge: .bottom)

    func body(content: Content) -> some View {
        content
            .scrollPosition($position)
            .onAppear {
                let binding = $position
                pos.scrollToEnd = { animated in
                    if animated { withAnimation { binding.wrappedValue.scrollTo(edge: .bottom) } } else { binding.wrappedValue.scrollTo(edge: .bottom) }
                }
            }
    }
}

extension View {
    func feedScroll(_ pos: FeedPosition, _ proxy: ScrollViewProxy) -> some View { modifier(FeedScroll(pos: pos, proxy: proxy)) }
}

/// A feed's position as layout callbacks see it: a plain reference, so writing it never redraws.
@MainActor final class FeedPosition {
    var atBottom = true
    /// The person's finger (or its fling) is moving the feed: never scroll it for them then.
    var userScrolling = false
    private var pending: Task<Void, Never>?
    /// Scrolls the feed to its end (set by `feedScroll`): iOS 18's ScrollPosition by edge, which
    /// never has to find a row; ScrollViewProxy.scrollTo("bottom") before iOS 18.
    var scrollToEnd: (_ animated: Bool) -> Void = { _ in }

    /// The scroll view is in an animated scroll; GOINGTOEND: it is ours, to the end.
    var animating = false
    private(set) var goingToEnd = false
    private var goes = 0
    /// A jump to a message: the feed no longer follows what arrives.
    func leaveEnd() { atBottom = false; goes += 1; goingToEnd = false; again = nil }

    /// A jump to a message holds for its first seconds: on a slow phone the feed gets its size, and its first
    /// place at the end, only after the jump (run 53226027357: a link to a message of an event's chat ended at
    /// the chat's end). Done again until then; never once a finger took the feed or it was sent elsewhere.
    /// (iOS 17 has no scroll phase: there a finger stops it only while it moves the feed, and a try up to
    /// 3.5 s after the opening can still bring it back.)
    private var again: (@MainActor () -> Void)?
    func hold(_ jump: @escaping @MainActor () -> Void) {
        let mark = goes
        userTook = false
        again = { [weak self] in
            guard let self, self.goes == mark, !self.userTook, !self.moving else { return }
            jump()
        }
        for t in [0.5, 1.0, 2.0, 3.5] { DispatchQueue.main.asyncAfter(deadline: .now() + t) { [weak self] in if self?.goes == mark { self?.again?() } } }
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in if self?.goes == mark { self?.again = nil } }
    }
    /// The feed changed its height: a jump that still holds is done again.
    func holdOn() { if again != nil { settle { [weak self] in self?.again?() } } }

    /// The last movements, for testABurstInTheApp ("content/offset", ⇣ at the end).
    static var trace: [String]?
    func note(_ c0: CGFloat, _ o0: CGFloat, _ c1: CGFloat, _ o1: CGFloat, _ end: Bool) {
        guard FeedPosition.trace != nil, c0 != c1 || abs(o0 - o1) > 40 else { return }
        FeedPosition.trace?.append("\(Int(c1))/\(Int(o1))\(end ? "⇣" : "")\(animating ? "a" : "")")
        if FeedPosition.trace!.count > 60 { FeedPosition.trace!.removeFirst() }
    }

    /// The person put a finger on the feed since it was last opened at its end: the timed scrolls
    /// that follow an opening stop (they pulled the feed back under the finger for two seconds).
    var userTook = false

    /// A finger is on the feed, or its fling still carries it (the scroll view's own word as
    /// well: iOS 17 has no scroll phase, and a phase can lag the touch).
    var moving: Bool {
        userScrolling || scrollView.map { $0.isTracking || $0.isDragging || $0.isDecelerating } == true
    }

    /// To the feed's end. MINE: the person's own act (they sent something, they focused the
    /// composer): always. Anything else (a new message, rows measured, a timer after opening)
    /// never moves the feed while the person is moving it: that is the scrolling that "gets
    /// stuck" (Xavier, 2026-12-21; found by reading, the timed scrolls after an opening and the
    /// scroll on every batch of new messages checked nothing).
    func toEnd(animated: Bool = false, mine: Bool = false) {
        if !mine, moving { LoopWatch.mark("toEnd skipped: the feed is being moved"); return }
        LoopWatch.mark("toEnd begin animated=\(animated)")
        atBottom = true
        goes += 1
        let mark = goes
        goingToEnd = animated
        scrollToEnd(animated)
        LoopWatch.mark("toEnd end")
        // a ScrollPosition that already says "bottom" does nothing when asked again: the scroll
        // view itself is put there, after the glide when there is one
        DispatchQueue.main.asyncAfter(deadline: .now() + (animated ? 0.5 : 0)) { [weak self] in
            guard let self, self.goes == mark else { return }
            self.goingToEnd = false
            if self.atBottom { self.settleAtEnd() }
        }
    }

    /// The feed's own scroll view (found by `ScrollViewFinder`).
    weak var scrollView: UIScrollView?

    /// Puts the scroll view itself on its end when SwiftUI's scroll did not: a ScrollPosition that
    /// already says "bottom" does nothing when asked for the bottom again, so a feed left BELOW
    /// its last row (the offset kept from a taller estimate of the lazy rows; nothing drawn until
    /// a finger made the scroll view correct itself: Xavier's recording, 2026-12-03) stayed
    /// blank through every `toEnd`. Never while a finger moves it.
    func settleAtEnd() {
        guard let sv = scrollView, !userScrolling, !sv.isDragging, !sv.isDecelerating, sv.bounds.height > 0 else { return }
        let top = -sv.adjustedContentInset.top
        let end = max(top, sv.contentSize.height - sv.bounds.height + sv.adjustedContentInset.bottom)
        guard abs(sv.contentOffset.y - end) > 1 else { return }
        LoopWatch.mark("settleAtEnd \(Int(sv.contentOffset.y)) -> \(Int(end))")
        sv.setContentOffset(CGPoint(x: sv.contentOffset.x, y: end), animated: false)
    }

    /// Runs ACTION once the calls stop for 250 ms (one scroll after a height change settles).
    func settle(_ action: @escaping @MainActor () -> Void) {
        pending?.cancel()
        pending = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 250_000_000)
            if !Task.isCancelled { action() }
        }
    }
}

/// The filled button in the belfry's colour: the system's prominent button (Xavier, 2026-12-23:
/// "use as much as possible the native components"), with its own press, sizes and disabled look;
/// only the colours are ours (text that reads on a neutral or branded tint, light and dark).
struct BrandButtonStyle: PrimitiveButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        Button(configuration)
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.capsule)
            .tint(Theme.accent)
            .foregroundStyle(enabled ? Theme.onAccent : Color.secondary)
            .fontWeight(.semibold)
    }
}

extension PrimitiveButtonStyle where Self == BrandButtonStyle {
    static var brand: BrandButtonStyle { BrandButtonStyle() }
}

extension View {
    /// A round button over a picture or a menu: the system's glass button (iOS 26), a bordered one before.
    @ViewBuilder func glassButton() -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26, *) { buttonStyle(.glass).buttonBorderShape(.circle) } else { buttonStyle(.bordered).buttonBorderShape(.circle) }
        #else
        buttonStyle(.bordered).buttonBorderShape(.circle)
        #endif
    }
}

/// Hides the keyboard (before a sheet opens, so it never stands over it).
@MainActor func hideKeyboard() {
    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
}

extension View {
    /// A sheet that can stop half way: opaque, as before iOS 26 (a half-height sheet of glass lets
    /// the feed show through its rows and reads badly).
    func solidSheet() -> some View {
        presentationBackground(Color(uiColor: .systemGroupedBackground))
    }

    /// A bar over the feed (the event's bar, Join, the one-type-of-post bar…): a glass card on
    /// iOS 26, the bar material across before.
    @ViewBuilder func floatingBar() -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26, *) {
            self.glassEffect(.regular, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .padding(.horizontal, 12).padding(.vertical, 4)
        } else {
            self.background(.bar)
        }
        #else
        self.background(.bar)
        #endif
    }

    /// The iOS 26 glass behind a control (a circle, a capsule…), material before iOS 26.
    @ViewBuilder func glass<S: Shape>(in shape: S, interactive: Bool = false) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26, *) {
            self.glassEffect(interactive ? .regular.interactive() : .regular, in: shape)
        } else {
            self.background(.regularMaterial, in: shape).overlay(shape.stroke(Color.primary.opacity(0.08)))
        }
        #else
        self.background(.regularMaterial, in: shape).overlay(shape.stroke(Color.primary.opacity(0.08)))
        #endif
    }

    /// The bar under the navigation bar (the channel's line, the event bar): a plain safe-area
    /// inset. (iOS 26's safeAreaBar made scrolling to the last message stop short of it, the last
    /// row behind the composer.)
    func topBar<V: View>(@ViewBuilder _ content: () -> V) -> some View {
        safeAreaInset(edge: .top, spacing: 0, content: content)
    }

    /// The composer's place: a plain safe-area inset (scrolling to the last message keeps it above
    /// the composer; with iOS 26's safeAreaBar the last row ended up behind it).
    /// HEIGHT: told the bar's height. The feed must NOT pad its end by it: scrollTo(.bottom) and
    /// defaultScrollAnchor(.bottom) already stop above a safe-area inset (the pad showed as an
    /// empty band above the composer at the end of a channel, 2026-11-15).
    /// 2026-11-15: the composer sits UNDER the feed (a VStack), not over it as a safe-area
    /// inset: defaultScrollAnchor(.bottom) put the last rows behind and below an inset composer,
    /// and padding the feed by the composer's height left an empty band after scrollTo. Under it,
    /// the feed's end is the composer's top, whatever scrolls there.
    /// No geometry reading on the composer: each one made the layout measure the composer's text
    /// view again (part of the event-chat freeze, 2026-11-16).
    func bottomBar<V: View>(@ViewBuilder _ content: () -> V) -> some View {
        VStack(spacing: 0) {
            self.frame(maxHeight: .infinity)
            content()
        }
    }

    /// A feed stays on its last rows when it gets shorter or taller (the keyboard, the event's
    /// header moving): iOS 18's size-change anchor; before, the caller scrolls on a height change.
    /// Whether a feed shows its end (iOS 18's scroll geometry; before: always told yes), kept in
    /// POS without touching view state.
    @ViewBuilder func trackAtBottom(_ pos: FeedPosition) -> some View {
        if #available(iOS 18, *) {
            self.onScrollGeometryChange(for: FeedEnd.self) { g in
                FeedEnd(atEnd: g.contentOffset.y + g.containerSize.height >= g.contentSize.height - 80,
                        content: g.contentSize.height, offset: g.contentOffset.y)
            } action: { old, new in
                LoopWatch.tick("atBottom")
                pos.note(old.content, old.offset, new.content, new.offset, new.atEnd)
                if new.atEnd { pos.atBottom = true; return }
                // The end is left by the person (a finger, a tap on the status bar) or by a jump to
                // a message (`leaveEnd`), never by what the scroll view does by itself: several
                // messages at once make the feed taller, and SwiftUI then lost its place and
                // showed the channel's oldest rows (testABurstInTheApp, 2026-12-23).
                if pos.moving || (pos.animating && !pos.goingToEnd && new.offset < old.offset - 1) { pos.atBottom = false }
            }
        } else {
            self
        }
    }

    /// The feed stays on its end while its content changes height under it (lazy rows measured
    /// after their estimates, link previews and pictures arriving), and never rests past its end.
    /// A channel opened on a blank page that had to be scrolled up by hand (Xavier, 2026-12-03):
    /// the scrolls at open landed on the estimated end, then the last rows (tall previews) came
    /// in shorter or later and nothing scrolled again; only the container's height was watched.
    /// ALLOWED: false while the feed is jumping to a message. iOS 17: the timed scrolls only.
    @ViewBuilder func stickToEnd(_ pos: FeedPosition, allowed: @escaping () -> Bool) -> some View {
        if #available(iOS 18, *) {
            self.onScrollPhaseChange { _, phase in
                pos.userScrolling = phase == .interacting || phase == .decelerating
                pos.animating = phase == .animating
                if phase == .interacting { pos.userTook = true }
            }
            .onScrollGeometryChange(for: FeedGeometry.self) { g in
                FeedGeometry(content: g.contentSize.height, offset: g.contentOffset.y,
                             container: g.containerSize.height, top: g.contentInsets.top, bottom: g.contentInsets.bottom)
            } action: { old, new in
                // only the content's own changes: the keyboard, a sheet or the safe area change the
                // container or the insets, and the feed's height handler takes those
                guard !pos.userScrolling, new.container == old.container, new.top == old.top,
                      new.bottom == old.bottom, allowed() else { return }
                LoopWatch.tick("stickToEnd")
                if new.pastEnd {
                    // resting below the last row: a blank page
                    pos.settle { if !pos.userScrolling && allowed() { pos.toEnd() } }
                } else if abs(new.content - old.content) > 0.5, old.atEnd, !new.exactlyAtEnd {
                    pos.settle { if !pos.userScrolling && allowed() { pos.toEnd() } }
                }
            }
        } else {
            self
        }
    }

    /// A feed opens at its end. iOS 18+: for the first frame only (the plain modifier also anchors
    /// size changes, which looped with lazy rows and the keyboard).
    @ViewBuilder func initialScrollAnchorBottom() -> some View {
        if #available(iOS 18, *) { self.defaultScrollAnchor(.bottom, for: .initialOffset) } else { self.defaultScrollAnchor(.bottom) }
    }
}

/// What `trackAtBottom` compares between two frames.
private struct FeedEnd: Equatable { var atEnd: Bool, content: CGFloat, offset: CGFloat }

/// What `stickToEnd` compares between two frames.
struct FeedGeometry: Equatable {
    var content: CGFloat, offset: CGFloat, container: CGFloat, top: CGFloat, bottom: CGFloat
    /// The bottom edge of what shows, in content coordinates (the offset is -top at the start and
    /// content + bottom - container at the end, so this is the content's height at the end).
    private var shownEnd: CGFloat { offset + container - bottom }
    var atEnd: Bool { shownEnd >= content - 80 }
    /// Already showing the last row's bottom: no scroll needed.
    var exactlyAtEnd: Bool { abs(shownEnd - content) < 1 }
    /// More than a few points of nothing under the last row (a feed shorter than the screen
    /// starts at its top and is never past its end).
    var pastEnd: Bool { content + top + bottom > container && shownEnd > content + 24 }
}

extension View {
    /// What a sheet opened from a row of a list shows has no pull to refresh of its own: a sheet takes the
    /// list's along (UI-137). A sheet of the screen itself stands outside the list's `.refreshable` instead.
    @ViewBuilder func noPull() -> some View {
        if let key = \EnvironmentValues.refresh as? WritableKeyPath<EnvironmentValues, RefreshAction?> {
            modifier(SaysPull()).environment(key, nil)
        } else { modifier(SaysPull()) }
    }
}

/// For the tests: whether what stands here can be pulled to refresh ("pull-none" / "pull-here").
struct SaysPull: ViewModifier {
    static let on = Set(ProcessInfo.processInfo.arguments).isSuperset(of: ["-demo", "-pullprobe"])
    @Environment(\.refresh) private var refresh
    func body(content: Content) -> some View {
        content.overlay(alignment: .topLeading) {
            if SaysPull.on {
                Color.clear.frame(width: 2, height: 2).accessibilityElement().accessibilityLabel("pull probe")
                    .accessibilityIdentifier(refresh == nil ? "pull-none" : "pull-here")
            }
        }
    }
}

/// Hands over the UIScrollView a SwiftUI ScrollView is made of: put it in the background of the
/// scroll view's CONTENT. It reads nothing and writes no view state.
struct ScrollViewFinder: UIViewRepresentable {
    let found: (UIScrollView) -> Void

    func makeUIView(context: Context) -> Probe { Probe(found: found) }
    func updateUIView(_ v: Probe, context: Context) { v.found = found; v.look() }

    final class Probe: UIView {
        var found: (UIScrollView) -> Void
        init(found: @escaping (UIScrollView) -> Void) {
            self.found = found
            super.init(frame: .zero)
            isUserInteractionEnabled = false
            isAccessibilityElement = false
        }
        required init?(coder: NSCoder) { fatalError() }
        override func didMoveToWindow() { super.didMoveToWindow(); look() }
        func look() {
            var v = superview
            while let s = v {
                if let sv = s as? UIScrollView { found(sv); return }
                v = s.superview
            }
        }
    }
}
