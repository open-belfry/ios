import XCTest
@testable import BelfryCore

// vectors/activity.json (SPEC 19.71): which to-do events get a line, the words, folding, the
// reaction's k. Shared with Android and the web.

final class ActivityVectorTests: XCTestCase {
    static let verbs = ["made": Activity.madeTodo, "took": Activity.took, "gave": Activity.gave, "done": Activity.finished,
                        "going": Activity.going, "maybe": Activity.maybe, "voted": Activity.voted]

    func testVectors() throws {
        let v = try vector("activity")
        let ids = Dictionary(uniqueKeysWithValues: ActivityVectorTests.verbs.map { ($0.value, $0.key) })
        for c in v["todo_lines"] as? [[String: Any]] ?? [] {
            let got = ActivityRules.todoVerb(kind: c["kind"] as? Int ?? 0, action: c["action"] as? String, p: c["p"] as? String)
            XCTAssertEqual(got.flatMap { ids[$0] }, c["expect"] as? String, "\(c)")
        }
        for c in v["words"] as? [[String: Any]] ?? [] {
            let verb = ActivityVectorTests.verbs[c.str("verb") ?? ""]!
            let title = c.str("title") ?? ""
            let w = ActivityRules.words(verb: verb, title: title, to: c.str("to"))
            XCTAssertEqual((c.str("who") ?? "") + w.before + title + w.after, c.str("line"))
        }
        for c in v["run_words"] as? [[String: Any]] ?? [] {
            let n = c["n"] as? Int ?? 0
            let join = c.str("kind") == "join"
            let rows = (0..<n).map { i -> FeedRow in
                join ? FeedRow(item: .join(GuestJoin(id: "j\(i)", pubkey: "p\(i)", by: nil, at: i)), newDay: false, first: false)
                     : FeedRow(item: .action(Activity(id: "a\(i)", at: i, who: "w", verb: ActivityVectorTests.verbs[c.str("verb") ?? ""]!, title: "t", item: .todo("a\(i)"))), newDay: false, first: false)
            }
            guard case .run(let r) = ActivityRuns.fold(rows).first else { XCTFail("\(c)"); continue }
            let w = ActivityRuns.words(r)
            XCTAssertEqual((c.str("who") ?? "") + w.lead + w.count + w.tail, c.str("line"))
            XCTAssertEqual(w.count, c.str("bold"))
        }
        for c in v["fold"] as? [[String: Any]] ?? [] {
            var rows = [FeedRow]()
            for (i, f) in (c["feed"] as? [[String: Any]] ?? []).enumerated() {
                let day = f["new_day"] as? Bool ?? false
                switch f.str("t") {
                case "join": rows.append(FeedRow(item: .join(GuestJoin(id: "j\(i)", pubkey: f.str("who") ?? "", by: nil, at: i)), newDay: day, first: false))
                case "line": rows.append(FeedRow(item: .action(Activity(id: "a\(i)", at: i, who: f.str("who") ?? "", verb: ActivityVectorTests.verbs[f.str("verb") ?? ""]!, title: "t", item: .todo("a\(i)"))), newDay: day, first: false))
                default:
                    // a message: anything that never folds (an answer line of an event's own chat here)
                    var a = Activity(id: "m\(i)", at: i, who: "x", verb: "", title: "t", item: .event("e"))
                    a.own = .accepted
                    rows.append(FeedRow(item: .action(a), newDay: day, first: false))
                }
            }
            let got = ActivityRuns.fold(rows).map { e -> String in if case .run(let r) = e { return "run:\(r.count)" } else { return "row" } }
            XCTAssertEqual(got, c.strs("expect"), c.str("name") ?? "")
        }
        let k = v.dict("reaction").dict("k")
        for (id, verb) in ActivityVectorTests.verbs {
            let item: ActivityItem = verb == Activity.going || verb == Activity.maybe ? .event("e") : verb == Activity.voted ? .proposal("p") : .todo("t")
            XCTAssertEqual(ActivityRuns.eventKind(Activity(id: "x", at: 0, who: "a", verb: verb, title: "", item: item)), k[id] as? Int, id)
        }
    }
}
