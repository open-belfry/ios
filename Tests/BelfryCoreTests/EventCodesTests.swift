@testable import BelfryCore
import XCTest

/// Discount codes for an event (docs/sales.md §18, SPEC 19.80): what the app keeps of the
/// answers and the price arithmetic, ported from the server's tests/test_event_codes.py.
final class EventCodesTests: XCTestCase {
    // ---- the hosts' rows ----------------------------------------------------------------------

    func testParsesAHostsRow() {
        // test_hosts_make_list_pause_and_delete_codes: the first answer, word for word
        let row: [String: Any] = [
            "code": "SUMMER25", "kind": "percent", "value": 25, "currency": NSNull(), "tickets": NSNull(),
            "max_tickets": 40, "max_value": NSNull(), "expires_at": NSNull(), "state": "active", "note": "news",
            "made_at": 1_765_900_000, "used": ["tickets": 0, "value": 0.0, "orders": 0, "held": 0],
            "left": ["tickets": 40, "value": NSNull()], "closed": NSNull(),
        ]
        let c = EventCode.parse(row)!
        XCTAssertEqual(c.code, "SUMMER25")
        XCTAssertEqual(c.kind, .percent)
        XCTAssertEqual(c.value, 25)
        XCTAssertNil(c.tickets)
        XCTAssertEqual(c.maxTickets, 40)
        XCTAssertNil(c.maxValue)
        XCTAssertNil(c.closed)
        XCTAssertEqual(c.note, "news")
        XCTAssertEqual(c.stateWord, "Active")
        XCTAssertEqual(c.offWords, "25% off")
        XCTAssertEqual(c.limitFraction, 0)
        XCTAssertFalse(c.ended)
    }

    func testParsesAnAmountRowInCents() {
        // §18.10 after the order: used 3 tickets, 150.0 of 500.0
        let row: [String: Any] = [
            "code": "K7QM-2HXP-9RTA", "kind": "amount", "value": 50.0, "currency": "EUR", "tickets": ["2026-j5l6m3:b6d3db"],
            "max_tickets": NSNull(), "max_value": 500.0, "expires_at": NSNull(), "state": "active", "note": "", "made_at": 1_765_900_000,
            "used": ["tickets": 3, "value": 150.0, "orders": 1, "held": 3], "left": ["tickets": NSNull(), "value": 350.0], "closed": NSNull(),
        ]
        let c = EventCode.parse(row)!
        XCTAssertEqual(c.value, 5000)
        XCTAssertEqual(c.maxValue, 50000)
        XCTAssertEqual(c.usedValue, 15000)
        XCTAssertEqual(c.held, 3)
        XCTAssertEqual(c.tickets, ["2026-j5l6m3:b6d3db"])
        XCTAssertEqual(c.offWords, "€50 off")
        XCTAssertEqual(c.limitFraction!, 0.3, accuracy: 0.0001)
        // 12.5 off reads with its cents
        var d = row
        d["value"] = 12.5
        XCTAssertEqual(EventCode.parse(d)!.offWords, "€12.50 off")
    }

    func testStatesAndEnded() {
        func c(_ closed: String?, state: String = "active") -> EventCode {
            EventCode(code: "ABCDE", kind: .percent, value: 10, state: state, closed: closed)
        }
        XCTAssertEqual(c("paused", state: "paused").stateWord, "Paused")
        XCTAssertFalse(c("paused", state: "paused").ended)
        XCTAssertEqual(c("used_up").stateWord, "Used up")
        XCTAssertTrue(c("used_up").ended)
        XCTAssertEqual(c("expired").stateWord, "Expired")
        XCTAssertTrue(c("expired").ended)
    }

    func testRefusesRowsItCannotCheck() {
        XCTAssertNil(EventCode.parse(["code": "ok", "kind": "percent", "value": 10]))  // not in capitals: not the belfry's
        XCTAssertNil(EventCode.parse(["code": "SUMMER25", "kind": "free", "value": 10]))
        XCTAssertNil(EventCode.parse(["code": "SUMMER25", "kind": "percent", "value": 101]))
        XCTAssertNil(EventCode.parse(["code": "SUMMER25", "kind": "amount", "value": 0]))
        XCTAssertNil(EventCode.parse(["code": "SUMMER25", "kind": "amount", "value": true]))
        let l = EventCode.list(["codes": [["code": "A1234", "kind": "percent", "value": 5], ["code": "A1234", "kind": "percent", "value": 6], ["x": 1]]])
        XCTAssertEqual(l.map(\.value), [5])
    }

    func testUsesNeverShowAnAddressOrAKey() {
        let d = EventCodeDetail.parse([
            "code": "SUMMER25", "kind": "percent", "value": 25, "state": "active",
            "uses": [["name": "Lina Moreau", "tickets": 2, "state": "paid", "at": 1_765_901_000],
                     ["name": "lina@example.org", "tickets": 1, "state": "held", "at": 1_765_902_000],
                     ["name": String(repeating: "ab", count: 32), "tickets": 1, "state": "paid", "at": 1],
                     ["name": "  Ana   Silva ", "tickets": 1, "state": "paid", "at": 2]],
        ])!
        XCTAssertEqual(d.uses.map(\.name), ["Lina Moreau", "Somebody", "Somebody", "Ana Silva"])
        XCTAssertEqual(d.uses.map(\.held), [false, true, false, false])
    }

    func testEachUseCarriesWhatItTookOff() {
        // §18.3 `off`: euros like used.value, kept in cents; absent from an older belfry
        let d = EventCodeDetail.parse([
            "code": "SUMMER25", "kind": "percent", "value": 25, "state": "active",
            "uses": [["name": "Lina Moreau", "tickets": 2, "off": 16.0, "state": "paid", "at": 1_765_901_000],
                     ["name": "Somebody", "tickets": 1, "off": "8.00", "state": "held", "at": 1_765_902_000],
                     ["name": "Ana Silva", "tickets": 1, "state": "paid", "at": 2]],
        ])!
        XCTAssertEqual(d.uses.map(\.off), [1600, 800, nil])
        XCTAssertEqual(EventCodeMath.money(800, "EUR"), "€8.00")
    }

    // ---- the buyer's check --------------------------------------------------------------------

    func testParsesACheck() {
        // test_checking_a_code_before_buying
        let body: [String: Any] = [
            "kind": "percent", "value": 25, "currency": NSNull(),
            "price": ["amount": 300.0, "vat": 21, "vat_included": false],
            "price_after": ["amount": 225.0, "vat": 21, "vat_included": false],
            "tickets": 1, "expires_at": NSNull(), "tickets_left": 2,
        ]
        let c = CodeCheck.parse(body, code: "Summer25")!
        XCTAssertEqual(c.code, "SUMMER25")
        XCTAssertEqual(c.price, 30000)
        XCTAssertEqual(c.priceAfter, 22500)
        XCTAssertEqual(c.vat, "21")
        XCTAssertFalse(c.vatIncluded)
        XCTAssertEqual(c.ticketsLeft, 2)
        // 300 + 21% = 363.00, 225 + 21% = 272.25: 90.75 less per ticket
        XCTAssertEqual(c.offGross, 9075)
        // count 3 with two left: the belfry says tickets 2; the phone works out the same
        XCTAssertEqual(c.covered(3), 2)
        XCTAssertEqual(c.line(count: 1), "25% off this ticket")
        XCTAssertEqual(c.line(count: 2), "25% off each ticket")
        XCTAssertEqual(c.line(count: 3), "25% off 2 of 3 tickets")
        // an amount code, VAT included in the price
        let a = CodeCheck.parse(["kind": "amount", "value": 5, "currency": "EUR", "price": ["amount": 25.0, "vat": 21, "vat_included": true],
                                 "price_after": ["amount": 20.0, "vat": 21, "vat_included": true], "tickets": 1], code: "x")!
        XCTAssertEqual(a.offGross, 500)
        XCTAssertEqual(a.line(count: 1), "€5 off this ticket")
        XCTAssertNil(CodeCheck.parse(["kind": "percent", "value": 25, "price": ["amount": 1.0], "price_after": ["amount": 2.0]], code: "x"))
    }

    func testRefusalsWordForWord() {
        // board events/code-refusals
        XCTAssertEqual(EventCodes.refusal("unknown_code", ticket: "Stay"), "No such code for this event. Check the spelling.")
        XCTAssertEqual(EventCodes.refusal("paused", ticket: "Stay"), "This code is paused.")
        XCTAssertEqual(EventCodes.refusal("used_up", ticket: "Stay"), "This code has been used up.")
        XCTAssertEqual(EventCodes.refusal("not_for_ticket", ticket: "Stay"), "This code isn’t for the Stay ticket.")
        XCTAssertEqual(EventCodes.refusal("not_combinable", ticket: "Stay"), "This order already has a reduction.")
        XCTAssertNil(EventCodes.refusal("tickets_off", ticket: "Stay"))
    }

    // ---- codes a host types --------------------------------------------------------------------

    func testNormAndValid() {
        XCTAssertEqual(EventCodes.norm("summer 25"), "SUMMER25")
        XCTAssertEqual(EventCodes.norm(" k7qm-2hxp-9rta\n"), "K7QM-2HXP-9RTA")
        XCTAssertTrue(EventCodes.valid("SUMMER25"))
        XCTAssertTrue(EventCodes.valid("ABCDE"))
        XCTAssertFalse(EventCodes.valid("ABCD"))  // 5 to 32: never short enough to guess
        XCTAssertFalse(EventCodes.valid("-ABCDE"))
        XCTAssertFalse(EventCodes.valid(String(repeating: "A", count: 33)))
        XCTAssertTrue(EventCodes.valid(String(repeating: "A", count: 32)))
        let m = EventCodes.make()
        XCTAssertTrue(EventCodes.valid(m))
        XCTAssertTrue(Rx("^[A-HJ-NP-Z2-9]{4}-[A-HJ-NP-Z2-9]{4}-[A-HJ-NP-Z2-9]{4}$").test(m))
    }

    func testDraftBody() {
        var d = EventCodeDraft()
        XCTAssertFalse(d.ready(now: 1000))
        d.code = "summer25"
        d.value = "25"
        d.maxTickets = "40"
        let b = d.body(clientId: "k3j", now: 1000)!
        XCTAssertEqual(b["code"] as? String, "SUMMER25")
        XCTAssertEqual(b["kind"] as? String, "percent")
        XCTAssertEqual(b["value"] as? Int, 25)
        XCTAssertEqual(b["max_tickets"] as? Int, 40)
        XCTAssertEqual(b["client_id"] as? String, "k3j")
        XCTAssertNil(b["tickets"])
        XCTAssertNil(b["max_value"])
        // §18.10: amounts in euros as prices are typed
        d.kind = .amount
        d.value = "12,5"
        d.maxValue = "500"
        d.tickets = ["2026-j5l6m3:b6d3db"]
        let a = d.body(clientId: "k3j", now: 1000)!
        XCTAssertEqual(a["value"] as? String, "12.50")
        XCTAssertEqual(a["max_value"] as? String, "500")
        XCTAssertEqual(a["tickets"] as? [String], ["2026-j5l6m3:b6d3db"])
        // what is refused before sending
        d.value = "0"; XCTAssertFalse(d.ready(now: 1000)); d.value = "5"
        d.maxTickets = "10001"; XCTAssertFalse(d.ready(now: 1000)); d.maxTickets = ""
        d.tickets = []; XCTAssertFalse(d.ready(now: 1000)); d.tickets = nil
        d.expiresAt = 999; XCTAssertFalse(d.ready(now: 1000)); d.expiresAt = 2000
        d.code = "abc"; XCTAssertFalse(d.ready(now: 1000)); XCTAssertNotNil(d.codeProblem)
        d.code = "abcde"; XCTAssertTrue(d.ready(now: 1000))
        d.kind = .percent; d.value = "101"; XCTAssertFalse(d.ready(now: 1000))
    }

    // ---- the arithmetic (§18.4, evcodes._off / plan, ticketsales.amounts_at) -------------------

    func testMoneyAndCents() {
        XCTAssertEqual(EventCodeMath.cents("12"), 1200)
        XCTAssertEqual(EventCodeMath.cents("12.5"), 1250)
        XCTAssertEqual(EventCodeMath.cents("12,50"), 1250)
        XCTAssertNil(EventCodeMath.cents("12.505"))
        XCTAssertNil(EventCodeMath.cents("-1"))
        XCTAssertNil(EventCodeMath.cents("abc"))
        XCTAssertEqual(EventCodeMath.cents(of: 181.5), 18150)
        XCTAssertEqual(EventCodeMath.cents(of: 0.1), 10)
        XCTAssertEqual(EventCodeMath.euros(1250), "12.50")
        XCTAssertEqual(EventCodeMath.euros(5000), "50")
        XCTAssertEqual(EventCodeMath.money(800, "EUR"), "€8.00")
        XCTAssertEqual(EventCodeMath.money(-800, "EUR"), "−€8.00")
        XCTAssertEqual(EventCodeMath.money(1500, "EUR", short: true), "€15")
        XCTAssertEqual(EventCodeMath.money(1275, "EUR", short: true), "€12.75")
    }

    func testOffAndGross() {
        XCTAssertEqual(EventCodeMath.off(.percent, 25, amount: 30000), 7500)
        XCTAssertEqual(EventCodeMath.off(.percent, 15, amount: 1500), 225)  // board: Day visit €15 → €12.75
        XCTAssertEqual(EventCodeMath.off(.percent, 10, amount: 5), 1)       // 0.5 rounds half up
        XCTAssertEqual(EventCodeMath.off(.percent, 10, amount: 4), 0)       // so small it takes nothing: not_for_ticket
        XCTAssertEqual(EventCodeMath.off(.amount, 5000, amount: 3000), 3000) // never below zero
        XCTAssertEqual(EventCodeMath.gross(30000, vat: "21", included: false), 36300)
        XCTAssertEqual(EventCodeMath.gross(25000, vat: "21", included: false), 30250)
        XCTAssertEqual(EventCodeMath.gross(28000, vat: "21", included: false), 33880)
        XCTAssertEqual(EventCodeMath.gross(5000, vat: "21", included: true), 5000)
        XCTAssertEqual(EventCodeMath.gross(5000, vat: "", included: false), 5000)
    }

    func testPlanPortedFromTheServer() {
        // test_an_amount_code_with_passes_to_give_away_and_a_value_limit: 300 + 21%, 50 off, three units
        let full = 30000
        var offs = EventCodeMath.plan(.amount, 5000, units: [full, full, full], ticketsLeft: nil, valueLeft: 50000)
        XCTAssertEqual(offs, [5000, 5000, 5000])
        let gross = offs.map { EventCodeMath.gross(full, vat: "21", included: false) - EventCodeMath.gross(full - $0, vat: "21", included: false) }
        XCTAssertEqual(gross.reduce(0, +), 18150)  // "amount": 181.5
        // the last unit gets a part: max_value 120
        offs = EventCodeMath.plan(.amount, 5000, units: [full, full, full], ticketsLeft: nil, valueLeft: 12000)
        XCTAssertEqual(offs, [5000, 5000, 2000])
        let totals = offs.map { EventCodeMath.gross(full - $0, vat: "21", included: false) }
        XCTAssertEqual(totals, [30250, 30250, 33880])
        XCTAssertEqual(totals.reduce(0, +), 94380)
        // units past a ticket limit are sold at full price: 50% with max_tickets 1
        offs = EventCodeMath.plan(.percent, 50, units: [full, full], ticketsLeft: 1, valueLeft: nil)
        XCTAssertEqual(offs, [15000, 0])
        XCTAssertEqual(offs.map { EventCodeMath.gross(full - $0, vat: "21", included: false) }.reduce(0, +), 18150 + 36300)
        // a unit the code doesn't cover takes nothing and uses no room
        XCTAssertEqual(EventCodeMath.plan(.percent, 10, units: [nil, 1000], ticketsLeft: 1, valueLeft: nil), [0, 100])
        // nothing left
        XCTAssertEqual(EventCodeMath.plan(.amount, 5000, units: [full], ticketsLeft: nil, valueLeft: 0), [0])
    }

    func testCheckoutURL() {
        let own: Set<String> = ["village.example", "old-village.example"]
        let u = ApiEvent.checkoutURL("https://village.example/tickets?event=summer&ticket=2026-a1b2c3", code: "summer25", count: 2, domains: own)!
        XCTAssertEqual(u.absoluteString, "https://village.example/tickets?event=summer&ticket=2026-a1b2c3&code=SUMMER25&count=2")
        XCTAssertEqual(ApiEvent.checkoutURL("https://village.example/t", code: nil, domains: own)!.absoluteString, "https://village.example/t?count=1")
        // the count is clamped to 1–20 (the lead, 2026-12-16)
        XCTAssertEqual(ApiEvent.checkoutURL("https://village.example/t", code: nil, count: 35, domains: own)!.absoluteString, "https://village.example/t?count=20")
        XCTAssertEqual(ApiEvent.checkoutURL("https://village.example/t", code: "", count: 0, domains: own)!.absoluteString, "https://village.example/t?count=1")
        XCTAssertNotNil(ApiEvent.checkoutURL("https://shop.old-village.example/t", code: nil, domains: own))
        XCTAssertNil(ApiEvent.checkoutURL("http://village.example/t", code: nil, domains: own))
        XCTAssertNil(ApiEvent.checkoutURL("https://evil.example/t", code: nil, domains: own))
        XCTAssertNil(ApiEvent.checkoutURL("https://notvillage.example/t", code: nil, domains: own))
        XCTAssertNil(ApiEvent.checkoutURL("https://village.example.evil.example/t", code: nil, domains: own))
        XCTAssertNil(ApiEvent.checkoutURL("https://me@village.example/t", code: nil, domains: own))
    }

    func testSalesOfAnEventAnswer() {
        let e = BelfryAPI.parseEvent([
            "d": "2026-a1b2c3", "coord": "31923:ab:2026-a1b2c3", "group": "ev-2026-a1b2c3", "codes": true,
            "tickets": [
                ["d": "2026-a1b2c3:stay", "title": "Stay", "price": ["amount": "40", "currency": "EUR"], "can_pay": true,
                 "checkout_url": "https://village.example/tickets?event=summer&ticket=2026-a1b2c3%3Astay"],
                ["d": "2026-a1b2c3:day", "title": "Day", "price": ["amount": "15", "currency": "EUR"], "can_pay": false,
                 "checkout_url": NSNull()],
            ],
        ])!
        XCTAssertTrue(e.codes)
        XCTAssertEqual(e.sales.checkout.keys.sorted(), ["2026-a1b2c3:stay"])
        XCTAssertTrue(e.sales.codes)
        let none = BelfryAPI.parseEvent(["d": "x", "coord": "31923:ab:x", "group": "ev-x"])!
        XCTAssertFalse(none.codes)
        XCTAssertTrue(none.sales.checkout.isEmpty)
    }
}
