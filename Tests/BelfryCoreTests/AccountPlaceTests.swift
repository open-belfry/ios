import XCTest
@testable import BelfryCore

/// What an account keeps on the phone, by its place (SPEC 19.111): another account never reads it.
final class AccountPlaceTests: XCTestCase {
    func testWhoseAKeyIs() {
        XCTAssertEqual(AccountPlace.slot(ofKey: "belfry-last-screen"), "")
        XCTAssertEqual(AccountPlace.slot(ofKey: "belfry-last-screen@a2"), "a2")
        XCTAssertEqual(AccountPlace.slot(ofKey: "belfry-draft:c:garden"), "")
        XCTAssertEqual(AccountPlace.slot(ofKey: "belfry-draft:d:mail:ana@a2"), "", "a draft's own name decides nothing")
        XCTAssertEqual(AccountPlace.slot(ofKey: "belfry-draft@a12:c:garden"), "a12")
        for k in ["belfry-accounts", "belfry-push-token", "typing-share", "last-belfry", "somebody@a2", "belfry-last-screen@home"] {
            XCTAssertNil(AccountPlace.slot(ofKey: k), k)
        }
        XCTAssertEqual(AccountPlace.slot(ofFile: "belfry-belfry.sh.sqlite"), "")
        XCTAssertEqual(AccountPlace.slot(ofFile: "belfry-belfry.sh@a3.sqlite-wal"), "a3")
        XCTAssertNil(AccountPlace.slot(ofFile: "attachments"))
    }

    /// Every setting the app keeps per account is on the list that empties a place.
    func testEverySettingIsKnown() throws {
        let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("App/Sources")
        let rx = Rx("(?:perAccount\\(|defaultsKey\\(|loadStored\\([^\"\\n]*, |AppModel\\.store\\([^\"\\n]*, )\"([^\"]+)\"")
        var found = Set<String>()
        for f in try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) where f.pathExtension == "swift" {
            let source = try String(contentsOf: f, encoding: .utf8)
            for m in rx.matches(source) { if let k = m[1] { found.insert(k) } }
        }
        XCTAssertGreaterThan(found.count, 12, "the source was not read")
        XCTAssertEqual(found.subtracting(AccountPlace.settings), [], "kept per account and never emptied")
    }

    func testATextPutBack() {
        XCTAssertEqual(AccountPlace.putBack("Hello", into: nil), "Hello")
        XCTAssertEqual(AccountPlace.putBack("Hello", into: "Hello "), "Hello")
        XCTAssertEqual(AccountPlace.putBack("Hello", into: "And then"), "Hello\nAnd then", "what was typed since stays")
    }

    func testWhatSigningOutLoses() {
        XCTAssertNil(AccountPlace.lost(unsent: 0, recordings: 0))
        XCTAssertEqual(AccountPlace.lost(unsent: 1, recordings: 0), "1 message or change has not been sent. Signing out deletes it.")
        XCTAssertEqual(AccountPlace.lost(unsent: 2, recordings: 1), "2 messages or changes have not been sent and 1 recording has not been posted. Signing out deletes them.")
        let mine = OutboxItem(target: .groups, kind: 9, content: "x", tags: [], createdAt: 1)
        let copies = (0..<2).map { _ in OutboxItem(target: .main, kind: 1059, content: "", tags: [], createdAt: 1, dm: "rumor") }
        let marks = OutboxItem(target: .main, kind: 30078, content: "", tags: [], createdAt: 1, encryptToMe: true)
        XCTAssertEqual(([mine, marks] + copies).unsentIds, [mine.localId, "rumor"])
    }

    /// The old shared folder: a file goes to every account whose database speaks of it, to no other.
    func testTheSharedFolderIsSorted() throws {
        let one = String(repeating: "1a", count: 32), two = String(repeating: "2b", count: 32), nobody = String(repeating: "3c", count: 32)
        let db = try Database.memory()
        db.set("dm-items", ["a": "{\"ox\":\"\(one)\"}"])
        db.putOutbox(OutboxItem(target: .groups, kind: 9, content: "", tags: [], createdAt: 1,
                                attachments: [Attachment(file: "0011223344556677-roof.jpg", name: "roof.jpg", mime: "image/jpeg", size: 1, width: nil, height: nil)]))
        let m = db.fileMentions()
        XCTAssertTrue(m.isSuperset(of: [one, "0011223344556677-roof.jpg"]))
        let sorted = AccountPlace.sort([one, two + ".eml", nobody, "0011223344556677-roof.jpg"], mentions: ["": m, "a2": [one, two]])
        XCTAssertEqual(sorted[""], [one, "0011223344556677-roof.jpg"])
        XCTAssertEqual(sorted["a2"], [one, two + ".eml"])
    }

    /// An answer that comes after its account was closed is not handed on.
    func testALateAnswerIsNotHandedOn() async throws {
        StubBelfry.reset()
        StubBelfry.enqueue(200, "{}")
        StubBelfry.enqueue(200, "{}")
        defer { StubBelfry.reset() }
        let closed = BelfryAPI(config: .defaults(domain: "example.org"), signer: nil, session: StubBelfry.session(), open: { false })
        do { _ = try await closed.plain("https://example.org/x"); XCTFail("handed on") } catch let e as ApiError { XCTAssertEqual(e.code, "closed") }
        let still = BelfryAPI(config: .defaults(domain: "example.org"), signer: nil, session: StubBelfry.session(), open: { true })
        let a = try await still.plain("https://example.org/x")
        XCTAssertTrue(a.ok)
    }
}
