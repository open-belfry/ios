import XCTest
@testable import BelfryCore

/// Today's Latest activity (UI-94, UI-111).
final class LatestActivityTests: XCTestCase {
    let me = String(repeating: "a", count: 64), ben = String(repeating: "b", count: 64), relay = String(repeating: "f", count: 64)
    let now = 1_790_000_000
    private var n = 0
    private func ev(_ pk: String, _ kind: Int, _ at: Int, _ tags: [Tag], _ c: String = "") -> NostrEvent {
        n += 1
        return NostrEvent(id: String(format: "%064x", n), pubkey: pk, createdAt: at, kind: kind, tags: tags, content: c)
    }
    private func world(_ said: [NostrEvent]) -> Derive {
        let g = [
            ev(relay, 39000, now - 90_000, [["d", "one"], ["name", "one"]]), ev(relay, 39002, now - 90_000, [["d", "one"], ["p", me], ["p", ben]]),
            ev(relay, 39000, now - 90_000, [["d", "shut"], ["name", "shut"], ["closed"], ["private"]]), ev(relay, 39002, now - 90_000, [["d", "shut"], ["p", ben]]),
        ]
        return Derive(events: g + said, me: me)
    }

    func testOneRowPerPersonKindAndPlaceWithinAnHour() {
        let todos = (0..<3).map { ev(ben, 2100, now - 600 - $0 * 60, [["h", "one"]], "Secret words \($0)") }
        let d = world(todos + [
            ev(ben, 9, now - 100, [["h", "one"]], "hello"),
            ev(me, 9, now - 90, [["h", "one"]], "hi"),
            ev(ben, 9, now - 9000, [["h", "one"]], "long before"),
            ev(ben, 2101, now - 50, [["h", "one"], ["e", todos[0].id], ["action", "assign"], ["p", me]]),
            ev(ben, 2101, now - 40, [["h", "one"], ["e", todos[0].id], ["action", "working"]]),
        ])
        let rows = d.latestActivity(limit: 10, now: now)
        XCTAssertEqual(rows.map(\.did), [.assigned, .posted, .posted, .addedTodo, .posted])
        XCTAssertEqual(rows.map(\.count), [1, 1, 1, 3, 1])
        XCTAssertEqual(rows.map(\.who), [ben, me, ben, ben, ben])
        XCTAssertEqual(rows[0].words(to: "Sam"), "assigned Sam")
        XCTAssertEqual(rows[3].words(to: nil), "added 3 to-dos")
        XCTAssertEqual(d.latestActivity(limit: 2, now: now).count, 2)
    }

    func testTheBelfryItselfIsNotNews() {
        let belfry = String(repeating: "c", count: 64)
        let said = (0..<8).map { ev(belfry, 1111, now - 100 - $0, [["h", "one"]], "check \($0)") } + [ev(ben, 9, now - 200, [["h", "one"]], "hello")]
        let g = [ev(relay, 39000, now - 90_000, [["d", "one"], ["name", "one"]]), ev(relay, 39002, now - 90_000, [["d", "one"], ["p", me], ["p", ben], ["p", belfry]])]
        var ctx = WorldContext(me: me)
        ctx.belfryKey = belfry
        XCTAssertEqual(Derive(events: g + said, context: ctx).latestActivity(limit: 10, now: now).map(\.who), [ben])
    }

    func testTheTestsPlacesAreNoNews() {
        let agent = String(repeating: "d", count: 64)
        let places = ["tests", "pod-tests-1a2b", "pod-testers-9c9c", "one"].flatMap { h in
            [ev(relay, 39000, now - 90_000, [["d", h], ["name", h]]), ev(relay, 39002, now - 90_000, [["d", h], ["p", me], ["p", ben], ["p", agent]]),
             ev(agent, 9, now - 100, [["h", h]], "a check"), ev(ben, 9, now - 50, [["h", h]], "looking")]
        }
        let rows = Derive(events: places, me: me).latestActivity(limit: 10, now: now)
        XCTAssertEqual(Set(rows.map(\.group)), ["pod-testers-9c9c", "one"])
        XCTAssertTrue(rows.contains { $0.who == agent }, "other agents' doings stay")
    }

    func testOnlyWhatICanRead() {
        let d = world([ev(ben, 9, now - 10, [["h", "shut"]], "not for me"), ev(ben, 9, now - 20, [["h", "unknown"]], "no such place"),
                       ev(ben, 9, now - 40 * 86_400, [["h", "one"]], "too long ago")])
        XCTAssertTrue(d.latestActivity(limit: 10, now: now).isEmpty)
    }
}
