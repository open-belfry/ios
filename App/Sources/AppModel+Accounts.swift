import BelfryCore
import Foundation

// Several accounts on one device (SPEC 19.24). The list (no secrets) is in UserDefaults; each
// account's session is in the Keychain under its slot ("session" / "session@<slot>"), with its own
// SQLite file, drafts, settings and push key K. One account is live: switching stops the open
// session (relays, signer) and starts the other from its store. A device of an earlier version
// keeps its one session as the account in slot "": same Keychain item, same database file, same
// outbox; nothing is moved or signed again.

extension AppModel {
    static let accountsKey = "belfry-accounts"

    static func loadAccounts() -> AccountList? {
        guard let d = UserDefaults.standard.data(forKey: accountsKey) else { return nil }
        return try? JSONDecoder().decode(AccountList.self, from: d)
    }

    func saveAccounts() {
        if let d = try? JSONEncoder().encode(accounts) { UserDefaults.standard.set(d, forKey: AppModel.accountsKey) }
    }

    /// At launch: the open account's saved session (the list made from the one saved session of
    /// earlier versions when there is no list yet). An entry whose session can't be read is dropped.
    func restoreAccounts() -> StoredSession? {
        if let l = AppModel.loadAccounts() {
            accounts = l
        } else {
            let old = Keychain.load(slot: "")
            accounts = AccountList.migrated(existing: old.map { ($0.domain, $0.pubkey) })
            saveAccounts()
        }
        while let open = accounts.open ?? accounts.accounts.first {
            accounts.current = open.slot
            if let s = Keychain.load(slot: open.slot) {
                Keychain.slot = open.slot
                saveAccounts()
                return s
            }
            _ = accounts.remove(open.slot)
            saveAccounts()
        }
        return nil
    }

    /// A session that just signed in: its slot (its own when that identity is on the device, else
    /// a new one with an emptied store), saved there; it becomes the open account.
    /// NAMES: every name of its belfry (belfry.json `domains`). The same key in the same belfry
    /// under another name is the account that is here already: nothing is stored, that account is
    /// opened with "You're already signed in as …", and the answer is false (don't open S).
    @discardableResult func store(_ s: StoredSession, names: Set<String> = []) -> Bool {
        if let pk = s.pubkey, let e = accounts.have(pubkey: pk, domain: s.domain, names: names), e.domain != s.domain, Keychain.load(slot: e.slot) != nil {
            alreadyHere(e)
            return false
        }
        let got = accounts.adopt(domain: s.domain, pubkey: s.pubkey, names: names)
        if got.isNew {
            // with its write-ahead files (they hold what the main file does)
            let stale = AppModel.dbURL(s.domain, slot: got.slot)
            for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: stale.path + suffix) }
        }
        if !names.isEmpty { accounts.setNames(got.slot, names) }
        Keychain.slot = got.slot
        Keychain.save(s, slot: got.slot)
        saveAccounts()
        addingAccount = false
        return true
    }

    /// An account asked for again (the same person in the same belfry, under any of its names):
    /// no new session; the one that is here, with a line saying so.
    func alreadyHere(_ e: AccountEntry) {
        nativeFlow.cancel()
        pendingCode = nil
        loginLink = nil
        signInError = nil
        signInNote = nil
        addingAccount = false
        if e.slot != Keychain.slot || session == nil { switchAccount(e.slot) }
        let who = e.name.isEmpty ? e.address : e.name
        showToast(who.isEmpty ? "You’re already signed in" : "You’re already signed in as \(who)")
    }

    /// Accounts added twice before the names of a belfry were read (xavier@belfry.sh and
    /// xavier@openbelfry.org, 2026-12-03): one stays, the open one, once its session has shown it
    /// works (a signed call answered). The other's session is ended on the belfry (POST
    /// /me/sessions/revoke) and then its copy here is forgotten; while the belfry can't be told,
    /// it stays and this is tried again at the next start.
    func mergeDuplicateAccounts() async {
        guard !isDemo, session?.reading != true, let engine else { return }
        let slot = Keychain.slot
        let dups = accounts.duplicates(of: slot)
        guard !dups.isEmpty else { return }
        // the proof that the open session works, and what the belfry still holds
        guard let live = try? await api.sessions(), self.engine === engine, Keychain.slot == slot else { return }
        let mine = session?.bunkerURL.flatMap { BunkerURL($0)?.remotePubkey }
        for d in dups {
            guard let other = Keychain.load(slot: d.slot) else { forgetAccount(d, domain: d.domain); continue }
            if let pk = other.bunkerURL.flatMap({ BunkerURL($0)?.remotePubkey }), pk != mine, live.contains(where: { $0.bunkerPubkey == pk }) {
                guard (try? await api.revokeSession(pk)) != nil, self.engine === engine, Keychain.slot == slot else { continue }
            }
            forgetAccount(d, domain: other.domain)
        }
        // the belfry keeps one push row per identity: the one left registers its own key again
        if accounts.duplicates(of: slot).count < dups.count, let hex = UserDefaults.standard.string(forKey: "belfry-push-token"), let token = Data(hex: hex) {
            UserDefaults.standard.removeObject(forKey: AccountList.defaultsKey("belfry-push-token-registered", slot: slot))
            await didRegister(token: token)
        }
    }

    /// Forgets an account that is NOT the open one: its session, its store, its settings, its keys.
    private func forgetAccount(_ e: AccountEntry, domain: String) {
        guard e.slot != Keychain.slot else { return }
        let dbFile = AppModel.dbURL(domain, slot: e.slot)
        for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: dbFile.path + suffix) }
        UserDefaults.standard.removeObject(forKey: AccountList.defaultsKey("belfry-mentions-seen", slot: e.slot))
        Keychain.clear(slot: e.slot)
        KeychainSecret(slot: e.slot).delete()
        PushKeyStore.clear(group: keychainGroup, slot: e.slot)
        UserDefaults.standard.removeObject(forKey: AccountList.defaultsKey("belfry-push-token-registered", slot: e.slot))
        accounts.drop(e.slot)
        saveAccounts()
    }

    /// The open account learnt its key (sessions stored before the signer said it).
    func accountKnown(_ pubkey: String) {
        guard !isDemo, accounts.open?.pubkey != pubkey else { return }
        accounts.setPubkey(pubkey, slot: Keychain.slot)
        saveAccounts()
    }

    /// "Steward", "Gardener", "Member": my role's name here; nil while the roles are not loaded
    /// (the saved one stays).
    var myRoleName: String? {
        if let l = roles.label(of: me) { return l }
        guard !roles.members.isEmpty else { return nil }
        return roles.role(Role.member)?.label ?? "Member"
    }

    /// What the switcher shows of the open account.
    func describeAccount() {
        guard !isDemo, accounts.open != nil else { return }
        let before = accounts
        accounts.describe(Keychain.slot, name: realName(me), address: myAddress ?? "", community: config.name,
                          picture: profiles[me]?.picture ?? "", guest: derive.amGuest || guestReading, role: myRoleName)
        accounts.setNames(Keychain.slot, config.ownDomains)
        if accounts != before { saveAccounts() }
    }

    /// Opens another account on this device.
    func switchAccount(_ slot: String) {
        guard slot != Keychain.slot || session == nil, let s = Keychain.load(slot: slot) else { return }
        closeLive()
        accounts.current = slot
        Keychain.slot = slot
        saveAccounts()
        // every switch lands on that belfry's Today (canvas Home, switch-3), not the screen that was open
        tab = .home
        open(s)
    }

    /// Stops the open session without forgetting it (switching, adding an account).
    func closeLive() {
        // flush read state into SQLite outbox BEFORE stopping the engine/signer
        readSync?.flush()
        engine?.stop()
        if let b = engine?.signer as? BunkerSigner { b.disconnect() }
        resetLive()
    }

    /// The UserDefaults key of a per-account setting.
    static func perAccount(_ base: String) -> String { AccountList.defaultsKey(base, slot: Keychain.slot) }
}
