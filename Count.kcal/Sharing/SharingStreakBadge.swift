import SwiftUI

/// A streak count and flame for sharing rows and toolbars.
struct SharingStreakBadge: View {
    @Environment(\.colorScheme) private var scheme

    @ScaledMetric(relativeTo: .callout) private var countOffset = 1.5

    let streak: CalorieCardSnapshot.StreakSummary
    var placement = Placement.toolbar

    var body: some View {
        HStack(spacing: 5) {
            if placement == .overview {
                count
                flame
            } else {
                flame
                count.font(.callout.bold())
            }
        }
        .fixedSize()
        // Match the native horizontal content insets of the dashboard's toolbar button.
        .padding(.horizontal, placement == .toolbar ? 8 : 0)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Streak")
        .accessibilityValue(Text("\(streak.days) days"))
    }

    /// Badge presentation in a toolbar or the people overview.
    enum Placement {
        case toolbar
        case overview
    }

}

extension SharingStreakBadge {

    private var count: some View {
        Text(streak.days, format: .number)
            .foregroundStyle(.primary)
            .offset(y: countOffset)
    }

    private var flame: some View {
        StreakFlameIcon(color: streak.days > 0 ? streak.color.color(in: scheme) : .secondary, isAnimating: streak.days > 0)
    }

}
