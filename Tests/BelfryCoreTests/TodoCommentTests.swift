import XCTest
@testable import BelfryCore

// CH-101 (2026-12-14): a to-do comment (2103) carries mentions as a kind 9 does: `nostr:npub…` in
// the text and one `p` per person, after ["e", task] and the group's tags; files are added by the
// outbox (imeta) as for any message. Old comments without tags still read.
final class TodoCommentTests: XCTestCase {
    func testMentionsBecomePTags() throws {
        let a = String(repeating: "a", count: 64), b = String(repeating: "b", count: 64)
        let na = try XCTUnwrap(Bech32.npub(a)), nb = try XCTUnwrap(Bech32.npub(b))
        let d = Actions.commentTask("g", taskId: "t1", text: "ask nostr:\(na) and nostr:\(nb), then nostr:\(na) again")
        XCTAssertEqual(d.kind, 2103)
        XCTAssertEqual(d.tags, [["e", "t1"]] + Actions.taskTags("g") + [["p", a], ["p", b]])
    }

    func testPlainCommentUnchanged() {
        let d = Actions.commentTask("g", taskId: "t1", text: "Ordered: two cubic metres.")
        XCTAssertEqual(d.tags, [["e", "t1"]] + Actions.taskTags("g"))
        XCTAssertEqual(d.content, "Ordered: two cubic metres.")
    }

    func testLimitKept() {
        let d = Actions.commentTask("g", taskId: "t1", text: String(repeating: "x", count: 2500))
        XCTAssertEqual(d.content.utf16.count, 2000)
    }

    private func ev(_ pk: String, _ kind: Int, _ at: Int, _ tags: [Tag], _ c: String = "") -> NostrEvent {
        NostrEvent(id: Crypto.sha256("\(pk)\(kind)\(at)\(tags)\(c)").hex, pubkey: pk, createdAt: at, kind: kind, tags: tags, content: c)
    }

    /// (b) A 2103 as the web writes it (e, t, h, p, imeta, the URL in the text) reads here: the
    /// comment's words without the URL, the picture, and someone's audio through the same reader.
    func testAWebCommentReads() throws {
        let a = String(repeating: "a", count: 64), b = String(repeating: "b", count: 64)
        let nb = try XCTUnwrap(Bech32.npub(b))
        let task = ev(a, 2100, 100, Actions.taskTags("g"), "Fix the gate")
        let pic = "https://files.example.org/" + String(repeating: "1", count: 64) + ".jpg"
        let voice = "https://files.example.org/" + String(repeating: "2", count: 64) + ".m4a"
        let web = ev(b, 2103, 120, [["e", task.id], ["t", Derive.listIdFor("g")], ["h", "g"], ["p", b],
                                    ["imeta", "url \(pic)", "m image/jpeg", "size 1200", "x " + String(repeating: "1", count: 64), "dim 800x600", "alt the gate"],
                                    ["imeta", "url \(voice)", "m audio/mp4", "size 900", "x " + String(repeating: "2", count: 64)]],
                     "nostr:\(nb) here it is \(pic) \(voice)")
        let d = Derive(events: [task, web], me: a)
        let lines = d.todoLines("g", task.id)
        let c = try XCTUnwrap(lines.first { if case .comment = $0.what { return true } else { return false } })
        XCTAssertEqual(c.what, .comment("nostr:\(nb) here it is"))
        XCTAssertEqual(c.media.map(\.url), [pic, voice])
        XCTAssertEqual(c.media.map(\.mime), ["image/jpeg", "audio/mp4"])
        XCTAssertEqual(c.media.first?.w, 800)
        // an old comment with no tags beyond e, t, h still reads
        let old = ev(a, 2103, 130, [["e", task.id]] + Actions.taskTags("g"), "Thanks")
        XCTAssertTrue(Derive(events: [task, web, old], me: a).todoLines("g", task.id).contains { $0.what == .comment("Thanks") })
    }

    /// (b) Ours by the web's rules: the web takes a comment by its first e (the to-do) and its t (the
    /// list) in the group h; p per mention, the a of a named event, then the outbox's imeta.
    func testOursHasWhatTheWebReads() throws {
        let b = String(repeating: "b", count: 64)
        let nb = try XCTUnwrap(Bech32.npub(b))
        let coord = "31923:" + String(repeating: "c", count: 64) + ":repair-cafe"
        let d = Actions.commentTask("g", taskId: "t1", text: "nostr:\(nb) see the café", eventTags: [["a", coord, "wss://relay.example.org"]])
        XCTAssertEqual(d.tags.first, ["e", "t1"])
        XCTAssertEqual(d.tags.first { $0.first == "t" }, ["t", Derive.listIdFor("g")])
        XCTAssertEqual(d.tags.first { $0.first == "h" }, ["h", "g"])
        XCTAssertEqual(d.tags.filter { $0.first == "p" }, [["p", b]])
        XCTAssertEqual(d.tags.last, ["a", coord, "wss://relay.example.org"])
        XCTAssertEqual(d.tags.filter { $0.first == "e" }.count, 1, "one e: the to-do")
    }

    /// (c) In a private conversation (kind 14, kind 15, Notes) a mention is text only, never a p; a
    /// thread file's last tag is the marked root e, and its caption carries the same.
    func testPrivateMentionsAddNoP() throws {
        let me = String(repeating: "1", count: 64), ana = String(repeating: "2", count: 64), ben = String(repeating: "3", count: 64)
        let nben = try XCTUnwrap(Bech32.npub(ben))
        let root = String(repeating: "e", count: 64)
        let text = "ask nostr:\(nben) about it"
        // a direct message to Ana that mentions Ben
        let m = DirectMessages.textRumor(me: me, people: [ana], text: text, group: nil, root: nil, preview: [], createdAt: 1_700_000_000)
        XCTAssertEqual(m.tags.filter { $0.first == "p" }, [["p", ana]])
        XCTAssertEqual(m.content, text)
        // Notes to myself
        let n = DirectMessages.textRumor(me: me, people: [me], text: text, group: nil, root: nil, preview: [], createdAt: 1_700_000_000)
        XCTAssertEqual(n.tags.filter { $0.first == "p" }, [["p", me]])
        // a file in a thread, then its caption (same group, same root)
        let f = DmFile(url: "https://files.example.org/x", mime: "image/jpeg", key: String(repeating: "0", count: 64), nonce: String(repeating: "0", count: 32),
                       x: String(repeating: "4", count: 64), ox: String(repeating: "5", count: 64), size: 10, group: "0123456789abcdef")
        let file = DirectMessages.fileRumor(me: me, people: [ana], file: f, root: root, createdAt: 1_700_000_001)
        XCTAssertEqual(file.kind, 15)
        XCTAssertEqual(file.tags.filter { $0.first == "p" }, [["p", ana]])
        XCTAssertEqual(file.tags.last, ["e", root, "", "root"])
        let caption = DirectMessages.textRumor(me: me, people: [ana], text: text, group: f.group, root: root, preview: [], createdAt: 1_700_000_002)
        XCTAssertEqual(caption.tags, [["p", ana], ["group", "0123456789abcdef"], ["e", root, "", "root"]])
        XCTAssertEqual(DmThreads.root(file.tags), root)
        XCTAssertEqual(DmThreads.root(caption.tags), root)
    }
}
