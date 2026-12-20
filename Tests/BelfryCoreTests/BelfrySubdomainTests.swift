import XCTest
@testable import BelfryCore

/// SRV-129: belfry.json and nostr.json are read at the root first, then at `belfry.<domain>`.
final class BelfrySubdomainTests: XCTestCase {
    final class Server: @unchecked Sendable {
        private let lock = NSLock()
        private var asked = [String]()
        let answers: [String: (Int, String)]   // host → (status, body); missing host = a network error
        init(_ answers: [String: (Int, String)]) { self.answers = answers }
        var hosts: [String] { lock.lock(); defer { lock.unlock() }; return asked }
        var load: Discovery.Load {
            { req in
                let host = req.url?.host ?? ""
                self.lock.lock(); self.asked.append(host); self.lock.unlock()
                guard let (status, body) = self.answers[host] else { throw URLError(.cannotFindHost) }
                return (Data(body.utf8), HTTPURLResponse(url: req.url!, statusCode: status, httpVersion: nil, headerFields: ["ETag": "\"\(host)\""]))
            }
        }
    }

    let doc = #"{"name":"Valley","relays":{"groups":"wss://groups-relay.example.org","community":"wss://relay.example.org"}}"#
    let key = String(repeating: "ab", count: 32)

    override func setUp() { Discovery.answered.reset() }

    func testRootFirstAndRootWins() async throws {
        let s = Server(["valley.org": (200, doc), "belfry.valley.org": (200, #"{"name":"Other","relays":{}}"#)])
        let c = try await Discovery.revalidate(domain: "valley.org", etag: nil, load: s.load)
        XCTAssertEqual(c?.name, "Valley")
        XCTAssertEqual(c?.domain, "valley.org")
        XCTAssertEqual(s.hosts, ["valley.org"])
        XCTAssertEqual(Discovery.hosts(for: "valley.org"), ["valley.org", "belfry.valley.org"])
    }

    func testFallsBackThenAsksTheSubdomainFirst() async throws {
        // the root is an old site answering 403 HTML
        let s = Server(["votc.org": (403, "<html>Forbidden</html>"), "belfry.votc.org": (200, doc)])
        let c = try await Discovery.revalidate(domain: "votc.org", etag: nil, load: s.load)
        XCTAssertEqual(c?.name, "Valley")
        XCTAssertEqual(c?.domain, "votc.org", "the config keeps the domain it was given")
        XCTAssertEqual(c?.etag, "\"belfry.votc.org\"")
        XCTAssertEqual(s.hosts, ["votc.org", "belfry.votc.org"])
        // remembered for this launch: the subdomain first
        XCTAssertEqual(Discovery.hosts(for: "votc.org"), ["belfry.votc.org", "votc.org"])
        let k = Server(["belfry.votc.org": (200, #"{"names":{"ana":"\#(key)"}}"#)])
        let a = await Discovery.nip05Answer(name: "ana", domain: "votc.org", load: k.load)
        XCTAssertEqual(a, .key(key))
        XCTAssertEqual(k.hosts, ["belfry.votc.org"])
        // a cold start forgets it: the root first again
        Discovery.answered.reset()
        XCTAssertEqual(Discovery.hosts(for: "votc.org"), ["votc.org", "belfry.votc.org"])
    }

    func testWhatIsNotAnAnswer() async throws {
        for root in [(500, doc), (200, "not json"), (200, #"{"name":"No relays"}"#)] {
            Discovery.answered.reset()
            let s = Server(["x.org": root, "belfry.x.org": (200, doc)])
            let c = try await Discovery.revalidate(domain: "x.org", etag: nil, load: s.load)
            XCTAssertEqual(c?.name, "Valley", "\(root)")
        }
        Discovery.answered.reset()
        let net = Server(["belfry.x.org": (200, doc)])   // the root does not answer at all
        let c = try await Discovery.revalidate(domain: "x.org", etag: nil, load: net.load)
        XCTAssertEqual(c?.name, "Valley")
    }

    func testNeitherAnswers() async {
        let s = Server([:])
        do { _ = try await Discovery.revalidate(domain: "none.org", etag: nil, load: s.load); XCTFail("no answer") } catch {}
        XCTAssertEqual(s.hosts, ["none.org", "belfry.none.org"])
        // JSON without relays everywhere: still taken, as before SRV-129
        let p = Server(["p.org": (200, #"{"name":"Partial"}"#)])
        let c = try? await Discovery.revalidate(domain: "p.org", etag: nil, load: p.load)
        XCTAssertEqual(c?.name, "Partial")
    }

    func testNotModifiedAndNoDoubleSubdomain() async throws {
        let s = Server(["n.org": (304, "")])
        let c = try await Discovery.revalidate(domain: "n.org", etag: "\"n.org\"", load: s.load)
        XCTAssertNil(c)
        XCTAssertEqual(s.hosts, ["n.org"])
        XCTAssertEqual(Discovery.hosts(for: "belfry.n.org"), ["belfry.n.org"])
    }

    func testNip05BothOrders() async {
        // the root's "no such name" is an answer
        let r = Server(["a.org": (200, #"{"names":{}}"#), "belfry.a.org": (200, #"{"names":{"ana":"\#(key)"}}"#)])
        let none = await Discovery.nip05Answer(name: "ana", domain: "a.org", load: r.load)
        XCTAssertEqual(none, .none)
        XCTAssertEqual(r.hosts, ["a.org"])
        // a root that does not answer: the subdomain
        let s = Server(["b.org": (404, "<html/>"), "belfry.b.org": (200, #"{"names":{"ana":"\#(key)"}}"#)])
        let a = await Discovery.nip05Answer(name: "ana", domain: "b.org", load: s.load)
        XCTAssertEqual(a, .key(key))
        XCTAssertEqual(s.hosts, ["b.org", "belfry.b.org"])
        let f = await Discovery.nip05Answer(name: "ana", domain: "c.org", load: Server([:]).load)
        XCTAssertEqual(f, .failed)
    }
}
