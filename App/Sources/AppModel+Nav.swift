import BelfryCore
import Foundation

// Navigation v2 (canvas section of 2026-11-22; collective-belfry docs/one-shape.md §1): the menu's
// CHANNELS (pinned for everyone, then pinned for me, then recent), Pin for me (kind 30078
// d=belfry:pins, NIP-44 to myself, newest wins, through the outbox; guests, guest mode and the
// demo keep it on the device), Pin for everyone (admins: "pinned" in channel-order), the counts of
// the bottom bar and of ☰.

struct MyPinsState: Codable {
    var at: Int
    var id: String
    var ids: [String]
}

extension AppModel {
    static let kPins = "pins-mine"

    /// Pins can leave the device (a member, signed in for real).
    var pinsShared: Bool { !isDemo && !guestReading && !derive.amGuest && session?.reading != true }

    /// After each change of the log: my newest belfry:pins from another device, decrypted.
    func pinsCheck() {
        guard let engine else { return }
        if pinsState == nil {
            pinsState = engine.db.get(AppModel.kPins, as: MyPinsState.self) ?? MyPinsState(at: 0, id: "", ids: [])
            if myPins != pinsState!.ids { myPins = pinsState!.ids }
        }
        guard pinsShared, let e = derive.myNewest(kind: 30078, d: Pins.d), let st = pinsState,
              e.createdAt > st.at || (e.createdAt == st.at && e.id != st.id && st.id != "" && e.id < st.id) else { return }
        pinsState?.id = e.id
        pinsState?.at = e.createdAt
        let signer = engine.signer, me = self.me
        Task { @MainActor in
            guard let plain = try? await signer.nip44Decrypt(peer: me, payload: e.content) else { return }
            guard self.engine === engine else { return }
            let ids = Pins.parse(plain)
            self.pinsState = MyPinsState(at: e.createdAt, id: e.id, ids: ids)
            engine.db.set(AppModel.kPins, self.pinsState!)
            if self.myPins != ids { self.myPins = ids }
        }
    }

    /// Pin for me / unpin: shown at once, kept on the device, queued in the outbox (encrypted to
    /// myself at send time so offline changes never drop). A newer copy replaces one still waiting.
    func togglePinMine(_ id: String) async {
        guard let engine else { return }
        let ids = Pins.toggle(myPins, id)
        myPins = ids
        let at = max(Int.now, (pinsState?.at ?? 0) + 1)
        pinsState = MyPinsState(at: at, id: "", ids: ids)
        engine.db.set(AppModel.kPins, pinsState!)
        guard pinsShared else { return }
        for item in engine.outboxItems() where item.kind == 30078 && item.tags.contains(["d", Pins.d]) && item.signed == nil {
            engine.cancel(item.localId)
        }
        engine.enqueueEncryptedToMe(Draft(.main, kind: 30078, content: Pins.serialize(ids), tags: [["d", Pins.d]]))
    }

    /// Pin for everyone (the belfry's admins).
    func togglePinEveryone(_ id: String) {
        engine?.enqueue(Actions.pinForEveryone(id, previous: derive.channelOrderObject()))
    }

    var pinnedForEveryone: [String] { derive.pinnedForEveryone() }

    /// The menu's channels, cached per snapshot (including optimistic outbox writes) and pins.
    var menu: (pinned: [String], recent: [String]) {
        let ev = engine?.outboxVersion ?? -1
        if let c = menuCache, c.version == version, c.outbox == ev, c.pins == myPins { return c.value }
        let v = derive.menuChannels(now: Int.now, pinsMine: myPins)
        menuCache = (version, ev, myPins, v)
        return v
    }

    /// In my menu (pinned or recent): else it opens in preview.
    func inMenu(_ id: String) -> Bool {
        let m = menu
        return m.pinned.contains(id) || m.recent.contains(id)
    }

    /// The groups I'm in.
    var myGroups: [Channel] {
        let ev = engine?.outboxVersion ?? -1
        if let c = myGroupsCache, c.version == version, c.outbox == ev { return c.list }
        let list = derive.groups().filter { $0.isPod && ($0.members.contains(me) || $0.admins.contains(me)) && !derive.isArchived($0.id) }
        myGroupsCache = (version, ev, list)
        return list
    }

    /// The bar's Groups count: my groups with new messages.
    var groupsUnread: Int { myGroups.filter { unread($0.id) > 0 }.count }

    /// Town's All channels button: my channels with something new.
    var channelsUnread: Int {
        let m = menu
        return (m.pinned + m.recent).filter { unread($0) > 0 }.count
    }

    /// Today's count (web homeCount): who asks to join, new agreements, my to-dos, new mentions.
    /// New messages are Messages' own.
    var todayCount: Int { requestCount + derive.charterToAgree().count + myTodos.onMe.count + newMentions }

    /// A channel opened in preview gets into the menu (written, reacted, mentioned, pinned): the
    /// bar goes and a toast says so.
    func previewCheck(_ id: String) {
        guard previewing.contains(id), inMenu(id) else { return }
        previewing.remove(id)
        showToast("\(derive.label(id)) is in your menu")
    }

    /// The belfry's member count for the menu's header: the kept one at once, then the directory's
    /// (at most every ten minutes). The demo counts the people of its channels.
    func loadDirectoryCount(force: Bool = false) async {
        if isDemo { directoryCount = memberKeys.count; return }
        let key = AppModel.perAccount("belfry-directory-count")
        if directoryCount == nil, let kept = UserDefaults.standard.object(forKey: key) as? Int { directoryCount = kept }
        guard !derive.amGuest, !guestReading, force || Date().timeIntervalSince(directoryCountAt) > 600 else { return }
        directoryCountAt = Date()
        _ = await fetchDirectory("count")
    }

    // ---- a channel's address (docs/mail.md "A channel's address") --------------------------------

    /// The channel's address: the belfry's when known, else the one worked out here.
    func channelAddress(_ id: String) -> String { channelAddresses[id] ?? derive.channelAddress(id) }

    func keepChannelAddress(_ id: String, _ address: String) {
        guard channelAddresses[id] != address else { return }
        channelAddresses[id] = address
        if !isDemo { UserDefaults.standard.set(channelAddresses, forKey: AppModel.perAccount("belfry-channel-addresses")) }
    }

    /// Ask the belfry for the channel's address (any member may); a belfry without the call, or
    /// no answer: what is kept stays.
    func refreshChannelAddress(_ id: String) async {
        guard !isDemo, !guestReading, let a = try? await api.mailAlias(channel: id) else { return }
        keepMail(a, for: id)
    }

    /// CH-128: is this channel's e-mail off (the belfry's last word).
    func mailOff(_ id: String) -> Bool { mailOffChannels.contains(id) }

    /// The belfry's answer about a channel's e-mail: its address, and whether it is on.
    func keepMail(_ a: MailAlias, for id: String) {
        if !a.address.isEmpty { keepChannelAddress(id, a.address) }
        let off = a.on == false
        guard mailOffChannels.contains(id) != off else { return }
        if off { mailOffChannels.insert(id) } else { mailOffChannels.remove(id) }
        if !isDemo { UserDefaults.standard.set(Array(mailOffChannels), forKey: AppModel.perAccount("belfry-mail-off")) }
    }

    /// The part before the @ an answer as the channel goes out from: uses the locally kept /
    /// derived address immediately (offline first) and refreshes the alias in the background.
    func answerLocal(_ id: String) async -> String {
        Task { await refreshChannelAddress(id) }
        let address = channelAddress(id)
        let domain = "@" + config.domain
        // only an address at this belfry's own domain can be a From here
        return address.lowercased().hasSuffix(domain.lowercased()) ? String(address.dropLast(domain.count)) : derive.mailLocal(id)
    }

    /// The directory kept from the last answer on this account (nil: never answered here).
    var storedDirectory: [DirMember]? {
        guard let e = engine, !isDemo else { return nil }
        let id = ObjectIdentifier(e)
        if let k = directoryKept, k.engine == id { return k.list }
        let l = e.db.get("directory", as: [BelfryAPI.DirCacheRow].self).map(BelfryAPI.fromCache)
        directoryKept = (id, l)
        return l
    }

    /// Asks the belfry for the directory; a failure keeps what is shown and leaves a line in
    /// About → Diagnostics (the lead, 2026-12-01: the only signal of a failing refresh): which
    /// step failed (signer / network / an HTTP code / decode) and how long it took.
    func fetchDirectory(_ from: String) async -> [DirMember]? {
        // the call itself leaves the cause line (BelfryAPI.onFail); this says which screen it was
        do {
            let l = try await api.directory()
            keepDirectory(l)
            return l
        } catch {
            engine?.trace.note("members list (\(from)) kept as it was")
            return nil
        }
    }

    func keepDirectory(_ l: [DirMember]) {
        guard let e = engine, !isDemo else { return }
        directoryKept = (ObjectIdentifier(e), l)
        e.db.set("directory", BelfryAPI.cacheRows(l))
        setDirectoryCount(l.count)
    }

    func setDirectoryCount(_ n: Int) {
        directoryCount = n
        if !isDemo { UserDefaults.standard.set(n, forKey: AppModel.perAccount("belfry-directory-count")) }
    }
}
