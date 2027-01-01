import XCTest
@testable import BelfryCore

/// UI-117: what the places show of an account that is not open.
final class KeptListsTests: XCTestCase {
    private func row(_ i: Int, _ p: KeptLists.Part = .message) -> KeptLists.Row { .init(part: p, id: "\(i)", title: "T\(i)", line: "", at: i) }

    func testOnlyItsOwnPersonReadsThem() throws {
        let db = try Database.memory()
        XCTAssertNil(KeptLists.read(db, pubkey: "a"))
        let k = KeptLists(pubkey: "a", at: 5, asking: 1, rows: [row(1)])
        db.set(KeptLists.key, k)
        XCTAssertEqual(KeptLists.read(db, pubkey: "a"), k)
        XCTAssertNil(KeptLists.read(db, pubkey: "b"))
        XCTAssertNil(KeptLists.read(db, pubkey: nil))
    }

    func testWrittenWhole() throws {
        let db = try Database.memory()
        db.set(KeptLists.key, KeptLists(pubkey: "a", at: 5, asking: 0, rows: [row(1), row(2)]))
        db.set(KeptLists.key, KeptLists(pubkey: "a", at: 6, asking: 0, rows: [row(2)]))
        XCTAssertEqual(KeptLists.read(db, pubkey: "a")?.rows.map(\.id), ["2"])
    }

    func testShortWordsAndNotTooMany() {
        let long = KeptLists.Row(part: .message, id: "x", title: "A\nB", line: String(repeating: "é", count: 900), at: 0)
        XCTAssertEqual(long.title, "A")
        XCTAssertEqual(long.line.count, KeptLists.words)
        let k = KeptLists(pubkey: "a", at: 0, asking: 0, rows: (0..<200).map { row($0) } + [row(1, .todo)])
        XCTAssertEqual(k.rows(.message).count, KeptLists.most[.message])
        XCTAssertEqual(k.rows(.todo).count, 1)
    }

    func testAnEmptiedPlaceHasNone() throws {
        // the store is a file named by its slot: whatever empties a place takes the lists too
        XCTAssertEqual(AccountPlace.slot(ofFile: AccountList.dbName(domain: "a.example", slot: "a2")), "a2")
    }

    func testEveryOtherAccount() {
        let l = ["", "a2", "a3"].map { AccountEntry(slot: $0, domain: "x.example", pubkey: $0) }
        XCTAssertEqual(KeptLists.others(l, open: "a2").map(\.slot), ["", "a3"])
    }
}
