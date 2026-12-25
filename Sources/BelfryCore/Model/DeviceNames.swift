import Foundation

// My devices by name and time (Xavier, 2026-11-30, on Who can read this: "List of devices should
// allow me to remove them. Also show date time not only date and make sure it records and says
// what device it is."). One rule for every list of my sessions; never "A device".

public enum DeviceNames {
    /// A session with no name at all (the lead, Encrypted v44).
    public static let unknown = "An unnamed app"

    /// A session's name: what the device said it is (`device`), else its app's name, where the
    /// web chat's names read "Chat in a browser" ("Chat", and the older "chat.<domain>" /
    /// "apps.<domain>/chat", which may end with " · Safari on iPhone": then "Chat in Safari on iPhone").
    public static func of(device: String?, app: String) -> String {
        if let d = device?.trimmingCharacters(in: .whitespacesAndNewlines), !d.isEmpty { return d }
        let a = app.trimmingCharacters(in: .whitespacesAndNewlines)
        if a.isEmpty { return unknown }
        if a.lowercased() == "chat" { return "Chat in a browser" }
        if let m = chatRx.first(a) {
            let rest = (m[2] ?? "").trimmingCharacters(in: .whitespaces)
            return rest.isEmpty ? "Chat in a browser" : "Chat in " + rest
        }
        return a
    }

    /// "chat.belfry.sh", "apps.belfry.sh/chat", each maybe followed by " · <browser> on <device>".
    static let chatRx = Rx("^(chat\\.[^\\s/·]+|apps\\.[^\\s/·]+/chat)\\s*(?:·\\s*(.*))?$", .caseInsensitive)
}

public extension SessionInfo {
    /// The session's name in every list (DeviceNames.of).
    var displayName: String { DeviceNames.of(device: device, app: applicationName) }
}

/// What GET /me/sessions says: my devices, and my sign-ins on the community's website.
public struct MySessions: Sendable {
    public let sessions: [SessionInfo]
    /// nil: this belfry doesn't tell them yet.
    public let websites: [WebsiteSignIn]?

    public init(sessions: [SessionInfo], websites: [WebsiteSignIn]?) { self.sessions = sessions; self.websites = websites }

    /// Every key ever named a website sign-in: KNOWN and those of this answer. One that stands in
    /// `sessions` too stays one: no card, no Share, no key pack (belfry-encryption, 2026-12-25).
    public func websiteKeys(known: Set<String>) -> Set<String> { known.union((websites ?? []).map(\.clientPubkey)) }
}

/// One of my sign-ins on the community's website (ENC-112). Its key can stand on my encryption
/// list, but it only reads application threads: no card, never my earlier messages.
public struct WebsiteSignIn: Hashable, Sendable, Codable, Identifiable {
    public let clientPubkey: String
    public let website: String
    public let device: String
    public let createdAt: Int
    public let lastActivity: Int?
    public var id: String { clientPubkey }

    public init(clientPubkey: String, website: String, device: String, createdAt: Int, lastActivity: Int?) {
        self.clientPubkey = clientPubkey; self.website = website; self.device = device; self.createdAt = createdAt; self.lastActivity = lastActivity
    }

    /// "Chrome on Mac, on opensourcevillage.org"
    public var name: String {
        let d = device.isEmpty ? "A browser" : device
        return website.isEmpty ? d + ", on the website" : d + ", on " + website
    }

    static func list(_ v: Any?) -> [WebsiteSignIn]? {
        guard let rows = v as? [[String: Any]] else { return nil }
        func line(_ v: Any?, _ n: Int) -> String {
            ((v as? String) ?? "").split(whereSeparator: \.isWhitespace).joined(separator: " ").sliceUnits(n)
        }
        return rows.compactMap { o in
            guard let k = o["client_pubkey"] as? String, isHex64(k) else { return nil }
            return WebsiteSignIn(clientPubkey: k, website: line(o["website"], 80), device: line(o["device"], 60),
                                 createdAt: (o["created_at"] as? NSNumber)?.intValue ?? 0, lastActivity: (o["last_activity"] as? NSNumber)?.intValue)
        }
    }
}

/// What the card about a device new on my list shows (ENC-112).
public enum DeviceCard: Equatable, Sendable {
    /// Named by my sessions: Share earlier messages, or Remove.
    case named(String)
    /// The belfry was asked and names it nowhere: Remove only.
    case unnamed
    /// Not asked yet, or no answer: nothing is said about it.
    case asking
    /// A sign-in on the website: no card at all.
    case website

    public static let noName = "A device this app can't name"

    public static func of(_ key: String, names: [String: String], websites: Set<String>, answered: Set<String>) -> DeviceCard {
        if websites.contains(key) { return .website }
        if let n = names[key] { return .named(n) }
        return answered.contains(key) ? .unnamed : .asking
    }

    /// Seconds until a key nobody named is asked for again, after N times.
    public static func gap(_ n: Int) -> TimeInterval { n <= 1 ? 60 : n == 2 ? 300 : 1800 }
}

/// One row of a list of my devices (UI-67, open-belfry/server f2865df): Me › Devices and Who can
/// read this build their rows here, from the same sessions list, so the two never differ.
public struct DeviceRow: Hashable, Sendable, Identifiable {
    public enum Kind: String, Hashable, Sendable { case phone, tablet, computer, agent }
    /// The session's bunker key, else the device key (a signed-out device, an agent).
    public let id: String
    public let name: String
    public let kind: Kind
    public let this: Bool
    public let agent: Bool
    /// The one second line: last seen.
    public let line: String
    /// The session to end with the trash (nil: a signed-out device, an agent).
    public let session: String?
    /// The device key in my encryption list, when known.
    public let device: String?
    /// A sign-in on the community's website: ended by its key (`id`).
    public let website: Bool

    public init(id: String, name: String, kind: Kind, this: Bool, agent: Bool, line: String, session: String?, device: String?, website: Bool = false) {
        self.website = website
        self.id = id; self.name = name; self.kind = kind; self.this = this; self.agent = agent; self.line = line; self.session = session; self.device = device
    }

    /// The red trash: every device but this one, when there is something to remove it with.
    public var removable: Bool { !this && (session != nil || agent || website) }
}

public enum DeviceRows {
    public static let signedOut = "A signed-out device"
    public static let noLonger = "No longer signed in"
    public static let neverUsed = "Never used"

    /// Word for word (the lead, Encrypted v44, n-enc-ui67, all three platforms): "Active now"
    /// (5 minutes), "Active 12 minutes ago" / "Active 2 hours ago" (today), "Active yesterday at
    /// 9:05", "Active 26 Nov at 23:35" (older), "Never used".
    public static func line(lastActivity at: Int?, this: Bool, now: Int, calendar: Calendar = .current) -> String {
        if this { return "Active now" }
        guard let at else { return neverUsed }
        let s = max(0, now - at)
        if s < 300 { return "Active now" }
        let d = Date(timeIntervalSince1970: TimeInterval(at)), n = Date(timeIntervalSince1970: TimeInterval(now))
        if calendar.isDate(d, inSameDayAs: n) {
            if s < 3600 { return "Active \(s / 60) minutes ago" }
            let h = s / 3600
            return h == 1 ? "Active 1 hour ago" : "Active \(h) hours ago"
        }
        if let y = calendar.date(byAdding: .day, value: -1, to: n), calendar.isDate(d, inSameDayAs: y) { return "Active yesterday at " + clock(at, calendar) }
        return "Active " + SealedWords.date(at, calendar: calendar) + " at " + clock(at, calendar)
    }

    /// "9:05", "23:35"
    static func clock(_ at: Int, _ calendar: Calendar) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = calendar
        f.timeZone = calendar.timeZone
        f.dateFormat = "H:mm"
        return f.string(from: Date(timeIntervalSince1970: TimeInterval(at)))
    }

    static func kind(_ name: String) -> DeviceRow.Kind {
        let n = name.lowercased()
        if n.contains("ipad") || n.contains("tablet") { return .tablet }
        if n.contains("iphone") || n.contains("pixel") || n.contains("phone") || n.contains("android") || n.contains("galaxy") { return .phone }
        return .computer
    }

    static func row(_ s: SessionInfo, mySession: String?, now: Int) -> DeviceRow {
        let this = s.bunkerPubkey == mySession
        let name = s.displayName
        return DeviceRow(id: s.bunkerPubkey, name: name, kind: kind(name), this: this, agent: false,
                         line: line(lastActivity: SessionInfo.time(s.lastActivity), this: this, now: now), session: s.bunkerPubkey, device: s.clientPubkey)
    }

    static func row(_ w: WebsiteSignIn, now: Int) -> DeviceRow {
        DeviceRow(id: w.clientPubkey, name: w.name, kind: kind(w.device), this: false, agent: false,
                  line: line(lastActivity: w.lastActivity, this: false, now: now), session: nil, device: w.clientPubkey, website: true)
    }

    /// An agent never shows "Active …" (the lead, Encrypted v48, n-enc-ui67): "Your agent · access
    /// given 2 Oct", the day its owner gave it access; no chip; the trash stays.
    static func agentRow(_ a: (key: String, name: String, since: Int?)) -> DeviceRow {
        DeviceRow(id: a.key, name: a.name, kind: .agent, this: false, agent: true,
                  line: "Your agent" + (a.since.map { " · access given " + SealedWords.date($0) } ?? ""), session: nil, device: a.key)
    }

    /// Me › Devices: every session of mine (this one first), my sign-ins on the website, then my agents.
    public static func forSessions(_ sessions: [SessionInfo], websites: [WebsiteSignIn] = [], mySession: String?, agents: [(key: String, name: String, since: Int?)] = [], now: Int) -> [DeviceRow] {
        let rows = sessions.map { row($0, mySession: mySession, now: now) }
        return rows.filter(\.this) + rows.filter { !$0.this } + websites.map { row($0, now: now) } + agents.map(agentRow)
    }

    /// Who can read this: the devices of my encryption list, each by its session (matched by its
    /// device key); one with no session is "A signed-out device". Sessions that aren't chat
    /// devices (the setup page) never show here: only listed devices do. This device first.
    public static func forList(devices: [String], thisDevice: String, thisName: String, sessions: [SessionInfo], websites: [WebsiteSignIn] = [], mySession: String?,
                               agents: [(key: String, name: String, since: Int?)] = [], now: Int) -> [DeviceRow] {
        let rows: [DeviceRow] = devices.map { d in
            if let s = sessions.first(where: { $0.clientPubkey == d }) {
                let r = row(s, mySession: mySession, now: now)
                return d == thisDevice && !r.this ? DeviceRow(id: r.id, name: r.name, kind: r.kind, this: true, agent: false, line: "Active now", session: r.session, device: d) : r
            }
            if d == thisDevice { return DeviceRow(id: d, name: thisName, kind: kind(thisName), this: true, agent: false, line: "Active now", session: mySession, device: d) }
            if let w = websites.first(where: { $0.clientPubkey == d }) { return row(w, now: now) }
            return DeviceRow(id: d, name: signedOut, kind: .computer, this: false, agent: false, line: noLonger, session: nil, device: d)
        }
        return rows.filter(\.this) + rows.filter { !$0.this } + agents.map(agentRow)
    }
}

/// The device's model ("iPhone 15 Pro") from its hardware identifier ("iPhone16,1"): what the app
/// will send for its session (the server part follows), never the device's own name, which often
/// holds its owner's name. Unknown identifiers give the family ("iPhone", "iPad").
public enum DeviceModel {
    public static func name(identifier: String) -> String {
        if let n = names[identifier] { return n }
        if identifier.hasPrefix("iPad") { return "iPad" }
        if identifier.hasPrefix("iPod") { return "iPod touch" }
        return "iPhone"
    }

    static let names: [String: String] = [
        "iPhone12,1": "iPhone 11", "iPhone12,3": "iPhone 11 Pro", "iPhone12,5": "iPhone 11 Pro Max",
        "iPhone12,8": "iPhone SE", "iPhone14,6": "iPhone SE",
        "iPhone13,1": "iPhone 12 mini", "iPhone13,2": "iPhone 12", "iPhone13,3": "iPhone 12 Pro", "iPhone13,4": "iPhone 12 Pro Max",
        "iPhone14,4": "iPhone 13 mini", "iPhone14,5": "iPhone 13", "iPhone14,2": "iPhone 13 Pro", "iPhone14,3": "iPhone 13 Pro Max",
        "iPhone14,7": "iPhone 14", "iPhone14,8": "iPhone 14 Plus", "iPhone15,2": "iPhone 14 Pro", "iPhone15,3": "iPhone 14 Pro Max",
        "iPhone15,4": "iPhone 15", "iPhone15,5": "iPhone 15 Plus", "iPhone16,1": "iPhone 15 Pro", "iPhone16,2": "iPhone 15 Pro Max",
        "iPhone17,3": "iPhone 16", "iPhone17,4": "iPhone 16 Plus", "iPhone17,1": "iPhone 16 Pro", "iPhone17,2": "iPhone 16 Pro Max",
        "iPhone17,5": "iPhone 16e",
        "iPhone18,3": "iPhone 17", "iPhone18,1": "iPhone 17 Pro", "iPhone18,2": "iPhone 17 Pro Max", "iPhone18,4": "iPhone Air",
    ]
}
