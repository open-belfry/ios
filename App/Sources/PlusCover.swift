import SwiftUI

// The plus' card over the screen (UI-137; belfry-webapp's measures). Not the system's sheet: from iOS 26 that
// draws its glass wherever a sheet is empty, also with a clear background, so the room the other cards rise
// into showed as a grey pane. A full-screen cover with nothing of its own holds the dimmed screen and the
// card. A tap outside, a swipe down or VoiceOver's escape closes it; what was typed is kept.

private struct CloseCardKey: EnvironmentKey { static let defaultValue: @MainActor () -> Void = {} }
private struct CardLockKey: EnvironmentKey { static let defaultValue: Binding<Bool> = .constant(false) }
extension EnvironmentValues {
    /// Closes the plus' card this stands in, whatever is under way in it.
    var closeCard: @MainActor () -> Void { get { self[CloseCardKey.self] } set { self[CloseCardKey.self] = newValue } }
    /// True: something is being made, no tap or swipe closes the card.
    var cardLock: Binding<Bool> { get { self[CardLockKey.self] } set { self[CardLockKey.self] = newValue } }
}

extension View {
    /// ITEM: what the card is for. ABOVE: what stays free under the card without the keyboard (the bar of places).
    func plusCover<I: Identifiable, C: View>(item: Binding<I?>, above: CGFloat, onDismiss: @escaping () -> Void = {}, @ViewBuilder content: @escaping (I) -> C) -> some View {
        modifier(PlusCover(item: item, above: above, onDismiss: onDismiss, card: content))
    }
}

private struct PlusCover<I: Identifiable, C: View>: ViewModifier {
    @Binding var item: I?
    let above: CGFloat
    let onDismiss: () -> Void
    let card: (I) -> C
    /// What is on show: set without the system's slide, the card rises by itself.
    @State private var shown: I?

    func body(content: Content) -> some View {
        content
            .onChange(of: item?.id) { _, _ in still { shown = item } }
            .onAppear { if shown == nil, item != nil { still { shown = item } } }
            .fullScreenCover(item: $shown, onDismiss: { item = nil; onDismiss() }) { i in
                CardStage(above: above, gone: { still { shown = nil } }) { card(i) }
                    .presentationBackground(.clear)
            }
    }
    private func still(_ change: () -> Void) {
        var t = Transaction()
        t.disablesAnimations = true
        withTransaction(t, change)
    }
}

private struct CardStage<C: View>: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.verticalSizeClass) private var tallness
    let above: CGFloat
    let gone: () -> Void
    @ViewBuilder let card: () -> C
    @State private var up = false
    /// The card takes no tap while it comes up: its Send stands where the plus was, and a second quick tap on
    /// the plus would send a draft left in it.
    @State private var awake = false
    @State private var locked = false
    @State private var closing = false
    @State private var keyboard = false
    /// How often the keyboard went since the card is there (the tests read it).
    @State private var hides = 0
    @State private var keeper = KeyboardKeeper()
    @GestureState private var pulled: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var calm

    var body: some View {
        ZStack(alignment: .bottom) {
            Color.black.opacity(up ? 0.25 : 0).ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture { if awake { leave() } }
                .accessibilityHidden(true)
            card()
                .environment(\.closeCard) { close() }
                .environment(\.cardLock, $locked)
                .environment(\.keepKeyboard) { keeper.take() }
                .overlay { if !awake { Color.clear.contentShape(Rectangle()).onTapGesture {}.accessibilityHidden(true) } }
                .frame(maxWidth: 560)
                .padding(.horizontal, 8)
                .padding(.bottom, keyboard || tallness == .compact ? 8 : above)
                .environment(\.cardTight, keyboard || tallness == .compact)
                .offset(y: up ? max(0, pulled) : calm ? 0 : 900)
                .opacity(up || !calm ? 1 : 0)
                .animation(.spring(duration: 0.3), value: pulled == 0)
                // (a part that scrolls keeps its own finger: only the head of the card is pulled)
                .environment(\.cardPull, AnyGesture(DragGesture(minimumDistance: 8, coordinateSpace: .global)
                    .updating($pulled) { v, s, _ in if !locked { s = v.translation.height } }
                    .onEnded { v in
                        let far = v.translation.height
                        if far > 90 || far > 30 && v.velocity.height > 500 { leave() }
                    }
                    .map { _ in () }))
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in withAnimation(.easeOut(duration: 0.25)) { keyboard = true } }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in hides += 1; withAnimation(.easeOut(duration: 0.25)) { keyboard = false } }
        .accessibilityAction(.escape) { leave() }
        .background(KeepsInside().frame(width: 0, height: 0))
        .background(alignment: .bottom) { KeeperField(keeper: keeper).frame(width: 1, height: 1).opacity(0.02).allowsHitTesting(false).accessibilityHidden(true) }
        .overlay(alignment: .topLeading) {
            if SaysPull.on { Color.clear.frame(width: 2, height: 2).accessibilityElement().accessibilityLabel("keyboard probe").accessibilityIdentifier("keyboard-hides-\(hides)") }
        }
        // a tapped notification or a link opens something else: the card goes, what was typed stays
        .onChange(of: model.leavePlus) { _, _ in leave() }
        .onAppear { withAnimation(.easeOut(duration: 0.28)) { up = true } }
        .task { try? await Task.sleep(nanoseconds: 500_000_000); awake = true }
    }

    /// The person leaves it.
    private func leave() { if !locked { close() } }
    private func close() {
        guard !closing else { return }
        closing = true
        hideKeyboard()
        withAnimation(.easeIn(duration: 0.22)) { up = false }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.24) { gone() }
    }
}

/// VoiceOver stays in the card: the screen it was opened from, its bar of places too, is hidden from it while
/// the card is there. (Said to UIKit: what is under a cover isn't drawn anew, so `.accessibilityHidden` there
/// came too late.)
private struct KeepsInside: UIViewRepresentable {
    func makeUIView(context: Context) -> Probe { Probe() }
    func updateUIView(_ v: Probe, context: Context) {}
    final class Probe: UIView {
        private weak var under: UIView?
        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard window != nil else { under?.accessibilityElementsHidden = false; under = nil; return }
            var r: UIResponder? = self
            while let x = r, !(x is UIViewController) { r = x.next }
            guard var c = r as? UIViewController else { return }
            while let p = c.parent { c = p }
            c.view.accessibilityViewIsModal = true
            under = c.presentingViewController?.view
            under?.accessibilityElementsHidden = true
        }
    }
}

/// Holds the keyboard while one card's field goes and the next one's comes (UI-143): without it the keyboard
/// went down and up again, and every card with it. Never for long: what would be typed then is seen nowhere.
/// Half a second later, if the card's field has not taken the cursor by itself, it is given to the card's first
/// field directly; if there is none, the keyboard goes. (Asked through the card's focus state, which has to be
/// cleared first, the keyboard went down for a moment on a slow phone: run 53282418058.)
@MainActor private final class KeyboardKeeper {
    weak var field: UITextField?
    private var turn = 0
    /// For the test of a card without any field.
    private static let blind = Set(ProcessInfo.processInfo.arguments).isSuperset(of: ["-demo", "-nofield"])
    func take() {
        turn += 1
        let mine = turn
        field?.text = ""
        field?.becomeFirstResponder()
        for last in [false, true] {
            DispatchQueue.main.asyncAfter(deadline: .now() + (last ? 1 : 0.5)) { [weak self] in
                guard let self, self.turn == mine, let f = self.field else { return }
                f.text = ""
                guard f.isFirstResponder else { return }
                if last || self.first()?.becomeFirstResponder() != true { f.resignFirstResponder() }
            }
        }
    }
    /// The card's topmost field that can be written in.
    private func first() -> UIView? {
        guard !KeyboardKeeper.blind, let f = field else { return nil }
        var root: UIView = f
        while let s = root.superview, !(s is UIWindow) { root = s }
        var found = [(y: CGFloat, v: UIView)](), look = [root]
        while let v = look.popLast() {
            guard !v.isHidden, v.alpha > 0.1, v.isUserInteractionEnabled, v !== f else { continue }
            let writes = (v as? UITextView)?.isEditable ?? (v is UITextField)
            if writes, v.bounds.width > 40 { found.append((v.convert(v.bounds, to: nil).minY, v)) } else { look += v.subviews }
        }
        return found.min { $0.y < $1.y }?.v
    }
}
private struct KeeperField: UIViewRepresentable {
    let keeper: KeyboardKeeper
    func makeUIView(context: Context) -> UITextField {
        let f = UITextField()
        f.isAccessibilityElement = false
        f.accessibilityElementsHidden = true
        f.tintColor = .clear
        keeper.field = f
        return f
    }
    func updateUIView(_ f: UITextField, context: Context) { keeper.field = f }
}
private struct KeepKeyboardKey: EnvironmentKey { static let defaultValue: @MainActor () -> Void = {} }
extension EnvironmentValues {
    /// Before another card comes to the front: the keyboard stays (or comes) until that card's field has it.
    var keepKeyboard: @MainActor () -> Void { get { self[KeepKeyboardKey.self] } set { self[KeepKeyboardKey.self] = newValue } }
}

private struct CardTightKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    /// The keyboard is up or the phone is turned: what is written comes before the room for the other cards.
    var cardTight: Bool { get { self[CardTightKey.self] } set { self[CardTightKey.self] = newValue } }
}

private struct CardPullKey: EnvironmentKey { static let defaultValue: AnyGesture<Void>? = nil }
extension EnvironmentValues {
    /// The finger that pulls the card down, for the head of the card.
    var cardPull: AnyGesture<Void>? { get { self[CardPullKey.self] } set { self[CardPullKey.self] = newValue } }
}
