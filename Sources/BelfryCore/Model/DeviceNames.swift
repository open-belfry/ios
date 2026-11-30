import Foundation

// My devices by name and time (Xavier, 2026-11-30, on Who can read this: "List of devices should
// allow me to remove them. Also show date time not only date and make sure it records and says
// what device it is."). One rule for every list of my sessions; never "A device".

public enum DeviceNames {
    /// A device in my encryption list that no session of mine names (signed out, or not read yet).
    public static let unknown = "Unknown device"

    /// A session's name: what the device said it is (`device`), else its app's name, where the
    /// web chat's names read "Chat in a browser" ("Chat", and the older "chat.<domain>" /
    /// "apps.<domain>/chat", which may end with " · Safari on iPhone": then "Chat in Safari on iPhone").
    public static func of(device: String?, app: String) -> String {
        if let d = device?.trimmingCharacters(in: .whitespacesAndNewlines), !d.isEmpty { return d }
        let a = app.trimmingCharacters(in: .whitespacesAndNewlines)
        if a.isEmpty { return unknown }
        if a.lowercased() == "chat" { return "Chat in a browser" }
        if let m = chatRx.firstMatch(a) {
            let rest = m.count > 2 ? m[2].trimmingCharacters(in: .whitespaces) : ""
            return rest.isEmpty ? "Chat in a browser" : "Chat in " + rest
        }
        return a
    }

    /// "chat.belfry.sh", "apps.belfry.sh/chat", each maybe followed by " · <browser> on <device>".
    static let chatRx = Rx("^(chat\\.[^\\s/·]+|apps\\.[^\\s/·]+/chat)\\s*(?:·\\s*(.*))?$", "i")
}

public extension SessionInfo {
    /// The session's name in every list (DeviceNames.of).
    var displayName: String { DeviceNames.of(device: device, app: applicationName) }
}

public extension SealedWords {
    /// "24 Nov, 14:32"; "24 Nov 2025, 14:32" in another year than NOW's.
    static func dateTime(_ at: Int, now: Int, calendar: Calendar = .current) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = calendar
        f.timeZone = calendar.timeZone
        let d = Date(timeIntervalSince1970: TimeInterval(at))
        let sameYear = calendar.component(.year, from: d) == calendar.component(.year, from: Date(timeIntervalSince1970: TimeInterval(now)))
        f.dateFormat = sameYear ? "d MMM, HH:mm" : "d MMM yyyy, HH:mm"
        return f.string(from: d)
    }

    /// "Active now", "Active 5 min ago", "Active 3 h ago", "Active 2 days ago", "Active on 2 Nov".
    static func active(_ at: Int, now: Int, calendar: Calendar = .current) -> String {
        let s = max(0, now - at)
        if s < 120 { return "Active now" }
        if s < 3600 { return "Active \(s / 60) min ago" }
        if s < 86400 { return "Active \(s / 3600) h ago" }
        if s < 30 * 86400 { return s < 2 * 86400 ? "Active yesterday" : "Active \(s / 86400) days ago" }
        return "Active on " + date(at, calendar: calendar)
    }

    /// One of my devices: "Signed in 24 Nov, 14:32 · Active 5 min ago" from its session (this
    /// device: "Active now"); without a session, "Added 24 Nov, 14:32" from the encryption list.
    static func deviceLine(signedIn: Int?, active at: Int?, added: Int, this: Bool, now: Int, calendar: Calendar = .current) -> String {
        var bits = [String]()
        if let s = signedIn { bits.append("Signed in " + dateTime(s, now: now, calendar: calendar)) }
        else if added > 0 { bits.append("Added " + dateTime(added, now: now, calendar: calendar)) }
        if this { bits.append("Active now") } else if let a = at { bits.append(active(a, now: now, calendar: calendar)) }
        return bits.joined(separator: " · ")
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
