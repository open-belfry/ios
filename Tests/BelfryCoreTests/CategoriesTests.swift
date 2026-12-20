import Foundation
import XCTest
@testable import BelfryCore

// Channel categories (SPEC 19.34, vectors/categories.json).

private func cats(_ v: Any?) -> [ChannelCategory] {
    (v as? [[String: Any]] ?? []).map { ChannelCategory(id: $0.str("id") ?? "", name: $0.str("name") ?? "", channels: $0.strs("channels")) }
}

final class CategoriesTests: XCTestCase {
    func testRead() throws {
        let v = try vector("categories")
        for r in v.list("read") {
            let name = r.str("name") ?? ""
            let got = Categories.arrange(ChannelLayout.parse(r.str("content")), channels: r.strs("channels"))
            let want = cats(r["expected"])
            XCTAssertEqual(got.map(\.id), want.map(\.id), name)
            XCTAssertEqual(got.map(\.name), want.map(\.name), name)
            XCTAssertEqual(got.map(\.channels), want.map(\.channels), name)
            XCTAssertEqual(Categories.shown(got, admin: false, member: false).map(\.id), r.strs("shown_guest"), name)
            XCTAssertEqual(Categories.shown(got, admin: false, member: true).map(\.id), r.strs("shown_member"), name)
            XCTAssertEqual(Categories.shown(got, admin: true).map(\.id), r.strs("shown_admin"), name)
        }
    }

    func testWrite() throws {
        let v = try vector("categories")
        for w in v.list("write") {
            let name = w.str("name") ?? ""
            let got = Categories.encode(cats(w["categories"]), previous: ChannelLayout.parse(w.str("previous")), known: Set(w.strs("known")))
            let want = w.dict("expected")
            XCTAssertEqual(got["order"] as? [String], want.strs("order"), name)
            let gc = got["categories"] as? [[String: Any]] ?? []
            let wc = want.list("categories")
            XCTAssertEqual(gc.count, wc.count, name)
            for (g, x) in zip(gc, wc) {
                XCTAssertEqual(g.str("id"), x.str("id"), name)
                XCTAssertEqual(g.str("name"), x.str("name"), name)
                XCTAssertEqual(g.strs("channels"), x.strs("channels"), name)
            }
            // what was written reads back as the same arrangement
            let back = ChannelLayout.parse(JSON.encode(got))
            XCTAssertEqual(back.categories?.map(\.id), wc.map { $0.str("id") ?? "" }, name)
        }
    }

    func testFlatMoves() throws {
        let v = try vector("categories")
        for f in v.list("flat") {
            let flat = f.strs("flat").compactMap(CategoryRow.init(code:))
            let got = Categories.rebuild(cats(f["categories"]), flat: flat)
            let want = cats(f["expected"])
            XCTAssertEqual(got.map(\.id), want.map(\.id))
            XCTAssertEqual(got.map(\.channels), want.map(\.channels), f.str("name") ?? "")
        }
    }

    func testHelpers() {
        let base = [ChannelCategory(id: "life", name: "Community life", channels: ["a", "b"]),
                    ChannelCategory(id: "making-1234", name: "Making", channels: ["c"]),
                    ChannelCategory(id: "building", name: "Building together", channels: [])]
        XCTAssertEqual(Categories.put("a", in: "making-1234", base).map(\.channels), [["b"], ["c", "a"], []])
        XCTAssertEqual(Categories.put("new", in: "building", base).map(\.channels), [["a", "b"], ["c"], ["new"]])
        XCTAssertEqual(Categories.remove("making-1234", base).map(\.id), ["life", "building"])
        XCTAssertEqual(Categories.remove("making-1234", base).first?.channels, ["a", "b", "c"])
        XCTAssertEqual(Categories.remove("building", base).map(\.id), base.map(\.id), "built-ins stay")
        XCTAssertEqual(Categories.flat(base), [.header("life"), .channel("a"), .channel("b"), .header("making-1234"), .channel("c"), .header("building")])
        let id = Categories.newId("Making & mending!")
        XCTAssertTrue(id.hasPrefix("making-mending-"), id)
        XCTAssertEqual(id.count, "making-mending-".count + 4)
        XCTAssertTrue(Categories.newId("???").hasPrefix("category-"))
    }

    func testDeriveReadsOnlyAdmins() {
        let admin = String(repeating: "b", count: 64), other = String(repeating: "c", count: 64), relay = String(repeating: "d", count: 64)
        var n = 0
        func ev(_ pk: String, _ kind: Int, _ at: Int, _ tags: [Tag], _ content: String = "") -> NostrEvent {
            n += 1
            return NostrEvent(id: String(format: "%064x", 7000 + n), pubkey: pk, createdAt: at, kind: kind, tags: tags, content: content)
        }
        var evs = ["general", "garden", "kitchen", "proposals"].map { ev(relay, 39000, 100, [["d", $0], ["name", $0]]) }
        evs.append(ev(admin, 30078, 200, [["d", "belfry:channel-order"]], #"{"order":["general","kitchen","garden"],"categories":[{"id":"food-aaaa","name":"Food","channels":["kitchen"]}]}"#))
        evs.append(ev(other, 30078, 300, [["d", "belfry:channel-order"]], #"{"order":[],"categories":[{"id":"x-bbbb","name":"X","channels":["garden"]}]}"#))
        let d = Derive(events: evs, me: other, communityAdmins: [admin])
        let c = d.channelCategories()
        XCTAssertEqual(c.map(\.id), ["life", "food-aaaa", "building"])
        XCTAssertEqual(c.map(\.channels), [["garden"], ["kitchen"], ["proposals"]])
        // the flattened order still reads for older clients
        XCTAssertEqual(d.channelOrder(), ["general", "kitchen", "garden"])
    }

    /// The line under the header only for attention (SPEC 19.13, iOS note of 2026-11-17).
    func testAttentionLine() {
        let me = String(repeating: "a", count: 64), other = String(repeating: "c", count: 64), relay = String(repeating: "d", count: 64)
        var n = 0
        func ev(_ pk: String, _ kind: Int, _ at: Int, _ tags: [Tag], _ content: String = "") -> NostrEvent {
            n += 1
            return NostrEvent(id: String(format: "%064x", 8000 + n), pubkey: pk, createdAt: at, kind: kind, tags: tags, content: content)
        }
        let base = [ev(relay, 39000, 100, [["d", "garden"], ["name", "garden"]]), ev(other, 9, 200, [["h", "garden"]], "hello")]
        let calm = Derive(events: base, me: me)
        XCTAssertNil(calm.attentionLine("garden", now: 1000), "normal times: no line")
        XCTAssertEqual(calm.attentionLine("garden", now: 1000, topic: "seeds")?.icon, .topic)
        let task = ev(other, 2100, 300, Actions.addTask("garden", title: "Water the beds").tags, "Water the beds")
        // board channels/header-todos: the total, and the parts under it
        let free = Derive(events: base + [task], me: me)
        XCTAssertEqual(free.attentionLine("garden", now: 1000)?.icon, .todo)
        XCTAssertEqual(free.attentionLine("garden", now: 1000)?.action, .todos)
        XCTAssertEqual(free.attentionLine("garden", now: 1000)?.bold, "1 to-do")
        XCTAssertEqual(free.attentionLine("garden", now: 1000)?.detail, "1 unclaimed")
        func act(_ pk: String, _ at: Int, _ t: NostrEvent, _ action: String) -> NostrEvent { ev(pk, 2101, at, Actions.taskAction("garden", taskId: t.id, action: action).tags) }
        let t2 = ev(other, 2100, 301, Actions.addTask("garden", title: "Fix the door").tags, "Fix the door")
        let t3 = ev(other, 2100, 302, Actions.addTask("garden", title: "Order compost").tags, "Order compost")
        let t4 = ev(other, 2100, 303, Actions.addTask("garden", title: "Sweep the hall").tags, "Sweep the hall")
        let t5 = ev(other, 2100, 304, Actions.addTask("garden", title: "Old one").tags, "Old one")
        let given = ev(other, 2101, 420, [["e", t4.id], ["action", "assign"], ["p", me]] + Actions.taskTags("garden"))
        let many = base + [task, t2, t3, t4, t5,
                           act(other, 400, t2, "claim"),                         // in progress
                           act(me, 410, t3, "claim"), act(me, 430, t3, "idle"),   // put down
                           given,                                                // given to me, not started
                           act(other, 450, t5, "done"),                          // closed before today
                           act(other, 950, task, "done")]                        // closed today
        let d = Derive(events: many, me: me)
        Derive.todoUpNext = false
        XCTAssertEqual(d.todoCounts("garden", dayStart: 900), TodoCounts(unclaimed: 2, upNext: 0, inProgress: 1, closedToday: 1))
        XCTAssertEqual(d.todoLine("garden", now: 1000, dayStart: 900)?.bold, "4 to-dos")
        XCTAssertEqual(d.todoLine("garden", now: 1000, dayStart: 900)?.detail, "2 unclaimed, 1 in progress, 1 closed today")
        Derive.todoUpNext = true
        XCTAssertEqual(d.todoCounts("garden", dayStart: 900).parts, "2 up next, 1 in progress, 1 closed today")
        Derive.todoUpNext = false
        // working again after putting it down: in progress
        let again = Derive(events: many + [act(me, 960, t3, "working")], me: me)
        XCTAssertEqual(again.todoCounts("garden", dayStart: 900).inProgress, 2)
        // every part at 0: no line
        let old = Derive(events: base + [task, act(other, 450, task, "done")], me: me)
        XCTAssertNil(old.todoLine("garden", now: 1000, dayStart: 900))
        XCTAssertEqual(TodoCounts(unclaimed: 0, upNext: 0, inProgress: 0, closedToday: 1).parts, "1 closed today")
        XCTAssertEqual(TodoCounts(unclaimed: 58, upNext: 0, inProgress: 8, closedToday: 1).short, "1/67 done, 8 in progress")
        XCTAssertEqual(TodoCounts(unclaimed: 2, upNext: 1, inProgress: 0, closedToday: 0).short, "0/3 done")
        XCTAssertEqual(TodoCounts().short, "")
    }
}

