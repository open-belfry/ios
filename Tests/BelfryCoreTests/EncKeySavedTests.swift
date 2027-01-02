import SQLite3
import XCTest
@testable import BelfryCore

private func sk(_ name: String) -> Data { Crypto.sha256(Data(("belfry-vector:" + name).utf8)) }

/// A new key is on the phone before anything is encrypted with it (the lead, 2027-01-02): a database that
/// refuses the write, two saves at once, two sends at once in a new conversation.
final class EncKeySavedTests: XCTestCase {
    var v: [String: Any] = [:]
    var K: [String: String] = [:]
    var file = ""

    override func setUpWithError() throws {
        v = try vector("encrypted")
        K = (v["keys"] as? [String: String]) ?? [:]
        file = NSTemporaryDirectory() + "keys-\(UUID().uuidString).sqlite"
    }
    override func tearDown() { for e in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: file + e) } }

    /// Sam on d2, his store in a file: another connection can make it refuse.
    func sam(_ db: Database? = nil, only: Bool = true) throws -> (SyncEngine, EncEngine) {
        var cfg = BelfryConfig.defaults(domain: "example.org")
        cfg.belfryKey = v.str("belfry")
        cfg.encryptedFormat = 3
        let e = SyncEngine(config: cfg, db: try db ?? Database(path: file), signer: try LocalSigner(secret: sk("sam")), localOnly: only,
                           attachmentsDir: URL(fileURLWithPath: NSTemporaryDirectory()))
        _ = e.add(try ["L1", "L2", "L3", "LC1"].map { try event(v.dict("lists").dict("valid").dict($0)["event"]) }, verify: false)
        let enc = EncEngine(engine: e, deviceSecret: sk("d2"))
        enc.assumeRead = true
        return (e, enc)
    }
    /// SQL on the same file from outside: SQLite itself then refuses what the app writes.
    func outside(_ sql: String) throws {
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(file, &db), SQLITE_OK)
        defer { sqlite3_close(db) }
        XCTAssertEqual(sqlite3_exec(db, sql, nil, nil, nil), SQLITE_OK, String(cString: sqlite3_errmsg(db)))
    }
    func refuseKeys() throws { try outside("CREATE TRIGGER refuse BEFORE INSERT ON kv WHEN NEW.key = 'enc-keys' BEGIN SELECT RAISE(ABORT, 'full'); END") }
    func allowKeys() throws { try outside("DROP TRIGGER refuse") }

    func rumor(_ text: String, to people: [String]) -> NostrEvent {
        Enc.withId(NostrEvent(pubkey: K["sam"]!, createdAt: Int.now, kind: 14, tags: people.map { ["p", $0] }, content: text))
    }
    func onDisk(_ e: SyncEngine) -> Set<String> { Set((e.db.get("enc-keys", as: [EncEngine.KeyRec].self) ?? []).map(\.held.K)) }
    /// What my own copy of a message names its key by: the key's alias for me.
    func named(_ events: [NostrEvent]) -> Set<String> { Set(events.filter { $0.kind == Enc.msg && $0.hasTag("p", K["sam"]!) }.compactMap(Enc.named)) }
    func namesOnDisk(_ e: SyncEngine) -> Set<String> { Set(onDisk(e).map { Enc.alias($0, K["sam"]!) }) }

    func testSetSaysWhetherItWrote() throws {
        let db = try Database(path: file)
        XCTAssertTrue(db.set("enc-keys", ["a"]))
        try refuseKeys()
        XCTAssertFalse(db.set("enc-keys", ["b"]), "a refused write says yes")
        XCTAssertEqual(db.get("enc-keys", as: [String].self), ["a"], "what was there stays")
        XCTAssertTrue(db.set("another", 1))
        XCTAssertFalse(db.set("another", Double.nan), "what can't be written down says yes")
        db.close()
        XCTAssertFalse(db.set("another", 2), "a closed store says yes")
    }

    func testNothingIsEncryptedWithAKeyThatWasNotWritten() async throws {
        let (e, enc) = try sam()
        let lina = K["lina"]!
        try refuseKeys()
        do {
            _ = try await enc.encrypt(rumor("Bread?", to: [lina]), people: [lina])
            XCTFail("encrypted with a key that is not on the phone")
        } catch let h as EncEngine.Held { XCTAssertEqual(h, .notSaved) }
        XCTAssertEqual(enc.keyCount, 0, "the key is used by the next send")
        XCTAssertEqual(onDisk(e), [])
        try allowKeys()
        let made = try await enc.encrypt(rumor("Bread?", to: [lina]), people: [lina])
        let out = try XCTUnwrap(made)
        XCTAssertEqual(named(out.events), namesOnDisk(e), "its key is on the phone")
        XCTAssertEqual(out.events.filter { $0.kind == Enc.key }.count, 2, "its envelopes go with it")
    }

    /// The same through the conversation, as a person sends: the text stays, and it goes once the write works.
    /// (Not `localOnly`, which encrypts nothing; never started, so what is queued stays there.)
    func testASendIsHeldAndGoesOnceTheWriteWorks() async throws {
        let (e, enc) = try sam(only: false)
        defer { e.stop() }
        let lina = K["lina"]!, conv = "n:" + lina
        let d = DirectMessages(engine: e)
        d.enc = enc
        try refuseKeys()
        try await d.send("Bread on Saturday?", in: conv)
        let held = try XCTUnwrap(d.thread(conv).first { $0.mine })
        XCTAssertEqual(held.text, "Bread on Saturday?")
        XCTAssertEqual(held.failed, EncEngine.Held.notSaved.errorDescription)
        XCTAssertTrue(d.heldByEncryption(held), "not tried again like any held send")
        // no key, no message, no older form of one; whatever else the engine has to say may wait there
        let others = e.outboxItems().map { ($0.dm, $0.signed?.kind ?? $0.kind) }
        XCTAssertFalse(others.contains { $0.0 == held.rid || [Enc.key, Enc.msg, 14, 13, 1059].contains($0.1) }, "something of it is on its way: \(others.map(\.1))")
        print("outbox while held: kinds \(others.map(\.1))")
        try allowKeys()
        d.retryHeld()
        // (its key's envelopes are queued first, one by one: until the message itself is there too)
        for _ in 0..<100 where named(e.outboxItems().filter { $0.dm == held.rid }.compactMap(\.signed)).isEmpty { try await Task.sleep(nanoseconds: 50_000_000) }
        let sent = e.outboxItems().filter { $0.dm == held.rid }.compactMap(\.signed)
        XCTAssertFalse(sent.isEmpty, "the write works again, and it did not go")
        XCTAssertEqual(named(sent), namesOnDisk(e))
        XCTAssertNil(d.item(held.rid)?.failed)
    }

    /// Two sends at once in a new conversation: one key, and it was on the disk when each came back.
    func testTwoSendsAtOnceUseOneKey() async throws {
        for _ in 0..<20 {
            let (e, enc) = try sam(try Database.memory())
            let lina = K["lina"]!
            let used = try await withThrowingTaskGroup(of: Set<String>.self) { g -> Set<String> in
                for i in 0..<6 {
                    let r = rumor("Message \(i)", to: [lina])
                    g.addTask {
                        let out = try await enc.encrypt(r, people: [lina])
                        let ks = self.named(out?.events ?? [])
                        XCTAssertEqual(ks.count, 1)
                        XCTAssertTrue(ks.isSubset(of: self.namesOnDisk(e)), "used before it was written")
                        return ks
                    }
                }
                var all = Set<String>()
                for try await ks in g { all.formUnion(ks) }
                return all
            }
            XCTAssertEqual(used.count, 1, "two keys for one conversation")
            XCTAssertEqual(enc.keyCount, 1)
            XCTAssertEqual(namesOnDisk(e), used)
        }
    }

    /// Saves at once, from several conversations and from what goes out: the newest copy is the one left.
    func testSavesAtOnceLeaveTheNewestCopy() async throws {
        for _ in 0..<20 {
            let (e, enc) = try sam(try Database.memory())
            let lina: String = K["lina"]!, belfry = try XCTUnwrap(v["belfry"] as? String)
            try await withThrowingTaskGroup(of: Void.self) { g in
                for people in [[lina], [], [belfry], [lina, belfry]] as [[String]] {
                    let r = rumor("To \(people.count)", to: people)
                    g.addTask {
                        let out = try await enc.encrypt(r, people: people)
                        for x in (out?.events ?? []) where x.kind == Enc.key { enc.confirmed(x.id) }
                    }
                }
                try await g.waitForAll()
            }
            XCTAssertEqual(enc.keyCount, 4)
            let left = e.db.get("enc-keys", as: [EncEngine.KeyRec].self) ?? []
            XCTAssertEqual(left.count, 4, "a key held and not on the disk: an older copy was written last")
            XCTAssertTrue(left.allSatisfy { $0.unconfirmed == nil }, "an older copy was written last")
        }
    }

    /// How long a save takes with many keys, and how long another thread then waits for the keys themselves.
    func testASaveHoldsNobodyUp() throws {
        let e = try sam().0
        let recs = (0..<500).map { i -> EncEngine.KeyRec in
            let nk = Enc.newKey()
            return .init(held: Enc.HeldKey(K: nk.K, k: nk.k, conv: "g:group-\(i)", mine: true, lists: String(repeating: "a", count: 64), group: true, at: Int.now))
        }
        e.db.set("enc-keys", recs)
        let enc = EncEngine(engine: e, deviceSecret: sk("d2"))
        XCTAssertEqual(enc.keyCount, 500)
        var saves = [Double](), waits = [Double]()
        for _ in 0..<5 {
            let done = expectation(description: "saved")
            var ran = false
            let l = NSLock()
            DispatchQueue.global().async {
                let t = Date()
                enc.groupBeforeOut(recs[0].held.K) // changes nothing, and saves
                saves.append(Date().timeIntervalSince(t) * 1000)
                l.withLock { ran = true }
                done.fulfill()
            }
            var worst = 0.0
            while !l.withLock({ ran }) { let t = Date(); _ = enc.keyCount; worst = max(worst, Date().timeIntervalSince(t) * 1000) }
            wait(for: [done], timeout: 10)
            waits.append(worst)
        }
        print("perf: 500 keys saved in \(saves.map { String(format: "%.1f", $0) }.joined(separator: ", ")) ms; the keys waited for at most \(waits.map { String(format: "%.2f", $0) }.joined(separator: ", ")) ms meanwhile")
        XCTAssertLessThan(waits.min()!, 5, "reading a key waits for the disk")
    }
}
