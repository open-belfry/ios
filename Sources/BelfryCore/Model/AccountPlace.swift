import Foundation

// What an account keeps on the phone outside its database, by its slot (SPEC 19.111): so a place
// given to the next account starts empty, and signing out leaves nothing behind.

public enum AccountPlace {
    /// The settings kept per account (`AccountList.defaultsKey`): slot "" has them under these very
    /// names. A new one written with `perAccount` belongs in here (`testEverySettingIsKnown`).
    public static let settings: Set<String> = [
        "belfry-mentions-seen", "belfry-channel-addresses", "belfry-mail-off", "belfry-directory-count", "belfry-apply-status",
        "belfry-public-charter", "belfry-public-events", "belfry-pins-hidden", "belfry-last-screen", "belfry-last-tab", "belfry-welcome",
        "belfry-was-guest", "belfry-push-token-registered", "belfry-session-private", "invited-seen", "cohost-ignored", "messages-filter",
    ]
    /// What the phone remembers of things seen, whichever account saw them: gone when any signs out.
    public static let shared: Set<String> = ["belfry-preview-open", "seen-long-messages", "belfry-mailface-state", "last-address"]

    /// The slot a setting or a draft belongs to; nil: it is no account's.
    public static func slot(ofKey key: String) -> String? {
        if key.hasPrefix("belfry-draft:") { return "" }
        if key.hasPrefix("belfry-draft@") {
            let rest = key.dropFirst("belfry-draft@".count)
            return rest.firstIndex(of: ":").map { String(rest[..<$0]) }
        }
        if settings.contains(key) { return "" }
        guard let at = key.lastIndex(of: "@"), settings.contains(String(key[..<at])) else { return nil }
        return numbered(String(key[key.index(after: at)...]))
    }

    /// The slot of a database file ("belfry-<domain>.sqlite", "belfry-<domain>@a2.sqlite-wal"…).
    public static func slot(ofFile name: String) -> String? {
        guard name.hasPrefix("belfry-"), let r = name.range(of: ".sqlite", options: .backwards) else { return nil }
        let stem = name[..<r.lowerBound]
        guard let at = stem.lastIndex(of: "@") else { return "" }
        return numbered(String(stem[stem.index(after: at)...]))
    }

    private static func numbered(_ s: String) -> String? {
        s.hasPrefix("a") && s.count > 1 && s.dropFirst().allSatisfy { $0.isASCII && $0.isNumber } ? s : nil
    }

    /// A folder of its own ("attachments", "attachments@a2").
    public static func folder(_ base: String, slot: String) -> String { AccountList.defaultsKey(base, slot: slot) }

    /// An account's recordings, the first account's too. "recordings" is the folder earlier versions had for
    /// all accounts together: nothing new goes in there.
    public static func recordings(_ slot: String) -> String { "recordings@" + (slot.isEmpty ? "first" : slot) }
    public static let sharedRecordings = "recordings"

    /// TEXT given back after a send that failed, joined to what stands in the draft now.
    public static func putBack(_ text: String, into draft: String?) -> String {
        guard let draft, !draft.jsTrim().isEmpty, draft.jsTrim() != text.jsTrim() else { return text }
        return text + "\n" + draft
    }

    /// The sign-out question's second line; nil: nothing would be lost.
    public static func lost(unsent: Int, recordings: Int) -> String? {
        var parts = [String]()
        if unsent > 0 { parts.append(unsent == 1 ? "1 message or change has not been sent" : "\(unsent) messages or changes have not been sent") }
        if recordings > 0 { parts.append(recordings == 1 ? "1 recording has not been posted" : "\(recordings) recordings have not been posted") }
        guard !parts.isEmpty else { return nil }
        return parts.joined(separator: " and ") + ". Signing out deletes " + (unsent + recordings == 1 ? "it." : "them.")
    }

    /// The folder of files is one for all accounts, as every version has it (so an older one finds
    /// them again): a file is an account's when its database speaks of it. Of NAMES, those that none
    /// of MENTIONS speaks of.
    public static func strays(_ names: [String], mentions: [Set<String>]) -> [String] {
        names.filter { n in !mentions.contains { m in speaks(m, of: n) } }
    }
    public static func speaks(_ m: Set<String>, of name: String) -> Bool {
        m.contains(name) || (name.hasSuffix(".eml") && m.contains(String(name.dropLast(4))))
    }
}

public extension Array where Element == OutboxItem {
    /// What of mine waits here that a person would miss: a private message once, however many copies
    /// carry it; never what the app writes by itself.
    var unsentIds: Set<String> {
        Set(filter { !$0.isReceipt && $0.encryptToMe != true && $0.v1key != true && ![Enc.key, Enc.pack, Enc.ask, Enc.answer].contains($0.kind) }
            .map { $0.dm ?? $0.localId })
    }
}

public extension Database {
    /// The names of files this database speaks of: its outbox's attachments, and every id in its
    /// stored values (files of private messages are named by their sha256, e-mails by their id).
    /// Nil: it could not be read to the end, so nothing may be concluded from what is missing.
    func fileMentions() -> Set<String>? {
        var out = Set<String>()
        let decoder = JSONDecoder()
        var understood = true
        let one = eachRow("SELECT json FROM outbox") { text in
            guard let item = try? decoder.decode(OutboxItem.self, from: Data(text.utf8)) else { understood = false; return }
            out.formUnion(item.attachments.map(\.file))
        }
        let two = eachRow("SELECT value FROM kv") { text in
            var run = [UInt8]()
            for b in text.utf8 {
                if (48...57).contains(b) || (97...102).contains(b) { run.append(b); continue }
                if run.count == 64 { out.insert(String(decoding: run, as: UTF8.self)) }
                if !run.isEmpty { run.removeAll(keepingCapacity: true) }
            }
            if run.count == 64 { out.insert(String(decoding: run, as: UTF8.self)) }
        }
        return one && two && understood ? out : nil
    }
}
