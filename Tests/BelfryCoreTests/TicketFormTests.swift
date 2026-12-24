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

final class PriceEndTests: XCTestCase {
    /// A price's end is exclusive: one that ends on 1 January at 00:00 is sold until 31 December,
    /// and that is the day people read.
    func testTheLastDayOfAPrice() throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = try XCTUnwrap(TimeZone(identifier: "Europe/Brussels"))
        let midnight = try XCTUnwrap(cal.date(from: DateComponents(year: 2027, month: 1, day: 1)))
        let end = Int(midnight.timeIntervalSince1970)
        let tags: [Tag] = [["price", "60", "EUR"], ["price_at", "45", "EUR", "", String(end)]]
        // its last second still sells at that price
        let p = TicketPrice.of(tags: tags, now: end - 1)
        XCTAssertEqual(p.amount, "45")
        XCTAssertEqual(p.until, end, "the wire's own value is untouched")
        let day = cal.dateComponents([.month, .day], from: Date(timeIntervalSince1970: TimeInterval(try XCTUnwrap(p.lastMoment))))
        XCTAssertEqual([day.month, day.day], [12, 31])
        // at midnight it is over
        let next = TicketPrice.of(tags: tags, now: end)
        XCTAssertEqual(next.amount, "60")
        XCTAssertNil(next.lastMoment)
    }

    /// Someone in Tokyo reads the date of an event in Brussels, not their own: 31 December.
    func testAPhoneInTokyo() throws {
        let brussels = try XCTUnwrap(TimeZone(identifier: "Europe/Brussels")), tokyo = try XCTUnwrap(TimeZone(identifier: "Asia/Tokyo"))
        let gb = Locale(identifier: "en_GB")
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = brussels
        let end = Int(try XCTUnwrap(cal.date(from: DateComponents(year: 2027, month: 1, day: 1))).timeIntervalSince1970)
        let last = try XCTUnwrap(TicketPrice.of(tags: [["price", "60", "EUR"], ["price_at", "45", "EUR", "", String(end)]], now: end - 86400).lastMoment)
        XCTAssertEqual(SaleTime.day(last, SaleTime.zone("Europe/Brussels", phone: tokyo), locale: gb), "31 Dec")
        XCTAssertEqual(SaleTime.day(last, tokyo, locale: gb), "1 Jan", "what the phone's own zone would say")
        // no zone on the event, or one nobody knows: the phone's
        XCTAssertEqual(SaleTime.zone(nil, phone: tokyo), tokyo)
        XCTAssertEqual(SaleTime.zone("", phone: tokyo), tokyo)
        XCTAssertEqual(SaleTime.zone("Nowhere/Land", phone: tokyo), tokyo)
        // a discount code: day and time, on the event's clock
        let code = SaleTime.dayTime(end - 60, SaleTime.zone("Europe/Brussels", phone: tokyo), locale: gb)
        XCTAssertTrue(code.contains("31 Dec") && code.contains("23:59"), code)
    }
}
