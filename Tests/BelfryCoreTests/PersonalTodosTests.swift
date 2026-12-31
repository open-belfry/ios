import XCTest
@testable import BelfryCore

// Personal to-dos (CH-102, encrypted.md §30): vectors/personal-todos.json = open-belfry/chat
// main 0b0c290 (belfry-webapp), unchanged.
final class PersonalTodosTests: XCTestCase {
    func testSteps() throws {
        let v = try vector("personal-todos")
        let me = try XCTUnwrap(v.str("me"))
        var seen = [NostrEvent]()
        for step in v.list("steps") {
            let r = try event(step["rumor"])
            XCTAssertEqual(r.computedId, r.id, step.str("name") ?? "")
            XCTAssertTrue(PersonalTodos.keep(r, me: me), step.str("name") ?? "")
            seen.append(r)
            let list = PersonalTodos.fold(seen, me: me)
            XCTAssertEqual(list.count, 1, step.str("name") ?? "")
            let t = try XCTUnwrap(list.first)
            let after = step.dict("after")
            XCTAssertEqual(t.title, after.str("title"))
            XCTAssertEqual(t.done, after["done"] as? Bool)
            XCTAssertEqual(t.assignee, after["assignee"] as? String, step.str("name") ?? "")
            XCTAssertEqual(t.comments.count, (after["comments"] as? NSNumber)?.intValue)
            // any order of arrival folds the same
            let shuffled = PersonalTodos.fold(seen.reversed(), me: me)
            XCTAssertEqual(shuffled.first?.done, t.done)
        }
    }

    func testDrops() throws {
        let v = try vector("personal-todos")
        let me = try XCTUnwrap(v.str("me"))
        let drops = v.list("drop")
        XCTAssertEqual(drops.count, 3)
        for d in drops {
            let r = try event(d["rumor"])
            XCTAssertFalse(PersonalTodos.keep(r, me: me), d.str("why") ?? "")
            XCTAssertTrue(PersonalTodos.fold([r], me: me).isEmpty, d.str("why") ?? "")
        }
    }

    /// What this app writes has the vectors' shape: p = me only, no h, no t; e to the 2100.
    func testWritten() throws {
        let v = try vector("personal-todos")
        let me = try XCTUnwrap(v.str("me"))
        let steps = v.list("steps")
        let made = PersonalTodos.create(title: "Renew the passport", me: me, at: 1797400000)
        XCTAssertEqual(made.id, try event(steps[0]["rumor"]).id)
        let done = PersonalTodos.action(made.id, "done", me: me, at: 1797400180)
        XCTAssertEqual(done.id, try event(steps[3]["rumor"]).id)
        let c = PersonalTodos.comment(made.id, text: "The photo booth at the station takes cards", me: me, at: 1797400120)
        XCTAssertEqual(c.id, try event(steps[2]["rumor"]).id)
        for r in [made, done, c] { XCTAssertTrue(PersonalTodos.keep(r, me: me)) }
        // a due date from the start (the round plus), read back; a channel's has the same tag
        let due = PersonalTodos.create(title: "Pay the rent", me: me, at: 1797400000, due: 1797500000)
        XCTAssertTrue(PersonalTodos.keep(due, me: me))
        XCTAssertEqual(PersonalTodos.fold([due], me: me).first?.due, 1797500000)
        XCTAssertTrue(Actions.addTask("garden", title: "Water", due: 1797500000).tags.contains(["due", "1797500000"]))
        XCTAssertFalse(Actions.addTask("garden", title: "Water").tags.contains { $0.first == "due" })
        // deleting takes it away
        let del = PersonalTodos.action(made.id, "delete", me: me, at: 1797400300)
        XCTAssertTrue(PersonalTodos.fold([made, del], me: me).isEmpty)
    }
}
