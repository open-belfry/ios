import XCTest
@testable import BelfryCore

final class NetWordsTests: XCTestCase {
    func testPlainWordsAndRetried() {
        let cases: [(URLError.Code, String)] = [(.notConnectedToInternet, NetWords.noConnection), (.networkConnectionLost, NetWords.noConnection),
                                                (.timedOut, NetWords.noAnswer), (.cannotFindHost, NetWords.unreachable),
                                                (.secureConnectionFailed, NetWords.insecure), (.badServerResponse, NetWords.other)]
        for (c, want) in cases {
            let r = NetWords.reason(URLError(c))
            XCTAssertEqual(r, want)
            XCTAssertEqual(Outbox.classify(r), .retry, "\(c)")
            XCTAssertFalse(NetWords.line(URLError(c)).contains("NSURL"))
        }
        XCTAssertEqual(NetWords.reason(BelfryError.relay("blocked: no")), "blocked: no")
        // offline never reads as "no such thing"
        XCTAssertFalse(NetWords.line(URLError(.notConnectedToInternet)).lowercased().contains("no such"))
    }
}
