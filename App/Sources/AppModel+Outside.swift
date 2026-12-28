import BelfryCore
import Foundation
import UIKit

// Outside messages (server docs/outside-messages.md, MSG-95…103; Messages canvas boards
// messages/outside-*): people on any Nostr app write to a member at name@domain, the belfry
// carries it. Shown only where belfry.json says "outside": {"messages": true}, to members (never
// a guest, an agent, guest mode or the reader). Their profile and picture only through the
// belfry (PRIV-21/23): this phone never asks a public relay or fetches an outside picture.

extension AppModel {
    /// Outside conversations for this account.
    var outsideHere: Bool {
        config.outsideMessages == true && !me.isEmpty && !guestReading && !derive.amGuest && !derive.isAgent(me)
            && !(engine?.guestMode.reading ?? false)
    }

    /// The core's say: on or off, and my decisions per person.
    func syncOutside() {
        dms?.setOutside(on: outsideHere, people: receiptSettings.outsidePeople)
    }

    /// Accept, Delete (up to UPTO: the newest of their messages shown) or Block an outside person:
    /// kept here at once, then my settings event goes out (the outbox).
    func decideOutside(_ key: String, _ s: OutsideEntry.State, upto: Int? = nil) {
        let was = receiptSettings
        var v = was
        v.outsidePeople = OutsideRequests.decide(v.outsidePeople, key: key, s, now: Int.now, upto: upto)
        receiptSettings = v
        engine?.db.set(AppModel.settingsKey, v.serialize())
        queueSettings(v, was: was)
        version += 1
    }

    // ---- who they are ----

    /// What the belfry said of outside person PK; asked once a day (an hour when it knew nobody).
    func outsideProfile(_ pk: String) -> OutsideProfile? {
        let p = outsideProfiles[pk]
        let age = Int.now - (p?.at ?? 0)
        let fresh = p.map { age < ($0.name == nil && $0.nip05 == nil && $0.picture == nil ? 3600 : 86400) } ?? false
        if !fresh, !isDemo, outsideHere, isHex64(pk), !outsideAsking.contains(pk) {
            outsideAsking.insert(pk)
            let url = config.apiBase + "/outside-profile?pubkey=" + pk
            Task { @MainActor in
                defer { self.outsideAsking.remove(pk) }
                guard let a = try? await self.api.signed(url) else { return }
                if a.ok, let b = a.body, let got = OutsideProfile.clean(b, api: self.config.apiBase), got.pubkey == pk {
                    self.keepOutside(got)
                } else if a.error == "unknown" {
                    self.keepOutside(OutsideProfile(pubkey: pk, at: Int.now))
                }
            }
        }
        return p
    }

    func keepOutside(_ p: OutsideProfile) {
        var all = outsideProfiles
        all[p.pubkey] = p
        // at most 500 kept, the oldest first out
        if all.count > 500 { for k in all.sorted(by: { ($0.value.at ?? 0) < ($1.value.at ?? 0) }).prefix(all.count - 500).map(\.key) { all[k] = nil } }
        outsideProfiles = all
        engine?.db.set("outside-profiles", all)
    }

    /// Their name: never an npub or a key as text.
    func outsideName(_ pk: String) -> String { Outside.name(outsideProfile(pk)) }

    /// New message: who an address is (name@domain, a domain, an npub, a hex key).
    func lookupOutside(_ address: String) async throws -> OutsideProfile {
        if isDemo, let p = Demo.outsideLookup(address) { return p }
        let a: BelfryAPI.Answer
        do { a = try await api.signed(config.apiBase + "/outside-lookup", method: "POST", json: ["address": address.trimmingCharacters(in: .whitespaces)]) }
        catch { throw BelfryError.invalid(Outside.lookupWords("offline")) }
        guard a.ok, let b = a.body, let p = OutsideProfile.clean(b, api: config.apiBase) else {
            throw BelfryError.invalid(Outside.lookupWords(a.ok ? "invalid" : a.error))
        }
        if p.inside != true { keepOutside(p) }
        return p
    }

    // ---- Me › Privacy: People outside <community> can message me ----

    struct OutsideSwitch: Equatable { var on: Bool; var available: Bool; var address: String }

    /// POST /outside-messages: {} reads, {"on": …} sets.
    func outsideSwitch(set on: Bool? = nil) async throws -> OutsideSwitch {
        if isDemo { return OutsideSwitch(on: on ?? true, available: true, address: dms?.myAddress ?? "sam@demo.belfry.sh") }
        let a: BelfryAPI.Answer
        do { a = try await api.signed(config.apiBase + "/outside-messages", method: "POST", json: on.map { ["on": $0] } ?? [:]) }
        catch { throw BelfryError.invalid(Outside.lookupWords("offline")) }
        guard a.ok, let b = a.body else { throw BelfryError.invalid(Outside.lookupWords(a.error)) }
        return OutsideSwitch(on: b["on"] as? Bool ?? false, available: b["available"] as? Bool ?? false, address: b["address"] as? String ?? "")
    }
}
