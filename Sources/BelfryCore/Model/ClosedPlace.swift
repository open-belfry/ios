import Foundation

// An account signed out elsewhere (docs/encrypted.md §16.6; SPEC 19.113): everything it kept lies in a
// folder of its own ("closed/<id>"), out of the list of accounts and of every place an earlier version
// looks: going back to one neither opens it nor clears it.

public struct ClosedPlace: Codable, Hashable, Sendable, Identifiable {
    public let id: String
    /// What it was called, for its screen.
    public var entry: AccountEntry
    public var why: RemovedDevice.Why
    /// Messages of mine that had not gone when it closed.
    public var unsent: Int?
    public init(id: String = Crypto.random(8).hex, entry: AccountEntry, why: RemovedDevice.Why) { self.id = id; self.entry = entry; self.why = why }

    /// The account of PUBKEY in the belfry DOMAIN names (NAMES: its other names) is this one.
    public func opens(for pubkey: String?, domain: String, names: Set<String>) -> Bool {
        pubkey != nil && entry.pubkey == pubkey && entry.isIn(domain, names: names)
    }

    public static func folder(_ support: URL, _ id: String) -> URL { support.appendingPathComponent("closed", isDirectory: true).appendingPathComponent(id, isDirectory: true) }
    public static func database(_ support: URL, _ id: String) -> URL { folder(support, id).appendingPathComponent("db.sqlite") }
    private static let parts = ["", "-wal", "-shm"]
    /// Of a session that is gone: not brought back.
    static let ofTheSession: Set<String> = ["belfry-push-token-registered", "belfry-session-private"]

    /// KEY of SLOT as it is called in slot TO; nil: not one of SLOT's.
    public static func rename(_ key: String, from slot: String, to: String) -> String? {
        guard AccountPlace.slot(ofKey: key) == slot else { return nil }
        if key.hasPrefix("belfry-draft") { return (to.isEmpty ? "belfry-draft:" : "belfry-draft@\(to):") + key.drop { $0 != ":" }.dropFirst() }
        return AccountList.defaultsKey(slot.isEmpty ? key : String(key.dropLast(slot.count + 1)), slot: to)
    }

    /// Copies what the account in SLOT keeps under SUPPORT (its database closed) and in SETTINGS into the
    /// folder of ID. Throws when any of it could not be copied: then nothing may be removed. Returns how
    /// many messages of mine have not gone.
    @discardableResult
    public static func putAway(_ id: String, slot: String, domain: String, support: URL, settings: [String: Any]) throws -> Int {
        var unsent = 0
        let fm = FileManager.default, dir = folder(support, id)
        try? fm.removeItem(at: dir)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let from = support.appendingPathComponent(AccountList.dbName(domain: domain, slot: slot))
        for p in parts where fm.fileExists(atPath: from.path + p) {
            try fm.copyItem(atPath: from.path + p, toPath: database(support, id).path + p)
        }
        if fm.fileExists(atPath: database(support, id).path) {
            let db = try Database(path: database(support, id).path)
            defer { db.close() }
            guard let said = db.fileMentions() else { throw BelfryError.invalid("the database can't be read to its end") }
            try copyFiles(support.appendingPathComponent("attachments"), dir.appendingPathComponent("attachments")) { AccountPlace.speaks(said, of: $0) }
            unsent = db.outbox().filter { $0.dm == nil && $0.target == .groups && [9, 1111].contains($0.kind) }.count
                + (db.get("dm-items", as: [Dm].self) ?? []).filter { $0.mine && $0.sharedBy == nil && [14, 1301, DmFiles.kind].contains($0.kind) && ($0.pending == true || $0.failed != nil) }.count
        }
        let rec = support.appendingPathComponent(AccountPlace.folder("recordings", slot: slot))
        if fm.fileExists(atPath: rec.path) { try fm.copyItem(at: rec, to: dir.appendingPathComponent("recordings")) }
        var mine = [String: Any]()
        for (k, v) in settings { if let n = rename(k, from: slot, to: ""), !ofTheSession.contains(n) { mine[n] = v } }
        try PropertyListSerialization.data(fromPropertyList: mine, format: .binary, options: 0).write(to: dir.appendingPathComponent("settings.plist"))
        return unsent
    }

    /// Copies it all to SLOT (emptied), for a session of DOMAIN. Returns the settings to keep there. The
    /// folder stays until the new session is stored.
    public static func bringBack(_ id: String, slot: String, domain: String, support: URL) throws -> [String: Any] {
        let fm = FileManager.default, dir = folder(support, id)
        let to = support.appendingPathComponent(AccountList.dbName(domain: domain, slot: slot))
        for p in parts {
            if fm.fileExists(atPath: to.path + p) { try fm.removeItem(atPath: to.path + p) }
            if fm.fileExists(atPath: database(support, id).path + p) { try fm.copyItem(atPath: database(support, id).path + p, toPath: to.path + p) }
        }
        try copyFiles(dir.appendingPathComponent("attachments"), support.appendingPathComponent("attachments")) { _ in true }
        let rec = dir.appendingPathComponent("recordings"), recTo = support.appendingPathComponent(AccountPlace.folder("recordings", slot: slot))
        if fm.fileExists(atPath: rec.path) {
            try? fm.removeItem(at: recTo)
            try fm.copyItem(at: rec, to: recTo)
        }
        guard let data = try? Data(contentsOf: dir.appendingPathComponent("settings.plist")),
              let kept = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { return [:] }
        var out = [String: Any]()
        for (k, v) in kept { if let n = rename(k, from: "", to: slot) { out[n] = v } }
        return out
    }

    /// The files of FROM and of its folders "dm" and "mail" that TAKE wants, those TO lacks.
    private static func copyFiles(_ from: URL, _ to: URL, _ take: (String) -> Bool) throws {
        let fm = FileManager.default
        for sub in ["", "dm", "mail"] {
            let a = sub.isEmpty ? from : from.appendingPathComponent(sub), b = sub.isEmpty ? to : to.appendingPathComponent(sub)
            let names = ((try? fm.contentsOfDirectory(atPath: a.path)) ?? []).filter { !(sub.isEmpty && ["dm", "mail"].contains($0)) && take($0) }
            if names.isEmpty { continue }
            try fm.createDirectory(at: b, withIntermediateDirectories: true)
            for n in names where !fm.fileExists(atPath: b.appendingPathComponent(n).path) {
                try fm.copyItem(at: a.appendingPathComponent(n), to: b.appendingPathComponent(n))
            }
        }
    }
}
