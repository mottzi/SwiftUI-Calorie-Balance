import SwiftUI

/// Toolbar control for the streak count and chart visibility.
struct StreakToolbarButton: View {

    @Environment(Streak.self) private var streak

    let color: Color
    let controlsDisabled: Bool

    var body: some View {
        Button {
            streak.toggleStreaksView()
        } label: {
            StreakToolbarLabel(
                days: streak.hasLoadedCount ? streak.streaks : nil,
                color: color,
                isAnimating: streak.hasLoadedCount && streak.streaks > 0 && !controlsDisabled
            )
        }
        .disabled(controlsDisabled)
        .accessibilityLabel("Streak")
        .accessibilityValue(streak.hasLoadedCount ? Text("\(streak.streaks) days") : Text("Loading streak"))
    }

}

/// The dashboard and exported card use the same flame, spacing and number typography.
struct StreakToolbarLabel: View {
    @ScaledMetric(relativeTo: .callout) private var countOffset = 1.5

    let days: Int?
    let color: Color
    let isAnimating: Bool
    var inline = false

    var body: some View {
        let flame = StreakFlameIcon(color: color, isAnimating: isAnimating, height: inline ? 22.5 : nil)
        HStack(spacing: 5) {
            if !inline { flame }
            Text(verbatim: days?.formatted(.number) ?? "00")
                .redacted(reason: days == nil ? .placeholder : [])
                .font(.callout.bold())
                .foregroundStyle(Color("TextColor"))
                .offset(y: countOffset)
            if inline { flame.offset(y: 2) }
        }
        // In a line of text, center the number instead of the flame.
        .offset(y: inline ? -countOffset : 0)
    }
}
