import Foundation

// Proposals (SPEC 19.8): NIP-23 kind 30023 text on the community relay, its own chat prop-…,
// status = NIP-32 label belfry/proposal-status, vote = NIP-88 kind 1068 / 1018 per version.

public enum ProposalStatus: String, Sendable, CaseIterable {
    case draft, feedback, voting, passed, rejected, closed
    public var label: String {
        switch self {
        case .draft: return "Draft"
        case .feedback: return "Open for feedback"
        case .voting: return "Open for votes"
        case .passed: return "Passed"
        case .rejected: return "Rejected"
        case .closed: return "Closed"
        }
    }
    public var isOpen: Bool { self == .draft || self == .feedback || self == .voting }
}

/// One version of a proposal (its Versions tab).
public struct ProposalVersion: Hashable, Sendable, Identifiable {
    public let version: Int
    public let at: Int
    public let by: String
    public let note: String
    public let text: String?
    public var id: Int { version }
}

public struct Poll: Hashable, Sendable {
    public let ev: NostrEvent
    public let version: Int
    /// pubkey → option id ("yes", "no", "abstain")
    public let votes: [String: String]

    /// The choices this poll really has (its NIP-88 `option` tags, in order); the three default
    /// ones when it names none.
    public var options: [(id: String, label: String)] {
        var out = [(id: String, label: String)]()
        for t in ev.tags where t.count >= 2 && t[0] == "option" && !t[1].isEmpty && !out.contains(where: { $0.id == t[1] }) {
            out.append((t[1], t.count > 2 && !t[2].isEmpty ? t[2] : t[1]))
        }
        return out.isEmpty ? Proposal.voteOptions : out
    }
}

/// The address of a website version's preview (web previewLink): preview.<domain>/p/<npub>[@name].
public func websitePreviewLink(_ ref: String, domain: String) -> String? {
    guard let m = Rx("^nsite:(npub1[02-9ac-hj-np-z]{58})(?:/([a-z0-9-]{1,13}))?$").first(ref), let npub = m[1] else { return nil }
    return "https://preview.\(domain)/p/\(npub)" + (m[2].map { "@" + $0 } ?? "")
}

public struct Proposal: Hashable, Sendable, Identifiable {
    public let coord: String
    public let d: String
    public let ev: NostrEvent
    public let author: String
    public let groupId: String
    /// What is drawn: no key in it (UI-120).
    public let title: String
    var wholeTitle: String? = nil
    /// The title as it was written: for editing and for what is sent.
    public var fullTitle: String { wholeTitle ?? title }
    public let summary: String
    public let text: String
    public let version: Int
    public let status: ProposalStatus
    public let poll: Poll?
    /// A new version of the website (its nsite ref), live once a belfry admin marks it Passed.
    public var website: String? = nil
    /// The parts of the site that version is for (its `path` tags); empty = the whole site.
    public var paths: [String] = []

    public var id: String { coord }

    /// The line under a website version's preview: what goes live, and where.
    public func websiteLine(domain: String) -> String {
        if paths.isEmpty {
            return status == .passed ? "Passed: it is (or is about to be) live at \(domain)."
                : "A new version of \(domain): it goes live once a belfry admin marks this proposal Passed."
        }
        let parts = paths.joined(separator: ", ")
        return status == .passed ? "Passed: \(parts) on \(domain) is (or is about to be) this version. The rest of the site stays as it is."
            : "A new version of \(parts) on \(domain), nothing else: it goes live once a belfry admin marks this proposal Passed."
    }
    public static let voteOptions: [(id: String, label: String)] = [("yes", "Yes"), ("no", "No"), ("abstain", "Abstain")]

    /// option id → count
    public var tally: [String: Int] {
        var out = [String: Int]()
        for v in (poll?.votes ?? [:]).values { out[v, default: 0] += 1 }
        return out
    }

    /// The choices to vote on: the current poll's own options (Yes / No / Abstain by default).
    public var options: [(id: String, label: String)] { poll?.options ?? Proposal.voteOptions }

    /// Votes are open on the current version.
    public var votingNow: Bool { status == .voting && poll != nil && poll!.version == version }
}

extension Derive {
    func computeProposals() -> [Proposal] {
        var latest = [String: NostrEvent](), order = [String]()
        for e in ofKind(30023) where e.hasTag("t", "proposal") {
            let coord = "30023:\(e.pubkey):\(e.tag("d") ?? "")"
            if let prev = latest[coord], !Derive.byTime(prev, e) { continue }
            if latest[coord] == nil { order.append(coord) }
            latest[coord] = e
        }
        let del = deleted()
        var out = [Proposal]()
        for coord in order {
            let e = latest[coord]!
            if del.contains(coord) { continue }
            let groupId = e.tag("h") ?? ""
            let g = group(groupId)
            let parent = g?.parent.flatMap { group($0) }
            // a steward of the belfry (belfry.json admins) decides ANY proposal, whatever its parent,
            // known or not (the lead, 21 Dec; web chat b0a9601): their label counts for every reader
            func may(_ pk: String) -> Bool { pk == e.pubkey || isBelfryAdmin(pk) || (g?.admins.contains(pk) ?? false) || (parent?.admins.contains(pk) ?? false) }
            var status = ProposalStatus(rawValue: e.tag("status") ?? "") ?? .draft
            var statusAt = 0
            var pollEv: NostrEvent?
            for x in inGroup(groupId) {
                if x.kind == 1985, x.tag("L") == Derive.proposalNS, may(x.pubkey), x.createdAt >= statusAt,
                   let l = ProposalStatus(rawValue: x.tags.first(where: { $0.count >= 3 && $0[0] == "l" && $0[2] == Derive.proposalNS })?[1] ?? "") {
                    status = l
                    statusAt = x.createdAt
                }
                if x.kind == 1068, x.tag("a") == coord, pollEv == nil || Derive.byTime(pollEv!, x) { pollEv = x }
            }
            var poll: Poll?
            if let p = pollEv {
                var votes = [String: String](), at = [String: Int]()
                for x in ofKind(1018) where x.tag("e") == p.id {
                    if (at[x.pubkey] ?? -1) > x.createdAt { continue }
                    if let r = x.tag("response"), !r.isEmpty { votes[x.pubkey] = r; at[x.pubkey] = x.createdAt }
                }
                let v = Int(p.tag("version") ?? "") ?? 0
                poll = Poll(ev: p, version: v == 0 ? 1 : v, votes: votes)
            }
            let version = Int(e.tag("version") ?? "") ?? 0
            let title = e.tag("title") ?? "", hidden = withoutKeys(title)
            out.append(Proposal(coord: coord, d: e.tag("d") ?? "", ev: e, author: e.pubkey, groupId: groupId,
                                title: title.isEmpty ? "Untitled proposal" : hidden ?? title, wholeTitle: hidden == nil ? nil : title, summary: e.tag("summary") ?? "", text: e.content,
                                version: version == 0 ? 1 : version, status: status, poll: poll,
                                website: e.tag("website").flatMap { $0.isEmpty ? nil : $0 },
                                paths: e.tags.compactMap { $0.count >= 2 && $0[0] == "path" && !$0[1].isEmpty ? $0[1] : nil }))
        }
        return out
    }

    /// The proposal whose chat this group is.
    public func proposalFor(_ groupId: String) -> Proposal? { proposalByGroup[groupId] }

    public func proposalsIn(_ parent: String) -> [Proposal] { proposals.filter { group($0.groupId)?.parent == parent } }

    /// Who may change a proposal's status: its author, the belfry's stewards, and the admins of its chat or its parent.
    public func canDecide(_ p: Proposal) -> Bool {
        let g = group(p.groupId)
        let parent = g?.parent.flatMap { group($0) }
        return me == p.author || isBelfryAdmin(me) || (g?.admins.contains(me) ?? false) || (parent?.admins.contains(me) ?? false)
    }

    public func myVote(_ p: Proposal) -> String? { p.poll?.votes[me] }
    public func needsMyVote(_ p: Proposal) -> Bool { p.votingNow && p.poll?.votes[me] == nil }

    /// "X of Y members have" voted (SPEC 19.39; web voteCounts): X = votes on the current poll,
    /// Y = the proposal chat's members and the voters themselves.
    public func voteTurnout(_ p: Proposal) -> (voted: Int, of: Int) {
        let voters = Set((p.poll?.votes ?? [:]).keys)
        let members = group(p.groupId)?.members ?? []
        return (voters.count, members.union(voters).count)
    }

    /// Who voted what on the current poll: option id → voters (names sorted by the caller).
    public func votesByOption(_ p: Proposal) -> [String: [String]] {
        var out = [String: [String]]()
        for (pk, o) in p.poll?.votes ?? [:] { out[o, default: []].append(pk) }
        return out.mapValues { $0.sorted() }
    }

    /// The versions it had, newest first (web proposalVersions): version 1 (when its card was
    /// posted, by its author), then each "📝 Version N" note in its chat (kind 9 with `version` ≥ 2
    /// and `a` = the proposal), with that version's text when this device still holds its 30023.
    static let versionNote = Rx("^📝 Version \\d+:?\\s*")

    public func proposalVersions(_ p: Proposal) -> [ProposalVersion] {
        var texts = [Int: String]()
        for e in ofKind(30023) where "30023:\(e.pubkey):\(e.tag("d") ?? "")" == p.coord {
            let v = Int(e.tag("version") ?? "") ?? 0
            texts[v == 0 ? 1 : v] = e.content
        }
        let card = ofKind(9).first { $0.tags.contains { $0.count > 1 && $0[0] == "proposal" && $0[1] == p.groupId } }
        var out = [ProposalVersion(version: 1, at: card?.createdAt ?? 0, by: p.author, note: "", text: texts[1])]
        for m in messages(p.groupId) {
            guard let v = Int(m.ev.tag("version") ?? ""), v >= 2, m.ev.tags.contains(where: { $0.count > 1 && $0[0] == "a" && $0[1] == p.coord }),
                  !out.contains(where: { $0.version == v }) else { continue }
            let note = Derive.versionNote.replace(m.text, with: "")
            out.append(ProposalVersion(version: v, at: m.ev.createdAt, by: m.ev.pubkey, note: note, text: texts[v]))
        }
        return out.sorted { $0.version > $1.version }
    }
}
