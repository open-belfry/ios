import BelfryCore
import Foundation

// Discount codes for an event (EV-73; docs/sales.md §18; SPEC 19.80): the hosts' list and pages,
// kept on the phone per account (kv `event-codes:<d>`, `event-code:<d>:<CODE>`: the screens open
// at once from the stored copy, then refresh), and the buyer's check. The demo keeps its codes in
// memory and never calls the belfry.

extension AppModel {
    /// The event's creator and co-hosts by role: never a belfry admin who isn't one (§18.1: the
    /// belfry answers `not_host`), never a guest reading, never a meeting.
    func mayManageCodes(_ e: CalEvent) -> Bool {
        guard e.isNew, !e.remote, !e.meeting, !guestReading else { return false }
        let r = derive.eventRole(e, me)
        return r == .host || r == .cohost
    }

    /// The codes as last known (memory, else the stored copy); nil = never loaded here.
    func codes(_ e: CalEvent) -> [EventCode]? {
        if let l = eventCodeLists[e.d] { return l }
        if isDemo || engine?.localOnly == true { return nil }
        return engine?.db.get("event-codes:" + e.d, as: [EventCode].self)
    }

    func codeDetail(_ e: CalEvent, _ code: String) -> EventCodeDetail? {
        let k = e.d + ":" + code
        if let d = eventCodeDetails[k] { return d }
        if isDemo || engine?.localOnly == true { return nil }
        return engine?.db.get("event-code:" + k, as: EventCodeDetail.self)
    }

    /// The stored copy first, then the belfry's. Returns a fixed message on failure (the stored
    /// list stays on screen).
    func loadCodes(_ e: CalEvent) async -> String? {
        if isDemo || engine?.localOnly == true {
            if eventCodeLists[e.d] == nil { eventCodeLists[e.d] = launch.screen == "codesempty" ? [] : demoCodes(e) }
            return nil
        }
        if eventCodeLists[e.d] == nil, let l = engine?.db.get("event-codes:" + e.d, as: [EventCode].self) { eventCodeLists[e.d] = l }
        do {
            let l = try await api.eventCodes(link: e.link)
            eventCodeLists[e.d] = l
            engine?.db.set("event-codes:" + e.d, l)
            return nil
        } catch let x as ApiError { return x.message } catch { return BelfryAPI.network }
    }

    func loadCodeDetail(_ e: CalEvent, _ code: String) async -> String? {
        let k = e.d + ":" + code
        if isDemo || engine?.localOnly == true {
            // a code's page pushed on its own (CodesRoute) may load before the list: seed it here too
            if eventCodeLists[e.d] == nil { _ = await loadCodes(e) }
            if eventCodeDetails[k] == nil, let c = eventCodeLists[e.d]?.first(where: { $0.code == code }) {
                eventCodeDetails[k] = EventCodeDetail(code: c, uses: demoUses(c))
            }
            return nil
        }
        if eventCodeDetails[k] == nil, let d = engine?.db.get("event-code:" + k, as: EventCodeDetail.self) { eventCodeDetails[k] = d }
        do {
            let d = try await api.eventCode(link: e.link, code: code)
            keep(e, d.code, uses: d.uses)
            return nil
        } catch let x as ApiError { return x.message } catch { return BelfryAPI.network }
    }

    /// A code as the belfry answered it: in the list, on its page, on the phone.
    private func keep(_ e: CalEvent, _ c: EventCode, uses: [EventCodeUse]? = nil) {
        var l = eventCodeLists[e.d] ?? codes(e) ?? []
        if let i = l.firstIndex(where: { $0.code == c.code }) { l[i] = c } else { l.insert(c, at: 0) }
        if c.state == "deleted" { l.removeAll { $0.code == c.code } }
        eventCodeLists[e.d] = l
        let k = e.d + ":" + c.code
        let d = EventCodeDetail(code: c, uses: uses ?? codeDetail(e, c.code)?.uses ?? [])
        eventCodeDetails[k] = d
        guard !isDemo, engine?.localOnly != true else { return }
        engine?.db.set("event-codes:" + e.d, l)
        engine?.db.set("event-code:" + k, d)
    }

    /// New code. CLIENT_ID: one per form, so a retry of the same form is the same code.
    func createCode(_ e: CalEvent, _ draft: EventCodeDraft, clientId: String) async -> Result<EventCode, ApiError> {
        guard let body = draft.body(clientId: clientId, now: .now) else { return .failure(ApiError("invalid", 0, "Check the form.")) }
        if isDemo || engine?.localOnly == true {
            let taken = (eventCodeLists.values.joined().map(\.code) + ["NEIGHBOUR10", "EARLYMILL", "KITCHENCREW", "AUTUMN5"]).contains(draft.normCode)
            if taken { return .failure(ApiError("code_taken", 409, EventCodes.hostErrors["code_taken"]!)) }
            let c = EventCode(code: draft.normCode, kind: draft.kind, value: draft.parsedValue ?? 1, currency: draft.kind == .amount ? "EUR" : nil,
                              tickets: draft.tickets, maxTickets: draft.parsedMaxTickets ?? nil, maxValue: draft.parsedMaxValue ?? nil,
                              expiresAt: draft.expiresAt, madeAt: .now)
            keep(e, c, uses: [])
            return .success(c)
        }
        do {
            let c = try await api.createEventCode(link: e.link, body: body)
            keep(e, c, uses: [])
            return .success(c)
        } catch let x as ApiError { return .failure(x) } catch { return .failure(ApiError("network", 0, BelfryAPI.network)) }
    }

    /// Pause or resume: held and paid uses stay as they are.
    func setCodePaused(_ e: CalEvent, _ code: EventCode, _ paused: Bool) async -> String? {
        if isDemo || engine?.localOnly == true {
            var c = code
            c.state = paused ? "paused" : "active"
            c.closed = paused ? "paused" : nil
            keep(e, c)
            return nil
        }
        do {
            let c = try await api.setEventCode(link: e.link, code: code.code, paused: paused)
            keep(e, c)
            return nil
        } catch let x as ApiError { return x.message } catch { return BelfryAPI.network }
    }

    /// Delete: nobody can use it any more; orders that used it keep their price.
    func deleteCode(_ e: CalEvent, _ code: EventCode) async -> String? {
        if !(isDemo || engine?.localOnly == true) {
            do { try await api.deleteEventCode(link: e.link, code: code.code) }
            catch let x as ApiError { if x.code != "unknown_code" { return x.message } } catch { return BelfryAPI.network }
        }
        var c = code
        c.state = "deleted"
        c.closed = "deleted"
        keep(e, c)
        eventCodeDetails[e.d + ":" + code.code] = nil
        return nil
    }

    // ---- the buyer -------------------------------------------------------------------------------

    /// The stored answer first (offline first); the event screen refreshes it with the viewer block
    /// (`loadViewer`: one signed `GET /events/<link>`). Nothing in the demo.
    func loadSales(_ e: CalEvent) {
        guard eventSales[e.d] == nil, !isDemo, engine?.localOnly != true,
              let s = engine?.db.get("event-sales:" + e.d, as: EventSales.self) else { return }
        eventSales[e.d] = s
    }

    /// Kept only for an event with a priced ticket (or one kept before, so it can be cleared).
    func keepSales(_ e: CalEvent, _ a: ApiEvent) {
        guard a.tickets.contains(where: { $0.price.priced }) || eventSales[e.d] != nil else { return }
        let s = a.sales
        if eventSales[e.d] != s { eventSales[e.d] = s }
        engine?.db.set("event-sales:" + e.d, s)
    }

    /// The page where this viewer buys T now: the belfry's `checkout_url` (only given with
    /// `can_pay`), on one of the belfry's own names; nil = "Ask" as before.
    func checkoutPage(_ e: CalEvent, _ t: Ticket) -> String? {
        let p = t.price(now: .now)
        guard p.priced, p.onSale, let c = p.checkout ?? eventSales[e.d]?.checkout[t.d],
              ApiEvent.checkoutURL(c, code: nil, domains: config.ownDomains) != nil else { return nil }
        return c
    }

    /// Whether a code works for the event's tickets now (`GET /events/<link>` `codes`): only then
    /// does Your order show the field. The demo: always.
    func eventTakesCodes(_ e: CalEvent) async -> Bool {
        if isDemo || engine?.localOnly == true { return true }
        if case .success(let a) = await remoteEvent(e.link) {
            keepSales(e, a)
            return a.codes
        }
        return eventSales[e.d]?.codes ?? false
    }

    func checkCode(_ e: CalEvent, _ t: Ticket, code: String, count: Int) async -> Result<CodeCheck, ApiError> {
        if isDemo || engine?.localOnly == true { return demoCheck(e, t, code: code, count: count) }
        do { return .success(try await api.checkCode(ticket: t.d, title: t.title, code: code, count: count)) }
        catch let x as ApiError { return .failure(x) } catch { return .failure(ApiError("network", 0, BelfryAPI.network)) }
    }

    // ---- the demo (boards events/codes-list, -detail, code-refusals) ----------------------------

    private func demoCodes(_ e: CalEvent) -> [EventCode] {
        let now = Int.now, day = 86400
        let ts = derive.tickets(e).filter { !$0.implicit && $0.price(now: now).priced }
        let first = ts.first?.d, second = ts.dropFirst().first?.d ?? first
        return [
            EventCode(code: "NEIGHBOUR10", kind: .percent, value: 10, maxTickets: 30, expiresAt: now + 24 * day, madeAt: now - 14 * day,
                      usedTickets: 7, usedValue: 4300, orders: 4, held: 1),
            EventCode(code: "EARLYMILL", kind: .percent, value: 20, tickets: second.map { [$0] }, maxValue: 20000, state: "paused",
                      madeAt: now - 20 * day, usedTickets: 4, usedValue: 9600, orders: 3, closed: "paused"),
            EventCode(code: "KITCHENCREW", kind: .amount, value: 500, currency: "EUR", tickets: first.map { [$0] }, maxTickets: 12,
                      madeAt: now - 30 * day, usedTickets: 12, usedValue: 6000, orders: 9, closed: "used_up"),
            EventCode(code: "AUTUMN5", kind: .amount, value: 500, currency: "EUR", expiresAt: now - 16 * day, madeAt: now - 60 * day,
                      usedTickets: 3, usedValue: 1500, orders: 3, closed: "expired"),
        ]
    }

    private func demoUses(_ c: EventCode) -> [EventCodeUse] {
        guard c.orders > 0 else { return [] }
        let now = Int.now, day = 86400
        let all = [EventCodeUse(name: "Ana Silva", tickets: 2, held: false, at: now - 2 * day),
                   EventCodeUse(name: "Ben Okafor", tickets: 2, held: false, at: now - 4 * day),
                   EventCodeUse(name: "Emma Lind", tickets: 2, held: false, at: now - 6 * day),
                   EventCodeUse(name: "Chloé Martin", tickets: 1, held: true, at: now - 3600)]
        // what the code took off each order, on the demo's €20 tickets
        let each = c.kind == .percent ? 2000 * c.value / 100 : c.value
        return all.prefix(c.orders).map { var u = $0; u.off = each * u.tickets; return u }
    }

    /// The demo's answers: the belfry's refusals in its order, the price before and after.
    private func demoCheck(_ e: CalEvent, _ t: Ticket, code: String, count: Int) -> Result<CodeCheck, ApiError> {
        func no(_ err: String) -> Result<CodeCheck, ApiError> {
            .failure(ApiError(err, err == "unknown_code" ? 404 : 409, EventCodes.refusal(err, ticket: t.title) ?? BelfryAPI.generic))
        }
        let norm = EventCodes.norm(code)
        let list = eventCodeLists[e.d] ?? demoCodes(e)
        guard let c = list.first(where: { $0.code == norm && $0.state != "deleted" }) else { return no("unknown_code") }
        if c.state == "paused" { return no("paused") }
        if c.closed == "expired" { return no("expired") }
        if let s = c.tickets, !s.contains(t.d) { return no("not_for_ticket") }
        let p = t.price(now: .now)
        guard let amount = EventCodeMath.cents(p.amount) else { return no("not_for_ticket") }
        let left = c.maxTickets.map { max(0, $0 - c.usedTickets) }
        let offs = EventCodeMath.plan(c.kind, c.value, units: Array(repeating: amount, count: max(1, count)), ticketsLeft: left,
                                      valueLeft: c.maxValue.map { max(0, $0 - c.usedValue) })
        guard let firstOff = offs.first(where: { $0 > 0 }) else { return no(c.closed == "used_up" || left == 0 ? "used_up" : "not_for_ticket") }
        return .success(CodeCheck(code: norm, kind: c.kind, value: c.value, currency: c.currency, price: amount, priceAfter: amount - firstOff,
                                  vat: p.vat, vatIncluded: p.vatIncluded, tickets: offs.filter { $0 > 0 }.count, expiresAt: c.expiresAt,
                                  ticketsLeft: left))
    }
}
