import Foundation
import XCTest
@testable import BelfryCore

/// Tests for the core local-first, WebSocket/AUTH, outbox, and multi-server push fundamentals.
final class FundamentalsTests: XCTestCase {
    private final class FailingSigner: Signer, @unchecked Sendable {
        let pubkey: String
        init(pubkey: String = String(repeating: "a", count: 64)) { self.pubkey = pubkey }
        func sign(_ t: EventTemplate) async throws -> NostrEvent { throw BelfryError.signer("timeout: the signer did not answer") }
        func nip44Encrypt(peer: String, plaintext: String) async throws -> String { throw BelfryError.signer("timeout: the signer did not answer") }
        func nip44Decrypt(peer: String, payload: String) async throws -> String { throw BelfryError.signer("timeout: the signer did not answer") }
    }

    private final class Frames: @unchecked Sendable {
        let lock = NSLock()
        var list = [String]()
        func add(_ s: String) { lock.lock(); list.append(s); lock.unlock() }
        var all: [String] { lock.lock(); defer { lock.unlock() }; return list }
    }

    private func tempDB(_ tag: String = "fund") throws -> (Database, String) {
        let path = NSTemporaryDirectory() + "belfry-\(tag)-\(UUID().uuidString).sqlite"
        return (try Database(path: path), path)
    }

    func testRefilterKeepsEncFiltersAfterAuth() async throws {
        let (db, _) = try tempDB("refilter")
        let me = try LocalSigner(secret: Keys.generateSecret())
        let e = SyncEngine(config: .defaults(domain: "example.org"), db: db, signer: me, localOnly: true,
                           attachmentsDir: URL(fileURLWithPath: NSTemporaryDirectory()))
        e.encFilters = { t in
            t == .main ? [["kinds": [Enc.list, Enc.key, Enc.msg], "#p": [me.pubkey], "limit": 2000]] : []
        }
        let r = Relay(url: "wss://relay.example.org")
        let frames = Frames()
        r.testSink = { frames.add($0) }
        e.wireAnswers(r, .main)
        e.subscribe(.main, r)
        r.receiveForTest(#"["AUTH","chal-enc"]"#)
        var authId: String?
        for _ in 0..<100 where authId == nil {
            if let f = frames.all.first(where: { $0.hasPrefix("[\"AUTH\"") }),
               let arr = JSON.parse(f) as? [Any], let ev = arr.last as? [String: Any] { authId = ev["id"] as? String }
            else { try await Task.sleep(nanoseconds: 20_000_000) }
        }
        r.receiveForTest("[\"OK\",\"\(try XCTUnwrap(authId))\",true,\"\"]")
        let reqs = frames.all.filter { $0.hasPrefix("[\"REQ\",\"live-main\"") || $0.hasPrefix("[\"REQ\",\"live-main~") }
        XCTAssertEqual(reqs.count, 2)
        XCTAssertTrue(reqs[1].contains("\(Enc.msg)"), "refilter after AUTH must retain encFilters")
    }

    func testFailedAuthDoesNotLeaveSocketUp() async throws {
        let r = Relay(url: "wss://relay.example.org")
        r.authSigner = FailingSigner()
        r.testSink = { _ in }
        r.receiveForTest(#"["AUTH","chal-fail"]"#)
        for _ in 0..<50 where r.state == .auth {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertEqual(r.state, .down)
        XCTAssertFalse(r.isUp)
    }

    func testIncomingRelayEventsBatchAndFlushOnEOSE() throws {
        let (db, _) = try tempDB("batch")
        let me = try LocalSigner(secret: Keys.generateSecret())
        let e = SyncEngine(config: .defaults(domain: "example.org"), db: db, signer: me, localOnly: true,
                           attachmentsDir: URL(fileURLWithPath: NSTemporaryDirectory()))
        let r = Relay(url: "wss://groups.example.org")
        r.testSink = { _ in }
        e.wireAnswers(r, .groups)
        let ev1 = try me.signNow(EventTemplate(kind: 9, content: "one", tags: [["h", "general"]], createdAt: 1_800_000_001))
        let ev2 = try me.signNow(EventTemplate(kind: 9, content: "two", tags: [["h", "general"]], createdAt: 1_800_000_002))
        r.receiveForTest("[\"EVENT\",\"live-groups\",\(ev1.json)]")
        r.receiveForTest("[\"EVENT\",\"live-groups\",\(ev2.json)]")
        r.receiveForTest(#"["EOSE","live-groups"]"#)
        let ids = Set(e.snapshot().map(\.id))
        XCTAssertTrue(ids.contains(ev1.id))
        XCTAssertTrue(ids.contains(ev2.id))
    }

    func testOutboxPassIncrementalCallbacks() async {
        let a = OutboxItem(localId: "a", target: .groups, kind: 9, content: "1", tags: [["h", "general"]], createdAt: 1)
        let b = OutboxItem(localId: "b", target: .groups, kind: 9, content: "2", tags: [["h", "garden"]], createdAt: 2)
        var events = [String]()
        let result = await OutboxPass.run([a, b], onSent: { item, _ in
            events.append("sent:" + item.localId)
        }, onUpdate: { item in
            events.append("update:" + item.localId)
        }) { item in
            events.append("start:" + item.localId)
            return item.localId == "a" ? .ok(nil) : .error("timeout: relay")
        }
        XCTAssertEqual(events, ["start:a", "sent:a", "start:b", "update:b"])
        XCTAssertEqual(result.sent.map(\.item.localId), ["a"])
        XCTAssertEqual(result.items.map(\.localId), ["b"])
    }

    /// The outbox race (the lead, 2026-12-08): an item replaced or cancelled during a pass.
    private func signedEngine(_ tag: String) throws -> (SyncEngine, LocalSigner) {
        let (db, _) = try tempDB(tag)
        let me = try LocalSigner(secret: Keys.generateSecret())
        return (SyncEngine(config: .defaults(domain: "example.org"), db: db, signer: me, localOnly: true,
                           attachmentsDir: URL(fileURLWithPath: NSTemporaryDirectory())), me)
    }

    /// Queued without a flush of its own (enqueueSigned starts one), so the test's flush is the only pass.
    private func queue(_ e: SyncEngine, _ me: LocalSigner, _ text: String, _ at: Int) throws -> String {
        let ev = try me.signNow(EventTemplate(kind: 9, content: text, tags: [["h", "general"]], createdAt: at))
        let item = OutboxItem(target: .groups, kind: ev.kind, content: ev.content, tags: ev.tags, createdAt: ev.createdAt, signed: ev, dm: nil)
        e.put(item, fresh: true)
        return item.localId
    }

    func testOutboxSkipsAnItemCancelledBeforeItsTurn() async throws {
        let (e, me) = try signedEngine("race-skip")
        let a = try queue(e, me, "a", 1_800_000_001)
        let b = try queue(e, me, "b", 1_800_000_002)
        let seen = Box<[String]>([])
        // A's send cancels B (a switch flipped back): B is never sent
        e.reseal = { item in
            seen.value.append(item.localId)
            if item.localId == a { e.cancel(b) }
            return nil
        }
        let sent = Box<[String]>([])
        e.onSent = { item, _ in sent.value.append(item.localId) }
        await e.flush()
        XCTAssertEqual(seen.value, [a])
        XCTAssertEqual(sent.value, [a])
        XCTAssertTrue(e.outboxItems().isEmpty)
        XCTAssertEqual(e.log.all().first { $0.id == b }?.state, .cancelled)
    }

    func testOutboxNeverWritesBackAnItemCancelledWhileSending() async throws {
        let (e, me) = try signedEngine("race-back")
        let a = try queue(e, me, "a", 1_800_000_001)
        e.reseal = { _ in
            e.cancel(a)
            throw BelfryError.relay("timeout: the relay did not answer")
        }
        await e.flush()
        XCTAssertTrue(e.outboxItems().isEmpty, "a cancelled item came back")
        XCTAssertTrue(e.db.outbox().isEmpty, "a cancelled item came back in SQLite")
        XCTAssertEqual(e.log.all().first { $0.id == a }?.state, .cancelled)
    }

    func testOutboxItemCancelledAfterItWentReadsAsSent() async throws {
        let (e, me) = try signedEngine("race-sent")
        let a = try queue(e, me, "a", 1_800_000_001)
        e.reseal = { _ in e.cancel(a); return nil }
        await e.flush()
        XCTAssertTrue(e.outboxItems().isEmpty)
        XCTAssertEqual(e.log.all().first { $0.id == a }?.state, .done)
    }

    func testSelfEncryptedOutboxItemSurvivesOfflineAndEncryptsAtFlushTime() async throws {
        let (db, path) = try tempDB("selfenc")
        let me = try LocalSigner(secret: Keys.generateSecret())
        let down = SyncEngine(config: .defaults(domain: "example.org"), db: db, signer: FailingSigner(pubkey: me.pubkey), localOnly: true,
                              attachmentsDir: URL(fileURLWithPath: NSTemporaryDirectory()))
        let plain = Pins.serialize(["general", "garden"])
        let lid = down.enqueueEncryptedToMe(Draft(.main, kind: 30078, content: plain, tags: [["d", Pins.d]]))
        XCTAssertFalse(lid.isEmpty)
        await down.flush()
        // signer failed: item stays queued in SQLite and plaintext is excluded from snapshot
        XCTAssertEqual(down.outboxItems().count, 1)
        XCTAssertFalse(down.snapshot().contains { $0.id == lid })
        // next launch with working signer: loads from SQLite, encrypts to me, and publishes
        let up = SyncEngine(config: .defaults(domain: "example.org"), db: try Database(path: path), signer: me, localOnly: true,
                            attachmentsDir: URL(fileURLWithPath: NSTemporaryDirectory()))
        XCTAssertEqual(up.outboxItems().count, 1)
        XCTAssertEqual(up.outboxItems().first?.encryptToMe, true)
        await up.flush()
        XCTAssertTrue(up.outboxItems().isEmpty)
        let published = try XCTUnwrap(up.snapshot().first { $0.kind == 30078 && $0.hasTag("d", Pins.d) })
        XCTAssertNotEqual(published.content, plain)
        let decrypted = try await me.nip44Decrypt(peer: me.pubkey, payload: published.content)
        XCTAssertEqual(decrypted, plain)
    }

    func testDmWrapSurvivesOfflineAndWrapsAtFlushTime() async throws {
        let (db, path) = try tempDB("dmwrap")
        let me = try LocalSigner(secret: Keys.generateSecret())
        let ana = try LocalSigner(secret: Keys.generateSecret())
        let down = SyncEngine(config: .defaults(domain: "example.org"), db: db, signer: FailingSigner(pubkey: me.pubkey), localOnly: true,
                              attachmentsDir: URL(fileURLWithPath: NSTemporaryDirectory()))
        let dmsDown = DirectMessages(engine: down)
        try await dmsDown.send("Queued offline", in: "n:" + ana.pubkey)
        await down.flush()
        // bubble stays in local store and both wraps stay queued in SQLite outbox even when signer is down
        XCTAssertEqual(dmsDown.thread("n:" + ana.pubkey).map(\.text), ["Queued offline"])
        XCTAssertEqual(Set(down.outboxItems().compactMap(\.wrapTo)), Set([ana.pubkey, me.pubkey]))
        // back online / after restart: wraps via signer and delivers cleanly
        let up = SyncEngine(config: .defaults(domain: "example.org"), db: try Database(path: path), signer: me, localOnly: true,
                            attachmentsDir: URL(fileURLWithPath: NSTemporaryDirectory()))
        let dmsUp = DirectMessages(engine: up)
        await up.flush()
        XCTAssertTrue(up.outboxItems().isEmpty)
        await dmsUp.process()
        XCTAssertEqual(dmsUp.thread("n:" + ana.pubkey).map(\.text), ["Queued offline"])
    }

    func testDmReactionIsOptimisticOffline() async throws {
        let (db, _) = try tempDB("dmreact")
        let me = try LocalSigner(secret: Keys.generateSecret())
        let ana = try LocalSigner(secret: Keys.generateSecret())
        let up = SyncEngine(config: .defaults(domain: "example.org"), db: db, signer: me, localOnly: true,
                            attachmentsDir: URL(fileURLWithPath: NSTemporaryDirectory()))
        let dms = DirectMessages(engine: up)
        try await dms.demoDM(from: ana, text: "Hello", at: Int.now - 10)
        await dms.process()
        let msg = try XCTUnwrap(dms.thread("n:" + ana.pubkey).first)
        // react with a failing signer on a reopened engine: reaction still applies locally and queues in outbox
        let down = SyncEngine(config: .defaults(domain: "example.org"), db: db, signer: FailingSigner(pubkey: me.pubkey), localOnly: true,
                              attachmentsDir: URL(fileURLWithPath: NSTemporaryDirectory()))
        let dmsDown = DirectMessages(engine: down)
        try await dmsDown.react("🔥", on: msg)
        XCTAssertEqual(dmsDown.chips(msg.rid).map(\.emoji), ["🔥"])
        XCTAssertEqual(Set(down.outboxItems().compactMap(\.wrapTo)), Set([ana.pubkey, me.pubkey]))
    }

    /// CH-134, CH-135: a comment on a private to-do is reacted to (k 2103), and a private link reads
    /// by what this device holds: never the message's words, and the same sentence for what isn't here.
    func testPrivateLinksAndCommentReactions() async throws {
        let (db, _) = try tempDB("private-links")
        let me = try LocalSigner(secret: Keys.generateSecret()), ana = try LocalSigner(secret: Keys.generateSecret())
        let e = SyncEngine(config: .defaults(domain: "example.org"), db: db, signer: me, localOnly: true,
                           attachmentsDir: URL(fileURLWithPath: NSTemporaryDirectory()))
        let dms = DirectMessages(engine: e), conv = "n:" + ana.pubkey, d = Derive(events: [], context: WorldContext(me: me.pubkey, domain: "example.org"))
        try await dms.demoDM(from: ana, text: "The secret word", at: Int.now - 10)
        await dms.process()
        let msg = try XCTUnwrap(dms.thread(conv).first)
        let shown = dms.refShown(.dmMessage(msg.rid), d)
        XCTAssertEqual(shown.open, .dmMessage(msg.rid))
        XCTAssertFalse([shown.name, shown.title, shown.line, shown.about].contains { $0.contains("secret") }, "a link's box shows a private message's words")
        XCTAssertEqual(References.target(d.privateMessageURL(msg.rid), domain: "example.org"), .dmMessage(msg.rid))
        XCTAssertFalse(d.privateMessageURL(msg.rid).contains(ana.pubkey), "the link names who the conversation is with")

        let people = dms.todoPeople(conv)
        let made = ConvTodos.create(title: "Bring the ladder", people: people, me: me.pubkey, at: Int.now - 5)
        try await dms.sendTodo(made, conv: conv)
        try await dms.sendTodo(ConvTodos.remark(made.id, text: "By eight", people: people, me: me.pubkey, at: Int.now - 4), conv: conv)
        let c = try XCTUnwrap(dms.todo(made.id)?.todo.comments.first)
        XCTAssertEqual(dms.todo(made.id)?.conv, conv)
        XCTAssertEqual(References.target(d.privateTodoURL(made.id, comment: c.id), domain: "example.org"), .dmTodo(task: made.id, comment: c.id))
        XCTAssertEqual(dms.refShown(.dmTodo(task: made.id, comment: c.id), d).line, "To-do in a private conversation · Nobody on it yet")
        try await dms.react("🔥", onComment: c, conv: conv)
        XCTAssertEqual(dms.chips(c.id).map(\.emoji), ["🔥"])
        try await dms.react("🔥", onComment: c, conv: conv)
        XCTAssertEqual(dms.chips(c.id), [], "a second tap takes it back")
        XCTAssertTrue(DmReactions.addTags(message: c.id, author: c.author, participants: people, me: me.pubkey, kind: ConvTodos.comment).contains(["k", "2103"]))

        // not here: a message and a to-do read exactly the same
        let no = String(repeating: "7", count: 64)
        let a = dms.refShown(.dmMessage(no), d), b = dms.refShown(.dmTodo(task: no, comment: nil), d)
        XCTAssertEqual(a, b)
        XCTAssertEqual(a.line, References.privateMissing)
        XCTAssertNil(a.open)
    }

    func testProfileAvatarAttachmentUpdatesPictureField() async throws {
        let (db, _) = try tempDB("avatar")
        let me = try LocalSigner(secret: Keys.generateSecret())
        let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("belfry-att-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let attFile = "av1.jpg"
        try Data([0xff, 0xd8, 0xff]).write(to: dir.appendingPathComponent(attFile))
        let e = SyncEngine(config: .defaults(domain: "example.org"), db: db, signer: me, localOnly: true, attachmentsDir: dir)
        let draft = Actions.saveProfile(current: [:], name: "Ada", about: "Hi", nip05: "ada@example.org", picture: "file:///local.jpg")
        e.enqueue(draft, attachments: [Attachment(file: attFile, name: "avatar.jpg", mime: "image/jpeg", size: 3)])
        await e.flush()
        let ev = try XCTUnwrap(e.snapshot().first { $0.kind == 0 && $0.pubkey == me.pubkey })
        let obj = try XCTUnwrap(JSON.parse(ev.content) as? [String: Any])
        XCTAssertEqual(obj["name"] as? String, "Ada")
        XCTAssertEqual(obj["picture"] as? String, "https://demo.belfry.sh/avatar-\(attFile).jpg")
        XCTAssertFalse(ev.tags.contains { $0.first == "imeta" })
    }

    func testPushScopedThreadIdAndSettingsCodable() throws {
        let c = PushContent(domain: "Belfry.SH", type: "mention", title: "#general", body: "hi", channel: "general", event: nil, from: nil, url: nil)
        XCTAssertEqual(c.threadId, "general")
        XCTAssertEqual(c.scopedThreadId(slot: ""), "belfry.sh|general")
        XCTAssertEqual(c.scopedThreadId(slot: "a2"), "belfry.sh:a2|general")
        var s = NotificationSettings()
        s.dms = false
        s.channels["general"] = "all"
        let encoded = try JSONEncoder().encode(s)
        let decoded = try JSONDecoder().decode(NotificationSettings.self, from: encoded)
        XCTAssertEqual(decoded, s)
    }
}

/// A value a test's closure can change.
final class Box<T>: @unchecked Sendable { var value: T; init(_ v: T) { value = v } }
