import Foundation

// "Why?" (UI-66, open-belfry/server docs/requirements/ui-rules.md): tapping a send that failed or
// still waits says the step that failed in plain words, the relay's or the belfry's own words,
// when, how many tries, and gives Copy details. Never a key, a name or the message's text.

public struct SendWhy: Hashable, Sendable {
    /// "A message", "A direct message", "An e-mail", "A file".
    public var what: String
    /// The step, in plain words ("Connecting to the belfry", "Held on this phone"…).
    public var step: String
    /// The relay's or the belfry's own words (or the reason it is held here), as they came.
    public var said: String?
    /// Who said it: "The relay", "The belfry", "This phone".
    public var saidBy: String?
    /// When it was written (seconds).
    public var at: Int?
    public var tries: Int
    public var online: Bool

    public init(what: String, step: String, said: String? = nil, saidBy: String? = nil, at: Int? = nil, tries: Int = 0, online: Bool = true) {
        self.what = what; self.step = step; self.said = said; self.saidBy = saidBy; self.at = at; self.tries = tries; self.online = online
    }

    /// The step's words from the trace's step (SendState), the outbox's error and the hold here.
    /// The order: held here, refused with words, no answer in time, the step it was at.
    public static func make(what: String, traceStep: String?, error: String?, held: String?, at: Int?, tries: Int, online: Bool,
                            waitingForBelfry: Bool = false, byBelfry: Bool = false) -> SendWhy {
        if let held, !held.isEmpty {
            return SendWhy(what: what, step: "Held on this phone, nothing was sent", said: held, saidBy: "This phone", at: at, tries: tries, online: online)
        }
        if !online {
            return SendWhy(what: what, step: "Waiting for the connection: this phone is offline", at: at, tries: tries, online: online)
        }
        if let e = error, !e.isEmpty {
            if e.hasPrefix("timeout") || e == "connection closed" {
                return SendWhy(what: what, step: stepWords(traceStep) + ": no answer in time", at: at, tries: tries, online: online)
            }
            // an HTTP call (outbox target `api`) is answered by the belfry; an event by the relay
            let api = byBelfry
            return SendWhy(what: what, step: api ? "The belfry refused it" : "The relay refused it", said: e, saidBy: api ? "The belfry" : "The relay",
                           at: at, tries: tries, online: online)
        }
        if waitingForBelfry {
            return SendWhy(what: what, step: "Sent to the belfry, which has not answered yet", at: at, tries: tries, online: online)
        }
        if traceStep == nil {
            return SendWhy(what: what, step: "Not being sent right now: Try again sends it", at: at, tries: tries, online: online)
        }
        return SendWhy(what: what, step: stepWords(traceStep), at: at, tries: tries, online: online)
    }

    /// The trace's step in plain words.
    public static func stepWords(_ step: String?) -> String {
        guard let step else { return "Waiting to be sent" }
        if step == SendState.checking || step == SendState.connecting || step == SendState.again { return "Connecting to the belfry" }
        if step == SendState.prepare { return "Encrypting it on this phone" }
        if step == SendState.sign { return "Getting it signed" }
        if step.hasPrefix(SendState.uploadStep) { return "Uploading the file" }
        return "Waiting for the belfry's answer"
    }

    /// What Copy details puts on the clipboard: no key, no name, no message text.
    public func details(app: String, now: Date = Date(), zone: TimeZone = .current) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = zone
        f.dateFormat = "yyyy-MM-dd HH:mm:ss ZZZZZ"
        var lines = ["Belfry: a send that did not go", "What: \(what)", "Step: \(step)"]
        if let said { lines.append("\(saidBy ?? "Said"): \(said)") }
        if let at { lines.append("Written: " + f.string(from: Date(timeIntervalSince1970: TimeInterval(at)))) }
        lines.append("Tries: \(tries)")
        lines.append("Connection: " + (online ? "online" : "offline"))
        lines.append("Now: " + f.string(from: now))
        lines.append("App: " + app)
        return lines.joined(separator: "\n")
    }
}
