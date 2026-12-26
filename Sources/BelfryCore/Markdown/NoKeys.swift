import Foundation

// UI-120 (vectors/no-keys.json, made by Android, the same file on web, iPhone and Android): a key
// or an event id is never shown as text. Somebody this belfry knows reads as their name; any other
// npub, nprofile, naddr, nevent, note or nsec as "…". 64 hex characters stay where they are a word
// (a checksum) and are cut inside an address. Code stays as written but for an nsec.
// Only for what is DRAWN: what is saved, sent, edited or copied never goes through here.

public enum NoKeys {
    /// The name of a person by their key (hex); "" for somebody not known here.
    public typealias Name = (String) -> String

    private static let key = "(?:npub|nprofile|naddr|nevent|note|nsec)1[02-9ac-hj-np-z]{20,}"
    static let addressRx = Rx(key + "|(?<![0-9a-z])[0-9a-f]{64}(?![0-9a-z])", [.caseInsensitive])
    static let secretRx = Rx("nsec1[02-9ac-hj-np-z]{20,}", [.caseInsensitive])
    /// An address (1), a reference to something by its naddr (2: named where it is drawn), or a key (4)
    /// with the @ before it (3).
    static let textRx = Rx("(https?://[^\\s<>()]+[^\\s<>().,;:!?'\"])|(nostr:naddr1[02-9ac-hj-np-z]{20,400})|(?:nostr:)?(@?)(\(key))", [.caseInsensitive])

    /// An address as it is shown, whole: each key in it is "…". Shorten it afterwards.
    public static func address(_ url: String) -> String { addressRx.replace(url, with: "…") }

    /// Code as it is shown.
    static func code(_ s: String) -> String { secretRx.replace(s, with: "…") }

    /// The person an npub or nprofile stands for (hex).
    static func person(_ key: String) -> String? {
        let k = key.lowercased()
        if k.hasPrefix("npub1") { return Bech32.pubkey(npub: k) }
        guard k.hasPrefix("nprofile1"), let (hrp, data) = Bech32.decode(k), hrp == "nprofile" else { return nil }
        let b = [UInt8](data)
        var i = 0
        while i + 2 <= b.count {
            let len = Int(b[i + 1])
            guard i + 2 + len <= b.count else { return nil }
            if b[i] == 0 { return len == 32 ? Data(b[(i + 2)..<(i + 2 + len)]).hex : nil }
            i += 2 + len
        }
        return nil
    }

    enum Part { case text(String), person(String, name: String) }

    /// KEEPREFS: a `nostr:naddr1…` is left for whoever draws it (it is named there), else "…".
    static func parts(_ s: String, _ name: Name, keepRefs: Bool = false) -> [Part] {
        let ms = textRx.matches(s)
        if ms.isEmpty { return [.text(s)] }
        let ns = s as NSString
        var out = [Part](), text = "", at = 0
        for m in ms {
            text += ns.substring(with: NSRange(location: at, length: m.range.location - at))
            at = m.range.location + m.range.length
            if let url = m[1] { text += address(url) }
            else if let ref = m[2] { text += keepRefs ? ref : "…" }
            else if let pk = person(m[4] ?? ""), case let n = name(pk), !n.isEmpty {
                if !text.isEmpty { out.append(.text(text)); text = "" }
                out.append(.person(pk, name: n))
            } else { text += (m[3] ?? "") + "…" }
        }
        text += ns.substring(from: at)
        if !text.isEmpty { out.append(.text(text)) }
        return out
    }

    /// Plain words (a title, a one-line text, a card's words) as they are shown.
    public static func words(_ s: String, _ name: Name) -> String { words(s, name, keepRefs: false) }

    static func words(_ s: String, _ name: Name, keepRefs: Bool) -> String {
        parts(s, name, keepRefs: keepRefs).map { p -> String in
            switch p {
            case .text(let t): return t
            case .person(_, let n): return "@" + n
            }
        }.joined()
    }

    /// A message as it is drawn: a known person is a mention, in a link's own words their plain
    /// name. A bare address stays a link to itself; whoever draws it shows `address`.
    public static func shown(_ blocks: [MDBlock], _ name: Name) -> [MDBlock] {
        blocks.map { b in
            switch b {
            case .paragraph(let l): return .paragraph(l.map { nodes($0, name) })
            case .heading(let n, let l): return .heading(level: n, nodes(l, name))
            case .list(let o, let l): return .list(ordered: o, l.map { nodes($0, name) })
            case .quote(let l): return .quote(l.map { nodes($0, name) })
            case .code(let s): return .code(code(s))
            }
        }
    }

    static func nodes(_ list: [MDInline], _ name: Name, inLink: Bool = false) -> [MDInline] {
        var out = [MDInline]()
        for n in list {
            switch n {
            case .text(let s):
                if inLink { out.append(.text(words(s, name, keepRefs: true))); continue }
                for p in parts(s, name, keepRefs: true) {
                    switch p {
                    case .text(let t): out.append(.text(t))
                    case .person(let pk, _): if let npub = Bech32.npub(pk) { out.append(.mention(npub: npub)) }
                    }
                }
            case .code(let s): out.append(.code(code(s)))
            case .link(let href, let c): out.append(c == [.text(href)] ? n : .link(href: href, nodes(c, name, inLink: true)))
            case .bold(let c): out.append(.bold(nodes(c, name, inLink: inLink)))
            case .italic(let c): out.append(.italic(nodes(c, name, inLink: inLink)))
            case .strike(let c): out.append(.strike(nodes(c, name, inLink: inLink)))
            case .mention, .topic: out.append(n)
            }
        }
        return out
    }
}

public extension Markdown {
    /// TEXT for drawing: parsed, keys and ids hidden (UI-120).
    static func shown(_ text: String, _ name: NoKeys.Name) -> [MDBlock] {
        let blocks = parse(text)
        return NoKeys.addressRx.test(text) ? NoKeys.shown(blocks, name) : blocks
    }
}

public extension Derive {
    /// Plain words somebody wrote (a to-do's title, a comment, an answer) as they are shown. Never
    /// for what is saved, sent, edited or copied.
    func shownWords(_ s: String) -> String { NoKeys.words(s, realName) }

    /// A name or a title without its keys; nil: there is none in it. The model's names and titles
    /// (groups, events, proposals) go through here, and keep the whole one beside it.
    internal func withoutKeys(_ s: String) -> String? {
        guard s.utf8.count >= 25 else { return nil } // the shortest key
        let shown = shownWords(s)
        return shown == s ? nil : shown
    }

    /// An event from elsewhere (the belfry's API), its title as it is drawn.
    func withoutKeys(_ e: CalEvent) -> CalEvent {
        guard let t = withoutKeys(e.fullTitle) else { return e }
        var out = e
        out.wholeTitle = e.fullTitle
        out.title = t
        return out
    }
}
