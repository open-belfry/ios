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
        defer { loadOthers() }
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
        finishClosing()
        tidyPlaces()
        // one signed out elsewhere was on screen: again, nothing else is opened over it
        if let id = closedShown, closedPlaces.contains(where: { $0.id == id }) { return nil }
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
        closedShown = closedPlaces.first?.id
        return nil
    }

    /// A session that just signed in: its slot (its own when that identity is on the device, else
    /// a new one with an emptied store), saved there; it becomes the open account.
    /// NAMES: every name of its belfry (belfry.json `domains`). The same key in the same belfry
    /// under another name is the account that is here already: nothing is stored, that account is
    /// opened with "You're already signed in as …", and the answer is false (don't open S).
    @discardableResult func store(_ s: StoredSession, names: Set<String> = []) -> Bool {
        if let pk = s.pubkey, let e = accounts.have(pubkey: pk, domain: s.domain, names: names), e.domain != s.domain, Keychain.load(slot: e.slot) != nil {
            straySession = s.bunkerURL.flatMap { BunkerURL($0)?.remotePubkey }
            alreadyHere(e)
            Task { await revokeStraySession() }
            return false
        }
        let got = accounts.adopt(domain: s.domain, pubkey: s.pubkey, names: names)
        if got.isNew {
            // whatever another account left under this slot, or an answer wrote after it had gone
            AppModel.emptyPlace(got.slot)
        }
        // signed out elsewhere and back: what it kept, in its new place
        let back = got.isNew ? closedPlaces.first { $0.opens(for: s.pubkey, domain: s.domain, names: names) } : nil
        if let back { bringBack(back, slot: got.slot, domain: s.domain) }
        closedShown = nil
        closedLogin = false
        if !names.isEmpty { accounts.setNames(got.slot, names) }
        Keychain.slot = got.slot
        Keychain.save(s, slot: got.slot)
        saveAccounts()
        if let back { dropClosed(back) }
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
    /// xavier@openbelfry.org, 2026-12-03) become one (SPEC 19.71; the web and Android do the same):
    /// - the OLDEST stays (the first in the list: the most history, its format-3 keys), provided
    ///   its session works = the belfry still lists it (GET /me/sessions, answered to the open
    ///   account, which proves the open one); else the next oldest that does;
    /// - when the open account is not the one that stays, the one that stays is opened with
    ///   "You're already signed in as …" and the merge goes on from there;
    /// - an account whose outbox still holds something is never merged away: it stays, can be
    ///   switched to, and is merged at a later start once everything left (drafts may go);
    /// - the other's session is ended on the belfry (POST /me/sessions/revoke; the belfry takes
    ///   that device off the encrypted list itself), then its copy here is forgotten; while the
    ///   belfry can't be told it stays, and this is tried again at the next start.
    func mergeDuplicateAccounts() async {
        guard !isDemo, session?.reading != true, let engine else { return }
        await revokeStraySession()
        let slot = Keychain.slot
        let dups = accounts.duplicates(of: slot)
        guard !dups.isEmpty else { return }
        guard let live = try? await api.sessions(), self.engine === engine, Keychain.slot == slot else { return }
        func bunker(_ slot: String) -> String? { Keychain.load(slot: slot)?.bunkerURL.flatMap { BunkerURL($0)?.remotePubkey } }
        func works(_ e: AccountEntry) -> Bool { e.slot == slot || bunker(e.slot).map { pk in live.contains { $0.bunkerPubkey == pk } } ?? false }
        // oldest first: the list's own order
        let group = accounts.accounts.filter { e in e.slot == slot || dups.contains { $0.slot == e.slot } }
        guard let keep = group.first(where: works) else { return }
        if keep.slot != slot {
            // this one is merged away, from the one that stays; never with something unsent
            guard engine.outboxItems().shown.isEmpty else { return }
            alreadyHere(keep)
            return
        }
        let mine = bunker(slot)
        for d in dups {
            guard let other = Keychain.load(slot: d.slot) else { forgetAccount(d); continue }
            let file = AppModel.dbURL(other.domain, slot: d.slot).path
            if FileManager.default.fileExists(atPath: file) {
                guard let db = try? Database(path: file), db.outbox().isEmpty else { continue }
            }
            if let pk = bunker(d.slot), pk != mine, live.contains(where: { $0.bunkerPubkey == pk }) {
                guard (try? await api.revokeSession(pk)) != nil, self.engine === engine, Keychain.slot == slot else { continue }
            }
            forgetAccount(d)
        }
        // the belfry keeps one push row per identity: the one left registers its own key again
        if accounts.duplicates(of: slot).count < dups.count, let hex = UserDefaults.standard.string(forKey: "belfry-push-token"), let token = Data(hex: hex) {
            UserDefaults.standard.removeObject(forKey: AccountList.defaultsKey("belfry-push-token-registered", slot: slot))
            await didRegister(token: token)
        }
    }

    /// A sign-in that turned out to be an account already here left a fresh session on the
    /// belfry: it is ended through the account that is here (best effort; no stray session).
    func revokeStraySession() async {
        guard let pk = straySession, !isDemo, phase == .ready, engine != nil else { return }
        guard pk != session?.bunkerURL.flatMap({ BunkerURL($0)?.remotePubkey }) else { straySession = nil; return }
        if (try? await api.revokeSession(pk)) != nil, straySession == pk { straySession = nil }
    }

    /// Forgets an account that is NOT the open one: its session, its store, its settings, its keys.
    private func forgetAccount(_ e: AccountEntry) {
        guard e.slot != Keychain.slot else { return }
        Keychain.clear(slot: e.slot)
        AppModel.emptyPlace(e.slot)
        AppModel.forgetTraces(e.slot, last: false)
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
    /// TO: the place it opens at (a place's own menu keeps that place on screen); else Today.
    func switchAccount(_ slot: String, to place: AppTab = .home) {
        guard slot != Keychain.slot || session == nil, let s = Keychain.load(slot: slot) else { return }
        closeLive()
        closedShown = nil
        accounts.current = slot
        Keychain.slot = slot
        saveAccounts()
        // every switch lands on that belfry's Today (canvas Home, switch-3), not the screen that was open
        tab = place
        // (its screens read its last place when they appear)
        UserDefaults.standard.set(place.rawValue, forKey: AppModel.perAccount("belfry-last-tab"))
        open(s)
    }

    /// Stops the open session without forgetting it (switching, adding an account).
    func closeLive() {
        // what the places show of this account while another one is open
        keepLists()
        keepTask?.cancel(); keepTask = nil
        // flush read state into SQLite outbox BEFORE stopping the engine/signer
        readSync?.flush()
        engine?.stop()
        if let b = engine?.signer as? BunkerSigner { b.disconnect() }
        resetLive()
    }

    /// The UserDefaults key of a per-account setting.
    static func perAccount(_ base: String) -> String { AccountList.defaultsKey(base, slot: Keychain.slot) }
}
