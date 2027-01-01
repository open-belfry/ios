import BelfryCore
import Foundation
import UIKit

// Format 3 (docs/encrypted.md; SPEC 19.70): the encryption engine wired to this session. The device key
// is the session's client key (already in the Keychain); nothing new is generated. A guest's session
// does not run it (§25). Writing format 3 only on a belfry whose belfry.json says so; reading always.

extension AppModel {
    func ensureEnc() {
        guard encEngine == nil, !isDemo, let e = engine else { return }
        // with format 3 seen and no engine (yet), a group write waits: never clear (the review's P1-2)
        e.encExpected = EncEngine.expected(db: e.db, config: config)
        // no engine for any guest (§25); the guest rule itself is decided per call (updateGuestSession)
        updateGuestSession(derive, data: deriveData)
        if e.isGuestSession { return }
        guard let s = session, let d = dms, isHex64(e.me), let secret = Data(hex: s.clientSecret), secret.count == 32 else { return }
        let enc = EncEngine(engine: e, deviceSecret: secret)
        encEngine = enc
        StartMarks.reached(.encryption)
        d.enc = enc
        enc.setConfigFormat(config.encryptedFormat)
        enc.freshFormat = { [weak self] in await self?.freshEncFormat() }
        e.groupMode = { [weak enc] t in enc?.groupMode(t) ?? .hold }
        e.encFilters = { [weak enc] t in t == .main ? (enc?.mainFilters() ?? []) : (enc?.groupFilters() ?? []) }
        e.encRefuse = { [weak enc] ev in enc?.refuseClear(ev) ?? false }
        e.groupWrap = { [weak enc] t in try await enc?.wrapForGroup(t) }
        e.groupBeforeOut = { [weak enc] K in enc?.groupBeforeOut(K) }
        e.onPublished = { [weak enc] ev in enc?.confirmed(ev.id) }
        // after the switch no version-1 roster, anchor, request or hand-over is written (§12)
        sealedEngine?.writesStopped = { [weak enc] in enc?.writes3 ?? false }
        // version-1 key events only while the format is KNOWN to be 1, read on this run (§17.13):
        // no engine = unknown = nothing written
        enc.formatRead(config.encryptedFormat, at: configReadAt)
        e.v1Writes = { [weak enc] in enc?.v1Writes() ?? .hold }
        e.v1Refresh = { [weak self] in await self?.revalidateConfig(force: true) }
        // version-1 secrets go in the key packs this device shares, and are taken from those it gets
        enc.v1Provider = { [weak self] in self?.sealedEngine?.v1Secrets() ?? [] }
        enc.onV1Secrets = { [weak self] list in Task { @MainActor in self?.sealedEngine?.takeV1Secrets(list) } }
        enc.onKeys = { [weak d, weak enc, weak e, weak self] in
            Task {
                if let enc, let e {
                    let add = enc.openGroupMessages()
                    if !add.isEmpty { e.add(add, verify: false) }
                }
                await d?.process()
            }
            Task { @MainActor in self?.version += 1; self?.refreshSealed() }
        }
        enc.setWebsites(websiteKeys)
        updateEncWorld(derive, data: deriveData)
        e.refreshFilters()
        encNews()
        // the sessions (names, how many chat devices: §17.4)
        Task { @MainActor in
            if case .success(let list) = await sessions() {
                enc.chatSessions = list.filter(\.chat).count
                refreshSealed()
            }
        }
    }

    /// Asks at the start and every 5 minutes while the app runs, without the relay: an ended session
    /// is not let in there, so nothing from it would ever start the question. Sooner after no answer:
    /// 10 s, doubling.
    func watchRemoved(_ e: SyncEngine) {
        encRemovedTask?.cancel()
        encRemovedAsking = false
        encRemovedTask = Task { @MainActor [weak self, weak e] in
            // the start's own work first
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            var wait = 10.0
            while !Task.isCancelled {
                guard let self, let e, self.engine === e else { return }
                let next: Double
                switch await self.checkEncRemoved(gap: 0) {
                case .unknown: next = wait; wait = min(300, wait * 2)
                default: next = 300; wait = 10
                }
                try? await Task.sleep(nanoseconds: UInt64(next * 1_000_000_000))
            }
        }
    }

    /// §16.6: removed by another of my devices: signed out here (its messages deleted with the
    /// account's database), and said once (encrypted/removed-device). Ended in any other way, or
    /// without a proof: closed, everything kept (ClosedScreen). Guests too: the belfry ends their
    /// sessions when their time is over.
    /// GAP: not when it was asked less than so many seconds ago.
    @discardableResult
    func checkEncRemoved(gap: TimeInterval) async -> RemovedDevice.Verdict {
        guard !isDemo, let e = engine, let s = session, let device = Data(hex: s.clientSecret), !e.me.isEmpty,
              !encRemovedAsking, Date().timeIntervalSince(encRemovedCheckedAt) >= gap else { return .unknown }
        encRemovedCheckedAt = Date()
        encRemovedAsking = true
        let said: RemovedDevice.Verdict
        if let enc = encEngine { said = await enc.checkRemoved() } else { said = await RemovedDevice.check(e, device: device) }
        // another account was opened meanwhile: the answer is not about that one
        guard engine === e else { return .unknown }
        encRemovedAsking = false
        switch said {
        case .no, .unknown: break
        case .removed(let at, let name, let others):
            removedNotice = AppModel.removedText(at: at, by: name, others: others)
            signOut()
        case .closed(let why, _): closeAccount(Keychain.slot, why)
        }
        return said
    }

    /// The format to write now (the web's freshFormat): a belfry.json read in the last 5 minutes, or
    /// read again first (at most 3 s); nil when unknown or stale.
    func freshEncFormat() async -> Int? {
        if encEngine?.writes3 == true { return 3 }
        // no "encrypted" object: 1 only on a device that never saw one (EncEngine.readAnswer, P1-5)
        if Date().timeIntervalSince(configReadAt) < 300 { return encEngine?.readAnswer(config.encryptedFormat) }
        await withTaskGroup(of: Void.self) { g in
            g.addTask { await self.revalidateConfig(force: true) }
            g.addTask { try? await Task.sleep(nanoseconds: 3_000_000_000) }
            await g.next(); g.cancelAll()
        }
        if encEngine?.writes3 == true { return 3 }
        return Date().timeIntervalSince(configReadAt) < 300 ? encEngine?.readAnswer(config.encryptedFormat) : nil
    }

    /// The private groups, their members, the groups known and the guests, as the engine needs them:
    /// on every new snapshot (the review's P1-2: a group turning private is encrypted at once).
    /// Guest or not, as the app knows it now (the register may answer after launch): the outbox and
    /// the DM path ask per call; an engine started before a guest status arrived is stopped.
    /// DATA: the data version D was built from.
    func updateGuestSession(_ d: Derive, data: Int) {
        guard let e = engine else { return }
        if d.maybeGuest || guestReading { seenAsGuest = true }
        // the lines make me a guest and the register has not said so: asked once each time that happens. The
        // question at the start is about those who came by a link, and my own line may not have been in yet
        if d.maybeGuest, !linesSaidGuest, kinds[e.me] == nil {
            Task { @MainActor [weak self] in if let self, self.engine === e, self.kinds[e.me] == nil { await self.askWhois([e.me]) } }
        }
        linesSaidGuest = d.maybeGuest
        // left out of the belfry's answer (SPEC 19.114): no encryption is set up for this account
        // until an answer names it
        let guest = d.maybeGuest || guestReading || session?.reading == true || (leftOut && kinds[e.me] == nil)
        e.setGuestSession(guest, from: d, data: data)
        if guest, encEngine != nil {
            encEngine = nil
            dms?.enc = nil
            e.encFilters = nil; e.encRefuse = nil; e.groupWrap = nil; e.groupMode = nil; e.onPublished = nil
            e.refreshFilters()
        }
    }

    /// SPEC 19.114: who KEYS are, asked of the belfry now, before anything goes out unencrypted because
    /// one of them is taken for a guest. The answer is in place everywhere when this returns: a new
    /// member's encryption runs, a person who became a member counts as one. Nil: no answer.
    func guestRoles(_ keys: [String], _ e: SyncEngine) async -> [String: String]? {
        guard engine === e, let got = await askWhois(keys), engine === e else { return nil }
        if keys.contains(e.me) { leftOut = got[e.me] == nil }
        let d = derive
        updateGuestSession(d, data: deriveData)
        ensureEnc()
        updateEncWorld(d, data: deriveData)
        return got
    }

    /// The screens' snapshot, for the encryption engine; it reads the log again by itself before
    /// it encrypts or sends anything (`EncEngine.freshen`). DATA: the data version D was built from.
    func updateEncWorld(_ d: Derive, data: Int) {
        guard let enc = encEngine else { return }
        // the register's answer about guests: here once asked for the keys that came by links
        enc.setWorld(from: d, data: data, answered: whoisAnswered)
        enc.setConfigFormat(config.encryptedFormat)
        enc.setPartners(dms?.threads().flatMap { MailThreads.peers($0.conv) }.filter { $0 != me && isHex64($0) } ?? [])
    }

    /// Lists, keys, messages or packs arrived: envelopes taken, private groups' messages opened into
    /// the store, direct messages processed immediately without blocking on slow catch-up or HTTP.
    func encNews() {
        guard let enc = encEngine, let e = engine else { ensureEnc(); return }
        updateEncWorld(derive, data: deriveData)
        // catch-up and removed-device check run independently so live 8572 DMs and receipts open at once
        let d = dms
        Task.detached { [weak self] in
            await enc.catchUp()
            // a list that no longer names this device came in: why is asked at once
            await self?.checkEncRemoved(gap: enc.droppedByLists() ? 4 : 300)
        }
        if encNewsRunning {
            encNewsAgain = true
            return
        }
        encNewsRunning = true
        encNewsAgain = false
        Task.detached { [weak self] in
            enc.takeEnvelopes()
            let add = enc.openGroupMessages()
            if !add.isEmpty { e.add(add, verify: false) }
            await d?.process()
            d?.retryHeld()
            await MainActor.run {
                guard let self else { return }
                self.encNewsRunning = false
                self.refreshSealed()
                if self.encNewsAgain {
                    self.encNewsAgain = false
                    self.encNews()
                }
            }
        }
    }
}

// ---- the screens' state (Encrypted canvas) ----------------------------------------------------------

extension AppModel {
    /// SealedState from the format-3 engine: my devices by name (the belfry's session list), the
    /// encrypted conversations with a count of devices per other person, the card, the Ask line.
    func refreshEnc3(_ enc: EncEngine) {
        guard let dms else { return }
        var st = SealedState()
        st.format3 = true
        st.dismissed = sealed.dismissed
        func name(_ d: String) -> String? { freshDeviceNames[d] }
        func kind(_ n: String?) -> DeviceKind {
            guard let n = n?.lowercased() else { return .computer }
            if n.contains("ipad") || n.contains("tablet") { return .tablet }
            if n.contains("iphone") || n.contains("android") || n.contains("phone") { return .phone }
            return .computer
        }
        let mine = enc.devicesOf(me)
        let pad = UIDevice.current.userInterfaceIdiom == .pad
        st.myDevices = (mine?.devices ?? []).map { d in
            let this = d == enc.devicePub
            let n = this ? (name(d) ?? AppModel.deviceModel) : (name(d) ?? DeviceRows.signedOut)
            return MyDevice(id: d, name: n, kind: this ? (pad ? .tablet : .phone) : kind(name(d)), added: mine?.since[d] ?? 0, this: this)
        }
        // a sign-in on the website holds no earlier messages: it is never said to share any
        st.otherDevices = st.myDevices.filter { !$0.this && !websiteKeys.contains($0.id) }.map(\.name)
        let added = enc.addedDevices()
        let asking = Set(added.filter { !$0.reader }.map(\.device))
        let unnamed = Set(mine?.devices ?? []).union(asking).filter { name($0) == nil && !websiteKeys.contains($0) }
        // each once; one that would have a card again and again, further and further apart (ENC-112)
        if unnamed.contains(where: { d in nameAsks[d].map { asking.contains(d) && Date().timeIntervalSince($0.at) >= DeviceCard.gap($0.n) } ?? true }) {
            for d in unnamed { nameAsks[d] = ((nameAsks[d]?.n ?? 0) + 1, Date()) }
            Task { @MainActor in
                guard case .success(let list) = await sessions(), encEngine === enc else { return }
                enc.chatSessions = list.filter(\.chat).count
                nameAnswered.formUnion(unnamed)
                refreshSealed()
            }
        }
        st.enc3Added = added.compactMap { a in
            if a.reader { return Enc3Added(id: a.device, name: name(a.device) ?? "Your agent", kind: kind(name(a.device)), at: a.at, reader: true, ask: a.ask) }
            switch DeviceCard.of(a.device, names: freshDeviceNames, websites: websiteKeys, answered: nameAnswered) {
            case .website, .asking: return nil
            case .named(let n): return Enc3Added(id: a.device, name: n, kind: kind(n), at: a.at, ask: a.ask)
            case .unnamed: return Enc3Added(id: a.device, name: DeviceCard.noName, kind: .computer, at: a.at, ask: a.ask, known: false)
            }
        }
        st.earlier = st.otherDevices.isEmpty ? 0 : enc.unresolvedCount()
        let w = enc.listWarnings()
        st.enc3Fork = w.fork
        st.enc3Strange = w.strange > 0
        st.enc3Full = enc.listedHere() == .full
        st.enc3Asked = enc.canAskForEarlier ? 0 : (enc.askedAt ?? 0)
        let notes = Notes.conv(me)
        st.convs[notes] = SealedConv(others: [])
        let se = sealedEngine
        for t in dms.threads() where t.conv != notes {
            let conv = t.conv
            if MailThreads.isMail(conv) {
                st.convs[conv] = SealedConv(others: [SealedPerson(id: conv, mailName: convName(self, conv))])
                continue
            }
            let peers = MailThreads.peers(conv).filter { $0 != me }
            guard enc.isEncrypted(peers + [me]) || se?.isSealed(conv) == true else { continue }
            st.convs[conv] = SealedConv(since: enc.firstKeyAt(peers + [me]),
                                        others: peers.map { SealedPerson(id: $0, devices: enc.devicesOf($0)?.devices.count ?? 0) })
        }
        if st != sealed { sealed = st }
    }

    /// The device's card: Share (every key this device holds, in packs, then the answer).
    func enc3Share(_ a: Enc3Added) async -> String? {
        // (the test of a share that fails the first time)
        if isDemo, ProcessInfo.processInfo.arguments.contains("-sharefails"), !demoShareFailed { demoShareFailed = true; return "It could not be shared." }
        if isDemo { try? await Task.sleep(nanoseconds: 900_000_000); sealed.enc3Added.removeAll { $0.id == a.id }; showToast("Earlier messages shared with \(a.name)"); return nil }
        guard a.known, !websiteKeys.contains(a.id), let enc = encEngine, let d = enc.addedDevices().first(where: { $0.device == a.id }) else { return "It could not be shared." }
        do { try await enc.share(with: d) } catch { return "It could not be shared." }
        showToast("Earlier messages shared with \(a.name)")
        refreshSealed()
        return nil
    }

    /// Remove this device: its session ended at once (the belfry), then the answer for my other devices.
    func enc3Remove(_ a: Enc3Added) async -> String? {
        if isDemo { sealed.enc3Added.removeAll { $0.id == a.id }; showToast(a.known ? "\(a.name) was removed" : "The device was removed"); return nil }
        guard let enc = encEngine, let d = enc.addedDevices().first(where: { $0.device == a.id }) else { return "It could not be removed. Try again." }
        if a.reader {
            // a reader is my agent (§11): its access is taken back, it has no session to end
            do { _ = try await api.setAgentReads(a.id, reads: false) } catch { return "It could not be removed. Try again." }
        } else {
            // removed only when its session really ended: no session found is a failure, said so
            guard case .success(let list) = await sessions() else { return "It could not be removed. Try again." }
            if let s = list.first(where: { $0.clientPubkey == a.id }) {
                do { try await api.revokeSession(s.bunkerPubkey) } catch { return "It could not be removed. Try again." }
            } else {
                // a sign-in on the website, or one no list names: by its key; the belfry says when it knows none
                do { try await api.revokeWebsite(a.id) } catch let e as ApiError where e.status == 404 {
                    // no session any more: the belfry takes such a key off the list by itself
                    // (within 10 minutes); gone already, the card goes without a word
                    if await enc.stillListed(a.id) == false { refreshSealed(); return nil }
                    return "It could not be removed: its session wasn’t found. Try again, or remove it in Me › Devices."
                } catch { return "It could not be removed. Try again." }
            }
        }
        do { try enc.answer(d, "removed") } catch { return "It could not be removed. Try again." }
        showToast(a.known ? "\(a.name) was removed" : "The device was removed")
        refreshSealed()
        return nil
    }

    /// A reader (my agent) seen: the card goes on this device only.
    func enc3Ok(_ a: Enc3Added) {
        sealed.enc3Added.removeAll { $0.id == a.id }
        encEngine?.dismiss(a.id)
    }

    /// "Ask for them": once for every conversation.
    func enc3Ask() async {
        if isDemo { sealed.enc3Asked = Int.now; return }
        _ = try? encEngine?.askForEarlier()
        refreshSealed()
    }
}
