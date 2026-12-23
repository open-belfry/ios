import Foundation

/// An open to-do's second bar line (CH-130, Xavier 22 Dec): who · due · where, e.g.
/// "You · due Fri 25 Dec · in #garden". Everybody's carries its count after the name
/// ("Everybody · 2 of 4 done · due Fri 25 Dec · in #garden"). When it does not fit: the count goes
/// as a whole, never half a count; then the name is cut; due and the place stay readable.
public struct TodoBarLine: Equatable, Sendable {
    /// "You", "Lina Moreau", "Everybody", "Nobody yet", "Lena · done": the part that may be cut.
    public let who: String
    /// "2 of 4 done" / "2 done": shown whole or not at all.
    public let count: String?
    /// "due Fri 25 Dec · in #garden": never cut.
    public let rest: String?

    public init(who: String, count: String? = nil, due: String? = nil, place: String? = nil) {
        self.who = who
        self.count = count.flatMap { $0.isEmpty ? nil : $0 }
        let parts = [due.map { "due " + $0 }, place.map { "in " + $0 }].compactMap { $0 }
        rest = parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// Everybody's words as the lists say them ("Everybody · 2 of 4 done", "Everybody"), split.
    public static func everybody(_ words: String, due: String?, place: String?) -> TodoBarLine {
        let parts = words.components(separatedBy: " · ")
        return TodoBarLine(who: parts[0], count: parts.count > 1 ? parts.dropFirst().joined(separator: " · ") : nil, due: due, place: place)
    }

    /// The line as words, widest first: with the count, then without it.
    public var candidates: [String] {
        let full = [who, count, rest].compactMap { $0 }.joined(separator: " · ")
        let short = [who, rest].compactMap { $0 }.joined(separator: " · ")
        return count == nil ? [full] : [full, short]
    }
    /// What follows the name when the count is shown or not: " · 2 of 4 done · due … · in …".
    public func tail(count shown: Bool) -> String {
        let parts = [shown ? count : nil, rest].compactMap { $0 }
        return parts.isEmpty ? "" : " · " + parts.joined(separator: " · ")
    }
}
