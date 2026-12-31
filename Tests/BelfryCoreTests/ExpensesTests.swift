import XCTest
@testable import BelfryCore

/// Shared costs (docs/expenses.md), the cases every platform works out (vectors/expenses.json).
final class ExpensesTests: XCTestCase {
    private typealias J = [String: Any]

    private func event(_ x: J) -> Expenses.Input {
        Expenses.Input(NostrEvent(id: x.str("id") ?? "", pubkey: x.str("pubkey") ?? "", createdAt: x["created_at"] as? Int ?? 0, kind: x["kind"] as? Int ?? 0,
                                  tags: x["tags"] as? [[String]] ?? [], content: x.str("content") ?? ""), outer: x["outer"] as? Int)
    }
    private func parts(_ v: Any?) -> [Expenses.Part] {
        (v as? [J] ?? []).map { .init(who: $0.str("who") ?? "", amount: $0["amount"] as? Int ?? 0, weight: $0["weight"] as? Int) }
    }
    private func draft(_ x: J) -> Expenses.Draft {
        .init(type: .init(rawValue: x.str("type") ?? "")!, title: x.str("title") ?? "", amount: x["amount"] as? Int ?? 0, unit: x.str("unit") ?? "", date: x.str("date") ?? "",
              payers: parts(x["payers"]), shares: parts(x["shares"]), split: .init(rawValue: x.str("split") ?? "")!, files: x["files"] as? [[String]] ?? [], removed: x["removed"] as? Bool ?? false)
    }
    private func setting(_ v: Any?) -> Expenses.Setting? {
        (v as? J).map { .init(on: $0["on"] as? Bool ?? false, who: .init(rawValue: $0.str("who") ?? "")!, unit: $0.str("unit") ?? "") }
    }
    private func same(_ v: Expenses.Version, _ x: J, _ name: String) {
        XCTAssertEqual(v.id, x.str("id"), name)
        XCTAssertEqual(v.by, x.str("by"), name)
        XCTAssertEqual(v.at, x["at"] as? Int, name)
        XCTAssertEqual(v.now, draft(x), name)
    }

    func testUnits() throws {
        XCTAssertEqual(Expenses.units, try vector("expenses")["units"] as? [String: Int])
    }

    func testRead() throws {
        let l = try vector("expenses").list("read")
        XCTAssertGreaterThan(l.count, 30)
        for r in l {
            let name = r.str("name") ?? "", got = Expenses.version(event(r.dict("event")), people: r["people"] as? [String])
            guard let want = r["version"] as? J else { XCTAssertNil(got, name); continue }
            guard let got else { XCTFail("dropped: " + name); continue }
            same(got, want, name)
        }
    }

    func testHistories() throws {
        let l = try vector("expenses").list("histories")
        XCTAssertFalse(l.isEmpty)
        for h in l {
            let name = h.str("name") ?? "", events = h.list("events").map(event), want = h.list("records")
            // in any order, and the same one twice
            for given in [events, Array(events.reversed()), events + events] {
                let got = Expenses.records(given, people: nil)
                XCTAssertEqual(got.map(\.id), want.map { $0.str("id") ?? "" }, name)
                for (g, w) in zip(got, want) {
                    XCTAssertEqual(g.author, w.str("author"), name)
                    same(g.now, w.dict("now"), name)
                    XCTAssertEqual(g.versions.map(\.id), w.strs("versions"), name)
                    XCTAssertEqual(zip(g.versions, g.versions.dropFirst()).map { Expenses.changes($0.now, $1.now).map(\.rawValue) }, w["history"] as? [[String]] ?? [], name)
                    XCTAssertEqual(g.comments.count, (w["comments"] as? [Any])?.count, name)
                }
            }
        }
    }

    func testSplits() throws {
        for s in try vector("expenses").list("splits") {
            let who = s.list("people").map { (who: $0.str("who") ?? "", weight: $0["weight"] as? Int ?? 0) }
            let got = Expenses.split(s["amount"] as? Int ?? 0, who, first: s.str("first") ?? "")
            XCTAssertEqual(got, s["shares"] is [Any] ? parts(s["shares"]) : nil, s.str("name") ?? "")
        }
    }

    private func payments(_ v: Any?) -> [Expenses.Payment] {
        (v as? [J] ?? []).map { .init(from: $0.str("from") ?? "", to: $0.str("to") ?? "", amount: $0["amount"] as? Int ?? 0) }
    }

    func testAccountsAndSettling() throws {
        let v = try vector("expenses")
        for a in v.list("accounts") {
            let name = a.str("name") ?? "", b = Expenses.balances(Expenses.records(a.list("events").map(event), people: nil))
            XCTAssertEqual(b, a["balances"] as? [String: [String: Int]], name)
            for (u, l) in a.dict("settle") { XCTAssertEqual(Expenses.settle(b[u] ?? [:]), payments(l), name) }
        }
        for s in v.list("settles") { XCTAssertEqual(Expenses.settle(s["balances"] as? [String: Int] ?? [:]), payments(s["payments"]), s.str("name") ?? "") }
    }

    func testSettingsAndSilentCopies() throws {
        let v = try vector("expenses")
        for s in v.list("settings") {
            XCTAssertEqual(Expenses.setting(s.list("events").map(event), people: s["people"] as? [String]), setting(s["setting"]), s.str("name") ?? "")
        }
        for s in v.list("silent") {
            for (who, silent) in s["copies"] as? [String: Bool] ?? [:] {
                XCTAssertEqual(Expenses.copyIsSilent(event(s.dict("event")).ev, to: who), silent, s.str("name") ?? "")
            }
        }
    }

    func testWrite() throws {
        for w in try vector("expenses").list("write") {
            XCTAssertEqual(Expenses.tags(draft(w.dict("draft"))), w["tags"] as? [[String]], w.str("name") ?? "")
        }
    }

    func testWhoMay() throws {
        let v = try vector("expenses")
        for o in v.list("offers") {
            let p = o.dict("payment")
            XCTAssertEqual(Expenses.maySettle(setting(o["setting"]), .init(from: p.str("from") ?? "", to: p.str("to") ?? "", amount: 1), who: o.strs("who")), o["settle"] as? Bool, o.str("name") ?? "")
        }
        func steward(_ x: J) -> Bool { x["steward"] as? Bool ?? false }
        for r in v.list("rights") {
            let name = r.str("name") ?? "", s = setting(r["setting"]), author = r.dict("author"), viewer = r.dict("viewer")
            guard let x = Expenses.records(r.list("events").map(event), people: nil).first else { XCTFail(name); continue }
            XCTAssertEqual(Expenses.isMarked(s, steward: steward(author), x, who: author.strs("who")), r["marked"] as? Bool, name)
            XCTAssertEqual(Expenses.mayChange(s, steward: steward(viewer), x, who: viewer.strs("who")), r["change"] as? Bool, name)
        }
        for c in v.list("changes") {
            let name = c.str("name") ?? "", viewer = c.dict("viewer")
            guard let x = Expenses.records(c.list("events").map(event), people: nil).first else { XCTFail(name); continue }
            XCTAssertEqual(Expenses.mayBecome(setting(c["setting"]), steward: steward(viewer), x, draft(c.dict("draft")), who: viewer.strs("who")), c["allowed"] as? Bool, name)
        }
    }
}
