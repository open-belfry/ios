import Foundation
import XCTest
@testable import BelfryCore

/// A link to something this phone does not hold: a relay that has it, one that hasn't, one that is
/// silent (`queryPaged` gives nil for it, and for one we are not signed in at).
final class RefFinderTests: XCTestCase {
    private let ben = String(repeating: "b", count: 64)
    private var n = 0
    private func ev(_ kind: Int, _ tags: [Tag], _ c: String = "") -> NostrEvent {
        n += 1
        return NostrEvent(id: String(format: "%064x", 5000 + n), pubkey: ben, createdAt: 1_790_000_000 + n, kind: kind, tags: tags, content: c)
    }
    /// A relay that answers completely from LIST, by the filters it is asked.
    private func relay(_ list: [NostrEvent], asked: Box<Int>? = nil) -> RefFinder {
        RefFinder { filters in
            asked?.value += 1
            return list.filter { e in
                filters.contains { f in
                    f.allSatisfy { key, v in
                        let want = v as? [String] ?? []
                        switch key {
                        case "ids": return want.contains(e.id)
                        case "kinds": return (v as? [Int] ?? []).contains(e.kind)
                        default: return e.tags.contains { $0.count > 1 && "#" + $0[0] == key && want.contains($0[1]) }
                        }
                    }
                }
            }
        }
    }

    func testARelayThatHasIt() async {
        let said = ev(9, [["h", "crew"]], "The beans are up"), other = ev(9, [["h", "crew"]], "Something else")
        let reply = ev(1111, [["h", "crew"], ["E", said.id], ["e", said.id]], "And I water them")
        let edit = ev(1010, [["h", "crew"], ["e", said.id]], "The beans are up!")
        let got = await relay([said, other, reply, edit]).find(group: "crew", id: said.id)
        XCTAssertEqual(got.found, .found)
        XCTAssertEqual(Set(got.events.map(\.id)), [said.id, reply.id, edit.id], "with its replies and what was done to it, nothing else")
        // a link to the reply: its thread comes too
        let asked = Box(0)
        let r = await relay([said, other, reply, edit], asked: asked).find(group: "crew", id: reply.id)
        XCTAssertEqual(r.found, .found)
        XCTAssertTrue(r.events.contains { $0.id == said.id }, "a reply without its thread can't be shown")
        XCTAssertEqual(asked.value, 2)
    }

    func testARelayThatHasNot() async {
        let elsewhere = ev(9, [["h", "other"]], "In another group")
        let id = elsewhere.id
        let got = await relay([elsewhere]).find(group: "crew", id: id)
        XCTAssertEqual(got.found, .missing, "a complete answer without it")
        XCTAssertTrue(got.events.isEmpty)
        // a relay that ignores the #h we ask with: another group's message is never taken for it
        let loose = await RefFinder { _ in [elsewhere] }.find(group: "crew", id: id)
        XCTAssertEqual(loose.found, .missing)
        let odd = await relay([]).find(group: "crew", id: "not an id")
        XCTAssertEqual(odd.found, .missing)
    }

    func testASilentRelay() async {
        let silent = await RefFinder { _ in nil }.find(group: "crew", id: String(repeating: "1", count: 64))
        XCTAssertEqual(silent.found, .unknown, "silence is not an answer")
        // it answers for the reply, then falls silent before the thread
        let root = ev(9, [["h", "crew"]]), reply = ev(1111, [["h", "crew"], ["E", root.id]])
        let asked = Box(0)
        let half = await RefFinder { _ in asked.value += 1; return asked.value == 1 ? [reply] : nil }.find(group: "crew", id: reply.id)
        XCTAssertEqual(half.found, .unknown)
        XCTAssertEqual(half.events.map(\.id), [reply.id], "what came is kept")
    }
}
