import SwiftUI

/// Burned and eaten totals beside the selected balance circle.
struct CaloriesCardTopRow: View {

    @Environment(\.dynamicTypeSize) private var dynamicType
    @Environment(\.dailyCardMetrics) private var metrics
    @Environment(\.colorScheme) private var scheme: ColorScheme

    /// Energy values for the selected calorie-card snapshot.
    let energy: EnergyBalance

    /// Unit label used by the selected snapshot.
    let energyUnit: String

    /// Color used for burned energy.
    let burnedColor: Color

    /// Color used for consumed energy.
    let consumedColor: Color

    /// Color used for empty graph space.
    let graphEmptyColor: Color

    /// Goal status already resolved by the snapshot's sender policy.
    let visibleGoalReached: Bool?
    var isLoading = false

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: metrics.isRoomy ? 20 : dynamicType <= .xxLarge ? 16 : 4) {
                total(
                    "Burned", value: energy.burned, placeholder: "2,000",
                    symbol: "bolt.fill", color: burnedColor, highlighted: energy.balance > 0
                )
                total(
                    "Eaten", value: energy.consumed, placeholder: "1,500",
                    symbol: "fork.knife", color: consumedColor, highlighted: energy.balance < 0
                )
            }
            .fontDesign(.rounded)
            .padding(.leading, metrics.isNarrow ? 4 : 13)
            .offset(y: -4)
            .fixedSize(horizontal: false, vertical: true)

            Spacer(minLength: 8)

            CaloriesCardTopRowCenter(
                energy: energy,
                burnedColor: burnedColor,
                consumedColor: consumedColor,
                graphEmptyColor: graphEmptyColor,
                visibleGoalReached: visibleGoalReached,
                isLoading: isLoading
            )
            .padding(.trailing, metrics.isNarrow ? 4 : metrics.isRoomy ? 13 : 19)
        }
    }

    private func total(
        _ title: LocalizedStringKey, value: Int, placeholder: String,
        symbol: String, color: Color, highlighted: Bool
    ) -> some View {
        let iconSize: CGFloat = metrics.ringDiameter >= 164 ? 28 : 23
        return HStack(spacing: dynamicType <= .xxLarge && !metrics.isNarrow ? 14 : 10) {
            Image(systemName: symbol)
                .resizable()
                .scaledToFit()
                .accessibilityHidden(true)
                .frame(width: iconSize, height: iconSize)
                .foregroundStyle(GraphColorStyle(
                    color: energy.isEmpty ? Color("SecondaryTextColor") : color,
                    brightness: !energy.isEmpty && scheme == .dark ? 0.15 : 0
                ).gradient)
                .background {
                    if dynamicType <= .xxLarge {
                        RoundedRectangle(cornerRadius: 10)
                            .fill(Color("TextColor").opacity(highlighted ? 0.1 : scheme == .dark ? 0 : 0.02))
                            .stroke(
                                highlighted
                                    ? color.brighten(scheme == .light ? -0.15 : 0)
                                    : Color("TextColor").opacity(0.2),
                                style: StrokeStyle(lineWidth: scheme == .light && highlighted ? 1.5 : 1)
                            )
                            .padding(-8)
                            .brightness(level: .secondary)
                    }
                }
                .padding(dynamicType <= .xxLarge ? 8 : 0)

            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .lastTextBaseline, spacing: 2) {
                    Text(verbatim: isLoading ? placeholder : value.formatted(.number))
                        .redacted(reason: isLoading ? .placeholder : [])
                        .contentTransition(.numericText(value: Double(value)))
                        .font(metrics.usesLargeCalorieText ? .title2 : .title3)
                        .fontWeight(.semibold)
                        .foregroundStyle(Color(energy.isEmpty ? "SecondaryTextColor" : "TextColor"))

                    Text(verbatim: energyUnit)
                        .fontWeight(.medium)
                        .fixedSize()
                        .transaction { $0.animation = .none }
                }

                Text(title)
                    .fontWeight(.light)
                    .transaction { $0.animation = .none }
            }
            .foregroundStyle(Color("SecondaryTextColor"))
            .font(metrics.usesLargeCalorieText ? .subheadline : .caption)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
        }
    }

}

#Preview { PreviewPager }
