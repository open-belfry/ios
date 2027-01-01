import Foundation

// One shape for events (canvas one-shape/event-default, event-default-online, event-tiny,
// event-full; 2026-11-22): the pieces of the event's default (mid) view that are rules, not
// layout. The online line names the service only (never text from the URL beyond its host);
// Join is there from an hour before the start until the end, for who goes and who hosts (EV-14).

public enum EventShape {
    /// Join opens this long before the start.
    public static let joinEarly = 3600
    /// An event with no end counts as this long (as `Derive.endsAt`).
    public static let defaultLength = 3600

    /// "Jitsi", "Google Meet", "Zoom", "Teams", else the link's host ("Online" without one).
    public static func service(_ link: String) -> String { Actions.meetingLabel(link) }

    /// Is the call open to join at NOW?
    public static func joinOpen(start: Int, end: Int?, now: Int) -> Bool {
        let stop = max(end ?? (start + defaultLength), start)
        return now >= start - joinEarly && now < stop
    }

    /// Under "Join online"; MINE: I go or I host.
    public static func joinWord(mine: Bool, start: Int, end: Int?, now: Int) -> String {
        if !mine { return "For people going: answer Going to get the link" }
        if now >= max(end ?? (start + defaultLength), start) { return "The event has ended" }
        if now < start - joinEarly { return "The link appears here 1 hour before" }
        let mins = Int((Double(abs(now - start)) / 60).rounded())
        if now < start { return "Starts in \(mins) min" }
        return "Started " + (mins < 60 ? "\(mins) min" : "\(Int((Double(mins) / 60).rounded())) h") + " ago"
    }

    /// "Hosted by Lina", "Hosted by Lina and Ben", "Hosted by Lina, Ben and 2 more"; ME: I
    /// host it too: "Hosted by you and Lina".
    public static func hostedBy(_ names: [String], me: Bool = false) -> String? {
        let n = (me ? ["you"] : []) + names.filter { !$0.isEmpty }
        switch n.count {
        case 0: return nil
        case 1: return "Hosted by " + n[0]
        case 2: return "Hosted by \(n[0]) and \(n[1])"
        case 3: return "Hosted by \(n[0]), \(n[1]) and \(n[2])"
        default: return "Hosted by \(n[0]), \(n[1]) and \(n.count - 2) more"
        }
    }

    /// "15 going · 3 maybe", "4 going", "3 maybe"; nil when nobody answered yet.
    public static func goingLine(going: Int, maybe: Int) -> String? {
        switch (going > 0, maybe > 0) {
        case (true, true): return "\(going) going · \(maybe) maybe"
        case (true, false): return "\(going) going"
        case (false, true): return "\(maybe) maybe"
        default: return nil
        }
    }
}

/// One line of the event's feed about an answer: "You're going", "Lina Moreau is going".
public struct RsvpLine: Hashable, Sendable {
    public let pubkey: String
    public let rsvp: Rsvp
    public let at: Int

    public init(pubkey: String, rsvp: Rsvp, at: Int) { self.pubkey = pubkey; self.rsvp = rsvp; self.at = at }

    /// The words after the name (or the whole line for me).
    public func text(name: String, me: Bool) -> String {
        switch (rsvp, me) {
        case (.accepted, true): return "You're going"
        case (.tentative, true): return "You might go"
        case (.declined, true): return "You can't go"
        case (.accepted, false): return name + " is going"
        case (.tentative, false): return name + " might go"
        case (.declined, false): return name + " can't go"
        }
    }
}

public extension Derive {
    /// Each person's current answer to E as a feed line, oldest first (ties by key).
    func rsvpLines(_ e: CalEvent) -> [RsvpLine] {
        e.rsvps.compactMap { k, r in
            e.rsvpEvents[k].map { RsvpLine(pubkey: k, rsvp: r, at: $0.createdAt) }
        }
        .sorted { $0.at != $1.at ? $0.at < $1.at : $0.pubkey < $1.pubkey }
    }
}
