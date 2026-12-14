import Foundation
import XCTest
@testable import BelfryCore

/// A community's QR code (its homepage): https://chat.<domain>/ with nothing after it; only the domain is taken.
final class CommunityLinkTests: XCTestCase {
    private func p(_ s: String) -> String? { URL(string: s).flatMap(CommunityLink.parse) }

    func testTheBareChatAddressGivesItsDomain() {
        XCTAssertEqual(p("https://chat.riverside.example/"), "riverside.example")
        XCTAssertEqual(p("https://chat.riverside.example"), "riverside.example")
        XCTAssertEqual(p("https://CHAT.Riverside.Example/"), "riverside.example")
        XCTAssertEqual(p("https://chat.riverside.example/start"), "riverside.example")
        XCTAssertEqual(p("https://chat.riverside.example/start/"), "riverside.example")
    }

    func testAnythingElseIsNotACommunityCode() {
        for s in ["http://chat.riverside.example/", "https://riverside.example/", "https://chat.riverside.example/join/abc",
                  "https://chat.riverside.example/channels/x", "https://chat.riverside.example/?x=1",
                  "https://chat.riverside.example/start?x=1", "https://chat.riverside.example/start/x",
                  "https://chat.riverside.example/#join/abc", "https://chat.riverside.example:8443/",
                  "https://me@chat.riverside.example/", "https://chat.localhost/"] {
            XCTAssertNil(p(s), s)
        }
    }

    func testAnAccountInThatCommunity() {
        var l = AccountList()
        var g = AccountEntry(slot: "", domain: "riverside.example", pubkey: "a"); g.guest = true
        let m = AccountEntry(slot: "a2", domain: "riverside.example", pubkey: "b")
        let o = AccountEntry(slot: "a3", domain: "other.example", pubkey: "c")
        l.accounts = [g, m, o]
        l.current = "a3"
        XCTAssertEqual(l.anyIn("riverside.example")?.slot, "a2") // a member before a guest
        l.current = ""
        XCTAssertEqual(l.anyIn("riverside.example")?.slot, "") // the open one first
        XCTAssertEqual(l.anyIn("old.example", names: ["old.example", "other.example"])?.slot, "a3")
        XCTAssertNil(l.anyIn("elsewhere.example"))
    }
}
