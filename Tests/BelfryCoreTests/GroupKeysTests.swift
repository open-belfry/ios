import XCTest
@testable import BelfryCore

// vectors/groupkeys.json and vectors/forms.json = open-belfry/chat faaa1c4, unchanged (sha256
// 858875d2… and 156ff43e…; the server's tests use the same two files). The reading half only.
final class GroupKeysTests: XCTestCase {
    var v: [String: Any] = [:]
    var belfry = "", relay = "", hosts = "", thread = "", now = 0

    override func setUpWithError() throws {
        v = try vector("groupkeys")
        belfry = v.str("belfry") ?? ""; relay = v.str("relay") ?? ""
        hosts = v.str("hosts_group") ?? ""; thread = v.str("thread_group") ?? ""
        now = v.int("now") ?? 0
    }

    func secret(_ n: String) -> Data { Data(hex: (v["secrets"] as? [String: String])?[n] ?? "") ?? Data() }
    func members(_ which: String, _ group: String) throws -> Set<String> {
        try XCTUnwrap(Enc.membersOf(try event(v.dict("members")[which]), relay: relay, group: group))
    }
    func trust(_ which: String, _ group: String, _ c: [String: Any] = [:]) throws -> Enc.Trust {
        let fixedN = (c["known_list_n"] as? [String: Any] ?? [:]).compactMapValues { ($0 as? NSNumber)?.intValue }
        let lists = (c["known_lists"] as? [String: Any] ?? [:]).compactMapValues { ($0 as? [[Any]])?.compactMap { p -> [Int]? in
            guard p.count == 2, let n = (p[0] as? NSNumber)?.intValue, let at = (p[1] as? NSNumber)?.intValue else { return nil }
            return [n, at]
        } }
        return Enc.Trust(belfry: belfry, members: try members(which, group), knownListN: { account, at in
            if let n = fixedN[account] { return n }
            return lists[account]?.filter { $0[1] <= at }.map { $0[0] }.max()
        })
    }
    func announcement(_ n: String) throws -> NostrEvent { try event(v.dict("announcements")[n]) }
    func envelope(_ n: String) throws -> NostrEvent { try event(v.dict("thread_envelopes")[n]) }
    func checked(_ n: String) throws -> Enc.Announcement {
        try Enc.checkAnnouncement(try announcement(n), group: hosts, try trust("hosts", hosts), now: now).get()
    }
    func verdict<T>(_ r: Result<T, Enc.Why>) -> String { if case .failure(let w) = r { return w.rawValue }; return "ok" }
    func groupKey(_ n: String) throws -> Enc.GKey {
        let gs = try XCTUnwrap((v["group_secrets"] as? [String: String])?[n])
        let a = try checked(n)
        return Enc.GKey(gs: gs, gp: a.gp, group: hosts, n: a.n)
    }

    func testAnnouncementChecks() throws {
        XCTAssertFalse(v.list("announcement_checks").isEmpty)
        for c in v.list("announcement_checks") {
            let name = c.str("name") ?? ""
            let r = Enc.checkAnnouncement(try announcement(c.str("announcement") ?? ""), group: hosts, try trust("hosts", hosts, c), now: now)
            XCTAssertEqual(verdict(r), c.str("expect"), name)
            guard case .success(let a) = r, let p = c["parsed"] as? [String: Any] else { continue }
            XCTAssertEqual(a.gp, p.str("Gp"), name); XCTAssertEqual(a.n, p.int("n"), name); XCTAssertEqual(a.prev, p.str("prev"), name)
            XCTAssertEqual(a.maker, p.str("maker"), name); XCTAssertEqual(a.account, p.str("account"), name)
            XCTAssertEqual(a.at, p.int("at"), name); XCTAssertEqual(a.devices, p.strs("devices"), name)
        }
    }

    func testCurrentGroupKey() throws {
        XCTAssertFalse(v.list("current").isEmpty)
        for c in v.list("current") {
            let valid = try c.strs("valid").map { try checked($0) }
            let held = Set(try c.strs("held").map { try announcement($0).id })
            XCTAssertEqual(Enc.currentGroupKey(valid, held: held)?.id, try announcement(c.str("expect") ?? "").id, c.str("name") ?? "")
        }
        XCTAssertNil(Enc.currentGroupKey([]))
    }

    func testOpeningAnAnnouncement() throws {
        XCTAssertFalse(v.list("opens").isEmpty)
        for c in v.list("opens") {
            let name = c.str("name") ?? "", n = c.str("announcement") ?? ""
            let k = try Enc.openAnnouncement(device: secret(c.str("device") ?? ""), try announcement(n), try checked(n))
            if let x = c["expect"] as? [String: Any] {
                XCTAssertEqual(k?.gs, x.str("Gs"), name); XCTAssertEqual(k?.gp, x.str("Gp"), name); XCTAssertEqual(k?.n, x.int("n"), name)
            } else { XCTAssertNil(k, name) }
        }
    }

    /// §5 check 3 for members: the entries are exactly the members' devices (vectors
    /// `entries_match`). Not built: iPhone only reads (step 1). It is required before the phone
    /// wraps, rotates or writes with a group key (step 3).
    func testEntriesMatchTheMembersDevices() throws {
        XCTAssertFalse(v.list("entries_match").isEmpty)
        throw XCTSkip("entriesMatch is not on iPhone yet: needed before step 3 (making, wrapping, rotating)")
    }

    func testThreadEnvelopeChecks() throws {
        XCTAssertFalse(v.list("thread_checks").isEmpty)
        for c in v.list("thread_checks") {
            let name = c.str("name") ?? ""
            let r = Enc.checkThreadEnvelope(try envelope(c.str("envelope") ?? ""), thread: thread, try trust("thread", thread, c), now: now)
            XCTAssertEqual(verdict(r), c.str("expect"), name)
            guard case .success(let e) = r, let p = c["parsed"] as? [String: Any] else { continue }
            XCTAssertEqual(e.tp, p.str("Tp"), name); XCTAssertEqual(e.maker, p.str("maker"), name); XCTAssertEqual(e.account, p.str("account"), name)
            XCTAssertEqual(e.prevThread, p.str("prev_thread"), name); XCTAssertEqual(e.devices, p.strs("devices"), name)
            if let f = p["for"] as? [String: Any] {
                XCTAssertEqual(e.to, Enc.ThreadFor(group: f.str("group") ?? "", gp: f.str("Gp") ?? "", n: f.int("n") ?? 0), name)
            } else { XCTAssertNil(e.to, name) }
        }
    }

    func testOpeningAThreadEnvelope() throws {
        XCTAssertFalse(v.list("thread_opens").isEmpty)
        let t = try trust("thread", thread)
        for c in v.list("thread_opens") {
            let name = c.str("name") ?? ""
            let ev = try envelope(c.str("envelope") ?? "")
            let env = try Enc.checkThreadEnvelope(ev, thread: thread, t, now: now).get()
            let by = c.dict("by")
            let how: Enc.OpenBy = try by.str("group").map { .group(try groupKey($0)) } ?? .device(secret(by.str("device") ?? ""))
            let k = try Enc.openThreadEnvelope(ev, env, by: how)
            if let x = c["expect"] as? [String: Any] {
                XCTAssertEqual(k?.ts, x.str("Ts"), name); XCTAssertEqual(k?.tp, x.str("Tp"), name)
            } else { XCTAssertNil(k, name) }
        }
    }

    func testCurrentThreadKey() throws {
        XCTAssertFalse(v.list("thread_current").isEmpty)
        let t = try trust("thread", thread)
        for c in v.list("thread_current") {
            let envs = try c.strs("envelopes").map { try Enc.checkThreadEnvelope(try envelope($0), thread: thread, t, now: now).get() }
            XCTAssertEqual(Enc.currentThreadKey(envs), c.str("expect"), c.str("name") ?? "")
        }
        XCTAssertNil(Enc.currentThreadKey([]))
    }

    func testReadingThreadMessages() throws {
        XCTAssertFalse(v.list("thread_reads").isEmpty)
        let t = try trust("thread", thread)
        for c in v.list("thread_reads") {
            let name = c.str("name") ?? ""
            let r = Enc.readThreadMessage(ts: c.str("thread_key") ?? "", try event(v.dict("thread_messages")[c.str("message") ?? ""]), thread: thread, t)
            XCTAssertEqual(verdict(r), c.str("expect"), name)
            guard case .success(let o) = r else { continue }
            let want = c.dict("rumor")
            XCTAssertEqual(o.rumor.pubkey, want.str("pubkey"), name); XCTAssertEqual(o.rumor.kind, want.int("kind"), name)
            XCTAssertEqual(o.rumor.content, want.str("content"), name); XCTAssertEqual(o.seal.pubkey, c.str("seal_signer"), name)
        }
    }
}

extension GroupKeysTests {
    /// A thread read whole, as a host's device and as a device with no key.
    func testReadingAThreadWhole() throws {
        var all = [try event(v.dict("members")["hosts"]), try event(v.dict("members")["thread"])]
        for n in ["1", "2a", "2b", "proof_forged", "not_member"] { all.append(try announcement(n)) }
        for n in ["start", "rewrap", "change", "g_without_for", "proof_other_device"] { all.append(try envelope(n)) }
        let names = ["participant", "host", "answers", "after_change", "wrong_label", "author_not_outer"]
        for n in names { all.append(try event(v.dict("thread_messages")[n])) }
        // hd2: a host's device with an entry in n = 1 and in n = 2
        let host = Enc.readThread(all, thread: thread, hosts: hosts, device: secret("hd2"), belfry: belfry, relay: relay, now: now)
        XCTAssertEqual(host.locked, 0)
        XCTAssertEqual(Set(host.rumors.map(\.content)), ["Hello hosts, I would love to come.", "Welcome! One question about your workshop.", "", "New key from here on."],
                       "the four good messages, across both thread keys; the two that fail a check are not there")
        XCTAssertEqual(host.rumors.filter { $0.kind == Forms.answers }.count, 1)
        // the participant's other device: its own entry opens the first key only
        let other = Enc.readThread(all, thread: thread, hosts: hosts, device: secret("pd2"), belfry: belfry, relay: relay, now: now)
        XCTAssertTrue(other.rumors.contains { $0.kind == Forms.answers })
        // a device with no entry anywhere reads nothing and says how many it could not open
        let none = Enc.readThread(all, thread: thread, hosts: hosts, device: secret("hd5"), belfry: belfry, relay: relay, now: now)
        XCTAssertTrue(none.rumors.isEmpty)
        XCTAssertEqual(none.locked, names.count)
        // without the relay's member lists nothing is trusted
        let blind = Enc.readThread(Array(all.dropFirst(2)), thread: thread, hosts: hosts, device: secret("hd2"), belfry: belfry, relay: relay, now: now)
        XCTAssertTrue(blind.rumors.isEmpty)
    }
}

final class FormsTests: XCTestCase {
    var v: [String: Any] = [:]
    override func setUpWithError() throws { v = try vector("forms") }
    func rumor(_ n: String) throws -> NostrEvent { try Enc.rumor(v.dict("answer_rumors").dict(n)) }

    private func same(_ f: Forms.Field, _ x: [String: Any], _ name: String) {
        XCTAssertEqual(f.id, x.str("id"), name); XCTAssertEqual(f.render.rawValue, x.str("render"), name); XCTAssertEqual(f.label, x.str("label"), name)
        XCTAssertEqual(f.required, x["required"] as? Bool, name)
        XCTAssertEqual(f.options.map { [$0.id, $0.label] }, x.list("options").map { [$0.str("id") ?? "", $0.str("label") ?? ""] }, name)
        XCTAssertEqual(f.tickets, x["tickets"] as? [String], name)
    }

    func testTheCurrentForm() throws {
        XCTAssertFalse(v.list("form_cases").isEmpty)
        for c in v.list("form_cases") {
            let name = c.str("name") ?? ""
            let evs = try c.strs("events").map { try event(v.dict("form_events")[$0]) }
            let f = Forms.currentForm(evs, eventId: v.str("event_id") ?? "", hosts: Set(c.strs("hosts")))
            guard let x = c["expect"] as? [String: Any] else { XCTAssertNil(f, name); continue }
            XCTAssertEqual(f?.id, x.str("id"), name); XCTAssertEqual(f?.author, x.str("author"), name); XCTAssertEqual(f?.coord, x.str("coord"), name)
            let want = x.list("fields")
            XCTAssertEqual(f?.fields.count, want.count, name)
            for (a, b) in zip(f?.fields ?? [], want) { same(a, b, name) }
        }
    }

    func testFieldTags() throws {
        XCTAssertFalse(v.list("field_tags").isEmpty)
        for c in v.list("field_tags") {
            let f = try XCTUnwrap(Forms.parseField(c.strs("tag")))
            same(f, c.dict("field"), f.id)
        }
        XCTAssertNil(Forms.parseField(["field", "ab", "text", "Too short an id", "[]", "{}"]))
        XCTAssertNil(Forms.parseField(["field", "name1", "text", "Wrong render", "[]", "{\"renderElement\":\"checkboxes\"}"]))
        XCTAssertNil(Forms.parseField(["field", "diet1", "option", "No options", "[]", "{}"]))
    }

    func testTheNewestAnswersAndWhatIsUnanswered() throws {
        let id = v.str("event_id") ?? ""
        XCTAssertFalse(v.list("current").isEmpty)
        for c in v.list("current") {
            let name = c.str("name") ?? ""
            let a = Forms.currentAnswers(try c.strs("rumors").map { try rumor($0) }, author: c.str("author") ?? "", eventId: id)
            guard let x = c["expect"] as? [String: Any] else { XCTAssertNil(a, name); continue }
            XCTAssertEqual(a?.id, x.str("id"), name)
            XCTAssertEqual(a?.values, x["values"] as? [String: String], name)
        }
        let first = v.list("form_cases")[0]
        let form = try XCTUnwrap(Forms.currentForm(try first.strs("events").map { try event(v.dict("form_events")[$0]) }, eventId: id, hosts: Set(first.strs("hosts"))))
        XCTAssertFalse(v.list("unanswered").isEmpty)
        for c in v.list("unanswered") {
            let r = try c.str("rumor").map { try rumor($0) }
            let a = r.flatMap { Forms.currentAnswers([$0], author: $0.pubkey, eventId: id) }
            XCTAssertEqual(Forms.unanswered(form, a), c.strs("expect"), c.str("name") ?? "")
        }
        // what a host reads: the option's label, never its id
        let a = Forms.currentAnswers([try rumor("first")], author: try rumor("first").pubkey, eventId: id)
        XCTAssertEqual(form.fields.first { $0.id == "diet1" }.flatMap { Forms.shown($0, a) }, "Vegetarian")
        XCTAssertEqual(form.fields.first { $0.id == "days" }.flatMap { Forms.shown($0, a) }, "Saturday, Sunday")
        XCTAssertNil(form.fields.first { $0.id == "story" }.flatMap { Forms.shown($0, a) })
    }
}

/// Applying from the phone on a belfry with application threads (Xavier, 23 Dec): the web page for
/// a ticket that asks anything or may; never a 9021 with words.
/// Nothing is written in an application's thread or a hosts' group, whatever the config says.
final class AppGroupWritesTests: XCTestCase {
    func testWhatIsRefused() {
        XCTAssertTrue(AppGroups.refuses(tags: Actions.seen("pod-apply-demo-7c2e").tags), "a seen mark in a thread")
        XCTAssertTrue(AppGroups.refuses(tags: [["d", "x"], ["h", "pod-hosts-demo-4b7a"]]), "a write in a hosts' group")
        // every other group, and a write in no group
        XCTAssertFalse(AppGroups.refuses(tags: Actions.seen("pod-garden-crew-8a1c").tags))
        XCTAssertFalse(AppGroups.refuses(tags: Actions.seen("general").tags))
        XCTAssertFalse(AppGroups.refuses(tags: [["p", "pod-apply-demo-7c2e"]]))
        // what stays of an older build's queue: a message with words
        XCTAssertTrue(AppGroups.keepsUnsent(kind: 9, content: "See you Sunday"))
        XCTAssertTrue(AppGroups.keepsUnsent(kind: 1111, content: "Yes"))
        XCTAssertFalse(AppGroups.keepsUnsent(kind: 9, content: "  "))
        XCTAssertFalse(AppGroups.keepsUnsent(kind: 30078, content: ""), "a seen mark")
        XCTAssertFalse(AppGroups.keepsUnsent(kind: 7, content: "👍"), "a reaction")
        XCTAssertEqual(Outbox.classify(AppGroups.notSent), .failed, "never tried again")
    }

    private func engine(_ db: Database, _ cfg: BelfryConfig = .defaults(domain: "example.org")) throws -> SyncEngine {
        SyncEngine(config: cfg, db: db, signer: try LocalSigner(secret: Keys.generateSecret()), localOnly: true,
                   attachmentsDir: URL(fileURLWithPath: NSTemporaryDirectory()))
    }

    /// The outbox takes none of it and says nothing: no item, no throw (Android 0.29.1 crashed on
    /// the refusal of a seen mark sent by opening such a group). The config plays no part.
    func testTheOutboxRefusesQuietly() throws {
        let e = try engine(try Database.memory())
        let before = e.outboxItems().count
        XCTAssertEqual(e.enqueue(Actions.seen("pod-apply-demo-9d41")), "")
        XCTAssertEqual(e.enqueue(Actions.seen("pod-hosts-demo-4b7a")), "")
        XCTAssertEqual(e.enqueue(Draft(.groups, kind: 9, content: "hello", tags: [["h", "pod-hosts-demo-4b7a"]])), "")
        XCTAssertEqual(e.outboxItems().count, before, "nothing was queued")
        // every other place still takes its writes
        XCTAssertFalse(e.enqueue(Actions.seen("general")).isEmpty)
        var cfg = BelfryConfig.defaults(domain: "example.org"); cfg.eventApplications = "thread"
        XCTAssertEqual(try engine(try Database.memory(), cfg).enqueue(Actions.seen("pod-apply-demo-7c2e")), "")
    }

    /// An older build's queue, read at the start: the message is kept as not sent, the mark is gone.
    func testWhatAnOlderBuildQueued() throws {
        let db = try Database.memory()
        let h: Tag = ["h", "pod-apply-demo-7c2e"]
        db.putOutbox(OutboxItem(localId: "local-msg", target: .groups, kind: 9, content: "See you Sunday", tags: [h], createdAt: 10))
        db.putOutbox(OutboxItem(localId: "local-seen", target: .groups, kind: 30078, content: "", tags: Actions.seen("pod-apply-demo-7c2e").tags, createdAt: 11))
        db.putOutbox(OutboxItem(localId: "local-other", target: .groups, kind: 9, content: "Hi all", tags: [["h", "general"]], createdAt: 12))
        let e = try engine(db)
        let items = Dictionary(uniqueKeysWithValues: e.outboxItems().map { ($0.localId, $0) })
        XCTAssertEqual(items["local-msg"]?.status, .failed)
        XCTAssertEqual(items["local-msg"]?.error, AppGroups.notSent)
        XCTAssertEqual(items["local-msg"]?.content, "See you Sunday", "its text is there to copy")
        XCTAssertNil(items["local-seen"], "the seen mark is dropped")
        XCTAssertEqual(items["local-other"]?.status, .queued, "another channel's message is untouched")
        XCTAssertFalse(db.outbox().contains { $0.localId == "local-seen" })
    }
}

final class EventApplyTests: XCTestCase {
    func testTheWay() {
        XCTAssertEqual(EventApply.way(threads: false), .old, "a belfry without threads keeps today's sheet")
        XCTAssertEqual(EventApply.way(threads: true), .web, "every ticket that takes applications: the web, never the old way")
        XCTAssertEqual(EventApply.words("I would love to come", threads: true), "", "an answer the old way is readable by every attendee")
        XCTAssertEqual(EventApply.words("Hello", threads: false), "Hello")
    }

    func testTheConfigSaysThreads() {
        XCTAssertEqual(BelfryConfig.parseApplications(["event_applications": "thread"]), "thread")
        XCTAssertNil(BelfryConfig.parseApplications(["event_applications": "relay"]))
        XCTAssertNil(BelfryConfig.parseApplications([:]))
    }

    func testThePage() {
        XCTAssertEqual(EventApply.page(chat: "https://chat.riverside.example", link: "garden-day")?.absoluteString, "https://chat.riverside.example/events/garden-day")
        XCTAssertEqual(EventApply.page(chat: "https://chat.riverside.example/", link: "a b")?.absoluteString, "https://chat.riverside.example/events/a%20b")
        XCTAssertNil(EventApply.page(chat: "javascript:alert(1)", link: "x"))
        XCTAssertNil(EventApply.page(chat: "https://chat.riverside.example", link: ""))
    }
}
