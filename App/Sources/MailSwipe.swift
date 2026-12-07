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

/// An e-mail thread swiped to Delete and not sent yet: 8 s to undo (UI-78; the lead, 2026-12-08:
/// no question, but a way back, since the delete is for the whole team and for good).
struct PendingMailDelete { let group: String; let root: Message; let until: Date }
struct MailDeleteFailure { let id: String; let group: String; let root: Message; let result: HttpCall.NowResult }

extension AppModel {
    static let mailUndo: TimeInterval = 8

    /// The row leaves now; POST /message-delete goes when the bar ends, or at once when the
    /// screen is left, the app goes to the background or another thread is deleted.
    func deleteMailSoon(_ root: Message, in group: String) {
        commitMailDelete()
        quietFeedUntil = Date().addingTimeInterval(AppModel.mailUndo + 12)
        pendingMailDelete = PendingMailDelete(group: group, root: root, until: Date().addingTimeInterval(AppModel.mailUndo))
        mailDeleteTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(AppModel.mailUndo * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self?.commitMailDelete()
        }
    }

    /// Undo: the row comes back and nothing is sent.
    func undoMailDelete() {
        mailDeleteTask?.cancel()
        mailDeleteTask = nil
        pendingMailDelete = nil
        quietFeedUntil = Date().addingTimeInterval(3)
    }

    /// Sends the pending delete now (nothing pending: nothing).
    func commitMailDelete() {
        mailDeleteTask?.cancel()
        mailDeleteTask = nil
        guard let p = pendingMailDelete else { return }
        pendingMailDelete = nil
        mailDeleting.insert(p.root.id)
        Task { @MainActor in
            let r = await deleteMailThread(p.root, in: p.group)
            quietFeedUntil = Date().addingTimeInterval(3)
            mailDeleting.remove(p.root.id)
            if r != .done { mailDeleteFailed = MailDeleteFailure(id: p.root.id, group: p.group, root: p.root, result: r) }
        }
    }
}

/// "E-mail deleted · Undo · 8" above the composer (board one-shape/mail-swipe-deleted-undo).
struct MailUndoBar: View {
    @EnvironmentObject var model: AppModel
    let group: String

    var body: some View {
        if let p = model.pendingMailDelete, p.group == group {
            TimelineView(.periodic(from: .now, by: 0.5)) { ctx in
                let left = max(1, Int(ceil(p.until.timeIntervalSince(ctx.date))))
                HStack(spacing: 10) {
                    Image(systemName: "trash").foregroundStyle(.secondary)
                    Text("E-mail deleted").font(.subheadline)
                    Spacer(minLength: 8)
                    Button("Undo · \(left)") { withAnimation(.snappy) { model.undoMailDelete() } }
                        .buttonStyle(.bordered).controlSize(.small).monospacedDigit()
                        .accessibilityIdentifier("mail-undo")
                }
                .padding(.horizontal, 16).padding(.vertical, 8)
                .background(Color(.secondarySystemBackground))
            }
            .accessibilityIdentifier("mail-undo-bar")
            .transition(.opacity)
        }
    }
}

/// One e-mail thread in the channel feed with its swipes and its people list.
struct MailFeedRow: View {
    @EnvironmentObject var model: AppModel
    let t: InboxThread
    let group: String
    let open: () -> Void
    @State private var assigning = false
    @State private var gone = false
    @State private var folded = false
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
        .alert(failed?.result == .notAllowed ? "You can't delete this thread" : "Couldn't delete this thread",
               isPresented: Binding(get: { failed != nil }, set: { if !$0 { model.mailDeleteFailed = nil } })) {
            if let f = failed, f.result == .tryAgain {
                Button("Try again") { model.mailDeleteFailed = nil; model.deleteMailSoon(f.root, in: f.group); model.commitMailDelete() }
                Button("Cancel", role: .cancel) {}
            } else {
                Button("OK", role: .cancel) {}
            }
        } message: {
            Text(failed?.result == .notAllowed ? "Only the channel's stewards and the belfry's admins can delete an e-mail thread. Nothing was deleted."
                                               : "The belfry didn't answer. Nothing was deleted.")
        }
        // deleted: the row leaves to the left, where it was pushed, then its place closes; it comes
        // back on Undo, or if the belfry says no (Xavier, 2026-12-08: no question first, the feed
        // stays put)
        .offset(x: gone ? -UIScreen.main.bounds.width : 0)
        .frame(height: folded ? 0 : nil, alignment: .top)
        .clipped()
        .allowsHitTesting(!leaving)
        .onChange(of: leaving) { _, out in
            if out {
                withAnimation(.easeIn(duration: 0.22)) { gone = true }
                withAnimation(.easeInOut(duration: 0.2).delay(0.22)) { folded = true }
            } else {
                withAnimation(.snappy) { folded = false; gone = false }
            }
        }
        .onAppear { if leaving { gone = true; folded = true } }
    }

    /// Swiped to Delete: waiting for its Undo to end, or being deleted by the belfry.
    private var leaving: Bool {
        guard let id = t.root?.id else { return false }
        return model.pendingMailDelete?.root.id == id || model.mailDeleting.contains(id)
    }

    private var failed: MailDeleteFailure? {
        guard let f = model.mailDeleteFailed, f.id == t.root?.id else { return nil }
        return f
    }

    /// No question first: the row goes at once, with 8 s to undo.
    private func delete() {
        guard let root = t.root, !leaving else { return }
        model.deleteMailSoon(root, in: group)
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
        if model.derive.canAdmin(group) {
            out.append(SwipeAction(title: "Delete", icon: "trash", tint: .red, id: "mail-swipe-delete") { delete() })
        }
        return out
    }
}
