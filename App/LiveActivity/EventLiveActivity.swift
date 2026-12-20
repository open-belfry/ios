import ActivityKit
import SwiftUI
import WidgetKit

// The Lock Screen card of an event I'm going to (Xavier, 2026-12-20, after a calendar card he
// liked): the time in orange, the title, the place; Directions (a place) or Join meeting (a video
// link), and a round button: my ticket's QR code, else a microphone to record a voice note into
// the event. Every button opens the app at that thing; nothing is done from here.

@main
struct BelfryLiveBundle: WidgetBundle {
    var body: some Widget { EventLiveActivity() }
}

struct EventLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: EventLiveAttributes.self) { context in
            EventLiveCard(a: context.attributes, s: context.state)
                .padding(16)
                .activityBackgroundTint(Color.black.opacity(0.55))
                .activitySystemActionForegroundColor(.white)
                .widgetURL(context.attributes.url("open"))
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Text(context.state.start, style: .time).font(.subheadline.weight(.semibold)).foregroundStyle(.orange)
                }
                DynamicIslandExpandedRegion(.center) {
                    Text(context.state.title).font(.headline).lineLimit(1)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    HStack {
                        VStack(alignment: .leading, spacing: 1) {
                            if !context.state.place.isEmpty { Text(context.state.place).font(.subheadline).lineLimit(1) }
                        }
                        Spacer(minLength: 8)
                        EventLiveButtons(a: context.attributes, s: context.state)
                    }
                }
            } compactLeading: {
                Image(systemName: "calendar").foregroundStyle(.orange)
            } compactTrailing: {
                Text(context.state.start, style: .time).font(.caption.weight(.semibold)).foregroundStyle(.orange)
            } minimal: {
                Image(systemName: "calendar").foregroundStyle(.orange)
            }
            .widgetURL(context.attributes.url("open"))
        }
    }
}
