import Foundation

/// What changed between an event as the form showed it and as it will be saved, for "Save changes?"
/// (EV-63, EV-65; Event form canvas evform-edit-confirm; the web's `eventChanges`, chat e5e4f56:
/// the same words). LINES are read by the host and, when the people going are told, sent in the
/// event's chat; CHANGED are the `["changed", …]` words; TELL is where the switch starts.
public struct EventChanges: Hashable, Sendable {
    public var lines = [String]()
    public var changed = [String]()
    /// On when the date, the time, the place or the Join online link changed (EV-63).
    public var tell: Bool { changed.contains("time") || changed.contains("place") || changed.contains("online") }
    public var isEmpty: Bool { lines.isEmpty && changed.isEmpty }

    /// ZONE: the event's; everyone reads the same hours. PAGE: "belfry.sh/events/", before the address.
    public init(from a: EventForm, to b: EventForm, zone: TimeZone, page: String, locale: Locale = Locale(identifier: "en_GB")) {
        func fmt(_ pattern: String) -> DateFormatter {
            let f = DateFormatter()
            f.locale = locale; f.timeZone = zone; f.dateFormat = pattern
            return f
        }
        let dayFmt = fmt("EEE d MMM"), hourFmt = fmt("HH:mm")
        /// The day of a moment, or of an ISO date (an all-day event has no zone).
        func day(_ f: EventForm, end: Bool) -> String {
            guard f.allDay else {
                guard let at = end ? f.end : f.start else { return "" }
                return dayFmt.string(from: Date(timeIntervalSince1970: TimeInterval(at)))
            }
            let iso = (end ? f.endDate ?? "" : f.startDate).prefix(10).split(separator: "-").compactMap { Int($0) }
            var c = Calendar(identifier: .gregorian)
            c.timeZone = zone
            guard iso.count == 3, let d = c.date(from: DateComponents(year: iso[0], month: iso[1], day: iso[2], hour: 12)) else { return "" }
            return dayFmt.string(from: d)
        }
        func hour(_ at: Int?) -> String { at.map { hourFmt.string(from: Date(timeIntervalSince1970: TimeInterval($0))) } ?? "" }
        func was(_ s: String) -> String { s.isEmpty ? "" : " (was \(s))" }

        let days = (day(a, end: false), day(b, end: false)), lastDays = (day(a, end: true), day(b, end: true))
        let from = (a.allDay ? "" : hour(a.start), b.allDay ? "" : hour(b.start)), to = (a.allDay ? "" : hour(a.end), b.allDay ? "" : hour(b.end))
        if a.allDay != b.allDay || days.0 != days.1 || lastDays.0 != lastDays.1 || from.0 != from.1 || to.0 != to.1 {
            changed.append("time")
            if days.0 != days.1 { lines.append("Now on \(days.1)" + was(days.0)) }
            // the last day, when it did not just follow the first
            let followed = lastDays.0 == days.0 && lastDays.1 == days.1
            if lastDays.0 != lastDays.1, !followed, !lastDays.1.isEmpty { lines.append("Until \(lastDays.1)" + was(lastDays.0)) }
            if !b.allDay, from.0 != from.1 { lines.append("Starts at \(from.1)" + was(from.0)) }
            if !b.allDay, to.0 != to.1, !to.1.isEmpty { lines.append("Ends at \(to.1)" + was(to.0)) }
            if !lastDays.0.isEmpty, lastDays.1.isEmpty { lines.append("No end any more") }
            if a.allDay != b.allDay { lines.append(b.allDay ? "All day now" : "Not all day any more") }
        }
        func pair(_ x: String, _ y: String) -> (new: String, differs: Bool) { (y.jsTrim(), x.jsTrim() != y.jsTrim()) }
        let place = pair(a.location, b.location)
        if place.differs { changed.append("place"); lines.append(place.new.isEmpty ? "No place any more" : "Place: \(place.new)") }
        let online = pair(a.online, b.online)
        if online.differs { changed.append("online"); lines.append(online.new.isEmpty ? "No Join online link any more" : "New Join online link") }
        let title = pair(a.title, b.title)
        if title.differs { changed.append("title"); lines.append("Title: \(title.new)") }
        if pair(a.description, b.description).differs { changed.append("description"); lines.append("New description") }
        if (a.cover ?? "") != (b.cover ?? "") { changed.append("cover"); lines.append((b.cover ?? "").isEmpty ? "No cover any more" : "New cover") }
        let site = pair(a.website, b.website)
        if site.differs {
            changed.append("website")
            let host = URL(string: site.new)?.host.map { $0.hasPrefix("www.") ? String($0.dropFirst(4)) : $0 } ?? site.new
            lines.append(site.new.isEmpty ? "No event website any more" : "Event website: \(host)")
        }
        if a.visibility != b.visibility { changed.append("visibility"); lines.append("Who sees it: \(b.visibility.label)") }
        if a.slug != b.slug {
            // the web names it on a public event only; the address is saved either way
            if b.visibility == .public { changed.append("page") }
            lines.append(b.slug.isEmpty ? "No address of its own any more" : "Our page: \(page)\(b.slug)")
        }
    }

    /// For this save only (`KeptTags.thisSave`): mail the people going, and what is new.
    public var notifyTags: [Tag] { [["notify", "1"]] + changed.map { ["changed", $0] } }
    /// The line in the event's chat; the belfry sends the mails.
    public var chatLine: String { "📅 " + lines.joined(separator: " · ") }
}
