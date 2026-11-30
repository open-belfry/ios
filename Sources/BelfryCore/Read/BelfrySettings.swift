import Foundation

// My settings kept across devices (docs/receipts.md §5): one kind 30078, d = belfry:settings, its
// content NIP-44 encrypted to my own account key through the signer: {"v": 1, "read_receipts": …}.
// Unknown keys are kept on rewrite. Guests keep it on the device only.

public struct BelfrySettings: Equatable, Sendable {
    public static let d = "belfry:settings"
    public static let kind = 30078
    /// Read receipts (on by default): off sends ["read","off"], no picture in my e-mails, no blue.
    public var readReceipts: Bool = true
    /// The keys this app does not know, as JSON text, kept as they were.
    public var extra: [String: String] = [:]

    public init(readReceipts: Bool = true) { self.readReceipts = readReceipts }

    public static func parse(_ json: String) -> BelfrySettings? {
        guard let data = json.data(using: .utf8), let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        var s = BelfrySettings()
        if let r = o["read_receipts"] as? Bool { s.readReceipts = r }
        for (k, v) in o where k != "v" && k != "read_receipts" {
            if let d = try? JSONSerialization.data(withJSONObject: [v], options: [.fragmentsAllowed]),
               let t = String(data: d, encoding: .utf8) { s.extra[k] = String(t.dropFirst().dropLast()) }
        }
        return s
    }

    public func serialize() -> String {
        var parts = ["\"v\":1", "\"read_receipts\":\(readReceipts)"]
        for k in extra.keys.sorted() {
            guard let kd = try? JSONSerialization.data(withJSONObject: [k]), let ks = String(data: kd, encoding: .utf8) else { continue }
            parts.append(String(ks.dropFirst().dropLast()) + ":" + extra[k]!)
        }
        return "{" + parts.joined(separator: ",") + "}"
    }
}
