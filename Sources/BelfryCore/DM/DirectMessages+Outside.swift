import Foundation

// Outside messages (docs/outside-messages.md §3, §4; the web's dm.ts). What is shown, what is a
// request, my answers and their reports. Nothing but text goes outside (MSG-102): reactions,
// receipts, typing and files are refused where they are made.

extension DirectMessages {
    /// The app's say: outside messages on here (belfry.json "outside": {"messages": true}, and I am
    /// a member), and my decisions per person. Off: no outside conversation shows at all.
    public func setOutside(on: Bool, people: OutsidePeople) {
        lock.lock()
        let changed = outsideOn != on || outsidePeople != people
        outsideOn = on; outsidePeople = people
        lock.unlock()
        if changed { onChange?() }
    }

    public var outsideShown: Bool { lock.withLock { outsideOn } }

    /// Back at the second look (§28), of somebody I blocked or whose conversation I deleted since: it
    /// stays away. By the time of the deletion: `upto` is only the newest message that was shown then.
    /// My own too: one that comes back never makes a deleted conversation mine again (lock held).
    private func lateAway(_ d: Dm) -> Bool {
        guard d.late == true, let e = outsidePeople[Outside.key(d.conv)] else { return false }
        return e.s == .blocked || (e.s == .deleted && d.at <= max(e.at, e.upto ?? 0))
    }

    /// Outside messages I don't see (lock held): all while the feature is off here; else those of
    /// people I blocked, or deleted up to that date.
    func hiddenOutside() -> Set<String> {
        var byConv = [String: [Dm]]()
        var out = Set<String>()
        for d in items.values where Outside.isOutside(d.conv) {
            if lateAway(d) { out.insert(d.rid) } else { byConv[d.conv, default: []].append(d) }
        }
        for (conv, list) in byConv {
            if !outsideOn { out.formUnion(list.map(\.rid)); continue }
            let iWrote = list.contains { $0.mine }
            for d in list where !d.mine && OutsideRequests.place(outsidePeople, key: Outside.key(conv), at: d.at, iWrote: iWrote) == .hidden {
                out.insert(d.rid)
            }
        }
        return out
    }

    /// Outside conversations waiting in Message requests (lock held): nobody here wrote back, not
    /// accepted, something shown.
    func requestConvs() -> Set<String> {
        guard outsideOn else { return [] }
        var byConv = [String: [Dm]]()
        for d in items.values where Outside.isOutside(d.conv) && !lateAway(d) { byConv[d.conv, default: []].append(d) }
        var out = Set<String>()
        for (conv, list) in byConv where !list.contains(where: { $0.mine }) {
            let places = list.map { OutsideRequests.place(outsidePeople, key: Outside.key(conv), at: $0.at, iWrote: false) }.filter { $0 != .hidden }
            if !places.isEmpty, places.allSatisfy({ $0 == .request }) { out.insert(conv) }
        }
        return out
    }

    public func isRequest(_ conv: String) -> Bool {
        guard Outside.isOutside(conv) else { return false }
        return lock.withLock { requestConvs().contains(conv) }
    }

    /// The newest of their messages shown in CONV (Delete removes up to it).
    public func newestShown(_ conv: String) -> Int? { thread(conv).last?.at }

    /// An earlier version filed outside copies as messages from the belfry key (TestFlight before
    /// 2026-12-13): filed again by their rumor. Only the copies this device opened itself (never a
    /// shared history); one that may not be believed is removed.
    func refileOutside() {
        guard let b = engine.config.belfryKey, isHex64(b) else { return }
        lock.lock()
        var changed = false
        for (rid, d) in items where !Outside.isOutside(d.conv) && d.kind == 14 {
            guard let j = d.rumor, let r = NostrEvent.from(json: j), Outside.read(r, me: me, belfryKey: b, trusted: true) != .none else { continue }
            changed = true
            guard d.sharedBy == nil, var n = DmReader.dm(from: r, me: me, bridge: bridge, known: [], belfryKey: b, trusted: true) else { items[rid] = nil; continue }
            n.rumor = d.rumor; n.pending = d.pending; n.failed = d.failed; n.sentAt = d.sentAt; n.tries = d.tries
            items[rid] = n
        }
        lock.unlock()
        if changed { save() }
    }

    /// My answer to someone outside (§4): a kind 14 to the belfry key with outside-to, in format 3;
    /// the belfry sends it on as NIP-17 (or NIP-04 where they started so). Its 7679 gives the ticks.
    public func sendOutside(_ text: String, in conv: String) async throws {
        try engine.guestMode.check()
        onSend?()
        guard outsideShown else { throw BelfryError.invalid("Messages to people outside are off on this belfry.") }
        let key = Outside.key(conv)
        guard isHex64(key) else { throw BelfryError.invalid("This is not a valid Nostr key.") }
        guard let b = engine.config.belfryKey, isHex64(b) else { throw BelfryError.invalid("This belfry can’t send outside yet.") }
        let last = thread(conv).last { !$0.mine && $0.outsideId != nil }
        let rumor = GiftWrap.rumor(kind: 14, pubkey: me, tags: Outside.answerTags(belfryKey: b, to: key, lastTheirs: last), content: text)
        var d = Dm(rid: rumor.id, conv: conv, from: me, mine: true, at: rumor.createdAt, kind: 14, text: text)
        d.outside = last?.outside == "nip04" ? "nip04" : "nip17"
        d.pending = engine.localOnly ? nil : true
        d.rumor = Sealed.json(rumor)
        lock.lock(); items[rumor.id] = d; lock.unlock()
        save()
        if engine.localOnly { return }
        do {
            try await deliverOutside(rumor)
        } catch let h as EncEngine.Held {
            lock.lock(); items[rumor.id]?.failed = h.errorDescription; items[rumor.id]?.pending = false; lock.unlock()
            save()
        } catch {
            lock.lock(); items[rumor.id] = nil; lock.unlock()
            save()
            throw error
        }
    }

    /// Format 3 to {me, the belfry key}, as an e-mail goes (§10): never a NIP-17 from this device,
    /// never their key as a `p`. A belfry that doesn't write format 3: not sent.
    func deliverOutside(_ rumor: NostrEvent) async throws {
        guard let b = engine.config.belfryKey, isHex64(b) else { throw EncEngine.Held.noBelfry }
        guard let enc else { throw EncEngine.Held.format }
        guard EncEngine.expected(db: engine.db, config: engine.config) else {
            throw BelfryError.invalid("Messages to people outside need encryption on this belfry.")
        }
        let f = await enc.sendFormat()
        if f == nil { throw EncEngine.Held.format }
        guard f == 3 else { throw BelfryError.invalid("Messages to people outside need encryption on this belfry.") }
        try await deliver(rumor, to: [b], mail: true)
    }

    /// The belfry's report on my answer RID (§4): delivered (an outside relay took it) or failed
    /// with its code; nil or "queued": one tick.
    public func outsideReport(_ rid: String) -> DeliveryReport? { lock.withLock { reports[rid] } }

    func watchOutsideReport(_ rid: String) {
        lock.lock()
        if reports[rid] == nil { reports[rid] = DeliveryReport(status: "queued", details: "", sentAt: Int.now) }
        lock.unlock()
        save()
        guard !engine.localOnly else { return }
        for wait in DirectMessages.reportChecks {
            DispatchQueue.global().asyncAfter(deadline: .now() + wait) { [weak self] in
                guard let self, self.lock.withLock({ self.reports[rid]?.status == "queued" }) else { return }
                Task { await self.checkOutsideReports() }
            }
        }
    }

    /// The 7679 reports (by the belfry key, r = my rumor's id) for my answers that have none yet.
    func checkOutsideReports() async {
        guard let b = engine.config.belfryKey, isHex64(b), !engine.localOnly else { return }
        lock.lock()
        let open = items.values.filter { $0.mine && Outside.isOutside($0.conv) && $0.pending != true && $0.failed == nil && [nil, "queued"].contains(reports[$0.rid]?.status) }
            .sorted { $0.at < $1.at }.map(\.rid)
        lock.unlock()
        guard !open.isEmpty else { return }
        let authors = Array(Set([b, bridge].compactMap { $0 }.filter(isHex64)))
        let found = await engine.query(.main, [["kinds": [7679], "authors": authors, "#r": Array(open.suffix(50))]])
        var changed = false
        for e in found {
            let opened: String?
            if e.tag("lb") != nil { opened = sealed?.openReport(e) }
            else if let eph = e.tag("ephemeral-pubkey") { opened = try? await engine.signer.nip44Decrypt(peer: eph, payload: e.content) }
            else { opened = nil }
            guard let r = e.tag("r"), open.contains(r), let text = opened, let obj = JSON.parse(text) as? [String: Any],
                  let status = obj["status"] as? String, ["delivered", "failed"].contains(status) else { continue }
            let code = (obj["code"] as? String) ?? ""
            lock.lock()
            let had = reports[r]
            reports[r] = DeliveryReport.next(had, status, code)
            if had?.reportAt == nil { reports[r]?.reportAt = e.createdAt; reports[r]?.seenAt = Int.now }
            lock.unlock()
            changed = true
            engine.trace.note("outside · report \(status) \(code)")
        }
        if changed { save() }
    }

    /// Demo and tests: a message from outside person FROM as the belfry hands it (§3): a kind 14 by
    /// BELFRY with outside-from, taken as format 3 would give it.
    public func demoOutside(belfry: LocalSigner, from: String, text: String, at: Int, nip04: Bool = false, id: String? = nil) {
        let rumor = GiftWrap.rumor(kind: 14, pubkey: belfry.pubkey, tags: [["p", me], ["outside", nip04 ? "nip04" : "nip17"], ["outside-from", from],
                                   ["outside-id", id ?? String(repeating: "0", count: 56) + String(format: "%08x", at)]], content: text, createdAt: at)
        _ = take(rumor, sharedBy: nil, trusted: true)
        save()
    }

    /// Demo and tests: my answer to FROM, sent at AT, with the belfry's report (STATUS/CODE; nil: none yet).
    public func demoOutsideAnswer(to key: String, text: String, at: Int, status: String? = nil, code: String = "") {
        guard let b = engine.config.belfryKey else { return }
        let rumor = GiftWrap.rumor(kind: 14, pubkey: me, tags: Outside.answerTags(belfryKey: b, to: key, lastTheirs: nil), content: text, createdAt: at)
        _ = take(rumor, sharedBy: nil, trusted: true)
        lock.lock()
        items[rumor.id]?.sentAt = at
        if let status { reports[rumor.id] = DeliveryReport(status: status, details: code, sentAt: at, reportAt: at + 2) }
        lock.unlock()
        save()
    }
}
