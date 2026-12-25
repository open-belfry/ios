import BelfryCore
import SwiftUI

// One device row for every list of my devices (UI-67, open-belfry/server f2865df; Encrypted canvas
// v42–v43: encrypted/devices, devices-agent, who-can-read, group-who, notes-self-who, who-agent).
// Xavier, 30 Nov: "reuse the same code for consistency so that it's also fixed everywhere at once".
// One name rule (DeviceNames), one data source (my sessions, `model.mySessions`), one row: icon,
// name, "This device" / "Your agent", one line of last seen, a red trash on every device but this
// one with the existing confirmation. No "Remove" word, no swipe, no chevron, nothing behind a tap.

struct DeviceRowView: View {
    let row: DeviceRow
    var busy = false
    var remove: (() -> Void)? = nil

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: DeviceRowView.icon(row.kind)).font(.title3).foregroundStyle(.secondary).frame(width: 28)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    Text(row.name).font(.body).lineLimit(1)
                    if row.this {
                        Text("This device").font(.caption).foregroundStyle(.secondary)
                            .padding(.horizontal, 7).padding(.vertical, 2)
                            .background(Color.secondary.opacity(0.15), in: Capsule())
                    }
                }
                Text(row.line).font(.footnote).foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            if busy {
                ProgressView()
            } else if row.removable, let remove {
                Button(role: .destructive, action: remove) {
                    Image(systemName: "trash").foregroundStyle(.red).frame(minWidth: 32, minHeight: 32)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Remove \(row.name)")
                .accessibilityIdentifier("device-remove")
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("device-row")
    }

    static func icon(_ k: DeviceRow.Kind) -> String {
        switch k {
        case .phone: return "iphone"
        case .tablet: return "ipad"
        case .computer: return "laptopcomputer"
        case .agent: return "sparkles"
        }
    }
}

/// The rows of a list of my devices, with the trash's confirmation and its progress: what Me ›
/// Devices and Who can read this both show.
struct MyDeviceRows: View {
    @EnvironmentObject var model: AppModel
    let rows: [DeviceRow]
    /// A device that is itself locked removes nobody.
    var canRemove = true
    @State private var asking: DeviceRow?
    @State private var removing: String?
    @State private var error: String?

    var body: some View {
        Group {
            if let error { Label(error, systemImage: "exclamationmark.circle").foregroundStyle(.red) }
            ForEach(rows) { r in
                DeviceRowView(row: r, busy: removing == r.id, remove: canRemove && removing == nil ? { asking = r } : nil)
            }
        }
        .alert("Remove \(asking?.name ?? "this device")?", isPresented: Binding(get: { asking != nil }, set: { if !$0 { asking = nil } }), presenting: asking) { r in
            Button("Remove", role: .destructive) { remove(r) }
            Button("Cancel", role: .cancel) {}
        } message: { r in
            Text(r.agent ? "It stops reading your encrypted messages. What it already read stays with it."
                 : "It will be signed out and stop reading new messages, in all your conversations. What it already shows stays on it.")
        }
        .task {
            // screenshots: the question about another device
            if model.launch.screen == "encremove" {
                try? await Task.sleep(nanoseconds: 1_200_000_000) // after the push: an alert asked during it is dropped
                asking = rows.first { $0.removable }
            }
        }
    }

    /// The row goes when the server's list no longer has it (the sessions are read again).
    private func remove(_ r: DeviceRow) {
        guard removing == nil else { return }
        removing = r.id
        Task {
            error = await model.removeDevice(r)
            removing = nil
        }
    }
}

extension AppModel {
    /// This phone's model ("iPhone 15 Pro"), never its own name (which often holds a person's name).
    static var deviceModel: String {
        if let sim = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"], !sim.isEmpty { return DeviceModel.name(identifier: sim) }
        var u = utsname()
        uname(&u)
        let id = withUnsafeBytes(of: &u.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        return DeviceModel.name(identifier: id)
    }

    /// ENC-17: this session named by the phone's model, once per start when the name the belfry
    /// was last given differs (kv `session-device`). Silent on failure; never the device's own name.
    func nameThisSession() async {
        guard !isDemo, let s = session, !s.demo, let pk = s.pubkey, let db = engine?.db else { return }
        let model = AppModel.deviceModel
        guard db.get("session-device", as: String.self) != model else { return }
        if await api.nameSession(device: model, account: pk, clientSecretHex: s.clientSecret) { db.set("session-device", model) }
    }

    /// My agents that read my encrypted messages (format 3 readers), by name.
    var readerAgents: [(key: String, name: String, since: Int?)] {
        guard sealed.format3, let enc = encEngine else { return isDemo && sealed.format3 ? demoReaders : [] }
        let mine = enc.devicesOf(me)
        return (mine?.readers ?? []).map { (key: $0, name: name($0), since: mine?.since[$0]) }
    }
    private var demoReaders: [(key: String, name: String, since: Int?)] {
        guard launch.screen == "e3whoagent" || launch.screen == "devicesagent" else { return [] }
        return [(key: Demo.signer("helper").pubkey, name: name(Demo.signer("helper").pubkey), since: Int.now - 59 * 86400)]
    }

    /// Me › Devices: every session of mine.
    var deviceRows: [DeviceRow] {
        DeviceRows.forSessions(mySessions ?? [], websites: myWebsites, mySession: mySessionKey, agents: readerAgents, now: Int.now)
    }

    /// Who can read this: the devices of my encryption list, by their sessions.
    var whoRows: [DeviceRow] {
        let mine = sealed.myDevices
        return DeviceRows.forList(devices: mine.map(\.id), thisDevice: mine.first(where: \.this)?.id ?? "", thisName: AppModel.deviceModel,
                                  sessions: mySessions ?? [], websites: myWebsites, mySession: mySessionKey, agents: readerAgents, now: Int.now)
    }

    /// My sessions read again (the one source of both lists), kept for the next launch. Only the
    /// lists' own refresh writes `mySessions`: sessions() is called from the encryption upkeep too,
    /// and publishing there redrew the whole app on every call (the demo's times change each
    /// second: a loop that kept the feed re-rendering and its menus from opening, run 46355657063).
    @MainActor func loadSessions() async {
        guard case .success(let l) = await sessions() else { return }
        setMySessions(l)
        guard !isDemo, myWebsites != websitesRead else { return }
        myWebsites = websitesRead
        engine?.db.set("my-websites", myWebsites)
    }

    func setMySessions(_ l: [SessionInfo]) {
        if mySessions != l { mySessions = l }
        if !isDemo { engine?.db.set("my-sessions", l) }
    }

    /// The trash: an agent stops reading, a device's session ends; then the list is read again.
    func removeDevice(_ r: DeviceRow) async -> String? {
        if r.agent {
            if isDemo { try? await Task.sleep(nanoseconds: 500_000_000); return nil }
            do { _ = try await api.setAgentReads(r.id, reads: false) } catch { return "It could not be removed. Try again." }
            refreshSealed()
            return nil
        }
        if r.website {
            if isDemo { try? await Task.sleep(nanoseconds: 500_000_000); myWebsites.removeAll { $0.id == r.id }; return nil }
            do { try await api.revokeWebsite(r.id) } catch { return "It could not be removed. Try again." }
            await loadSessions()
            refreshSealed()
            return nil
        }
        guard let s = r.session else { return "It could not be removed. Try again." }
        if let e = await endSession(s) { return e }
        await loadSessions()
        refreshSealed()
        return nil
    }
}
