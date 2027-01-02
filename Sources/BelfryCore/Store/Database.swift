import Foundation
import SQLite3

// Local persistence (SQLite): events by id, the outbox, and a key-value table (decrypted messages,
// read marks, caches). Everything the app shows comes from here, so it opens offline and the
// outbox survives restarts. Signed-out = the file is deleted.

public final class Database: @unchecked Sendable {
    private var db: OpaquePointer?
    private let lock = NSLock()
    public let path: String

    static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    public init(path: String) throws {
        self.path = path
        guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK else {
            throw BelfryError.invalid("cannot open the local database")
        }
        try exec("PRAGMA busy_timeout=5000")
        try exec("PRAGMA journal_mode=WAL")
        try exec("PRAGMA synchronous=NORMAL")
        try exec("CREATE TABLE IF NOT EXISTS events (id TEXT PRIMARY KEY, kind INTEGER, created_at INTEGER, json TEXT NOT NULL)")
        try exec("CREATE INDEX IF NOT EXISTS events_kind ON events(kind, created_at)")
        try exec("CREATE TABLE IF NOT EXISTS outbox (local_id TEXT PRIMARY KEY, created_at INTEGER, json TEXT NOT NULL)")
        try exec("CREATE TABLE IF NOT EXISTS kv (key TEXT PRIMARY KEY, value TEXT NOT NULL)")
    }

    /// An in-memory database (tests, demo).
    public static func memory() throws -> Database { try Database(path: ":memory:") }

    deinit { sqlite3_close(db) }

    /// For good: what is still under way reads and writes nothing more (its file is about to be copied).
    public func close() {
        lock.lock(); defer { lock.unlock() }
        guard db != nil else { return }
        sqlite3_exec(db, "PRAGMA wal_checkpoint(TRUNCATE)", nil, nil, nil)
        sqlite3_close_v2(db)
        db = nil
    }

    private func exec(_ sql: String) throws {
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else {
            throw BelfryError.invalid("database: " + String(cString: sqlite3_errmsg(db)))
        }
    }

    /// False: SQLite refused it (the disk is full, the file is locked or closed).
    @discardableResult
    private func run(_ sql: String, _ binds: [Any?], _ row: ((OpaquePointer) -> Void)? = nil) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard db != nil else { return false }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return false }
        defer { sqlite3_finalize(stmt) }
        for (i, b) in binds.enumerated() {
            let idx = Int32(i + 1)
            switch b {
            case let s as String: sqlite3_bind_text(stmt, idx, s, -1, Database.transient)
            case let n as Int: sqlite3_bind_int64(stmt, idx, Int64(n))
            default: sqlite3_bind_null(stmt, idx)
            }
        }
        var step = sqlite3_step(stmt)
        while step == SQLITE_ROW { row?(stmt!); step = sqlite3_step(stmt) }
        return step == SQLITE_DONE
    }

    private static func text(_ stmt: OpaquePointer, _ col: Int32) -> String {
        guard let c = sqlite3_column_text(stmt, col) else { return "" }
        return String(cString: c)
    }

    private static func utf8Data(_ stmt: OpaquePointer, _ col: Int32) -> Data? {
        guard let ptr = sqlite3_column_blob(stmt, col) else { return nil }
        let len = Int(sqlite3_column_bytes(stmt, col))
        return Data(bytesNoCopy: UnsafeMutableRawPointer(mutating: ptr), count: len, deallocator: .none)
    }

    // ---- events ---------------------------------------------------------------------------------

    /// Stores the events it does not have yet; returns those that were new (none when the write failed).
    @discardableResult
    public func add(_ events: [NostrEvent]) -> [NostrEvent] { insert(events) ?? [] }

    /// Stores EVENTS, all or none. False: nothing was written (the disk is full, the file is locked).
    public func write(_ events: [NostrEvent]) -> Bool { insert(events) != nil }

    private func insert(_ events: [NostrEvent]) -> [NostrEvent]? {
        lock.lock(); defer { lock.unlock() }
        guard db != nil, sqlite3_exec(db, "BEGIN", nil, nil, nil) == SQLITE_OK else { return nil }
        var fresh = [NostrEvent](), stmt: OpaquePointer?
        var ok = sqlite3_prepare_v2(db, "INSERT OR IGNORE INTO events (id, kind, created_at, json) VALUES (?, ?, ?, ?)", -1, &stmt, nil) == SQLITE_OK
        for e in events where ok {
            sqlite3_reset(stmt)
            sqlite3_bind_text(stmt, 1, e.id, -1, Database.transient)
            sqlite3_bind_int64(stmt, 2, Int64(e.kind))
            sqlite3_bind_int64(stmt, 3, Int64(e.createdAt))
            sqlite3_bind_text(stmt, 4, e.json, -1, Database.transient)
            ok = sqlite3_step(stmt) == SQLITE_DONE
            if ok, sqlite3_changes(db) > 0 { fresh.append(e) }
        }
        sqlite3_finalize(stmt)
        if ok, sqlite3_exec(db, "COMMIT", nil, nil, nil) == SQLITE_OK { return fresh }
        sqlite3_exec(db, "ROLLBACK", nil, nil, nil) // no harm when SQLite did it already
        return nil
    }

    /// Tests: the disk is full (the file may not grow), or has room again.
    func full(_ on: Bool) { run("PRAGMA max_page_count=\(on ? 1 : 1_073_741_823)", []) }

    public func allEvents() -> [NostrEvent] {
        var out = [NostrEvent]()
        let decoder = JSONDecoder()
        run("SELECT json FROM events ORDER BY rowid", []) { s in
            if let data = Database.utf8Data(s, 0), let e = try? decoder.decode(NostrEvent.self, from: data) { out.append(e) }
        }
        return out
    }

    public func events(kind: Int) -> [NostrEvent] {
        var out = [NostrEvent]()
        let decoder = JSONDecoder()
        run("SELECT json FROM events WHERE kind = ?", [kind]) { s in
            if let data = Database.utf8Data(s, 0), let e = try? decoder.decode(NostrEvent.self, from: data) { out.append(e) }
        }
        return out
    }

    // ---- outbox ---------------------------------------------------------------------------------

    public func putOutbox(_ item: OutboxItem) {
        guard let data = try? JSONEncoder().encode(item) else { return }
        run("INSERT OR REPLACE INTO outbox (local_id, created_at, json) VALUES (?, ?, ?)", [item.localId, item.createdAt, String(decoding: data, as: UTF8.self)])
    }

    public func deleteEvent(_ id: String) { run("DELETE FROM events WHERE id = ?", [id]) }

    public func deleteEvents(_ ids: [String]) {
        guard !ids.isEmpty else { return }
        lock.lock()
        guard db != nil else { lock.unlock(); return }
        sqlite3_exec(db, "BEGIN", nil, nil, nil)
        var stmt: OpaquePointer?
        sqlite3_prepare_v2(db, "DELETE FROM events WHERE id = ?", -1, &stmt, nil)
        for id in ids {
            sqlite3_reset(stmt)
            sqlite3_bind_text(stmt, 1, id, -1, Database.transient)
            sqlite3_step(stmt)
        }
        sqlite3_finalize(stmt)
        sqlite3_exec(db, "COMMIT", nil, nil, nil)
        lock.unlock()
    }

    public func dropOutbox(_ localId: String) { run("DELETE FROM outbox WHERE local_id = ?", [localId]) }

    public func outbox() -> [OutboxItem] {
        var out = [OutboxItem]()
        let decoder = JSONDecoder()
        run("SELECT json FROM outbox ORDER BY created_at", []) { s in
            if let data = Database.utf8Data(s, 0), let item = try? decoder.decode(OutboxItem.self, from: data) { out.append(item) }
        }
        return out
    }

    // ---- key-value --------------------------------------------------------------------------------

    /// False: VALUE is not on the disk (refused, or it can't be written down); what was there stays.
    @discardableResult
    public func set<T: Encodable>(_ key: String, _ value: T) -> Bool {
        guard let data = try? JSONEncoder().encode(value) else { return false }
        return run("INSERT OR REPLACE INTO kv (key, value) VALUES (?, ?)", [key, String(decoding: data, as: UTF8.self)])
    }

    public func setBatch(_ pairs: [(String, Data)]) {
        guard !pairs.isEmpty else { return }
        lock.lock()
        guard db != nil else { lock.unlock(); return }
        sqlite3_exec(db, "BEGIN", nil, nil, nil)
        var stmt: OpaquePointer?
        sqlite3_prepare_v2(db, "INSERT OR REPLACE INTO kv (key, value) VALUES (?, ?)", -1, &stmt, nil)
        for (key, data) in pairs {
            sqlite3_reset(stmt)
            sqlite3_bind_text(stmt, 1, key, -1, Database.transient)
            let str = String(decoding: data, as: UTF8.self)
            sqlite3_bind_text(stmt, 2, str, -1, Database.transient)
            sqlite3_step(stmt)
        }
        sqlite3_finalize(stmt)
        sqlite3_exec(db, "COMMIT", nil, nil, nil)
        lock.unlock()
    }

    public func get<T: Decodable>(_ key: String, as type: T.Type = T.self) -> T? {
        var text: String?
        run("SELECT value FROM kv WHERE key = ?", [key]) { s in text = Database.text(s, 0) }
        guard let text else { return nil }
        return try? JSONDecoder().decode(T.self, from: Data(text.utf8))
    }

    /// The first column of each row SQL gives, as text. False: it could not be read to the end.
    func eachRow(_ sql: String, _ f: (String) -> Void) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard db != nil else { return false }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return false }
        defer { sqlite3_finalize(stmt) }
        while true {
            let r = sqlite3_step(stmt)
            if r == SQLITE_ROW { f(Database.text(stmt, 0)) } else { return r == SQLITE_DONE }
        }
    }

    public func remove(_ key: String) { run("DELETE FROM kv WHERE key = ?", [key]) }
}
