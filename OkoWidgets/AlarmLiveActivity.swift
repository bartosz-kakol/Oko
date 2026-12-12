import ActivityKit
import AlarmKit
import OkoKit
import SwiftUI
import WidgetKit

/// Countdown / paused / alerting UI for AlarmKit timers and alarms set by Oko.
struct AlarmLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: AlarmAttributes<OkoAlarmMetadata>.self) { context in
            AlarmContent(attributes: context.attributes, state: context.state)
                .padding()
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Image(systemName: context.attributes.metadata?.kind == .alarm ? "alarm.fill" : "timer")
                        .foregroundStyle(context.attributes.tintColor)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    CountdownText(state: context.state)
                        .font(.title2.monospacedDigit())
                }
                DynamicIslandExpandedRegion(.bottom) {
                    Text(title(context.attributes, context.state))
                        .lineLimit(1)
                }
            } compactLeading: {
                Image(systemName: context.attributes.metadata?.kind == .alarm ? "alarm.fill" : "timer")
                    .foregroundStyle(context.attributes.tintColor)
            } compactTrailing: {
                CountdownText(state: context.state)
                    .monospacedDigit()
                    .frame(maxWidth: 56)
            } minimal: {
                Image(systemName: "timer")
                    .foregroundStyle(context.attributes.tintColor)
            }
        }
    }
}

private func title(_ attributes: AlarmAttributes<OkoAlarmMetadata>, _ state: AlarmPresentationState) -> LocalizedStringResource {
    switch state.mode {
    case .paused:
        attributes.presentation.paused?.title ?? "Paused"
    case .alert:
        attributes.presentation.alert.title
    default:
        attributes.presentation.countdown?.title ?? attributes.presentation.alert.title
    }
}

private struct AlarmContent: View {
    let attributes: AlarmAttributes<OkoAlarmMetadata>
    let state: AlarmPresentationState

    var body: some View {
        HStack {
            Image(systemName: attributes.metadata?.kind == .alarm ? "alarm.fill" : "timer")
                .font(.title2)
                .foregroundStyle(attributes.tintColor)
            Text(title(attributes, state))
                .font(.headline)
                .lineLimit(1)
            Spacer()
            CountdownText(state: state)
                .font(.title.monospacedDigit())
        }
    }
}

private struct CountdownText: View {
    let state: AlarmPresentationState

    var body: some View {
        switch state.mode {
        case .countdown(let countdown):
            Text(timerInterval: Date.now...countdown.fireDate, countsDown: true)
        case .paused(let paused):
            let remaining = max(0, paused.totalCountdownDuration - paused.previouslyElapsedDuration)
            Text(Duration.seconds(remaining).formatted(.time(pattern: remaining >= 3600 ? .hourMinuteSecond : .minuteSecond)))
        default:
            Image(systemName: "bell.fill")
        }
    }
}
