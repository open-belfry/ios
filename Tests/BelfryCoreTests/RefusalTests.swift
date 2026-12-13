import XCTest
@testable import BelfryCore

/// Refused events in fixed words by the relay's prefix (the lead, 2026-12-10; the web's
/// refusalWords, chat 7e11652): the relay's own text is never the sentence.
final class RefusalTests: XCTestCase {
    func testWordsByPrefix() {
        XCTAssertEqual(Refusal.words("duplicate: already have this event"), "Already there")
        XCTAssertEqual(Refusal.words("restricted: not a member of this group"), "The belfry did not allow this")
        XCTAssertEqual(Refusal.words("auth-required: sign in first"), "The belfry did not allow this")
        XCTAssertEqual(Refusal.words("invalid: bad signature"), "The belfry could not accept this")
        XCTAssertEqual(Refusal.words("rate-limited: slow down"), "Too many at once, try again later")
        XCTAssertEqual(Refusal.words("blocked: you are banned"), "Not allowed")
        XCTAssertEqual(Refusal.words("error: something broke"), "Refused by the belfry")
        XCTAssertEqual(Refusal.words("Go away <b>now</b>"), "Refused by the belfry")
        XCTAssertEqual(Refusal.words(nil), "Refused by the belfry")
        XCTAssertEqual(Refusal.words("  invalid: padded "), "The belfry could not accept this")
    }

    func testGroupThatExists() {
        XCTAssertEqual(Refusal.words("duplicate: group already exists", kind: 9007), "A group with this name already exists")
        XCTAssertEqual(Refusal.words("invalid: Group Already Exists", kind: 9007), "A group with this name already exists")
        XCTAssertEqual(Refusal.words("duplicate: group already exists", kind: 9), "Already there")
    }

    func testOwnWordsStay() {
        XCTAssertEqual(Refusal.words("error: It waited more than a day to be sent"), "It waited more than a day to be sent")
        XCTAssertEqual(BelfryError.relay("timeout: the relay did not answer").errorDescription, "timeout: the relay did not answer")
        XCTAssertEqual(BelfryError.relay("connection closed").errorDescription, "connection closed")
        XCTAssertEqual(Refusal.shown("error: Too many devices in this group to encrypt for everyone."), "error: Too many devices in this group to encrypt for everyone.")
        XCTAssertEqual(BelfryError.relay("restricted: you shall not pass").errorDescription, "The belfry did not allow this")
        // the outbox keeps the relay's own words, for Copy details
        XCTAssertEqual(BelfryError.relay("restricted: you shall not pass").relayMessage, "restricted: you shall not pass")
    }
}
