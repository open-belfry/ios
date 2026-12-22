import XCTest
@testable import BelfryCore

// CH-109, a to-do moved to another place: vectors/todo-move.json = open-belfry/chat main ff0e949
// (belfry-webapp, src/core/convtodos.ts), unchanged.
final class TodoMoveTests: XCTestCase {
    private func runSteps(_ section: [String: Any]) throws {
        let people = section.strs("people")
        var seen = [NostrEvent]()
        for step in section.list("steps") {
            let name = step.str("name") ?? ""
            let r = try event(step["rumor"])
            XCTAssertEqual(r.computedId, r.id, name)
            // a conversation's to-do is not edited on iPhone yet (kind 1010 there, PARITY): such a
            // rumor is not read at all, which the vector's "ignored after the move" also asks for
            if r.kind != 1010 {
                XCTAssertEqual(ConvTodos.dropWhy(r, people: people) == nil, step["drop"] is NSNull || step["drop"] == nil, name)
            }
            seen.append(r)
            let list = ConvTodos.fold(seen, people: people)
            let target = r.kind == 2100 ? r.id : (r.tag("e") ?? "")
            let after = step.dict("after")
            let t = try XCTUnwrap(list.first { $0.id == target }, name)
            XCTAssertEqual(t.title, after.str("title"), name)
            XCTAssertEqual(t.done, after["done"] as? Bool, name)
            XCTAssertEqual(t.assignee, after["assignee"] as? String, name)
            XCTAssertEqual(t.comments.count, (after["comments"] as? NSNumber)?.intValue, name)
            XCTAssertEqual(t.due, (after["due"] as? NSNumber)?.intValue, name)
            if let m = after["moved"] as? [String: Any] {
                XCTAssertEqual(t.moved, TodoMoved(by: m.str("by") ?? "", at: m.int("at") ?? 0, place: m.str("place") ?? "?", id: m.str("id") ?? "?"), name)
            } else {
                XCTAssertNil(t.moved, name)
            }
            if let f = after["movedFrom"] as? [String: Any] {
                XCTAssertEqual(t.movedFrom, TodoMovedFrom(place: f.str("place") ?? "?", first: f.str("first") ?? ""), name)
            } else {
                XCTAssertNil(t.movedFrom, name)
            }
            // any order of arrival folds the same
            XCTAssertEqual(ConvTodos.fold(seen.reversed(), people: people), list, name)
        }
    }

    func testTheOldPlace() throws { try runSteps(try vector("todo-move").dict("old_place")) }
    func testTheNewPlace() throws { try runSteps(try vector("todo-move").dict("new_place")) }

    func testCarriedStateShowsNoStep() throws {
        let s = try vector("todo-move").dict("new_place")
        let rumors = try s.list("steps").map { try event($0["rumor"]) }
        let steps = ConvTodos.steps(rumors, people: s.strs("people"))
        XCTAssertFalse(steps.contains { $0.verb == "assign" || $0.verb == "done" }, "a 2101 with [moved, 1] is no line")
        XCTAssertTrue(steps.contains { $0.verb == "undone" }, "life goes on in the new place")
    }

    private func place(_ p: [String: Any]) -> TodoMove.Place {
        switch p.str("kind") {
        case "personal": return .personal
        case "group": return .group(id: p.str("id") ?? "", open: p["open"] as? Bool ?? false)
        default: return .conv
        }
    }

    /// What a move sends for each pair of places.
    func testSends() throws {
        let v = try vector("todo-move").dict("sends")
        let newId = v.str("new_id") ?? ""
        let cases = v.list("cases")
        XCTAssertFalse(cases.isEmpty)
        for c in cases {
            let name = c.str("name") ?? ""
            let t = c.dict("todo")
            let readers = Set(c.strs("new_place_readers"))
            let from: TodoMovedFrom? = (t["movedFrom"] as? [String: Any]).map { TodoMovedFrom(place: $0.str("place") ?? "", first: $0.str("first") ?? "") }
            let p = TodoMove.parts(id: t.str("id") ?? "", title: t.str("title") ?? "", due: t.int("due"), description: t.str("description"),
                                   files: (t["files"] as? [[String]]) ?? [], assignee: t["assignee"] as? String, done: t["done"] as? Bool ?? false,
                                   movedFrom: from, from: place(c.dict("from")), to: place(c.dict("to"))) { readers.contains($0) }
            XCTAssertEqual(p.first, c.str("first"), name)
            let n = c.dict("new_2100")
            XCTAssertEqual(p.content, n.str("content"), name)
            XCTAssertEqual(p.tags, n["tags"] as? [[String]], name)
            let state: [TodoMove.Carried] = c.list("state").map { $0.str("action") == "assign" ? .assign($0.str("who") ?? "") : .done }
            XCTAssertEqual(p.state, state, name)
            XCTAssertEqual(p.old(newId), c["old_2101"] as? [[String]], name)
        }
    }
}
