import SwiftUI

/// Balance amount and goal status inside the selected circular graph.
struct CaloriesCardTopRowCenter: View {

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dailyCardMetrics) private var metrics

    /// Energy totals for the selected calorie card.
    let energy: EnergyBalance

    /// Burned-energy graph color for the selected appearance.
    let burnedColor: Color

    /// Eaten-energy graph color for the selected appearance.
    let consumedColor: Color

    /// Empty graph color for the selected appearance.
    let graphEmptyColor: Color

    /// Goal result shown in the center when the dashboard exposes one.
    let visibleGoalReached: Bool?
    var isLoading = false
    
    var body: some View {
        let diameter = metrics.ringDiameter
        let scale = diameter / 130
        ZStack {
            CalorieCircleGraph(
                energy: energy,
                configuration: CalorieCircleConfiguration(
                    lineWidth: 8 * scale,
                    ringSpacing: 2 * scale,
                    segmentGap: 2 * scale
                ),
                palette: CalorieGraphPalette(burned: burnedColor, consumed: consumedColor, empty: graphEmptyColor)
            )
                .frame(width: diameter, height: diameter)
                .opacity(isLoading ? 0.2 : 1)

            VStack(spacing: 0) {
                Text(verbatim: isLoading ? "500" : abs(balance).formatted(.number))
                    .redacted(reason: isLoading ? .placeholder : [])
                    .font(.system(size: 26 * scale))
                    .fontWeight(.semibold)
                    .foregroundStyle(Color(energy.isEmpty ? "SecondaryTextColor" : "TextColor"))
                    .contentTransition(.numericText(value: Double(abs(balance))))
                
                Text(isLoading ? "Balance" : balanceLabel)
                    .font(metrics.usesLargeCalorieText ? .subheadline : .caption)
                    .fontWeight(.light)
                    .foregroundColor(Color("SecondaryTextColor"))
                    .contentTransition(.opacity)
                    .offset(y: -2)
                    .dynamicTypeSize(...DynamicTypeSize.xLarge)
            }
            .fontDesign(.rounded)
            .lineLimit(1)
            .minimumScaleFactor(0.65)
            .frame(maxWidth: diameter * 0.64)
        
            if !isLoading, let goalReached = visibleGoalReached, !energy.isEmpty {
                Image(systemName: goalReached ? "checkmark" : "xmark")
                    .font(.system(size: 12 * scale))
                    .fontWeight(.semibold)
                    .foregroundStyle(Color("SecondaryTextColor"))
                    .offset(y: 40 * scale)
                    .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
                    .accessibilityLabel(goalReached ? Text("Goal reached") : Text("Goal not reached"))
            }
        }
    }

}

extension CaloriesCardTopRowCenter {

    private var balance: Int { energy.balance }

    private var balanceLabel: LocalizedStringKey {
        if energy.isEmpty { return "Balance" }
        if balance > 0 { return "Deficit" }
        if balance < 0 { return "Surplus" }
        return ""
    }

}

#Preview { PreviewPager }
