import ActivityKit
import SwiftUI
import WidgetKit

@main
struct NeedleLogWidgets: WidgetBundle {
    var body: some Widget {
        RideLiveActivity()
    }
}

/// The ride being recorded, on the Lock Screen and in the Dynamic Island. Tapping it opens the Rides tab.
struct RideLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: RideActivityAttributes.self) { context in
            RideLockScreenView(ride: RideActivityText(context: context))
                .widgetURL(RideActivityAttributes.rideURL)
        } dynamicIsland: { context in
            let ride = RideActivityText(context: context)
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Distance")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text(ride.distance(places: 2))
                            .font(.title3.weight(.semibold))
                            .monospacedDigit()
                    }
                    .padding(.leading, 4)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    VStack(alignment: .trailing, spacing: 2) {
                        Text("Time")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        ride.elapsed
                            .font(.title3.weight(.semibold))
                            .monospacedDigit()
                            .multilineTextAlignment(.trailing)
                            // A running timer takes all the width it's offered, so it's given about what it needs.
                            .frame(maxWidth: 96, alignment: .trailing)
                    }
                    .padding(.trailing, 4)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    HStack {
                        ride.status
                        Spacer(minLength: 12)
                        Text(ride.speed)
                            .monospacedDigit()
                    }
                    .font(.subheadline)
                    .padding(.horizontal, 4)
                }
            } compactLeading: {
                ride.icon
            } compactTrailing: {
                Text(ride.distance(places: 1))
                    .monospacedDigit()
            } minimal: {
                ride.icon
            }
            .widgetURL(RideActivityAttributes.rideURL)
            .keylineTint(.red)
        }
    }
}

private struct RideLockScreenView: View {
    let ride: RideActivityText

    var body: some View {
        HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Label {
                    Text(ride.isFinished ? "Ride saved" : "Recording ride")
                } icon: {
                    ride.icon
                }
                .font(.caption.weight(.semibold))

                ride.elapsed
                    .font(.system(.title, design: .rounded).weight(.semibold))
                    .monospacedDigit()
                    .multilineTextAlignment(.leading)

                ride.status
                    .font(.footnote)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            VStack(alignment: .trailing, spacing: 4) {
                Text(ride.distance(places: 2))
                    .font(.title2.weight(.semibold))
                    .monospacedDigit()
                Text(ride.speed)
                    .font(.subheadline)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
        }
        .padding(16)
    }
}

/// A ride's figures as text and small views, shared by the Lock Screen and the Dynamic Island.
private struct RideActivityText {
    let context: ActivityViewContext<RideActivityAttributes>

    private var state: RideActivityAttributes.ContentState { context.state }
    var isFinished: Bool { state.endedAt != nil }

    func distance(places: Int) -> String {
        (state.distance / 1_609.344).formatted(.number.precision(.fractionLength(places))) + " mi"
    }

    /// The current GPS speed while it's fresh; otherwise, and once the ride is saved, the top speed.
    var speed: String {
        if !isFinished, !context.isStale, state.lastFixAt != nil, let speed = state.speed { return Self.mph(speed) }
        return state.topSpeed.map { "Top " + Self.mph($0) } ?? ""
    }

    /// The time since the ride started. While recording, it counts up on its own between the app's updates.
    @ViewBuilder var elapsed: some View {
        if let endedAt = state.endedAt {
            Text(Self.duration(endedAt.timeIntervalSince(context.attributes.startedAt)))
        } else {
            Text(timerInterval: context.attributes.startedAt...Date.distantFuture, countsDown: false)
        }
    }

    /// Waiting for GPS, a lost signal, or the song playing.
    @ViewBuilder var status: some View {
        if isFinished {
            EmptyView()
        } else if state.lastFixAt == nil {
            Text("Waiting for GPS…")
                .foregroundStyle(.secondary)
        } else if context.isStale {
            // The app updates the activity as GPS fixes arrive, so going stale means there haven't been any lately.
            Label("No recent GPS fix", systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
                .lineLimit(1)
        } else if let song = state.song {
            Label(song, systemImage: "music.note")
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }

    /// A red recording symbol, or a green check once the ride is saved.
    var icon: some View {
        Image(systemName: isFinished ? "checkmark.circle.fill" : "record.circle")
            .foregroundStyle(isFinished ? .green : .red)
            .accessibilityLabel(isFinished ? "Ride saved" : "Recording ride")
    }

    private static func mph(_ metersPerSecond: Double) -> String {
        (metersPerSecond * 3_600 / 1_609.344).formatted(.number.precision(.fractionLength(0))) + " mph"
    }

    /// Hours, minutes and seconds, such as 1:05:23, or minutes and seconds under an hour, as in the app.
    private static func duration(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds))
        if total >= 3600 { return String(format: "%d:%02d:%02d", total / 3600, (total / 60) % 60, total % 60) }
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}
