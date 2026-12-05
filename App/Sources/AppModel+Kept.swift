import Foundation
import BelfryCore

/// UI-72: what the belfry answered last, kept on the device per account, drawn at once and
/// refreshed behind it. Never in the demo.
struct KeptForward: Codable { var forward: MailForward? }
struct KeptCard: Codable { var card: CardOfGroup? }

extension AppModel {
    func kept<T: Decodable>(_ key: String, as t: T.Type) -> T? { isDemo ? nil : engine?.db.get(key, as: t) }
    func keep<T: Encodable>(_ key: String, _ v: T) { if !isDemo { engine?.db.set(key, v) } }
}
