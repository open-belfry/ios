import BelfryCore
import Foundation

// Mail client access (IMAP + SMTP), SPEC 19.78; server docs/imap.md; Home canvas boards
// home/mail-client-*. Members only, and only when belfry.json has `imap`.
//
// The status (names, dates, folders, where to connect) is kept for the next opening (kv
// `imap-status`). An app password is NEVER kept: the calls that make one return it to the screen
// that shows it, which holds it in its own @State while it is up. The `unlock` password goes
// straight into the signed request (not the outbox: these calls need their answer, and the
// outbox is stored). The demo never calls the network.

extension AppModel {
    static let mailClientKey = "imap-status"

    /// The Mail client row (Me › Apps) and the passwords in Devices: the belfry has it on, and I
    /// am a member here (no row for a guest, an agent, guest mode or the reader).
    var mailClientShown: Bool {
        config.imap != nil && !me.isEmpty && !guestReading && !derive.amGuest && !derive.isAgent(me)
            && derive.ctx.kinds[me] != "guest" && derive.ctx.kinds[me] != "agent"
            && !(engine?.guestMode.reading ?? false) && session?.reading != true
    }

    /// What the screens draw: the last answer, else "off" with my address.
    var mailClientNow: MailClientStatus {
        if let s = mailClient { return s }
        var s = MailClientStatus.off
        s.address = myAddress ?? ""
        return s
    }

    /// Where a mail app connects: the API's answer, else belfry.json's block.
    var mailClientServer: MailClientServer? {
        if let s = mailClientNow.server { return s }
        return config.imap.map { MailClientServer.from(config: $0, username: mailClientNow.address.isEmpty ? (myAddress ?? "") : mailClientNow.address) }
    }

    /// A folder's group, by its address (`garden@domain` → "Garden"); nil = not known here.
    func mailFolderName(_ address: String) -> String? {
        let a = address.lowercased()
        if isDemo, let n = AppModel.demoFolderNames[a] { return n }
        let g = derive.allGroups().first { config.shownAddress(derive.channelAddress($0.id)) == a || derive.channelAddress($0.id).lowercased() == a }
        return g.flatMap { $0.named ? $0.name : nil }
    }

    private func keepMailClient(_ s: MailClientStatus) {
        if mailClient != s { mailClient = s }
        if !isDemo { engine?.db.set(AppModel.mailClientKey, s) }
    }

    /// Read again when the screen opens (silent: what was shown stays when it fails).
    @MainActor func refreshMailClient() async {
        if isDemo {
            if mailClient == nil { mailClient = demoMailClient() }
            return
        }
        guard mailClientShown, let s = try? await api.imapStatus() else { return }
        var kept = s
        // the day it was turned on, as this device first saw it
        if s.on, let old = mailClient, old.on, let since = old.since { kept.since = min(since, s.since ?? since) }
        keepMailClient(kept)
    }

    /// Turn on with the first password (`on`) or make one more (`create` with UNLOCK). Returns the
    /// password to show once, or the error's fixed sentence.
    @MainActor func makeMailPassword(name: String, unlock: String?) async -> Result<MailClientMade, ApiError> {
        guard let n = MailClientWords.cleanName(name) else { return .failure(ApiError("invalid", 422, MailClientWords.errors["invalid"]!)) }
        if isDemo {
            try? await Task.sleep(nanoseconds: 900_000_000)
            var s = mailClientNow
            if !s.on { s.on = true; s.since = Int.now; s.folders = AppModel.demoFolders; s.server = mailClientServer }
            s.passwords.append(MailClientPassword(id: "demo\(s.passwords.count)", name: n, created: Int.now, lastUsed: nil))
            mailClient = s
            return .success(MailClientMade(password: AppModel.demoPassword, name: n, server: s.server))
        }
        do {
            let made: MailClientMade
            if let unlock, mailClientNow.on { made = try await api.imapCreate(name: n, unlock: unlock) }
            else { made = try await api.imapOn(name: n) }
            await refreshMailClient()
            return .success(made)
        } catch let e as ApiError {
            // already on (another device turned it on): the list is read again, the screen asks for an unlock
            if e.code == "already_on" || e.code == "not_on" { await refreshMailClient() }
            return .failure(e)
        } catch {
            return .failure(ApiError("network", 0, BelfryAPI.network))
        }
    }

    /// Turn off: the mailbox is deleted on the belfry. Nil = done, else the fixed sentence.
    @MainActor func turnOffMailClient() async -> String? {
        if isDemo {
            try? await Task.sleep(nanoseconds: 700_000_000)
            var s = mailClientNow
            s.on = false; s.passwords = []; s.folders = []; s.since = nil
            mailClient = s
            return nil
        }
        do {
            try await api.imapOff()
            var s = mailClientNow
            s.on = false; s.passwords = []; s.folders = []; s.since = nil
            keepMailClient(s)
            await refreshMailClient()
            return nil
        } catch {
            if (error as? ApiError)?.code == "not_on" { await refreshMailClient(); return nil }
            return (error as? ApiError)?.message ?? BelfryAPI.generic
        }
    }

    /// The alert's Remove on a password (boards -remove, -remove-last). `MailClientWords.lastPassword`
    /// = the belfry refused: it is the last one.
    @MainActor func removeMailPassword(_ p: MailClientPassword) async -> String? {
        if isDemo {
            try? await Task.sleep(nanoseconds: 500_000_000)
            var s = mailClientNow
            if s.passwords.count <= 1 { return MailClientWords.lastPassword }
            s.passwords.removeAll { $0.id == p.id }
            mailClient = s
            return nil
        }
        do {
            try await api.imapDelete(id: p.id)
            var s = mailClientNow
            s.passwords.removeAll { $0.id == p.id }
            keepMailClient(s)
            return nil
        } catch {
            if (error as? ApiError)?.code == "unknown_password" { await refreshMailClient(); return nil }
            if (error as? ApiError)?.code == "last_password" { await refreshMailClient(); return MailClientWords.lastPassword }
            return (error as? ApiError)?.message ?? BelfryAPI.generic
        }
    }

    // ---- demo (boards home/mail-client-*) ----

    static let demoPassword = "k7fzq-2mr8v-tdhw3-cn4px"
    static let demoFolders = ["kitchen@demo.belfry.sh", "garden@demo.belfry.sh"]
    static let demoFolderNames = ["kitchen@demo.belfry.sh": "Kitchen crew", "garden@demo.belfry.sh": "Garden"]

    /// Off for the screens that start from off; on with two passwords otherwise (setup too: it sits
    /// on Mail client as it is once a password was made).
    func demoMailClient() -> MailClientStatus {
        let screen = launch.screen ?? ""
        let address = myAddress ?? "sam@demo.belfry.sh"
        let server = MailClientServer.from(config: config.imap ?? MailClientConfig(host: "demo.belfry.sh"), username: address)
        if ["mailclientaccount", "mailclientoff", "mailclientname", "mailclientpassword", "mailclientcopied"].contains(screen) {
            return MailClientStatus(available: true, on: false, address: address, server: server, passwords: [], folders: [])
        }
        let now = Int.now
        let since = Calendar.current.startOfDay(for: Date()).timeIntervalSince1970
        var passwords = [MailClientPassword(id: "demo0", name: "Thunderbird on laptop", created: Int(since), lastUsed: now - 300),
                         MailClientPassword(id: "demo1", name: "iPhone Mail", created: Int(since), lastUsed: now - 86400)]
        // board -remove-last: one password left
        if screen == "mailclientremovelast" { passwords.removeLast() }
        return MailClientStatus(available: true, on: true, address: address, server: server,
                                passwords: passwords,
                                folders: AppModel.demoFolders, since: Int(since))
    }
}
