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

/// The lead, 2026-12-24: the web's editor dropped the tag that says which event a day is part of,
/// and with it the discount codes that cover it. Saving a form changes what it shows, nothing else.
final class KeepsUnknownTagsTests: XCTestCase {
    let me = String(repeating: "a", count: 64)
    let start = 1_800_000_000

    private func event(_ more: [Tag], drop: Set<String> = []) throws -> CalEvent {
        let tags: [Tag] = [["d", "2027-day1"], ["title", "Day one"], ["h", "ev-2027-day1", "wss://g"], ["visibility", "public"],
                           ["start", String(start)], ["start_tzid", "Europe/Brussels"], ["end", String(start + 3600)], ["end_tzid", "Europe/Brussels"],
                           ["location", "The hall"], ["r", "https://meet.example/one"], ["website", "https://day.example"], ["slug", "day-one"]]
        let ev = NostrEvent(id: String(repeating: "1", count: 64), pubkey: me, createdAt: 100, kind: 31923,
                            tags: tags.filter { !drop.contains($0[0]) } + more, content: "About day one")
        return try XCTUnwrap(Derive(events: [ev], me: me).calendar.first)
    }
    /// The form as the app fills it in from E.
    private func form(_ e: CalEvent) -> EventForm {
        var f = EventForm(title: e.title)
        f.description = e.description; f.allDay = e.allDay; f.start = e.start; f.end = e.end
        f.tz = "Asia/Tokyo" // the phone's, abroad
        f.location = e.location ?? ""; f.online = e.links.first ?? ""; f.website = e.website ?? ""
        f.visibility = e.visibility; f.slug = e.slug ?? ""; f.cover = e.cover
        return f
    }

    func testAnEventKeepsWhatTheFormDoesNotShow() throws {
        let unknown: [Tag] = [["a", "31923:\(me):2027-main", "wss://m", "part"], ["r", "https://second.example"], ["t", "kids"],
                              ["ticket_note", "bring", "a", "cup"], ["website_page", "yes"], ["p", String(repeating: "b", count: 64), "", "speaker"], ["location", "Second hall"]]
        let e = try event(unknown)
        var f = form(e)
        f.title = "Day one, renamed"
        let v = try XCTUnwrap(EventActions.edit(e, f, group: nil, groupsRelay: "wss://g").first)
        for t in unknown { XCTAssertTrue(v.tags.contains(t), "dropped: \(t)") }
        XCTAssertTrue(v.tags.contains(["title", "Day one, renamed"]))
        XCTAssertEqual(v.tags.filter { $0[0] == "title" }.count, 1)
        // nothing twice, and nothing lost: the same tags but the title
        XCTAssertEqual(Set(v.tags), Set(e.ev.tags.filter { $0[0] != "title" } + [["title", "Day one, renamed"]]))
        XCTAssertEqual(v.tags.count, e.ev.tags.count)
        // a second save, from the first one's result, changes nothing more
        let again = NostrEvent(id: String(repeating: "2", count: 64), pubkey: me, createdAt: 200, kind: 31923, tags: v.tags, content: v.content)
        let e2 = try XCTUnwrap(Derive(events: [again], me: me).calendar.first)
        XCTAssertEqual(Set(try XCTUnwrap(EventActions.edit(e2, form(e2), group: nil, groupsRelay: "wss://g").first).tags), Set(v.tags))
    }

    func testAnEventStaysInItsTimeZone() throws {
        let e = try event([])
        let v = try XCTUnwrap(EventActions.edit(e, form(e), group: nil, groupsRelay: "wss://g").first)
        XCTAssertTrue(v.tags.contains(["start_tzid", "Europe/Brussels"]), "moved to the phone's zone")
        XCTAssertTrue(v.tags.contains(["end_tzid", "Europe/Brussels"]))
        // one without a zone takes the phone's
        let none = try event([], drop: ["start_tzid", "end_tzid"])
        XCTAssertTrue(try XCTUnwrap(EventActions.edit(none, form(none), group: nil, groupsRelay: "wss://g").first).tags.contains(["start_tzid", "Asia/Tokyo"]))
    }

    func testWhatTheHostRemovesIsRemoved() throws {
        let e = try event([["r", "https://second.example"], ["a", "31923:\(me):2027-main"]])
        var f = form(e)
        f.online = ""; f.location = ""; f.website = ""; f.end = nil
        let v = try XCTUnwrap(EventActions.edit(e, f, group: nil, groupsRelay: "wss://g").first)
        for name in ["location", "website", "end", "end_tzid"] { XCTAssertFalse(v.tags.contains { $0[0] == name }, "\(name) came back") }
        XCTAssertEqual(v.tags.filter { $0[0] == "r" }, [["r", "https://second.example"]], "only the link it showed goes")
        XCTAssertTrue(v.tags.contains(["a", "31923:\(me):2027-main"]))
    }

    /// `notify` and `changed` are about one save: carried over, every later version would mail the
    /// people going again. One test per path that copies an event's tags.
    private let once: [Tag] = [["notify", "1"], ["changed", "start"], ["changed", "location"], ["client", "web"]]
    private let part: Tag = ["a", "31923:x:2027-main"]
    private func saysNothing(_ d: Draft?, _ what: String, file: StaticString = #filePath, line: UInt = #line) {
        guard let d else { return XCTFail("\(what): no new version", file: file, line: line) }
        for t in d.tags { XCTAssertFalse(["notify", "changed", "client"].contains(t[0]), "\(what) carries \(t)", file: file, line: line) }
        XCTAssertTrue(d.tags.contains(part), "\(what) dropped the main event", file: file, line: line)
    }

    func testAnEditMailsNobodyAgain() throws {
        let e = try event(once + [part])
        saysNothing(EventActions.edit(e, form(e), group: nil, groupsRelay: "wss://g").first, "an edit")
        // said for this save: written once
        let told = try XCTUnwrap(EventActions.edit(e, form(e), group: nil, groupsRelay: "wss://g", more: [["notify", "1"]]).first)
        XCTAssertEqual(told.tags.filter { $0[0] == "notify" }, [["notify", "1"]])
        XCTAssertFalse(told.tags.contains { $0[0] == "changed" })
    }

    func testCancellingMailsNobodyAgain() throws {
        let v = EventActions.setStatus(try event(once + [part]), .cancelled).last
        saysNothing(v, "cancelling")
        XCTAssertEqual(v?.tags.contains(["status", "cancelled"]), true)
    }

    func testReopeningMailsNobodyAgain() throws {
        let v = EventActions.setStatus(try event(once + [part, ["status", "cancelled"]]), .scheduled).last
        saysNothing(v, "reopening")
        XCTAssertEqual(v?.tags.contains { $0[0] == "status" }, false)
    }

    func testInvitingToAMeetingMailsNobodyAgain() throws {
        let ben = String(repeating: "b", count: 64), ana = String(repeating: "c", count: 64)
        let e = try event(once + [part, ["t", "meeting"], ["p", ana, "", "invited"]])
        let v = Meetings.invite(e, [ben]).last
        saysNothing(v, "inviting")
        XCTAssertEqual(v?.tags.contains(["p", ben, "", "invited"]), true)
        XCTAssertEqual(v?.tags.contains(["p", ana, "", "invited"]), true)
    }

    func testTakingSomeoneOffAMeetingMailsNobodyAgain() throws {
        let ben = String(repeating: "b", count: 64)
        let e = try event(once + [part, ["t", "meeting"], ["p", ben, "", "invited"]])
        let out = Meetings.remove(e, pubkey: ben)
        XCTAssertEqual(out.map(\.kind), [9001, 31923])
        saysNothing(out.last, "taking someone off")
        XCTAssertEqual(out.last?.tags.contains(["p", ben, "", "invited"]), false)
    }

    func testATicketKeepsWhatTheFormDoesNotShow() {
        let coord = "31923:\(me):2027-day1"
        let tags: [Tag] = [["d", "2027-day1:pass"], ["a", coord, "wss://r"], ["h", "ev-2027-day1"], ["title", "Pass"], ["t", "ticket"], ["position", "1"],
                           ["summary", "One day"], ["price", "60", "EUR", "week"], ["vat", "21", "included", "x"],
                           ["price_at", "45", "EUR", "", "1800000000"], ["requires", "2027-main:pass", "any", "wss://m"], ["a", "31923:\(me):2027-main"], ["t", "kids"], ["later", "1", "2"]]
        let ev = NostrEvent(pubkey: me, createdAt: 1, kind: 30402, tags: tags, content: "A longer text than the summary")
        let t = Ticket(d: "2027-day1:pass", id: "pass", title: "Pass", summary: "One day", position: 1, ev: ev)
        func save(_ f: TicketForm) -> Draft { EventActions.ticketDraft("2027-day1", coord: coord, group: "ev-2027-day1", f, mainRelay: "wss://r") }
        var f = TicketForm(t)
        f.title = "Day pass"
        let out = save(f)
        XCTAssertEqual(Set(out.tags), Set(tags.filter { $0[0] != "title" } + [["title", "Day pass"]]))
        XCTAssertEqual(out.tags.count, tags.count)
        XCTAssertEqual(out.content, "A longer text than the summary")
        // a new price replaces the old one; the rest stays
        f.price = "70"
        let dearer = save(f).tags
        XCTAssertEqual(dearer.filter { $0[0] == "price" }, [["price", "70", "EUR"]])
        XCTAssertTrue(dearer.contains(["requires", "2027-main:pass", "any", "wss://m"]))
        XCTAssertTrue(dearer.contains(["price_at", "45", "EUR", "", "1800000000"]))
        // made free: no price, no VAT
        f.price = ""
        XCTAssertFalse(save(f).tags.contains { $0[0] == "price" || $0[0] == "vat" })
        // a new ticket is written as before
        XCTAssertEqual(save(TicketForm(id: "x", title: "New")).tags.map { $0[0] }, ["d", "a", "h", "title", "t", "position"])
    }
}

/// EV-63 / EV-65, in the web's words.
final class EventChangesTests: XCTestCase {
    private let brussels = TimeZone(identifier: "Europe/Brussels")!, gb = Locale(identifier: "en_GB")
    private func at(_ d: Int, _ h: Int, _ m: Int = 0) -> Int {
        var c = Calendar(identifier: .gregorian); c.timeZone = brussels
        return Int(c.date(from: DateComponents(year: 2027, month: 1, day: d, hour: h, minute: m))!.timeIntervalSince1970)
    }
    private func base() -> EventForm {
        var f = EventForm(title: "Garden day")
        f.start = at(4, 10); f.end = at(4, 12); f.location = "The hall"; f.online = "https://meet.example/a"
        return f
    }
    private func changes(_ change: (inout EventForm) -> Void) -> EventChanges {
        var b = base(); change(&b)
        return EventChanges(from: base(), to: b, zone: brussels, page: "belfry.sh/events/", locale: gb)
    }

    func testWhatStartsOn() {
        let time = changes { $0.start = self.at(4, 11) }
        XCTAssertEqual(time.lines, ["Starts at 11:00 (was 10:00)"])
        XCTAssertEqual(time.changed, ["time"]); XCTAssertTrue(time.tell)
        let day = changes { $0.start = self.at(5, 10); $0.end = self.at(5, 12) }
        XCTAssertEqual(day.lines, ["Now on Tue 5 Jan (was Mon 4 Jan)"]); XCTAssertTrue(day.tell)
        let place = changes { $0.location = "The big hall" }
        XCTAssertEqual(place.lines, ["Place: The big hall"]); XCTAssertTrue(place.tell)
        XCTAssertEqual(place.notifyTags, [["notify", "1"], ["changed", "place"]])
        XCTAssertEqual(place.chatLine, "📅 Place: The big hall")
        let online = changes { $0.online = "" }
        XCTAssertEqual(online.lines, ["No Join online link any more"]); XCTAssertTrue(online.tell)
    }

    func testWhatStartsOff() {
        let words = changes { $0.title = "Garden day 2"; $0.description = "New words"; $0.website = "https://www.garden.example/x" }
        XCTAssertEqual(words.lines, ["Title: Garden day 2", "New description", "Event website: garden.example"])
        XCTAssertEqual(words.changed, ["title", "description", "website"])
        XCTAssertFalse(words.tell)
        XCTAssertFalse(changes { $0.visibility = .public }.tell)
        // the canvas's words, the same on every app
        XCTAssertEqual(changes { $0.visibility = .link }.lines, ["Who sees it: Hidden"])
        XCTAssertEqual(Visibility.allCases.map(\.label), ["Members", "Public", "Hidden"])
    }

    /// Only the last day moved: said (a form that finds nothing to say saves nothing).
    func testOnlyTheEndMoved() {
        let last = changes { $0.end = self.at(6, 12) }
        XCTAssertEqual(last.lines, ["Until Wed 6 Jan (was Mon 4 Jan)"]); XCTAssertTrue(last.tell)
        XCTAssertEqual(changes { $0.end = nil }.lines, ["No end any more"])
        // an all-day event over one more day
        var a = EventForm(title: "Camp"), b = a
        a.allDay = true; a.startDate = "2027-01-04"; a.endDate = "2027-01-05"
        b.allDay = true; b.startDate = "2027-01-04"; b.endDate = "2027-01-06"
        XCTAssertEqual(EventChanges(from: a, to: b, zone: brussels, page: "", locale: gb).lines, ["Until Wed 6 Jan (was Tue 5 Jan)"])
    }

    func testNothingChanged() {
        let c = changes { $0.title = " Garden day " }
        XCTAssertTrue(c.isEmpty); XCTAssertFalse(c.tell)
    }

    /// The hours are the event's for everyone, whatever phone the host holds.
    func testTheEventsOwnHours() {
        var b = base(); b.start = at(4, 11)
        XCTAssertEqual(EventChanges(from: base(), to: b, zone: TimeZone(identifier: "Asia/Tokyo")!, page: "", locale: gb).lines, ["Starts at 19:00 (was 18:00)"])
        XCTAssertEqual(EventChanges(from: base(), to: b, zone: brussels, page: "", locale: gb).lines, ["Starts at 11:00 (was 10:00)"])
    }
}
