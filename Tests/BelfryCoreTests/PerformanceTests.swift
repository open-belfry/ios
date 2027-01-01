import Foundation
import XCTest
@testable import BelfryCore

/// Offline first (CLAUDE.md): opening a channel is drawn from the local log in the same frame.
/// A log of ~20 000 events; budgets are generous for CI machines but real.
final class PerformanceTests: XCTestCase {
    static func bigLog(me: String) -> [NostrEvent] {
        var out = [NostrEvent]()
        var n = 0
        func ev(_ pk: String, _ kind: Int, _ at: Int, _ tags: [Tag], _ c: String = "") -> NostrEvent {
            n += 1
            return NostrEvent(id: String(format: "%064x", n), pubkey: pk, createdAt: at, kind: kind, tags: tags, content: c)
        }
        let relay = String(repeating: "f", count: 64)
        let people = (0..<50).map { String(format: "%062x%02x", 7, $0) } + [me]
        for p in people { out.append(ev(p, 0, 1000, [], "{\"name\":\"Person \(p.suffix(2))\"}")) }
        let base = 1_760_000_000
        for c in 0..<12 {
            let g = "channel-\(c)"
            out.append(ev(relay, 39000, base, [["d", g], ["name", g]]))
            out.append(ev(relay, 39001, base, [["d", g], ["p", people[0], "admin"]]))
            out.append(ev(relay, 39002, base, [["d", g]] + people.map { ["p", $0] }))
            var last = [String]()
            for i in 0..<1250 {
                let at = base + c * 10 + i * 60
                let m = ev(people[i % people.count], 9, at, [["h", g]], "Message \(i) in #\(g) with some words and nostr:npub1 mentions #topic\(i % 7)")
                out.append(m)
                last.append(m.id)
                if i % 5 == 0 { out.append(ev(people[(i + 1) % people.count], 7, at + 5, [["h", g], ["e", m.id], ["p", m.pubkey], ["k", "9"]], "👍")) }
                if i % 9 == 0 { out.append(ev(people[(i + 2) % people.count], 1111, at + 9, [["h", g], ["E", m.id], ["e", m.id], ["K", "9"], ["k", "9"], ["P", m.pubkey]], "A reply")) }
            }
        }
        return out
    }

    func time(_ label: String, _ f: () -> Void) -> Double {
        let t = Date()
        f()
        let ms = Date().timeIntervalSince(t) * 1000
        print("perf: \(label) \(Int(ms)) ms")
        return ms
    }

    func testOpeningAChannelIsQuick() {
        let me = String(repeating: "a", count: 64)
        let log = PerformanceTests.bigLog(me: me)
        XCTAssertGreaterThan(log.count, 19_000)
        print("perf: \(log.count) events")
        // a fresh snapshot (after any change of the log) and the first channel opened on it
        let d = Derive(events: log, me: me)
        let first = time("snapshot + groups + feedRows(channel-3)") {
            _ = d.groups()
            _ = d.feedRows("channel-3")
        }
        // another channel on the same snapshot
        let second = time("feedRows(channel-7) on the same snapshot") { _ = d.feedRows("channel-7") }
        // the drawer: sections, unread counts, mentions
        let drawer = time("drawer (sections, mentions, unread)") {
            _ = d.channelSections()
            _ = d.mentionsOfMe()
            for g in d.groups() { _ = d.unreadIn(g.id, .empty, now: Int.now) }
        }
        // three times, the quickest counts: a CI Mac that stalls for a moment is not the app being slow
        // (2026-12-28: 2373 and 1940 ms where the same code took 346 before); slow code is slow three times
        let after = (0..<3).map { i in
            let d = Derive(events: log + [NostrEvent(id: String(repeating: "e", count: 63) + String(i), pubkey: me, createdAt: Int.now, kind: 9, tags: [["h", "channel-3"]], content: "new")], me: me)
            return time("a new message arrives: snapshot + feedRows(channel-3)") { _ = d.feedRows("channel-3") }
        }.min()!
        // budgets for a release build (CI runs it too); a debug build is about ten times slower
        #if DEBUG
        let k = 10.0
        #else
        let k = 1.0
        #endif
        XCTAssertLessThan(second, 50 * k, "another channel on the same snapshot")
        XCTAssertLessThan(first, 150 * k, "first channel on a fresh snapshot")
        XCTAssertLessThan(after, 150 * k, "a new message arrives")
        XCTAssertLessThan(drawer, 150 * k, "the drawer")
    }

    func testLoadingTheStoreIsQuick() throws {
        let me = String(repeating: "a", count: 64)
        let log = PerformanceTests.bigLog(me: me)
        let path = NSTemporaryDirectory() + "perf-\(UUID().uuidString).sqlite"
        defer { try? FileManager.default.removeItem(atPath: path) }
        let db = try Database(path: path)
        _ = time("store 20k events") { db.add(log) }
        var loaded = [NostrEvent]()
        let ms = time("load 20k events from disk") { loaded = db.allEvents() }
        XCTAssertEqual(loaded.count, log.count)
        XCTAssertLessThan(ms, 3000)
    }
}

final class SnapshotLineTests: XCTestCase {
    private func engine() throws -> SyncEngine {
        SyncEngine(config: .defaults(domain: "example.org"), db: try Database.memory(), signer: try LocalSigner(secret: Keys.generateSecret()),
                   localOnly: true, attachmentsDir: URL(fileURLWithPath: NSTemporaryDirectory()))
    }

    /// The account changes while a snapshot of the old one is being built: it is dropped, and what
    /// the new account asked for meanwhile is built, without waiting for its next event.
    @MainActor func testAnotherAccountMeanwhile() throws {
        let a = try engine(), b = try engine()
        let line = SnapshotLine()
        let hold = DispatchSemaphore(value: 0)
        var current = a, shown = [String](), builds = 0
        let landed = expectation(description: "the new account's snapshot")
        func ask(_ e: SyncEngine) {
            let ctx = WorldContext(me: e.me), first = e === a
            line.run({ if first { hold.wait() }; return Derive.prepared(events: e.snapshot(), context: ctx, after: nil, channels: []) }, done: { d in
                builds += 1
                guard current === e else { return }
                shown.append(d.me)
                landed.fulfill()
            }, again: { ask(current) })
        }
        ask(a)
        current = b
        ask(b); ask(b) // asked twice while the old one is held open: one more, not two
        XCTAssertTrue(line.building)
        hold.signal()
        wait(for: [landed], timeout: 20)
        XCTAssertEqual(shown, [b.me])
        XCTAssertEqual(builds, 2)
        XCTAssertFalse(line.building)
    }
}

final class BurstTests: XCTestCase {
    /// 50 messages arrive one after the other, each asking for the next snapshot: the main thread
    /// builds none, and the last one shown has them all.
    @MainActor func testABurstBuildsNothingOnTheMainThread() throws {
        let e = try SyncEngine(config: .defaults(domain: "example.org"), db: Database.memory(), signer: LocalSigner(secret: Keys.generateSecret()),
                               localOnly: true, attachmentsDir: URL(fileURLWithPath: NSTemporaryDirectory()))
        _ = e.add(PerformanceTests.bigLog(me: e.me), verify: false)
        let ctx = WorldContext(me: e.me), line = SnapshotLine()
        var shown = Derive(events: e.snapshot(), context: ctx), landed = 0
        func ask() {
            let prev = line.building ? nil : Derive(frozen: shown)
            line.run({ Derive.prepared(events: e.snapshot(), context: ctx, after: prev, channels: ["channel-3"]) },
                     done: { shown = $0; landed += 1 }, again: ask)
        }
        let before = Derive.builtOnMain
        for i in 0..<50 {
            let new = NostrEvent(id: String(format: "%064x", 900_000 + i), pubkey: String(repeating: "b", count: 64), createdAt: 1_770_000_000 + i, kind: 9,
                                 tags: [["h", "channel-3"]], content: "burst \(i)")
            _ = e.add([new], verify: false)
            ask()
            _ = shown.feedRows("channel-3", actions: true)
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
        let end = Date().addingTimeInterval(90)
        while line.building, Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        XCTAssertEqual(Derive.builtOnMain - before, 0, "snapshots built on the main thread")
        XCTAssertTrue(shown.idSet.contains(String(format: "%064x", 900_049)), "the last message is not shown")
        print("perf: a burst of 50 messages: \(Derive.builtOnMain - before) snapshots on the main thread, \(landed) in the background")
    }
}

final class CarryTests: XCTestCase {
    /// A deletion that names no channel, a moderator's, or a label ("Not spam") carries NOTHING
    /// over: `carry` stops at any kind that is not an everyday one, so no channel keeps an old count.
    func testADeletionOrALabelCarriesNoUnreadCountOver() {
        let me = String(repeating: "a", count: 64), ben = String(repeating: "b", count: 64), ctx = WorldContext(me: me)
        // of the last hour: anything older than what the read state keeps counts as read
        let start = Int.now - 3600
        func ev(_ n: Int, _ kind: Int, _ tags: [Tag], _ c: String = "") -> NostrEvent {
            NostrEvent(id: String(format: "%064x", n), pubkey: ben, createdAt: start + n, kind: kind, tags: tags, content: c)
        }
        let first = ev(1, 9, [["h", "channel-1"]], "one"), second = ev(2, 9, [["h", "channel-1"]], "two"), other = ev(3, 9, [["h", "channel-2"]], "three")
        let log = [first, second, other]
        let was = Derive(events: log, context: ctx)
        XCTAssertEqual(was.unreadIn("channel-1", .empty, now: Int.now), 2)
        XCTAssertEqual(was.unreadIn("channel-2", .empty, now: Int.now), 1)
        // a kind 5 with only an `e`: gone from the count at once
        let deletion = ev(4, 5, [["e", second.id]])
        let after = Derive.prepared(events: log + [deletion], context: ctx, after: Derive(frozen: was), channels: [])
        XCTAssertEqual(after.unreadIn("channel-1", .empty, now: Int.now), 1, "a deleted message still counts as unread")
        // these, too, start from nothing
        for new in [deletion, ev(5, 9005, [["h", "channel-1"], ["e", second.id]]), ev(6, 1985, [["L", "belfry/inbox"], ["l", "open", "belfry/inbox"], ["e", first.id]])] {
            let next = Derive(events: log + [new], context: ctx)
            next.carryNew(from: Derive(frozen: was))
            XCTAssertTrue(next.unreadTimesCache.isEmpty, "kind \(new.kind) carried unread counts over")
        }
        // an ordinary message: only its own channel is counted again
        let next = Derive(events: log + [ev(7, 9, [["h", "channel-1"]], "four")], context: ctx)
        next.carryNew(from: Derive(frozen: was))
        XCTAssertNil(next.unreadTimesCache["channel-1"])
        XCTAssertNotNil(next.unreadTimesCache["channel-2"])
        XCTAssertEqual(next.unreadIn("channel-1", .empty, now: Int.now), 3)
    }

    /// The next snapshot built on another thread while this one is being read: the same views as
    /// one built from scratch, and what the main thread then asks is only looked up.
    func testPreparedOffTheMainThread() {
        let me = String(repeating: "a", count: 64)
        let log = PerformanceTests.bigLog(me: me)
        let ctx = WorldContext(me: me)
        let now = Derive(events: log, context: ctx)
        _ = now.feedRows("channel-3", actions: true); _ = now.feedRows("channel-7", actions: true)
        let new = NostrEvent(id: String(repeating: "e", count: 64), pubkey: me, createdAt: 1_770_000_000, kind: 9, tags: [["h", "channel-3"]], content: "new")
        let t0 = Date()
        let frozen = Derive(frozen: now)
        print("perf: main thread: freeze \(Int(Date().timeIntervalSince(t0) * 1000)) ms")
        let done = expectation(description: "prepared")
        var next: Derive?
        DispatchQueue.global().async {
            next = Derive.prepared(events: log + [new], context: ctx, after: frozen, channels: ["channel-3"])
            done.fulfill()
        }
        // the screens keep reading, and filling, the one they have
        for c in 0..<12 { _ = now.feedRows("channel-\(c)", actions: true); _ = now.unreadIn("channel-\(c)", .empty, now: Int.now) }
        wait(for: [done], timeout: 60)
        guard let next else { return XCTFail("nothing prepared") }
        func read(_ next: Derive) -> Double {
            let t = Date()
            _ = next.feedRows("channel-3", actions: true)
            _ = next.channelSections(); _ = next.mentionsOfMe(); _ = next.groups()
            // and what the bar, ☰ and the menu ask on every redraw
            for g in next.groups() { _ = next.unreadIn(g.id, .empty, now: Int.now) }
            _ = next.menuChannels(now: Int.now, pinsMine: [])
            return Date().timeIntervalSince(t) * 1000
        }
        #if DEBUG
        let most = 30.0
        #else
        let most = 4.0
        #endif
        // a machine that stalls once is not slow (run 53205379264: 58 ms, where the same code had passed): each try
        // reads a snapshot prepared anew, so what is worked out at a first read is caught every time
        var ms = read(next)
        for _ in 0..<2 where ms >= most {
            ms = min(ms, read(Derive.prepared(events: log + [new], context: ctx, after: Derive(frozen: now), channels: ["channel-3"])))
        }
        let rows = next.feedRows("channel-3", actions: true)
        print("perf: main thread: a prepared snapshot read \(String(format: "%.1f", ms)) ms")
        XCTAssertLessThan(ms, most, "something is worked out again at every read")
        let scratch = Derive(events: log + [new], context: ctx)
        XCTAssertEqual(rows.map(\.id), scratch.feedRows("channel-3", actions: true).map(\.id))
        XCTAssertEqual(next.feedRows("channel-7", actions: true).map(\.id), scratch.feedRows("channel-7", actions: true).map(\.id))
        XCTAssertEqual(next.groups().map(\.id), scratch.groups().map(\.id))
        XCTAssertEqual(next.mentionsOfMe().map(\.id), scratch.mentionsOfMe().map(\.id))
        // the count by halves = counting one by one, whatever the mark, my own never counted
        for c in 0..<12 {
            let g = "channel-\(c)"
            for back in [0, 60, 6_000, 60_000] {
                var r = ReadState.empty
                r.c[g] = 1_760_000_000 + 1250 * 60 - back
                // as of the log's own end: a year later all of it counts as read
                let at = 1_760_000_000 + 1250 * 60 + 200
                let upTo = r.readUpTo("c", g, now: at)
                let slow = (log + [new]).filter { $0.kind == 9 && $0.tag("h") == g && $0.pubkey != me && $0.createdAt > upTo }.count
                XCTAssertEqual(next.unreadIn(g, r, now: at), slow, "\(g), \(back) s before the end")
                if back == 60_000 { XCTAssertGreaterThan(slow, 500, "nothing to count") }
            }
        }
        XCTAssertEqual(now.feedRows("channel-3", actions: true).count + 1, rows.count, "the snapshot on screen did not change")
    }

    /// A snapshot built on the one before gives the same views as one built from scratch.
    func testCarryGivesTheSameFeed() {
        let me = String(repeating: "a", count: 64)
        let log = PerformanceTests.bigLog(me: me)
        let prev = Derive(events: log, me: me)
        _ = prev.feedRows("channel-3"); _ = prev.feedRows("channel-7")
        let fresh = [NostrEvent(id: String(repeating: "e", count: 64), pubkey: me, createdAt: 1_770_000_000, kind: 9, tags: [["h", "channel-3"]], content: "new")]
        let next = Derive(events: log + fresh, me: me)
        let t = Date()
        next.carry(from: prev, newEvents: fresh)
        let rows7 = next.feedRows("channel-7"), rows3 = next.feedRows("channel-3")
        print("perf: carry + feedRows(7) + feedRows(3) \(Int(Date().timeIntervalSince(t) * 1000)) ms")
        let scratch = Derive(events: log + fresh, me: me)
        XCTAssertEqual(rows7.map(\.id), scratch.feedRows("channel-7").map(\.id))
        XCTAssertEqual(rows3.map(\.id), scratch.feedRows("channel-3").map(\.id))
        XCTAssertEqual(rows3.count, prev.feedRows("channel-3").count + 1)
    }
}
