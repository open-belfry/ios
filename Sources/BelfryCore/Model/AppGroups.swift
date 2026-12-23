import Foundation

// The groups the belfry makes for an event's applications, as people see them (EV-94, Xavier
// 2026-12-18; web src/core/appgroups.ts): "<Name>'s application to <event>" and "Hosts of <event>".
// Worked out on the device from the application's records (mine: GET /me/applications; an event I
// host: GET /events/<link>/applications), kept on the device and never written to the group: the
// relay serves a private group's name to every member of the belfry (encrypted.md §22), so the name
// on the relay stays "Application" / "Hosts". Until the record is known the group has no name here.
public struct AppGroup: Codable, Hashable, Sendable {
    public enum Kind: String, Codable, Sendable { case thread, hosts }
    public var kind: Kind
    /// The event: its d, its link and the title the record gave.
    public var d: String
    public var link: String
    public var title: String
    /// A thread: whose application it is, and the name the belfry gave for them.
    public var applicant: String?
    public var person: String?

    public init(kind: Kind, d: String, link: String, title: String, applicant: String? = nil, person: String? = nil) {
        self.kind = kind; self.d = d; self.link = link; self.title = title; self.applicant = applicant; self.person = person
    }
}

public enum AppGroups {
    static let thread = Rx("^pod-apply-[a-z0-9-]{4,40}$")
    static let hosts = Rx("^pod-hosts-[a-z0-9-]{4,40}$")
    public static func isThread(_ id: String) -> Bool { thread.test(id) }
    public static func isHosts(_ id: String) -> Bool { hosts.test(id) }
    /// A group of these kinds by its id (the relay's name of it is never shown).
    public static func isAppGroup(_ id: String) -> Bool { id.hasPrefix("pod-apply-") || id.hasPrefix("pod-hosts-") }

    /// Nothing is written from this phone in an application's thread or a hosts' group
    /// (event-applications.md): what is written there is sealed with the thread's key or the
    /// hosts' key, which this phone does not make or use yet (steps 2 and 3). Without this the
    /// ordinary private-group path would make a key of its own and wrap it for every member's
    /// devices one by one (ENC-26 forbids that for hosts), for a seen mark or a receipt nobody
    /// asked to send. Whatever the belfry's config says (the lead, 23 Dec; Android's rule): only
    /// belfries with application threads make these ids, and a config not read yet must not open
    /// a way to write.
    public static func refuses(tags: [Tag]) -> Bool {
        guard let h = tags.first(where: { $0.count > 1 && $0[0] == "h" })?[1] else { return false }
        return isAppGroup(h)
    }
    /// What an older build left queued there: a message the person wrote stays, shown as not sent
    /// (its text to copy, Discard); everything else (seen marks, receipts, reactions) is dropped.
    public static func keepsUnsent(kind: Int, content: String) -> Bool {
        [9, 10, 11, 12, 1111].contains(kind) && !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
    /// The fixed reason an unsent message there carries (a final refusal: never tried again).
    public static let notSent = "blocked: answer in the web chat for now"

    /// What one record says: its thread and its hosts' group. MINE: the record is my own application
    /// (the applicant is ME); EVENT: the event the list was asked for (an older belfry gives its d alone).
    public static func take(_ raw: Any?, mine: Bool, me: String, event: (d: String, link: String, title: String)? = nil,
                            known: [String: AppGroup] = [:]) -> [String: AppGroup] {
        guard let r = raw as? [String: Any], let t = r["thread"] as? String, isThread(t),
              let h = r["hosts"] as? String, isHosts(h) else { return [:] }
        let ev = r["event"] as? [String: Any]
        let d = event?.d ?? (ev?["d"] as? String) ?? (r["event"] as? String) ?? ""
        guard !d.isEmpty else { return [:] }
        let link = event?.link ?? (ev?["link"] as? String) ?? d
        let title = String((event?.title ?? (ev?["title"] as? String) ?? "").prefix(200))
        let person = ((r["person"] as? [String: Any])?["name"] as? String).map { String($0.prefix(100)) }
        let key = (r["pubkey"] as? String).flatMap { isHex64($0) ? $0 : nil }
        let applicant = mine ? me : key ?? known[t]?.applicant
        return [t: AppGroup(kind: .thread, d: d, link: link, title: title, applicant: applicant,
                            person: mine ? nil : person ?? known[t]?.person),
                h: AppGroup(kind: .hosts, d: d, link: link, title: title)]
    }

    /// The name people read. PROFILE: the applicant's own name when their profile is on the device ("" = not).
    public static func name(_ g: AppGroup, me: String, profile: String = "") -> String {
        let ev = g.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "an event" : g.title
        if g.kind == .hosts { return "Hosts of \(ev)" }
        if let a = g.applicant, a == me { return "Your application to \(ev)" }
        let given = (g.person ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let who = !profile.isEmpty ? profile : !given.isEmpty ? given : "Someone"
        return "\(who)’s application to \(ev)"
    }
}

/// EV-96: what an application's group and a hosts' group say about themselves.
public enum AppGroupWords {
    public static func lines(hosts: Bool, event: String, who: String, mine: Bool) -> String {
        let ev = event.isEmpty ? "this event" : event
        if hosts { return "This group is for the co-hosts of \(ev)." }
        if mine { return "You applied to \(ev). This group is for the co-hosts of this event to talk privately with you." }
        let name = who.isEmpty ? "Someone" : who
        return "\(name) applied to \(ev). This group is for the co-hosts of this event to talk privately with the applicant."
    }
}

/// A group's hashtags (CH-123, Xavier 21 Dec): `["t", word]` on its metadata (39000 / 9002; the
/// belfry's `/group-meta` `tags` for a steward by role). Lower case, no `#`, spaces as `-`, at most
/// 30 characters each and 10 in all. Every member of the belfry can read them, a private group's too.
public enum GroupTags {
    public static let max = 10
    public static let length = 30
    public static let note = "Every member can see these tags."
    /// The chip of application threads (EV-94); never on the wire.
    public static let applications = "applications"

    public static func word(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        while s.hasPrefix("#") { s.removeFirst() }
        s = s.split(whereSeparator: { $0.isWhitespace }).joined(separator: "-")
        return String(s.prefix(length))
    }
    public static func clean(_ raw: [String]) -> [String] {
        var seen = Set<String>(), out = [String]()
        for r in raw {
            let w = word(r)
            if w.isEmpty || !seen.insert(w).inserted { continue }
            out.append(w)
            if out.count == max { break }
        }
        return out
    }
    /// What a person typed in the settings' field: words apart by commas (or new lines).
    public static func typed(_ text: String) -> [String] {
        clean(text.split(whereSeparator: { $0 == "," || $0.isNewline }).map(String.init))
    }
    public static func field(_ tags: [String]) -> String { tags.joined(separator: ", ") }

    /// The Groups screen's chips after All: Applications when there is one, then the other tags in
    /// use, the most used first (then by name). TAGS: each listed group's tags.
    public static func chips(_ tags: [[String]]) -> [String] {
        var n = [String: Int]()
        for t in tags { for w in Set(t) { n[w, default: 0] += 1 } }
        let rest = n.keys.filter { $0 != applications }.sorted { (n[$0]!, $1) > (n[$1]!, $0) }
        return (n[applications] != nil ? [applications] : []) + rest
    }
    public static func title(_ tag: String) -> String { tag == applications ? "Applications" : "#" + tag }
}

extension Derive {
    /// The tags a group is filtered by: its own (CH-123), and for an application's thread
    /// "applications" and its event's link, for a hosts' group its event's link (EV-94: worked out
    /// here, never on the wire).
    public func groupTags(_ g: Group) -> [String] {
        guard AppGroups.isAppGroup(g.id) else { return g.tags }
        let ev = ctx.appGroups[g.id].map { GroupTags.word($0.link) } ?? ""
        return (AppGroups.isThread(g.id) ? [GroupTags.applications] : []) + (ev.isEmpty ? [] : [ev])
    }
    /// "in <event>" of an application's thread or a hosts' group (EV-97); nil while the record is not known.
    public func appGroupEvent(_ id: String) -> AppGroup? {
        guard AppGroups.isAppGroup(id), let r = ctx.appGroups[id], !r.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return r
    }
}
