import BelfryCore
import Foundation

// The belfry's homepage in the app (UI-88, SPEC 19.82; server docs/branding.md §3; Branding canvas
// boards branding/belfry-home-*). Opened from the community's name at the top of the Town drawer.
//
// Offline first: the last answer is kept per audience (kv `belfry-home:visitor|member|steward`) and
// drawn at once; the screen asks again behind it (a fresh NIP-98 each GET); a failed refresh keeps
// the page with a quiet line. The privacy switch (Me › Privacy) is read and written directly with a
// client_id, like Branding's save and the other server-held switches of Privacy (outside messages):
// it needs the belfry's answer, and the outbox holds only relay events and replayable settings.
// The demo never calls the network.

extension AppModel {
    /// Who the belfry will take me for: a guest (or the reader) is a visitor, a belfry admin a steward.
    var homeAudience: HomeAudience {
        let d = derive
        if me.isEmpty || guestReading || d.amGuest || session?.reading == true { return .visitor }
        return d.isCommunityAdmin ? .steward : .member
    }

    /// What the homepage draws now: this session's answer for my audience, else the kept one, else
    /// (demo) the demo's.
    var belfryHomeNow: BelfryHome? {
        let a = homeAudience
        if let h = belfryHome, h.audience == a { return h }
        if isDemo { return Demo.belfryHome(a, model: self) }
        return kept(BelfryHome.storeKey(a), as: BelfryHome.self)
    }

    /// Asks the belfry again (the screen's `.task` and pull to refresh). A failure keeps the page.
    @MainActor func refreshBelfryHome() async {
        if isDemo || engine?.localOnly != false {
            if belfryHome?.audience != homeAudience { belfryHome = Demo.belfryHome(homeAudience, model: self) }
            belfryHomeFailed = launch.screen == "belfryhomeoffline"
            return
        }
        do {
            let h = try await api.belfryHome()
            belfryHome = h
            belfryHomeFailed = false
            keep(BelfryHome.storeKey(h.audience), h)
            if let on = h.meMostActive, on != mostActiveOn { mostActiveOn = on; keep(AppModel.mostActiveKey, on) }
        } catch {
            belfryHomeFailed = true
        }
    }

    /// The steward's ✎ on the description: `POST /api/v1/branding` with that field only. Nil when
    /// saved, else the fixed sentence.
    @MainActor func saveHomeDescription(_ text: String) async -> String? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.count <= 500 else { return "A description is up to 500 characters." }
        if isDemo || engine?.localOnly != false {
            try? await Task.sleep(nanoseconds: launch.screen == "belfryhomesaving" ? 120_000_000_000 : 700_000_000)
            var b = config.branding ?? Branding()
            b.description = t
            config.branding = b
            if var h = belfryHomeNow { h.description = t; belfryHome = h }
            return nil
        }
        do {
            var got = try await api.saveBranding(["description": t])
            if got.backdrop == nil { got.backdrop = config.branding?.backdrop }
            config.branding = got.isEmpty ? nil : got
            if var h = belfryHomeNow {
                h.description = got.description
                belfryHome = h
                keep(BelfryHome.storeKey(h.audience), h)
            }
            await revalidateConfig(force: true)
            return nil
        } catch let e as ApiError { return e.message } catch { return BelfryAPI.network }
    }

    /// Follow updates by e-mail (a visitor, a guest): nil when the link was sent, else the fixed sentence.
    @MainActor func followHomeUpdates(_ email: String) async -> String? {
        guard BelfryHomeWords.isEmail(email) else { return BelfryHomeWords.followErrors["invalid_email"] }
        if isDemo || engine?.localOnly != false {
            try? await Task.sleep(nanoseconds: 700_000_000)
            return nil
        }
        do { try await api.followUpdates(email: email); return nil }
        catch let e as ApiError { return e.message } catch { return BelfryAPI.network }
    }

    /// The console (stewards) opens in the browser only when it is on one of the belfry's own names.
    func homeConsoleURL(_ h: BelfryHome) -> URL? {
        guard h.isSteward, let c = h.links.console, config.isOwnURL(c) else { return nil }
        return URL(string: c)
    }

    /// What Share sends: the chat's own address (never anything another host gave).
    func homeShareURL(_ h: BelfryHome) -> URL? {
        if let c = h.links.chat, config.isOwnURL(c), let u = URL(string: c) { return u }
        return URL(string: config.chatURL)
    }

    // ---- Me › Privacy: Show me in Most active lately ----------------------------------------------

    static let mostActiveKey = "privacy-most-active"

    /// The switch as last known (this session, the kept copy, the homepage's `me`); true by default.
    var mostActiveNow: Bool {
        if let v = mostActiveOn { return v }
        if let v = kept(AppModel.mostActiveKey, as: Bool.self) { return v }
        return belfryHomeNow?.meMostActive ?? true
    }

    /// Only members have it (no guest, agent or reader).
    var mostActiveShown: Bool { homeAudience != .visitor && !derive.isAgent(me) }

    @MainActor func refreshMostActive() async {
        if isDemo || engine?.localOnly != false {
            if mostActiveOn == nil { mostActiveOn = launch.screen == "privacyactiveoff" ? false : true }
            return
        }
        guard mostActiveShown, let v = try? await api.mostActivePrivacy() else { return }
        mostActiveOn = v
        keep(AppModel.mostActiveKey, v)
    }

    /// Sets it; shown at once, put back on a refusal. Nil = done, else the fixed sentence.
    @MainActor func setMostActive(_ on: Bool) async -> String? {
        let before = mostActiveNow
        mostActiveOn = on
        if isDemo || engine?.localOnly != false {
            try? await Task.sleep(nanoseconds: 400_000_000)
            return nil
        }
        do {
            let v = try await api.setMostActivePrivacy(on, clientId: UUID().uuidString.lowercased())
            mostActiveOn = v
            keep(AppModel.mostActiveKey, v)
            return nil
        } catch {
            mostActiveOn = before
            return (error as? ApiError)?.message ?? BelfryAPI.network
        }
    }
}

extension Demo {
    /// The demo belfry's homepage for AUDIENCE (the boards' numbers; authors are the demo's people,
    /// by name; their keys only for members).
    @MainActor static func belfryHome(_ audience: HomeAudience, model: AppModel) -> BelfryHome {
        let member = audience != .visitor
        let now = Int.now
        func person(_ who: String, _ fallback: String) -> HomePerson {
            let pk = signer(who).pubkey
            let n = model.realName(pk)
            return HomePerson(name: n.isEmpty ? fallback : n, picture: model.profiles[pk]?.picture, pubkey: member ? pk : nil)
        }
        let updates = [
            HomeUpdate(channel: generalId, channelName: "announcements", at: now - 7200,
                       text: "The kitchen opens on Sundays from January: soup at noon, bring a bowl.", author: person("ana", "Ana Silva")),
            HomeUpdate(channel: generalId, channelName: "garden", at: now - 86400 - 3600,
                       text: "Seed swap on Saturday. We have too many tomato seedlings, take some home.", author: person("emma", "Emma Lind")),
            HomeUpdate(channel: generalId, channelName: "announcements", at: now - 3 * 86400,
                       text: "Repair café is back on Thursday: lamps, bikes, jumpers. Tea and tools on the house.", author: person("ben", "Ben Okafor")),
        ]
        let active: [HomeActive] = member
            ? [HomeActive(person: person("ana", "Ana Silva"), messages: 41), HomeActive(person: person("emma", "Emma Lind"), messages: 33),
               HomeActive(person: person("ben", "Ben Okafor"), messages: 27), HomeActive(person: person("dev", "Dev Patel"), messages: 19),
               HomeActive(person: person("chloe", "Chloé Martin"), messages: 14)]
            : []
        let stats = member
            ? HomeStats(members: 128, membersNewMonth: 5, openChannels: 3, eventsMonth: 6, activeMonth: 46, groups: 12, channels: 9)
            : HomeStats(members: 128, membersNewMonth: 5, openChannels: 3, eventsMonth: 6)
        let d = AppModel.demoDomain
        let links = HomeLinks(chat: "https://chat.\(d)/", apply: "https://chat.\(d)/apply", events: "https://\(d)/events",
                              console: audience == .steward ? "https://belfry.\(d)/" : nil)
        let about = model.config.branding?.description.isEmpty == false ? model.config.branding!.description
            : "Neighbours sharing tools, food and time along the river. A kitchen on Sundays, a garden all year, a repair café every month."
        return BelfryHome(audience: audience, name: model.config.name.isEmpty ? "Riverside Commons" : model.config.name, description: about,
                          logo: (model.config.branding?.logo).flatMap { $0.isEmpty ? nil : $0 }, domain: d, since: "2025-03", links: links, stats: stats, updates: updates,
                          mostActive: active, meMostActive: member ? (model.mostActiveOn ?? true) : nil)
    }
}
