import BelfryCore
import Foundation

// A session that was ended elsewhere (docs/encrypted.md §16.6; SPEC 19.113; boards encrypted/signed-out*).
// Only the person's own request, proved by the belfry's signed lists, deletes anything. In every other
// case the account closes: nothing of it runs or shows, everything stays, and it opens again when the
// same account signs in.

extension AppModel {
    static func removedText(at: Int, by name: String?, others: Bool, account: String = "") -> String {
        let by = name.map { "\($0) removed it" } ?? "Another of your devices removed it"
        let when = at > 0 ? " " + (Calendar.current.isDateInToday(Date(timeIntervalSince1970: TimeInterval(at))) ? "today at " + Format.time(at) : "on " + Format.day(at)) : ""
        return (account.isEmpty ? "" : account + "\n\n")
            + "\(by)\(when). Your messages were deleted from this device."
            + (others ? " They're still on your other devices.\n\nIf that was a mistake, sign in again. Your other devices will be asked to share earlier messages."
                : "\n\nIf that was a mistake, sign in again.")
    }

    /// The account whose signed-out screen shows now.
    var closedEntry: AccountEntry? {
        if launch.signin?.hasPrefix("closed") == true {
            var e = AccountEntry(slot: "", domain: "riverside.example", pubkey: nil)
            e.community = "Riverside Commons"
            return e
        }
        guard phase == .signedOut, session == nil, let e = accounts.open, e.closed != nil else { return nil }
        return e
    }

    /// The account in SLOT works no more: stopped, silent, everything kept.
    func closeAccount(_ slot: String, _ why: RemovedDevice.Why) {
        guard accounts.entry(slot) != nil else { return }
        let isOpen = slot == Keychain.slot && session != nil && !isDemo
        if isOpen { closeLive() }
        accounts.setClosed(slot, why)
        saveAccounts()
        // no notification of it can be read or shown any more; the belfry gets the phone's key again at the next sign-in
        PushKeyStore.clear(group: Bundle.main.object(forInfoDictionaryKey: "BelfryKeychainGroup") as? String, slot: slot)
        UserDefaults.standard.removeObject(forKey: AccountList.defaultsKey("belfry-push-token-registered", slot: slot))
        AppModel.forgetNotices(slot, last: !accounts.accounts.contains { $0.closed == nil })
        AppModel.removeCopies()
        if isOpen { showClosed(slot) }
        // the person's own removal whose list was still on its way: proved a moment later, it clears
        if why == .you {
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: 20_000_000_000)
                self?.othersAskedAt = .distantPast
                await self?.askOtherAccounts()
            }
        }
    }

    func showClosed(_ slot: String) {
        accounts.current = slot
        Keychain.slot = slot
        saveAccounts()
        closedLogin = false
        addingAccount = false
        activeSlot = slot
        phase = .signedOut
        version += 1
    }

    /// §16.6 for every account on this phone that is not open (its own device key signs the question):
    /// at the start and when the app comes back.
    func askOtherAccounts() async {
        guard !isDemo, launch.signin == nil, Date().timeIntervalSince(othersAskedAt) > 60 else { return }
        othersAskedAt = Date()
        for e in accounts.accounts {
            guard e.slot != Keychain.slot || session == nil, let s = Keychain.load(slot: e.slot), !s.demo, s.reading != true, !e.guest,
                  let device = Data(hex: s.clientSecret), let pub = try? Keys.publicKeyHex(secret: device) else { continue }
            let file = AppModel.dbURL(s.domain, slot: e.slot).path
            guard FileManager.default.fileExists(atPath: file) else { continue }
            let known = e.pubkey ?? s.pubkey, domain = s.domain
            let said = await Task.detached { () -> RemovedDevice.Verdict in
                guard let db = try? Database(path: file), let account = known ?? db.get("pubkey", as: String.self) else { return .unknown }
                let cfg = db.get("config", as: BelfryConfig.self) ?? .defaults(domain: domain)
                let a = await RemovedDevice.ask(apiBase: cfg.apiBase, device: device)
                return RemovedDevice.judge(a, lists: db.events(kind: Enc.list), belfry: cfg.belfryKey, account: account, device: pub)
            }.value
            // opened, signed in again or gone meanwhile: the answer is about a session that is no more
            guard let now = accounts.entry(e.slot), now.closed == e.closed, Keychain.load(slot: e.slot)?.clientSecret == s.clientSecret,
                  e.slot != Keychain.slot || session == nil else { continue }
            switch said {
            case .no, .unknown: break
            case .closed(let why, _): if e.closed == nil { closeAccount(e.slot, why) }
            case .removed(let at, let by, let others):
                removedNotice = AppModel.removedText(at: at, by: by, others: others, account: e.address.isEmpty ? e.community : e.address)
                if e.slot == Keychain.slot { clearClosed() } else { forgetAccount(e) }
            }
        }
    }

    /// "Your messages stay on your other devices": only when the newest list held names another one.
    func othersHave(_ e: AccountEntry) -> Bool {
        if launch.signin == "closed-other" { return true }
        guard let s = Keychain.load(slot: e.slot), let key = Data(hex: s.clientSecret), let mine = try? Keys.publicKeyHex(secret: key),
              let db = try? Database(path: AppModel.dbURL(s.domain, slot: e.slot).path),
              let b = db.get("config", as: BelfryConfig.self)?.belfryKey, let account = e.pubkey ?? s.pubkey,
              let c = Enc.chainOf(db.events(kind: Enc.list), belfry: b, account: account) else { return false }
        return c.current.devices.contains { $0 != mine }
    }

    /// "Clear everything here": the closed account on screen and all it kept; the next account opens.
    func clearClosed() {
        guard session == nil, let e = accounts.open, e.closed != nil else { return }
        nativeFlow.cancel()
        pendingCode = nil
        closedLogin = false
        Keychain.clear(slot: e.slot)
        let next = accounts.remove(e.slot)
        saveAccounts()
        AppModel.emptyPlace(e.slot, strays: true)
        AppModel.forgetTraces(e.slot, last: accounts.accounts.isEmpty)
        if let next { switchAccount(next.slot); return }
        Keychain.slot = ""
        activeSlot = ""
        phase = .signedOut
        version += 1
    }

    /// "Log in": the ordinary sign-in, with this account's address filled in.
    func logInClosed(_ e: AccountEntry) {
        if !e.address.isEmpty { UserDefaults.standard.set(e.address, forKey: "last-address") }
        signInError = nil
        signInNote = nil
        closedLogin = true
    }

    func cancelClosedLogin() {
        nativeFlow.cancel()
        pendingCode = nil
        signInError = nil
        closedLogin = false
    }

    func lostAnewSeen() {
        lostAnew = 0
        engine?.db.set("anew-lost", 0)
    }
}
