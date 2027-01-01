import Foundation

// An event read from its web page (EV-122, EV-61; the server's docs/event-details.md): the belfry
// fetches the page, this app never does. Everything in the answer is plain text, cut short; the picture
// only from the belfry's own address. The call's address is never in it: `online` says there is one.

public struct EventDetails: Hashable, Sendable {
    /// The page, https: where it led, else what was typed.
    public let url: String
    public let title: String
    public var allDay = false
    /// Timed: unix seconds. nil: the page gives no date (or `startDate` has it).
    public var start: Int?
    public var end: Int?
    /// All day: ISO dates, the last day included.
    public var startDate = ""
    public var endDate: String?
    /// The page's own zone (an IANA name), when it gave one.
    public var zone: String?
    public var place = ""
    public var online = false
    public var picture: String?
    public var description = ""

    public var dated: Bool { allDay ? !startDate.isEmpty : start != nil }
    /// "repaircafe.org": all that is ever shown of the address.
    public var site: String { EventDetails.site(url) }
    public static func site(_ url: String) -> String {
        let h = URL(string: url)?.host?.lowercased() ?? ""
        return h.hasPrefix("www.") ? String(h.dropFirst(4)) : h
    }

    static let day = Rx("^\\d{4}-\\d\\d-\\d\\d$")
    static let offset = Rx("(Z|[+-]\\d\\d:?\\d\\d)$")

    /// What was typed or pasted as an address the belfry may be asked for; nil: not one.
    public static func address(_ typed: String) -> String? {
        var t = typed.jsTrim()
        guard !t.isEmpty, !t.contains(where: \.isWhitespace), t.utf8.count <= 2000 else { return nil }
        if t.lowercased().hasPrefix("http://") { t = "https://" + t.dropFirst(7) }
        else if !t.lowercased().hasPrefix("https://") { t = "https://" + t }
        guard let u = URL(string: t), let h = u.host, h.contains("."), !h.hasPrefix("."), !h.hasSuffix("."), u.user == nil, u.port == nil || u.port == 443 else { return nil }
        return t
    }

    /// The answer, checked; nil: nothing usable. HERE: the zone of a time the page gave without one.
    public static func parse(_ o: [String: Any], asked: String, api: String, here: TimeZone) -> EventDetails? {
        func line(_ v: Any?, _ n: Int) -> String {
            (v as? String ?? "").components(separatedBy: .whitespacesAndNewlines.union(.controlCharacters)).filter { !$0.isEmpty }.joined(separator: " ").sliceUnits(n)
        }
        let title = line(o["title"], 200)
        guard !title.isEmpty else { return nil }
        let led = (o["url"] as? String).flatMap { $0.lowercased().hasPrefix("https://") ? address($0) : nil }
        var d = EventDetails(url: led ?? asked, title: title)
        d.zone = (o["timezone"] as? String).flatMap { TimeZone(identifier: $0) != nil ? $0 : nil }
        d.allDay = o["all_day"] as? Bool == true
        let from = o["starts_at"] as? String ?? "", to = o["ends_at"] as? String ?? ""
        if d.allDay {
            if day.test(from) { d.startDate = from }
            if day.test(to), !d.startDate.isEmpty, to > from { d.endDate = to }
        } else {
            let z = d.zone.flatMap { TimeZone(identifier: $0) } ?? here
            d.start = moment(from, z)
            if let s = d.start, let e = moment(to, z), e > s { d.end = e }
        }
        let p = o["place"] as? [String: Any] ?? [:]
        let name = line(p["name"], 300), at = line(p["address"], 300)
        d.place = name.isEmpty || at.lowercased().hasPrefix(name.lowercased()) ? at : at.isEmpty ? name : name + ", " + at
        d.online = o["online"] as? Bool == true
        d.picture = OutsideProfile.ownPicture(o["image"], api: api)
        d.description = (o["description"] as? String ?? "").jsTrim().sliceUnits(4001)
        return d
    }

    /// An exact moment with an offset; without one the wall clock in ZONE.
    static func moment(_ s: String, _ zone: TimeZone) -> Int? {
        guard s.utf8.count >= 16, s.utf8.count <= 40 else { return nil }
        let exact = offset.test(s)
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = zone
        for p in ["yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd'T'HH:mm:ss.SSS", "yyyy-MM-dd'T'HH:mm:ss.SSSSSS", "yyyy-MM-dd'T'HH:mm"] {
            f.dateFormat = p + (exact ? "XXXXX" : "")
            if let t = f.date(from: s) { return Int(t.timeIntervalSince1970) }
        }
        return nil
    }

    /// The event it makes, for whoever SEES it; HERE: the zone when the page names none. Its times stay
    /// empty while the page gives none.
    public func form(sees: Visibility, here: String) -> EventForm {
        var f = EventForm(title: title)
        f.description = description
        f.allDay = allDay
        f.startDate = startDate
        f.endDate = endDate
        f.start = start ?? 0
        f.end = end
        f.tz = zone ?? here
        f.location = place
        f.website = url
        f.visibility = sees
        return f
    }

    static let errors = [
        "none": "No details found on this page.",
        "invalid": "This address can't be read. Use the event's public page, with https.",
        "not_member": "Only members can add events.",
        "too_many": "Too many pages at once. Try again in a minute.",
        "busy": "Too busy to read it now. Try again in a moment.",
    ]
    /// The belfry has answered about this page: asking again says the same. Anything else (no connection, too
    /// busy) may go another way the next time.
    public static func settled(_ code: String) -> Bool { ["none", "invalid", "not_member"].contains(code) }
    public static let unread = "The page could not be read."
}

public extension BelfryAPI {
    /// What the belfry reads on the event's own page. Up to 20 seconds.
    func eventDetails(_ address: String) async throws -> EventDetails {
        let a = try await signed(config.apiBase + "/event-details?url=" + MailThreads.encodeURIComponent(address))
        guard a.ok, let b = a.body else { throw BelfryAPI.fail(a, EventDetails.errors, EventDetails.unread) }
        guard let d = EventDetails.parse(b, asked: address, api: config.apiBase, here: .current) else {
            throw ApiError("none", 404, EventDetails.errors["none"]!)
        }
        return d
    }
}
