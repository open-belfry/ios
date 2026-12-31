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

    /// Every case of vectors/read-on-show.json (made by Android; docs/panes.md rule 11).
    func testWhatCountsAsReadVectors() throws {
        let file = try vector("read-on-show"), now = file.int("now")!
        let cases = file.list("cases")
        XCTAssertEqual(cases.count, 20)
        for c in cases {
            let name = c.str("name")!
            var said = [NostrEvent](), byName = [String: NostrEvent]()
            for m in c.list("messages") {
                let e = ev(ben, 9, m.int("at")!, [["h", m.str("channel")!]] + ((m["named"] as? Bool) == true ? [["p", me]] : []), m.str("id")!)
                said.append(e); byName[m.str("id")!] = e
            }
            let groups = ["garden", "kitchen"].flatMap { g in
                [ev(relay, 39000, 1, [["d", g], ["name", g]]), ev(relay, 39002, 1, [["d", g], ["p", me], ["p", ben]])]
            }
            let d = Derive(events: groups + said, me: me)
            var read = ReadState.empty.mark("m", "", c.int("mentions")!)
            for (k, v) in try XCTUnwrap(c["marks"] as? [String: Int], name) { read = read.mark("c", k, v) }
            var remote = c.list("remote"), shown = OnShow()
            for look in c.list("looks") {
                let t = look.int("t")!
                for r in remote where r.int("t")! <= t { read = read.mark("c", r.str("channel")!, r.int("at")!) }
                remote.removeAll { $0.int("t")! <= t }
                let drawn = try look.list("drawn").map { x -> OnShow.Drawn in
                    let e = try XCTUnwrap(byName[x.str("id")!], name)
                    return OnShow.Drawn(id: e.id, channel: e.tag("h") ?? "", at: e.createdAt, height: Double(x.int("height")!), visible: Double(x.int("visible")!))
                }
                for g in shown.look(ms: t, front: (look["front"] as? Bool) == true, viewport: Double(file.int("viewport")!), drawn: drawn) {
                    if let at = shown.mark(g, d, read: read, now: now) { read = read.mark("c", g, at) }
                }
            }
            for r in remote { read = read.mark("c", r.str("channel")!, r.int("at")!) }
            XCTAssertEqual(read.c, try XCTUnwrap(c["want"] as? [String: Int], name), name)
        }
    }

    /// The newer one has left the screen when the one that names me is seen: still read up to it.
    func testANewerOneSeenBeforeCountsOnceTheMentionIsSeen() {
        let named = ev(ben, 9, t0 + 10, [["h", "one"], ["p", me]], "for me"), last = ev(ben, 9, t0 + 20, [["h", "one"]], "last")
        let d = world([named, last]), now = t0 + 100
        func drawn(_ e: NostrEvent) -> [OnShow.Drawn] { [.init(id: e.id, channel: "one", at: e.createdAt, height: 80, visible: 80)] }
        var o = OnShow(), read = ReadState.empty
        _ = o.look(ms: 0, front: true, viewport: 800, drawn: drawn(last))
        XCTAssertEqual(o.look(ms: 1000, front: true, viewport: 800, drawn: drawn(last)), ["one"])
        XCTAssertEqual(o.mark("one", d, read: read, now: now), t0 + 9)
        read = read.mark("c", "one", t0 + 9)
        _ = o.look(ms: 1500, front: true, viewport: 800, drawn: drawn(named))
        XCTAssertEqual(o.look(ms: 2500, front: true, viewport: 800, drawn: drawn(named)), ["one"])
        XCTAssertEqual(o.mark("one", d, read: read, now: now), t0 + 20)
    }

    /// Under All one writes in the Town square; a guest who isn't in it, in their own channel.
    func testWhereAMessageUnderAllGoes() {
        func town(_ generalPeople: [String], guest: Bool = false) -> Derive {
            Derive(events: [
                ev(relay, 39000, t0, [["d", "general"], ["name", "general"]]), ev(relay, 39002, t0, [["d", "general"]] + generalPeople.map { ["p", $0] }),
                ev(relay, 39000, t0, [["d", "closed"], ["name", "Closed"], ["closed"]]), ev(relay, 39002, t0, [["d", "closed"], ["p", ben]]),
                ev(relay, 39000, t0, [["d", "garden"], ["name", "Garden"]]), ev(relay, 39002, t0, [["d", "garden"], ["p", me], ["p", ben]]),
                // let into the garden; that I am a guest is the belfry's word (`kinds`)
                ev(relay, 9000, t0, [["h", "garden"], ["p", me], ["invited-by", ben], ["guest", "2030-01-01"]]),
            ], context: WorldContext(me: me, kinds: guest ? [me: "guest"] : [:]))
        }
        let order = ["closed", "garden", "general"]
        XCTAssertEqual(town([me, ben]).townWriteIn(order)?.id, "general", "the Town square, wherever it is in the order")
        let guest = town([ben], guest: true)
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
