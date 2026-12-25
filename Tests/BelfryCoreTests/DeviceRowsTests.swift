import XCTest
@testable import BelfryCore

// UI-67: one device row for every list of my devices, one name rule, one last-seen line.

final class DeviceRowsTests: XCTestCase {
    func testNames() {
        XCTAssertEqual(DeviceNames.of(device: "iPhone 15 Pro", app: "Belfry for iPhone"), "iPhone 15 Pro")
        XCTAssertEqual(DeviceNames.of(device: "", app: "Belfry for Android"), "Belfry for Android")
        XCTAssertEqual(DeviceNames.of(device: "  ", app: "Belfry for iPhone"), "Belfry for iPhone")
        XCTAssertEqual(DeviceNames.of(device: nil, app: "Chat"), "Chat in a browser")
        XCTAssertEqual(DeviceNames.of(device: nil, app: "chat.belfry.sh · Safari on iPhone"), "Chat in Safari on iPhone")
        XCTAssertEqual(DeviceNames.of(device: nil, app: "chat.belfry.sh · Safari on Mac"), "Chat in Safari on Mac")
        XCTAssertEqual(DeviceNames.of(device: nil, app: "apps.belfry.sh/chat · Chrome on iPhone"), "Chat in Chrome on iPhone")
        XCTAssertEqual(DeviceNames.of(device: nil, app: "chat.belfry.sh"), "Chat in a browser")
        XCTAssertEqual(DeviceNames.of(device: nil, app: "Setup page (first session)"), "Setup page (first session)")
        XCTAssertEqual(DeviceNames.of(device: nil, app: ""), DeviceNames.unknown)
        XCTAssertNotEqual(DeviceNames.of(device: nil, app: ""), "A device")
    }

    func testLastSeen() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        let now = Int(cal.date(from: DateComponents(year: 2026, month: 11, day: 30, hour: 14, minute: 0))!.timeIntervalSince1970)
        func l(_ ago: Int) -> String { DeviceRows.line(lastActivity: now - ago, this: false, now: now, calendar: cal) }
        XCTAssertEqual(DeviceRows.line(lastActivity: nil, this: false, now: now, calendar: cal), "Never used")
        XCTAssertEqual(DeviceRows.line(lastActivity: nil, this: true, now: now, calendar: cal), "Active now")
        XCTAssertEqual(l(299), "Active now")
        XCTAssertEqual(l(720), "Active 12 minutes ago")
        XCTAssertEqual(l(3600), "Active 1 hour ago")
        XCTAssertEqual(l(7300), "Active 2 hours ago")
        XCTAssertEqual(l(14 * 3600 + 3600 * 4 + 55 * 60), "Active yesterday at 19:05")
        XCTAssertEqual(l(14 * 3600 + 3600 * 14 + 55 * 60), "Active yesterday at 9:05")
        XCTAssertEqual(l(3 * 86400 + 14 * 3600 - (23 * 3600 + 35 * 60) + 86400), "Active 26 Nov at 23:35")
    }

    func testOneSourceForBothLists() {
        let iso = ISO8601DateFormatter()
        let now = Int(Date().timeIntervalSince1970)
        func at(_ s: Int) -> String { iso.string(from: Date(timeIntervalSince1970: TimeInterval(now - s))) }
        let a = String(repeating: "a", count: 64), b = String(repeating: "b", count: 64), c = String(repeating: "c", count: 64)
        let da = String(repeating: "1", count: 64), db = String(repeating: "2", count: 64), gone = String(repeating: "9", count: 64)
        let sessions = [
            SessionInfo(applicationName: "Belfry for Android", device: "", redirectOrigin: "", bunkerPubkey: a, createdAt: at(900_000), lastActivity: at(3 * 86400), clientPubkey: da, chat: true),
            SessionInfo(applicationName: "Belfry for iPhone", device: nil, redirectOrigin: "", bunkerPubkey: b, createdAt: at(100), lastActivity: at(10), clientPubkey: db, chat: true),
            SessionInfo(applicationName: "Setup page (first session)", device: nil, redirectOrigin: "", bunkerPubkey: c, createdAt: at(999_000), lastActivity: nil),
        ]
        let devices = DeviceRows.forSessions(sessions, mySession: b, now: now)
        XCTAssertEqual(devices.map(\.name), ["Belfry for iPhone", "Belfry for Android", "Setup page (first session)"], "this device first")
        XCTAssertEqual(devices.map(\.line)[0], "Active now")
        XCTAssertTrue(devices.map(\.line)[1].hasPrefix("Active "))
        XCTAssertEqual(devices.map(\.line)[2], "Never used")
        XCTAssertEqual(devices.map(\.removable), [false, true, true], "a trash on every device but this one")
        let who = DeviceRows.forList(devices: [da, db, gone], thisDevice: db, thisName: "iPhone 15 Pro", sessions: sessions, mySession: b, now: now)
        XCTAssertEqual(who.map(\.name), ["Belfry for iPhone", "Belfry for Android", "A signed-out device"], "the same names; no setup page")
        XCTAssertEqual(who.map(\.line)[2], "No longer signed in")
        XCTAssertEqual(who[1], devices[1], "the same row in both lists")
        XCTAssertFalse(who[2].removable, "no session to end yet (the trash waits for a way to remove a listed device)")
        let agents = DeviceRows.forList(devices: [db], thisDevice: db, thisName: "iPhone 15 Pro", sessions: [], mySession: b, agents: [(key: gone, name: "Minutes helper", since: nil)], now: now)
        XCTAssertEqual(agents.map(\.name), ["iPhone 15 Pro", "Minutes helper"])
        XCTAssertTrue(agents[1].agent && agents[1].removable)
        XCTAssertEqual(agents[1].line, "Your agent", "never Active …")
    }

    /// ENC-112: my sign-ins on the community's website: a row with a trash, no card, no Share.
    func testWebsiteSignIns() {
        let k = String(repeating: "a", count: 64), l = String(repeating: "b", count: 64), other = String(repeating: "c", count: 64)
        let now = Int(Date().timeIntervalSince1970)
        XCTAssertNil(WebsiteSignIn.list(nil), "a belfry that doesn't tell them yet")
        let got = WebsiteSignIn.list([
            ["client_pubkey": k, "website": "example.org", "device": "Chrome on Mac", "created_at": now - 900, "last_activity": now - 720],
            ["client_pubkey": l, "website": "example.org", "device": "", "created_at": now - 900],
            ["client_pubkey": "nonsense", "website": "example.org", "device": "Chrome"],
        ] as [[String: Any]]) ?? []
        XCTAssertEqual(got.map(\.name), ["Chrome on Mac, on example.org", "A browser, on example.org"])
        let rows = DeviceRows.forSessions([], websites: got, mySession: nil, now: now)
        XCTAssertEqual(rows.map(\.id), [k, l])
        XCTAssertTrue(rows.allSatisfy { $0.website && $0.removable && $0.session == nil && $0.kind == .computer })
        let who = DeviceRows.forList(devices: [k, other], thisDevice: "", thisName: "", sessions: [], websites: got, mySession: nil, now: now)
        XCTAssertEqual(who.map(\.name), ["Chrome on Mac, on example.org", "A signed-out device"])

        // named in both lists: a website sign-in all the same, also when a later answer names it only as a session
        let both = SessionInfo(applicationName: "Chat", device: "Chrome on Mac", redirectOrigin: "", bunkerPubkey: other, createdAt: "", lastActivity: nil, clientPubkey: k, chat: true)
        let keys = MySessions(sessions: [both], websites: got).websiteKeys(known: [])
        XCTAssertEqual(keys, [k, l])
        XCTAssertEqual(DeviceCard.of(k, names: [k: both.displayName], websites: keys, answered: [k]), .website)
        XCTAssertEqual(MySessions(sessions: [both], websites: []).websiteKeys(known: keys), [k, l])

        func card(_ key: String, _ answered: Set<String>) -> DeviceCard { DeviceCard.of(key, names: [l: "Safari on iPhone", k: "x"], websites: [k], answered: answered) }
        XCTAssertEqual(card(k, [k]), .website, "no card")
        XCTAssertEqual(card(l, []), .named("Safari on iPhone"))
        XCTAssertEqual(card(other, []), .asking, "nothing said before the belfry answered")
        XCTAssertEqual(card(other, [other]), .unnamed)
        XCTAssertLessThan(DeviceCard.gap(1), DeviceCard.gap(3))
    }

    func testModelName() {
        XCTAssertEqual(DeviceModel.name(identifier: "iPhone16,1"), "iPhone 15 Pro")
        XCTAssertEqual(DeviceModel.name(identifier: "iPhone99,9"), "iPhone")
        XCTAssertEqual(DeviceModel.name(identifier: "iPad14,1"), "iPad")
    }
}

final class ProfileLinkTests: XCTestCase {
    func testProfileLink() {
        XCTAssertEqual(ProfileLink.url(domain: "belfry.sh", username: "Lou"), "https://chat.belfry.sh/u/lou")
        XCTAssertEqual(ProfileLink.username(address: "lou@belfry.sh", domain: "belfry.sh"), "lou")
        XCTAssertNil(ProfileLink.username(address: "lou@other.org", domain: "belfry.sh"))
        XCTAssertNil(ProfileLink.username(address: nil, domain: "belfry.sh"))
        let p = ProfileLink.parse(URL(string: "https://chat.belfry.sh/u/lou")!)
        XCTAssertEqual(p?.domain, "belfry.sh"); XCTAssertEqual(p?.username, "lou")
        XCTAssertEqual(ProfileLink.parse(URL(string: "https://chat.belfry.sh/#/u/Ana.S")!)?.username, "ana.s")
        XCTAssertNil(ProfileLink.parse(URL(string: "https://chat.belfry.sh/u/lou/extra")!))
        XCTAssertNil(ProfileLink.parse(URL(string: "https://chat.belfry.sh/u/npub1x%20y")!))
        XCTAssertNil(ProfileLink.parse(URL(string: "https://evil.example/u/lou")!))
    }
}

final class ActivityRunsTests: XCTestCase {
    func act(_ id: String, _ who: String, _ verb: String, at: Int = 0) -> FeedRow {
        FeedRow(item: .action(Activity(id: id, at: at, who: who, verb: verb, title: "t" + id, item: .todo(id))), newDay: false, first: false)
    }
    func testFoldFromFour() {
        let three = (1...3).map { act("a\($0)", "dev", Activity.madeTodo) }
        XCTAssertEqual(ActivityRuns.fold(three).count, 3, "one, two or three stay plain lines")
        let four = (1...4).map { act("b\($0)", "dev", Activity.madeTodo) }
        let f = ActivityRuns.fold(four)
        XCTAssertEqual(f.count, 1)
        guard case .run(let r) = f[0] else { return XCTFail("not folded") }
        XCTAssertEqual(r.count, 4)
        XCTAssertEqual(ActivityRuns.words(r).count, "4 to-dos")
        // another author or another verb ends the run
        let mixed = (1...4).map { act("c\($0)", "dev", Activity.madeTodo) } + [act("d", "ben", Activity.madeTodo)] + (1...4).map { act("e\($0)", "ben", Activity.finished) }
        let m = ActivityRuns.fold(mixed)
        XCTAssertEqual(m.count, 3)
        if case .run(let r2) = m[2] { XCTAssertEqual(ActivityRuns.words(r2).count, "4 to-dos done") } else { XCTFail() }
        // a new day ends a run too
        var days = (1...4).map { act("f\($0)", "dev", Activity.madeTodo) }
        days[2] = FeedRow(item: days[2].item, newDay: true, first: false)
        XCTAssertEqual(ActivityRuns.fold(days).count, 4)
    }
    func testKinds() {
        XCTAssertEqual(ActivityRuns.eventKind(Activity(id: "x", at: 0, who: "a", verb: Activity.madeTodo, title: "", item: .todo("x"))), 2100)
        XCTAssertEqual(ActivityRuns.eventKind(Activity(id: "x", at: 0, who: "a", verb: Activity.finished, title: "", item: .todo("x"))), 2101)
    }
}
