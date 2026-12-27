import Foundation

/// Who is a guest, as the belfry says it now (docs/encrypted.md §25, "A guest's word must be fresh",
/// 2026-12-26; SPEC 19.114): a message goes the old, unencrypted way for a guest's sake only on an
/// answer of `POST /whois` less than a minute old. What the phone kept from an earlier start is no
/// answer: whoever became a member since would write, or be written to, unencrypted.
public actor GuestWord {
    /// Seconds an answer counts, from the moment it was ASKED for.
    public static let fresh = 60.0
    /// How long a send waits for it.
    public static let patience = 10.0

    private let ask: @Sendable ([String]) async -> [String: String]?
    private let clock: @Sendable () -> Double
    /// key → "member", "agent", "guest", or "" (left out: no active pass, so no guest either).
    private var said = [String: (role: String, at: Double)]()
    private var asking = [[String]: Task<Bool, Never>]()

    /// ASK: the belfry's answer for these keys (whoever has no active pass is left out); nil: no answer.
    /// It returns once the app itself has taken the answer in.
    public init(ask: @escaping @Sendable ([String]) async -> [String: String]?, clock: @escaping @Sendable () -> Double = GuestWord.uptime) {
        self.clock = clock
        self.ask = ask
    }

    /// Seconds that go on while the phone sleeps and never jump with its clock.
    private static let start = ContinuousClock.now
    public static let uptime: @Sendable () -> Double = {
        let d = start.duration(to: .now).components
        return Double(d.seconds) + Double(d.attoseconds) / 1e18
    }

    private func isFresh(_ key: String) -> Bool { said[key].map { clock() - $0.at < GuestWord.fresh } ?? false }

    /// Everybody's role in KEYS, asked now where the last answer is older than a minute. Nil: not known.
    public func roles(_ keys: [String]) async -> [String: String]? {
        let old = Set(keys).filter { !isFresh($0) }.sorted()
        if !old.isEmpty {
            // the copies of one message ask together
            let task = asking[old] ?? Task { await self.read(old) }
            asking[old] = task
            let ok = await task.value
            asking[old] = nil
            guard ok else { return nil }
        }
        var out = [String: String]()
        for k in keys {
            guard isFresh(k), let r = said[k]?.role else { return nil }
            out[k] = r
        }
        return out
    }

    /// The app came back to the front: whoever the last answer left out is asked about again at once,
    /// not only when a minute is over. True: there was somebody.
    @discardableResult
    public func askAgain() -> Bool {
        let out = said.filter { $0.value.role.isEmpty }.map(\.key)
        for k in out { said[k] = nil }
        return !out.isEmpty
    }

    private func read(_ keys: [String]) async -> Bool {
        let at = clock(), ask = self.ask
        guard let got = try? await withTimeout(GuestWord.patience, "timeout: whois", { await ask(keys) }) else { return false }
        for k in keys { said[k] = (got[k] ?? "", at) }
        return true
    }
}
