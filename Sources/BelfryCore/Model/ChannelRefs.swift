import Foundation

// Channel references (SPEC 19.14; the web chat's model.ts channelRef / channelOfNaddr / plainRefs,
// belfry-chat 4d5682d). A channel picked after "#" in the composer is written as `nostr:naddr1…`
// (kind 39000, the group's metadata, by the relay's key, d = group id, the groups relay as hint)
// and shown as "#name" that opens the channel. A "#word" typed by hand stays a topic.

public enum ChannelRefs {
    public static let kind = 39000
    /// A reference in a text; group 1 = the bare naddr.
    public static let naddrRx = Rx("nostr:(naddr1[02-9ac-hj-np-z]{20,400})")
    static let npubLoose = Rx("nostr:npub1[02-9ac-hj-np-z]+")
    static let picker = Rx("(^|[^\\p{L}\\p{N}_&/])#([\\p{L}\\p{N}_-]{0,30})$")

    /// The group id an naddr (without `nostr:`) points to, if it is a NIP-29 group's metadata.
    public static func groupOf(_ naddr: String) -> String? {
        guard let a = Nip19.decodeNaddr(naddr), a.kind == kind else { return nil }
        return a.identifier
    }

    /// The query of an open # picker, given the text before the caret; nil when none is open.
    public static func query(beforeCaret: String) -> String? { picker.first(beforeCaret)?[2] }

    /// The text as sent: each picked "#Name" (longest first) → its `nostr:naddr…`.
    /// Several picks may share a label (two references to channels whose names are unknown, both
    /// "#channel"): their occurrences take the refs in order, the last ref for any extra one.
    public static func substitute(_ text: String, picked: [(label: String, ref: String)]) -> String {
        var out = text
        var labels = [String](), refs = [String: [String]]()
        for p in picked {
            if refs[p.label] == nil { labels.append(p.label) }
            if !(refs[p.label] ?? []).contains(p.ref) { refs[p.label, default: []].append(p.ref) }
        }
        for label in labels.sorted(by: { $0.utf16.count > $1.utf16.count }) {
            let rs = refs[label]!
            let parts = out.components(separatedBy: label)
            if parts.count == 1 { continue }
            var joined = parts[0]
            for (k, part) in parts.dropFirst().enumerated() { joined += rs[min(k, rs.count - 1)] + part }
            out = joined
        }
        return out
    }

    /// Replaces every match of RE in TEXT by what F returns for it.
    static func replaceAll(_ re: Rx, in text: String, _ f: (Rx.Match) -> String) -> String {
        let ms = re.matches(text)
        if ms.isEmpty { return text }
        let ns = text as NSString
        var out = ""
        var at = 0
        for m in ms {
            out += ns.substring(with: NSRange(location: at, length: m.range.location - at))
            out += f(m)
            at = m.range.location + m.range.length
        }
        out += ns.substring(from: at)
        return out
    }

    /// A channel whose name is not known in a reference: the kind's word, never the id ("#channel",
    /// "#group", "#event", "#proposal"; the lead, 2026-11-18, vectors/channel-refs.json "plain").
    /// The naddr stays behind it, so editing and sending again loses nothing.
    static func unknownLabel(_ id: String) -> String { Group.kindWord(id) }

    /// One-line previews (plainRefs): mentions as NPUB, channel references as "#name" (NAMEOF gives
    /// a known channel's name; the kind's word otherwise), other naddrs as they are.
    /// PERSON, when given, names each mention from its key (hex; "" when the address can't be read)
    /// in place of NPUB.
    public static func plain(_ text: String, npub: String = "@…", person: ((String) -> String)? = nil, nameOf: (String) -> String?) -> String {
        let noKeys = replaceAll(npubLoose, in: text) { m in
            guard let person else { return npub }
            return person(Bech32.pubkey(npub: String(m.whole.dropFirst("nostr:".count))) ?? "")
        }
        return replaceAll(naddrRx, in: noKeys) { m in
            guard let id = groupOf(m[1] ?? "") else { return m.whole }
            return "#" + (nameOf(id).flatMap { $0.isEmpty ? nil : $0 } ?? ChannelRefs.unknownLabel(id))
        }
    }
}

/// A channel the # picker offers, with the reference a pick writes.
public struct ChannelPick: Hashable, Sendable { public let group: Group; public let ref: String }

extension Derive {
    /// "nostr:naddr1…" for a channel, or nil when its metadata hasn't been seen.
    public func channelRef(_ id: String) -> String? {
        guard let pubkey = metaAuthors[id] else { return nil }
        let relays = ctx.groupsRelay.isEmpty ? [] : [ctx.groupsRelay]
        return Nip19.naddr(Nip19.Addr(kind: ChannelRefs.kind, pubkey: pubkey, identifier: id, relays: relays)).map { "nostr:" + $0 }
    }

    /// Text for one-line previews: mentions as "@…" (or NPUB), each reference to something of this
    /// belfry (a channel, event, to-do, message, person, drop box…) as its name, or its generic
    /// word when it isn't known here; never its address (SPEC 19.61, vectors/references.json
    /// `plain`). LINKS false (text that is copied or kept, not shown): only channel references are
    /// named, addresses stay.
    public func plainRefs(_ text: String, npub: String = "@…", links: Bool = true) -> String {
        if !links { return ChannelRefs.plain(text, npub: npub) { self.group($0)?.fullName } }
        var t = text
        if t.contains("nostr:") {
            // somebody known reads as in the message itself, "@Lina Moreau" (UI-120)
            t = ChannelRefs.replaceAll(Derive.mentionOrAddressRx, in: t) { m in
                guard let npub = m[1], let pk = Bech32.pubkey(npub: npub), case let n = self.realName(pk), !n.isEmpty else { return m.whole }
                return "@" + n
            }
        }
        if t.contains("nostr:") || t.contains("https://") { t = References.plain(t, domain: ctx.domain, npub: npub) { self.plainName($0) } }
        return shownWords(t)
    }

    /// A message's words for a title or a one-line preview: references and mentions by name
    /// (`plainRefs`), no Markdown marks (**, _, ~~, `, #, >, bullets; a link as its label), on one
    /// line. Xavier, 2026-12-22: "**Yas Place in Etterbeek…" in a thread's bar; a title is plain text.
    public func plainLine(_ text: String, npub: String = "@…") -> String {
        // the marks go first: a name put in before them can hold a "_" or a "*" of its own
        Derive.lineSpacesRx.replace(plainRefs(Markdown.unmarked(text), npub: npub), with: " ").jsTrim()
    }
    private static let mentionOrAddressRx = Rx("https?://[^\\s<>()]+|nostr:(npub1[02-9ac-hj-np-z]{58})")
    private static let lineSpacesRx = Rx("\\s+")

    private static let channelWordsRx = Rx("[\\s_-]+")

    /// The # picker: channels (not events' chats) whose id starts with the query or whose name has
    /// a word that does; most recently active first; at most 6.
    public func channelCandidates(_ query: String, limit: Int = 6) -> [ChannelPick] {
        let q = query.lowercased()
        return groups()
            .filter { g in !g.isEvent && (g.id.lowercased().hasPrefix(q) || Derive.channelWordsRx.replace(g.name.lowercased(), with: " ").split(separator: " ").contains { $0.hasPrefix(q) }) }
            .compactMap { g in channelRef(g.id).map { ChannelPick(group: g, ref: $0) } }
            .enumerated().sorted { $0.element.group.lastActivity != $1.element.group.lastActivity ? $0.element.group.lastActivity > $1.element.group.lastActivity : $0.offset < $1.offset }
            .prefix(limit).map(\.element)
    }

    /// For editing: each reference shown again as "#Name"; returns the text and the picks to send back.
    public func unsubstituteChannels(_ text: String) -> (text: String, picked: [(label: String, ref: String)]) {
        var picked = [(label: String, ref: String)]()
        let out = ChannelRefs.replaceAll(ChannelRefs.naddrRx, in: text) { m in
            guard let id = ChannelRefs.groupOf(m[1] ?? "") else { return m.whole }
            let label = "#" + ((group(id)?.named == true ? group(id)!.name : nil) ?? ChannelRefs.unknownLabel(id))
            if !picked.contains(where: { $0.label == label && $0.ref == m.whole }) { picked.append((label, m.whole)) }
            return label
        }
        return (out, picked)
    }
}
