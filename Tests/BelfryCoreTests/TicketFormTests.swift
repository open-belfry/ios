import Foundation
import XCTest
@testable import BelfryCore

// The ticket form writes the plain price of SPEC 19.51 (Xavier, 2026-12-04: "the price is missing")
// and reads it back; dated prices it does not edit are kept as they were.

final class TicketFormTests: XCTestCase {
    private func draft(_ f: TicketForm) -> Draft {
        EventActions.ticketDraft("ev1", coord: "31923:x:ev1", group: "g", f, mainRelay: "wss://r")
    }

    func testFreeWritesNoPrice() {
        var f = TicketForm(id: "a", title: "Seat")
        XCTAssertFalse(draft(f).tags.contains { $0.first == "price" })
        f.price = "0"
        XCTAssertEqual(f.priceCheck, .free)
        XCTAssertFalse(draft(f).tags.contains { $0.first == "price" })
    }

    func testPriceAndVat() {
        var f = TicketForm(id: "a", title: "Pass")
        f.price = "50,5"; f.currency = "EUR"; f.vat = "21"; f.vatIncluded = true
        let tags = draft(f).tags
        XCTAssertTrue(tags.contains(["price", "50.50", "EUR"]))
        XCTAssertTrue(tags.contains(["vat", "21", "included"]))
        XCTAssertEqual(TicketPrice.of(tags: tags, now: 0).line, "€50.50 incl. 21% VAT")
    }

    func testNoVatOnHours() {
        var f = TicketForm(id: "a", title: "Shift")
        f.price = "2"; f.currency = "HOUR"; f.vat = "21"
        let tags = draft(f).tags
        XCTAssertTrue(tags.contains(["price", "2", "HOUR"]))
        XCTAssertFalse(tags.contains { $0.first == "vat" })
        XCTAssertEqual(TicketPrice.of(tags: tags, now: 0).line, "2 hours")
    }

    func testInvalidAmount() {
        var f = TicketForm(id: "a", title: "Pass")
        f.price = "12.345"
        XCTAssertEqual(f.priceCheck, .invalid)
        f.price = "abc"
        XCTAssertEqual(f.priceCheck, .invalid)
        f.vat = "x"
        XCTAssertFalse(f.vatValid)
    }

    func testRoundTripKeepsDatedPrices() {
        let tags: [Tag] = [["d", "ev1:a"], ["title", "Pass"], ["summary", "Two weeks"], ["quantity", "100"], ["position", "2"],
                           ["price", "60", "EUR"], ["price_at", "45", "EUR", "", "1800000000"], ["vat", "21"], ["members"]]
        let ev = NostrEvent(pubkey: "x", createdAt: 1, kind: 30402, tags: tags, content: "")
        let t = Ticket(d: "ev1:a", id: "a", title: "Pass", summary: "Two weeks", quantity: 100, members: true, position: 2, ev: ev)
        let f = TicketForm(t)
        XCTAssertEqual(f.price, "60"); XCTAssertEqual(f.currency, "EUR"); XCTAssertEqual(f.vat, "21"); XCTAssertFalse(f.vatIncluded)
        XCTAssertEqual(f.quantity, "100"); XCTAssertTrue(f.members)
        let out = draft(f).tags
        XCTAssertTrue(out.contains(["price", "60", "EUR"]))
        XCTAssertTrue(out.contains(["price_at", "45", "EUR", "", "1800000000"]))
        XCTAssertTrue(out.contains(["vat", "21"]))
    }
}
