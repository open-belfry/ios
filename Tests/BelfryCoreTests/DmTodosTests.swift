import XCTest
@testable import BelfryCore

// To-dos in any private conversation (CH-103, encrypted.md §30b): vectors/dm-todos.json =
// open-belfry/chat main bc6d58d (belfry-webapp, src/core/convtodos.ts; due dates added), unchanged.
final class DmTodosTests: XCTestCase {
    private func runSteps(_ section: [String: Any]) throws {
        let people = section.strs("people")
        var seen = [NostrEvent]()
        for step in section.list("steps") {
            let name = step.str("name") ?? ""
            let r = try event(step["rumor"])
            XCTAssertEqual(r.computedId, r.id, name)
            XCTAssertEqual(ConvTodos.dropWhy(r, people: people) == nil, step["drop"] is NSNull || step["drop"] == nil, name)
            seen.append(r)
            let list = ConvTodos.fold(seen, people: people)
            let target = r.kind == 2100 ? r.id : (r.tag("e") ?? "")
            let t = list.first { $0.id == target }
            if let after = step["after"] as? [String: Any] {
                let t = try XCTUnwrap(t, name)
                XCTAssertEqual(t.title, after.str("title"), name)
                XCTAssertEqual(t.done, after["done"] as? Bool, name)
                XCTAssertEqual(t.assignee, after["assignee"] as? String, name)
                XCTAssertEqual(t.comments.count, (after["comments"] as? NSNumber)?.intValue, name)
                XCTAssertEqual(t.due, (after["due"] as? NSNumber)?.intValue, name)
            } else {
                XCTAssertNil(t, name)
            }
            let h = step.dict("header")
            XCTAssertEqual(ConvTodos.state(list), ConvTodos.State(open: h.int("open") ?? -1, assigned: h.int("assigned") ?? -1, done: h.int("done") ?? -1), name)
            // any order of arrival folds the same
            XCTAssertEqual(ConvTodos.fold(seen.reversed(), people: people), list, name)
        }
    }

    func testOneToOne() throws { try runSteps(try vector("dm-todos").dict("one_to_one")) }
    func testGroup() throws { try runSteps(try vector("dm-todos").dict("group")) }

    func testDrops() throws {
        let d = try vector("dm-todos").dict("drop")
        let people = d.strs("people")
        let cases = d.list("cases")
        XCTAssertEqual(cases.count, 9)
        for c in cases {
            let r = try event(c["rumor"])
            XCTAssertEqual(r.computedId, r.id, c.str("why") ?? "")
            XCTAssertNotNil(ConvTodos.dropWhy(r, people: people), c.str("why") ?? "")
            XCTAssertTrue(ConvTodos.fold([r], people: people).isEmpty, c.str("why") ?? "")
        }
    }

    func testSilentPerCopy() throws {
        let s = try vector("dm-todos").dict("silent")
        for c in s.list("cases") {
            let r = try event(c["rumor"])
            for (who, silent) in c.dict("copies") {
                XCTAssertEqual(ConvTodos.silentCopy(r, recipient: who), silent as? Bool, "\(c.str("name") ?? "") → \(who.prefix(6))")
            }
        }
    }

    /// The feed's lines: kept steps only, none of a deleted to-do, no comments, in date order.
    func testSteps() throws {
        for key in ["one_to_one", "group"] {
            let sec = try vector("dm-todos").dict(key), people = sec.strs("people")
            let rumors = try sec.list("steps").map { try event($0["rumor"]) }
            let live = Set(ConvTodos.fold(rumors, people: people).map(\.id))
            let steps = ConvTodos.steps(rumors.reversed(), people: people)
            // a section whose to-dos end deleted has no lines at all
            XCTAssertEqual(steps.isEmpty, live.isEmpty, key)
            XCTAssertEqual(steps.map(\.at), steps.map(\.at).sorted(), key)
            for st in steps {
                XCTAssertTrue(live.contains(st.task), key)
                XCTAssertNotEqual(st.verb, "delete", key)
                XCTAssertTrue(people.contains(st.who), key)
            }
            XCTAssertEqual(steps.filter { $0.verb == "made" }.count, live.count, key)
        }
    }

    /// A due date: ["due", <unix seconds>] on the 2100, read with the channel's rule (§30b; a vector
    /// case is coming from the web).
    func testDue() throws {
        let o = try vector("dm-todos").dict("one_to_one"), people = o.strs("people")
        let me = try event(o.list("steps")[0]["rumor"]).pubkey
        let r = ConvTodos.create(title: "Water on Sunday", people: people, me: me, at: 1_800_000_000, due: 1_800_100_000)
        XCTAssertNil(ConvTodos.dropWhy(r, people: people))
        XCTAssertEqual(ConvTodos.fold([r], people: people).first?.due, 1_800_100_000)
        let bad = GiftWrap.rumor(kind: 2100, pubkey: me, tags: ConvTodos.tags(people, [["due", "soon"]]), content: "x", createdAt: 1_800_000_000)
        XCTAssertNil(ConvTodos.fold([bad], people: people).first?.due)
        for v in ["+5", "-5", "0", "1.5", ""] {
            let r = GiftWrap.rumor(kind: 2100, pubkey: me, tags: ConvTodos.tags(people, [["due", v]]), content: "x", createdAt: 1_800_000_000)
            XCTAssertNil(ConvTodos.fold([r], people: people).first?.due, v)
        }
        XCTAssertNil(ConvTodos.create(title: "x", people: people, me: me, at: 1).tags.first { $0.first == "due" })
    }

    /// What this app writes: the same tags (p sorted, then e / action / to) and so the same ids.
    func testWritten() throws {
        let v = try vector("dm-todos")
        let o = v.dict("one_to_one"), people = o.strs("people")
        let steps = try o.list("steps").map { try event($0["rumor"]) }
        let made = ConvTodos.create(title: steps[0].content, people: people, me: steps[0].pubkey, at: steps[0].createdAt)
        XCTAssertEqual(made.id, steps[0].id)
        let assign = ConvTodos.step(made.id, "assign", to: steps[1].tag("to"), people: people, me: steps[1].pubkey, at: steps[1].createdAt)
        XCTAssertEqual(assign.id, steps[1].id)
        let remark = ConvTodos.remark(made.id, text: steps[2].content, people: people, me: steps[2].pubkey, at: steps[2].createdAt)
        XCTAssertEqual(remark.id, steps[2].id)
    }

    /// The top bar's Start / Stop working on it (todo-column/todo-who-mine): only the one it is on
    /// starts or stops; given to me, it is up next until I start.
    func testWorkingAndIdle() throws {
        let o = try vector("dm-todos").dict("one_to_one"), people = o.strs("people")
        let a = people[0], b = people[1]
        let made = ConvTodos.create(title: "Water the beds", people: people, me: a, at: 100)
        func on(_ more: [NostrEvent]) -> TodoTask? { ConvTodos.fold([made] + more, people: people).first }
        let give = ConvTodos.step(made.id, "assign", to: b, people: people, me: a, at: 110)
        XCTAssertEqual(on([give])?.claimed, false)
        let start = ConvTodos.step(made.id, "working", people: people, me: b, at: 120)
        XCTAssertEqual(on([give, start])?.claimed, true)
        XCTAssertEqual(on([give, start])?.assignee, b)
        // someone else's start changes nothing
        XCTAssertEqual(on([give, ConvTodos.step(made.id, "working", people: people, me: a, at: 120)])?.claimed, false)
        let stop = ConvTodos.step(made.id, "idle", people: people, me: b, at: 130)
        XCTAssertEqual(on([give, start, stop])?.claimed, false)
        XCTAssertEqual(on([give, start, stop])?.assignee, b)
    }

    /// Personal to-dos are the conversation of one: personal-todos.json folds the same through ConvTodos.
    func testPersonalIsAConversationOfOne() throws {
        let v = try vector("personal-todos")
        let me = try XCTUnwrap(v.str("me"))
        let rumors = try v.list("steps").map { try event($0["rumor"]) }
        XCTAssertEqual(ConvTodos.fold(rumors, people: [me]), PersonalTodos.fold(rumors, me: me))
        for d in v.list("drop") { XCTAssertNotNil(ConvTodos.dropWhy(try event(d["rumor"]), people: [me])) }
    }

    /// CH-85 in a conversation: from four in a row, by one person, with one verb, on one day.
    func testRunsOfStepsFoldFromFour() {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!
        let noon = 1_790_000_000 / 86400 * 86400 + 43200
        func step(_ i: Int, _ who: String = "ben", _ verb: String = "done", at: Int? = nil) -> ConvTodos.Step? {
            ConvTodos.Step(id: "\(i)", who: who, verb: verb, task: "t\(i)", title: "T\(i)", to: nil, at: at ?? noon + i)
        }
        func sizes(_ rows: [ConvTodos.Step?]) -> [Int] { ConvTodos.runs(rows, calendar: utc) { $0 }.map(\.count) }
        XCTAssertEqual(sizes((0..<3).map { step($0) }), [1, 1, 1], "three stay")
        XCTAssertEqual(sizes((0..<5).map { step($0) }), [5])
        XCTAssertEqual(sizes([step(0), step(1), nil, step(2), step(3)]), [1, 1, 1, 1, 1], "a message in between")
        XCTAssertEqual(sizes((0..<4).map { step($0) } + (4..<8).map { step($0, "ana") }), [4, 4])
        XCTAssertEqual(sizes([step(0), step(1), step(2, "ben", "claim"), step(3)]), [1, 1, 1, 1])
        XCTAssertEqual(sizes((0..<2).map { step($0) } + (2..<4).map { step($0, at: noon + 86400 + $0) }), [1, 1, 1, 1], "another day")
        XCTAssertEqual(ConvTodos.runWords("done", 5), "marked 5 to-dos done")
    }
}
