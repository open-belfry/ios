import BelfryCore
import Foundation

// The channels' receipts (open-belfry/server docs/receipts.md §2; web receiptscore.ts): the marks
// on my messages from the receipts the groups relay holds (`SyncEngine.receipts`), and my own
// receipt written per group when a value moves forward. 8576 (people conversations, §3) is read
// into the same book (`ReceiptBook.conv`) and written by `writeDmReceipts` only when
// `Receipts.privateSending` is on (it is, since 2026-12-04).

/// One of my channel messages as its receipts say.
struct ChannelReceipts {
    var mark: SendMark
    /// The people who count (members, not me, no agents), and of them who has it and who read it.
    var people: [String] = []
    var delivered: [String] = []
    var read: [String] = []
    /// Those who share read receipts ("everyone" of §2).
    var everyone: [String] = []
    var big = false
    var myOff = false
    /// "Not picked up yet": nobody has it two minutes on, and someone waiting has sent receipts before.
    var notPickedUp = false
    /// When each person's receipt first covered the message (unknown: absent).
    var deliveredAt: [String: Int] = [:]
    var readAt: [String: Int] = [:]
}

extension AppModel {
    /// The people of GROUP a receipt can come from: its members and admins, not me, no agents.
    func receiptPeople(_ group: String) -> (people: [String], count: Int) {
        let ev = engine?.outboxVersion ?? -1
        if let c = receiptPeopleCache, c.version == version, c.outbox == ev, let hit = c.map[group] { return hit }
        let res: (people: [String], count: Int)
        if let g = self.group(group) {
            let all = g.members.union(g.admins)
            let d = derive
            res = (all.filter { $0 != me && !d.isAgent($0) }.sorted(), all.count)
        } else {
            res = ([], 0)
        }
        if var c = receiptPeopleCache, c.version == version, c.outbox == ev {
            c.map[group] = res
            receiptPeopleCache = c
        } else {
            receiptPeopleCache = (version, ev, [group: res])
        }
        return res
    }

    /// Lightweight mark-only computation for feed/thread rows (avoids building per-person receipt lists).
    func channelReceiptMark(_ group: String, _ m: Message) -> SendMark {
        let (people, count) = receiptPeople(group)
        let book = engine?.receipts.receipts(group) ?? [:]
        var input = ReceiptMarkInput(where: .channel, sent: .ok, at: m.ev.createdAt, others: people)
        input.members = count
        input.threadRoot = m.ev.kind == 1111 ? Derive.rootOf(m.ev) : nil
        input.myReceiptsOff = readReceiptsOff
        for p in people { if let r = book[p] { input.receipts[p] = r } }
        return Receipts.mark(input)
    }

    /// Lightweight mark-only computation for DM bubbles.
    func dmReceiptMark(_ dm: Dm) -> SendMark {
        if Notes.isNotes(dm.conv, me: me) { return noteReceipts(dm).mark }
        let d = derive
        let people = MailThreads.peers(dm.conv).filter { $0 != me && !d.isAgent($0) }
        let key = ReceiptBook.conv(dm.conv)
        let book = engine?.receipts.receipts(key) ?? [:]
        var input = ReceiptMarkInput(where: .people, sent: .ok, at: dm.at, others: people)
        input.myReceiptsOff = readReceiptsOff
        for p in people { if let r = book[p] { input.receipts[p] = r } }
        return Receipts.mark(input)
    }

    func channelReceipts(_ group: String, _ m: Message, now: Int = Int.now) -> ChannelReceipts {
        let (people, count) = receiptPeople(group)
        let book = engine?.receipts.receipts(group) ?? [:]
        var input = ReceiptMarkInput(where: .channel, sent: .ok, at: m.ev.createdAt, others: people)
        input.members = count
        input.threadRoot = m.ev.kind == 1111 ? Derive.rootOf(m.ev) : nil
        input.myReceiptsOff = readReceiptsOff
        for p in people { if let r = book[p] { input.receipts[p] = r } }
        var out = ChannelReceipts(mark: Receipts.mark(input), people: people)
        out.big = count > Receipts.maxMembers
        out.myOff = readReceiptsOff
        if out.big { return out }
        out.delivered = people.filter { (book[$0]?.delivered ?? 0) >= m.ev.createdAt }
        out.everyone = people.filter { book[$0]?.read != .off }
        out.read = out.everyone.filter { p in
            guard let r = book[p], case .at(let v) = r.read else { return false }
            let upTo = input.threadRoot.map { r.threads[$0] ?? 0 } ?? v
            return upTo >= m.ev.createdAt
        }
        if let rb = engine?.receipts {
            for p in out.delivered { if let t = rb.reached(group, p, m.ev.createdAt, read: false) { out.deliveredAt[p] = t } }
            if input.threadRoot == nil { for p in out.read { if let t = rb.reached(group, p, m.ev.createdAt, read: true) { out.readAt[p] = t } } }
        }
        if out.delivered.isEmpty, now - m.ev.createdAt >= 120, let rb = engine?.receipts {
            out.notPickedUp = people.contains { rb.hasWritten($0) }
        }
        return out
    }

    /// One of my messages in a people conversation as its receipts say (§3). The same shape as a
    /// channel's: the people are the conversation's others (no agents, unless all of them are: MSG-109).
    /// A note as my other devices' receipts say (MSG-106, receipts.md §3): per device, the sending
    /// device never counts, the Read receipts setting does not apply.
    func noteReceipts(_ dm: Dm) -> ChannelReceipts {
        let key = ReceiptBook.conv(dm.conv)
        let book = engine?.receipts.receipts(key) ?? [:]
        var input = ReceiptMarkInput(where: .note, sent: .ok, at: dm.at, others: [])
        // only devices on my current list count (a removed device's receipts don't); list unknown: none
        let current = Set(encEngine?.devicesOf(me)?.devices ?? [])
        input.sentBy = dm.device
        input.myDevices = current
        input.receipts = book
        var out = ChannelReceipts(mark: Receipts.mark(input), people: [])
        let devices = book.filter { $0.key != dm.device && current.contains($0.key) }
        out.delivered = devices.filter { $0.value.delivered >= dm.at || ($0.value.read != .off && Self.readValue($0.value) >= dm.at) }.map(\.key).sorted()
        out.everyone = devices.map(\.key).sorted()
        out.read = devices.filter { Self.readValue($0.value) >= dm.at }.map(\.key).sorted()
        return out
    }

    private static func readValue(_ r: Receipt) -> Int { if case .at(let v) = r.read { return v }; return 0 }

    func dmReceipts(_ dm: Dm) -> ChannelReceipts {
        if Notes.isNotes(dm.conv, me: me) { return noteReceipts(dm) }
        let d = derive
        // MSG-109: agents are left out, unless every other participant is one (a DM with an agent)
        let others = MailThreads.peers(dm.conv).filter { $0 != me }.sorted()
        var all = ReceiptMarkInput(where: .people, sent: .ok, at: dm.at, others: others)
        all.agents = others.filter { d.isAgent($0) }
        let people = Receipts.agentsCount(all) ? others : others.filter { !d.isAgent($0) }
        let key = ReceiptBook.conv(dm.conv)
        let book = engine?.receipts.receipts(key) ?? [:]
        var input = ReceiptMarkInput(where: .people, sent: .ok, at: dm.at, others: people)
        input.myReceiptsOff = readReceiptsOff
        for p in people { if let r = book[p] { input.receipts[p] = r } }
        var out = ChannelReceipts(mark: Receipts.mark(input), people: people)
        out.myOff = readReceiptsOff
        out.delivered = people.filter { (book[$0]?.delivered ?? 0) >= dm.at }
        out.everyone = people.filter { book[$0]?.read != .off }
        out.read = out.everyone.filter { p in
            guard let r = book[p], case .at(let v) = r.read else { return false }
            return v >= dm.at
        }
        if let rb = engine?.receipts {
            for p in out.delivered { if let t = rb.reached(key, p, dm.at, read: false) { out.deliveredAt[p] = t } }
            for p in out.read { if let t = rb.reached(key, p, dm.at, read: true) { out.readAt[p] = t } }
            if out.delivered.isEmpty, Int.now - dm.at >= 120 { out.notPickedUp = people.contains { rb.hasWritten($0) } }
        }
        return out
    }

    /// Someone of this conversation has ever sent a receipt anywhere: only then do its steps say
    /// "Waiting" (an app that sends none would wait for ever).
    func dmReceiptsKnown(_ r: ChannelReceipts) -> Bool {
        guard let rb = engine?.receipts else { return false }
        return !r.delivered.isEmpty || r.people.contains { rb.hasWritten($0) }
    }

    /// My 8576 per people conversation whose values moved (§3: as `writeReceipts`, one per
    /// conversation per 10 s; never Notes, e-mail, or a conversation with nothing from someone else
    /// in 7 days). Only other people's messages move delivered/read.
    @MainActor func writeDmReceipts() async {
        guard Receipts.privateSending, let engine, let dms else { return }
        let r = readState
        let marks = dms.readMarks
        let now = Int.now
        var retryLater = false
        let myDevice = encEngine?.devicePub
        for t in dms.threads() where !MailThreads.isMail(t.conv) {
            let notes = Notes.isNotes(t.conv, me: me)
            // Notes (MSG-106): what my OTHER devices sealed moves this device's receipt; format 3 only
            if notes && myDevice == nil { continue }
            let theirs = dms.thread(t.conv).filter { d in
                (notes ? (d.device != nil && d.device != myDevice) : !d.mine) && d.pending != true && d.failed == nil && (d.kind == 14 || d.kind == DmFiles.kind)
            }
            guard let delivered = theirs.map(\.at).max(), delivered > now - ReceiptBook.recent else { continue }
            let key = ReceiptBook.conv(t.conv)
            let mine: Receipt
            if notes, let myDevice {
                // Notes: read only for what THIS device showed (its own mark, never the synced read
                // state); the Read receipts setting does not apply: these are my own devices
                guard let n = Receipts.noteReceipt(notes: theirs.map { ($0.at, $0.device) }, myDevice: myDevice, shown: marks[t.conv] ?? 0) else { continue }
                mine = n
            } else {
                let readMark = max(r.d[t.conv] ?? 0, marks[t.conv] ?? 0)
                let readAt = theirs.filter { $0.at <= readMark }.map(\.at).max() ?? 0
                mine = Receipt(delivered: delivered, read: readReceiptsOff ? .off : .at(readAt))
            }
            guard let due = engine.receipts.due(key, me: me, local: mine) else { continue }
            if let last = receiptWrites[key], Date().timeIntervalSince(last) < ReceiptBook.groupGap {
                retryLater = true
                continue
            }
            if await dms.sendReceipt(due, in: t.conv) {
                receiptWrites[key] = Date()
                engine.receipts.didSend(key, due)
                try? await Task.sleep(nanoseconds: UInt64(ReceiptBook.anyGap * 1_000_000_000))
            } else {
                // lists/keys may still be loading: try again on the next pass without a 10 s lockout
                retryLater = true
            }
        }
        if retryLater { receiptDirty = true }
    }

    /// The Delivered and Read steps of a channel message (canvas Messages v30: nobody yet =
    /// "Delivered · waiting" and "Read", never "0 of 7"; in channels as in groups).
    func channelSteps(_ r: ChannelReceipts) -> [SendStep] {
        if r.big {
            return [SendStep(title: "Delivered", time: nil, detail: "No receipts in a channel of more than \(SendMark.receiptsLimit) people", state: .unknown, role: .delivered)]
        }
        let n = r.people.count
        var steps = [SendStep]()
        if r.delivered.isEmpty {
            steps.append(SendStep(title: "Delivered", time: nil,
                                  detail: r.notPickedUp ? "Not picked up yet: the phone may be off or offline" : "Waiting",
                                  state: .waiting, role: .delivered))
        } else if r.delivered.count == n {
            steps.append(SendStep(title: n == 1 ? "Delivered to \(name(r.delivered[0]))" : "Delivered to everyone", time: r.deliveredAt.values.max(), detail: nil, state: .done, role: .delivered))
        } else {
            // some have it: the step's mark and the latest delivery (canvas ticks-sheet-channel-a)
            steps.append(SendStep(title: "Delivered to \(r.delivered.count) of \(n)", time: r.deliveredAt.values.max(), detail: nil, state: .done, role: .delivered))
        }
        if r.myOff {
            steps.append(SendStep(title: "Read", time: nil, detail: "Read receipts are off", state: .unknown, role: .read))
        } else if r.everyone.isEmpty {
            steps.append(SendStep(title: "Read", time: nil, detail: "Nobody here shares read receipts", state: .unknown, role: .read))
        } else if r.read.isEmpty {
            steps.append(SendStep(title: "Read", time: nil, detail: nil, state: r.delivered.isEmpty ? .unknown : .waiting, role: .read))
        } else if r.read.count == r.everyone.count {
            steps.append(SendStep(title: r.everyone.count == 1 ? "Read by \(name(r.read[0]))" : "Read by everyone", time: r.readAt.values.max(), detail: nil, state: .done, role: .read))
        } else {
            steps.append(SendStep(title: "Read by \(r.read.count) of \(r.everyone.count)", time: r.readAt.values.max(), detail: nil, state: .done, role: .read))
        }
        return steps
    }

    /// "Read 11:58", "Delivered 11:57", "Waiting" (the time when known).
    private func personState(_ p: String, read: Bool, got: Bool, _ r: ChannelReceipts) -> String {
        if read { return r.readAt[p].map { "Read " + Format.time($0) } ?? "Read" }
        if got { return r.deliveredAt[p].map { "Delivered " + Format.time($0) } ?? "Delivered" }
        return "Waiting"
    }

    /// A row per person, read first, then delivered, then waiting; none for one person or a big channel.
    func receiptRows(_ r: ChannelReceipts) -> [ReceiptPerson] {
        guard !r.big, r.people.count > 1 else { return [] }
        let read = Set(r.myOff ? [] : r.read), got = Set(r.delivered)
        func rank(_ p: String) -> Int { read.contains(p) ? 0 : got.contains(p) ? 1 : 2 }
        return r.people.sorted { rank($0) != rank($1) ? rank($0) < rank($1) : name($0) < name($1) }.map { p in
            ReceiptPerson(pubkey: p, name: name(p), state: personState(p, read: read.contains(p), got: got.contains(p), r))
        }
    }

    // ---- writing my receipts (§2) ------------------------------------------------------------------

    /// Read receipts are off (Me › Privacy, §5).
    var readReceiptsOff: Bool { !receiptSettings.readReceipts }

    /// Called after every change of the log or the read state: schedules a debounced pass without
    /// cancelling an already-running write pass (so enqueuing a receipt never cancels remaining
    /// channel or DM receipts).
    func receiptsChanged() {
        guard let engine, !guestReading, !(engine.guestMode.reading), !isDemo else { return }
        if receiptWriting {
            receiptDirty = true
            return
        }
        receiptTimer?.cancel()
        receiptTimer = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(ReceiptBook.debounce * 1_000_000_000))
            guard let self, !Task.isCancelled else { return }
            self.receiptWriting = true
            self.receiptDirty = false
            await self.writeDmReceipts()
            await self.writeReceipts()
            self.receiptWriting = false
            if self.receiptDirty {
                self.receiptDirty = false
                self.receiptsChanged()
            }
        }
    }

    @MainActor private func writeReceipts() async {
        guard let engine else { return }
        let d = derive
        let r = readState
        let now = Int.now
        for g in d.groups() where !locked(g.id) && !appGroupReadOnly(g.id) {
            let (_, count) = receiptPeople(g.id)
            guard count <= Receipts.maxMembers, g.members.contains(me) || g.admins.contains(me) || g.type == .channel else { continue }
            let msgs = d.messages(g.id)
            // only groups with a message of someone else in the last 7 days (§2)
            let theirs = msgs.reversed().prefix { $0.ev.createdAt > now - ReceiptBook.recent }.contains { $0.ev.pubkey != me }
            guard theirs else { continue }
            // delivered: the newest message (9 / 1111) this device holds; never a receipt's date
            var newest = msgs.last?.ev.createdAt ?? 0
            var threads = [String: Int]()
            for (root, at) in r.t where d.message(g.id, root) != nil {
                threads[root] = at
                if let last = d.threadReplies(g.id, root).last?.ev.createdAt { newest = max(newest, last) }
            }
            let mine = Receipts.mine(newest: newest, read: r.c[g.id] ?? 0, threads: threads, off: readReceiptsOff)
            guard let due = engine.receipts.due(g.id, me: me, local: mine) else { continue }
            if let last = receiptWrites[g.id], Date().timeIntervalSince(last) < ReceiptBook.groupGap {
                receiptDirty = true // try again after the gap
                continue
            }
            // a newer receipt replaces one of the same group still waiting in the outbox
            for item in engine.outboxItems() where item.signed == nil && ((item.kind == Receipts.groupKind && item.tags.contains(["d", g.id])) || (item.kind == Receipts.privateKind && item.tags.contains(["h", g.id]))) {
                engine.cancel(item.localId)
            }
            // a private group written encrypted (§3): an 8576 inside its 8572, and NEVER a clear
            // 38576 for a private group even if encEngine isn't attached yet
            if g.isPod && g.isPrivate {
                guard Receipts.privateSending, encEngine?.encryptedGroup(g.id) == true else { continue }
                engine.enqueue(Draft(kind: Receipts.privateKind, tags: Receipts.rumorTags(place: [["h", g.id]], due)))
            } else if Receipts.privateSending, encEngine?.encryptedGroup(g.id) == true {
                engine.enqueue(Draft(kind: Receipts.privateKind, tags: Receipts.rumorTags(place: [["h", g.id]], due)))
            } else {
                engine.enqueue(Draft(kind: Receipts.groupKind, tags: Receipts.groupTags(g.id, due)))
            }
            engine.receipts.didSend(g.id, due)
            receiptWrites[g.id] = Date()
            try? await Task.sleep(nanoseconds: UInt64(ReceiptBook.anyGap * 1_000_000_000))
        }
        watchReceipts()
    }

    /// The groups whose receipts are asked for: the channel on screen, and those with a message of
    /// mine of the last 7 days not yet blue (§2).
    func watchReceipts() {
        guard let engine else { return }
        let d = derive
        let since = Int.now - ReceiptBook.recent
        var set = Set<String>()
        if let open = openChannelId { set.insert(open) }
        for g in d.groups() where receiptPeople(g.id).count <= Receipts.maxMembers {
            let mine = d.messages(g.id).reversed().prefix { $0.ev.createdAt > since }.filter { $0.ev.pubkey == me }
            if mine.contains(where: { channelReceiptMark(g.id, $0) != .read }) { set.insert(g.id) }
        }
        engine.watchReceipts(groups: set)
    }
}

// ---- my settings across devices (§5: 30078 d = belfry:settings, NIP-44 to myself) ---------------

extension AppModel {
    static let settingsKey = "belfry-settings"
    static let settingsSeenKey = "belfry-settings-seen"

    /// The stored copy at once (offline first); guests, guest mode and the demo keep it here only.
    func loadSettings() {
        let s: String? = engine?.db.get(AppModel.settingsKey)
        receiptSettings = s.flatMap(MySettings.parse) ?? MySettings()
    }

    private var settingsShared: Bool { !isDemo && !guestReading && !(engine?.guestMode.reading ?? false) && !derive.amGuest }

    /// My newest belfry:settings event, opened once through the signer; a newer one wins.
    func settingsCheck() {
        guard let engine, settingsShared else { return }
        let me = self.me
        guard let e = derive.myNewest(kind: MySettings.kind, d: MySettings.d) else { return }
        let eid = ObjectIdentifier(engine)
        let seen: String?
        if let c = settingsSeenCache, c.engine == eid {
            seen = c.id
        } else {
            let s: String? = engine.db.get(AppModel.settingsSeenKey)
            settingsSeenCache = (eid, s)
            seen = s
        }
        guard seen != e.id else { return }
        Task { @MainActor [weak self] in
            guard let self, self.engine === engine, let plain = try? await engine.signer.nip44Decrypt(peer: me, payload: e.content),
                  self.engine === engine, let got = MySettings.parse(plain) else { return }
            self.settingsSeenCache = (eid, e.id)
            engine.db.set(AppModel.settingsSeenKey, e.id)
            // outside_people: merged per person, never undone by a device that hadn't seen another's choice
            var v = got
            v.outsidePeople = OutsideRequests.merge(self.receiptSettings.outsidePeople, v.outsidePeople)
            if v != self.receiptSettings {
                self.receiptSettings = v
                engine.db.set(AppModel.settingsKey, v.serialize())
                self.receiptsChanged()
            }
        }
    }

    /// Me › Privacy › Read receipts: kept here at once, then queued in the outbox (encrypted to
    /// myself at send time so offline changes sync automatically when back online).
    func setReadReceipts(_ on: Bool) {
        var v = receiptSettings
        guard v.readReceipts != on, let engine else { return }
        v.readReceipts = on
        receiptSettings = v
        engine.db.set(AppModel.settingsKey, v.serialize())
        receiptsChanged()
        queueSettings(v)
    }

    /// My settings event out through the outbox (a newer one replaces one still waiting there).
    func queueSettings(_ v: MySettings) {
        guard settingsShared, let engine else { return }
        for item in engine.outboxItems() where item.kind == MySettings.kind && item.tags.contains(["d", MySettings.d]) && item.signed == nil {
            engine.cancel(item.localId)
        }
        engine.enqueueEncryptedToMe(Draft(.main, kind: MySettings.kind, content: v.serialize(), tags: [["d", MySettings.d]]))
    }
}
