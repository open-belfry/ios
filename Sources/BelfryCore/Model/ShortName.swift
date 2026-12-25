import Foundation

public extension Derive {
    /// NAME cut to its first word for a sentence ("Only Lina and you…", "Lina's profile"), unless
    /// that word alone would say something else: "Belfry Lead" is never "Belfry", nor the
    /// community's own name (web firstname.ts, 2026-12-25).
    static func shortName(_ name: String, community: String) -> String {
        let full = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let first = full.split(whereSeparator: \.isWhitespace).first.map(String.init) ?? ""
        let l = first.lowercased()
        return first.isEmpty || l == "belfry" || l == community.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ? full : first
    }
}
