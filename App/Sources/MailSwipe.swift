import BelfryCore
import SwiftUI
import UIKit

// The shared inbox's thread rows in the channel feed swipe like collective.email (Xavier,
// 2026-12-01; the lead's ruling the same day): right = Assign to me, further = Someone else… (the
// people list, CH-92's label); left = Close (Reopen on a closed one), further = Delete for the
// channel's stewards and the belfry's admins only (POST /message-delete with the thread, the
// groups key's 9005), with no question first (Xavier, 2026-12-08). The feed is a scroll view, not a List, so the swipe is
// a horizontal drag of its own: it starts only when the finger moves sideways, so scrolling stays.

struct SwipeAction {
    let title: String
    let icon: String
    let tint: Color
    let id: String
    let run: () -> Void
}

/// A row that swipes sideways in a scroll view: one or two stages per side, chosen by how far it
/// went when the finger lifts; the label and colour under it show which one it will do.
/// When the last sideways drag started: a tap ending that drag must not open the row.
final class SwipeClock { var at = Date.distantPast; var recent: Bool { Date().timeIntervalSince(at) < 0.8 } }

struct SwipeRow<Content: View>: View {
    var leading: [SwipeAction] = []   // swiped right
    var trailing: [SwipeAction] = []  // swiped left
    var clock: SwipeClock? = nil
    @ViewBuilder var content: () -> Content
    @State private var dx: CGFloat = 0
    @State private var axis: Axis?
    @State private var stage = 0
    /// False again by itself when the drag ends or is cancelled (no `onEnded` then).
    @GestureState private var dragging = false
    static var first: CGFloat { 80 }
    static var second: CGFloat { 190 }

    var body: some View {
        content()
            .background(Color(.systemBackground))
            .offset(x: dx)
            .background(alignment: dx >= 0 ? .leading : .trailing) { under }
            .clipped()
            .simultaneousGesture(drag, including: leading.isEmpty && trailing.isEmpty ? .none : .all)
            .onChange(of: dragging) { _, on in
                // a cancelled drag (the scroll view took the touch) left its axis and its offset
                // (after `onEnded`, when there is one: it reads the axis)
                guard !on else { return }
                DispatchQueue.main.async {
                    guard !dragging else { return }
                    axis = nil
                    stage = 0
                    if dx != 0 { withAnimation(.snappy) { dx = 0 } }
                }
            }
            .accessibilityActions {
                ForEach(Array((leading + trailing).enumerated()), id: \.offset) { _, a in
                    Button(a.title) { a.run() }
                }
            }
    }

    private var actions: [SwipeAction] { dx >= 0 ? leading : trailing }

    /// The action the current distance chooses: the second stage past `second`, else the first.
    private func chosen(_ d: CGFloat) -> SwipeAction? {
        let list = d >= 0 ? leading : trailing
        let m = abs(d)
        let s = SwipeRow.stage(m, of: list.count)
        return s > 0 ? list[s - 1] : nil
    }

    /// Which of COUNT actions a pull of M points chooses (0: none yet): 80 and 190 pt.
    static func stage(_ m: CGFloat, of count: Int) -> Int {
        guard m >= first, count > 0 else { return 0 }
        return m >= second && count > 1 ? 2 : 1
    }

    @ViewBuilder private var under: some View {
        if dx != 0, let a = chosen(dx) ?? actions.first {
            let on = chosen(dx) != nil
            HStack {
                if dx < 0 { Spacer(minLength: 0) }
                // one line always: a narrow strip cuts the label, it never wraps it letter by letter
                // (Xavier, 2026-12-08)
                Label(a.title, systemImage: a.icon).labelStyle(.titleAndIcon)
                    .font(.subheadline.weight(.semibold)).foregroundStyle(.white)
                    .lineLimit(1).fixedSize()
                    .padding(.horizontal, 20)
                if dx > 0 { Spacer(minLength: 0) }
            }
            .frame(width: abs(dx), alignment: dx < 0 ? .trailing : .leading)
            .frame(maxHeight: .infinity)
            .clipped()
            .background(on ? a.tint : Color(.systemGray3))
            .accessibilityHidden(true)
        }
    }

    private var drag: some Gesture {
        DragGesture(minimumDistance: 16, coordinateSpace: .local)
            .updating($dragging) { _, on, _ in on = true }
            .onChanged { v in
                if axis == nil {
                    axis = abs(v.translation.width) > abs(v.translation.height) * 1.5 ? .horizontal : .vertical
                }
                if axis == .horizontal { clock?.at = Date() }
                guard axis == .horizontal else { return }
                var w = v.translation.width
                if w > 0 && leading.isEmpty || w < 0 && trailing.isEmpty { w = 0 }
                dx = w
                let s = SwipeRow.stage(abs(w), of: (w > 0 ? leading : trailing).count)
                if s != stage { stage = s; if s > 0 { UIImpactFeedbackGenerator(style: .light).impactOccurred() } }
            }
            .onEnded { v in
                let a = axis == .horizontal ? chosen(dx) : nil
                axis = nil
                stage = 0
                withAnimation(.snappy) { dx = 0 }
                a?.run()
            }
    }
}

extension AppModel {
    /// Delete an e-mail thread for everyone (stewards, belfry admins): the belfry's 9005 for the
    /// card, its comments and the answers sent from it (docs/moderation.md, thread: true).
    /// Made at once, not through the outbox: the row goes only once the belfry said done
    /// (200, also {"already": true}); 403 not_allowed or no answer leaves it where it is.
    /// (The lead's live check on belfry.sh passed 2026-12-01, server abc33d4.)
    func deleteMailThread(_ root: Message, in group: String) async -> HttpCall.NowResult {
        guard let engine else { return .tryAgain }
        do {
            let a = try await engine.callNow(HttpCall(url: config.apiBase + "/message-delete", json: ["channel": group, "id": root.id, "thread": true]),
                                             display: Draft(kind: 9005, tags: [["h", group], ["e", root.id], ["thread", "1"]]))
            let r = HttpCall.now(status: a.status)
            if r == .done { UINotificationFeedbackGenerator().notificationOccurred(.success) }
            return r
        } catch {
            return .tryAgain
        }
    }
}

/// One e-mail thread in the channel feed with its swipes, its people list and its delete question.
struct MailFeedRow: View {
    @EnvironmentObject var model: AppModel
    let t: InboxThread
    let group: String
    let open: () -> Void
    @State private var assigning = false
    @State private var gone = false
    @State private var folded = false
    @State private var deleting = false
    @State private var deleteFailed: HttpCall.NowResult?
    @State private var clock = SwipeClock()

    var body: some View {
        SwipeRow(leading: leading, trailing: trailing, clock: clock) {
            // the finger lifting at the end of a swipe is no tap on the row
            MailThreadRow(t: t, group: group, open: { if !clock.recent { open() } })
        }
        .sheet(isPresented: $assigning) {
            AssignPickerSheet(subtitle: t.subject.isEmpty ? "(no subject)" : t.subject, group: group, current: t.state.assignee,
                              secondary: { pk in MailAssign.hasWords(model.derive, group, pk) },
                              assign: { pk in if let root = t.root, t.state.assignee != pk { model.assignCard(root, in: group, to: pk) } })
                .noPull()
        }
        .alert(deleteFailed == .notAllowed ? "You can't delete this thread" : "Couldn't delete this thread",
               isPresented: Binding(get: { deleteFailed != nil }, set: { if !$0 { deleteFailed = nil } })) {
            if deleteFailed == .tryAgain {
                Button("Try again") { delete() }
                Button("Cancel", role: .cancel) {}
            } else {
                Button("OK", role: .cancel) {}
            }
        } message: {
            Text(deleteFailed == .notAllowed ? "Only the channel's stewards and the belfry's admins can delete an e-mail thread. Nothing was deleted."
                                             : "The belfry didn't answer. Nothing was deleted.")
        }
        // deleted: the row leaves to the left, where it was pushed, then its place closes; it comes
        // back if the belfry says no (Xavier, 2026-12-08: no question first, the feed stays put)
        .offset(x: gone ? -UIScreen.main.bounds.width : 0)
        .frame(height: folded ? 0 : nil, alignment: .top)
        .clipped()
        .allowsHitTesting(!deleting)
    }

    /// One delete at a time, with no question first: the row goes at once and comes back with
    /// the reason if the belfry refuses or doesn't answer.
    private func delete() {
        guard let root = t.root, !deleting else { return }
        deleting = true
        model.quietFeedUntil = Date().addingTimeInterval(20)
        withAnimation(.easeIn(duration: 0.22)) { gone = true }
        withAnimation(.easeInOut(duration: 0.2).delay(0.22)) { folded = true }
        Task {
            let r = await model.deleteMailThread(root, in: group)
            model.quietFeedUntil = Date().addingTimeInterval(3)
            deleting = false
            if r != .done {
                withAnimation(.snappy) { folded = false; gone = false }
                deleteFailed = r
            }
        }
    }

    /// Right: Me, further: Someone else… (CH-92 board, CH-94), for anyone who may write here.
    private var leading: [SwipeAction] {
        guard t.root != nil, t.state.status != .closed, MailAssign.mayAssign(model, group) else { return [] }
        var out = [SwipeAction]()
        if t.state.assignee != model.me {
            out.append(SwipeAction(title: "Me", icon: "person.badge.plus", tint: .blue, id: "mail-swipe-me") {
                if let root = t.root { model.assignCard(root, in: group, to: model.me) }
            })
        }
        out.append(SwipeAction(title: "Someone else…", icon: "person.2", tint: .indigo, id: "mail-swipe-other") {
            hideKeyboard(); assigning = true
        })
        return out
    }

    /// Left: Close (Reopen when closed); further: Delete, for the channel's stewards and the
    /// belfry's admins only, with no question first.
    private var trailing: [SwipeAction] {
        guard let root = t.root, MailAssign.mayAssign(model, group) else { return [] }
        let closed = t.state.status == .closed
        var out = [SwipeAction(title: closed ? "Reopen" : "Close", icon: closed ? "arrow.uturn.backward" : "xmark.circle",
                               tint: closed ? .green : .orange, id: "mail-swipe-close") {
            // the row stays where it is and shows its new state
            model.quietFeedUntil = Date().addingTimeInterval(3)
            model.setCard(root, in: group, closed: !closed)
        }]
        if model.derive.keepsSafe(group) {
            out.append(SwipeAction(title: "Delete", icon: "trash", tint: .red, id: "mail-swipe-delete") { delete() })
        }
        return out
    }
}
