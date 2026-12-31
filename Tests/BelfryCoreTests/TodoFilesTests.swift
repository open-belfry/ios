import Foundation
import XCTest
@testable import BelfryCore

// CH-110…112 (Xavier, 2026-12-20): a to-do's files on its 2100 (vectors/todo-files.json), a step
// queued behind the to-do it is about, the people to-dos were given to lately.

private let A = String(repeating: "a", count: 64)
private let B = String(repeating: "b", count: 64)
private let C = String(repeating: "c", count: 64)

private func ev(_ pk: String, _ kind: Int, _ at: Int, _ tags: [Tag], _ c: String = "") -> NostrEvent {
    NostrEvent(id: Crypto.sha256("\(pk)\(kind)\(at)\(tags)\(c)").hex, pubkey: pk, createdAt: at, kind: kind, tags: tags, content: c)
}

final class TodoFilesTests: XCTestCase {
    func testVectors() throws {
        let v = try vector("todo-files")
        for c in v.list("cases") {
            let label = c.str("name") ?? ""
            let tags = (c["tags"] as? [[String]] ?? []) + Actions.taskTags("g")
            let e = ev(A, 2100, 100, tags, c.str("content") ?? "")
            let t = try XCTUnwrap(Derive(events: [e], me: A).tasks("g").first, label)
            XCTAssertEqual(t.title, c.str("title"), label)
            let want = c.list("files")
            XCTAssertEqual(t.media.map(\.url), want.map { $0.str("url") ?? "" }, label)
            XCTAssertEqual(t.media.map(\.mime), want.map { $0.str("m") ?? "" }, label)
            XCTAssertEqual(t.media.map { $0.name ?? "" }, want.map { $0.str("alt") ?? "" }, label)
            XCTAssertEqual(t.media.map { m in m.w.flatMap { w in m.h.map { "\(w)x\($0)" } } ?? "" }, want.map { $0.str("dim") ?? "" }, label)
        }
    }

    /// While the to-do goes out and its second step still waits, every look at the log has it on Ben.
    func testOnItsPersonAllTheWhile() async throws {
        final class Looks: @unchecked Sendable {
            private let lock = NSLock()
            private var _bad = 0, _n = 0, _done = false
            var bad: Int { lock.withLock { _bad } }
            var n: Int { lock.withLock { _n } }
            var done: Bool { get { lock.withLock { _done } } set { lock.withLock { _done = newValue } } }
            func look(_ ok: Bool) { lock.withLock { _n += 1; if !ok { _bad += 1 } } }
        }
        let me = try LocalSigner(secret: Keys.generateSecret()), looks = Looks()
        let e = SyncEngine(config: .defaults(domain: "example.org"), db: try Database.memory(), signer: me, localOnly: true,
                           attachmentsDir: URL(fileURLWithPath: NSTemporaryDirectory()))
        defer { e.stop() }
        for i in 0..<40 {
            let g = "g\(i)", key = me.pubkey
            let local = e.enqueue(Actions.addTask(g, title: "Water the beds"))
            e.enqueue(Actions.assignTask(g, taskId: local, to: B, me: key))
            looks.done = false
            let watcher = Task.detached {
                while !looks.done {
                    let own = e.snapshot().filter { $0.tag("h") == g }
                    looks.look(Derive(events: own, me: key).tasks(g).map(\.assignee) == [B])
                }
            }
            for _ in 0..<100 where !e.outboxItems().isEmpty {
                await e.flush()
                try await Task.sleep(nanoseconds: 2_000_000)
            }
            looks.done = true
            await watcher.value
            XCTAssertTrue(e.outboxItems().isEmpty)
        }
        XCTAssertGreaterThan(looks.n, 40)
        XCTAssertEqual(looks.bad, 0, "of \(looks.n)")
    }

    /// "New to-do for Ben" with no connection: the assign is queued behind the 2100 and names it
    /// by its local id; shown on Ben at once, and sent with the signed id.
    func testAssignQueuedBehindItsTodo() async throws {
        let db = try Database(path: NSTemporaryDirectory() + "belfry-test-\(UUID().uuidString).sqlite")
        let me = try LocalSigner(secret: Keys.generateSecret())
        let e = SyncEngine(config: .defaults(domain: "example.org"), db: db, signer: me, localOnly: true,
                           attachmentsDir: URL(fileURLWithPath: NSTemporaryDirectory()))
        let local = e.enqueue(Actions.addTask("g", title: "Water the beds"))
        XCTAssertTrue(local.hasPrefix("local-"))
        e.enqueue(Actions.assignTask("g", taskId: local, to: B, me: me.pubkey))
        // while both wait: one to-do, already on B
        let before = Derive(events: e.snapshot(), me: me.pubkey).tasks("g")
        XCTAssertEqual(before.map(\.assignee), [B])
        // (enqueue starts a pass of its own: wait until the outbox is empty)
        for _ in 0..<100 where !e.outboxItems().isEmpty {
            await e.flush()
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTAssertTrue(e.outboxItems().isEmpty)
        let sent = e.snapshot()
        let made = try XCTUnwrap(sent.first { $0.kind == 2100 })
        let step = try XCTUnwrap(sent.first { $0.kind == 2101 })
        XCTAssertTrue(made.isValid && step.isValid)
        XCTAssertEqual(step.tag("e"), made.id)
        XCTAssertEqual(Derive(events: sent, me: me.pubkey).tasks("g").map(\.assignee), [B])
        // a step about something that was never sent can never go
        XCTAssertThrowsError(try e.resolveLocal([["e", "local-0000"]]))
        XCTAssertEqual(try e.resolveLocal([["e", local], ["h", "g"]]), [["e", made.id], ["h", "g"]])
    }

    /// The to-do is out, its step still waits (run 51721062138 looked just then: on nobody): it is
    /// on Ben all the same.
    func testAStepStillWaitingShowsOnTheSentTodo() throws {
        let me = try LocalSigner(secret: Keys.generateSecret())
        let e = SyncEngine(config: .defaults(domain: "example.org"), db: try .memory(), signer: me, localOnly: true,
                           attachmentsDir: URL(fileURLWithPath: NSTemporaryDirectory()))
        e.localHold = true
        let made = try me.signNow(EventTemplate(kind: 2100, content: "Water the beds", tags: Actions.addTask("g", title: "Water the beds").tags, createdAt: .now))
        e.add([made])
        e.noteSent("local-1", as: made.id)
        e.enqueue(Actions.assignTask("g", taskId: "local-1", to: B, me: me.pubkey))
        XCTAssertEqual(Derive(events: e.snapshot(), me: me.pubkey).tasks("g").map(\.assignee), [B])
    }

    func testRecentAssignees() {
        let task = ev(A, 2100, 100, Actions.taskTags("g"), "One")
        func give(_ by: String, _ to: String, _ at: Int) -> NostrEvent {
            ev(by, 2101, at, [["e", task.id], ["action", "assign"], ["p", to]] + Actions.taskTags("g"))
        }
        let d = Derive(events: [task, give(A, B, 110), give(B, C, 120), give(C, A, 130), give(A, B, 140),
                                ev(C, 2101, 150, [["e", task.id], ["action", "claim"]] + Actions.taskTags("g"))], me: A)
        XCTAssertEqual(d.recentAssignees(), [B, C])
    }

    /// Files on a conversation's to-do and comment (vectors/dm-todos.json "files").
    func testConversationFiles() throws {
        let v = try vector("dm-todos").dict("files")
        let people = v.strs("people")
        for w in v.list("write") {
            let f = w.dict("file")
            let file = DmFile(url: f.str("url") ?? "", mime: f.str("m") ?? "", key: f.str("key") ?? "", nonce: f.str("nonce") ?? "", x: f.str("x") ?? "",
                              ox: f.str("ox") ?? "", size: f.int("size") ?? 0, name: f.str("name"), dim: f.str("dim"))
            XCTAssertEqual(ConvTodos.imeta(file), w.strs("imeta"), w.str("name") ?? "")
        }
        func same(_ t: (sealed: [DmFile], plain: [Media]), _ want: [[String: Any]], _ label: String) {
            let got: [[String?]] = t.sealed.map { [$0.url, $0.mime, $0.name, $0.dim, "sealed", $0.key.isEmpty ? "no" : "yes"] }
                + t.plain.map { m in [m.url, m.mime, m.name, nil, "plain", "yes"] }
            let exp: [[String?]] = want.map { [$0.str("url"), $0.str("m"), $0.str("alt"), ($0["sealed"] as? Bool) == true ? $0.str("dim") : nil,
                                               ($0["sealed"] as? Bool) == true ? "sealed" : "plain", ($0["readable"] as? Bool) == false ? "no" : "yes"] }
            XCTAssertEqual(got, exp, label)
        }
        for c in v.list("cases") {
            let label = c.str("name") ?? ""
            let rumors = try events(c["rumors"])
            for r in rumors { XCTAssertEqual(r.id, r.computedId, label) }
            let dropped = Set(c.strs("dropped"))
            for r in rumors { XCTAssertEqual(ConvTodos.dropWhy(r, people: people) != nil, dropped.contains(r.id), label) }
            let got = ConvTodos.fold(rumors, people: people)
            let want = c.list("todos")
            XCTAssertEqual(got.map(\.title), want.map { $0.str("title") ?? "" }, label)
            for (t, w) in zip(got, want) {
                same((t.files, t.media), w.list("files"), label)
                XCTAssertEqual(t.comments.map(\.text), w.list("comments").map { $0.str("text") ?? "" }, label)
                for (cm, cw) in zip(t.comments, w.list("comments")) { same((cm.files, cm.media), cw.list("files"), label + " comment") }
            }
        }
    }

    /// MSG-111: a line holding only `---` is where a message folds.
    func testAuthorFold() {
        XCTAssertNil(Markdown.fold("One line"))
        XCTAssertNil(Markdown.fold("a --- b\nc"))
        XCTAssertNil(Markdown.fold("---\nonly after"))
        XCTAssertEqual(Markdown.fold("Website updated\n---\nThe details")?.before, "Website updated")
        XCTAssertEqual(Markdown.fold("Website updated\n  ---  \r\nThe details\n---\nmore")?.after, "The details\n---\nmore")
        XCTAssertNil(Markdown.fold("```\n---\n```"))
        XCTAssertEqual(Markdown.fold("Top\n```\n---\n```\n---\nRest")?.before, "Top\n```\n---\n```")
        XCTAssertNil(Markdown.fold("Top\n----\nRest"))
        // a short message that would never fold by its length folds too (the lead's check)
        let short = Markdown.fold("Website updated\n---\nHome page\nAbout\nContact")
        XCTAssertEqual(short?.before, "Website updated")
        XCTAssertEqual(short?.after, "Home page\nAbout\nContact")
        // one-line snippets use only what is before the line (the lead, 2026-12-20)
        XCTAssertEqual(Markdown.beforeFold("Website updated\n---\nHome page"), "Website updated")
        XCTAssertEqual(Markdown.beforeFold("No line here"), "No line here")
        XCTAssertEqual(ChannelLog.short("Website updated\n---\nHome page"), "Website updated")
        XCTAssertEqual(References.excerpt("Website updated\n---\nHome page"), "Website updated")
    }
}
