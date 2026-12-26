import Foundation
import XCTest
@testable import BelfryCore

/// Every case of vectors/no-keys.json (UI-120, made by Android): a key or an event id is never shown
/// as text; what is saved or copied keeps it.
final class NoKeysTests: XCTestCase {
    private let me = String(repeating: "a", count: 64), relay = String(repeating: "f", count: 64), ben = String(repeating: "b", count: 64)
    private let said9 = String(repeating: "9", count: 64)

    private func world(_ v: [String: Any], _ said: String = "") -> Derive {
        var n = 0
        func ev(_ pk: String, _ kind: Int, _ tags: [Tag], _ c: String = "") -> NostrEvent {
            n += 1
            return NostrEvent(id: String(format: "%064x", n), pubkey: pk, createdAt: 1000 + n, kind: kind, tags: tags, content: c)
        }
        let people = v.list("people").map { p in ev(p.str("pubkey")!, 0, [], "{\"name\":\"\(p.str("name")!)\"}") }
        return Derive(events: people + [ev(relay, 39000, [["d", "garden"], ["name", "Garden"]]), ev(relay, 39002, [["d", "garden"], ["p", me], ["p", ben]]),
                                        NostrEvent(id: said9, pubkey: ben, createdAt: 2000, kind: 9, tags: [["h", "garden"]], content: said)], me: me)
    }

    /// The words a message shows (marks gone, addresses whole) and those that open a person.
    private func drawn(_ blocks: [MDBlock], _ d: Derive) -> (String, [String]) {
        var taps = [String]()
        func words(_ l: [MDInline]) -> String {
            l.map { n -> String in
                switch n {
                case .text(let s), .code(let s): return s
                case .bold(let c), .italic(let c), .strike(let c): return words(c)
                case .link(let href, let c): return c == [.text(href)] ? NoKeys.address(href) : words(c)
                case .mention(let npub):
                    let s = "@" + d.realName(Bech32.pubkey(npub: npub) ?? "")
                    taps.append(s)
                    return s
                case .topic(let t): return "#" + t
                }
            }.joined()
        }
        let out = blocks.map { b -> String in
            switch b {
            case .paragraph(let l), .quote(let l), .list(_, let l): return l.map(words).joined(separator: "\n")
            case .heading(_, let l): return words(l)
            case .code(let s): return s
            }
        }.joined(separator: "\n")
        return (out, taps)
    }

    func testVectors() throws {
        let v = try vector("no-keys"), d = world(v)
        XCTAssertEqual(d.realName(v.list("people")[0].str("pubkey")!), v.list("people")[0].str("name")!)
        XCTAssertEqual([v.list("addresses").count, v.list("messages").count, v.list("cards").count, v.list("kept").count], [19, 19, 1, 2])
        for c in v.list("addresses") { XCTAssertEqual(NoKeys.address(c.str("in")!), c.str("out")!, c.str("name")!) }
        for c in v.list("messages") {
            let name = c.str("name")!
            let (out, taps) = drawn(Markdown.shown(c.str("in")!, d.realName), d)
            XCTAssertEqual(out, c.str("out")!, name)
            XCTAssertEqual(taps, c.strs("taps"), name)
            XCTAssertEqual(d.plainLine(c.str("in")!), c.str("line")!, "one line: " + name)
        }
        for c in v.list("cards") {
            let want = c.dict("shown")
            XCTAssertEqual(d.shownWords(c.str("title")!), want.str("title")!)
            XCTAssertEqual(d.shownWords(c.str("description")!), want.str("description")!)
            XCTAssertEqual(NoKeys.address(c.str("address")!), want.str("address")!)
        }
        // a to-do made from a message, and Copy text
        for c in v.list("kept") {
            let text = c.str("in")!, w = world(v, text)
            let m = try XCTUnwrap(w.message("garden", said9), c.str("name")!)
            XCTAssertEqual(w.todoTitle(m), c.str("saved")!, c.str("name")!)
            XCTAssertEqual(w.todoText(m), c.str("saved")!, c.str("name")!)
            XCTAssertEqual(w.plainRefs(text, npub: "@…", links: false), c.str("saved")!, c.str("name")!)
        }
    }

    /// A message sent with a preview card: what goes out (its text, the card's address, title and
    /// description) is the page's own words; only what is drawn from it hides the keys.
    func testASentCardKeepsThePagesWords() async throws {
        let v = try vector("no-keys"), c = try XCTUnwrap(v.list("cards").first), shown = c.dict("shown")
        let site = "npub1yg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zygysr8698d"
        let text = "See " + c.str("address")!
        let card = LinkPreview(url: c.str("address")!, title: c.str("title")!, description: c.str("description")!, site: site)
        let signer = try LocalSigner(secret: Keys.generateSecret())
        let e = SyncEngine(config: .defaults(domain: "example.org"), db: try Database.memory(), signer: signer,
                           localOnly: true, attachmentsDir: URL(fileURLWithPath: NSTemporaryDirectory()))
        // as AppModel.post: the composer's tags behind the message's own
        var draft = Actions.postMessage("garden", text: text)
        draft.tags += card.tags()
        let id = e.enqueue(draft)
        for i in 0..<600 where e.pending(id) != nil {
            if i % 20 == 19 { e.retryNow() }
            await e.flush()
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTAssertNil(e.pending(id), "not sent")
        let sent = try XCTUnwrap(e.snapshot().first { $0.kind == 9 })
        XCTAssertFalse(sent.sig.isEmpty, "the signed event")
        XCTAssertEqual(sent.content, text)
        XCTAssertEqual(sent.tags.filter { $0.first == "preview" }, [["preview", c.str("address")!, c.str("title")!, c.str("description")!, site]])
        // read back from the message, then drawn
        let read = try XCTUnwrap(LinkPreviews.read(sent.content, tags: LinkPreviews.wireTags(sent.tags), blossom: ""))
        XCTAssertEqual(read.title, c.str("title")!)
        XCTAssertEqual(read.description, c.str("description")!)
        let d = world(v)
        XCTAssertEqual(d.shownWords(read.title), shown.str("title")!)
        XCTAssertEqual(d.shownWords(read.description), shown.str("description")!)
        XCTAssertEqual(NoKeys.address(read.siteLine), "… · a.example.org")
    }

    /// The key goes first, the shortening comes after: no piece of a key at the cut.
    func testHiddenBeforeShortened() throws {
        for c in try vector("no-keys").list("addresses") {
            let s = Links.shown(c.str("in")!)
            XCTAssertLessThanOrEqual(s.count, 34)
            XCTAssertFalse(Rx("(npub|nprofile|naddr|nevent|note|nsec)1[02-9ac-hj-np-z]{4}|abababab", [.caseInsensitive]).test(s), s)
        }
        XCTAssertEqual(Links.shown("https://preview.belfry.example/p/npub1yg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zygysr8698d"), "preview.belfry.example/p/…")
    }

    /// A name with marks of its own stays whole in a one-line text.
    func testANameWithUnderscores() {
        let d = Derive(events: [NostrEvent(id: said9, pubkey: ben, createdAt: 1000, kind: 0, tags: [], content: "{\"name\":\"ben_o\"}")], me: me)
        let npub = Bech32.npub(ben)!
        XCTAssertEqual(d.plainLine("**\(npub)** and nostr:\(npub), _now_"), "@ben_o and @ben_o, now")
    }

    /// Code blocks: as written, but for a secret key.
    func testCodeBlocks() {
        let key = "npub1yg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zygysr8698d"
        let secret = "nsec1g3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zqgx89c7"
        XCTAssertEqual(Markdown.shown("```\n\(key) \(secret)\n```") { _ in "" }, [.code(key + " …")])
    }
}
