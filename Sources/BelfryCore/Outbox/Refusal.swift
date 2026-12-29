import Foundation

/// A relay's refusal in fixed words, chosen by the standard prefix of its OK message (NIP-01),
/// never its free text (the lead, 2026-12-10; canvas Local first v27; the web's `refusalWords`,
/// chat 7e11652). The relay's own text stays for Copy details only.
public enum Refusal {
    public static let duplicate = "Already there"
    public static let restricted = "The belfry did not allow this"
    public static let invalid = "The belfry could not accept this"
    public static let rateLimited = "Too many at once, try again later"
    public static let blocked = "Not allowed"
    public static let other = "Refused by the belfry"
    public static let groupExists = "A group with this name already exists"

    /// RAW: the relay's OK message ("invalid: bad signature"); KIND: the refused event's kind.
    public static func words(_ raw: String?, kind: Int? = nil) -> String {
        let m = (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        // our own sentences ("error: <sentence>", written on this phone) stay as they are
        if ownSentences.contains(where: { m.hasPrefix($0) }) { return String(m.dropFirst("error: ".count)) }
        if kind == 9007, m.range(of: "already exists", options: .caseInsensitive) != nil || m.range(of: "duplicate", options: .caseInsensitive) != nil {
            return groupExists
        }
        let prefix = m.range(of: "^[a-z-]+:", options: .regularExpression).map { String(m[$0].dropLast()) }
        switch prefix {
        case "duplicate", "replaced": return duplicate
        case "restricted", "auth-required": return restricted
        case "invalid": return invalid
        case "rate-limited": return rateLimited
        case "blocked": return blocked
        default: return other
        }
    }

    /// Text this app wrote itself (a timeout, a closed connection, a hold here): shown as it is.
    public static func isOwn(_ m: String) -> Bool {
        m.hasPrefix("timeout") || m == "connection closed" || m == "bad relay url" || m == DirectMessages.heldNote
            || ownSentences.contains(where: { m.hasPrefix($0) })
    }

    /// Errors this app writes in its own words behind "error: ".
    static let ownSentences = [SyncEngine.changedElsewhere, "error: It waited more than a day", "error: Too many devices"]

    /// What a person reads for a relay's error: our own text as it is, a refusal in fixed words.
    public static func shown(_ m: String, kind: Int? = nil) -> String { isOwn(m) ? m : words(m, kind: kind) }
}
