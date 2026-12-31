import BelfryCore
import SwiftUI

// The ticks (Messages canvas v23: messages/ticks-dm, ticks-group, ticks-channel-a, ticks-email and
// the sheets ticks-sheet-*; open-belfry/server docs/receipts.md; MSG-80…86). The time and ONE mark
// under my own message, no words; only the mark opens the details (never the bubble). The sheet:
// the title, "Message to Lina · Today", the steps Sent · Arrived at the belfry · Delivered · Read
// (an e-mail: Sent · The belfry got it · Delivered to Lou's mail · Opened by Lou), each with its
// time or its reason; Tries · Try again · Discard · Copy details only after an error or retries.
// This build knows what the app knew already (clock, ✓, an e-mail's grey ✓✓, !); the receipts
// (delivered / read) come in the next one.

struct SendMarkGlyph: View {
    let mark: SendMark
    var font: Font = .caption2.weight(.semibold)

    var body: some View {
        SwiftUI.Group {
            switch mark {
            case .clock: Image(systemName: "clock").foregroundStyle(.secondary)
            case .one: Image(systemName: "checkmark").foregroundStyle(.secondary)
            case .two: ticks(.secondary, .secondary)
            case .someRead: ticks(.blue, .secondary)
            case .read: ticks(.blue, .blue)
            case .failed: Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.red)
            }
        }
        .font(font)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(mark.spoken)
    }

    private func ticks(_ first: Color, _ second: Color) -> some View {
        HStack(spacing: -5) {
            Image(systemName: "checkmark").foregroundStyle(first)
            Image(systemName: "checkmark").foregroundStyle(second)
        }
    }
}

/// The mark as a button: it opens the details sheet.
struct SendMarkButton: View {
    @EnvironmentObject var model: AppModel
    let mark: SendMark
    /// The send: a direct message's rumor id, else the outbox item's local id.
    let id: String
    var tries = 0
    /// The channel of a message already out (no outbox item names it any more).
    var group: String? = nil
    /// Try again; nil: the send's own (model.retrySend).
    var retry: (() async -> Void)? = nil
    /// False: no Try again at all (a mail the provider refused: Discard and Copy details only,
    /// receipts.md 439d45b ruling 1).
    var canRetry = true
    var discard: (() -> Void)? = nil
    /// Opens by itself (the screenshot screens).
    var openAtStart = false
    @State private var open = false

    var body: some View {
        Button { hideKeyboard(); open = true } label: {
            SendMarkGlyph(mark: mark)
                .frame(minWidth: 22, minHeight: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint("Shows the details")
        .accessibilityIdentifier(mark == .failed ? "send-why" : "send-mark")
        .sheet(isPresented: $open) {
            let again: () async -> Void = retry ?? { await model.retrySend(id) }
            SendDetailsSheet(id: id, tries: tries, fallbackMark: mark, group: group, retry: canRetry ? again : nil, discard: discard)
        }
        .task {
            guard openAtStart else { return }
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            open = true
        }
    }
}

/// One step of a send in the sheet.
struct SendStep: Hashable {
    enum State: Hashable { case done, waiting, failed, unknown }
    /// Which step it is: its own mark once it happened (ticks-sheet-one: a pencil for Sent, ✓
    /// Arrived, grey ✓✓ Delivered, blue ✓✓ Read / Opened).
    enum Role: Hashable { case sent, arrived, delivered, read }
    var title: String
    var time: Int?
    /// Its reason or what it waits on, in plain words, under the step.
    var detail: String?
    var state: State
    var role: Role = .sent
}

struct SendDetails {
    /// "Read", "Delivered", "At the belfry", "Not sent yet", "Not sent", "Opened".
    var title: String
    /// The state's mark, at the left of the title.
    var mark: SendMark
    /// "Message to Lina Moreau · Today"
    var subtitle: String
    var steps: [SendStep]
    /// Tries, Try again, Discard, Copy details: only after an error or retries.
    var actions: Bool
    var tries: String
    var connection: String
    var warning: String?
    var why: SendWhy
    /// A channel or group: a row per person with their state (canvas messages/ticks-sheet-group).
    var people: [ReceiptPerson] = []
}

struct ReceiptPerson: Hashable {
    let pubkey: String
    let name: String
    /// "Read", "Delivered", "Waiting"
    let state: String
}

struct SendDetailsSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let id: String
    let tries: Int
    let fallbackMark: SendMark
    var group: String? = nil
    var retry: (() async -> Void)? = nil
    var discard: (() -> Void)? = nil

    private var liveMark: SendMark {
        if let d = model.dms?.item(id) {
            if d.failed != nil { return .failed }
            if d.pending == true { return .clock }
            if d.kind == 1301 {
                if let r = model.dms?.report(d.emailId) {
                    return SendMark.email(pending: false, failed: false, report: r, recipients: model.dms?.mailRecipients(d.rid) ?? [], off: model.readReceiptsOff)
                }
                return .one
            }
            return model.dmReceiptMark(d)
        }
        if let item = model.engine?.outboxItems().first(where: { $0.localId == id }) {
            return item.status == .failed ? .failed : .clock
        }
        if let g = group, let m = model.derive.message(g, id) ?? model.derive.threadReply(g, id) {
            return model.channelReceiptMark(g, m)
        }
        return fallbackMark
    }

    var body: some View {
        let _ = model.version
        let details = model.sendDetails(id, tries: tries, mark: liveMark, group: group)
        NavigationStack {
            VStack(spacing: 0) {
            // the state's mark at the left of the title, left-aligned (ticks-sheet-*); above the list,
            // not a toolbar item (iOS 26 squeezes those into a glass circle: run 46403618844) nor a
            // row (its inset clipped the subtitle's first letter: run 46410331185)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 10) {
                    SendMarkGlyph(mark: details.mark, font: .title3.weight(.semibold))
                    Text(details.title).font(.title3.weight(.semibold)).foregroundStyle(.primary)
                }
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("send-title")
                Text(details.subtitle).font(.subheadline).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 20)
            .padding(.top, 24)
            .padding(.bottom, 4)
            List {
                Section {
                    ForEach(details.steps, id: \.self) { s in StepRow(step: s) }
                }
                if !details.people.isEmpty {
                    Section("People") {
                        ForEach(details.people, id: \.self) { p in
                            HStack(spacing: 12) {
                                Avatar(pubkey: p.pubkey, size: 32)
                                Text(p.name).lineLimit(1)
                                Spacer()
                                Text(p.state).font(.subheadline).foregroundStyle(.secondary)
                            }
                            .accessibilityElement(children: .combine)
                        }
                    }
                }
                if details.actions {
                    Section {
                        LabeledContent("Tries", value: details.tries).accessibilityIdentifier("send-tries")
                        LabeledContent("Connection", value: details.connection)
                    }
                    Section {
                        HStack(spacing: 10) {
                            if let retry {
                                BusyButton { await retry(); dismiss() } label: { Text("Try again").frame(maxWidth: .infinity) }
                                    .buttonStyle(.brand).accessibilityIdentifier("why-retry")
                            }
                            if let discard {
                                Button(role: .destructive) { discard(); dismiss() } label: { Text("Discard").frame(maxWidth: .infinity) }
                                    .buttonStyle(.bordered).tint(.red).accessibilityIdentifier("why-discard")
                            }
                        }
                        .controlSize(.large)
                        .listRowBackground(Color.clear).listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
                        if let warning = details.warning { Text(warning).font(.footnote).foregroundStyle(.red).listRowBackground(Color.clear) }
                    }
                    Section {
                        CopyRow(text: details.why.details(app: "Belfry for iPhone \(AboutScreen.version) (\(AboutScreen.build))"), title: "Copy details")
                    } footer: {
                        Text("For a bug report: the steps, times and answers. Never your message or any key.").frame(maxWidth: .infinity)
                    }
                }
            }
            .listStyle(.insetGrouped)
            .contentMargins(.top, 8, for: .scrollContent)
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .toolbar(.hidden, for: .navigationBar)
        }
        .presentationDetents(details.actions ? [.medium, .large] : [.medium])
        .presentationDragIndicator(.visible)
        .accessibilityIdentifier("why-sheet")
    }
}

private struct StepRow: View {
    let step: SendStep

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            icon.frame(width: 20)
            VStack(alignment: .leading, spacing: 2) {
                Text(step.title).foregroundStyle(step.state == .unknown ? .secondary : .primary)
                if let d = step.detail {
                    Text(d).font(.footnote).foregroundStyle(step.state == .failed ? Color.red : Color.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            if let t = step.time {
                Text(Format.time(t))
                    .font(.subheadline).foregroundStyle(.secondary).monospacedDigit()
            } else if step.state == .waiting {
                Text("waiting").font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var icon: some View {
        switch step.state {
        case .failed: Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.red)
        case .waiting: Image(systemName: "clock").foregroundStyle(.secondary)
        case .unknown: Image(systemName: "circle").font(.caption2).foregroundStyle(.tertiary)
        case .done:
            switch step.role {
            case .sent: Image(systemName: "pencil").foregroundStyle(.secondary)
            case .arrived: SendMarkGlyph(mark: .one, font: .body.weight(.semibold))
            case .delivered: SendMarkGlyph(mark: .two, font: .body.weight(.semibold))
            case .read: SendMarkGlyph(mark: .read, font: .body.weight(.semibold))
            }
        }
    }
}

/// The screenshot screens receiptssome / receiptsall / receiptsoff: the demo message's mark opens
/// its sheet (once).
enum ReceiptsScreen {
    /// Not used up by a render: the lazy feed builds a row more than once before one appears.
    static func take(_ screen: String?, _ m: Message) -> Bool {
        guard let screen, screen.hasPrefix("receipts") else { return false }
        return m.text == Demo.receiptsText
    }
}

/// The screenshot screen `tickssheet`: the first ✓ drawn opens its sheet (once).
enum TicksScreen {
    nonisolated(unsafe) private static var taken = false
    static func take(_ screen: String?) -> Bool {
        guard screen == "tickssheet", !taken else { return false }
        taken = true
        return true
    }
}

/// Try again taps on outbox sends (a direct message counts its own, Dm.tries): "1 by you".
enum ManualTries {
    nonisolated(unsafe) static var counts = [String: Int]()
}

extension AppModel {
    /// The details of the send ID (a direct message's rumor id, or an outbox item's local id).
    func sendDetails(_ id: String, tries: Int, mark: SendMark, group inGroup: String? = nil) -> SendDetails {
        let d = dms?.item(id)
        if let d, d.mine, Outside.isOutside(d.conv), mark != .clock, d.failed == nil { return outsideDetails(d, tries: tries) }
        let item = engine?.outboxItems().first { $0.localId == id || $0.dm == id }
        let pending = mark == .clock
        let why = d.map { dmWhy($0, pending: pending) } ?? sendWhy(id, tries: tries, pending: pending)
        let online = engine?.online ?? true
        let report = d?.emailId.flatMap { dms?.report($0) }
        let mail = d?.kind == 1301
        // a channel message already out: its event, and its receipts (docs/receipts.md §2)
        let sentMsg: Message? = d == nil && item == nil ? inGroup.flatMap { g in derive.message(g, id) ?? derive.threadReply(g, id) } : nil
        let at = d?.at ?? item?.createdAt ?? sentMsg?.ev.createdAt ?? why.at ?? Int.now

        // who it is for
        var to = "", what = "Message to "
        var group: BelfryCore.Group?
        var note = false
        if let d {
            note = d.conv == "n:" + me
            to = note ? "yourself" : convName(self, d.conv)
            if mail { what = "E-mail to " }
        } else if let h = item?.tags.first(where: { $0.first == "h" && $0.count > 1 })?[1] ?? inGroup, !h.isEmpty {
            group = self.group(h)
            to = derive.label(h)
            // the label already carries the # of a channel ("##Repair café" in run 46538832199)
            what = group?.type == .channel && !to.hasPrefix("#") ? "Message in #" : "Message in "
        }
        // a change of my own things is no message to anybody
        if d == nil, let name = item.flatMap(Rebase.name) { (what, to) = ("", name) }
        if mail, let a = d.map({ MailThreads.address($0.conv) }), !a.isEmpty, a != to { to += " (\(a))" }
        let first = mail ? convName(self, d!.conv) : (note ? "you" : to.components(separatedBy: " ").first ?? to)

        // the steps
        var people = [ReceiptPerson]()
        var channelPart: ChannelReceipts?
        var steps = [SendStep(title: "Sent", time: at, detail: nil, state: .done)]
        let arrived = mail ? "The belfry got it" : "Arrived at the belfry"
        let timedOut = pending && sendLine(id, tries: tries).retry
        if mark == .failed && report?.status != "failed" {
            // the relay's or the belfry's own answer only in Copy details, never under the step (the lead, 2026-12-10)
            let own = why.saidBy == "This phone" ? why.said : nil
            steps.append(SendStep(title: failedTitle(why, kind: item?.kind), time: nil, detail: own ?? why.note, state: .failed, role: .arrived))
        } else if pending {
            let wait = online ? why.waits ?? "Waiting for " + lowerFirst(SendWhy.waitWords(engine?.trace.progress(id)?.step)) : "No connection"
            steps.append(SendStep(title: arrived, time: nil, detail: wait, state: .waiting, role: .arrived))
        } else {
            steps.append(SendStep(title: arrived, time: d?.sentAt ?? report?.sentAt ?? item?.createdAt ?? at, detail: nil, state: .done, role: .arrived))
        }
        if mail {
            let name = convName(self, d!.conv)
            switch report?.status {
            case "delivered": steps.append(SendStep(title: "Delivered to \(name)'s mail", time: report?.reportAt, detail: nil, state: .done, role: .delivered))
            case "failed": steps.append(SendStep(title: "Refused by \(name)'s mail", time: report?.reportAt, detail: report?.details, state: .failed, role: .delivered))
            case "delayed": steps.append(SendStep(title: "Delivered to \(name)'s mail", time: nil, detail: report?.details, state: .waiting, role: .delivered))
            // ruling 2: no report two minutes after the relay took it = one grey tick, never !
            case "unconfirmed": steps.append(SendStep(title: "Delivered to \(name)'s mail", time: nil, detail: "The belfry has not confirmed yet", state: .waiting, role: .delivered))
            default: steps.append(SendStep(title: "Delivered to \(name)'s mail", time: nil, detail: nil, state: mark == .one ? .waiting : .unknown, role: .delivered))
            }
            let opened = report?.opened ?? [:]
            if readReceiptsOff {
                steps.append(SendStep(title: "Opened", time: nil, detail: "Read receipts are off", state: .unknown, role: .read))
            } else if let first = opened.values.min() {
                let n = d.map { dms?.mailRecipients($0.rid).count ?? 1 } ?? 1
                let title = n > 1 && opened.count < n ? "Opened by \(opened.count) of \(n)" : "Opened by \(name)"
                steps.append(SendStep(title: title, time: first, detail: "Mail programs may fetch or block pictures on their own, so this can be wrong", state: opened.count >= n ? .done : .waiting, role: .read))
            } else {
                steps.append(SendStep(title: "Opened by \(name)", time: nil, detail: "Mail programs may fetch or block pictures on their own, so this can be wrong", state: .unknown, role: .read))
            }
        } else if let sentMsg, let g = inGroup, !pending, mark != .failed {
            let r = channelReceipts(g, sentMsg)
            channelPart = r
            steps += channelSteps(r)
            people = receiptRows(r)
        } else if let d, !mail, !note, !pending, mark != .failed, case let r = dmReceipts(d), dmReceiptsKnown(r) {
            // a people conversation whose people send receipts (receipts.md §3): as a channel's
            channelPart = r
            steps += channelSteps(r)
            people = receiptRows(r)
        } else if !note {
            let big = (group.map { $0.members.union($0.admins).count } ?? 0) > SendMark.receiptsLimit
            let one = d.map { MailThreads.peers($0.conv).filter { $0 != me }.count == 1 } ?? false
            steps.append(SendStep(title: one ? "Delivered to \(first)" : "Delivered", time: nil,
                                  detail: big ? "No receipts in a channel of more than \(SendMark.receiptsLimit) people" : nil, state: .unknown, role: .delivered))
            if !big { steps.append(SendStep(title: one ? "Read by \(first)" : "Read", time: nil, detail: nil, state: .unknown, role: .read)) }
        }

        // the title
        var title: String
        switch mark {
        case .failed: title = "Not sent"
        case .clock: title = timedOut ? "Not sent yet" : "Sending"
        case .two: title = "Delivered"
        case .someRead, .read: title = mail ? "Opened" : "Read"
        case .one: title = "At the belfry"
        }
        // partly read in a channel: "Read by 1 of 4" (canvas ticks-sheet-channel-a)
        if mark == .someRead, !mail, let r = channelPart, !r.everyone.isEmpty {
            title = "Read by \(r.read.count) of \(r.everyone.count)"
        }

        // tries: the first send and every Try again
        let byYou = d.map { max(0, ($0.tries ?? 0) - 1) } ?? (ManualTries.counts[id] ?? 0)
        let total = max(why.tries, byYou + 1)
        let unconfirmed = report?.status == "unconfirmed"
        let actions = mark == .failed || timedOut || unconfirmed || total > 1
        let warning = unconfirmed ? "It may already have gone out to \(first). Discard only removes it here." : nil
        return SendDetails(title: title, mark: mark, subtitle: what + to + " · " + dayWord(at), steps: steps, actions: actions,
                           tries: SendMark.triesLine(total: total, byYou: byYou), connection: online ? "Online" : "None",
                           warning: warning, why: why, people: people)
    }

    /// An answer to someone outside (docs/outside-messages.md §4; boards messages/outside-mark-sheet,
    /// outside-mark-failed): Sent · Arrived at the belfry · Sent to their relays · Read is never known;
    /// failed: one fixed sentence per code, Discard only (never sent twice).
    private func outsideDetails(_ d: Dm, tries: Int) -> SendDetails {
        let r = dms?.outsideReport(d.rid)
        let name = convName(self, d.conv)
        var steps = [SendStep(title: "Sent", time: d.at, detail: nil, state: .done),
                     SendStep(title: "Arrived at the belfry", time: d.sentAt ?? r?.sentAt ?? d.at, detail: nil, state: .done, role: .arrived)]
        let title: String, mark: SendMark
        switch r?.status {
        case "delivered":
            title = "Sent to their relays"; mark = .two
            steps.append(SendStep(title: "Sent to their relays", time: r?.reportAt, detail: nil, state: .done, role: .delivered))
        case "failed":
            title = "Not sent"; mark = .failed
            steps.append(SendStep(title: Outside.failWords(r?.details), time: r?.reportAt, detail: nil, state: .failed, role: .delivered))
        default:
            title = "Arrived at the belfry"; mark = .one
            steps.append(SendStep(title: "Sent to their relays", time: nil, detail: nil, state: .waiting, role: .delivered))
        }
        if mark != .failed { steps.append(SendStep(title: "Read", time: nil, detail: "Read receipts are not sent outside", state: .unknown, role: .read)) }
        let byYou = max(0, (d.tries ?? 0) - 1)
        return SendDetails(title: title, mark: mark, subtitle: "Message to \(name) · " + dayWord(d.at), steps: steps, actions: mark == .failed,
                           tries: SendMark.triesLine(total: max(tries, byYou + 1), byYou: byYou), connection: (engine?.online ?? true) ? "Online" : "None",
                           warning: nil, why: dmWhy(d, pending: false))
    }

    private func failedTitle(_ w: SendWhy, kind: Int? = nil) -> String {
        switch w.step {
        case SendWhy.refused, SendWhy.belfryRefused: return Refusal.words(w.said, kind: kind)
        case SendWhy.noConnection: return "No connection"
        default: return w.step
        }
    }

    private func lowerFirst(_ s: String) -> String { s.prefix(1).lowercased() + s.dropFirst() }

    /// "Today", "Yesterday", "28 Nov"
    func dayWord(_ at: Int) -> String {
        let d = Date(timeIntervalSince1970: TimeInterval(at))
        if Calendar.current.isDateInToday(d) { return "Today" }
        if Calendar.current.isDateInYesterday(d) { return "Yesterday" }
        return d.formatted(.dateTime.day().month(.abbreviated))
    }
}
