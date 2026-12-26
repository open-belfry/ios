import Foundation

// What counts as read in a feed that mixes channels (docs/panes.md rule 11; SPEC 19.96;
// vectors/read-on-show.json, shared with Android and the web): a channel up to the newest of ITS
// messages that stood on show for a second, the app in front and nothing over the feed; never past
// a message that names me and was not on show, and never back.

public struct OnShow: Sendable {
    /// One message as drawn now: its height and how much of it is inside the list, in the unit of the list's height.
    public struct Drawn: Sendable {
        public let id: String, channel: String
        public let at: Int
        public let height: Double, visible: Double
        public init(id: String, channel: String, at: Int, height: Double, visible: Double) {
            self.id = id; self.channel = channel; self.at = at; self.height = height; self.visible = visible
        }
    }

    public static let stayMs = 1000

    private var since = [String: Int]()
    /// The messages that stood on show long enough since this feed was opened.
    public private(set) var seen = Set<String>()
    /// By channel: the newest of them.
    private var newest = [String: Int]()

    public init() {}

    /// Half of it, or half the list's height for a long one.
    public static func isOnShow(height: Double, visible: Double, viewport: Double) -> Bool {
        visible > 0 && (visible * 2 >= height || visible * 2 >= viewport)
    }

    /// The feed as it is at MS (a clock that only goes on). FRONT: the app in front and nothing over
    /// the feed. Returns the channels in which something more was seen now.
    public mutating func look(ms: Int, front: Bool, viewport: Double, drawn: [Drawn]) -> Set<String> {
        let here = front ? drawn.filter { OnShow.isOnShow(height: $0.height, visible: $0.visible, viewport: viewport) } : []
        let ids = Set(here.map(\.id))
        since = since.filter { ids.contains($0.key) }
        var more = Set<String>()
        for x in here {
            let from = since[x.id] ?? ms
            since[x.id] = from
            guard ms - from >= OnShow.stayMs, seen.insert(x.id).inserted else { continue }
            newest[x.channel] = max(newest[x.channel] ?? 0, x.at)
            more.insert(x.channel)
        }
        return more
    }

    /// Up to where CHANNEL is read by what was seen; nil: nothing new to mark. Asked again whenever
    /// something more was seen: that one may have been the one holding back a newer one, which can
    /// have left the screen by then.
    public func mark(_ channel: String, _ d: Derive, read: ReadState, now: Int) -> Int? {
        guard let shown = newest[channel] else { return nil }
        let at = d.townMark(channel, shown: shown, seen: seen, read: read, now: now)
        return at > read.readUpTo("c", channel, now: now) ? at : nil
    }
}
