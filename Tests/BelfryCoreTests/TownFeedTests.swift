import Foundation
import XCTest
@testable import BelfryCore

/// Town as one conversation (docs/panes.md) and what counts as read in it.
final class TownFeedTests: XCTestCase {
    let me = String(repeating: "a", count: 64), ben = String(repeating: "b", count: 64), relay = String(repeating: "f", count: 64)
    let t0 = 1_790_000_000
    private var n = 0
    private func ev(_ pk: String, _ kind: Int, _ at: Int, _ tags: [Tag], _ c: String = "") -> NostrEvent {
        n += 1
        return NostrEvent(id: String(format: "%064x", n), pubkey: pk, createdAt: at, kind: kind, tags: tags, content: c)
    }
    private func world(_ said: [NostrEvent]) -> Derive {
        let groups = ["one", "two"].flatMap { g in
            [ev(relay, 39000, t0 - 9, [["d", g], ["name", g]]), ev(relay, 39002, t0 - 9, [["d", g], ["p", me], ["p", ben]])]
        }
        return Derive(events: groups + said, me: me)
    }

    func testTheChannelsAreOneConversation() {
        let a = ev(ben, 9, t0, [["h", "one"]], "a"), b = ev(ben, 9, t0 + 10, [["h", "one"]], "b")
        let c = ev(ben, 9, t0 + 20, [["h", "two"]], "c"), other = ev(ben, 9, t0 + 30, [["h", "three"]], "not asked for")
        let d = world([c, a, other, b])
        let feed = d.townFeed(["one", "two"], limit: 50)
        XCTAssertEqual(feed.rows.map(\.message.id), [a.id, b.id, c.id], "oldest first")
        XCTAssertEqual(feed.rows.map(\.channel), ["one", "one", "two"])
        XCTAssertEqual(feed.rows.map(\.first), [true, false, true], "the same person in another channel starts a block")
        XCTAssertFalse(feed.more)
        let last = d.townFeed(["one", "two"], limit: 2)
        XCTAssertEqual(last.rows.map(\.message.id), [b.id, c.id], "the newest ones")
        XCTAssertTrue(last.more)
    }

    func testReadOnlyUpToWhatWasOnShow() {
        let first = ev(ben, 9, t0, [["h", "one"]], "first")
        let named = ev(ben, 9, t0 + 10, [["h", "one"], ["p", me]], "for me")
        let last = ev(ben, 9, t0 + 20, [["h", "one"]], "last")
        let d = world([first, named, last]), now = t0 + 100
        XCTAssertEqual(d.townMark("one", shown: t0, seen: [first.id], read: .empty, now: now), t0, "not up to the newest one further down")
        XCTAssertEqual(d.townMark("one", shown: t0 + 20, seen: [last.id], read: .empty, now: now), t0 + 9, "never past a message that names me and wasn't on show")
        XCTAssertEqual(d.townMark("one", shown: t0 + 20, seen: [last.id, named.id], read: .empty, now: now), t0 + 20)
        XCTAssertEqual(d.townMark("one", shown: t0 + 20, seen: [last.id], read: ReadState.empty.mark("c", "one", t0 + 10), now: now), t0 + 20, "read before: no reason to wait")
        XCTAssertEqual(d.townMark("two", shown: t0 + 20, seen: [], read: .empty, now: now), t0 + 20, "another channel's mention holds nothing back")
    }

    /// Under All one writes in the Town square; a guest who isn't in it, in their own channel.
    func testWhereAMessageUnderAllGoes() {
        func town(_ generalPeople: [String]) -> Derive {
            Derive(events: [
                ev(relay, 39000, t0, [["d", "general"], ["name", "general"]]), ev(relay, 39002, t0, [["d", "general"]] + generalPeople.map { ["p", $0] }),
                ev(relay, 39000, t0, [["d", "closed"], ["name", "Closed"], ["closed"]]), ev(relay, 39002, t0, [["d", "closed"], ["p", ben]]),
                ev(relay, 39000, t0, [["d", "garden"], ["name", "Garden"]]), ev(relay, 39002, t0, [["d", "garden"], ["p", me], ["p", ben]]),
                // I am a guest, let into the garden
                ev(relay, 9000, t0, [["h", "garden"], ["p", me], ["invited-by", ben], ["guest", "2030-01-01"]]),
            ], me: me)
        }
        let order = ["closed", "garden", "general"]
        XCTAssertEqual(town([me, ben]).townWriteIn(order)?.id, "general", "the Town square, wherever it is in the order")
        let guest = town([ben])
        XCTAssertTrue(guest.amGuest)
        XCTAssertEqual(guest.townWriteIn(order)?.id, "garden", "not in the Town square: their own channel, and the field names it")
        XCTAssertNil(guest.townWriteIn(["general", "closed"]), "no channel to write in: no field")
    }

    func testShortNames() {
        XCTAssertEqual(Derive.shortName("Lina Moreau", community: "Riverside"), "Lina")
        XCTAssertEqual(Derive.shortName("  Ben ", community: "Riverside"), "Ben")
        XCTAssertEqual(Derive.shortName("Belfry Lead", community: "Riverside"), "Belfry Lead", "never “Only Belfry and you”")
        XCTAssertEqual(Derive.shortName("riverside Bot", community: "Riverside"), "riverside Bot")
        XCTAssertEqual(Derive.shortName("", community: "Riverside"), "")
    }

    /// The merge itself, on a snapshot whose channels are prepared: quick enough for a redraw.
    func testMergingIsQuick() {
        let me = String(format: "%064x", 9)
        let d = Derive(events: PerformanceTests.bigLog(me: me), me: me)
        let channels = (0..<12).map { "channel-\($0)" }
        for c in channels { _ = d.feedRows(c, actions: true) }
        let t = Date()
        let rows = d.townFeed(channels, limit: 150).rows
        let ms = Date().timeIntervalSince(t) * 1000
        print("perf: town feed of 12 channels \(Int(ms)) ms")
        XCTAssertEqual(rows.count, 150)
        #if !DEBUG
        XCTAssertLessThan(ms, 60)
        #endif
    }
}
