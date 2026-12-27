import Foundation
import XCTest
@testable import BelfryCore

/// A belfry whose answers may be slow, never come, or find no network. One answer per question, the
/// last one for every question after.
final class SlowBelfry: URLProtocol, @unchecked Sendable {
    enum Does { case says(String, after: TimeInterval), hangs, noNetwork, breaks(Int) }
    private static let lock = NSLock()
    nonisolated(unsafe) private static var plan = [Does]()
    nonisolated(unsafe) private static var _asked = 0
    private var stopped = false

    static func reset(_ p: [Does]) { lock.withLock { plan = p; _asked = 0 } }
    static var asked: Int { lock.withLock { _asked } }
    static func session() -> URLSession {
        let c = URLSessionConfiguration.ephemeral
        c.protocolClasses = [SlowBelfry.self]
        return URLSession(configuration: c)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() { SlowBelfry.lock.withLock { stopped = true } }

    override func startLoading() {
        let does = SlowBelfry.lock.withLock { () -> Does in
            SlowBelfry._asked += 1
            return SlowBelfry.plan.count > 1 ? SlowBelfry.plan.removeFirst() : SlowBelfry.plan.first ?? .noNetwork
        }
        switch does {
        case .hangs: break
        case .noNetwork: client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
        case .breaks(let status): reply(status, "")
        case .says(let body, let after):
            if after <= 0 { return reply(200, body) }
            DispatchQueue.global().asyncAfter(deadline: .now() + after) { self.reply(200, body) }
        }
    }

    private func reply(_ status: Int, _ body: String) {
        guard !SlowBelfry.lock.withLock({ stopped }), let url = request.url,
              let r = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"]) else { return }
        client?.urlProtocol(self, didReceive: r, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

/// "Your request is pending" goes on by itself (SPEC 19.115): the calls, the answers and the asking of
/// the app, against a stub. The screen itself is not here.
@MainActor final class PendingAskTests: XCTestCase {
    private static let member = String(repeating: "ab", count: 32)
    private let pending = #"{"state":"pending","name":"Lina Moreau"}"#
    private let approved = #"{"state":"approved","signed_in":true,"bunker_url":"bunker://\#(PendingAskTests.member)?relay=wss%3A%2F%2Frelay.example.org&secret=4f6b","pubkey":"\#(PendingAskTests.member)","nip05":"lina@example.org"}"#
    private let handedOut = #"{"state":"approved","signed_in":false,"nip05":"lina@example.org"}"#
    private var key: LocalSigner!

    override func setUp() async throws { key = try LocalSigner(secret: Keys.generateSecret()) }

    private func ask() async -> WayInAnswer {
        await WayIn.ask(.applyStatus, .defaults(domain: "example.org"), key: key, [:], session: SlowBelfry.session()).answer
    }

    /// What the screen is led through, until it leaves "pending".
    private func screens(_ plan: [SlowBelfry.Does], _ given: PendingAsk? = nil) async -> [WayInScreen] {
        let p = given ?? PendingAsk()
        SlowBelfry.reset(plan)
        var got = [WayInScreen]()
        await p.run(every: 0.05, { await self.ask() }) { a in got.append(a.screen); return a.screen == .pending }
        return got
    }

    func testApprovedWhileTheScreenIsOpen() async {
        let got = await screens([.says(pending, after: 0), .says(pending, after: 0), .says(approved, after: 0)])
        XCTAssertEqual(got, [.pending, .pending, .signedIn])
        XCTAssertEqual(SlowBelfry.asked, 3)
    }

    /// Back in the app while a question from before hangs: a new one, at once, brings the session.
    func testApprovedInTheBackground() async {
        SlowBelfry.reset([.hangs, .says(approved, after: 0)])
        let p = PendingAsk()
        var looped = [WayInScreen]()
        let loop = Task { await p.run(every: 0.05, { await self.ask() }) { a in looped.append(a.screen); return a.screen == .pending } }
        while SlowBelfry.asked < 1 { try? await Task.sleep(nanoseconds: 5_000_000) }
        let back = await p.once { await self.ask() }
        XCTAssertEqual(back?.screen, .signedIn)
        XCTAssertNotNil(back?.session)
        loop.cancel()
        await loop.value
        XCTAssertEqual(looped, [])
    }

    /// Two questions on their way, the session in the slower one: "handed out already" does not win.
    func testHandedOutToMyOtherQuestion() async {
        SlowBelfry.reset([.says(approved, after: 0.6), .says(handedOut, after: 0)])
        let p = PendingAsk()
        let first = Task { await p.once { await self.ask() } }
        while SlowBelfry.asked < 1 { try? await Task.sleep(nanoseconds: 5_000_000) }
        let second = await p.once { await self.ask() }
        XCTAssertNil(second)
        let a = await first.value
        XCTAssertEqual(a?.screen, .signedIn)
    }

    /// The real time limit of a question, then the next one.
    func testAQuestionThatHangsEnds() async {
        let t = Date()
        let got = await screens([.hangs, .says(approved, after: 0)])
        XCTAssertEqual(got, [.signedIn])
        XCTAssertLessThan(Date().timeIntervalSince(t), NetWords.callLimit + 5)
    }

    func testNoNetworkAndBack() async {
        let got = await screens([.says(pending, after: 0), .noNetwork, .noNetwork, .breaks(502), .says(approved, after: 0)])
        XCTAssertEqual(got, [.pending, .signedIn])
        XCTAssertEqual(SlowBelfry.asked, 5)
    }

    /// The answer with the session was lost. The belfry says "handed out": log in, with the address.
    /// This one does not go on by itself; once the belfry gives the session again, it does.
    func testTheAnswerWasLost() async {
        let now = await screens([.says(pending, after: 0), .noNetwork, .says(handedOut, after: 0)])
        XCTAssertEqual(now, [.pending, .logIn])
        let then = await screens([.says(pending, after: 0), .noNetwork, .says(approved, after: 0)])
        XCTAssertEqual(then, [.pending, .signedIn])
    }
}
