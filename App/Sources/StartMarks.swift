import Combine
import SwiftUI

/// How long this start took, for Diagnostics (the lead, 2026-12-26: one screenshot of a real phone
/// says it): seconds from the app's first line to each step, the first time only. Times and a
/// count; nothing of what is shown.
@MainActor enum StartMarks {
    enum Mark: String, CaseIterable {
        case ready = "Messages loaded", front = "App in front", encryption = "Encryption started", message = "First message shown"
    }

    private static var from: Date?
    private static var at = [Mark: Double]()
    /// How often the app's state changed in the first ten seconds (each can redraw the screens).
    private static var changes = 0
    private static var bag: AnyCancellable?

    static func begin() { if from == nil { from = Date() } }

    static func follow(_ model: AppModel) {
        guard bag == nil else { return }
        bag = model.objectWillChange.sink { _ in
            if let from, Date().timeIntervalSince(from) < 10 { changes += 1 }
        }
    }

    static func reached(_ m: Mark) {
        guard at[m] == nil, let from else { return }
        at[m] = Date().timeIntervalSince(from)
    }

    static func lines() -> [(name: String, value: String)] {
        Mark.allCases.map { ($0.rawValue, at[$0].map { String(format: "%.2f s", $0) } ?? "not yet") }
            + [("Changes in the first 10 s", "\(changes)")]
    }
}
