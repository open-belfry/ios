import BelfryCore
import Foundation

// Deleted and archived groups (SPEC 19.30): asking the groups relay whether it still has the
// groups this device knows (and the ones named by cards it knows nothing about), and archiving /
// unarchiving.

extension AppModel {
    /// Nothing is written in this group here: it is archived or deleted.
    func locked(_ id: String) -> Bool { derive.isLocked(id) }

    /// Asks the groups relay about ONLY, or about every channel and group this device has nothing
    /// of its own about (`Derive.presenceCandidates`, web groupstate.ts): its 39000 and its own
    /// 9007 / 9002 / 9008, up to EOSE. Found: its events go into the log and any absent mark goes.
    /// Answered with nothing: absent (deleted). No answer: unknown, nothing changes. Never as a
    /// guest, never in the demo, never for a group my outbox still holds events of, never one
    /// asked a moment ago (10 s; an absent one after 5 min).
    func checkGroups(_ only: [String]? = nil) async {
        guard let engine, !engine.localOnly, !guestReading, phase == .ready else { return }
        let d = derive
        if d.amGuest || d.isGuest(me) { return }
        if only == nil {
            if let at = presenceAt, Date().timeIntervalSince(at) < 60 { return }
            presenceAt = Date()
        }
        let candidates = (only ?? d.presenceCandidates()).filter { Derive.deletableByAbsence($0) && !d.knowsMeta($0) }
        let outbox = Set(engine.outboxItems().compactMap { $0.tags.first { $0.count >= 2 && $0[0] == "h" }?[1] })
        let ids = GroupPresence.due(candidates, outbox: outbox, last: presenceAsked, absent: groupsAbsent, now: .now)
        guard !ids.isEmpty else { return }
        for id in ids { presenceAsked[id] = .now }
        var now = groupsAbsent
        for q in GroupPresence.questions(ids) {
            let answer = await engine.queryPaged(.groups, GroupPresence.filters(q), timeout: 8) // signed in and whole: a cut answer makes a group look gone
            guard self.engine === engine else { return } // signed out or switched meanwhile
            if let answer, !answer.isEmpty { engine.add(answer) }
            if let next = derive.presenceAfter(asked: q, answer: answer, was: now) { now = next }
            else { for id in q { presenceAsked[id] = nil } } // no answer: asked again next time
        }
        if now != groupsAbsent {
            groupsAbsent = now
            engine.db.set("groups-absent", now)
            version += 1
        }
    }

    /// A group opened that this device holds nothing of its own about: ask the relay about it.
    func lookFor(_ id: String) {
        let d = derive
        guard Derive.deletableByAbsence(id), !d.knowsMeta(id) else { return }
        Task { await checkGroups([id]) }
    }

    /// Archive / unarchive (SPEC 19.30). My own 9002 keeping every setting when the relay lets me
    /// (its 39001, the creator, a belfry admin); an admin by role queues POST /group-meta through
    /// the outbox (SPEC 19.37): shown at once, synced in order when online.
    func setArchived(_ id: String, _ on: Bool) async -> String? {
        guard let engine, let g = group(id) else { return "That did not work. Try again." }
        guard derive.mayArchive(g) else { return "Only the admins can change this." }
        let display = Actions.archive(g, on)
        // a belfry steward outside a closed group sends `archived` alone through the belfry
        if (derive.mayModerate(g) && !derive.stewardOutside(g)) || engine.localOnly {
            engine.enqueue(display)
        } else {
            engine.enqueueCall(HttpCall(url: config.apiBase + "/group-meta", json: ["channel": id, "archived": on]), display: display)
        }
        version += 1
        return nil
    }

    /// Whether nobody posted in channel ID (SPEC 19.35): what this device holds first, then the
    /// groups relay. nil = the relay did not answer (offline): the settings offer Archive.
    func channelIsEmpty(_ id: String) async -> Bool? {
        if derive.hasContent(id) { return false }
        guard let engine else { return nil }
        if engine.localOnly { return true }
        guard let answer = await engine.queryAuthed(.groups, ChannelContent.filters(id), timeout: 8) else { return nil }
        guard self.engine === engine else { return nil }
        if derive.hasContent(id) { return false }
        return ChannelContent.empty(id, answer: answer)
    }

    /// Delete the empty channel ID (SPEC 19.35): `POST /group-delete`; the belfry publishes the
    /// 9008 and the channel shows deleted (19.30) once it arrives. A belfry without the route:
    /// my own 9008 when the relay lets me. Returns a fixed message when it did not work;
    /// `ChannelEnd.notEmpty` when someone wrote meanwhile (archive is offered then).
    func deleteChannel(_ id: String) async -> String? {
        guard let engine, let g = group(id) else { return "That did not work. Try again." }
        guard derive.mayEndChannel(g) || (derive.stewardOutside(g) && derive.mayArchive(g)) else { return "Only the admins can change this." }
        if engine.localOnly {
            engine.enqueue(Actions.deleteGroup(id))
            version += 1
            return nil
        }
        do {
            try await api.groupDelete(channel: id)
            await refresh()
            return nil
        } catch let x as ApiError where x.code == "update_needed" {
            guard derive.mayModerate(g), !derive.stewardOutside(g) else { return "Only the admins can change this." }
            engine.enqueue(Actions.deleteGroup(id))
            version += 1
            return nil
        } catch let x as ApiError {
            return x.code == "not_empty" ? ChannelEnd.notEmpty : x.message
        } catch {
            return BelfryAPI.network
        }
    }
}

enum ChannelEnd {
    static let notEmpty = "People wrote in this channel: archive it instead."
}
