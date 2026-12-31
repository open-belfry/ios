import Foundation

// "Why?" (UI-66 / UI-69; Messages canvas boards messages/send-not-sent, send-why, send-waiting-why,
// send-email-waiting, send-email-failed, send-email-why, note n-messages-send; the lead: the three
// apps read the board's words). Never a key, a name or the message's text.

public struct SendWhy: Hashable, Sendable {
    public enum State: Hashable, Sendable { case failed, waiting, unconfirmed }
    public var state: State = .failed
    /// "A message", "A direct message", "An e-mail", "A file", "A change".
    public var what: String
    /// What failed, in plain words: "No connection", "The relay refused it", "The signer did not
    /// answer", "The belfry did not answer in time", "The belfry could not send the e-mail"; while
    /// waiting: what it waits for ("The relay to answer").
    public var step: String
    /// Its words: the relay's or the belfry's own answer, as it came (or the reason it is held).
    public var said: String?
    public var saidBy: String?
    /// When it was written / first tried (seconds).
    public var at: Int?
    /// The latest try's start (seconds), when known.
    public var lastTry: Int?
    public var tries: Int
    public var online: Bool
    /// Seconds each try is given (30 for a message, 120 for an upload or the e-mail's answer).
    public var limit: Int = 30
    /// Waiting: seconds into this try.
    public var elapsed: Int?
    /// Waiting for something else than the relay: the whole line ("Waiting for the belfry to answer").
    public var waits: String?
    /// One plain line more ("This device's clock may be wrong" after date refusals).
    public var note: String?
    /// An e-mail's times (MSG-82): accepted by the relay, the belfry's report written, seen here.
    public var times: String?

    public init(what: String, step: String, said: String? = nil, saidBy: String? = nil, at: Int? = nil, tries: Int = 0, online: Bool = true) {
        self.what = what; self.step = step; self.said = said; self.saidBy = saidBy; self.at = at; self.tries = tries; self.online = online
    }

    /// The sheet's title: "Not sent", "Still sending", "The belfry did not confirm".
    public var title: String {
        switch state {
        case .failed: return "Not sent"
        case .waiting: return "Still sending"
        case .unconfirmed: return "The belfry did not confirm"
        }
    }

    /// The line under the title (board send-why: "The relay refused your message, twice. Nothing went out.").
    public func lead(deadline: String? = nil) -> String {
        switch state {
        case .unconfirmed: return "Your reply reached the belfry, but it didn't say that it sent the e-mail."
        case .waiting:
            if let waits { return waits.hasSuffix(".") ? waits : waits + "." }
            return "The relay hasn't answered yet." + (deadline.map { " If it doesn't by \($0), this reads \"Not sent\"." } ?? "")
        case .failed:
            let times = tries == 2 ? ", twice" : tries > 2 ? ", \(tries) times" : ""
            switch step {
            case SendWhy.refused: return "The relay refused your \(noun)\(times). Nothing went out."
            case SendWhy.belfryRefused: return "The belfry refused your \(noun)\(times). Nothing went out."
            case SendWhy.noConnection: return "This phone had no connection. Nothing went out."
            case SendWhy.held: return "It was kept on this phone. Nothing went out."
            default: return "\(step)\(times). Nothing went out."
            }
        }
    }

    private var noun: String { what == "An e-mail" ? "e-mail" : what == "A file" ? "file" : "message" }

    /// "2, each given 30 seconds"
    public var triesLine: String {
        let each = limit >= 120 && limit % 60 == 0 ? "\(limit / 60) minutes" : "\(limit) seconds"
        return tries <= 1 ? "\(max(tries, 1))" : "\(tries), each given \(each)"
    }

    public static let refused = "The relay refused it"
    public static let belfryRefused = "The belfry refused it"
    public static let noConnection = "No connection"
    public static let signer = "The signer did not answer"
    public static let belfryLate = "The belfry did not answer in time"
    public static let relayLate = "The relay did not answer in time"
    public static let held = "Kept on this phone"
    /// SPEC 19.114: the belfry's answer leaves this account out.
    public static let notKnownHere = "Waiting for the belfry to let you in again"
    /// SPEC 19.119: just let in, and the relay does not know it yet.
    public static let notListedYet = "The belfry doesn't know you're a member yet. Trying again by itself."
    /// MSG-82: an earlier version left it without a send job.
    public static let orphan = "Nothing on this phone was sending it"
    public static let clockNote = "This device's clock may be wrong"

    /// From the trace's step, the outbox's error and a hold here.
    public static func make(what: String, traceStep: String?, error: String?, held: String?, at: Int?, tries: Int, online: Bool,
                            waitingForBelfry: Bool = false, byBelfry: Bool = false, pending: Bool = false) -> SendWhy {
        var w = SendWhy(what: what, step: SendWhy.relayLate, at: at, tries: tries, online: online)
        if waitingForBelfry {
            w.state = .unconfirmed; w.step = belfryLate; w.said = "no answer within 2 min"; w.saidBy = "The belfry"; w.limit = 120; w.tries = max(tries, 1)
            return w
        }
        if let held, !held.isEmpty { w.step = SendWhy.held; w.said = held; w.saidBy = "This phone"; return w }
        if !online { w.step = noConnection; w.state = pending ? .waiting : .failed; return w }
        // SPEC 19.114: it waits by itself, nobody refused it
        if pending, error == DirectMessages.guestUnknown || error == DirectMessages.notAGuest || error == DirectMessages.notKnownHere {
            w.state = .waiting
            if error == DirectMessages.notKnownHere {
                w.step = "The belfry to let you in again"; w.waits = notKnownHere
            } else {
                w.step = error == DirectMessages.guestUnknown ? "The belfry to answer" : waitWords(SendState.prepare)
                w.waits = "Waiting for " + w.step.prefix(1).lowercased() + w.step.dropFirst()
            }
            return w
        }
        // this phone holds it, the relay was not even asked
        if pending, error == SyncEngine.encHold {
            w.state = .waiting; w.step = waitWords(SendState.prepare); w.waits = "Waiting for this phone to encrypt it"
            return w
        }
        if pending, Outbox.waitsToBeListed(error) {
            w.state = .waiting; w.step = "The belfry to know you're a member"; w.waits = notListedYet
            return w
        }
        if pending, error == SyncEngine.groupNotYet {
            w.state = .waiting; w.step = "The belfry to make the group"; w.waits = "Waiting for the belfry to make the group"
            return w
        }
        if let e = error, !e.isEmpty {
            if e.hasPrefix("timeout: the signer") { w.step = signer }
            else if e.hasPrefix("timeout") || e == "connection closed" { w.step = byBelfry ? belfryLate : relayLate }
            else {
                w.step = byBelfry ? belfryRefused : refused; w.said = e; w.saidBy = byBelfry ? "The belfry" : "The relay"
                if DirectMessages.staleDate(e) { w.note = SendWhy.clockNote }
            }
            return w
        }
        if pending { w.state = .waiting; w.step = waitWords(traceStep) }
        return w
    }

    /// While waiting: what it waits for.
    public static func waitWords(_ step: String?) -> String {
        guard let step else { return "Its turn to be sent" }
        if step == SendState.checking || step == SendState.connecting || step == SendState.again { return "The connection" }
        if step == SendState.prepare { return "This phone to encrypt it" }
        if step == SendState.sign { return "The signer" }
        if step.hasPrefix(SendState.uploadStep) { return "The upload" }
        return "The relay to answer"
    }

    /// What Copy details puts on the clipboard: the steps, times and answers; never the message or a key.
    public func details(app: String, now: Date = Date(), zone: TimeZone = .current) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = zone
        f.dateFormat = "yyyy-MM-dd HH:mm:ss ZZZZZ"
        var lines = ["Belfry: " + title, "What: \(what)", (state == .waiting ? "Waiting for: " : "What failed: ") + step]
        if let said { lines.append("Its words (\((saidBy ?? "").lowercased())): \(said)") }
        if let at { lines.append("First try: " + f.string(from: Date(timeIntervalSince1970: TimeInterval(at)))) }
        lines.append("Tries: \(tries), each given \(limit) s")
        if let times { lines.append("Times: " + times) }
        lines.append("Connection: " + (online ? "online" : "offline"))
        lines.append("Now: " + f.string(from: now))
        lines.append("App: " + app)
        return lines.joined(separator: "\n")
    }
}
