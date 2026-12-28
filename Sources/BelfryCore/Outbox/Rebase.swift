import Foundation

/// What is replaced whole (my profile, my pins and settings, the channels' order): a write says what it
/// CHANGED against what the screen showed, and only that is put on the newest copy the relay has, read
/// right before it goes. Every other field stays, known to this app or not.
public enum Rebase {
    /// Lists of names: what was added and taken away is, not the list as a whole.
    /// MAPS: objects whose entries are changed one by one.
    static let maps: Set<String> = ["outside_people"]
    /// What a form says when nothing was filled in: no change, where nothing was shown before.
    static let blanks: [String: String] = ["share": "city"]

    /// BASE → NEW, done on CURRENT.
    public static func merge(base: [String: Any], new: [String: Any], onto current: [String: Any]) -> [String: Any] {
        var out = current
        for k in Set(base.keys).union(new.keys) {
            let b = base[k], n = new[k]
            if same(b, n) { continue }
            guard let n else { out[k] = nil; continue }
            if b == nil, blank(n) || (blanks[k] != nil && n as? String == blanks[k]) { continue }
            if maps.contains(k), let nd = n as? [String: Any] {
                out[k] = merge(base: b as? [String: Any] ?? [:], new: nd, onto: out[k] as? [String: Any] ?? [:])
            } else if let nl = n as? [String], b == nil || b is [String] {
                out[k] = list(base: b as? [String] ?? [], new: nl, onto: out[k] as? [String] ?? [])
            } else if b == nil, let nl = n as? [Any], let cl = out[k] as? [Any], !cl.isEmpty {
                out[k] = cl + nl // entries added without seeing those that are there
            } else {
                out[k] = n
            }
        }
        return out
    }

    static func list(base: [String], new: [String], onto current: [String]) -> [String] {
        if current == base { return new }
        // only the order changed: theirs, then what this device did not know
        if Set(base) == Set(new) { return new.filter(current.contains) + current.filter { !new.contains($0) } }
        let gone = Set(base).subtracting(new)
        var out = current.filter { !gone.contains($0) }
        for x in new where !base.contains(x) && !out.contains(x) { out.append(x) }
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

    /// Queued by an earlier version, which kept no base: everything it says counts as changed.
    static func needsBase(_ i: OutboxItem) -> Bool {
        guard i.target == .main, i.signed == nil, i.wrapTo == nil, i.http == nil else { return false }
        if i.kind == 0 { return true }
        let d = i.tags.first { $0.count > 1 && $0[0] == "d" }?[1]
        return i.kind == 30078 && [Derive.profileD, Derive.orderD, Pins.d, MySettings.d].contains(d ?? "")
    }
}
