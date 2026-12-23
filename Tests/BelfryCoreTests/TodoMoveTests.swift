import XCTest
@testable import BelfryCore

// CH-109, a to-do moved to another place: vectors/todo-move.json = open-belfry/chat feed17c (sha256 1fe6fb04…)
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
                                   files: (t["files"] as? [[String]]) ?? [], assignee: t["assignee"] as? String, done: t["done"] as? Bool ?? false, everybody: t["everybody"] as? Bool ?? false,
                                   movedFrom: from, from: place(c.dict("from")), to: place(c.dict("to"))) { readers.contains($0) }
            XCTAssertEqual(p.first, c.str("first"), name)
            let n = c.dict("new_2100")
            XCTAssertEqual(p.content, n.str("content"), name)
            XCTAssertEqual(p.tags, n["tags"] as? [[String]], name)
            let state: [TodoMove.Carried] = c.list("state").map { $0.str("action") != "assign" ? .done : $0["each"] as? Bool == true ? .everybody : .assign($0.str("who") ?? "") }
            XCTAssertEqual(p.state, state, name)
            XCTAssertEqual(p.old(newId), c["old_2101"] as? [[String]], name)
        }
    }

    /// The same rule in a channel (h + t tags): the earliest valid moved wins, what is dated after
    /// it (a done, a comment, an edit, the author's delete) is ignored, the same second still counts.
    func testAChannelsToDoMoved() throws {
        let a = String(repeating: "a", count: 64), b = String(repeating: "b", count: 64), new = String(repeating: "c", count: 64)
        func ev(_ pk: String, _ kind: Int, _ at: Int, _ tags: [Tag], _ c: String = "") -> NostrEvent {
            NostrEvent(id: Crypto.sha256("\(pk)\(kind)\(at)\(tags)\(c)").hex, pubkey: pk, createdAt: at, kind: kind, tags: tags, content: c)
        }
        let task = ev(a, 2100, 100, Actions.taskTags("g"), "Fix the shed door")
        let base = Actions.taskTags("g") + [["e", task.id]]
        let assign = ev(a, 2101, 110, base + [["action", "assign"], ["p", b]])
        let bad = ev(b, 2101, 120, base + [["action", "moved"], ["moved-to", "h:garden", ""]])
        let moved = ev(b, 2101, 130, base + [["action", "moved"], ["moved-to", "h:garden", new]])
        let sameSecond = ev(a, 2103, 130, base, "Still here")
        let late = [ev(a, 2103, 131, base, "Too late"), ev(b, 2101, 140, base + [["action", "done"]]),
                    ev(a, 1010, 150, base + [["k", "2100"]], "Another title"), ev(a, 2101, 160, base + [["action", "delete"]]),
                    ev(a, 2101, 170, base + [["action", "moved"], ["moved-to", "", ""]])]
        var d = Derive(events: [task, assign, bad], me: a)
        XCTAssertNil(try XCTUnwrap(d.tasks("g").first).moved, "a moved without a valid moved-to changes nothing")
        d = Derive(events: [task, assign, bad, moved, sameSecond] + late, me: a)
        XCTAssertTrue(d.tasks("g").isEmpty, "a moved to-do leaves the place's lists")
        let t = try XCTUnwrap(d.tasksWithMoved("g").first, "the to-do stays, read-only")
        XCTAssertEqual(t.moved, TodoMoved(by: b, at: 130, place: "h:garden", id: new))
        XCTAssertEqual(t.title, "Fix the shed door")
        XCTAssertFalse(t.done)
        XCTAssertEqual(t.assignee, b)
        XCTAssertEqual(t.comments.map(\.text), ["Still here"])
        // the new place's 2100 names where it came from; an invalid moved-from is an ordinary to-do
        let arrived = ev(b, 2100, 131, Actions.taskTags("h2") + [["moved-from", "h:g", task.id]], "Fix the shed door")
        let odd = ev(b, 2100, 132, Actions.taskTags("h2") + [["moved-from", "g", task.id]], "Odd")
        d = Derive(events: [arrived, odd], me: a)
        XCTAssertEqual(d.tasks("h2").map(\.movedFrom), [TodoMovedFrom(place: "h:g", first: task.id), nil])
    }

    /// A move between two channels through the outbox: the new 2100, its state, then the old
    /// place's "moved", which names the new to-do by the id it was sent as.
    func testMoveThroughTheOutbox() async throws {
        let db = try Database(path: NSTemporaryDirectory() + "belfry-test-\(UUID().uuidString).sqlite")
        let me = try LocalSigner(secret: Keys.generateSecret())
        let e = SyncEngine(config: .defaults(domain: "example.org"), db: db, signer: me, localOnly: true,
                           attachmentsDir: URL(fileURLWithPath: NSTemporaryDirectory()))
        func settle() async throws {
            for _ in 0..<100 where !e.outboxItems().isEmpty {
                await e.flush()
                try await Task.sleep(nanoseconds: 50_000_000)
            }
            XCTAssertTrue(e.outboxItems().isEmpty)
        }
        let other = String(repeating: "b", count: 64)
        e.enqueue(Actions.addTask("g", title: "Fix the shed door"))
        try await settle()
        let old = try XCTUnwrap(Derive(events: e.snapshot(), me: me.pubkey).tasks("g").first)
        let p = TodoMove.parts(id: old.id, title: old.title, due: nil, description: nil, files: [], assignee: other, done: true, movedFrom: nil,
                               from: .group(id: "g", open: true), to: .group(id: "garden", open: true)) { _ in true }
        let new = e.enqueue(Actions.movedIn(p, to: "garden"))
        for s in p.state { e.enqueue(Actions.carried(s, to: "garden", task: new)) }
        e.enqueue(Actions.movedAway(p, from: "g", new: new))
        try await settle()
        let sent = e.snapshot()
        XCTAssertFalse(sent.contains { ev in ev.tags.contains { $0.first == SyncEngine.afterTag || $0.contains { $0.hasPrefix("local-") } } }, "nothing local is sent")
        let d = Derive(events: sent, me: me.pubkey)
        let arrived = try XCTUnwrap(d.tasks("garden").first)
        XCTAssertEqual(arrived.title, "Fix the shed door")
        XCTAssertEqual(arrived.movedFrom, TodoMovedFrom(place: "h:g", first: old.id))
        XCTAssertEqual(arrived.assignee, other)
        XCTAssertTrue(arrived.done)
        XCTAssertTrue(d.tasks("g").isEmpty)
        let gone = try XCTUnwrap(d.tasksWithMoved("g").first)
        XCTAssertEqual(gone.moved?.place, "h:garden")
        XCTAssertEqual(gone.moved?.id, arrived.id)
        // the carried assign and done say nothing in the new to-do's own feed
        XCTAssertEqual(d.todoLines("garden", arrived.id).count, 1)
        // a private place is not named: the old place's line reads "Moved"
        let q = TodoMove.parts(id: old.id, title: old.title, due: nil, description: nil, files: [], assignee: nil, done: false, movedFrom: nil,
                               from: .group(id: "g", open: true), to: .group(id: "board", open: false)) { _ in true }
        XCTAssertEqual(Actions.movedAway(q, from: "g", new: "local-1").tags.first { $0.first == "moved-to" }, ["moved-to", "", ""])
        XCTAssertEqual(Actions.carried(.everybody, to: "garden", task: "x").tags, [["e", "x"], ["action", "assign"], ["each", "1"], ["moved", "1"]] + Actions.taskTags("garden"))
    }
}

final class MediaSourceTests: XCTestCase {
    /// UI-103: the viewer finds who posted a picture and where, from its address.
    func testWhereAPictureWasPosted() {
        let a = String(repeating: "a", count: 64)
        func ev(_ n: Int, _ kind: Int, _ tags: [Tag], _ c: String = "") -> NostrEvent {
            NostrEvent(id: String(format: "%064x", n), pubkey: a, createdAt: 100 + n, kind: kind, tags: tags, content: c)
        }
        let msg = ev(1, 9, [["h", "g"], ["imeta", "url https://x.example/a.jpg", "m image/jpeg"]], "Look https://x.example/a.jpg")
        let todo = ev(2, 2100, Actions.taskTags("g") + [["imeta", "url https://x.example/b.jpg", "m image/jpeg"]], "Fix the door")
        let comment = ev(3, 2103, Actions.taskTags("g") + [["e", todo.id], ["imeta", "url https://x.example/c.jpg", "m image/jpeg"]], "Like this")
        let d = Derive(events: [msg, todo, comment], me: a)
        XCTAssertEqual(d.mediaSource("https://x.example/a.jpg"), MediaSource(by: a, at: 101, group: "g", message: msg.id, todo: nil))
        XCTAssertEqual(d.mediaSource("https://x.example/b.jpg"), MediaSource(by: a, at: 102, group: "g", message: nil, todo: todo.id))
        XCTAssertEqual(d.mediaSource("https://x.example/c.jpg")?.todo, todo.id)
        XCTAssertNil(d.mediaSource("https://x.example/none.jpg"))
        XCTAssertNil(d.mediaSource(""))
    }
}
