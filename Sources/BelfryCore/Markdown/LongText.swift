import Foundation

/// What shows of a long message (MSG-92 as Xavier changed it on 30 Dec 2026: "max 6-10 lines with automatic
/// break when there is --- on a new line or an empty line"; the web's lib/fold.ts, counted alike, so that the web
/// and the phone cut at the same place). Counted in the text, not measured on the screen.
public enum LongText {
    public static let most = 10, cut = 8
    /// Characters in a line of a phone.
    public static let phone = 40

    /// How many lines L takes (a long link counts as what it shows, 34).
    private static func rows(_ l: String, _ width: Int) -> Int {
        var end = Rx("https?://\\S{34,}").replace(l, with: String(repeating: "x", count: 34))
        while let c = end.last, c.isWhitespace { end.removeLast() }
        return max(1, (end.utf16.count + width - 1) / width)
    }

    /// Nil: all of it shows. HEAD ends at the last empty line among the first ten, outside a block of code.
    /// CUT: there is none (or only one line stands before it), HEAD is all of it, for the screen to cut after eight lines.
    public static func shorten(_ text: String, width: Int = phone) -> (head: String, cut: Bool)? {
        let lines = text.jsTrim().replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var code = false, n = 0, at = 0
        for (i, l) in lines.enumerated() {
            let t = l.jsTrim()
            if t.hasPrefix("```") { code.toggle() } else if !code, t.isEmpty, n > 1, n <= most { at = i }
            n += rows(l, width)
        }
        if n <= most { return nil }
        return at > 0 ? (lines[..<at].joined(separator: "\n").jsTrim(), false) : (text, true)
    }
}
