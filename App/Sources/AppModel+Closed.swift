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

    /// Is an account signed out elsewhere kept on this phone (as stored, before the model is there)?
    static var hasClosed: Bool {
        UserDefaults.standard.data(forKey: "belfry-closed").flatMap { try? JSONDecoder().decode([ClosedPlace].self, from: $0) }?.isEmpty == false
    }

    private static func closedKey(_ id: String) -> String { "closed-" + id }

    /// The account whose signed-out screen shows now.
    var closedNow: ClosedPlace? {
        if launch.signin?.hasPrefix("closed") == true {
            var e = AccountEntry(slot: "", domain: "riverside.example", pubkey: nil)
            e.community = "Riverside Commons"
            var p = ClosedPlace(id: "shot", entry: e, why: .belfry)
            p.unsent = 1
            return p
        }
        guard phase == .signedOut, session == nil, let id = closedShown else { return nil }
        return closedPlaces.first { $0.id == id }
    }

    /// The account in SLOT works no more: stopped, silent, everything it kept put away. Copied first,
    /// then listed, then removed from its place, so a stop in between loses nothing (`finishClosing`).
    func closeAccount(_ slot: String, _ why: RemovedDevice.Why) {
        guard var e = accounts.entry(slot), let s = Keychain.load(slot: slot), !s.demo else { return }
        let isOpen = slot == Keychain.slot && session != nil && !isDemo
        let db = isOpen ? engine?.db : nil
        if e.pubkey == nil { e.pubkey = s.pubkey ?? (isOpen && !me.isEmpty ? me : nil) }
        if isOpen { closeLive() }
        db?.close()
        var p = ClosedPlace(entry: e, why: why)
        do {
            p.unsent = try ClosedPlace.putAway(p.id, slot: slot, domain: s.domain, support: AppModel.supportDir, settings: UserDefaults.standard.dictionaryRepresentation())
        } catch {
            // it could not be copied (no room): it stays as it was, asked about again later
            try? FileManager.default.removeItem(at: ClosedPlace.folder(AppModel.supportDir, p.id))
            if isOpen { open(s) }
            return
        }
        if let keys = KeychainSecret(slot: slot).read() { _ = KeychainSecret(slot: AppModel.closedKey(p.id)).write(keys) }
        // this device's key: while closed it signs the question to /sessions/removed and nothing else
        Keychain.setString(s.clientSecret, AppModel.closedKey(p.id))
        closedPlaces.append(p)
        leavePlace(slot)
        if isOpen { showClosed(p) }
        // the person's own removal whose list was still on its way: proved a moment later, it clears
        if why == .you {
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: 20_000_000_000)
                self?.othersAskedAt = .distantPast
                await self?.askOtherAccounts()
            }
        }
    }

    /// SLOT's account goes from the list and from its place, its notifications and cards with it.
    private func leavePlace(_ slot: String) {
        Keychain.clear(slot: slot)
        if accounts.current == slot { _ = accounts.remove(slot) } else { accounts.drop(slot) }
        saveAccounts()
        AppModel.emptyPlace(slot)
        AppModel.forgetNotices(slot, last: accounts.accounts.isEmpty)
        AppModel.removeCopies()
        // the sign-in must not name its owner to whoever finds the phone
        UserDefaults.standard.removeObject(forKey: "last-address")
    }

    /// At a start: a closing that was stopped half way goes on, a return that was finished too.
    func finishClosing() {
        for p in closedPlaces {
            guard let key = Keychain.string(AppModel.closedKey(p.id)) else {
                // its key went with the return of the account: it is in its place again
                if accounts.accounts.contains(where: { p.opens(for: $0.pubkey, domain: $0.domain, names: []) && Keychain.load(slot: $0.slot) != nil }) { dropClosed(p) }
                continue
            }
            if let e = accounts.accounts.first(where: { Keychain.load(slot: $0.slot)?.clientSecret == key }) { leavePlace(e.slot) }
        }
    }

    /// Everything P kept, copied into SLOT (emptied before) for the session about to be stored there.
    func bringBack(_ p: ClosedPlace, slot: String, domain: String) {
        do {
            for (k, v) in try ClosedPlace.bringBack(p.id, slot: slot, domain: domain, support: AppModel.supportDir) { UserDefaults.standard.set(v, forKey: k) }
            if let keys = KeychainSecret(slot: AppModel.closedKey(p.id)).read() { _ = KeychainSecret(slot: slot).write(keys) }
        } catch {
            showToast("Your earlier messages could not be opened. They're still kept here.")
            return
        }
        // the old device key is gone before the new one is stored; never listed, never used again
        Keychain.removeString(AppModel.closedKey(p.id))
    }

    /// P is no longer kept apart. Only once it is back in a place, or cleared.
    func dropClosed(_ p: ClosedPlace) {
        // it could not be brought back: it stays
        if Keychain.string(AppModel.closedKey(p.id)) != nil, p.id != clearing { return }
        clearing = nil
        try? FileManager.default.removeItem(at: ClosedPlace.folder(AppModel.supportDir, p.id))
        Keychain.removeString(AppModel.closedKey(p.id))
        KeychainSecret(slot: AppModel.closedKey(p.id)).delete()
        closedPlaces.removeAll { $0.id == p.id }
    }

    func showClosed(_ p: ClosedPlace) {
        if engine != nil { closeLive() }
        closedShown = p.id
        closedLogin = false
        addingAccount = false
        activeSlot = "closed"
        phase = .signedOut
        version += 1
    }

    /// §16.6 for every account on this phone that is not open, those put away too (their own device
    /// key signs the question): at the start and when the app comes back.
    func askOtherAccounts() async {
        guard !isDemo, launch.signin == nil, Date().timeIntervalSince(othersAskedAt) > 60 else { return }
        othersAskedAt = Date()
        for e in accounts.accounts {
            guard e.slot != Keychain.slot || session == nil, let s = Keychain.load(slot: e.slot), !s.demo else { continue }
            let said = await AppModel.ask(s.clientSecret, AppModel.dbURL(s.domain, slot: e.slot), account: e.pubkey ?? s.pubkey, domain: s.domain)
            // opened, signed in again or gone meanwhile: the answer is about a session that is no more
            guard accounts.entry(e.slot) != nil, Keychain.load(slot: e.slot)?.clientSecret == s.clientSecret, e.slot != Keychain.slot || session == nil else { continue }
            switch said {
            case .no, .unknown: break
            case .closed(let why, _): closeAccount(e.slot, why)
            case .removed(let at, let by, let others):
                removedNotice = AppModel.removedText(at: at, by: by, others: others, account: AccountSwitch.title(e))
                leavePlace(e.slot)
                AppModel.forgetTraces(e.slot, last: accounts.accounts.isEmpty)
            }
        }
        for p in closedPlaces {
            guard let key = Keychain.string(AppModel.closedKey(p.id)) else { continue }
            let said = await AppModel.ask(key, ClosedPlace.database(AppModel.supportDir, p.id), account: p.entry.pubkey, domain: p.entry.domain)
            guard case .removed(let at, let by, let others) = said, closedPlaces.contains(p), Keychain.string(AppModel.closedKey(p.id)) == key else { continue }
            removedNotice = AppModel.removedText(at: at, by: by, others: others, account: AccountSwitch.title(p.entry))
            clearClosed(p)
        }
    }

    private static func ask(_ secret: String, _ file: URL, account: String?, domain: String) async -> RemovedDevice.Verdict {
        await Task.detached { () -> RemovedDevice.Verdict in
            guard let device = Data(hex: secret), device.count == 32, FileManager.default.fileExists(atPath: file.path), let db = try? Database(path: file.path),
                  let who = account ?? db.get("pubkey", as: String.self) else { return .unknown }
            let cfg = db.get("config", as: BelfryConfig.self) ?? .defaults(domain: domain), lists = db.events(kind: Enc.list)
            let by = RemovedDevice.listedBy(db, belfry: cfg.belfryKey, lists: lists, account: who, device: Enc.pub(device))
            db.close()
            return RemovedDevice.judge(await RemovedDevice.ask(apiBase: cfg.apiBase, device: device), lists: lists, belfry: cfg.belfryKey, listedBy: by, account: who, device: Enc.pub(device))
        }.value
    }

    /// "Your messages stay on your other devices": only when the newest list held names another one.
    func othersHave(_ p: ClosedPlace) -> Bool {
        if launch.signin == "closed-other" { return true }
        guard let key = Keychain.string(AppModel.closedKey(p.id)).flatMap({ Data(hex: $0) }), let account = p.entry.pubkey,
              let db = try? Database(path: ClosedPlace.database(AppModel.supportDir, p.id).path),
              let b = db.get("config", as: BelfryConfig.self)?.belfryKey,
              let c = Enc.chainOf(db.events(kind: Enc.list), belfry: b, account: account) else { return false }
        return c.current.devices.contains { $0 != Enc.pub(key) }
    }

    /// "Clear everything here": P and all it kept. On its screen, the next account opens.
    func clearClosed(_ p: ClosedPlace) {
        let shown = closedNow?.id == p.id
        clearing = p.id
        dropClosed(p)
        AppModel.forgetTraces("closed", last: accounts.accounts.isEmpty)
        if accounts.accounts.isEmpty, closedPlaces.isEmpty { try? FileManager.default.removeItem(at: Recorder.shared) }
        guard shown else { return }
        nativeFlow.cancel()
        pendingCode = nil
        closedLogin = false
        closedShown = nil
        if let next = accounts.open ?? accounts.accounts.first { switchAccount(next.slot); return }
        if let other = closedPlaces.first { showClosed(other); return }
        Keychain.slot = ""
        activeSlot = ""
        phase = .signedOut
        version += 1
    }

    /// "Log in": the ordinary sign-in in this community. The address is not filled in: it is a name.
    func logInClosed() {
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

    func anewSeen() {
        lostAnew = 0; lateAnew = 0
        engine?.db.set("anew-lost", 0); engine?.db.set("anew-late", 0)
    }
}
