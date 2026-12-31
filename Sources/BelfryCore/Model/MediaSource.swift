import Foundation

/// Where a picture was posted (UI-103: the viewer's "face · name · time" and "Go to the message").
public struct MediaSource: Hashable, Sendable {
    public let by: String
    public let at: Int
    public let group: String
    /// A message of the feed or of a thread; nil for a to-do's picture.
    public let message: String?
    /// The to-do it is on (its own picture, or a comment's); nil for a message's.
    public let todo: String?
}

public extension Derive {
    /// The message, to-do or to-do comment of a channel or group that carries URL (an `imeta` of
    /// it, or the address in its text); nil when nothing here does (a profile's picture, an e-mail's).
    func mediaSource(_ url: String) -> MediaSource? {
        guard !url.isEmpty else { return nil }
        let gone = self.gone
        for k in [9, 1111, 2103, 2100] {
            for e in ofKind(k) where !gone.contains(e.id) {
                guard e.content.contains(url) || e.tags.contains(where: { $0.first == "imeta" && $0.contains("url " + url) }),
                      let g = e.tag("h"), !g.isEmpty else { continue }
                if k == 2100 { return MediaSource(by: e.pubkey, at: e.createdAt, group: g, message: nil, todo: e.id) }
                if k == 2103 {
                    guard let t = e.tag("e") else { continue }
                    return MediaSource(by: e.pubkey, at: e.createdAt, group: g, message: nil, todo: t)
                }
                return MediaSource(by: e.pubkey, at: e.createdAt, group: g, message: e.id, todo: nil)
            }
        }
        return nil
    }
}
