import XCTest
@testable import BelfryCore

private let A = String(repeating: "a", count: 64)
private let B = String(repeating: "b", count: 64)

private func ev(_ pk: String, _ kind: Int, _ at: Int, _ tags: [Tag], _ c: String = "") -> NostrEvent {
    NostrEvent(id: Crypto.sha256("\(pk)\(kind)\(at)\(tags)\(c)").hex, pubkey: pk, createdAt: at, kind: kind, tags: tags, content: c)
}

/// The to-do in one shape: due date (vectors/one-shape.json "due"), its edits (by anyone, CH-106), the lines.
final class TodoShapeTests: XCTestCase {
    func testDueVector() throws {
        for c in try vector("one-shape").dict("due").list("cases") {
            XCTAssertEqual(TodoDue.parse(tags(c["tags"])), c.int("expect"), c.str("name") ?? "")
        }
    }

    func testTheAuthorsEditSetsAndClearsTheDueDate() throws {
        let task = ev(A, 2100, 100, Actions.taskTags("g") + [["q", "m1"]], "Bring the cable")
        let set = Actions.setTaskDue(task, title: "Bring the cable", due: 1795100000)
        XCTAssertEqual(set.kind, 1010)
        XCTAssertEqual(set.content, "Bring the cable")
        XCTAssertEqual(set.tags, Actions.taskTags("g") + [["q", "m1"], ["e", task.id], ["k", "2100"], ["due", "1795100000"]])
        let e1 = ev(A, 1010, 110, set.tags, set.content)
        var d = Derive(events: [task, e1], me: B)
        XCTAssertEqual(d.tasks("g").first?.due, 1795100000)
        // CH-106: someone else's edit counts too
        let other = ev(B, 1010, 120, Actions.setTaskDue(task, title: "Bring the cable", due: 5).tags, "Bring the cable")
        d = Derive(events: [task, e1, other], me: B)
        XCTAssertEqual(d.tasks("g").first?.due, 5)
        // an edit without a due clears it, with a line each time
        let clear = ev(A, 1010, 130, Actions.setTaskDue(task, title: "Bring the cable", due: nil).tags, "Bring the cable")
        d = Derive(events: [task, e1, other, clear], me: B)
        XCTAssertNil(d.tasks("g").first?.due)
        let dues = d.todoLines("g", task.id).compactMap { l -> Int?? in if case .due(let x) = l.what { return x } else { return nil } }
        XCTAssertEqual(dues, [1795100000, 5, nil])
    }

    /// CH-106: anyone who may do a to-do edits its title, description and due date; each change is
    /// a line that names what changed, and every version can be read again.
    func testEditsByAnyoneAreVersionsWithALineEach() throws {
        let pic = "https://files.example.org/a.jpg"
        let task = ev(A, 2100, 100, Actions.taskTags("g") + [["imeta", "url " + pic, "m image/jpeg"]], "Bring the cable\n" + pic)
        var d = Derive(events: [task], me: B)
        let t0 = try XCTUnwrap(d.tasks("g").first)
        XCTAssertEqual(t0.title, "Bring the cable")
        // B, not its author, gives it a new title: the file's address stays in the text, the imeta in the tags
        let content = Actions.todoContent(title: "  Bring the long cable ", media: t0.media)
        XCTAssertEqual(content, "Bring the long cable\n" + pic)
        let retitle = Actions.editTask(task, current: d.todoCurrentTags(task.id), title: content, due: t0.due, description: t0.about)
        let e1 = ev(B, 1010, 110, retitle.tags, retitle.content)
        d = Derive(events: [task, e1], me: A)
        let t1 = try XCTUnwrap(d.tasks("g").first)
        XCTAssertEqual(t1.title, "Bring the long cable")
        XCTAssertEqual(t1.media.map(\.url), [pic])
        XCTAssertEqual(t1.author, A)
        XCTAssertEqual(d.todoCurrentContent(task.id), content)
        // then a description and a due date in one version, by A, written from the text as it stands
        let more = Actions.editTask(task, current: d.todoCurrentTags(task.id), title: try XCTUnwrap(d.todoCurrentContent(task.id)), due: 1795100000, description: "From the store room")
        let e2 = ev(A, 1010, 120, more.tags, more.content)
        // an edit without a title counts for nothing; a deleted one neither
        let empty = ev(B, 1010, 130, [["e", task.id], ["k", "2100"]] + Actions.taskTags("g"), "  ")
        d = Derive(events: [task, e1, e2, empty], me: A)
        let t2 = try XCTUnwrap(d.tasks("g").first)
        XCTAssertEqual(t2.title, "Bring the long cable")
        XCTAssertEqual(t2.about, "From the store room")
        XCTAssertEqual(t2.due, 1795100000)
        XCTAssertEqual(d.todoVersions(task.id).map(\.title), ["Bring the cable", "Bring the long cable", "Bring the long cable"])
        XCTAssertEqual(d.todoVersions(task.id).map(\.by), [A, B, A])
        let lines = d.todoLines("g", task.id)
        XCTAssertEqual(lines.map(\.id), [task.id, e1.id, e2.id])
        guard case .edited(let c1) = lines[1].what, case .edited(let c2) = lines[2].what else { return XCTFail("no edit lines") }
        XCTAssertEqual(lines[1].author, B)
        XCTAssertEqual(c1.words { "\($0)" }, "changed the title")
        XCTAssertEqual(c2.words { "\($0)" }, "changed the description and set the due date to 1795100000")
        var gone = TodoChange()
        gone.description = true; gone.descriptionRemoved = true; gone.title = true; gone.dueChanged = true
        XCTAssertEqual(gone.words { "\($0)" }, "changed the title, removed the description and removed the due date")
    }

    /// CH-107: a steward's delete through the belfry is a 9005 naming the 2100: the to-do is gone.
    func testAStewardsDeleteRemovesTheTodo() throws {
        let task = ev(A, 2100, 100, Actions.taskTags("g"), "Fix the gate")
        let keep = ev(A, 2100, 101, Actions.taskTags("g"), "Paint the gate")
        let gone = ev(B, 9005, 120, [["h", "g"], ["e", task.id]])
        XCTAssertEqual(Derive(events: [task, keep], me: A).tasks("g").map(\.title), ["Fix the gate", "Paint the gate"])
        XCTAssertEqual(Derive(events: [task, keep, gone], me: A).tasks("g").map(\.title), ["Paint the gate"])
    }

    /// CH-125: the top bar says what is attached; a long text folds.
    func testAFoldedTextKeepsItsParagraphsAndEndsOnAWord() {
        XCTAssertEqual(TodoDue.folded("Short one."), "Short one.")
        let text = "We meet at the hall at 9. Bring gloves and a rake if you have one.\n\n- The beds along the canal first, then the path to the gate\n- Ben brings the trailer for the green waste\n- Emma asks the city for twenty bags\n- Lunch is soup"
        XCTAssertEqual(TodoDue.folded(text), "We meet at the hall at 9. Bring gloves and a rake if you have one.\n\n- The beds along the canal first, then the path to the gate …")
        // a line that does not fit is cut after a whole word, never inside a link
        let long = String(repeating: "word ", count: 30) + "https://example.org/a-very-long-address-that-would-be-cut " + String(repeating: "more ", count: 40)
        let g = TodoDue.folded(long)
        XCTAssertTrue(g.hasSuffix(" …"))
        XCTAssertLessThanOrEqual(g.count, 4 * 48 + 2)
        XCTAssertFalse(g.contains("https://"), "the link does not fit whole, so it is left out")
        XCTAssertTrue(long.hasPrefix(String(g.dropLast(2))))
    }

    func testAttachedCountsAndTheFold() throws {
        let pic = Media(url: "https://f.example.org/a.jpg", mime: "image/jpeg")
        let pdf = Media(url: "https://f.example.org/x1", mime: "application/pdf", name: "plan.pdf")
        let pdf2 = Media(url: "https://f.example.org/notes.pdf?x=1", mime: "application/octet-stream")
        let mp3 = Media(url: "https://f.example.org/x2", mime: "audio/mp3")
        let doc = Media(url: "https://f.example.org/x3", mime: "application/octet-stream")
        XCTAssertTrue(TodoAttached.of([]).none)
        XCTAssertEqual(TodoAttached.of([pic, pdf]).words, "1 picture, 1 PDF")
        XCTAssertEqual(TodoAttached.of([pic, pic, pdf, pdf2]).fileText, "2 PDF") // the same address counts once
        XCTAssertEqual(TodoAttached.of([pic, pic, pdf, pdf2]).pictures, 1)
        XCTAssertEqual(TodoAttached.of([pdf, mp3]).fileText, "1 PDF · 1 MP3")
        XCTAssertEqual(TodoAttached.of([pdf, mp3, doc]).fileText, "3 files")
        XCTAssertEqual(TodoAttached.kind(doc), "FILE")
        // a comment's files count too
        let comment = TodoEntry(id: "c", author: A, at: 1, what: .comment("see"), media: [Media(url: "https://f.example.org/b.png", mime: "image/png")])
        XCTAssertEqual(TodoAttached.of([pic], lines: [comment]).words, "2 pictures")
        XCTAssertFalse(TodoDue.isLong("The left hinge is loose."))
        XCTAssertTrue(TodoDue.isLong(String(repeating: "a", count: 181)))
        XCTAssertTrue(TodoDue.isLong("a\nb\nc\nd\ne"))
    }

    func testLinesWeaveActionsAndComments() throws {
        let task = ev(A, 2100, 100, Actions.taskTags("g"), "Fix the gate")
        let claim = ev(B, 2101, 110, [["e", task.id], ["action", "claim"]] + Actions.taskTags("g"))
        let comment = ev(A, 2103, 120, [["e", task.id]] + Actions.taskTags("g"), "Thanks")
        let done = ev(B, 2101, 130, [["e", task.id], ["action", "done"]] + Actions.taskTags("g"))
        let d = Derive(events: [task, claim, comment, done], me: A)
        XCTAssertEqual(d.todoLines("g", task.id).map(\.what), [.made(from: nil), .claimed, .comment("Thanks"), .done])
        XCTAssertEqual(d.tasks("g").first?.doneAt, 130)
    }

    /// CH-87: a done to-do's timeline, newest first, only the steps that happened.
    func testDoneTimeline() throws {
        let task = ev(A, 2100, 100, Actions.taskTags("g"), "Fix the gate")
        let assign = ev(A, 2101, 105, [["e", task.id], ["action", "assign"], ["p", B]] + Actions.taskTags("g"))
        let edit = ev(A, 1010, 108, Actions.setTaskDue(task, title: "Fix the gate", due: nil).tags, "Fix the gate")
        let unassign = ev(A, 2101, 106, [["e", task.id], ["action", "unassign"], ["p", B]] + Actions.taskTags("g"))
        let claim = ev(B, 2101, 110, [["e", task.id], ["action", "claim"]] + Actions.taskTags("g"))
        let comment = ev(A, 2103, 120, [["e", task.id]] + Actions.taskTags("g"), "Thanks")
        let letGo = ev(B, 2101, 122, [["e", task.id], ["action", "unclaim"]] + Actions.taskTags("g"))
        let claim2 = ev(B, 2101, 125, [["e", task.id], ["action", "claim"]] + Actions.taskTags("g"))
        let done = ev(B, 2101, 130, [["e", task.id], ["action", "done"]] + Actions.taskTags("g"))
        let d = Derive(events: [task, assign, unassign, edit, claim, comment, letGo, claim2, done], me: A)
        let steps = d.todoTimeline("g", task.id)
        XCTAssertEqual(steps.map(\.kind), [.done, .taken, .unassigned, .taken, .edited, .unassigned, .assigned(to: B), .made])
        XCTAssertEqual(steps.map(\.at), [130, 125, 122, 110, 108, 106, 105, 100])
        XCTAssertEqual(d.todoDoneBy("g", try XCTUnwrap(d.tasks("g").first))?.by, B)
        // reopened: on top, and no longer done
        let undone = ev(A, 2101, 140, [["e", task.id], ["action", "undone"]] + Actions.taskTags("g"))
        let d2 = Derive(events: [task, assign, unassign, edit, claim, comment, letGo, claim2, done, undone], me: A)
        XCTAssertEqual(d2.todoTimeline("g", task.id).first?.kind, .reopened)
        XCTAssertNil(d2.todoDoneBy("g", try XCTUnwrap(d2.tasks("g").first)))
    }

    /// A held comment reacts like a message; the ⋯ menu's link opens the to-do (SPEC 19.61).
    func testCommentReactionAndTodoLink() throws {
        let task = ev(A, 2100, 100, Actions.taskTags("g"), "Fix the gate")
        let comment = ev(A, 2103, 120, [["e", task.id]] + Actions.taskTags("g"), "Thanks")
        let m = try XCTUnwrap(Derive(events: [task, comment], me: B).todoComment(comment.id))
        XCTAssertEqual(m.text, "Thanks")
        let r = Actions.react("g", messageId: m.ev.id, author: m.ev.pubkey, emoji: "👍", kind: m.ev.kind)
        let d = Derive(events: [task, comment, ev(B, 7, 130, r.tags, r.content)], me: B)
        XCTAssertEqual(d.reactions("g")[comment.id]?.first?.emoji, "👍")
        XCTAssertNotNil(d.reactions("g")[comment.id]?.first?.mine)
        XCTAssertEqual(d.todoLines("g", task.id).count, 2) // the reaction is no line of the to-do
        XCTAssertNil(d.todoComment(task.id))
        XCTAssertTrue(d.todoURL("g", task.id).hasSuffix("/#/c/g/todo/" + task.id))
    }
}

/// The to-do's description (the lead's ruling, docs/one-shape.md): ["description", Markdown ≤ 2000]
/// on the 2100, changed by its author's 1010 like the due date; none → the source message's text.
final class TodoDescriptionTests: XCTestCase {
    func testTagThenEditThenTheDueKeepsIt() throws {
        let task = ev(A, 2100, 100, Actions.taskTags("g") + [["description", "  Bring the **reel** "]], "Bring the cable")
        var d = Derive(events: [task], me: A)
        XCTAssertEqual(d.tasks("g").first?.about, "Bring the **reel**")
        // the author changes it; the due date set later keeps it (current tags = the edit's)
        let e1 = Actions.editTask(task, current: d.todoCurrentTags(task.id), title: task.content, due: nil, description: "From the store room")
        XCTAssertEqual(e1.tags, Actions.taskTags("g") + [["e", task.id], ["k", "2100"], ["description", "From the store room"]])
        let ev1 = ev(A, 1010, 110, e1.tags, e1.content)
        d = Derive(events: [task, ev1], me: A)
        XCTAssertEqual(d.tasks("g").first?.about, "From the store room")
        XCTAssertEqual(d.todoCurrentTags(task.id), Actions.taskTags("g") + [["description", "From the store room"]])
        let e2 = Actions.setTaskDue(task, title: task.content, due: 1795100000, current: d.todoCurrentTags(task.id))
        let ev2 = ev(A, 1010, 120, e2.tags, e2.content)
        d = Derive(events: [task, ev1, ev2], me: A)
        XCTAssertEqual(d.tasks("g").first?.about, "From the store room")
        XCTAssertEqual(d.tasks("g").first?.due, 1795100000)
        // emptied: none
        let e3 = Actions.editTask(task, current: d.todoCurrentTags(task.id), title: task.content, due: 1795100000, description: "  ")
        XCTAssertFalse(e3.tags.contains { $0.first == "description" })
        let ev3 = ev(A, 1010, 130, e3.tags, e3.content)
        d = Derive(events: [task, ev1, ev2, ev3], me: A)
        XCTAssertNil(d.tasks("g").first?.about)
        XCTAssertEqual(d.tasks("g").first?.due, 1795100000)
        // CH-106: an edit by someone else is the to-do's next version
        let other = ev(B, 1010, 140, Actions.editTask(task, current: [], title: "x", due: nil, description: "yes").tags, "x")
        d = Derive(events: [task, ev1, ev2, ev3, other], me: A)
        XCTAssertEqual(d.tasks("g").first?.about, "yes")
        XCTAssertEqual(d.tasks("g").first?.title, "x")
        XCTAssertNil(d.tasks("g").first?.due)
    }

    func testLimitAndFallback() throws {
        let long = String(repeating: "a", count: 2100)
        XCTAssertEqual(TodoDue.description([["description", long]])?.utf16.count, 2000)
        XCTAssertNil(TodoDue.description([["description", ""]]))
        // no description: the message it was made from, when it says more than the title
        let msg = ev(B, 9, 90, [["h", "g"]], "Bring the extension reel from the store room")
        let task = ev(A, 2100, 100, Actions.taskTags("g") + [["q", msg.id]], "Bring the reel")
        let d = Derive(events: [msg, task], me: A)
        let t = try XCTUnwrap(d.tasks("g").first)
        XCTAssertEqual(d.todoDescription("g", t), "Bring the extension reel from the store room")
        let same = ev(A, 2100, 101, Actions.taskTags("g") + [["q", msg.id]], "Bring the extension reel from the store room")
        let d2 = Derive(events: [msg, same], me: A)
        XCTAssertNil(d2.todoDescription("g", try XCTUnwrap(d2.tasks("g").first)))
    }
}

final class TodoDescriptionVectorTests: XCTestCase {
    func testVector() throws {
        for c in try vector("one-shape").dict("description").list("cases") {
            XCTAssertEqual(TodoDue.resolve(tags: tags(c["tags"]), title: c.str("title") ?? "", source: c.str("source")),
                           c.str("expect"), c.str("name") ?? "")
        }
    }
}
