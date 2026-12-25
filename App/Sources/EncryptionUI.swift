import BelfryCore
import SwiftUI

// The screens of end-to-end encrypted conversations (boards messages/encryption-*, approved
// 2026-11-20). They draw `model.sealed` (Sealed.swift): demo data until the lead's contract.
// Never a key, an npub or an id as text; only my own devices are named.

/// The small lock by a sealed conversation's name: opens the Encryption screen.
struct SealedLock: View {
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            // MSG-104: end-to-end = the double lock
            DoubleLockIcon(size: 13).foregroundStyle(.secondary)
                .frame(width: 30, height: 30)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("End-to-end encrypted: see who can read it")
        .accessibilityIdentifier("sealed-lock")
    }
}

extension AppModel {
    /// Who can read CONV: not end to end when one of its people is an agent this belfry runs.
    func reads(_ conv: String) -> BelfryConfig.Reads {
        if MailThreads.isMail(conv) || Outside.isOutside(conv) { return .theyAlone } // their own locks
        return config.reads(MailThreads.peers(conv).filter { $0 != me }) { derive.isAgent($0) }
    }
    /// OTHERS: how many people are in it besides me.
    func agentLock(_ agents: [String], others: Int) -> LockPath.Kind {
        .agents(agents.map { LockPath.Agent(id: $0, name: shortName($0), model: config.agentsRunModels?[$0]) }, many: others > 1)
    }
}

/// The lock by a conversation's name: the double one when it is end to end; the single one (with
/// "Through your belfry") when the belfry reads it; none while that can't be said.
struct ConvLock: View {
    @EnvironmentObject var model: AppModel
    let conv: String
    let action: () -> Void
    var body: some View {
        switch model.reads(conv) {
        case .belfry(let agents): BelfryLockButton(kind: model.agentLock(agents, others: MailThreads.peers(conv).filter { $0 != model.me }.count), size: 12, openAtStart: model.launch.screen == "agentlock")
        case .unknown: EmptyView()
        case .theyAlone: SealedLock(action: action)
        }
    }
}

/// "Lina added a device" in a conversation: a channel's join line, with a › (it opens a screen).
struct DeviceNoticeLine: View {
    @EnvironmentObject var model: AppModel
    let notice: DeviceNotice
    let action: () -> Void

    var body: some View {
        let warn = notice.what == .locked
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: notice.device != nil ? (notice.kind ?? .computer).icon : "lock")
                    .foregroundStyle(warn ? Color.orange : Color.secondary)
                Text(LocalizedStringKey(text)).font(.footnote).foregroundStyle(.primary).multilineTextAlignment(.leading)
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.caption2.weight(.semibold)).foregroundStyle(.tertiary)
            }
            .padding(.vertical, warn ? 10 : 6)
            .padding(.horizontal, warn ? 12 : 0)
            .background(warn ? Color.orange.opacity(0.14) : Color.clear, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(warn ? "device-notice-locked" : "device-notice")
    }

    var text: String {
        let mine = notice.who == model.me
        let who = mine ? "You" : model.firstName(notice.who)
        switch notice.what {
        case .added: return "**\(who) added a device**" + (mine ? notice.device.map { " · " + $0 } ?? "" : "")
        case .removed: return "**\(who) removed a device**" + (mine ? notice.device.map { " · " + $0 } ?? "" : "")
        case .locked: return "**\(who) signed in on a new device** that can't read earlier messages yet"
        }
    }
}

/// "Only these devices can read this conversation": my devices in full, every other person as a
/// count (boards messages/encryption-devices, -group, -email). A pushed screen.
struct EncryptionScreen: View {
    @EnvironmentObject var model: AppModel
    let conv: String
    @State private var mineOpen = true
    @State private var how = false

    /// "Not allowed yet · asked 14:26" (when its request last left; "not asked yet" before that).
    private var waitingLine: String {
        let at = model.sealed.askedAt
        guard at > 0 else { return "Not allowed yet · not asked yet" }
        let today = Calendar.current.isDateInToday(Date(timeIntervalSince1970: TimeInterval(at)))
        return "Not allowed yet · asked " + (today ? Format.time(at) : Format.day(at))
    }

    var body: some View {
        let s = model.sealedConv(conv) ?? SealedConv(others: [])
        let mine = model.sealed.myDevices
        let group = s.others.count > 1
        let mail = s.others.contains { $0.mailName != nil }
        let f3 = model.sealed.format3
        let theyAlone = model.reads(conv) == .theyAlone
        List {
            if !model.sealed.added.isEmpty {
                AddedSessionsBubble().listRowInsets(EdgeInsets(top: 4, leading: 4, bottom: 4, trailing: 4)).listRowBackground(Color.clear)
            }
            // this device is not allowed yet: said first, with the way out (the lead, 2026-11-22)
            if model.sealed.notAllowed {
                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        Label("This device can't read it yet", systemImage: "lock.fill").font(.subheadline.weight(.semibold))
                        Text(LockedHereBanner.openLine(model.sealed.unlockers))
                            .font(.subheadline).foregroundStyle(.secondary)
                        Button("No other device?") { how = true }
                            .font(.subheadline.weight(.semibold)).buttonStyle(.borderless)
                            .accessibilityIdentifier("encryption-show-how")
                    }
                    .listRowBackground(Color.orange.opacity(0.14))
                }
            }
            Section {
                VStack(spacing: 10) {
                    Image(systemName: "lock.fill").font(.title2).foregroundStyle(.secondary)
                        .frame(width: 56, height: 56)
                        .background(Color.secondary.opacity(0.15), in: Circle())
                        .accessibilityHidden(true)
                    if case .belfry(let agents) = model.reads(conv) {
                        Text("Your belfry can read this conversation: it runs \(LockPath.listOf(agents.map { model.shortName($0) })).")
                            .font(.headline).multilineTextAlignment(.center)
                            .accessibilityIdentifier("encryption-belfry-reads")
                    } else if model.reads(conv) == .unknown {
                        Text("Not known yet if your belfry can read this conversation. This phone finds out once it reaches the belfry.")
                            .font(.headline).multilineTextAlignment(.center)
                    } else if f3 {
                        // format 3 (encrypted/who-can-read, notes-self-who, group-who)
                        Text(Enc3Words.whoHeadline(notes: Notes.isNotes(conv, me: model.me), others: s.others.filter { $0.mailName == nil }.map { model.firstName($0.id) }, group: nil))
                            .font(.headline).multilineTextAlignment(.center)
                    } else {
                        Text("Only these devices can read this conversation")
                            .font(.title3.weight(.bold)).multilineTextAlignment(.center)
                    }
                    if group && !f3 {
                        Text(SealedWords.summary(people: s.others.count + 1, devices: mine.count + s.others.reduce(0) { $0 + $1.devices }))
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
            }
            if group {
                // only "You" unfolds, to my own devices
                Section("You") {
                    DisclosureGroup(isExpanded: $mineOpen) {
                        // one row for every list of my devices (UI-67): the same as Me › Devices
                        MyDeviceRows(rows: model.whoRows, canRemove: !model.sealed.notAllowed)
                        // this device, not allowed yet (board messages/encryption-devices-waiting, canvas v182)
                        if model.sealed.notAllowed { DeviceRowView(row: DeviceRow(id: "waiting", name: AppModel.deviceModel, kind: UIDevice.current.userInterfaceIdiom == .pad ? .tablet : .phone, this: true, agent: false, line: waitingLine, session: nil, device: nil)) }
                    } label: {
                        HStack(spacing: 12) {
                            Avatar(pubkey: model.me, size: 32)
                            (Text(model.myName) + Text(" (you)").foregroundStyle(.secondary)).lineLimit(1)
                            Spacer(minLength: 4)
                            Text(SealedWords.devices(mine.count)).foregroundStyle(.secondary)
                        }
                    }
                    .accessibilityIdentifier("encryption-you")
                }
            } else {
                Section {
                    MyDeviceRows(rows: model.whoRows, canRemove: !model.sealed.notAllowed)
                        // this device, not allowed yet (board messages/encryption-devices-waiting, canvas v182)
                        if model.sealed.notAllowed { DeviceRowView(row: DeviceRow(id: "waiting", name: AppModel.deviceModel, kind: UIDevice.current.userInterfaceIdiom == .pad ? .tablet : .phone, this: true, agent: false, line: waitingLine, session: nil, device: nil)) }
                } header: {
                    HStack(spacing: 8) {
                        Avatar(pubkey: model.me, size: 22)
                        Text(model.myName).foregroundStyle(.primary) + Text(" (you)")
                    }
                    .font(.subheadline)
                    .textCase(nil)
                }
            }
            if !s.others.isEmpty {
                Section {
                    ForEach(s.others) { p in person(p) }
                } header: { Text("Others") }
            }
            if f3 {
                Section("How it works") {
                    if theyAlone {
                        fact("lock", "Each message is encrypted on the device that sends it. Only the devices above can read this conversation.")
                        fact("eye.slash", "The belfry stores and delivers your messages but can't read them, and neither can its admins. It does see who writes to whom, and when.")
                    } else {
                        // an agent the belfry runs (MSG-110), or not known: nothing is promised
                        fact("lock", "Each message is encrypted on the device that sends it.")
                    }
                    fact("key", "Each device has its own key, made when it signs in, that never leaves it. When a device is added or removed, the next message uses a new lock, so a removed device can't read anything new.")
                    if mail {
                        fact("envelope", "E-mail reaches the belfry's mail server unencrypted and is encrypted as soon as it arrives. Replies leave the same way. The other side's mail provider keeps its own copy.")
                    }
                }
            } else {
            Section {
                if theyAlone { fact("eye.slash", "The server and the belfry's admins can't read this conversation.") }
                fact("arrow.triangle.2.circlepath", group ? "When a device is removed or someone leaves, the lock changes: they can't read anything new."
                     : "When a device is removed, the lock changes: that device can't read anything new.")
                if mail {
                    fact("envelope", "E-mails are locked as soon as they arrive. They pass through the belfry's mail server, and the other side's mail provider keeps its own copy.")
                }
            }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(f3 ? "Who can read this" : "Encryption")
        .task { await model.loadSessions() }
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(isPresented: $how) { UnlockHowScreen() }
        .accessibilityIdentifier("encryption-screen")
    }

    private func fact(_ icon: String, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Image(systemName: icon).foregroundStyle(.secondary).frame(width: 24).accessibilityHidden(true)
            Text(text).font(.subheadline)
        }
    }

    /// One row per person: face, name, "N devices" and the change of the last 30 days. It does not
    /// unfold and is not a button.
    @ViewBuilder private func person(_ p: SealedPerson) -> some View {
        HStack(spacing: 12) {
            if let m = p.mailName {
                Image(systemName: "envelope.fill").font(.footnote).foregroundStyle(Theme.onAccent)
                    .frame(width: 32, height: 32).background(Color.brand, in: Circle())
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(m) · by e-mail").lineLimit(1)
                    Text("not on this belfry").font(.footnote).foregroundStyle(.secondary)
                }
            } else {
                Avatar(pubkey: p.id, size: 32)
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.name(p.id)).lineLimit(1)
                    if let at = p.changeAt, let line = SealedWords.change(added: p.changeAdded, at: at, now: Int.now) {
                        Text(line).font(.footnote).foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 4)
                Text(SealedWords.devices(p.devices)).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// Devices added to my devices without a prompt here (sealed.md 5.2 step 2a), said in ONE bubble
/// (Xavier, 2026-12-10; board messages/encryption-sessions-opened, drawn as the web shipped it:
/// chat 7e11652, Sealed.tsx AddedBanner): "A session has been recently opened" / "N sessions have
/// been recently opened", one line per device "<name> · <when>", "Manage your sessions ›" (Devices,
/// where Remove is, per device) and × = "It was me" for every device listed at the tap, on all my
/// devices (one confirmation per device, as before), locked while it runs. Replaces the cards of
/// one device each.
struct AddedSessionsBubble: View {
    @EnvironmentObject var model: AppModel
    /// Shows "Manage your sessions ›" (not on Devices itself).
    var manage = true
    @State private var busy = false

    static func title(_ n: Int) -> String {
        n == 1 ? "A session has been recently opened" : "\(n) sessions have been recently opened"
    }

    /// "Today, 14:05" · "2 Dec, 14:05" · "2 Dec 2025, 14:05" (the web's openedAt)
    static func openedAt(_ at: Int, now: Date = Date()) -> String {
        let d = Date(timeIntervalSince1970: TimeInterval(at))
        let t = d.formatted(date: .omitted, time: .shortened)
        if Calendar.current.isDate(d, inSameDayAs: now) { return "Today, " + t }
        let sameYear = Calendar.current.component(.year, from: d) == Calendar.current.component(.year, from: now)
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_GB")
        f.setLocalizedDateFormatFromTemplate(sameYear ? "d MMM" : "d MMM yyyy")
        return f.string(from: d) + ", " + t
    }

    var body: some View {
        let list = model.sealed.added
        if !list.isEmpty {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: list[0].kind.icon).foregroundStyle(.secondary).frame(width: 22).padding(.top, 2).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 6) {
                    Text(Self.title(list.count)).font(.subheadline.weight(.semibold))
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(list) { n in
                            Label { Text("\(n.name) · \(Self.openedAt(n.at))") } icon: { Image(systemName: n.kind.icon).frame(width: 22) }
                                .font(.subheadline)
                                .labelStyle(.titleAndIcon)
                                .fixedSize(horizontal: false, vertical: true) // wraps, never "12:15…"
                                .accessibilityIdentifier("added-line")
                        }
                    }
                    if manage {
                        Button("Manage your sessions ›") { model.sealed.openDevices = true }
                            .font(.subheadline.weight(.semibold))
                            .buttonStyle(.borderless)
                            .accessibilityIdentifier("added-manage")
                    }
                    // said in words: × isn't "close", it answers for every device listed, on all my devices
                    Text("× It was me: clears this on all your devices").font(.footnote).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Button {
                    busy = true
                    let ids = list
                    Task {
                        for n in ids { model.ackAdded(n); await Task.yield() }
                        busy = false
                    }
                } label: {
                    if busy { ProgressView().controlSize(.small).frame(width: 28, height: 28) }
                    else { Image(systemName: "xmark").font(.subheadline.weight(.semibold)).frame(width: 28, height: 28) }
                }
                .buttonStyle(.borderless)
                .disabled(busy)
                .accessibilityLabel("It was me: clears this on all your devices")
                .accessibilityIdentifier("added-ok")
            }
            .padding(12)
            .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("device-added")
        }
    }
}

/// The amber banner at the top of Messages on a device that is not allowed yet (the lead,
/// 2026-11-22, after a phone showed nothing for a mail it could not open): how many messages
/// wait, what to do. While my devices are still being read from the relay: "Checking your
/// devices…". (Boards messages/encryption-waiting-list, -waiting-checking, canvas v177: a draft for
/// Xavier, built on a branch only.)
struct LockedHereBanner: View {
    /// Messages kept here for a key this device doesn't have.
    var waiting = 0
    /// My devices aren't read yet: no "locked", no Show how.
    var checking = false
    /// When this device asked to be allowed (0: not yet), and the devices that can answer.
    var asked = 0
    var devices: [String] = []
    let showHow: () -> Void

    /// "Asked 2:26 PM · waiting for one of your devices" (nil before it asked).
    static func askedLine(_ at: Int) -> String? {
        guard at > 0 else { return nil }
        let today = Calendar.current.isDateInToday(Date(timeIntervalSince1970: TimeInterval(at)))
        return "Asked " + (today ? Format.time(at) : Format.day(at)) + " · waiting for one of your devices"
    }

    /// "Open Chat · Safari on Mac. This device is added by itself as soon as that one is open."
    /// Two or more: "Open X or Y. … as soon as one of them is open." (board
    /// messages/encryption-waiting-list, Messages canvas v4, n-e2e-locked-named). The names not
    /// known: "Open Belfry on another device of yours."
    static func openLine(_ devices: [String]) -> String {
        var names = [String]()
        for d in devices where !names.contains(d) { names.append(d) }
        if names.isEmpty { return "Open Belfry on another device of yours. This device is added by itself as soon as that one is open." }
        if names.count == 1 { return "Open \(names[0]). This device is added by itself as soon as that one is open." }
        return "Open \(names.dropLast().joined(separator: ", ")) or \(names.last!). This device is added by itself as soon as one of them is open."
    }

    /// "Added 9:42 PM · Your messages open here in a moment." (in my devices, the key on its way).
    static func addedLine(_ at: Int) -> String {
        guard at > 0 else { return "Your messages open here in a moment." }
        let today = Calendar.current.isDateInToday(Date(timeIntervalSince1970: TimeInterval(at)))
        return "Added " + (today ? Format.time(at) : Format.day(at)) + " · Your messages open here in a moment."
    }

    static func title(waiting: Int, checking: Bool) -> String {
        if checking { return "Checking your devices…" }
        if waiting == 1 { return "1 message is waiting for another of your devices" }
        if waiting > 1 { return "\(waiting) messages are waiting for another of your devices" }
        return "Messages are locked on this device"
    }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            if checking { ProgressView().controlSize(.small).padding(.top, 2) }
            else { Image(systemName: "lock.fill").foregroundStyle(.orange).padding(.top, 2).accessibilityHidden(true) }
            VStack(alignment: .leading, spacing: 4) {
                Text(LockedHereBanner.title(waiting: waiting, checking: checking)).font(.subheadline.weight(.semibold))
                if checking {
                    Text(waiting == 1 ? "1 message is waiting." : "\(waiting) messages are waiting.").font(.subheadline)
                } else {
                    Text(LockedHereBanner.openLine(devices)).font(.subheadline)
                    if let line = LockedHereBanner.askedLine(asked) { Text(line).font(.footnote).foregroundStyle(.secondary) }
                    Text("Nothing to approve on this device.").font(.footnote).foregroundStyle(.secondary)
                    Button("No other device?", action: showHow)
                        .font(.subheadline.weight(.semibold))
                        .buttonStyle(.borderless)
                        .padding(.top, 2)
                        .accessibilityIdentifier("locked-show-how")
                }
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(Color.orange.opacity(0.14), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .accessibilityIdentifier("locked-banner")
    }
}

/// In a sealed conversation on a device nobody allowed yet, after the messages from before it was
/// sealed (board messages/encryption-locked-thread).
struct LockedThreadBlock: View {
    /// When the conversation became sealed.
    let since: Int?
    let showHow: () -> Void
    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "lock.fill").foregroundStyle(.orange).padding(.top, 2).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text("Locked on this device").font(.subheadline.weight(.semibold))
                Text(line).font(.subheadline)
                Button("No other device?", action: showHow)
                    .font(.subheadline.weight(.semibold))
                    .buttonStyle(.borderless)
                    .padding(.top, 2)
                    .accessibilityIdentifier("locked-show-how")
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(Color.orange.opacity(0.14), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    /// The device(s) that can add this one, by session name (Messages canvas v5: the named words
    /// everywhere; never "once another device of yours allows this one").
    var devices: [String] = []

    private var line: String {
        let open = LockedHereBanner.openLine(devices)
        guard let since else { return open }
        let day = SealedWords.dayWord(since, now: Int.now)
        return "Messages from \(day.hasPrefix("on ") ? String(day.dropFirst(3)) : day) on open here then. " + open
    }
}

/// "Shared by Sam" above a block of earlier messages someone shared with this device (board
/// messages/encryption-shared-history). A line, not a list row: it opens a small sheet.
struct SharedByLine: View {
    @EnvironmentObject var model: AppModel
    let by: String
    @State private var why = false

    var body: some View {
        let who = model.firstName(by)
        Button { hideKeyboard(); why = true } label: {
            HStack(spacing: 6) {
                Image(systemName: "square.and.arrow.up").font(.caption)
                Text("Shared by \(who)").font(.footnote)
                Image(systemName: "chevron.right").font(.caption2.weight(.semibold)).foregroundStyle(.tertiary)
                Spacer(minLength: 0)
            }
            .foregroundStyle(.secondary)
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("shared-by")
        .sheet(isPresented: $why) {
            VStack(spacing: 16) {
                Text("\(who) sent you these earlier messages. They come from \(who)'s device, so the app can't check them the way it checks new ones.")
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                Button { why = false } label: { Text("OK").frame(maxWidth: .infinity) }
                    .buttonStyle(.brand).controlSize(.large)
            }
            .padding(.horizontal, 20).padding(.top, 28).padding(.bottom, 12)
            .presentationDetents([.height(220)])
            .presentationDragIndicator(.visible)
            .solidSheet()
        }
        .onAppear { if model.launch.screen == "encsharedwhy" { DispatchQueue.main.asyncAfter(deadline: .now() + 1) { why = true } } }
    }
}

/// "Show how": the three steps, a pushed screen.
struct UnlockHowScreen: View {
    @EnvironmentObject var model: AppModel
    @State private var asking = false
    @State private var starting = false
    @State private var failed = false
    var body: some View {
        List {
            Section {
                // board messages/encryption-start-fresh (Messages canvas v5): one step, by name
                Text(LockedHereBanner.openLine(model.sealed.unlockers) + " Nothing to approve here.")
            } header: {
                Text("With another device")
            } footer: {
                Text("The people you write to can share a conversation's history with this device.")
            }
            // board messages/encryption-start-fresh: the last row; it asks first
            if model.sealed.notAllowed || model.launch.screen?.hasPrefix("encfresh") == true {
                Section {
                    Button { asking = true } label: {
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("I don't have another device").foregroundStyle(.primary)
                                Text("Start fresh on this device").font(.footnote).foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 4)
                            if starting { ProgressView() } else { Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary) }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(starting)
                    .accessibilityIdentifier("start-fresh")
                } footer: {
                    if failed { Text("It didn't go through. Check the connection and try again.").foregroundStyle(.red) }
                }
            }
        }
        .navigationTitle("No other device?")
        .navigationBarTitleDisplayMode(.inline)
        .alert("Start fresh on this device?", isPresented: $asking) {
            Button("Start fresh", role: .destructive) { start() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Earlier sealed messages stay locked here unless someone shares them with you or an old device comes back.\n\nThe people you write with will see that you started on a new device.")
        }
        .onAppear { if model.launch.screen == "encfreshconfirm" { DispatchQueue.main.asyncAfter(deadline: .now() + 1) { asking = true } } }
    }

    /// Start fresh locks and shows progress until the relay holds the new chain.
    private func start() {
        guard !starting else { return }
        starting = true
        failed = false
        Task { @MainActor in
            let ok = model.isDemo ? true : (await model.sealedEngine?.startFresh() ?? false)
            starting = false
            failed = !ok
            if ok { model.refreshSealed() }
        }
    }
}

/// "Give your new device … access to your conversations?" on my other devices, over whatever
/// screen is open. Allow / Not me; both lock while one works.
struct AllowPrompt: View {
    @EnvironmentObject var model: AppModel
    let ask: AllowAsk
    @State private var busy = false
    /// Allow was refused: the account already has 20 devices.
    @State private var full = false
    @State private var failed: String?
    /// Allow could not be given yet: this device waits for its own key.
    @State private var waiting = false

    var body: some View {
        ZStack {
            Color.black.opacity(0.4).ignoresSafeArea()
            VStack(spacing: 10) {
                Image(systemName: ask.kind.icon).font(.system(size: 30)).foregroundStyle(.secondary)
                    .frame(width: 60, height: 60).background(Color.secondary.opacity(0.15), in: Circle())
                    .accessibilityHidden(true)
                if let failed {
                    // it did not go through: said plainly, the card stays
                    Label(failed, systemImage: "exclamationmark.circle").font(.footnote).foregroundStyle(.red)
                        .multilineTextAlignment(.center)
                }
                if full {
                    Text("You already have 20 devices. Remove one in Devices, then try again.")
                        .font(.headline).multilineTextAlignment(.center)
                    Button { model.closeAsk(ask, devices: true) } label: { Text("Devices").frame(maxWidth: .infinity) }
                        .buttonStyle(.brand).controlSize(.large)
                        .padding(.top, 6)
                    Button { model.closeAsk(ask, devices: false) } label: { Text("OK").frame(maxWidth: .infinity) }
                        .buttonStyle(.bordered).controlSize(.large)
                } else {
                    Text("Give your new device “\(ask.device)” access to your conversations?")
                        .font(.headline).multilineTextAlignment(.center)
                    Text("It will read all your messages, including earlier ones.")
                        .font(.subheadline).multilineTextAlignment(.center)
                    Text("Signed in as \(model.myName) · \(Format.ago(ask.at))")
                        .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    if waiting {
                        // this device has no key itself yet (board messages/encryption-allow-waiting)
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text("Not allowed yet: waiting for your other device").font(.subheadline).foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .padding(.top, 6)
                        .accessibilityElement(children: .combine)
                    } else {
                        BusyButton { await answer(true) } label: { Text("Allow").frame(maxWidth: .infinity) }
                            .buttonStyle(.brand).controlSize(.large)
                            .padding(.top, 6)
                            .accessibilityIdentifier("allow-device")
                    }
                    BusyButton(role: .destructive) { await answer(false) } label: { Text("Not me").frame(maxWidth: .infinity) }
                        .buttonStyle(.bordered).controlSize(.large).tint(.red)
                        .accessibilityIdentifier("allow-not-me")
                    Text("Not me removes that device and signs it out.")
                        .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                }
            }
            .disabled(busy)
            .padding(20)
            .frame(maxWidth: 340)
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 24, style: .continuous))
            .padding(.horizontal, 28)
            .accessibilityAddTraits(.isModal)
        }
        .task {
            // screenshots: the card after Allow was refused
            if model.launch.screen == "encallowfull" { full = true }
            if model.launch.screen == "encallowwaiting" { waiting = true }
        }
    }

    private func answer(_ allow: Bool) async {
        busy = true
        failed = nil
        switch await model.answerAllow(ask, allow: allow) {
        case .done: break
        case .full: full = true
        case .waiting: waiting = true
        case .failed: failed = allow ? "Not done: the belfry did not confirm it. Try again." : "Not done: that device is still signed in. Try again."
        }
        busy = false
    }
}

/// Opened from the amber line: share this conversation's history with someone's new device.
/// A notice opens it, not a list row, so it is a sheet. Share history / Not now.
struct ShareHistorySheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let conv: String
    let notice: DeviceNotice
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        let who = model.firstName(notice.who)
        let group = MailThreads.peers(conv).count > 1
        // the kind of someone else's device is not always known: then just "device"
        let kind = notice.kind.map { $0 == .phone ? "phone" : $0 == .tablet ? "tablet" : "computer" } ?? "device"
        VStack(spacing: 12) {
            Image(systemName: notice.kind?.icon ?? "lock.open").font(.system(size: 30)).foregroundStyle(.secondary)
                .frame(width: 60, height: 60).background(Color.secondary.opacity(0.15), in: Circle())
                .padding(.top, 24)
                .accessibilityHidden(true)
            Text("Share this \(group ? "group" : "conversation")'s history with \(who)'s new device?")
                .font(.title3.weight(.bold)).multilineTextAlignment(.center)
            Text("\(who) started over on a new device and can't read your earlier messages. Only do this if you're sure it's \(who): ask in person or by phone if you're not.")
                .font(.subheadline).multilineTextAlignment(.center)
            Text("A new \(kind) · signed in \(SealedWords.dayWord(notice.at, now: Int.now)) \(Format.time(notice.at))")
                .font(.footnote).foregroundStyle(.secondary)
            Spacer(minLength: 8)
            if let error { Label(error, systemImage: "exclamationmark.circle").font(.footnote).foregroundStyle(.red) }
            BusyButton {
                busy = true
                error = await model.shareHistory(notice, in: conv)
                busy = false
                if error == nil { dismiss() }
            } label: { Text("Share history").frame(maxWidth: .infinity) }
                .buttonStyle(.brand).controlSize(.large)
                .accessibilityIdentifier("share-history")
            Button { dismiss() } label: { Text("Not now").frame(maxWidth: .infinity) }
                .buttonStyle(.bordered).controlSize(.large)
                .disabled(busy)
        }
        .padding(.horizontal, 20).padding(.bottom, 16)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .solidSheet()
        .interactiveDismissDisabled(busy)
    }
}

/// My sealed conversations were started fresh on another device while this one was in the head
/// (boards messages/encryption-fresh-elsewhere, -done; the attacker-after-the-e-mail-code case).
/// The alert card over any screen, like the Allow prompt; it comes back at every start until one
/// button is tapped.
struct FreshElsewherePrompt: View {
    @EnvironmentObject var model: AppModel
    @State private var busy = false
    @State private var failed = false
    @State private var how = false

    private var demoDone: Bool { model.launch.screen == "encelsewheredone" }

    var body: some View {
        ZStack {
            Color.black.opacity(0.4).ignoresSafeArea()
            VStack(spacing: 12) {
                if let names = model.sealed.signedOutOthers ?? (demoDone ? ["iPad"] : nil) {
                    done(names)
                } else {
                    ask(model.sealed.freshElsewhere ?? FreshElsewhere(device: "iPad", at: Int.now - 120))
                }
            }
            .padding(20)
            .frame(maxWidth: 340)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 26, style: .continuous))
            .padding(24)
        }
        .sheet(isPresented: $how) { NavigationStack { UnlockHowScreen().toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { how = false } } } } }
        .accessibilityAddTraits(.isModal)
    }

    @ViewBuilder private func ask(_ f: FreshElsewhere) -> some View {
        Image(systemName: "exclamationmark.lock.fill").font(.system(size: 30)).foregroundStyle(.orange)
            .frame(width: 60, height: 60).background(Color.orange.opacity(0.15), in: Circle())
            .accessibilityHidden(true)
        Text(f.device.map { "Sealed conversations were started fresh on \u{201C}\($0)\u{201D}" } ?? "Sealed conversations were started fresh on a new device")
            .font(.headline).multilineTextAlignment(.center)
        Text(FreshElsewherePrompt.when(f.at)).font(.subheadline).foregroundStyle(.secondary)
        Text("This device can't read new sealed messages until it's allowed again.").font(.subheadline).multilineTextAlignment(.center)
        Text("If this wasn't you, sign out every other device.").font(.subheadline.weight(.semibold)).multilineTextAlignment(.center)
        if failed { Text("Couldn't sign out every device. Try again.").font(.footnote).foregroundStyle(.red).multilineTextAlignment(.center) }
        BusyButton(role: .destructive) { await signOutOthers() } label: {
            Text("Sign out every other device").frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent).tint(.red).controlSize(.large)
        .accessibilityIdentifier("fresh-signout-others")
        Button { model.sealedEngine?.dismissForeignFresh(); model.refreshSealed() } label: {
            Text("It was me").frame(maxWidth: .infinity)
        }
        .buttonStyle(.bordered).controlSize(.large)
        .disabled(busy)
    }

    @ViewBuilder private func done(_ names: [String]) -> some View {
        Image(systemName: "checkmark.shield.fill").font(.system(size: 30)).foregroundStyle(.green)
            .frame(width: 60, height: 60).background(Color.green.opacity(0.15), in: Circle())
            .accessibilityHidden(true)
        Text("Every other device is signed out").font(.headline).multilineTextAlignment(.center)
        VStack(alignment: .leading, spacing: 8) {
            if !names.isEmpty { Text("\(ListFormatter.localizedString(byJoining: names)) can't open your account any more.") }
            Text("Someone may have signed in with a code sent to your e-mail: change that e-mail's password.")
            Text("To read sealed conversations here again, start fresh on this device.")
        }
        .font(.subheadline)
        .frame(maxWidth: .infinity, alignment: .leading)
        Button { how = true } label: { Text("No other device?").frame(maxWidth: .infinity) }
            .buttonStyle(.borderedProminent).controlSize(.large)
        Button { model.sealed.signedOutOthers = nil } label: { Text("Done").frame(maxWidth: .infinity) }
            .buttonStyle(.bordered).controlSize(.large)
    }

    /// Locks and shows progress; every session but this one is revoked, then this device asks
    /// to be allowed. Some failed: the red button comes back with the error line.
    private func signOutOthers() async {
        busy = true
        failed = false
        let names = model.isDemo ? ["iPad"] : await model.sealedEngine?.signOutEveryOtherDevice()
        busy = false
        if let names { model.sealed.signedOutOthers = names; model.refreshSealed() } else { failed = true }
    }

    private static let timeFmt: DateFormatter = {
        let f = DateFormatter(); f.timeStyle = .short; f.dateStyle = .none; return f
    }()
    private static let dayFmt: DateFormatter = {
        let f = DateFormatter(); f.setLocalizedDateFormatFromTemplate("d MMM"); return f
    }()

    /// "Today at 9:41 PM", "Yesterday at 9:41 PM", "21 Nov at 9:41 PM".
    static func when(_ at: Int) -> String {
        let d = Date(timeIntervalSince1970: TimeInterval(at))
        let cal = Calendar.current
        if cal.isDateInToday(d) { return "Today at " + timeFmt.string(from: d) }
        if cal.isDateInYesterday(d) { return "Yesterday at " + timeFmt.string(from: d) }
        return dayFmt.string(from: d) + " at " + timeFmt.string(from: d)
    }
}
