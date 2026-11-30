import BelfryCore
import SwiftUI
import UIKit

// The shared inbox's thread rows in the channel feed swipe like collective.email (Xavier,
// 2026-12-01; the lead's ruling the same day): right = Assign to me, further = Someone else… (the
// people list, CH-92's label); left = Close (Reopen on a closed one), further = Delete for the
// channel's stewards and the belfry's admins only (POST /message-delete with the thread, the
// groups key's 9005), always asked first. The feed is a scroll view, not a List, so the swipe is
// a horizontal drag of its own: it starts only when the finger moves sideways, so scrolling stays.

/// Delete waits for the lead's live check of /message-delete on belfry.sh (2026-12-01): off in builds until then.
enum MailSwipeGate {
    static var deleteOn: Bool { ProcessInfo.processInfo.arguments.contains("-mail-delete") }
}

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
    static var first: CGFloat { 80 }
    static var second: CGFloat { 190 }

    var body: some View {
        content()
            .background(Color(.systemBackground))
            .offset(x: dx)
            .background(alignment: dx >= 0 ? .leading : .trailing) { under }
            .clipped()
            .simultaneousGesture(drag, including: leading.isEmpty && trailing.isEmpty ? .none : .all)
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
        guard m >= SwipeRow.first, let first = list.first else { return nil }
        return m >= SwipeRow.second && list.count > 1 ? list[1] : first
    }

    @ViewBuilder private var under: some View {
        if dx != 0, let a = chosen(dx) ?? actions.first {
            let on = chosen(dx) != nil
            HStack {
                if dx < 0 { Spacer(minLength: 0) }
                Label(a.title, systemImage: a.icon).labelStyle(.titleAndIcon)
                    .font(.subheadline.weight(.semibold)).foregroundStyle(.white)
                    .padding(.horizontal, 20)
                if dx > 0 { Spacer(minLength: 0) }
            }
            .frame(width: abs(dx))
            .frame(maxHeight: .infinity)
            .background(on ? a.tint : Color(.systemGray3))
            .accessibilityHidden(true)
        }
    }

    private var drag: some Gesture {
        DragGesture(minimumDistance: 16, coordinateSpace: .local)
            .onChanged { v in
                if axis == nil {
                    axis = abs(v.translation.width) > abs(v.translation.height) * 1.5 ? .horizontal : .vertical
                }
                if axis == .horizontal { clock?.at = Date() }
                guard axis == .horizontal else { return }
                var w = v.translation.width
                if w > 0 && leading.isEmpty || w < 0 && trailing.isEmpty { w = 0 }
                dx = w
                let s = abs(w) >= SwipeRow.second && (w > 0 ? leading : trailing).count > 1 ? 2 : abs(w) >= SwipeRow.first ? 1 : 0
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
    func deleteMailThread(_ root: Message, in group: String) {
        engine?.enqueueCall(HttpCall(url: config.apiBase + "/message-delete", json: ["channel": group, "id": root.id, "thread": true]),
                            display: Draft(kind: 9005, tags: [["h", group], ["e", root.id], ["thread", "1"]]))
    }
}

/// One e-mail thread in the channel feed with its swipes, its people list and its delete question.
struct MailFeedRow: View {
    @EnvironmentObject var model: AppModel
    let t: InboxThread
    let group: String
    let open: () -> Void
    @State private var assigning = false
    @State private var askDelete = false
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
        }
        .confirmationDialog("Delete this e-mail thread for everyone?", isPresented: $askDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) { if let root = t.root { model.deleteMailThread(root, in: group) } }
        } message: { Text("This can't be undone.") }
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
    /// belfry's admins only, asked first.
    private var trailing: [SwipeAction] {
        guard let root = t.root, MailAssign.mayAssign(model, group) else { return [] }
        let closed = t.state.status == .closed
        var out = [SwipeAction(title: closed ? "Reopen" : "Close", icon: closed ? "arrow.uturn.backward" : "xmark.circle",
                               tint: closed ? .green : .orange, id: "mail-swipe-close") {
            model.setCard(root, in: group, closed: !closed)
        }]
        if MailSwipeGate.deleteOn, model.derive.canAdmin(group) {
            out.append(SwipeAction(title: "Delete", icon: "trash", tint: .red, id: "mail-swipe-delete") { askDelete = true })
        }
        return out
    }
}
