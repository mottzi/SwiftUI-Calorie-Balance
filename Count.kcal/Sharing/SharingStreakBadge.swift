import SwiftUI

/// A streak count and flame for sharing rows and toolbars.
struct SharingStreakBadge: View {
    @Environment(\.colorScheme) private var scheme

    @ScaledMetric(relativeTo: .callout) private var countOffset = 1.5

    let streak: CalorieCardSnapshot.StreakSummary
    var placement = Placement.toolbar

    var body: some View {
        let color = streak.days > 0 ? streak.color.color(in: scheme) : Color.secondary
        Group {
            if placement == .overview {
                HStack(spacing: 5) {
                    Text(streak.days, format: .number)
                        .foregroundStyle(.primary)
                        .offset(y: countOffset)
                    StreakFlameIcon(color: color, isAnimating: streak.days > 0)
                }
            } else {
                StreakToolbarLabel(
                    days: streak.days, color: color,
                    isAnimating: placement != .image && streak.days > 0,
                    inline: placement == .image
                )
            }
        }
        .fixedSize()
        // The flame extends into the image's top padding without moving the calorie card.
        .frame(height: placement == .image ? 18 : nil)
        // Match the native horizontal content insets of the dashboard's toolbar button.
        .padding(.horizontal, placement == .toolbar ? 8 : 0)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Streak")
        .accessibilityValue(Text("\(streak.days) days"))
    }

    /// The exported badge keeps the height of the card header.
    enum Placement {
        case toolbar
        case overview
        case image
    }

}
