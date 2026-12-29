import ActivityKit
import SwiftUI
import WidgetKit

@main
struct DriveWidget: Widget {
  private let navy = Color(red: 11 / 255, green: 17 / 255, blue: 32 / 255)
  private let teal = Color(red: 0, green: 230 / 255, blue: 153 / 255)

  var body: some WidgetConfiguration {
    ActivityConfiguration(for: DriveAttributes.self) { context in
      let cue = context.isStale ? DriveAttributes.ContentState.stale : context.state
      HStack(spacing: 14) {
        Image(systemName: cue.symbol)
          .font(.title)
          .foregroundStyle(teal)
          .accessibilityHidden(true)
        VStack(alignment: .leading, spacing: 3) {
          if let distance = cue.distance {
            Text(distance).font(.headline).foregroundStyle(teal)
          }
          Text(cue.instruction).font(.headline).lineLimit(2)
          if let summary = cue.summary {
            Text(summary).font(.subheadline).foregroundStyle(.white.opacity(0.8))
          }
        }
        Spacer(minLength: 0)
      }
      .padding()
      .foregroundStyle(.white)
      .privacySensitive()
      .activityBackgroundTint(navy)
      .activitySystemActionForegroundColor(.white)
    } dynamicIsland: { context in
      let cue = context.isStale ? DriveAttributes.ContentState.stale : context.state
      return DynamicIsland {
        DynamicIslandExpandedRegion(.leading) {
          Image(systemName: cue.symbol).foregroundStyle(teal)
        }
        DynamicIslandExpandedRegion(.trailing) {
          Text(cue.distance ?? "EVyahe").foregroundStyle(teal)
        }
        DynamicIslandExpandedRegion(.bottom) {
          VStack {
            Text(cue.instruction).font(.headline).lineLimit(2)
            if let summary = cue.summary { Text(summary).font(.caption) }
          }.privacySensitive()
        }
      } compactLeading: {
        Image(systemName: cue.symbol).foregroundStyle(teal)
      } compactTrailing: {
        Text(cue.distance ?? "…").font(.caption).minimumScaleFactor(0.75)
      } minimal: {
        Image(systemName: cue.symbol).foregroundStyle(teal)
      }
    }
  }
}
