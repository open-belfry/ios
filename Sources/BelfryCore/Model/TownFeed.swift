import Foundation

// Town (panes version, docs/panes.md): what is said in every channel as one conversation, the
// newest at the bottom. E-mails, joins and activity lines stay in their channel.

public struct TownRow: Hashable, Sendable, Identifiable {
    public let channel: String
    public let message: Message
    /// A day separator goes before it.
    public let newDay: Bool
    /// Starts a block: picture, name, time and its channel.
    public let first: Bool
    public let announcement: Bool
    public var id: String { message.id }
}

public extension Derive {
    /// The newest LIMIT messages of CHANNELS, oldest first. Made from the channels' own rows, which
    /// the prepared snapshot already holds, so this only merges.
    func townFeed(_ channels: [String], limit: Int) -> (rows: [TownRow], more: Bool) {
        var all = [(channel: String, m: Message, announcement: Bool)]()
        var more = false
        for c in channels {
            var n = 0
            for row in feedRows(c, actions: true).reversed() {
                guard case .message(let m) = row.item, invitedLine(m.ev, in: c) == nil else { continue }
                if case .cardLine = m.special { continue }
                if n == limit { more = true; break }
                all.append((c, m, row.announcement)); n += 1
            }
        }
        all.sort { $0.m.at != $1.m.at ? $0.m.at < $1.m.at : $0.m.id < $1.m.id }
        if all.count > limit { all.removeFirst(all.count - limit); more = true }
        let cal = calendarForDays
        var out = [TownRow](); out.reserveCapacity(all.count)
        var dayStart = Int.max, dayEnd = Int.min
        for (i, x) in all.enumerated() {
            var newDay = false
            if !(x.m.at >= dayStart && x.m.at < dayEnd) {
                let s = cal.startOfDay(for: Date(timeIntervalSince1970: TimeInterval(x.m.at)))
                newDay = true
                dayStart = Int(s.timeIntervalSince1970)
                dayEnd = cal.date(byAdding: .day, value: 1, to: s).map { Int($0.timeIntervalSince1970) } ?? dayStart + 86400
            }
            let p = i > 0 ? all[i - 1] : nil
            let first = newDay || p == nil || p!.channel != x.channel || p!.m.pubkey != x.m.pubkey || x.m.at - p!.m.at > 300
                || x.announcement || x.m.special != .none
            out.append(TownRow(channel: x.channel, message: x.m, newDay: newDay, first: first, announcement: x.announcement))
        }
        return (out, more)
    }

    /// Where a message written under All goes, of CHANNELS in their order: the Town square, else (a
    /// guest who isn't in it) the first channel I'm in that takes messages; nil: nowhere. The field
    /// names it (docs/panes.md, 2026-12-25).
    func townWriteIn(_ channels: [String]) -> Group? {
        let general = channels.filter { $0 == generalId }, rest = channels.filter { $0 != generalId }
        return (general + rest).lazy.compactMap { self.group($0) }.first { g in
            self.inChannel(g, self.me) && !self.isArchived(g.id) && (self.webPage(g)?.takes ?? Set(WebPage.kinds)).contains("message")
                && !self.needsJoinBar(g) && !self.readOnlyClosed(g)
        }
    }

    /// How far CHANNEL is read once its message sent at SHOWN stood on show in the town's feed:
    /// up to it, but never past a message that names me and was not on show itself (SEEN: the
    /// ones that were). That one stays in Today until it is seen or opened.
    func townMark(_ channel: String, shown: Int, seen: Set<String>, read: ReadState, now: Int) -> Int {
        let missed = mentionsOfMe(limit: .max).filter {
            $0.kind == 9 && $0.tag("h") == channel && $0.createdAt <= shown && !seen.contains($0.id) && Derive.mentionIsNew(read, $0, now: now)
        }.map(\.createdAt).min()
        return missed.map { min(shown, $0 - 1) } ?? shown
    }
}
