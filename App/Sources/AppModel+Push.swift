import BelfryCore
import Foundation
import SwiftUI
import UIKit
import UserNotifications

// Push notifications (collective-belfry docs/push.md): ask at a moment that explains it (never at
// launch), register on every start once allowed (a fresh device key K per belfry, shared with the
// Notification Service Extension through the keychain group), remove on sign-out before the
// session is revoked, settings (four switches + a level per channel), a tap opens the channel at
// the message after checking the address is chat.<domain> of this belfry.

enum PushState: Equatable { case unknown, notAsked, on, denied }

final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    @MainActor static weak var model: AppModel?
    @MainActor static var pendingTap: [AnyHashable: Any]?

    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        return true
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        Task { @MainActor in await AppDelegate.model?.didRegister(token: deviceToken) }
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {}

    /// In the foreground: nothing for this phone's own DM echo, for a DM while a conversation is
    /// open, or for the channel on screen — only when the notification belongs to the active server/account.
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        let info = notification.request.content.userInfo
        let type = info["type"] as? String ?? ""
        let channel = info["channel"] as? String
        let notifSlot = info["account"] as? String
        let notifDomain = (info["domain"] as? String)?.lowercased()
        let quiet: Bool = await MainActor.run {
            let m = AppDelegate.model
            let sameAccount = (notifSlot == nil || notifSlot == Keychain.slot) && (notifDomain == nil || notifDomain == m?.config.domain.lowercased())
            guard sameAccount else { return false }
            if Push.isOwnEcho(type: type, lastSent: Push.lastSent, now: .now) { return true }
            if type == "dm" && (m?.visibleConversation != nil || m?.messagesOpen == true) { return true }
            if let channel, channel == m?.visibleChannel { return true }
            return false
        }
        return quiet ? [] : [.banner, .list, .sound]
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let info = response.notification.request.content.userInfo
        await MainActor.run {
            if let m = AppDelegate.model { m.openPush(info) } else { AppDelegate.pendingTap = info }
        }
    }
}

extension AppModel {
    var keychainGroup: String? {
        (Bundle.main.object(forInfoDictionaryKey: "BelfryKeychainGroup") as? String).flatMap { $0.isEmpty ? nil : $0 }
    }

    /// At start (and when the app comes back): what the system says, and register when allowed.
    func checkPush() async {
        let s = await UNUserNotificationCenter.current().notificationSettings()
        switch s.authorizationStatus {
        case .authorized, .provisional, .ephemeral:
            pushState = .on
            if !isDemo { UIApplication.shared.registerForRemoteNotifications() }
        case .denied: pushState = .denied
        case .notDetermined: pushState = .notAsked
        @unknown default: pushState = .unknown
        }
    }

    /// "Turn on notifications": the system question, then registration.
    func turnOnPush() async {
        UserDefaults.standard.set(true, forKey: "belfry-push-asked")
        let ok = (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])) ?? false
        if ok { pushState = .on; if !isDemo { UIApplication.shared.registerForRemoteNotifications() } } else { await checkPush() }
    }

    /// Whether to offer notifications in a channel (once, until answered or dismissed).
    var offerPush: Bool { !guestReading && pushState == .notAsked && !UserDefaults.standard.bool(forKey: "belfry-push-asked") }

    func dismissPushOffer() {
        UserDefaults.standard.set(true, forKey: "belfry-push-asked")
        objectWillChange.send()
    }

    /// APNs gave a token: register it with K (a new K when this belfry has none yet), and if the
    /// token rotated, also refresh registration for any other signed-in servers on this phone.
    func didRegister(token: Data) async {
        guard phase == .ready, !isDemo, engine != nil, !guestReading else { return } // guest mode: registered after joining
        let domain = config.domain
        // each account has its own K (SPEC 19.24); the same APNs token is registered by each
        let slot = Keychain.slot
        var key = PushKeyStore.load(group: keychainGroup, slot: slot).flatMap { $0.domain.lowercased() == domain.lowercased() ? $0.key : nil }
        if key == nil {
            let k = Push.newKey()
            PushKeyStore.save(domain: domain, key: k, group: keychainGroup, slot: slot)
            key = k
        }
        let hex = token.hex
        UserDefaults.standard.set(hex, forKey: "belfry-push-token")
        #if DEBUG
        let sandbox = true
        #else
        let sandbox = false
        #endif
        let modelName = UIDevice.current.model
        if (try? await api.addPushDevice(token: token, sandbox: sandbox, key: key!, name: modelName)) != nil {
            UserDefaults.standard.set(hex, forKey: AccountList.defaultsKey("belfry-push-token-registered", slot: slot))
        }
        // refresh other signed-in accounts whose registered token is out of date (e.g. after APNs rotation)
        let others = accounts.accounts.filter { $0.slot != slot && $0.closed == nil }
        let group = keychainGroup
        for entry in others {
            let regKey = AccountList.defaultsKey("belfry-push-token-registered", slot: entry.slot)
            if UserDefaults.standard.string(forKey: regKey) == hex { continue }
            guard let s = Keychain.load(slot: entry.slot), !s.demo, s.reading != true,
                  let b = s.bunkerURL.flatMap(BunkerURL.init), let secret = Data(hex: s.clientSecret) else { continue }
            let dbURL = AppModel.dbURL(s.domain, slot: entry.slot)
            Task.detached {
                let cfg = (try? Database(path: dbURL.path))?.get("config", as: BelfryConfig.self) ?? .defaults(domain: s.domain)
                guard let bs = try? BunkerSigner(bunker: b, clientSecret: secret, pubkey: s.pubkey) else { return }
                defer { bs.disconnect() }
                var otherKey = PushKeyStore.load(group: group, slot: entry.slot).flatMap { $0.domain.lowercased() == s.domain.lowercased() ? $0.key : nil }
                if otherKey == nil {
                    let k = Push.newKey()
                    PushKeyStore.save(domain: s.domain, key: k, group: group, slot: entry.slot)
                    otherKey = k
                }
                let otherApi = BelfryAPI(config: cfg, signer: bs)
                if (try? await otherApi.addPushDevice(token: token, sandbox: sandbox, key: otherKey!, name: modelName)) != nil {
                    UserDefaults.standard.set(hex, forKey: regKey)
                }
            }
        }
    }

    /// Sign-out: this device leaves the belfry's push list (before the session is revoked).
    func removePushDevice() async {
        let slot = Keychain.slot
        let last = accounts.accounts.filter { $0.slot != slot }.isEmpty
        defer {
            PushKeyStore.clear(group: keychainGroup, slot: slot)
            UserDefaults.standard.removeObject(forKey: AccountList.defaultsKey("belfry-push-token-registered", slot: slot))
            // the token itself goes with the last account
            if last { UserDefaults.standard.removeObject(forKey: "belfry-push-token") }
        }
        guard !isDemo, !guestReading, let hex = UserDefaults.standard.string(forKey: "belfry-push-token"), let token = Data(hex: hex) else { return }
        try? await api.removePushDevice(token: token)
    }

    /// A tap on a notification: switches to the right server/account first, then routes to the
    /// channel/message/thread or DM conversation. Falls back to decrypting `b` directly if the
    /// Notification Service Extension did not run.
    func openPush(_ info: [AnyHashable: Any]) {
        var slot = info["account"] as? String
        var domain = info["domain"] as? String
        var url = info["url"] as? String
        var from = info["from"] as? String
        if domain == nil, let b = info["b"] as? String,
           let hit = Push.openAny(b, keys: PushKeyStore.loadAll(group: keychainGroup)) {
            slot = hit.slot
            domain = hit.content.domain
            url = hit.content.url
            from = hit.content.from
        }
        // find the target account by slot, or by domain if slot wasn't present
        let targetSlot = slot.flatMap { accounts.entry($0)?.slot }
            ?? domain.flatMap { d in accounts.accounts.first { $0.domain.lowercased() == d.lowercased() }?.slot }
        if let targetSlot, accounts.entry(targetSlot)?.closed != nil { return } // signed out elsewhere: it says nothing
        if let targetSlot, targetSlot != Keychain.slot {
            switchAccount(targetSlot)
        }
        guard phase == .ready, let domain, domain.lowercased() == config.domain.lowercased() else { return }
        switch Push.route(url, domain: config.domain) {
        case .channel(let id, let message): pushOpen = PushOpen(channel: id, message: message)
        case .thread(let id, let root): pushOpen = PushOpen(channel: id, message: nil, thread: root)
        case .todo(let id, let task): openTodo = TodoKey(group: id, task: task)
        // cohost_invite / event_invite (push.md §4): the event's screen, where its co-host banner is
        case .event(let link): openEvent = link
        case .messages: pushOpen = PushOpen(channel: nil, message: nil, dmFrom: from.flatMap { isHex64($0) ? $0 : nil })
        case .home: break
        }
    }

    // ---- settings -------------------------------------------------------------------------------

    var cachedNotificationSettings: NotificationSettings? {
        if isDemo { return demoNotifications }
        return engine?.db.get("notification-settings", as: NotificationSettings.self)
    }

    /// The channel's stored level as this phone knows it now (nil: never read).
    func notifyLevel(_ id: String) -> String? { (liveNotifications ?? cachedNotificationSettings)?.level(id) }

    /// Shows LEVEL for the channel at once (the sheet's tap, before the belfry answered; put back if it says no).
    func showNotifyLevel(_ id: String, _ level: String) {
        var s = liveNotifications ?? cachedNotificationSettings ?? NotificationSettings()
        s.channels[id] = level
        liveNotifications = s
    }

    func loadNotificationSettings() async -> Result<NotificationSettings, ApiError> {
        if isDemo { return .success(demoNotifications) }
        let e = engine
        do {
            let s = try await api.notificationSettings()
            if self.engine === e { e?.db.set("notification-settings", s); liveNotifications = s }
            return .success(s)
        }
        catch let err as ApiError { return .failure(err) } catch { return .failure(ApiError("network", 0, BelfryAPI.network)) }
    }

    func setNotificationSettings(_ set: [String: Any]) async -> Result<NotificationSettings, ApiError> {
        if isDemo {
            var s = demoNotifications
            for (k, v) in set {
                switch k {
                case "dms": s.dms = v as? Bool ?? s.dms
                case "mentions": s.mentions = v as? Bool ?? s.mentions
                case "announcements": s.announcements = v as? Bool ?? s.announcements
                case "pins": s.pins = v as? Bool ?? s.pins
                case "channels": for (g, l) in v as? [String: String] ?? [:] { s.channels[g] = l }
                default: break
                }
            }
            demoNotifications = s
            liveNotifications = s
            return .success(s)
        }
        let e = engine
        do {
            let s = try await api.notificationSettings(set: set)
            if self.engine === e { e?.db.set("notification-settings", s); liveNotifications = s }
            return .success(s)
        }
        catch let err as ApiError { return .failure(err) } catch { return .failure(ApiError("network", 0, BelfryAPI.network)) }
    }

    func pushDevices() async -> [PushDevice] {
        if isDemo { return [] }
        return (try? await api.pushDevices()) ?? []
    }
}

struct PushOpen: Equatable { let channel: String?; let message: String?; var thread: String? = nil; var dmFrom: String? = nil }

/// "Get notified": shown once in a channel, until answered.
struct PushOffer: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "bell.badge").foregroundStyle(Color.brand)
            Text("Get notified of mentions, replies and messages.").font(.footnote)
            Spacer(minLength: 4)
            BusyButton("Turn on") { await model.turnOnPush() }.buttonStyle(.brand).controlSize(.small)
            Button { model.dismissPushOffer() } label: { Image(systemName: "xmark").font(.footnote.weight(.semibold)).foregroundStyle(.secondary) }
                .buttonStyle(.borderless).accessibilityLabel("Not now")
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        // opaque: as glass over the feed, the card under it showed through as garbled text
        .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(Color.secondary.opacity(0.2), lineWidth: 0.5))
        .padding(.horizontal, 12).padding(.vertical, 4)
    }
}

/// Me → Notifications: the system permission, the four switches, a level per channel, devices.
struct NotificationsView: View {
    @EnvironmentObject var model: AppModel
    @State private var settings: NotificationSettings?
    @State private var devices = [PushDevice]()
    @State private var error: String?
    @State private var busy = false

    var body: some View {
        List {
            Section {
                switch model.pushState {
                case .on: Label("Notifications are on for this phone", systemImage: "bell.fill")
                case .denied:
                    Label("Notifications are off in the phone's settings", systemImage: "bell.slash")
                    Button("Open Settings") { if let u = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(u) } }
                default:
                    Text("Get a notification when someone mentions you, replies to you, writes to you, or an admin announces or pins something.").font(.footnote)
                    BusyButton("Turn on notifications") { await model.turnOnPush() }.buttonStyle(.brand)
                }
            }
            if let s = settings {
                Section("Notify me of") {
                    toggle("Direct messages and e-mails", s.dms) { ["dms": $0] }
                    toggle("Mentions and replies", s.mentions) { ["mentions": $0] }
                    toggle("Announcements", s.announcements) { ["announcements": $0] }
                    toggle("Pinned messages", s.pins) { ["pins": $0] }
                }
                Section {
                    ForEach(model.groups.filter { $0.members.contains(model.me) || $0.admins.contains(model.me) || ($0.type == .channel && model.derive.inChannel($0, model.me)) }) { g in
                        Picker(selection: Binding(get: { s.level(g.id) }, set: { l in set(["channels": [g.id: l]]) })) {
                            ForEach(NotificationSettings.levels, id: \.id) { Text($0.label).tag($0.id) }
                        } label: { HStack(spacing: 8) { ChannelGlyph(group: g, size: 18); GroupTitle(group: g, id: g.id) } }
                    }
                } header: { Text("Channels") } footer: { Text("Default: mentions, replies, announcements and pins. All: every message too.") }
            } else if error == nil {
                Section { ProgressView() }
            }
            if !devices.isEmpty {
                Section("Phones that get notifications") {
                    ForEach(devices) { d in LabeledContent(d.name.isEmpty ? d.app : d.name, value: String(d.since.prefix(10))) }
                }
            }
            if let error { Section { Label(error, systemImage: "exclamationmark.circle").foregroundStyle(.red) } }
        }
        .navigationTitle("Notifications")
        .disabled(busy)
        .task {
            if settings == nil { settings = model.cachedNotificationSettings }
            await model.checkPush()
            switch await model.loadNotificationSettings() {
            case .success(let s): settings = s
            case .failure(let e): if settings == nil { error = e.message }
            }
            devices = await model.pushDevices()
        }
    }

    func toggle(_ title: String, _ on: Bool, _ body: @escaping (Bool) -> [String: Any]) -> some View {
        Toggle(title, isOn: Binding(get: { on }, set: { set(body($0)) })).tint(Theme.toggle)
    }

    func set(_ change: [String: Any]) {
        guard !busy else { return }
        busy = true
        error = nil
        Task {
            switch await model.setNotificationSettings(change) {
            case .success(let s): settings = s
            case .failure(let e): error = e.message
            }
            busy = false
        }
    }
}

/// A channel's push level, next to its e-mail follow in the bell section.
struct PushLevelPicker: View {
    @EnvironmentObject var model: AppModel
    let id: String
    @State private var level: String?
    @State private var busy = false
    @State private var error: String?
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Picker(selection: Binding(get: { level ?? "default" }, set: { set($0) })) {
                ForEach(NotificationSettings.levels, id: \.id) { Text($0.label).tag($0.id) }
            } label: {
                HStack { Label("Notifications on this phone", systemImage: "app.badge"); if busy { ProgressView().controlSize(.small) } }
            }
            .disabled(busy || level == nil)
            if let error { Text(error).font(.caption).foregroundStyle(.red) }
        }
        .task {
            if level == nil, let cached = model.cachedNotificationSettings { level = cached.level(id) }
            if case .success(let s) = await model.loadNotificationSettings() { level = s.level(id) }
        }
    }
    func set(_ l: String) {
        guard !busy else { return }
        busy = true
        Task {
            switch await model.setNotificationSettings(["channels": [id: l]]) {
            case .success(let s): level = s.level(id)
            case .failure(let e): error = e.message
            }
            busy = false
        }
    }
}
