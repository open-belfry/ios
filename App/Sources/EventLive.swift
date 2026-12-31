import ActivityKit
import BelfryCore
import SwiftUI
import UIKit

// The Lock Screen card of an event I said I'm going to (Xavier, 2026-12-20, shown a calendar
// card he liked: the time, the title, the place, Directions and a QR button). A Live Activity
// drawn by the BelfryLive extension (App/LiveActivity); this file decides which events get one,
// hands the system what to draw, and does what its buttons ask once the app is open:
// - the wide button: Join meeting when the event has a video link (opens it), else Directions
//   when a place is set (Maps), else none;
// - the round one: my ticket's QR code when I hold a ticket, else a microphone: the recorder
//   opens in the event's own chat, where the voice note is sent.
// iOS 26 schedules the card ahead (it shows 30 minutes before the start with the app closed, as
// long as the app was opened once after I said I'm going); before iOS 26 it shows only when the
// app is opened in that half hour or during the event. Nothing is asked of the belfry: the card
// is taken away when the app is next opened after the event's end (the system removes it after
// eight hours at most).

extension AppModel {
    /// The card shows this long before the start.
    static let liveLead = 30 * 60
    /// At most this many cards at once (the system limits scheduled ones; the next events first).
    static let liveMax = 2

    /// The events that get a card: I'm going (or hosting), not cancelled, not over, starting within a week.
    func liveEvents(now: Int) -> [CalEvent] {
        let d = derive
        return d.calendar
            .filter { e in
                guard e.status != .cancelled, !e.allDay, !d.isPast(e, now: now), e.start - now < 7 * 86400 else { return false }
                let s = d.myState(e)
                return s == .ticket || s == .host
            }
            .sorted { $0.start < $1.start }
            .prefix(AppModel.liveMax).map { $0 }
    }

    /// I hold a ticket with a code to show (a meeting has none): from the stored viewer block.
    func liveHasTicket(_ e: CalEvent) -> Bool {
        if e.meeting { return false }
        let v = eventViewers[e.d] ?? engine?.db.get("event-viewer:" + e.d, as: EventViewer.self)
        return v?.ticketCode != nil
    }

    /// Who gets the call's link: people going and the hosts (creator and co-hosts, EV-14).
    func joinsEvent(_ e: CalEvent) -> Bool {
        e.hosts.contains(me) || e.rsvps[me] == .accepted || derive.eventPeople(e).holders[me] != nil || eventViewers[e.d]?.ticketCode != nil
    }

    func liveState(_ e: CalEvent) -> EventLiveAttributes.ContentState {
        let place = (e.location ?? "").jsTrim()
        let online = !e.links.isEmpty
        // "Commons Hub Brussels, Rue de la Madeleine 51, Bruxelles": the name, then the rest
        var first = place, more = ""
        if let c = place.firstIndex(of: ",") {
            first = String(place[..<c]).jsTrim()
            more = String(place[place.index(after: c)...]).jsTrim()
        }
        if place.isEmpty, online { first = "Video meeting" }
        let end = derive.endsAt(e)
        return EventLiveAttributes.ContentState(
            title: e.title, start: Date(timeIntervalSince1970: TimeInterval(e.start)), end: Date(timeIntervalSince1970: TimeInterval(end)),
            place: first, placeMore: more,
            main: online ? "join" : place.isEmpty ? "" : "directions",
            round: liveHasTicket(e) ? "ticket" : "record")
    }

    /// Makes the cards follow the events: asked for, changed or taken away. Only while the app is
    /// on screen (the system refuses a request from the background).
    func syncEventLive() {
        guard phase == .ready, !isDemo, !guestReading, UIApplication.shared.applicationState == .active else { return }
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        let slot = accounts.current ?? ""
        let want = liveEvents(now: .now)
        var have: [String: ActivityKit.Activity<EventLiveAttributes>] = [:]
        for a in ActivityKit.Activity<EventLiveAttributes>.activities where a.attributes.account == slot {
            if a.activityState == .ended || a.activityState == .dismissed { continue }
            // one card per event: a second one is taken away
            if have[a.attributes.event] != nil { Task { await a.end(nil, dismissalPolicy: .immediate) }; continue }
            have[a.attributes.event] = a
        }
        // over, cancelled, or I'm no longer going
        for (link, a) in have where !want.contains(where: { $0.link == link }) {
            Task { await a.end(nil, dismissalPolicy: .immediate) }
        }
        for e in want {
            let s = liveState(e)
            if let a = have[e.link] {
                guard a.content.state != s else { continue }
                if #available(iOS 26.0, *), a.activityState == .pending {
                    // a scheduled card is asked for again with what changed (its time, its place)
                    Task { await a.end(nil, dismissalPolicy: .immediate); self.requestLive(e, s, slot: slot) }
                } else {
                    Task { await a.update(ActivityContent(state: s, staleDate: s.end)) }
                }
                continue
            }
            requestLive(e, s, slot: slot)
        }
    }

    private func requestLive(_ e: CalEvent, _ s: EventLiveAttributes.ContentState, slot: String) {
        let attrs = EventLiveAttributes(event: e.link, account: slot)
        let content = ActivityContent(state: s, staleDate: s.end)
        let showAt = s.start.addingTimeInterval(-TimeInterval(AppModel.liveLead))
        do {
            if showAt <= Date() {
                _ = try ActivityKit.Activity.request(attributes: attrs, content: content, pushType: nil)
            } else if #available(iOS 26.0, *) {
                let alert = AlertConfiguration(title: "\(s.title)", body: "\(AppModel.liveStartsWords(s.start))", sound: .default)
                _ = try ActivityKit.Activity.request(attributes: attrs, content: content, pushType: nil, style: .standard,
                                         alertConfiguration: alert, start: showAt)
            }
        } catch {
            // Live Activities off for Belfry, or the system's limit: no card, nothing else changes
        }
    }

    static func liveStartsWords(_ start: Date) -> String {
        "Starts at " + start.formatted(date: .omitted, time: .shortened)
    }

    /// Follows the events a moment after they change (an RSVP, a new time), not on every change.
    func syncEventLiveSoon() {
        liveSyncWork?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.syncEventLive() }
        liveSyncWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: w)
    }

    /// A button of the card: sh.belfry.app://live/<open|directions|join|ticket|record>?event=<link>&account=<slot>.
    /// Only the event's link and the slot are read from it; what opens comes from the event as this phone holds it.
    func handleLive(_ url: URL) -> Bool {
        guard url.scheme == "sh.belfry.app", url.host == "live" else { return false }
        let q = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        guard let link = q.first(where: { $0.name == "event" })?.value, !link.isEmpty else { return true }
        let slot = q.first { $0.name == "account" }?.value ?? ""
        let what = url.lastPathComponent
        if slot != (accounts.current ?? ""), accounts.entry(slot) != nil {
            // the card of another account on this phone: that account first
            switchAccount(slot)
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in self?.doLive(what, link: link) }
            return true
        }
        doLive(what, link: link)
        return true
    }

    private func doLive(_ what: String, link: String) {
        guard phase == .ready else { return }
        guard let e = derive.calendar.first(where: { $0.link == link }) else { openEvent = link; return }
        switch what {
        case "directions":
            let place = (e.location ?? "").jsTrim()
            var c = URLComponents(string: "https://maps.apple.com/")
            c?.queryItems = [URLQueryItem(name: "daddr", value: place)]
            if !place.isEmpty, let u = c?.url { UIApplication.shared.open(u) } else { openEvent = link }
        case "join":
            // the event's own video link (https only: `CalEvent.links`), from an hour before; earlier the event says when
            if EventShape.joinOpen(start: e.start, end: derive.endsAt(e), now: .now), joinsEvent(e), let s = e.links.first, let u = URL(string: s), u.scheme == "https" { UIApplication.shared.open(u) } else { openEvent = link }
        case "ticket", "record":
            eventAsk = EventAsk(link: e.link, what: what)
            openEvent = link
        default:
            openEvent = link
        }
    }
}

/// What the event's screen does once it is open, asked by its Lock Screen card.
struct EventAsk: Equatable {
    let link: String
    /// ticket | record
    let what: String
}

/// The screenshot job's look at the cards (`-screen eventlive`): the Lock Screen itself can't be
/// captured. The demo's events as their cards would be: a place with my ticket, a video meeting
/// without one, neither.
struct EventLivePreview: View {
    @EnvironmentObject var model: AppModel

    private func s(_ title: String, _ place: String, _ more: String, _ main: String, _ round: String) -> EventLiveAttributes.ContentState {
        let t = Date(timeIntervalSince1970: TimeInterval((Int.now / 3600 + 1) * 3600))
        return EventLiveAttributes.ContentState(title: title, start: t, end: t.addingTimeInterval(7200), place: place, placeMore: more, main: main, round: round)
    }

    private func ticketed(_ x: EventLiveAttributes.ContentState) -> EventLiveAttributes.ContentState {
        var y = x
        y.round = "ticket"
        return y
    }

    var body: some View {
        let a = EventLiveAttributes(event: "demo", account: "")
        let first = model.derive.calendar.first { $0.status != .cancelled && !($0.location ?? "").isEmpty }.map { model.liveState($0) }
        let cards = [first.map(ticketed) ?? s("Repair café", "Riverside hall", "12 Mill Lane", "directions", "ticket"),
                     s("Budget 2027 review", "Video meeting", "", "join", "record"),
                     s("Garden work day", "Community garden", "Behind the hall", "directions", "record"),
                     s("Walk along the river", "", "", "", "record")]
        ZStack {
            Color(white: 0.1).ignoresSafeArea()
            VStack(spacing: 14) {
                ForEach(Array(cards.enumerated()), id: \.offset) { _, c in
                    EventLiveCard(a: a, s: c).padding(16)
                        .background(Color(white: 0.2), in: RoundedRectangle(cornerRadius: 28, style: .continuous))
                }
            }
            .padding(12)
        }
        .environment(\.colorScheme, .dark)
        .accessibilityIdentifier("event-live-preview")
    }
}
