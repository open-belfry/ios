import ActivityKit
import Foundation

/// The Lock Screen card of an event I said I'm going to (Xavier, 2026-12-20): what the app hands
/// the system; the Live Activity extension only draws it (no network, no store, no keys there).
/// Shared by the app and the extension.
struct EventLiveAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var title: String
        var start: Date
        var end: Date
        /// "Commons Hub Brussels" / "Video meeting"; empty: no place.
        var place: String
        /// The rest of the address ("Bruxelles, Belgium"); may be empty.
        var placeMore: String
        /// The wide button: "join" (a video meeting link), "directions" (a place), "" (none).
        var main: String
        /// The round one: "ticket" (I hold one: its QR code) or "record" (a voice note in the event).
        var round: String
    }
    /// The event's link (the last part of its address) and the account's slot on this phone.
    var event: String
    var account: String

    /// What a tap opens in the app: sh.belfry.app://live/<what>?event=<link>&account=<slot>.
    func url(_ what: String) -> URL {
        var c = URLComponents()
        c.scheme = "sh.belfry.app"
        c.host = "live"
        c.path = "/" + what
        c.queryItems = [URLQueryItem(name: "event", value: event), URLQueryItem(name: "account", value: account)]
        return c.url ?? URL(string: "sh.belfry.app://live")!
    }
}
