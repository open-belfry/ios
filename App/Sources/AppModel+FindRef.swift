import BelfryCore
import Foundation

extension AppModel {
    /// Asks for ID in GROUP when this phone does not hold it; what comes goes into the log. One
    /// question at a time for the same thing; "missing" is kept for this run (5 minutes).
    func findRef(group: String, id: String) async -> RefFinder.Found {
        let key = group + "/" + id
        if let at = refsMissing[key], Date().timeIntervalSince(at) < 300 { return .missing }
        // the demo has no relay; a private group's messages are encrypted: their ids are not on the relay
        guard let engine, !engine.localOnly, let g = self.group(group), !g.isPrivate, derive.mayRead(g, me) else { return .unknown }
        if let running = refsAsked[key] { return await running.value }
        let task = Task { @MainActor [weak self] () -> RefFinder.Found in
            let finder = RefFinder { await engine.queryPaged(.groups, $0, timeout: 8, maxPages: 5, total: 12) }
            let got = await finder.find(group: group, id: id)
            guard let self, self.engine === engine else { return .unknown } // signed out or switched meanwhile
            if !got.events.isEmpty { engine.add(got.events) }
            if got.found == .missing { self.refsMissing[key] = Date(); self.version += 1 }
            return got.found
        }
        refsAsked[key] = task
        let found = await task.value
        refsAsked[key] = nil
        return found
    }

    /// "This message can't be found." once the relay said so.
    func missingWords(_ t: RefTarget) -> String? {
        switch t {
        case .message(let g?, _, let id): return refsMissing[g + "/" + id] == nil ? nil : "This message can’t be found."
        case .todo(let g, let id), .comment(let g, let id, _): return refsMissing[g + "/" + id] == nil ? nil : "This to-do can’t be found."
        default: return nil
        }
    }
}
