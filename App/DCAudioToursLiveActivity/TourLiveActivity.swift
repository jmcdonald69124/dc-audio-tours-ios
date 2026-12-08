import ActivityKit
import SwiftUI
import WidgetKit

@main
struct DCAudioToursLiveActivityBundle: WidgetBundle {
    var body: some Widget {
        TourLiveActivity()
    }
}

/// "Next stop in 90 m" on the Lock Screen and in the Dynamic Island.
struct TourLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: TourActivityAttributes.self) { context in
            LockScreenView(attributes: context.attributes, state: context.state)
                .environment(\.locale, Locale(identifier: context.state.languageCode))
                .activityBackgroundTint(LAPalette.background)
                .activitySystemActionForegroundColor(LAPalette.text)
        } dynamicIsland: { context in
            let state = context.state
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    StatusBadge(arrived: state.arrived)
                        .environment(\.locale, Locale(identifier: state.languageCode))
                }
                DynamicIslandExpandedRegion(.trailing) {
                    DistanceBlock(state: state, alignment: .trailing)
                        .environment(\.locale, Locale(identifier: state.languageCode))
                }
                DynamicIslandExpandedRegion(.center) {
                    VStack(spacing: 2) {
                        StatusLabel(arrived: state.arrived).font(.caption2.weight(.semibold))
                        Text(state.nextStopName)
                            .font(.system(.headline, design: .serif))
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                    .environment(\.locale, Locale(identifier: state.languageCode))
                }
                DynamicIslandExpandedRegion(.bottom) {
                    Text("Stop \(state.stopNumber) of \(state.stopCount)")
                        .font(.caption)
                        .foregroundStyle(LAPalette.muted)
                        + Text(verbatim: "  ·  \(context.attributes.tourTitle)")
                        .font(.caption)
                        .foregroundStyle(LAPalette.muted)
                }
            } compactLeading: {
                Image(systemName: state.arrived ? "checkmark.circle.fill" : "figure.walk")
                    .foregroundStyle(state.arrived ? LAPalette.accent : LAPalette.red)
            } compactTrailing: {
                Text(compactDistance(state))
                    .font(.caption.monospacedDigit().weight(.semibold))
                    .foregroundStyle(LAPalette.accent)
                    .frame(maxWidth: 52)
            } minimal: {
                Image(systemName: state.arrived ? "checkmark.circle.fill" : "figure.walk")
                    .foregroundStyle(state.arrived ? LAPalette.accent : LAPalette.red)
            }
            .keylineTint(LAPalette.red)
        }
    }

    /// Compact trailing has room for about five characters: distance, a check once arrived, or an ellipsis
    /// until the phone has a location fix.
    private func compactDistance(_ state: TourActivityAttributes.ContentState) -> String {
        if state.arrived { return "✓" }
        return state.distanceText ?? "…"
    }
}

// MARK: - Lock Screen

private struct LockScreenView: View {
    let attributes: TourActivityAttributes
    let state: TourActivityAttributes.ContentState

    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            StatusBadge(arrived: state.arrived)

            VStack(alignment: .leading, spacing: 3) {
                StatusLabel(arrived: state.arrived).font(.caption.weight(.semibold))
                Text(state.nextStopName)
                    .font(.system(.title3, design: .serif).weight(.semibold))
                    .foregroundStyle(LAPalette.text)
                    .lineLimit(2)
                Text("Stop \(state.stopNumber) of \(state.stopCount)")
                    .font(.footnote)
                    .foregroundStyle(LAPalette.muted)
                    + Text(verbatim: "  ·  \(attributes.tourTitle)")
                    .font(.footnote)
                    .foregroundStyle(LAPalette.muted)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if !state.arrived {
                DistanceBlock(state: state, alignment: .trailing)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
    }
}

// MARK: - Pieces

/// "NEXT STOP" or "YOU'VE ARRIVED" (an if/else, not a ternary, so both literals stay localizable).
private struct StatusLabel: View {
    let arrived: Bool

    var body: some View {
        Group {
            if arrived { Text("You've arrived") } else { Text("Next stop") }
        }
        .textCase(.uppercase)
        .foregroundStyle(LAPalette.accent)
    }
}

private struct StatusBadge: View {
    let arrived: Bool

    var body: some View {
        ZStack {
            Circle().fill(arrived ? LAPalette.accent : LAPalette.red)
            Image(systemName: arrived ? "checkmark" : "figure.walk")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(arrived ? LAPalette.background : Color.white)
        }
        .frame(width: 40, height: 40)
        .accessibilityHidden(true)
    }
}

/// "90 m" over "2 min walk"; an ellipsis label until the first location fix.
private struct DistanceBlock: View {
    let state: TourActivityAttributes.ContentState
    let alignment: HorizontalAlignment

    var body: some View {
        VStack(alignment: alignment, spacing: 2) {
            if let text = state.distanceText, !state.arrived {
                Text(text)
                    .font(.system(.title2, design: .rounded).weight(.bold).monospacedDigit())
                    .foregroundStyle(LAPalette.accent)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                if let minutes = state.walkingMinutes {
                    Text("\(minutes) min walk")
                        .font(.caption)
                        .foregroundStyle(LAPalette.muted)
                }
            } else if !state.arrived {
                Text("Locating…")
                    .font(.caption)
                    .foregroundStyle(LAPalette.muted)
            }
        }
    }
}

// MARK: - Palette

/// Copied from the app's Theme.swift (a widget extension cannot see the app target): the hero band's warm
/// near-black and gold, plus the DC-flag red used by the app icon.
private enum LAPalette {
    static let background = Color(laHex: 0x1A1714)
    static let text = Color(laHex: 0xFAF6EF)
    static let muted = Color(laHex: 0xB3AA9B)
    static let accent = Color(laHex: 0xE6B34D)
    static let red = Color(laHex: 0xC8102E)
}

private extension Color {
    init(laHex hex: UInt32) {
        self.init(.sRGB,
                  red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255,
                  opacity: 1)
    }
}
