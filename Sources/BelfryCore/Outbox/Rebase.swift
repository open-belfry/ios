import Foundation

/// What is replaced whole (my profile, my pins and settings, the channels' order): a write says what it
/// CHANGED against what the screen showed, and only that is put on the newest copy the relay has, read
/// right before it goes. Every other field stays, known to this app or not.
public enum Rebase {
    /// A form's own first value, not a choice: it gives way to what is there.
    static let firstValues: [String: String] = ["share": "city"]

    /// The content to write: BASE → NEW, done on CURRENT. CURRENT nil: there is none, NEW goes as it is. BASE nil
    /// (queued by an earlier version): what stands in NEW counts as changed, what is absent is no deletion.
    /// FILLS: fields the app only filled in where it saw none: they give way too.
    public static func content(base: String?, new: String, current: String?, fills: [String] = []) -> String {
        guard let current else { return new }
        return JSON.encode(merge(base: object(base ?? "{}"), new: object(new), onto: object(current), fills: fills))
    }

    public static func merge(base: [String: Any], new: [String: Any], onto current: [String: Any], fills: [String] = []) -> [String: Any] {
        var out = current
        for k in Set(base.keys).union(new.keys) {
            let b = base[k], n = new[k]
            if same(b, n) { continue }
            guard let n else { out[k] = nil; continue }
            // nothing was shown and nothing filled in: no change
            if b == nil, blank(n) { if out[k] == nil { out[k] = n }; continue }
            if b == nil, out[k] != nil, fills.contains(k) || (firstValues[k] != nil && n as? String == firstValues[k]) { continue }
            if k == "outside_people", let people = n as? [String: Any] {
                out[k] = decisions(base: b as? [String: Any] ?? [:], new: people, onto: out[k] as? [String: Any] ?? [:])
            } else if let nl = n as? [String], b == nil || b is [String] {
                out[k] = list(base: b as? [String] ?? [], new: nl, onto: out[k] as? [String] ?? [])
            } else if b == nil, let nl = n as? [Any], let cl = out[k] as? [Any], !cl.isEmpty {
                out[k] = cl + nl // entries added without seeing those that are there
            } else {
                out[k] = n // a value, a place included: its parts belong together
            }
        }
        return out
    }

    /// The fields a change (BASE → NEW) is about: the same rule as `merge`.
    static func changed(base: [String: Any], new: [String: Any], fills: [String] = []) -> Set<String> {
        Set(base.keys).union(new.keys).filter { k in
            let b = base[k], n = new[k]
            if same(b, n) { return false }
            guard b == nil, let n else { return true }
            return !blank(n) && !fills.contains(k) && !(firstValues[k] != nil && n as? String == firstValues[k])
        }
    }

    /// A newer change (NEWERBASE → NEWER) went out: what is left of an OLDER one that still waits or was refused,
    /// as its new content; nil: nothing. A field the newer one is about is taken out of it. Of a list, what the
    /// newer one still holds stays added and what it does not hold stays taken away; of `outside_people`, the others.
    /// `name` and `display_name` are one field here.
    static func left(olderBase: [String: Any], older: [String: Any], newerBase: [String: Any], newer: [String: Any], fills: [String] = []) -> [String: Any]? {
        var out = older
        var theirs = changed(base: newerBase, new: newer, fills: fills)
        // a person's name, written in two places: one field
        let names: Set<String> = ["name", "display_name"]
        if !theirs.isDisjoint(with: names) { theirs.formUnion(names) }
        for k in theirs {
            let b = olderBase[k]
            if k == "outside_people", let people = older[k] as? [String: Any] {
                let was = b as? [String: Any] ?? [:]
                let decided = changed(base: newerBase[k] as? [String: Any] ?? [:], new: newer[k] as? [String: Any] ?? [:])
                var kept = people
                for p in decided { kept[p] = was[p] }
                out[k] = kept
            } else if let ol = older[k] as? [String], b == nil || b is [String], let nl = newer[k] as? [String] {
                let was = b as? [String] ?? [], seen = newerBase[k] as? [String] ?? []
                let added = ol.filter { !was.contains($0) && (nl.contains($0) || !seen.contains($0)) }
                out[k] = was.filter { ol.contains($0) || nl.contains($0) } + added
            } else {
                out[k] = b
            }
        }
        return changed(base: olderBase, new: out).isEmpty ? nil : out
    }

    /// What becomes of a write once the relay was asked what it has.
    public enum Next: Equatable, Sendable {
        /// It is out (or nothing of it is left to say).
        case out
        /// It never arrived: written as the first time.
        case first
        /// Another copy took its place: only this, what is left of it, goes on that one.
        case on(String)
        /// The same, but nobody can say whether it arrived and was undone: it waits for the person's word.
        case notSent(String)
    }
    /// A write (BASE → MINE, put on the copy ON, dated AT). ANSWER: the relay's newest copy and its date; no app
    /// works out by date or id who won. GIVEN: the relay gave this very event back, now or before. OK: the relay
    /// took it on this try. LATER: a later try than the one that sent it. OWN: only this person writes and reads it.
    static func next(base: String?, mine: String, on: String, at: Int, answer: (at: Int, content: String)?, given: Bool, ok: Bool, later: Bool, own: Bool) -> Next {
        if given { return .out }
        guard let answer, answer.at >= at else { return ok ? .out : .first }
        guard let l = left(olderBase: object(base ?? "{}"), older: object(mine), newerBase: object(on), newer: object(answer.content)) else { return .out }
        return later && !own ? .notSent(JSON.encode(l)) : .on(JSON.encode(l))
    }

    /// The tags of a write put on a copy with the tags CURRENT: those whose name it does not set are kept.
    static func tags(_ mine: [Tag], onto current: [Tag]) -> [Tag] {
        let names = Set(mine.compactMap(\.first))
        return mine + current.filter { $0.first.map { !names.contains($0) } ?? false }
    }

    /// Person by person; a later decision (`at`) stands. What an entry holds beside is kept.
    static func decisions(base: [String: Any], new: [String: Any], onto current: [String: Any]) -> [String: Any] {
        var out = current
        for k in Set(base.keys).union(new.keys) where !same(base[k], new[k]) {
            guard let n = new[k] as? [String: Any] else { out[k] = nil; continue }
            let there = out[k] as? [String: Any] ?? [:]
            if let theirs = there["at"] as? Int, let mine = n["at"] as? Int, theirs > mine { continue }
            out[k] = merge(base: base[k] as? [String: Any] ?? [:], new: n, onto: there)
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

    /// What was added, taken away and moved (BASE → NEW), done on CURRENT: what came there meanwhile stays, and
    /// what was taken away there stays away.
    static func list(base: [String], new: [String], onto current: [String]) -> [String] {
        if current == base { return new }
        let was = Set(base), now = Set(new), there = Set(current)
        // of the entries both lists had: was one moved?
        let moved = base.filter(now.contains) != new.filter(was.contains)
        var out: [String]
        if moved {
            out = new.filter { there.contains($0) || !was.contains($0) }
            // what this device did not know: behind the entry it stands behind there
            for (i, x) in current.enumerated() where !was.contains(x) && !out.contains(x) {
                let before = current[..<i].last(where: out.contains)
                out.insert(x, at: before.flatMap { out.firstIndex(of: $0) }.map { $0 + 1 } ?? 0)
            }
        } else {
            out = current.filter { !was.contains($0) || now.contains($0) }
            for x in new where !was.contains(x) && !out.contains(x) { out.append(x) }
        }
        return out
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
