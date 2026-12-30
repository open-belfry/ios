import Foundation

/// What is replaced whole (my profile, my pins and settings, the channels' order): a write says what it
/// CHANGED against what the screen showed, and only that is put on the newest copy the relay has, read
/// right before it goes. Every other field stays, known to this app or not.
public enum Rebase {
    /// A form's own first value, not a choice: it gives way to what is there.
    static let firstValues: [String: String] = ["share": "city"]

    /// The content to write: BASE → NEW, done on CURRENT. CURRENT nil: there is none, NEW goes as it is. BASE nil
    /// (queued by an earlier version): what stands in NEW counts as changed, what is absent is no deletion.
    /// FILLS: fields the app only filled in where it saw none: they give way. Nil: somebody changed the same
    /// meanwhile, nothing is saved and the person is asked; ANYWAY: theirs gives way (vectors/save.json).
    public static func content(base: String?, new: String, current: String?, fills: [String] = [], anyway: Bool = false) -> String? {
        guard let current else { return new }
        guard anyway || clashes(base: base, new: new, current: current, fills: fills).isEmpty else { return nil }
        let was = object(base ?? "{}"), now = object(new)
        var out = object(current)
        for k in mine(was, now, out, fills) {
            // a value, a list or a place: its parts belong together
            if k == "outside_people" { out[k] = people(was[k], now[k], out[k]) } else { out[k] = now[k] }
        }
        return JSON.encode(out)
    }

    /// The fields changed both here and there.
    public static func clashes(base: String?, new: String, current: String, fills: [String] = []) -> [String] {
        let was = object(base ?? "{}"), there = object(current)
        return mine(was, object(new), there, fills).filter { $0 != "outside_people" && !alike(was[$0], there[$0]) }
    }

    /// The fields I changed that are not there yet as I want them.
    private static func mine(_ base: [String: Any], _ new: [String: Any], _ there: [String: Any], _ fills: [String]) -> [String] {
        Set(base.keys).union(new.keys).sorted().filter { k in
            let b = base[k], n = new[k], c = there[k]
            if alike(b, n) || alike(c, n) { return false }
            if b == nil, c != nil, fills.contains(k) || (firstValues[k] != nil && n as? String == firstValues[k]) { return false }
            // when it was public: somebody opened or closed it just as I did
            return !(k == "periods" && !alike(b, c) && alike(new["visibility"], there["visibility"]))
        }
    }

    /// Whom I let write to me from outside: person by person, the later decision (`at`) stands; nobody is asked.
    private static func people(_ base: Any?, _ new: Any?, _ there: Any?) -> [String: Any] {
        let was = base as? [String: Any] ?? [:]
        var out = there as? [String: Any] ?? [:]
        for (p, x) in new as? [String: Any] ?? [:] where !same(was[p], x) {
            let theirs = out[p] as? [String: Any] ?? [:], mine = x as? [String: Any] ?? [:]
            if let a = theirs["at"] as? Int, let b = mine["at"] as? Int, a > b { continue }
            out[p] = theirs.merging(mine) { $1 }
        }
        return out
    }

    /// The relays refuse what is dated further ahead than this.
    public static let ahead = 300
    /// The date of a change made at CHANGE that replaces a copy dated CURRENT (nil: none): later than that copy.
    /// Nil: the relay would refuse that date now, it waits.
    public static func date(change: Int, current: Int?, now: Int) -> Int? {
        let at = max(change, current.map { $0 + 1 } ?? change)
        return at > now + ahead ? nil : at
    }

    /// CONTENT's fields; none when it is no object.
    static func object(_ content: String) -> [String: Any] { JSON.parse(content) as? [String: Any] ?? [:] }

    static func same(_ a: Any?, _ b: Any?) -> Bool {
        switch (a, b) {
        case (nil, nil): return true
        case (let a?, let b?): return (a as AnyObject).isEqual(b)
        default: return false
        }
    }

    /// Nothing and empty are the same.
    private static func alike(_ a: Any?, _ b: Any?) -> Bool { same(a, b) || (a.map(blank) ?? true) && (b.map(blank) ?? true) }

    static func blank(_ x: Any) -> Bool {
        if let s = x as? String { return s.isEmpty }
        if let l = x as? [Any] { return l.isEmpty }
        if let o = x as? [String: Any] { return o.isEmpty }
        return x is NSNull
    }

    /// What a waiting change of this sort is called; nil: not one of these.
    public static func name(_ i: OutboxItem) -> String? {
        guard i.signed == nil, i.wrapTo == nil, i.http == nil else { return nil }
        if i.kind == 0 { return "Your profile" }
        guard i.kind == 30078, let d = i.tags.first(where: { $0.count > 1 && $0[0] == "d" })?[1] else { return nil }
        switch d {
        case Derive.profileD: return "Your tags and place"
        case Pins.d: return "Your pins"
        case MySettings.d: return "Your settings"
        case Derive.orderD: return "The pinned channels"
        default: return d.hasPrefix(Derive.webD) || d.hasPrefix(Derive.inboxD + ":") ? "A channel's settings" : nil
        }
    }

    /// Queued by an earlier version, which kept no base: everything it says counts as changed.
    static func needsBase(_ i: OutboxItem) -> Bool {
        guard i.target == .main, i.signed == nil, i.wrapTo == nil, i.http == nil else { return false }
        if i.kind == 0 { return true }
        let d = i.tags.first { $0.count > 1 && $0[0] == "d" }?[1]
        return i.kind == 30078 && [Derive.profileD, Derive.orderD, Pins.d, MySettings.d].contains(d ?? "")
    }
}
