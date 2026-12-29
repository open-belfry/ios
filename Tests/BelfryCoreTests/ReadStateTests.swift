import Foundation
import XCTest
@testable import BelfryCore

/// Every case of vectors/readstate.json (SPEC 19.27), as Android's ReadStateVectorsTest.
final class ReadStateTests: XCTestCase {
    func st(_ x: Any?) -> ReadState { ReadState.parse(object: x ?? [:]) }

    func testEveryCase() throws {
        let cases = try vector("readstate").list("cases")
        XCTAssertGreaterThanOrEqual(cases.count, 15)
        var ops = Set<String>()
        for c in cases {
            let name = c.str("name")!, op = c.str("op")!
            ops.insert(op)
            switch op {
            case "merge": XCTAssertEqual(ReadState.merge(st(c["local"]), st(c["remote"])).serialize(), st(c["expect"]).serialize(), name)
            case "parse": XCTAssertEqual(ReadState.parse(c.str("input")!).serialize(), st(c["expect"]).serialize(), name)
            case "serialize": XCTAssertEqual(st(c["input"]).serialize(), c.str("expect_text"), name)
            case "readUpTo":
                let s = st(c["state"])
                for q in c.list("queries") {
                    XCTAssertEqual(s.readUpTo(Character(q.str("sec")!), q.str("key")!, now: c.int("now")!), q.int("expect"), name)
                }
            case "mark":
                var s = st(c["state"])
                for step in c.list("steps") { s = s.mark(Character(step.str("sec")!), step.str("key")!, step.int("at")!) }
                XCTAssertEqual(s.serialize(), st(c["expect"]).serialize(), name)
            case "prune":
                let got = st(c["state"]).prune(now: c.int("now")!)
                XCTAssertEqual(got.serialize(), st(c["expect"]).serialize(), name)
                if let n = c["expect_counts"] as? [String: Any] {
                    XCTAssertEqual(got.c.count, n.int("c"), name)
                    XCTAssertEqual(got.d.count, n.int("d"), name)
                    XCTAssertEqual(got.s, n.int("s"), name)
                }
            case "covers": XCTAssertEqual(ReadState.covers(st(c["remote"]), st(c["local"]), now: c.int("now")!), c["expect"] as? Bool, name)
            default: XCTFail("unknown op \(op)")
            }
        }
        XCTAssertEqual(ops, ["merge", "parse", "serialize", "readUpTo", "mark", "prune", "covers"])
    }

    /// Another device's copy, of the very second of mine, is the one the relay kept: what only this phone knows is
    /// written again.
    func testWhatTheOtherCopyLacksIsWrittenAgain() async throws {
        let signer = try LocalSigner(secret: Crypto.sha256(Data("read-sam".utf8))), start = Int.now
        let e = SyncEngine(config: .defaults(domain: "example.org"), db: try Database.memory(), signer: signer, localOnly: false,
                           attachmentsDir: FileManager.default.temporaryDirectory)
        e.setOnline(false)
        defer { e.stop() }
        let rs = ReadSync(engine: e, seedD: { [:] })
        rs.clock = { start + 100 }
        rs.relayAnswered()
        rs.mark("c", "garden", start + 50)
        rs.flush()
        let mine = try XCTUnwrap(e.outboxItems().first)
        XCTAssertEqual(ReadState.parse(mine.content).c["garden"], start + 50)
        e.cancel(mine.localId) // out: the relay has a newer one
        let theirs = ReadState(s: start).mark("c", "kitchen", start + 40).mark("c", "garden", start + 20)
        let content = try await signer.nip44Encrypt(peer: e.me, plaintext: theirs.serialize())
        await rs.process([try signer.signNow(EventTemplate(kind: ReadState.kind, content: content, tags: [["d", ReadState.readD]], createdAt: mine.createdAt))])
        rs.flush()
        let again = ReadState.parse(try XCTUnwrap(e.outboxItems().first).content)
        XCTAssertEqual(again.c["garden"], start + 50)
        XCTAssertEqual(again.c["kitchen"], start + 40)
    }

    func testRoundTrip() {
        let s = ReadState(s: 5, m: 6, c: ["b": 2, "a": 1], extra: ["q": "\"x\""])
        XCTAssertEqual(s.serialize(), #"{"q":"x","v":1,"s":5,"m":6,"c":{"a":1,"b":2},"t":{},"d":{}}"#)
        XCTAssertEqual(ReadState.parse(s.serialize()).serialize(), s.serialize())
    }
}
