import BelfryCore
import SwiftUI

// The line under a message that is not out yet (SPEC 19.50, the same words on the three apps):
// "Sending…"; after 5 s "Still sending… · connecting / encrypting / uploading 2.2 of 4.8 MB /
// waiting for the server"; after 30 s (2 min uploading) "Not sent · Try again · Discard · Why?" (UI-66;
// the outbox keeps trying quietly, at most once a minute, and the item becomes sent if it goes).
// Offline: "Waiting for the connection…". The line opens Why? (UI-66).
// Read again every second while it shows (the trace's steps and the clock).

struct SendLineView: View {
    @EnvironmentObject var model: AppModel
    /// The send: a direct message's rumor id, else the outbox item's local id.
    let id: String
    let tries: Int
    var font: Font = .caption
    var icon = true
    /// Discard (UI-66): the send taken back. nil: no Discard here.
    var discard: (() -> Void)? = nil
    @State private var why = false

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            let l = model.sendLine(id, tries: tries)
            HStack(spacing: 8) {
                // the line itself opens Why? (UI-66), failed or still waiting
                Button { hideKeyboard(); why = true } label: {
                    if icon { Label(l.text, systemImage: l.retry ? "exclamationmark.circle" : "clock") } else { Text(l.text) }
                }
                .buttonStyle(.plain)
                .foregroundStyle(l.retry ? Color.red : Color.secondary)
                .accessibilityHint("Shows why")
                .accessibilityIdentifier("send-why")
                if l.retry {
                    Text("·").accessibilityHidden(true)
                    BusyButton("Try again") { await model.retrySend(id) }.font(font.weight(.semibold))
                        .accessibilityIdentifier("send-retry")
                    if let discard {
                        BusyButton("Discard", role: .destructive) { discard() }.font(font.weight(.semibold))
                            .accessibilityIdentifier("send-discard")
                    }
                    Button("Why?") { hideKeyboard(); why = true }.font(font.weight(.semibold))
                        .accessibilityIdentifier("send-why-button")
                }
            }
            .font(font)
            .foregroundStyle(.secondary)
            .accessibilityIdentifier("send-line")
        }
        .sheet(isPresented: $why) {
            if model.launch.screen != "sendwhy", let d = model.dms?.item(id) { SendWhySheet(why: model.dmWhy(d)) } else { SendWhySheet(why: model.sendWhy(id, tries: tries)) }
        }
        .task { if model.launch.screen == "sendwhy" { try? await Task.sleep(nanoseconds: 1_500_000_000); why = true } }
    }
}

/// A send refused for good: "Not sent" (opens Why?) · Try again · Discard (UI-66), the same in
/// every list. RETRY: what Try again does when it isn't the outbox's own retry (a file, a DM).
struct FailedSendLine: View {
    @EnvironmentObject var model: AppModel
    let id: String
    let tries: Int
    var font: Font = .caption
    var retry: (() -> Void)? = nil
    let discard: () -> Void
    @State private var why = false

    var body: some View {
        HStack(spacing: 8) {
            Button { hideKeyboard(); why = true } label: { Label("Not sent", systemImage: "exclamationmark.circle") }
                .buttonStyle(.plain).foregroundStyle(.red)
                .accessibilityHint("Shows why")
                .accessibilityIdentifier("send-why")
            Text("·").accessibilityHidden(true).foregroundStyle(.secondary)
            BusyButton("Try again") {
                if let retry { model.sendClock.restart(id); retry() } else { await model.retrySend(id) }
            }
            .font(font.weight(.semibold)).accessibilityIdentifier("send-retry")
            BusyButton("Discard", role: .destructive) { discard() }.font(font.weight(.semibold))
                .accessibilityIdentifier("send-discard")
            Button("Why?") { hideKeyboard(); why = true }.font(font.weight(.semibold))
                .accessibilityIdentifier("send-why-button")
        }
        .font(font)
        .sheet(isPresented: $why) {
            if let d = model.dms?.item(id) { SendWhySheet(why: model.dmWhy(d)) } else { SendWhySheet(why: model.sendWhy(id, tries: tries)) }
        }
    }
}

/// Why? (UI-66): the step in plain words, the relay's or the belfry's own words, when, how many
/// tries, Copy details (no message text, name or key).
struct SendWhySheet: View {
    @Environment(\.dismiss) private var dismiss
    let why: SendWhy

    var body: some View {
        NavigationStack {
            List {
                Section("What happened") {
                    Text(why.step).accessibilityIdentifier("why-step")
                }
                if let said = why.said {
                    Section(why.saidBy.map { $0 + " said" } ?? "Said") {
                        Text(said).textSelection(.enabled).accessibilityIdentifier("why-said")
                    }
                }
                Section {
                    LabeledContent("What", value: why.what)
                    if let at = why.at, at > 0 { LabeledContent("Written", value: Date(timeIntervalSince1970: TimeInterval(at)).formatted(date: .abbreviated, time: .standard)) }
                    LabeledContent("Tries", value: "\(why.tries)")
                    LabeledContent("Connection", value: why.online ? "Online" : "Offline")
                }
                Section {
                    CopyRow(text: why.details(app: "Belfry for iPhone \(AboutScreen.version) (\(AboutScreen.build))"), title: "Copy details")
                } footer: {
                    Text("No message text, name or key is copied.")
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("Why?")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
        .accessibilityIdentifier("why-sheet")
    }
}

/// When each send began to show without an attempt working on it (UI-66: nothing waits for
/// ever). A plain reference: read while drawing, never published.
final class SendClock {
    private var starts = [String: Date]()
    func waited(_ id: String) -> TimeInterval {
        let s = starts[id] ?? { let n = Date(); starts[id] = n; return n }()
        return Date().timeIntervalSince(s)
    }
    func restart(_ id: String) { starts[id] = Date() }
}

extension AppModel {
    /// What the line under the send ID says now.
    func sendLine(_ id: String, tries: Int) -> SendLine {
        if launch.screen == "sendstill" { return SendLine(text: "Still sending… · waiting for the server") }
        if launch.screen == "sendnotyet" || launch.screen == "sendwhy" { return SendLine(text: "Not sent", retry: true) }
        if launch.screen == "dmfilessending" { return SendLine(text: "Still sending… · uploading 2.2 of 4.8 MB") }
        guard let e = engine, !isDemo else { return SendLine(text: "Sending…") }
        let p = e.trace.progress(id)
        return SendState.line(failed: false, tries: tries, progress: p, now: e.trace.now, online: e.online,
                              waited: p == nil ? sendClock.waited(id) : nil)
    }

    /// The most tries among a direct message's wraps.
    func dmTries(_ rid: String) -> Int { engine?.outboxItems().filter { $0.dm == rid }.map(\.tries).max() ?? 0 }

    /// "Not sent yet · Retry": every socket asked now, a fresh 30 s, a pass at once.
    func retrySends() { engine?.retryNow(); dms?.resumeFiles() }

    /// Try again on one send (UI-66): its outbox items queued again, the same timeout from now;
    /// a direct message with nothing in the outbox is made again (held ones re-checked).
    func retrySend(_ id: String) async {
        sendClock.restart(id)
        let items = engine?.outboxItems().filter { $0.localId == id || $0.dm == id } ?? []
        if items.isEmpty, let d = dms?.item(id) { dms?.retry(d) }
        for o in items { engine?.retry(o.localId) }
        retrySends()
    }

    /// Why? for the send ID (an outbox item, or a direct message's rumor id).
    func sendWhy(_ id: String, tries: Int) -> SendWhy {
        if launch.screen == "sendwhy" {
            return SendWhy(what: "A direct message", step: "The relay refused it", said: "restricted: you can't write to this person yet",
                           saidBy: "The relay", at: Int.now - 95, tries: 2, online: true)
        }
        let items = engine?.outboxItems().filter { $0.localId == id || $0.dm == id } ?? []
        let d = dms?.item(id)
        let what = d.map { $0.kind == 1301 ? "An e-mail" : ($0.kind == DmFiles.kind ? "A file" : "A direct message") }
            ?? (items.first?.target == .api ? "A change" : "A message")
        return SendWhy.make(what: what, traceStep: engine?.trace.progress(id)?.step, error: items.compactMap(\.error).first,
                            held: d.flatMap { dms?.heldByEncryption($0) == true ? $0.failed : nil },
                            at: d?.at ?? items.map(\.createdAt).min(), tries: max(tries, items.map(\.tries).max() ?? 0),
                            online: engine?.online ?? true, byBelfry: items.first?.target == .api)
    }

    /// Why? for a direct message that failed or is held (its row's reason opens it).
    func dmWhy(_ d: Dm) -> SendWhy {
        let r = d.emailId.flatMap { dms?.report($0) }
        if r?.status == "unconfirmed" || r?.details == DirectMessages.waitingForBelfry {
            return SendWhy.make(what: "An e-mail", traceStep: nil, error: nil, held: nil, at: d.at, tries: dmTries(d.rid), online: engine?.online ?? true, waitingForBelfry: true)
        }
        var w = sendWhy(d.rid, tries: dmTries(d.rid))
        if w.said == nil, let f = d.failed, !f.isEmpty, f != "not sent" { w.said = f; w.saidBy = w.saidBy ?? "This phone" }
        return w
    }
}

/// About Belfry → Diagnostics: each socket's state and quiet time, and the last 20 sends' timing
/// (no content, name or key), with Copy.
struct DiagnosticsScreen: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        TimelineView(.periodic(from: .now, by: 2)) { _ in
            let sockets = model.engine?.socketStates() ?? []
            let lines = model.engine?.trace.lines() ?? []
            List {
                Section {
                    ForEach(sockets, id: \.name) { s in
                        LabeledContent(s.name, value: s.state + (s.quiet.map { " · quiet \($0) s" } ?? ""))
                    }
                } header: { Text("Connections") }
                // why this device did or did not ask to be allowed (the sealed upkeep's last pass)
                if !model.isDemo, !model.sealed.upkeepLines.isEmpty {
                    Section {
                        ForEach(model.sealed.upkeepLines, id: \.self) { l in Text(l).font(.footnote) }
                        LabeledContent("Messages waiting for a key", value: "\(model.sealed.waitingCount + model.sealed.checkingCount)")
                    } header: { Text("Encrypted messages on this device") } footer: {
                        Text("A failed check is tried again by itself, first after 5 s, then less often.")
                    }
                }
                Section {
                    if lines.isEmpty {
                        Text("Nothing sent yet since the app started.").foregroundStyle(.secondary)
                    } else {
                        ForEach(Array(lines.enumerated().reversed()), id: \.offset) { _, l in
                            Text(l).font(.caption.monospaced()).textSelection(.enabled)
                        }
                    }
                } header: { Text("Last sends") } footer: {
                    Text("How long each step of a send took. No message, name or key is kept.")
                }
                Section {
                    CopyRow(text: report(sockets, lines), title: "Copy")
                }
            }
        }
        .navigationTitle("Diagnostics")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func report(_ sockets: [(name: String, state: String, quiet: Int?)], _ lines: [String]) -> String {
        let head = "Belfry for iPhone \(AboutScreen.version) (\(AboutScreen.build))"
        let s = sockets.map { "\($0.name): \($0.state)" + ($0.quiet.map { ", quiet \($0) s" } ?? "") }
        return ([head] + s + [""] + model.sealed.upkeepLines + [""] + lines).joined(separator: "\n")
    }
}
