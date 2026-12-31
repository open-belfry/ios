import XCTest
@testable import BelfryCore

/// A kind 5 counts only for what its own author wrote; a 9005 for all. What is gone is gone everywhere.
final class GoneTests: XCTestCase {
    private let me = String(repeating: "a", count: 64)
    private let ana = String(repeating: "b", count: 64)
    private let sam = String(repeating: "c", count: 64)
    private let key = String(repeating: "d", count: 64)
    private var n = 0

    private func ev(_ by: String, _ kind: Int, _ at: Int, _ tags: [Tag], _ text: String = "") -> NostrEvent {
        n += 1
        let hex = String(n, radix: 16)
        return NostrEvent(id: String(repeating: "0", count: 64 - hex.count) + hex, pubkey: by, createdAt: at, kind: kind, tags: tags, content: text)
    }

    private func derive(_ e: [NostrEvent]) -> Derive { Derive(events: e, me: me) }

    func testMessagesRepliesAndReactions() {
        let m = ev(ana, 9, 100, [["h", "garden"]], "Seeds are here")
        let reply = ev(ana, 1111, 110, [["h", "garden"], ["E", m.id], ["e", m.id]], "In the shed")
        let heart = ev(ana, 7, 120, [["h", "garden"], ["e", m.id]], "❤️")
        let all = [m, reply, heart]
        func off(_ by: String, _ kind: Int = 5) -> [NostrEvent] { all.map { ev(by, kind, 200, [["h", "garden"], ["e", $0.id]]) } }
        func shown(_ e: [NostrEvent]) -> [Bool] {
            let d = derive(e)
            return [d.message("garden", m.id) != nil, !d.threadReplies("garden", m.id).isEmpty, d.reactions("garden")[m.id]?.isEmpty == false]
        }
        XCTAssertEqual(shown(all), [true, true, true])
        XCTAssertEqual(shown(all + off(sam)), [true, true, true], "another person's kind 5 counts for nothing")
        // in every order the author's counts, also next to another person's
        XCTAssertEqual(shown(all + off(ana) + off(sam)), [false, false, false])
        XCTAssertEqual(shown(off(sam) + off(ana) + all), [false, false, false])
        XCTAssertEqual(shown(all + off(key, 9005)), [false, false, false])
    }

    func testMentionsLeaveOutWhatIsDeleted() {
        let m = ev(ana, 9, 100, [["h", "garden"], ["p", me]], "Can you come?")
        let r = ev(sam, 1111, 110, [["h", "garden"], ["E", m.id], ["e", m.id], ["p", me]], "Please do")
        XCTAssertEqual(derive([m, r]).mentionsOfMe().map(\.id), [r.id, m.id])
        XCTAssertEqual(derive([m, r, ev(sam, 5, 200, [["h", "garden"], ["e", m.id]])]).mentionsOfMe().map(\.id), [r.id, m.id])
        XCTAssertEqual(derive([m, r, ev(ana, 5, 200, [["h", "garden"], ["e", m.id]])]).mentionsOfMe().map(\.id), [r.id])
        XCTAssertEqual(derive([m, r, ev(key, 9005, 200, [["h", "garden"], ["e", r.id]])]).mentionsOfMe().map(\.id), [m.id])
    }

    func testAPictureOfADeletedMessageHasNoSource() {
        let url = "https://files.example.org/seeds.jpg"
        let m = ev(ana, 9, 100, [["h", "garden"], ["imeta", "url " + url, "m image/jpeg"]])
        XCTAssertEqual(derive([m]).mediaSource(url)?.message, m.id)
        XCTAssertNil(derive([m, ev(ana, 5, 200, [["h", "garden"], ["e", m.id]])]).mediaSource(url))
    }

    func testATodoAndItsComments() {
        let list = Derive.listIdFor("garden")
        let todo = ev(ana, 2100, 100, [["h", "garden"], ["t", list]], "Water the beds")
        let kept = ev(ana, 2103, 110, [["h", "garden"], ["t", list], ["e", todo.id]], "Twice a week")
        let gone = ev(sam, 2103, 120, [["h", "garden"], ["t", list], ["e", todo.id]], "Never mind")
        let done = ev(sam, 2101, 130, [["h", "garden"], ["t", list], ["e", todo.id], ["action", "done"]])
        let all = [ev(key, 39000, 50, [["d", "garden"], ["name", "Garden"], ["public"], ["open"]]), todo, kept, gone, done]
        func comments(_ e: [NostrEvent]) -> [[String]] {
            let d = derive(e)
            let lines = d.todoLines("garden", todo.id).compactMap { l -> String? in if case .comment(let t) = l.what { return t }; return nil }
            return [d.tasks("garden").first?.comments.map(\.text) ?? [], lines]
        }
        let both = ["Twice a week", "Never mind"], one = ["Twice a week"]
        func off(_ by: String, _ e: NostrEvent, _ kind: Int = 5) -> NostrEvent { ev(by, kind, 200, [["h", "garden"], ["e", e.id]]) }
        XCTAssertEqual(comments(all), [both, both])
        XCTAssertEqual(comments(all + [off(ana, gone)]), [both, both], "another person's kind 5")
        XCTAssertEqual(comments(all + [off(sam, gone)]), [one, one])
        XCTAssertEqual(comments(all + [off(key, gone, 9005)]), [one, one])
        // a deleted to-do is in nobody's activity, neither made nor completed
        XCTAssertEqual(derive(all).personActivity(of: sam).count, 1)
        XCTAssertEqual(derive(all + [off(key, todo, 9005)]).personActivity(of: sam).count, 0)
        XCTAssertEqual(derive(all + [off(key, todo, 9005)]).personActivity(of: ana).count, 0)
    }

    /// MSG-24: the log says that something was posted, never what, once it is deleted.
    func testTheLogKeepsNoWordsOfWhatIsDeleted() {
        let h = ["h", "garden"], list = Derive.listIdFor("garden")
        let m = ev(ana, 9, 100, [h], "The secret plan")
        let edit = ev(ana, 1010, 110, [h, ["e", m.id]], "The secret plan, again")
        let reply = ev(ana, 1111, 120, [h, ["E", m.id], ["e", m.id]], "The secret reply")
        let mail = ev(key, 9, 130, [h, ["mail-from", "lou@example.org"], ["subject", "The secret subject"], ["client", "belfry-mail"]], "Dear all")
        let todo = ev(ana, 2100, 140, [h, ["t", list], ["title", "The secret to-do"]], "The secret to-do")
        let comment = ev(ana, 2103, 150, [h, ["t", list], ["e", todo.id]], "The secret comment")
        let done = ev(ana, 2101, 160, [h, ["t", list], ["e", todo.id], ["action", "done"]])
        let other = ev(sam, 9, 170, [h], "Tea at four")
        let all = [m, edit, reply, mail, todo, comment, done, other]
        func lines(_ e: [NostrEvent]) -> [LogItem] { derive(e).channelLog("garden") }
        let before = lines(all)
        XCTAssertEqual(before.count, all.count)
        XCTAssertEqual(before.filter { $0.detail?.contains("ecret") == true }.count, 7)
        // another person's kind 5: nothing changes
        let targets = [m, reply, mail, todo, comment]
        let byOther = lines(all + targets.map { ev(sam, 5, 200, [h, ["e", $0.id]]) }).filter { $0.ev.kind != 5 }
        XCTAssertEqual(byOther.map(\.detail), before.map(\.detail))
        // the author's own, and a steward's through the belfry
        for (kind, by) in [(5, nil), (9005, key)] as [(Int, String?)] {
            let after = lines(all + targets.map { ev(by ?? $0.pubkey, kind, 200, [h, ["e", $0.id]]) }).filter { $0.ev.kind != kind }
            XCTAssertEqual(after.map(\.text), before.map(\.text), "the lines stay")
            XCTAssertEqual(after.compactMap(\.detail), ["Tea at four"], "kind \(kind)")
            XCTAssertNil(after.first { $0.ev.id == m.id }?.go)
        }
    }

    /// docs/moderation.md, "The Activity log": who deleted whose message.
    func testTheLogSaysWhoDeletedWhat() {
        let h = ["h", "garden"], target = String(repeating: "9", count: 64)
        let names = [ev(ana, 0, 10, [], #"{"name":"Ana"}"#), ev(sam, 0, 10, [], #"{"name":"Sam"}"#)]
        func line(_ by: String, _ tags: [Tag], held: [NostrEvent] = [], e: String? = nil, kind: Int = 9005) -> String? {
            let x = ev(by, kind, 200, [h, ["e", e ?? target]] + tags)
            let d = Derive(events: names + held + [x], context: WorldContext(me: me, groupsKey: key))
            return d.channelLog("garden").first { $0.ev.id == x.id }.map { d.logWho("garden", d.logAuthor(x)) + " " + $0.text }
        }
        XCTAssertEqual(line(key, [["by", sam], ["p", ana], ["k", "9"]]), "Sam deleted a message by Ana")
        XCTAssertEqual(line(key, [["by", sam], ["p", ana], ["k", "2100"]]), "Sam deleted a to-do by Ana")
        XCTAssertEqual(line(key, [["by", sam], ["p", ana], ["k", "9"], ["thread", "1"]]), "Sam deleted a thread by Ana")
        XCTAssertEqual(line(key, [["by", ana], ["p", ana], ["k", "9"]]), "Ana deleted their message")
        XCTAssertEqual(line(key, [["by", me], ["p", me], ["k", "9"]]), "You deleted your message")
        XCTAssertEqual(line(key, [["by", sam], ["p", me], ["k", "9"]]), "Sam deleted your message")
        XCTAssertEqual(line(key, [["by", me], ["p", ana], ["k", "9"]]), "You deleted a message by Ana")
        XCTAssertEqual(line(key, [["by", sam], ["p", ana], ["k", "2103"]]), "Sam deleted a comment by Ana")
        XCTAssertEqual(line(key, [["by", sam], ["p", target], ["k", "9"]]), "Sam deleted a message by somebody")
        XCTAssertEqual(line(key, [["by", sam], ["p", key], ["k", "9"]]), "Sam deleted an e-mail")
        let own = ev(key, 9, 100, [h], "Ana joined")
        XCTAssertEqual(line(key, [["by", sam], ["p", key], ["k", "9"]], held: [own], e: own.id), "Sam deleted a message by the belfry")
        // `by` counts from the groups key only: anyone else is named themselves
        XCTAssertEqual(line(ana, [["by", sam], ["p", sam], ["k", "9"]]), "Ana deleted a message by Sam")
        XCTAssertEqual(line(ana, []), "Ana deleted a message")
        // the author's own kind 5 reads the same; its kind from `k`, else from the event while it is held
        XCTAssertEqual(line(ana, [["k", "9"]], kind: 5), "Ana deleted their message")
        XCTAssertEqual(line(me, [], kind: 5), "You deleted your message")
        XCTAssertEqual(line(ana, [["k", "7"]], kind: 5), "Ana took back a reaction")
        let comment = ev(ana, 2103, 100, [h], "Twice a week"), heart = ev(ana, 7, 100, [h, ["e", target]], "❤️")
        XCTAssertEqual(line(ana, [], held: [comment], e: comment.id, kind: 5), "Ana deleted their comment")
        XCTAssertEqual(line(ana, [], held: [heart], e: heart.id, kind: 5), "Ana took back a reaction")
        XCTAssertEqual(line(ana, [["k", "30078"]], kind: 5), "Ana deleted something")
        XCTAssertNil(line(sam, [], held: [comment], e: comment.id, kind: 5), "it deletes nothing")
        // no line: a part of a larger deletion, the belfry's housekeeping
        XCTAssertNil(line(key, [["by", sam], ["p", ana], ["k", "9"], ["part", target]]))
        XCTAssertNil(line(key, []))
    }

    /// Its author deletes a to-do with a 2101: neither "made" nor "completed" stays on a profile, nor its
    /// title in the log. Another person's 2101 `delete` does nothing.
    func testATodoItsAuthorDeleted() {
        let h = ["h", "garden"], list = Derive.listIdFor("garden")
        let group = ev(key, 39000, 50, [["d", "garden"], ["name", "Garden"], ["public"], ["open"]])
        let todo = ev(ana, 2100, 100, [h, ["t", list]], "Water the beds")
        let done = ev(sam, 2101, 110, [h, ["t", list], ["e", todo.id], ["action", "done"]])
        func delete(_ by: String) -> NostrEvent { ev(by, 2101, 200, [h, ["t", list], ["e", todo.id], ["action", "delete"]]) }
        func shown(_ e: [NostrEvent]) -> [Int] {
            let d = derive([group, todo, done] + e)
            return [d.personActivity(of: ana).count, d.personActivity(of: sam).count, d.channelLog("garden").filter { $0.detail == "Water the beds" && $0.ev.createdAt < 200 }.count]
        }
        XCTAssertEqual(shown([]), [1, 1, 2])
        XCTAssertEqual(shown([delete(sam)]), [1, 1, 2])
        XCTAssertEqual(shown([delete(ana)]), [0, 0, 0])
    }

    /// A comment goes with its to-do, in the log too.
    func testTheLogKeepsNoCommentOfADeletedTodo() {
        let h = ["h", "garden"], list = Derive.listIdFor("garden")
        let todo = ev(ana, 2100, 100, [h, ["t", list]], "Water the beds")
        let comment = ev(sam, 2103, 110, [h, ["t", list], ["e", todo.id]], "The beds at the back")
        func said(_ e: [NostrEvent]) -> [String?] { derive(e).channelLog("garden").filter { $0.ev.id == comment.id }.map(\.detail) }
        XCTAssertEqual(said([todo, comment]), ["The beds at the back"])
        XCTAssertEqual(said([todo, comment, ev(key, 9005, 200, [h, ["e", todo.id]])]), [nil])
        XCTAssertEqual(said([todo, comment, ev(ana, 2101, 200, [h, ["t", list], ["e", todo.id], ["action", "delete"]])]), [nil])
    }

    func testADropBoxIsEndedOnlyByItsOwnAuthor() {
        let token = "token-of-ana"
        let later = Int.now + 86400
        func box(_ by: String, _ at: Int, _ until: Int) -> NostrEvent {
            ev(by, 30078, at, [["d", "drop:" + token], ["h", "garden"], ["expiration", String(until)]])
        }
        func off(_ e: NostrEvent) -> NostrEvent {
            ev(e.pubkey, 5, 300, [["h", "garden"], ["e", e.id], ["a", "30078:\(e.pubkey):drop:\(token)"]])
        }
        func kind(_ e: [NostrEvent]) -> RefShown { derive(e).refShown(.drop(token)) }
        let real = box(ana, 100, later), other = box(sam, 90, later), old = box(sam, 90, 95)
        XCTAssertEqual(kind([real]).kind, .drop)
        for list in [[other, real, off(other)], [off(other), real, other], [old, real], [real, old]] {
            XCTAssertEqual(kind(list).kind, .drop, "somebody else's event with the same token ends nothing")
            XCTAssertEqual(kind(list).until, later)
        }
        XCTAssertEqual(kind([real, off(real)]).kind, .deleted)
        XCTAssertEqual(kind([old]).kind, .deleted)
        // the newest of one person decides
        XCTAssertEqual(kind([real, box(ana, 200, 250)]).kind, .deleted)
        XCTAssertEqual(derive([]).refShown(.drop(token)).name, "a drop box")
    }
}
