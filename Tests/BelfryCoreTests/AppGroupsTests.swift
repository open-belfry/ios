import XCTest
@testable import BelfryCore

/// EV-94: an application's thread and an event's hosts' group read by what they are about.
final class AppGroupsTests: XCTestCase {
    let me = String(repeating: "a", count: 64)
    let lina = String(repeating: "b", count: 64)

    func testIds() {
        XCTAssertTrue(AppGroups.isThread("pod-apply-garden-7f3a"))
        XCTAssertTrue(AppGroups.isHosts("pod-hosts-garden-7f3a"))
        XCTAssertFalse(AppGroups.isThread("pod-apply-x"))
        XCTAssertFalse(AppGroups.isAppGroup("pod-garden-1a2b"))
        XCTAssertTrue(AppGroups.isAppGroup("pod-hosts-garden-7f3a"))
    }

    func testARecordNamesBothGroups() {
        let rec: [String: Any] = ["thread": "pod-apply-garden-7f3a", "hosts": "pod-hosts-garden-1c2d", "pubkey": lina,
                                  "event": ["d": "garden-day", "link": "garden", "title": "Garden day"], "person": ["name": "Lina Moreau"]]
        let got = AppGroups.take(rec, mine: false, me: me)
        let t = got["pod-apply-garden-7f3a"]!, h = got["pod-hosts-garden-1c2d"]!
        XCTAssertEqual(AppGroups.name(h, me: me), "Hosts of Garden day")
        XCTAssertEqual(AppGroups.name(t, me: me), "Lina Moreau’s application to Garden day")
        // the profile's own name wins over the record's
        XCTAssertEqual(AppGroups.name(t, me: me, profile: "Lina"), "Lina’s application to Garden day")
        XCTAssertEqual(t.applicant, lina)
        XCTAssertEqual(t.link, "garden")
    }

    func testMineAndOlderBelfry() {
        // my own application; an older belfry gives the event's d alone
        let rec: [String: Any] = ["thread": "pod-apply-fair-9a9a", "hosts": "pod-hosts-fair-8b8b", "event": "fair-2027", "person": ["name": "Me"]]
        let got = AppGroups.take(rec, mine: true, me: me)
        let t = got["pod-apply-fair-9a9a"]!
        XCTAssertEqual(t.applicant, me)
        XCTAssertNil(t.person)
        XCTAssertEqual(AppGroups.name(t, me: me), "Your application to an event")
        // the event the list was asked for gives the title
        let with = AppGroups.take(rec, mine: true, me: me, event: (d: "fair-2027", link: "fair", title: "Spring fair"))
        XCTAssertEqual(AppGroups.name(with["pod-apply-fair-9a9a"]!, me: me), "Your application to Spring fair")
        XCTAssertEqual(AppGroups.name(with["pod-hosts-fair-8b8b"]!, me: me), "Hosts of Spring fair")
    }

    func testWhatIsNotARecord() {
        XCTAssertTrue(AppGroups.take(["thread": "general", "hosts": "pod-hosts-fair-8b8b", "event": "x"], mine: false, me: me).isEmpty)
        XCTAssertTrue(AppGroups.take(["thread": "pod-apply-fair-9a9a", "hosts": "pod-hosts-fair-8b8b"], mine: false, me: me).isEmpty)
        XCTAssertTrue(AppGroups.take("no", mine: false, me: me).isEmpty)
        // no name anywhere: "Someone", never a key
        let g = AppGroup(kind: .thread, d: "x", link: "x", title: "Fair", applicant: lina)
        XCTAssertEqual(AppGroups.name(g, me: me), "Someone’s application to Fair")
    }

    func testTheRelaysNameIsNeverShown() {
        func meta(_ id: String, _ name: String, _ c: Character) -> NostrEvent {
            NostrEvent(id: String(repeating: c, count: 64), pubkey: lina, createdAt: 10, kind: 39000,
                       tags: [["d", id], ["name", name]], content: "", sig: "")
        }
        var ctx = WorldContext(me: me)
        let events = [meta("pod-apply-garden-7f3a", "Application", "1"), meta("pod-hosts-garden-1c2d", "Hosts", "2")]
        // not known yet: unnamed, never "Application"
        var d = Derive(events: events, context: ctx)
        XCTAssertEqual(d.group("pod-apply-garden-7f3a")?.named, false)
        ctx.appGroups = ["pod-apply-garden-7f3a": AppGroup(kind: .thread, d: "g", link: "g", title: "Garden day", applicant: lina, person: "Lina"),
                         "pod-hosts-garden-1c2d": AppGroup(kind: .hosts, d: "g", link: "g", title: "Garden day")]
        d = Derive(events: events, context: ctx)
        XCTAssertEqual(d.group("pod-apply-garden-7f3a")?.name, "Lina’s application to Garden day")
        XCTAssertEqual(d.group("pod-hosts-garden-1c2d")?.name, "Hosts of Garden day")
    }

    /// EV-96: the group says why it exists.
    func testContextWords() {
        XCTAssertEqual(AppGroupWords.lines(hosts: false, event: "Garden day", who: "Lina", mine: false),
                       "Lina applied to Garden day. This group is for the co-hosts of this event to talk privately with the applicant.")
        XCTAssertEqual(AppGroupWords.lines(hosts: true, event: "Garden day", who: "", mine: false), "This group is for the co-hosts of Garden day.")
        XCTAssertEqual(AppGroupWords.lines(hosts: false, event: "", who: "", mine: false),
                       "Someone applied to this event. This group is for the co-hosts of this event to talk privately with the applicant.")
        XCTAssertTrue(AppGroupWords.lines(hosts: false, event: "Garden day", who: "", mine: true).hasPrefix("You applied to Garden day."))
    }
}
