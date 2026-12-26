import Foundation
import BelfryCore

// EV-94 (Xavier, 18 and 20 Dec: "this is the host of that event, or application of that person"):
// the names of application threads (pod-apply-…) and hosts' groups (pod-hosts-…), from the
// application's records, kept per account (kv `appgroups`) so they read offline. Display only.
extension AppModel {
    static let appGroupsKey = "appgroups"
    /// This phone writes nothing in ID: an application's thread or a hosts' group, whatever the
    /// config says (`AppGroups.refuses`). The screen then has a line where the composer would be.
    func appGroupReadOnly(_ id: String) -> Bool { AppGroups.isAppGroup(id) }
    /// Messages an older build left queued in ID: never sent from here, shown with their text.
    func appGroupUnsent(_ id: String) -> [OutboxItem] {
        guard AppGroups.isAppGroup(id) else { return [] }
        return (engine?.outboxItems() ?? [])
            .filter { $0.tags.contains(["h", id]) && AppGroups.keepsUnsent(kind: $0.kind, content: $0.content) }
            .sorted { $0.createdAt < $1.createdAt }
    }
    func discardUnsent(_ localId: String) { engine?.cancel(localId); version += 1 }

    /// Ask the belfry for the records while one of my groups of these kinds has no name here:
    /// mine (every 5 minutes at most), and the lists of the events I host (every 10 minutes).
    @MainActor func refreshAppGroups() async {
        guard !isDemo, !me.isEmpty, engine?.localOnly != true, !guestReading else { return }
        let d = derive
        let mine = d.allGroups().filter { AppGroups.isAppGroup($0.id) && ($0.members.contains(me) || $0.admins.contains(me)) }
        guard mine.contains(where: { appGroups[$0.id] == nil }) else { return }
        let now = Date()
        var found = appGroups
        if appGroupsAt.map({ now.timeIntervalSince($0) > 300 }) ?? true {
            appGroupsAt = now
            if let a = try? await api.signed(config.apiBase + "/me/applications"), a.ok {
                for r in a.body?["applications"] as? [Any] ?? [] {
                    found.merge(AppGroups.take(r, mine: true, me: me, known: found)) { _, new in new }
                }
            }
        }
        let hosting = d.calendar.filter { $0.hosts.contains(me) }
        for e in hosting where appGroupsAsked[e.link].map({ now.timeIntervalSince($0) > 600 }) ?? true {
            appGroupsAsked[e.link] = now
            let path = e.link.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? e.link
            guard let a = try? await api.signed(config.apiBase + "/events/" + path + "/applications"), a.ok else { continue }
            for key in ["applications", "holders", "earlier"] {
                for r in a.body?[key] as? [Any] ?? [] {
                    found.merge(AppGroups.take(r, mine: false, me: me, event: (d: e.d, link: e.link, title: e.fullTitle), known: found)) { _, new in new }
                }
            }
        }
        guard found != appGroups else { return }
        appGroups = found
        engine?.db.set(AppModel.appGroupsKey, found)
        version += 1
    }
}
