import Foundation

// Expenses in a channel, a group or a private conversation (server docs/expenses.md; web
// src/core/expenses.ts, copied rule by rule): what counts as a record, which version of it counts,
// how an amount is split, who is owed what and the payments that settle it. Pure: no store, no
// network, no clock. Checked by vectors/expenses.json. Amounts are whole numbers in the currency's
// smallest unit, never decimals.

public enum Expenses {
    public static let kind = 2110, editKind = 1010, commentKind = 2103, settingKind = 30078
    public static let settingD = "belfry:expenses"
    public static let titleMax = 200, peopleMax = 100, weightMax = 999
    /// A rumor dated later than this after the 8572 it came in is dropped (docs/encrypted.md §6).
    public static let aheadMax = 300

    /// ISO 4217 codes (lower case) by their number of decimals.
    public static let units: [String: Int] = {
        let codes = [
            0: "bif clp djf gnf isk jpy kmf krw pyg rwf ugx vnd vuv xaf xof xpf",
            2: "aed afn all amd aoa ars aud awg azn bam bbd bdt bmd bnd bob brl bsd btn bwp byn bzd cad cdf chf cny cop crc cup cve czk dkk dop dzd egp ern etb eur fjd fkp gbp gel ghs gip gmd gtq gyd hkd hnl htg huf idr ils inr irr jmd kes kgs khr kpw kyd kzt lak lbp lkr lrd lsl mad mdl mga mkd mmk mnt mop mru mur mvr mwk mxn myr mzn nad ngn nio nok npr nzd pab pen pgk php pkr pln qar ron rsd rub sar sbd scr sdg sek sgd shp sle sos srd ssp stn svc syp szl thb tjs tmt top try ttd twd tzs uah usd uyu uzs ved ves wst xcd xcg yer zar zmw zwg",
            3: "bhd iqd jod kwd lyd omr tnd",
        ]
        var out = [String: Int]()
        for (d, l) in codes { for c in l.split(separator: " ") { out[String(c)] = d } }
        return out
    }()

    public enum Kind: String, Codable, Sendable { case expense, income, transfer }
    public enum Split: String, Codable, Sendable { case equal, parts, amounts }

    public struct Part: Codable, Hashable, Sendable {
        public var who: String, amount: Int
        /// Only for the editor, never to work a share out again.
        public var weight: Int?
        public init(who: String, amount: Int, weight: Int? = nil) { self.who = who; self.amount = amount; self.weight = weight }
    }

    /// What a version says; also what the editor makes.
    public struct Draft: Equatable, Sendable {
        public var type: Kind, title: String, amount: Int, unit: String, date: String
        public var payers: [Part], shares: [Part], split: Split
        public var files: [Tag] = []
        public var removed = false
        public init(type: Kind, title: String, amount: Int, unit: String, date: String, payers: [Part], shares: [Part], split: Split, files: [Tag] = [], removed: Bool = false) {
            self.type = type; self.title = title; self.amount = amount; self.unit = unit; self.date = date
            self.payers = payers; self.shares = shares; self.split = split; self.files = files; self.removed = removed
        }
    }

    /// The event a version came with, who sent it and when.
    public struct Version: Equatable, Sendable {
        public let id: String, by: String, at: Int
        public var now: Draft
    }

    public struct Comment: Equatable, Sendable { public let id: String, by: String, at: Int, text: String, files: [Tag] }

    public struct Record: Identifiable, Equatable, Sendable {
        /// The 2110's id: the record's, whatever its version.
        public let id: String
        public let author: String, at: Int
        /// Every valid version, oldest first; the 2110 is always the first.
        public var versions: [Version]
        public var comments: [Comment] = []
        public var now: Version { versions[versions.count - 1] }
    }

    /// An event and, for one that came inside an 8572, that one's date.
    public struct Input: Sendable {
        public let ev: NostrEvent, outer: Int?
        public init(_ ev: NostrEvent, outer: Int? = nil) { self.ev = ev; self.outer = outer }
    }

    // ---- reading -------------------------------------------------------------------------------

    private static func vals(_ e: NostrEvent, _ k: String) -> [Tag] { e.tags.filter { $0.first == k } }
    private static func one(_ e: NostrEvent, _ k: String) -> String? {
        let l = vals(e, k)
        return l.count == 1 && l[0].count > 1 ? l[0][1] : nil
    }
    private static func isHex(_ s: String) -> Bool { s.utf8.count == 64 && s.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) } }
    /// 1 to MAX digits, no zero in front.
    private static func whole(_ s: String, max: Int) -> Int? {
        let u = s.utf8
        guard (1...max).contains(u.count), u.first != 48, u.allSatisfy({ (48...57).contains($0) }) else { return nil }
        return Int(s)
    }
    static func amount(_ s: String) -> Int? { whole(s, max: 12) }

    private static func files(_ e: NostrEvent) -> [Tag] {
        vals(e, "imeta").filter { t in
            t.dropFirst().contains { $0.hasPrefix("url https://") && $0.utf8.count > 12 && !$0.dropFirst(4).contains(where: \.isWhitespace) }
        }
    }

    /// A real calendar day, YYYY-MM-DD.
    public static func isDay(_ s: String) -> Bool {
        let u = Array(s.utf8)
        guard u.count == 10, u[4] == 45, u[7] == 45 else { return false }
        for (i, c) in u.enumerated() where i != 4 && i != 7 { if !(48...57).contains(c) { return false } }
        func n(_ a: Int, _ b: Int) -> Int { u[a..<b].reduce(0) { $0 * 10 + Int($1) - 48 } }
        let y = n(0, 4), m = n(5, 7), d = n(8, 10)
        guard y >= 1900, (1...12).contains(m) else { return false }
        let leap = (y % 4 == 0 && y % 100 != 0) || y % 400 == 0
        return (1...[31, leap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31][m - 1]).contains(d)
    }

    private static func parts(_ e: NostrEvent, _ k: String) -> [Part]? {
        var out = [Part](), seen = Set<String>()
        let l = vals(e, k)
        guard (1...peopleMax).contains(l.count) else { return nil }
        for t in l {
            guard t.count > 2, isHex(t[1]), let a = amount(t[2]), seen.insert(t[1]).inserted else { return nil }
            out.append(Part(who: t[1], amount: a, weight: t.count > 3 ? whole(t[3], max: 3) : nil))
        }
        return out
    }

    private static func cut(_ s: String, _ n: Int) -> String {
        s.utf16.count <= n ? s : String(decoding: Array(s.utf16.prefix(n)), as: UTF16.self)
    }

    /// Is it an event of this place? PEOPLE: a private conversation's; nil in a channel or group,
    /// where the relay lets only its people write.
    private static func ofPlace(_ x: Input, _ people: [String]?) -> Bool {
        let e = x.ev
        if let o = x.outer, e.createdAt > o + aheadMax { return false }
        guard let people else { return vals(e, "h").count == 1 }
        return vals(e, "h").isEmpty && Set(people) == Set(vals(e, "p").map { $0.count > 1 ? $0[1] : "" }) && people.contains(e.pubkey)
    }

    /// The version a 2110 or a 1010 carries; nil: it doesn't count (never repaired).
    public static func version(_ x: Input, people: [String]?) -> Version? {
        let e = x.ev
        guard ofPlace(x, people), let type = one(e, "type").flatMap(Kind.init(rawValue:)), let n = one(e, "amount").flatMap(amount),
              let unit = one(e, "unit"), units[unit] != nil, let date = one(e, "date"), isDay(date),
              let payers = parts(e, "payer"), let shares = parts(e, "share"),
              payers.reduce(0, { $0 + $1.amount }) == n, shares.reduce(0, { $0 + $1.amount }) == n else { return nil }
        if type == .transfer, payers.count != 1 || shares.count != 1 || payers[0].who == shares[0].who { return nil }
        if let people, !(payers + shares).allSatisfy({ people.contains($0.who) }) { return nil }
        // the way it was split only reopens the editor: one that isn't whole reads as amounts
        let s = one(e, "split")
        let split: Split = s == "equal" ? .equal : s == "parts" && shares.allSatisfy({ $0.weight != nil }) ? .parts : .amounts
        func plain(_ l: [Part]) -> [Part] { l.map { Part(who: $0.who, amount: $0.amount) } }
        return Version(id: e.id, by: e.pubkey, at: e.createdAt, now: Draft(
            type: type, title: cut(e.content.jsTrim(), titleMax), amount: n, unit: unit, date: date, payers: plain(payers),
            shares: split == .parts ? shares : plain(shares), split: split, files: Array(files(e).prefix(4)), removed: one(e, "removed") == "1"))
    }

    /// The place's records from its events, in any order, newest day first. A removed record is
    /// there too, marked. An edit or a comment that names no record here is another thing's.
    public static func records(_ events: [Input], people: [String]?) -> [Record] {
        var seen = Set<String>(), out = [String: Record]()
        let all = events.filter { seen.insert($0.ev.id).inserted }
        for x in all where x.ev.kind == kind {
            guard var v = version(x, people: people) else { continue }
            v.now.removed = false   // a new record is never born removed
            out[x.ev.id] = Record(id: x.ev.id, author: x.ev.pubkey, at: x.ev.createdAt, versions: [v])
        }
        for x in all where x.ev.kind == editKind || x.ev.kind == commentKind {
            let e = x.ev
            guard let id = one(e, "e"), let r = out[id] else { continue }
            if e.kind == editKind {
                if let v = version(x, people: people), v.at >= r.at { out[id]!.versions.append(v) }
            } else if ofPlace(x, people), !e.content.jsTrim().isEmpty || !files(e).isEmpty {
                out[id]!.comments.append(Comment(id: e.id, by: e.pubkey, at: e.createdAt, text: cut(e.content.jsTrim(), 2000), files: files(e)))
            }
        }
        // the newest wins; the same second: the lowest id (NIP-01)
        return out.values.map { r in
            var r = r
            r.versions = [r.versions[0]] + r.versions.dropFirst().sorted { $0.at != $1.at ? $0.at < $1.at : $0.id > $1.id }
            r.comments.sort { $0.at != $1.at ? $0.at < $1.at : $0.id < $1.id }
            return r
        }
        .sorted { a, b in
            if a.now.now.date != b.now.now.date { return a.now.now.date > b.now.now.date }
            return a.at != b.at ? a.at > b.at : a.id < b.id
        }
    }

    // ---- splitting (the editor's) --------------------------------------------------------------

    /// AMOUNT over people by weight: each rounded down, the cents left over one each to the largest
    /// remainders; equal remainders: FIRST (who paid; for an income who received it), then
    /// ascending key. nil: nobody, a wrong weight, or somebody would get nothing.
    public static func split(_ amount: Int, _ who: [(who: String, weight: Int)], first: String) -> [Part]? {
        guard Expenses.amount(String(amount)) != nil, (1...peopleMax).contains(who.count), Set(who.map(\.who)).count == who.count,
              who.allSatisfy({ (1...weightMax).contains($0.weight) }) else { return nil }
        let total = who.reduce(0) { $0 + $1.weight }
        var l = who.map { Part(who: $0.who, amount: amount * $0.weight / total, weight: $0.weight) }
        let rest = who.map { amount * $0.weight % total }
        let order = who.indices.sorted { a, b in
            if rest[a] != rest[b] { return rest[a] > rest[b] }
            if (who[a].who == first) != (who[b].who == first) { return who[a].who == first }
            return who[a].who < who[b].who
        }
        for i in order.prefix(amount - l.reduce(0) { $0 + $1.amount }) { l[i].amount += 1 }
        return l.allSatisfy { $0.amount > 0 } ? l : nil
    }

    /// What is still to place (negative: too much); Add stays locked until it is 0.
    public static func left(_ amount: Int, _ parts: [Part]) -> Int { amount - parts.reduce(0) { $0 + $1.amount } }

    // ---- balances ------------------------------------------------------------------------------

    /// Each currency apart: who is owed (+) or owes (−); people at zero are left out.
    public static func balances(_ list: [Record]) -> [String: [String: Int]] {
        var all = [String: [String: Int]]()
        for r in list where !r.now.now.removed {
            let v = r.now.now, sign = v.type == .income ? -1 : 1
            for p in v.payers { all[v.unit, default: [:]][p.who, default: 0] += sign * p.amount }
            for s in v.shares { all[v.unit, default: [:]][s.who, default: 0] -= sign * s.amount }
        }
        return all.mapValues { $0.filter { $0.value != 0 } }.filter { !$0.value.isEmpty }
    }

    public struct Payment: Codable, Hashable, Sendable {
        public let from: String, to: String, amount: Int
        public init(from: String, to: String, amount: Int) { self.from = from; self.to = to; self.amount = amount }
    }

    /// The payments that bring one currency's balances to zero: the one who owes most pays the one
    /// who is owed most, again and again; equal amounts: ascending key.
    public static func settle(_ balances: [String: Int]) -> [Payment] {
        var left = balances, out = [Payment]()
        func most(_ s: Int) -> String? {
            left.filter { $0.value * s > 0 }.min { a, b in a.value != b.value ? a.value * s > b.value * s : a.key < b.key }?.key
        }
        while let from = most(-1), let to = most(1) {
            let n = min(-left[from]!, left[to]!)
            out.append(Payment(from: from, to: to, amount: n))
            left[from]! += n
            left[to]! -= n
        }
        return out
    }

    // ---- writing -------------------------------------------------------------------------------

    /// "42.50": the amount with its currency's decimals, a point always (the `alt` tag).
    public static func amountText(_ n: Int, _ unit: String) -> String {
        let d = units[unit] ?? 2
        guard d > 0 else { return String(n) }
        let s = String(repeating: "0", count: max(0, d + 1 - String(n).count)) + String(n)
        return String(s.dropLast(d)) + "." + String(s.suffix(d))
    }

    /// The tags of a whole version, without the place's own (h, or p). For an edit, put
    /// ["e", <the 2110's id>] first.
    public static func tags(_ x: Draft) -> [Tag] {
        let title = x.title.jsTrim()
        var out: [Tag] = [["type", x.type.rawValue], ["amount", String(x.amount)], ["unit", x.unit], ["date", x.date]]
        out += x.payers.map { ["payer", $0.who, String($0.amount)] }
        for s in x.shares {
            let base = ["share", s.who, String(s.amount)]
            switch x.split {
            case .equal: out.append(base + ["1"])
            case .parts: out.append(base + [String(s.weight ?? 1)])
            case .amounts: out.append(base)
            }
        }
        out.append(["split", x.split.rawValue])
        out.append(["alt", "\(x.type.rawValue.capitalized) of \(x.unit.uppercased()) \(amountText(x.amount, x.unit))" + (title.isEmpty ? "" : ": " + title)])
        out += x.files
        if x.removed { out.append(["removed", "1"]) }
        return out
    }

    /// The date an edit is sent with: now, and always after the version it changes.
    public static func editAt(_ now: Int, _ r: Record) -> Int { max(now, r.now.at + 1) }

    public enum Change: String, Sendable { case removed, restored, type, title, amount, date, payers, shares, files }

    /// What changed between two versions, for the history.
    public static func changes(_ a: Draft, _ b: Draft) -> [Change] {
        func flat(_ l: [Part]) -> Set<Part> { Set(l.map { Part(who: $0.who, amount: $0.amount) }) }
        var out = [Change]()
        if a.removed != b.removed { out.append(b.removed ? .removed : .restored) }
        if a.type != b.type { out.append(.type) }
        if a.title != b.title { out.append(.title) }
        if a.amount != b.amount || a.unit != b.unit { out.append(.amount) }
        if a.date != b.date { out.append(.date) }
        if flat(a.payers) != flat(b.payers) { out.append(.payers) }
        if flat(a.shares) != flat(b.shares) { out.append(.shares) }
        if a.files != b.files { out.append(.files) }
        return out
    }

    /// Whether the copy of a conversation's expense event to RECIPIENT is silent (no push): only
    /// somebody else who is in a new record is told.
    public static func copyIsSilent(_ e: NostrEvent, to recipient: String) -> Bool {
        e.kind != kind || recipient == e.pubkey || !(vals(e, "payer") + vals(e, "share")).contains { $0.count > 1 && $0[1] == recipient }
    }

    // ---- the setting ---------------------------------------------------------------------------

    public struct Setting: Codable, Equatable, Sendable {
        public enum Who: String, Codable, Sendable { case stewards, everyone }
        public let on: Bool, who: Who, unit: String
        public init(on: Bool, who: Who, unit: String) { self.on = on; self.who = who; self.unit = unit }
        /// ["expenses", "stewards" | "everyone" | "off", <unit>]; nil: not a valid one.
        public init?(tag t: Tag) {
            guard t.count > 2, t[0] == "expenses", Expenses.units[t[2]] != nil else { return nil }
            if t[1] == "off" { self.init(on: false, who: .stewards, unit: t[2]) } else if let w = Who(rawValue: t[1]) { self.init(on: true, who: w, unit: t[2]) } else { return nil }
        }
    }

    /// A place's setting: the newest event that carries a valid tag (a group: its 9007, 9002 and
    /// 39000; a conversation: its 30078 rumors, never "stewards"). nil: never set, so off.
    public static func setting(_ events: [Input], people: [String]?) -> Setting? {
        var best: (at: Int, id: String, s: Setting)?
        for x in events {
            let e = x.ev, t = vals(e, "expenses")
            guard t.count == 1, let s = Setting(tag: t[0]) else { continue }
            if let o = x.outer, e.createdAt > o + aheadMax { continue }
            if people != nil {
                guard e.kind == settingKind, one(e, "d") == settingD, ofPlace(x, people), !s.on || s.who == .everyone else { continue }
            } else if ![9007, 9002, 39000].contains(e.kind) { continue }
            if let b = best, b.at > e.createdAt || (b.at == e.createdAt && b.id < e.id) { continue }
            best = (e.createdAt, e.id, s)
        }
        return best?.s
    }

    // ---- who may (§5). WHO: one person as the keys that act for them, an agent's with its person's --

    /// Somebody of the place is offered to add, change and remove.
    public static func mayAdd(_ s: Setting?, steward: Bool) -> Bool { s.map { $0.on && ($0.who == .everyone || steward) } ?? false }

    /// A repayment one of WHO made or received.
    static func ownRepayment(_ v: Draft, _ who: [String]) -> Bool { v.type == .transfer && (v.payers + v.shares).contains { who.contains($0.who) } }
    /// As it was added and as it is now: a transfer changed into something else isn't one.
    private static func staysOwn(_ r: Record, _ who: [String]) -> Bool { ownRepayment(r.versions[0].now, who) && ownRepayment(r.now.now, who) }

    /// "Settle" is offered on a payment: to who pays and who is paid, a steward or not.
    public static func maySettle(_ s: Setting?, _ p: Payment, who: [String]) -> Bool { s?.on == true && (who.contains(p.from) || who.contains(p.to)) }

    /// Changing, removing or putting back is offered: to whoever may add, else for the repayment
    /// one recorded oneself, and a removed one only when one removed it oneself.
    public static func mayChange(_ s: Setting?, steward: Bool, _ r: Record, who: [String]) -> Bool {
        mayAdd(s, steward: steward) || (s?.on == true && who.contains(r.author) && staysOwn(r, who) && (!r.now.now.removed || who.contains(r.now.by)))
    }

    /// What a change may make of it: one's own repayment stays a transfer between the same two.
    public static func mayBecome(_ s: Setting?, steward: Bool, _ r: Record, _ d: Draft, who: [String]) -> Bool {
        func two(_ v: Draft) -> [String] { (v.payers + v.shares).map(\.who).sorted() }
        return mayAdd(s, steward: steward) || (mayChange(s, steward: steward, r, who: who) && d.type == .transfer && two(d) == two(r.now.now))
    }

    /// "Added by someone who isn't a steward". AT: the setting that stood when it was added;
    /// STEWARD and WHO: its author.
    public static func isMarked(_ at: Setting?, steward: Bool, _ r: Record, who: [String]) -> Bool {
        at?.on == true && !mayAdd(at, steward: steward) && !staysOwn(r, who)
    }
}
