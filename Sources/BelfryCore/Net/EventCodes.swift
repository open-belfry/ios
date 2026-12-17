import Foundation

// Discount codes for an event (EV-73, EV-75; open-belfry/server docs/sales.md §18, evcodes.py;
// SPEC 19.80). The event's hosts make codes that take a percentage or an amount off its tickets
// (`/events/<link>/codes`, NIP-98); a buyer checks one on a ticket before paying
// (`POST /codes/check`) and the community's checkout page takes it with the order. What is kept
// of an answer is checked here; every refusal is a fixed text of this app chosen by `error`.
// Amounts on the wire are euros (the price's own units, `value` 12.5); in the app they are cents.

/// One code as its hosts see it (§18.3, `row` in evcodes.py).
public struct EventCode: Codable, Hashable, Sendable, Identifiable {
    public enum Kind: String, Codable, Sendable { case percent, amount }

    public var code: String
    public var kind: Kind
    /// A percent (1–100) or cents.
    public var value: Int
    public var currency: String?
    /// nil = every ticket of the event (and of its child events); else full ticket d tags.
    public var tickets: [String]?
    public var maxTickets: Int?
    /// Cents.
    public var maxValue: Int?
    public var expiresAt: Int?
    /// `active`, `paused` or `deleted`.
    public var state: String
    public var note: String
    public var madeAt: Int
    public var usedTickets: Int
    /// Cents taken off so far (the price's own units).
    public var usedValue: Int
    public var orders: Int
    /// Tickets held by orders waiting for payment.
    public var held: Int
    /// nil, `paused`, `expired`, `used_up` or `deleted`.
    public var closed: String?

    public var id: String { code }

    public init(code: String, kind: Kind, value: Int, currency: String? = nil, tickets: [String]? = nil, maxTickets: Int? = nil,
                maxValue: Int? = nil, expiresAt: Int? = nil, state: String = "active", note: String = "", madeAt: Int = 0,
                usedTickets: Int = 0, usedValue: Int = 0, orders: Int = 0, held: Int = 0, closed: String? = nil) {
        self.code = code; self.kind = kind; self.value = value; self.currency = currency; self.tickets = tickets
        self.maxTickets = maxTickets; self.maxValue = maxValue; self.expiresAt = expiresAt; self.state = state; self.note = note
        self.madeAt = madeAt; self.usedTickets = usedTickets; self.usedValue = usedValue; self.orders = orders; self.held = held
        self.closed = closed
    }

    /// Paused codes stay with the active ones (board events/codes-list); used up, expired and
    /// deleted ones are "Ended".
    public var ended: Bool { closed != nil && closed != "paused" }

    /// "Active", "Paused", "Used up", "Expired", "Deleted".
    public var stateWord: String {
        switch closed {
        case "paused": return "Paused"
        case "expired": return "Expired"
        case "used_up": return "Used up"
        case "deleted": return "Deleted"
        default: return state == "paused" ? "Paused" : "Active"
        }
    }

    /// "10% off", "€15 off", "€12.50 off".
    public var offWords: String {
        kind == .percent ? "\(value)% off" : EventCodeMath.money(value, currency ?? "EUR", short: true) + " off"
    }

    /// How much of the nearest count limit is used (0…1), nil without one: the row's bar.
    public var limitFraction: Double? {
        var best: Double?
        if let m = maxTickets, m > 0 { best = max(best ?? 0, min(1, Double(usedTickets) / Double(m))) }
        if let m = maxValue, m > 0 { best = max(best ?? 0, min(1, Double(usedValue) / Double(m))) }
        return best
    }

    /// One code of the answer, or nil when it is not one.
    public static func parse(_ o: [String: Any]) -> EventCode? {
        guard let raw = o["code"] as? String, EventCodes.shown(raw), let k = Kind(rawValue: o["kind"] as? String ?? "") else { return nil }
        let v: Int
        if k == .percent {
            guard let p = BelfryAPI.int(o["value"]), (1...100).contains(p) else { return nil }
            v = p
        } else {
            guard let c = EventCodeMath.cents(of: o["value"]), c > 0 else { return nil }
            v = c
        }
        let used = o["used"] as? [String: Any] ?? [:]
        let cur = (o["currency"] as? String).flatMap { Rx("^[A-Z]{3}$").test($0) ? $0 : nil }
        let tickets = (o["tickets"] as? [Any])?.compactMap { $0 as? String }.filter { ($0 as NSString).length <= 200 }
        let closed = (o["closed"] as? String).flatMap { ["paused", "expired", "used_up", "deleted"].contains($0) ? $0 : nil }
        let state = o["state"] as? String ?? "active"
        return EventCode(code: raw, kind: k, value: v, currency: cur, tickets: tickets, maxTickets: BelfryAPI.int(o["max_tickets"]),
                         maxValue: EventCodeMath.cents(of: o["max_value"]), expiresAt: BelfryAPI.int(o["expires_at"]),
                         state: ["active", "paused", "deleted"].contains(state) ? state : "active",
                         note: (o["note"] as? String ?? "").jsTrim().sliceUnits(200), madeAt: BelfryAPI.int(o["made_at"]) ?? 0,
                         usedTickets: BelfryAPI.int(used["tickets"]) ?? 0, usedValue: EventCodeMath.cents(of: used["value"]) ?? 0,
                         orders: BelfryAPI.int(used["orders"]) ?? 0, held: BelfryAPI.int(used["held"]) ?? 0, closed: closed)
    }

    /// `{"codes": [ … ]}`, newest first as the belfry sends it.
    public static func list(_ body: [String: Any]) -> [EventCode] {
        var seen = Set<String>()
        return (body["codes"] as? [[String: Any]] ?? []).compactMap(parse).filter { seen.insert($0.code).inserted }
    }
}

/// One order that used a code: the buyer's name (never an address or key), its tickets,
/// `held` or `paid`, when, and what the code took off that order (`off`, §18.3, cents in the
/// ticket price's own terms like `used.value`; nil from a belfry that doesn't send it).
public struct EventCodeUse: Codable, Hashable, Sendable {
    public var name: String
    public var tickets: Int
    public var held: Bool
    public var at: Int
    /// Cents.
    public var off: Int?
    public init(name: String, tickets: Int, held: Bool, at: Int, off: Int? = nil) {
        self.name = name; self.tickets = tickets; self.held = held; self.at = at; self.off = off
    }

    static let keyish = Rx("^(npub1[0-9a-z]{20,}|[0-9a-f]{32,})$")

    static func parse(_ o: [String: Any]) -> EventCodeUse? {
        guard let n = BelfryAPI.int(o["tickets"]) else { return nil }
        var name = (o["name"] as? String ?? "").split(whereSeparator: { $0.isWhitespace }).joined(separator: " ").sliceUnits(100)
        // the belfry already says "Somebody" for these; never shown as text here either
        if name.isEmpty || name.contains("@") || keyish.test(name.lowercased()) { name = "Somebody" }
        return EventCodeUse(name: name, tickets: max(0, n), held: o["state"] as? String == "held", at: BelfryAPI.int(o["at"]) ?? 0,
                            off: EventCodeMath.cents(of: o["off"]).map { max(0, $0) })
    }
}

/// `GET /events/<link>/codes/<CODE>`: the code and who used it.
public struct EventCodeDetail: Codable, Hashable, Sendable {
    public var code: EventCode
    public var uses: [EventCodeUse]
    public init(code: EventCode, uses: [EventCodeUse]) { self.code = code; self.uses = uses }

    public static func parse(_ body: [String: Any]) -> EventCodeDetail? {
        guard let c = EventCode.parse(body) else { return nil }
        return EventCodeDetail(code: c, uses: (body["uses"] as? [[String: Any]] ?? []).compactMap(EventCodeUse.parse))
    }
}

/// `POST /codes/check` with a ticket (§18.5): what the code does to it.
public struct CodeCheck: Codable, Hashable, Sendable {
    public var code: String
    public var kind: EventCode.Kind
    /// A percent or cents.
    public var value: Int
    public var currency: String?
    /// The ticket's stated price before and after, in cents (before VAT unless `vatIncluded`).
    public var price: Int
    public var priceAfter: Int
    public var vat: String
    public var vatIncluded: Bool
    /// How many tickets of the order the code covers.
    public var tickets: Int
    public var expiresAt: Int?
    public var ticketsLeft: Int?

    public init(code: String, kind: EventCode.Kind, value: Int, currency: String? = nil, price: Int, priceAfter: Int, vat: String = "",
                vatIncluded: Bool = false, tickets: Int, expiresAt: Int? = nil, ticketsLeft: Int? = nil) {
        self.code = code; self.kind = kind; self.value = value; self.currency = currency; self.price = price; self.priceAfter = priceAfter
        self.vat = vat; self.vatIncluded = vatIncluded; self.tickets = tickets; self.expiresAt = expiresAt; self.ticketsLeft = ticketsLeft
    }

    public static func parse(_ o: [String: Any], code: String) -> CodeCheck? {
        guard let k = EventCode.Kind(rawValue: o["kind"] as? String ?? ""), let p = o["price"] as? [String: Any],
              let pa = o["price_after"] as? [String: Any], let a = EventCodeMath.cents(of: p["amount"]),
              let b = EventCodeMath.cents(of: pa["amount"]), b <= a else { return nil }
        let v = k == .percent ? BelfryAPI.int(o["value"]) : EventCodeMath.cents(of: o["value"])
        guard let v, v > 0 else { return nil }
        var vat = ""
        if let n = p["vat"] as? NSNumber {
            // 21 or 5.5, written as the ticket writes it
            let d = n.doubleValue
            vat = d == d.rounded() ? String(Int(d)) : String(d)
        } else if let s = p["vat"] as? String { vat = s }
        return CodeCheck(code: EventCodes.norm(code), kind: k, value: v, currency: (o["currency"] as? String).flatMap { Rx("^[A-Z]{3}$").test($0) ? $0 : nil },
                         price: a, priceAfter: b, vat: TicketPrice.vatRx.test(vat) ? vat : "", vatIncluded: p["vat_included"] as? Bool ?? false,
                         tickets: max(0, BelfryAPI.int(o["tickets"]) ?? 1), expiresAt: BelfryAPI.int(o["expires_at"]),
                         ticketsLeft: BelfryAPI.int(o["tickets_left"]))
    }

    /// What one covered ticket costs less, VAT included (cents).
    public var offGross: Int {
        EventCodeMath.gross(price, vat: vat, included: vatIncluded) - EventCodeMath.gross(priceAfter, vat: vat, included: vatIncluded)
    }

    /// How many of COUNT tickets the code covers once the count changed on the phone (the
    /// belfry's `tickets` was for the count it was asked with): never more than its tickets left.
    public func covered(_ count: Int) -> Int { max(0, min(count, ticketsLeft ?? count)) }

    /// The green line (board events/code-applied): "10% off each ticket", "€5 off 2 of 3 tickets".
    public func line(count: Int) -> String {
        let off = kind == .percent ? "\(value)% off" : EventCodeMath.money(value, currency ?? "EUR", short: true) + " off"
        let n = covered(count)
        if n >= count { return off + (count == 1 ? " this ticket" : " each ticket") }
        return off + " \(n) of \(count) tickets"
    }
}

/// The codes' words, checks and the new code's body.
public enum EventCodes {
    /// `norm_code`: spaces removed, capitals (case never matters).
    public static func norm(_ s: String) -> String {
        String(s.unicodeScalars.filter { !CharacterSet.whitespacesAndNewlines.contains($0) }.map(Character.init)).uppercased().sliceUnits(40)
    }

    static let chosenRx = Rx("^[A-Z0-9][A-Z0-9-]{4,31}$")
    /// A code a host may choose (after `norm`): 5 to 32 letters, digits or dashes.
    public static func valid(_ code: String) -> Bool { chosenRx.test(code) }
    /// What the app shows of a code the belfry sent (its own codes are 14 characters).
    static func shown(_ code: String) -> Bool { Rx("^[A-Z0-9][A-Z0-9-]{2,39}$").test(code) }

    /// The belfry's own alphabet (`sales.CODE_ALPHABET`: no 0/O, 1/I).
    public static let alphabet = Array("ABCDEFGHJKLMNPQRSTUVWXYZ23456789")

    /// "Make one": XXXX-XXXX-XXXX, as the belfry makes them.
    public static func make<G: RandomNumberGenerator>(using g: inout G) -> String {
        let raw = (0..<12).map { _ in alphabet[Int(g.next(upperBound: UInt64(alphabet.count)))] }
        return String(raw[0..<4]) + "-" + String(raw[4..<8]) + "-" + String(raw[8..<12])
    }

    public static func make() -> String {
        var g = SystemRandomNumberGenerator()
        return make(using: &g)
    }

    /// A buyer's refusal, word for word as the boards say them (events/code-refusals). TICKET:
    /// the ticket's title. Nil: not a refusal of the code (the caller says what it knows).
    public static func refusal(_ error: String, ticket: String) -> String? {
        switch error {
        case "unknown_code": return "No such code for this event. Check the spelling."
        case "paused": return "This code is paused."
        // the refusal carries no date: the board's "This code ended on 30 Nov." can't be said
        case "expired": return "This code has ended."
        case "used_up", "code_used": return "This code has been used up."
        case "not_for_ticket": return "This code isn’t for the \(ticket) ticket."
        case "not_combinable": return "This order already has a reduction."
        case "currency": return "This code is in another currency."
        case "too_many": return "Too many codes tried. Try again in an hour."
        default: return nil
        }
    }

    /// The ticket's own refusals, which come before any of the code's (§18.5).
    public static let ticketErrors = [
        "unknown_ticket": "This ticket isn’t on sale here any more.",
        "event_over": "This event is over.",
        "free": "This ticket is free: take it on the event.",
        "not_on_sale": "This ticket is not on sale now.",
        "needs_application": "This ticket takes an application.",
        "tickets_off": "Tickets aren’t sold here just now.",
        "members_only": "This ticket is for members.",
        "already": "You already have a ticket for this event.",
        "sold_out": "This ticket is sold out.",
        "invalid": "That code could not be checked. Try again.",
    ]

    /// The hosts' refusals (§18.3). `invalid` names its field: see `fieldMessage`.
    public static let hostErrors = [
        "invalid_code": "A code is 5 to 32 letters, digits or dashes.",
        "code_taken": "This code is taken, try another.",
        "unknown_ticket": "One of these tickets isn’t this event’s any more.",
        "event_over": "This event is over or cancelled: it takes no new codes.",
        "too_many": "Too many codes made for now. Try again in an hour.",
        "not_host": "Only the event’s hosts see its codes.",
        "unknown_event": "There is no such event here.",
        "unsupported": "This belfry can’t sell tickets with codes.",
        "unknown_code": "This code isn’t here any more.",
        "deleted": "This code was deleted.",
    ]

    public static func fieldMessage(_ field: String) -> String {
        switch field {
        case "value": return "Check the amount off."
        case "max_tickets": return "Tickets: 1 to 10 000."
        case "max_value": return "Check the total off."
        case "expires_at": return "The end must be in the future, within five years."
        case "tickets": return "Choose the tickets again."
        case "note": return "The note is too long."
        default: return "Check the form."
        }
    }
}

/// What a host types in New code (board events/codes-new), checked before it is sent.
public struct EventCodeDraft: Hashable, Sendable {
    public var code = ""
    public var kind: EventCode.Kind = .percent
    /// As typed: "15" (percent) or "12.50" (euros).
    public var value = ""
    /// nil = all tickets.
    public var tickets: [String]?
    public var maxTickets = ""
    public var maxValue = ""
    public var expiresAt: Int?

    public init() {}

    public var normCode: String { EventCodes.norm(code) }
    public var codeProblem: String? { code.isEmpty || EventCodes.valid(normCode) ? nil : EventCodes.hostErrors["invalid_code"] }

    /// The percent, or cents; nil when it can't be sent.
    public var parsedValue: Int? {
        if kind == .percent {
            guard let n = Int(value.jsTrim()), (1...100).contains(n) else { return nil }
            return n
        }
        guard let c = EventCodeMath.cents(value), c > 0 else { return nil }
        return c
    }

    public var parsedMaxTickets: Int?? {
        let t = maxTickets.jsTrim()
        if t.isEmpty { return .some(nil) }
        guard let n = Int(t), (1...10_000).contains(n) else { return nil }
        return .some(n)
    }

    public var parsedMaxValue: Int?? {
        let t = maxValue.jsTrim()
        if t.isEmpty { return .some(nil) }
        guard let c = EventCodeMath.cents(t), c > 0 else { return nil }
        return .some(c)
    }

    /// Create is off until there is a code and a value (and the rest can be sent).
    public func ready(now: Int) -> Bool {
        EventCodes.valid(normCode) && parsedValue != nil && parsedMaxTickets != nil && parsedMaxValue != nil
            && tickets.map { !$0.isEmpty } != false && (expiresAt.map { $0 > now && $0 <= now + 5 * 366 * 86400 } ?? true)
    }

    /// `POST /events/<link>/codes`'s body (amounts in euros, as prices are typed). Nil while not ready.
    public func body(clientId: String, now: Int) -> [String: Any]? {
        guard ready(now: now), let v = parsedValue, let mt = parsedMaxTickets, let mv = parsedMaxValue else { return nil }
        var b: [String: Any] = ["code": normCode, "kind": kind.rawValue, "client_id": clientId]
        b["value"] = kind == .percent ? v as Any : EventCodeMath.euros(v) as Any
        if let tickets { b["tickets"] = tickets }
        if let mt { b["max_tickets"] = mt }
        if let mv { b["max_value"] = EventCodeMath.euros(mv) }
        if let expiresAt { b["expires_at"] = expiresAt }
        return b
    }
}

/// The arithmetic of §18.4 in cents, ported from evcodes.py (`_off`, `plan`) and
/// ticketsales.amounts_at: the app shows prices before and after; the belfry's total is the truth.
public enum EventCodeMath {
    /// round_half_up for whole cents.
    static func round(_ d: Decimal) -> Int {
        var x = d, out = Decimal()
        NSDecimalRound(&out, &x, 0, .plain)
        return NSDecimalNumber(decimal: out).intValue
    }

    /// "12", "12.5", "12.50", "12,50" → cents; nil for anything else (more than two decimals, negative, over a million).
    public static func cents(_ s: String) -> Int? {
        let t = s.jsTrim().replacingOccurrences(of: ",", with: ".")
        guard Rx("^\\d{1,7}(\\.\\d{1,2})?$").test(t), let d = Decimal(string: t, locale: Locale(identifier: "en_US_POSIX")) else { return nil }
        guard d <= 1_000_000 else { return nil }
        return round(d * 100)
    }

    /// A JSON amount in euros (12.5, "12.50") → cents.
    public static func cents(of v: Any?) -> Int? {
        if let s = v as? String { return cents(s) }
        if let n = v as? NSNumber {
            // a JSON true / false is an NSNumber too: never an amount
            if CFGetTypeID(n) == CFBooleanGetTypeID() { return nil }
            guard let d = Decimal(string: n.stringValue, locale: Locale(identifier: "en_US_POSIX")), d >= 0 else { return nil }
            return round(d * 100)
        }
        return nil
    }

    /// Cents as the wire's euros string: 1250 → "12.50", 5000 → "50".
    public static func euros(_ cents: Int) -> String {
        cents % 100 == 0 ? String(cents / 100) : String(format: "%ld.%02ld", cents / 100, cents % 100)
    }

    /// "€8.00" ("€15" with SHORT on a whole amount); another currency: "8.00 GBP".
    public static func money(_ cents: Int, _ currency: String, short: Bool = false) -> String {
        let sign = cents < 0 ? "−" : ""
        let a = abs(cents)
        let n = short && a % 100 == 0 ? String(a / 100) : String(format: "%ld.%02ld", a / 100, a % 100)
        return currency == "EUR" ? sign + "€" + n : sign + n + " " + currency
    }

    /// What a code takes off one ticket whose stated price is AMOUNT cents (`_off`, then never
    /// more than the price).
    public static func off(_ kind: EventCode.Kind, _ value: Int, amount: Int) -> Int {
        let raw = kind == .percent ? round(Decimal(amount) * Decimal(value) / 100) : value
        return max(0, min(raw, amount))
    }

    /// `plan`: what the code takes off each unit, in order, while it has room (TICKETS_LEFT
    /// units, VALUE_LEFT cents; nil = no such limit); the last one may get a part. UNITS: each
    /// unit's stated price, nil for a unit the code doesn't cover.
    public static func plan(_ kind: EventCode.Kind, _ value: Int, units: [Int?], ticketsLeft: Int?, valueLeft: Int?) -> [Int] {
        var tl = ticketsLeft, vl = valueLeft
        return units.map { u in
            guard let amount = u, tl.map({ $0 > 0 }) ?? true, vl.map({ $0 > 0 }) ?? true else { return 0 }
            let o = max(0, min(off(kind, value, amount: amount), vl ?? amount))
            if o > 0 {
                tl = tl.map { $0 - 1 }
                vl = vl.map { $0 - o }
            }
            return o
        }
    }

    /// A stated price with its VAT, as a person pays it (ticketsales.amounts_at): before VAT
    /// unless INCLUDED, VAT rounded half up.
    public static func gross(_ amount: Int, vat: String, included: Bool) -> Int {
        guard !vat.isEmpty, !included, let rate = Decimal(string: vat, locale: Locale(identifier: "en_US_POSIX")), rate > 0 else { return amount }
        return amount + round(Decimal(amount) * rate / 100)
    }
}

// ---- the calls ------------------------------------------------------------------------------------

public extension BelfryAPI {
    internal func codesBase(_ link: String) -> String { eventsBase + "/" + MailThreads.encodeURIComponent(link) + "/codes" }

    internal static func codesFail(_ a: Answer) -> ApiError {
        let code = a.error.isEmpty ? (a.status == 0 ? "network" : "http") : a.error
        if code == "invalid", let f = a.body?["field"] as? String { return ApiError("invalid:" + f, a.status, EventCodes.fieldMessage(f)) }
        if a.status == 404 && a.error.isEmpty { return ApiError("update_needed", 404, BelfryAPI.updateNeeded) }
        return ApiError(code, a.status, EventCodes.hostErrors[code] ?? eventErrors[code] ?? BelfryAPI.generic)
    }

    /// The event's codes, newest first (hosts only).
    func eventCodes(link: String) async throws -> [EventCode] {
        let a = try await signed(codesBase(link))
        guard a.ok, let b = a.body else { throw BelfryAPI.codesFail(a) }
        return EventCode.list(b)
    }

    /// One code and who used it.
    func eventCode(link: String, code: String) async throws -> EventCodeDetail {
        let a = try await signed(codesBase(link) + "/" + MailThreads.encodeURIComponent(EventCodes.norm(code)))
        guard a.ok, let b = a.body, let d = EventCodeDetail.parse(b) else { throw BelfryAPI.codesFail(a) }
        return d
    }

    /// New code (BODY from `EventCodeDraft.body`). Codes: `invalid:<field>`, `invalid_code`,
    /// `code_taken`, `unknown_ticket`, `event_over`, `too_many`, `not_host`, `unsupported`.
    func createEventCode(link: String, body: [String: Any]) async throws -> EventCode {
        let a = try await signed(codesBase(link), method: "POST", json: body)
        guard a.ok, let b = a.body, let c = EventCode.parse(b) else { throw BelfryAPI.codesFail(a) }
        return c
    }

    /// Pause (`paused: true`) or resume. The same state again is the same answer.
    func setEventCode(link: String, code: String, paused: Bool) async throws -> EventCode {
        let a = try await signed(codesBase(link) + "/" + MailThreads.encodeURIComponent(EventCodes.norm(code)), method: "POST",
                                 json: ["state": paused ? "paused" : "active"])
        guard a.ok, let b = a.body, let c = EventCode.parse(b) else { throw BelfryAPI.codesFail(a) }
        return c
    }

    func deleteEventCode(link: String, code: String) async throws {
        let a = try await signed(codesBase(link) + "/" + MailThreads.encodeURIComponent(EventCodes.norm(code)) + "/delete", method: "POST", json: [:])
        guard a.ok else { throw BelfryAPI.codesFail(a) }
    }

    /// `POST /codes/check` for TICKET (its full d tag) and COUNT tickets. A refusal is an
    /// ApiError whose message is the board's words (TITLE: the ticket's title); `grant:<code>`
    /// when the buyer's own approved request already covers the ticket.
    func checkCode(ticket: String, title: String, code: String, count: Int) async throws -> CodeCheck {
        let norm = EventCodes.norm(code)
        let a = try await signed(config.apiBase + "/codes/check", method: "POST",
                                 json: ["ticket": ticket, "code": norm, "count": max(1, min(51, count))])
        if a.ok, let b = a.body, let c = CodeCheck.parse(b, code: norm) { return c }
        let err = a.error.isEmpty ? (a.status == 0 ? "network" : "http") : a.error
        let text = EventCodes.refusal(err, ticket: title) ?? EventCodes.ticketErrors[err] ?? BelfryAPI.eventErrors[err] ?? BelfryAPI.generic
        throw ApiError(a.body?["grant"] as? Bool == true ? "grant:" + err : err, a.status, text)
    }
}

public extension ApiEvent {
    /// The event's checkout page with the order's code and count added (`?code=` prefilling is the
    /// website's own business, §18.9; the website reads `count`, the lead 2026-12-16: the buyer's
    /// tickets, their own included, 1–20; which passes they are is the website's business). Only an
    /// https page on one of the belfry's own names or a subdomain of one (the belfry checks the same
    /// when the template is saved, §10); nil otherwise.
    static let maxCount = 20

    static func checkoutURL(_ base: String, code: String?, count: Int = 1, domains: Set<String>) -> URL? {
        guard (base as NSString).length <= 2000, var c = URLComponents(string: base), c.scheme == "https",
              c.user == nil, c.password == nil, let host = c.host?.lowercased(), !host.isEmpty,
              domains.contains(where: { d in let d = d.lowercased(); return !d.isEmpty && (host == d || host.hasSuffix("." + d)) })
        else { return nil }
        var q = c.queryItems ?? []
        if let code, !code.isEmpty { q.append(URLQueryItem(name: "code", value: EventCodes.norm(code))) }
        q.append(URLQueryItem(name: "count", value: String(max(1, min(maxCount, count)))))
        c.queryItems = q
        return c.url
    }

    /// What the app keeps of this answer for Buy (SPEC 19.80): the tickets this viewer can buy
    /// through the checkout (`can_pay` and `checkout_url`, read by `TicketPrice.from(api:)`) and
    /// whether a code works for the event.
    var sales: EventSales {
        var out = [String: String]()
        for t in tickets { if let c = t.price.checkout { out[t.d] = c } }
        return EventSales(codes: codes, checkout: out)
    }
}

/// `GET /events/<link>` as Buy needs it, kept per event (kv `event-sales:<d>`): a member's event
/// read from the relay has no `can_pay` / `checkout_url` of its own.
public struct EventSales: Codable, Hashable, Sendable {
    public var codes: Bool
    /// Ticket d → its checkout page, only for the tickets the belfry said this viewer can pay.
    public var checkout: [String: String]
    public init(codes: Bool, checkout: [String: String]) { self.codes = codes; self.checkout = checkout }
}
