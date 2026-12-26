import Foundation

// Several accounts on one device (SPEC 19.24; Android core/accounts). An account is one identity
// in one belfry, id `<pubkey>@<domain>`. Everything of it is kept under its SLOT ("" for the first,
// then "a2", "a3"…; a numbered slot is never given twice): the session in the Keychain, its own
// SQLite file, its drafts and settings, the push device key K. This list holds no secret.

public struct AccountEntry: Codable, Hashable, Sendable, Identifiable {
    public var slot: String
    public var domain: String
    /// nil until the signer said who this is (a session stored before the key was known)
    public var pubkey: String?
    public var name: String = ""
    public var address: String = ""
    public var community: String = ""
    public var picture: String = ""
    public var guest: Bool = false
    /// Their role's name there ("Steward", "Member", "Gardener"), as last seen; nil before that.
    public var role: String?
    /// Every name of its belfry (belfry.json `domains`: primary, also, redirects, and `domain`), as
    /// last read; nil before that. One belfry under two names is one belfry.
    public var names: [String]?

    /// Its session was ended elsewhere (docs/encrypted.md §16.6): what it keeps stays, hidden, until
    /// the same account signs in again. Nil: it works.
    public var closed: RemovedDevice.Why?

    public init(slot: String, domain: String, pubkey: String?) {
        self.slot = slot; self.domain = domain; self.pubkey = pubkey
    }

    public var id: String { (pubkey ?? "?") + "@" + domain }
    /// DOMAIN (or one of NAMES, another reading of the same belfry.json) is a name of its belfry.
    public func isIn(_ d: String, names other: Set<String> = []) -> Bool {
        let mine = Set(([domain] + (names ?? [])).map { $0.lowercased() })
        return mine.contains(d.lowercased()) || !mine.isDisjoint(with: other)
    }
    /// What the switcher writes under the name: name@domain, "Guest · community", or the community.
    public var line: String {
        let place = community.isEmpty ? domain : community
        if guest { return "Guest · " + place }
        return address.isEmpty ? place : address
    }
    /// The accounts screen's line (board home/accounts): "Riverside Commons · Steward",
    /// "Guest · Riverside Commons", or the community alone while the role is not known.
    public var placeLine: String {
        let place = community.isEmpty ? domain : community
        if guest { return "Guest · " + place }
        guard let role, !role.isEmpty else { return place }
        return place + " · " + role
    }
}

public struct AccountList: Codable, Hashable, Sendable {
    public var accounts: [AccountEntry] = []
    /// the open account's slot
    public var current: String?
    /// the next numbered slot ("a2" first)
    public var nextSlot = 2

    public init() {}

    public var open: AccountEntry? { accounts.first { $0.slot == current } }
    public func entry(_ slot: String) -> AccountEntry? { accounts.first { $0.slot == slot } }

    /// A device of earlier versions: its one saved session becomes the account in slot "", whose
    /// names are the old ones (nothing moved, nothing signed again).
    public static func migrated(existing: (domain: String, pubkey: String?)?) -> AccountList {
        var l = AccountList()
        if let e = existing {
            l.accounts = [AccountEntry(slot: "", domain: e.domain, pubkey: e.pubkey)]
            l.current = ""
        }
        return l
    }

    /// The slot for an identity signing in: its own when it is on the device already (same
    /// domain and key), else "" when free, else a new numbered one. It becomes the open account.
    /// NAMES: every name of that belfry (its belfry.json `domains`): an account is one key in one
    /// belfry, whatever name was typed (xavier@belfry.sh and xavier@openbelfry.org are one).
    public mutating func adopt(domain: String, pubkey: String?, names: Set<String> = []) -> (slot: String, isNew: Bool) {
        if let pubkey, let e = accounts.first(where: { $0.pubkey == pubkey && $0.domain == domain }) ?? have(pubkey: pubkey, domain: domain, names: names) {
            current = e.slot
            return (e.slot, false)
        }
        let slot: String
        if !accounts.contains(where: { $0.slot == "" }) {
            slot = ""
        } else {
            slot = "a\(nextSlot)"
            nextSlot += 1
        }
        accounts.append(AccountEntry(slot: slot, domain: domain, pubkey: pubkey))
        current = slot
        return (slot, true)
    }

    /// An account in the belfry DOMAIN names (NAMES: its other names): the open one if it is
    /// there, else a member's before a guest's (a community's QR code switches to it).
    public func anyIn(_ domain: String, names: Set<String> = []) -> AccountEntry? {
        let here = accounts.filter { $0.isIn(domain, names: names) }
        return here.first { $0.slot == current } ?? here.first { !$0.guest } ?? here.first
    }

    /// The account of PUBKEY in the belfry DOMAIN names (NAMES: its other names), if it is here.
    public func have(pubkey: String, domain: String, names: Set<String> = []) -> AccountEntry? {
        accounts.first { $0.pubkey == pubkey && $0.isIn(domain, names: names) }
    }

    /// The member account a typed `name@domain` is, if it is here: the same name in the same
    /// belfry under any of its names. Known without asking anyone, so before any sign-in starts.
    public func have(address: String) -> AccountEntry? {
        let a = address.lowercased()
        guard let at = a.lastIndex(of: "@") else { return nil }
        let name = String(a[..<at]), host = String(a[a.index(after: at)...])
        guard !name.isEmpty else { return nil }
        return accounts.first { e in
            guard !e.guest, e.isIn(host), let eat = e.address.lastIndex(of: "@") else { return false }
            return e.address[..<eat].lowercased() == name
        }
    }

    /// The other accounts on this device that are SLOT's own: the same key in the same belfry,
    /// signed in under another of its names (before this was checked).
    public func duplicates(of slot: String) -> [AccountEntry] {
        guard let e = entry(slot), let pk = e.pubkey else { return [] }
        let names = Set(([e.domain] + (e.names ?? [])).map { $0.lowercased() })
        return accounts.filter { $0.slot != slot && $0.pubkey == pk && $0.isIn(e.domain, names: names) }
    }

    /// The names of SLOT's belfry, as just read.
    public mutating func setNames(_ slot: String, _ names: Set<String>) {
        guard let i = accounts.firstIndex(where: { $0.slot == slot }) else { return }
        let l = names.map { $0.lowercased() }.sorted()
        if accounts[i].names != l { accounts[i].names = l }
    }

    /// SLOT's session ended elsewhere (WHY), or it is signed in again (nil).
    public mutating func setClosed(_ slot: String, _ why: RemovedDevice.Why?) {
        guard let i = accounts.firstIndex(where: { $0.slot == slot }) else { return }
        accounts[i].closed = why
    }

    /// Takes SLOT off the list without changing which account is open (a duplicate merged away).
    public mutating func drop(_ slot: String) {
        guard slot != current else { return }
        accounts.removeAll { $0.slot == slot }
    }

    /// An account learnt its key (a session stored before the signer said it).
    public mutating func setPubkey(_ pubkey: String, slot: String) {
        guard let i = accounts.firstIndex(where: { $0.slot == slot }) else { return }
        accounts[i].pubkey = pubkey
    }

    /// What the switcher shows of SLOT (name, address, community, picture, guest).
    public mutating func describe(_ slot: String, name: String, address: String, community: String, picture: String, guest: Bool, role: String? = nil) {
        guard let i = accounts.firstIndex(where: { $0.slot == slot }) else { return }
        if let role { accounts[i].role = role }
        accounts[i].name = name; accounts[i].address = address; accounts[i].community = community
        accounts[i].picture = picture; accounts[i].guest = guest
    }

    /// Takes SLOT off the list; returns the account to open next (the one after it, else the one
    /// before), nil when none is left.
    public mutating func remove(_ slot: String) -> AccountEntry? {
        guard let i = accounts.firstIndex(where: { $0.slot == slot }) else { return open }
        accounts.remove(at: i)
        guard !accounts.isEmpty else { current = nil; return nil }
        let next = accounts[min(i, accounts.count - 1)]
        current = next.slot
        return next
    }

    // ---- where each account's things are kept --------------------------------------------------

    /// The Keychain account of its session.
    public static func sessionKey(_ slot: String) -> String { slot.isEmpty ? "session" : "session@" + slot }
    /// Its SQLite file name (slot "" keeps the earlier name).
    public static func dbName(domain: String, slot: String) -> String { slot.isEmpty ? "belfry-\(domain).sqlite" : "belfry-\(domain)@\(slot).sqlite" }
    /// A per-account UserDefaults key (slot "" keeps the earlier name).
    public static func defaultsKey(_ base: String, slot: String) -> String { slot.isEmpty ? base : base + "@" + slot }
}
