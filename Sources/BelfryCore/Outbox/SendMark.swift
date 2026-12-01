import Foundation

// The mark after the time under my own message (Messages canvas v23 ticks-*; open-belfry/server
// docs/receipts.md §1; rules MSG-80…86): clock = still on this phone, ✓ = at the belfry, grey ✓✓ =
// on at least one recipient's phone (an e-mail: delivered to the mail server), first ✓ blue =
// some read it, both blue = all did (an e-mail: opened), red ! = not sent. No words.
// This build knows only what the app already knew (the receipts come next): the clock, ✓, an
// e-mail's grey ✓✓ and !.

public enum SendMark: String, Hashable, Sendable {
    case clock, one, two, someRead, read, failed

    /// What VoiceOver says.
    public var spoken: String {
        switch self {
        case .clock: return "Not sent yet"
        case .one: return "At the belfry"
        case .two: return "Delivered"
        case .someRead: return "Read by some"
        case .read: return "Read"
        case .failed: return "Not sent"
        }
    }

    /// A message or a direct message: refused or held = !, on this phone = clock, else at the belfry.
    public static func message(pending: Bool, failed: Bool) -> SendMark {
        failed ? .failed : pending ? .clock : .one
    }

    /// An e-mail out: its report (kind 7679) says delivered = grey ✓✓, failed = !; waiting for the
    /// report, delayed or not confirmed = ✓ (the details say which).
    /// RECIPIENTS (To and Cc, never my own address): opened by all = blue, by some = first tick
    /// blue (8577, docs/receipts.md §4); my read receipts off (OFF) = two grey at most.
    public static func email(pending: Bool, failed: Bool, report: DeliveryReport?, recipients: [String] = [], off: Bool = false) -> SendMark {
        if failed || report?.status == "failed" { return .failed }
        if pending { return .clock }
        guard report?.status == "delivered" else { return .one }
        var m = ReceiptMarkInput(where: .email, sent: .ok, at: 0, others: [])
        m.email = .init(status: "delivered", recipients: recipients, opened: Array((report?.opened ?? [:]).keys))
        m.myReceiptsOff = off
        let mark = Receipts.mark(m)
        return recipients.isEmpty && mark == .read ? .two : mark
    }

    /// "3 · 2 by itself, 1 by you" (the board's Tries row); "1" for one.
    public static func triesLine(total: Int, byYou: Int) -> String {
        let n = max(total, byYou, 1)
        let you = min(max(byYou, 0), n)
        guard n > 1, you > 0 else { return "\(n)" }
        return "\(n) · \(n - you) by itself, \(you) by you"
    }

    /// No receipts in a group of more than this many people (receipts.md §2).
    public static let receiptsLimit = 100
}
