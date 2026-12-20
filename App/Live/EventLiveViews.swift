import SwiftUI

// The card's drawing, shared by the BelfryLive extension (the Lock Screen) and the app (its
// preview for the screenshot job: `-screen eventlive`). SwiftUI only.

struct EventLiveCard: View {
    let a: EventLiveAttributes
    let s: EventLiveAttributes.ContentState

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(s.start, style: .time).font(.subheadline.weight(.semibold)).foregroundStyle(.orange)
            Text(s.title).font(.title3.weight(.semibold)).foregroundStyle(.white).lineLimit(2)
            HStack(alignment: .bottom, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    if !s.place.isEmpty { Text(s.place).font(.subheadline.weight(.medium)).foregroundStyle(.white).lineLimit(1) }
                    if !s.placeMore.isEmpty { Text(s.placeMore).font(.subheadline).foregroundStyle(.white.opacity(0.6)).lineLimit(1) }
                }
                Spacer(minLength: 4)
                EventLiveButtons(a: a, s: s)
            }
        }
    }
}

struct EventLiveButtons: View {
    let a: EventLiveAttributes
    let s: EventLiveAttributes.ContentState

    var body: some View {
        HStack(spacing: 10) {
            if s.main == "join" || s.main == "directions" {
                Link(destination: a.url(s.main)) {
                    Text(s.main == "join" ? "Join meeting" : "Directions")
                        .font(.subheadline.weight(.semibold)).foregroundStyle(.white).lineLimit(1).fixedSize()
                        .padding(.horizontal, 14).frame(height: 40)
                        .background(Color.blue, in: Capsule())
                }
            }
            let ticket = s.round == "ticket"
            Link(destination: a.url(ticket ? "ticket" : "record")) {
                Image(systemName: ticket ? "qrcode" : "mic.fill")
                    .font(.system(size: 17, weight: .semibold)).foregroundStyle(.white)
                    .frame(width: 40, height: 40)
                    .background(ticket ? Color.pink : Color.red, in: Circle())
            }
            .accessibilityLabel(ticket ? "My ticket" : "Record a voice note")
        }
    }
}
