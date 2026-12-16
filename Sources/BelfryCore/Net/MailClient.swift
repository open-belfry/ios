import Foundation

// Mail client access (IMAP + SMTP), SPEC 19.78; server docs/imap.md (open-belfry/server). A
// member reads and sends their Belfry mail in an ordinary mail app. Off per belfry (belfry.json
// has an `imap` block only when it is on), then per member: `POST /api/v1/imap`, NIP-98.
//
// The app password is shown ONCE and is never kept: `MailClientMade` is not Codable, nothing
// here writes it anywhere, and the `unlock` password typed for a later one goes only into the
// signed request's body (never the outbox, the store, the log or Diagnostics: `onFail` notes the
// status and the error code only).

/// belfry.json `imap` (docs/imap.md §4): `{"host", "imap": 993, "smtp": 465, "submission": 587}`.
public struct MailClientConfig: Codable, Hashable, Sendable {
    public var host: String
    public var imap: Int
    public var smtp: Int
    public var submission: Int

    public init(host: String, imap: Int = 993, smtp: Int = 465, submission: Int = 587) {
        self.host = host; self.imap = imap; self.smtp = smtp; self.submission = submission
    }

    /// The block read from belfry.json; nil when it is absent or has no host (the belfry has it off).
    public static func from(_ v: Any?) -> MailClientConfig? {
        guard let o = v as? [String: Any], let h = (o["host"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              Discovery.isDomain(h) else { return nil }
        func port(_ k: String, _ d: Int) -> Int {
            let p = (o[k] as? NSNumber)?.intValue ?? d
            return (1...65535).contains(p) ? p : d
        }
        return MailClientConfig(host: h, imap: port("imap", 993), smtp: port("smtp", 465), submission: port("submission", 587))
    }
}

/// Where a mail app connects: the `server` of the API's answers.
public struct MailClientServer: Codable, Hashable, Sendable {
    public struct Port: Codable, Hashable, Sendable {
        public var port: Int
        /// "tls" or "starttls"
        public var security: String
        public init(port: Int, security: String) { self.port = port; self.security = security }
        /// "SSL/TLS", "STARTTLS"
        public var words: String { security.lowercased() == "starttls" ? "STARTTLS" : "SSL/TLS" }
    }
    public var host: String
    public var imap: Port
    public var smtp: [Port]
    public var username: String

    public init(host: String, imap: Port, smtp: [Port], username: String) {
        self.host = host; self.imap = imap; self.smtp = smtp; self.username = username
    }

    /// From belfry.json's block when the API has not answered yet.
    public static func from(config c: MailClientConfig, username: String) -> MailClientServer {
        MailClientServer(host: c.host, imap: Port(port: c.imap, security: "tls"),
                         smtp: [Port(port: c.smtp, security: "tls"), Port(port: c.submission, security: "starttls")], username: username)
    }

    static func parse(_ v: Any?) -> MailClientServer? {
        guard let o = v as? [String: Any], let host = o["host"] as? String, !host.isEmpty else { return nil }
        func port(_ v: Any?) -> Port? {
            guard let p = v as? [String: Any], let n = (p["port"] as? NSNumber)?.intValue else { return nil }
            return Port(port: n, security: p["security"] as? String ?? "tls")
        }
        let imap = port(o["imap"]) ?? Port(port: 993, security: "tls")
        let smtp = (o["smtp"] as? [Any] ?? []).compactMap(port)
        return MailClientServer(host: host, imap: imap,
                                smtp: smtp.isEmpty ? [Port(port: 465, security: "tls"), Port(port: 587, security: "starttls")] : smtp,
                                username: o["username"] as? String ?? "")
    }
}

/// One app password as `status` lists it: its id (the password's first group, not secret but
/// never shown as text), the name the member gave it, made and last used (unix seconds).
public struct MailClientPassword: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var created: Int
    public var lastUsed: Int?

    public init(id: String, name: String, created: Int, lastUsed: Int?) {
        self.id = id; self.name = name; self.created = created; self.lastUsed = lastUsed
    }
}

/// The `status` answer (nothing secret in it: it is kept for the next opening, kv `imap-status`).
public struct MailClientStatus: Codable, Hashable, Sendable {
    public var available: Bool
    public var on: Bool
    public var address: String
    public var server: MailClientServer?
    public var passwords: [MailClientPassword]
    /// One per closed group with an address the member gets a folder for: the group's address.
    public var folders: [String]
    /// When it was turned on, as this device saw it (the oldest password's date otherwise).
    public var since: Int?

    public init(available: Bool, on: Bool, address: String, server: MailClientServer?, passwords: [MailClientPassword], folders: [String], since: Int? = nil) {
        self.available = available; self.on = on; self.address = address; self.server = server
        self.passwords = passwords; self.folders = folders; self.since = since
    }

    public static func parse(_ b: [String: Any]) -> MailClientStatus {
        let pws: [MailClientPassword] = (b["passwords"] as? [Any] ?? []).compactMap { v in
            guard let p = v as? [String: Any], let id = p["id"] as? String, !id.isEmpty else { return nil }
            return MailClientPassword(id: id, name: p["name"] as? String ?? "", created: (p["created"] as? NSNumber)?.intValue ?? 0,
                                      lastUsed: (p["last_used"] as? NSNumber)?.intValue)
        }
        let on = b["on"] as? Bool ?? false
        return MailClientStatus(available: b["available"] as? Bool ?? true, on: on,
                                address: b["address"] as? String ?? b["username"] as? String ?? "",
                                server: MailClientServer.parse(b["server"]), passwords: pws,
                                folders: (b["folders"] as? [Any] ?? []).compactMap { $0 as? String },
                                since: on ? pws.map(\.created).filter { $0 > 0 }.min() : nil)
    }

    public static let off = MailClientStatus(available: true, on: false, address: "", server: nil, passwords: [], folders: [])
}

/// A password just made: shown once, then forgotten. Deliberately not Codable.
public struct MailClientMade: Hashable, Sendable {
    public let password: String
    public let name: String
    public let server: MailClientServer?
    public init(password: String, name: String, server: MailClientServer?) {
        self.password = password; self.name = name; self.server = server
    }
}

/// The words of the screens (board home/mail-client-*).
public enum MailClientWords {
    public static let suggestions = ["Thunderbird on laptop", "iPhone Mail", "Outlook at work"]
    public static let nameMax = 60

    /// A name the API takes: 1 to 60 characters once its spaces are folded (imap.py `_name`).
    public static func cleanName(_ s: String) -> String? {
        let n = s.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        return (1...nameMax).contains(n.count) ? n : nil
    }

    /// "Last used 5 min ago", "Last used 2 hours ago", "Last used yesterday", "Last used 26 Nov", "Never used".
    public static func lastUsed(_ at: Int?, now: Int, calendar: Calendar = .current) -> String {
        guard let at, at > 0 else { return "Never used" }
        let s = max(0, now - at)
        let d = Date(timeIntervalSince1970: TimeInterval(at)), n = Date(timeIntervalSince1970: TimeInterval(now))
        if s < 60 { return "Last used just now" }
        if calendar.isDate(d, inSameDayAs: n) {
            if s < 3600 { return "Last used \(s / 60) min ago" }
            let h = s / 3600
            return h == 1 ? "Last used 1 hour ago" : "Last used \(h) hours ago"
        }
        if let y = calendar.date(byAdding: .day, value: -1, to: n), calendar.isDate(d, inSameDayAs: y) { return "Last used yesterday" }
        return "Last used " + SealedWords.date(at, calendar: calendar)
    }

    /// "On since 16 Dec · only you can read it"
    public static func onLine(since: Int?, calendar: Calendar = .current) -> String {
        (since.map { "On since " + SealedWords.date($0, calendar: calendar) } ?? "On") + " · only you can read it"
    }

    /// 409 last_password (board home/mail-client-remove-last: the alert's title).
    public static let lastPassword = "This is your last password"

    /// The API's errors (docs/imap.md §4) as fixed sentences.
    public static let errors = [
        "imap_off": "This belfry has mail clients turned off.",
        "guest": "Only members can use a mail client.",
        "agent": "Only members can use a mail client.",
        "not_member": "Only members can use a mail client.",
        "already_on": "Your mail client access is on already.",
        "not_on": "Your mail client access is off.",
        "invalid": "A name is 1 to 60 characters.",
        "too_many": "You have 10 passwords already: remove one first.",
        "unknown_password": "That password is gone already.",
        "last_password": lastPassword,
        "unlock_needed": "Type a password you already use, to unlock your mailbox.",
        "wrong_unlock": "That password doesn't open your mailbox. Type one your mail clients already use.",
        "imap_unavailable": "The mail server didn't answer. Nothing was changed: try again in a moment.",
    ]
}

extension BelfryAPI {
    var imapURL: String { config.apiBase + "/imap" }

    func imapCall(_ body: [String: Any], fallback: String) async throws -> [String: Any] {
        let a = try await signed(imapURL, method: "POST", json: body)
        guard a.ok, let b = a.body else { throw BelfryAPI.fail(a, MailClientWords.errors, fallback) }
        return b
    }

    /// `status`: is it on, the passwords, the folders, where to connect.
    public func imapStatus() async throws -> MailClientStatus {
        MailClientStatus.parse(try await imapCall(["action": "status"], fallback: "Could not read your mail client access. Try again."))
    }

    /// `on`: makes the mailbox and its first password (shown once).
    public func imapOn(name: String) async throws -> MailClientMade {
        let b = try await imapCall(["action": "on", "name": name], fallback: "Mail client access could not be turned on. Try again.")
        guard let p = b["password"] as? String, !p.isEmpty else { throw ApiError("http", 200, BelfryAPI.generic) }
        return MailClientMade(password: p, name: b["name"] as? String ?? name, server: MailClientServer.parse(b["server"]))
    }

    /// `off`: deletes the mailbox and every password.
    public func imapOff() async throws {
        _ = try await imapCall(["action": "off"], fallback: "Mail client access could not be turned off. Try again.")
    }

    /// `create`: one more password; UNLOCK = one the member already has (never kept).
    public func imapCreate(name: String, unlock: String) async throws -> MailClientMade {
        let b = try await imapCall(["action": "create", "name": name, "unlock": unlock], fallback: "The password could not be made. Try again.")
        guard let p = b["password"] as? String, !p.isEmpty else { throw ApiError("http", 200, BelfryAPI.generic) }
        return MailClientMade(password: p, name: b["name"] as? String ?? name, server: nil)
    }

    /// `delete`: that mail client stops getting mail.
    public func imapDelete(id: String) async throws {
        _ = try await imapCall(["action": "delete", "id": id], fallback: "The password could not be removed. Try again.")
    }
}
