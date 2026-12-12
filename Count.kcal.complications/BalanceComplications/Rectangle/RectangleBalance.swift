import SwiftUI
import WidgetKit

/// Rectangular balance circle and energy totals for one mode.
struct RectangleBalanceComplicationView : View {

    @Environment(\.widgetFamily) var family
    @Environment(\.widgetRenderingMode) var renderingMode

    let entry: HealthDataTimelineProvider.Entry
    let mode: GraphMode

    var body: some View {
        switch family {
            case .accessoryRectangular: do {
                GeometryReader { geo in
                    HStack(spacing: 0) {
                        CircleBalanceGraphWatch(mode: mode, rendering: renderingMode, context: .circleFuller, cutout: 0.22)
                            .environment(HealthInterface(entry.data))
                            .environmentObject(Settings.shared)
                            .frame(width: geo.size.height * 0.8)
                            .overlay {
                                Image(systemName: balanceSymbol)
                                    .font(.system(size: 12))
                                    .offset(y: 20)
                            }
                            .padding(.leading, 4)
                            .offset(y: 3)
                            .widgetAccentable()

                        Spacer(minLength: 2)
                        
                        VStack(alignment: .leading, spacing: 0) {
                            HStack(spacing: 0) {
                                Image(systemName: "bolt.fill")
                                    .resizable()
                                    .scaledToFit()
                                    .frame(width: 16, height: 16)
                                    .fontWeight(.semibold)
                                    .foregroundStyle(Settings.shared.burnedColor.brighten(0.3).gradient)
                                
                                energyValue(burnedTotal, color: Settings.shared.burnedColor.brighten(0.45))
                            }
                                         
                            HStack(spacing: 0) {
                                Image(systemName: "fork.knife")
                                    .resizable()
                                    .scaledToFit()
                                    .frame(width: 16, height: 16)
                                    .fontWeight(.semibold)
                                    .foregroundStyle(Settings.shared.consumedColor.brighten(0.2).gradient)

                                energyValue(entry.data.consumed, color: Settings.shared.consumedColor.brighten(0.3))
                            }
                            
                            Divider()
                                .background(.primary.opacity(0.42))
                                .padding(.vertical, 1)
                                .padding(.top, 1)
                            
                            HStack(spacing: 0) {
                                Image(systemName: "equal")
                                    .resizable()
                                    .scaledToFit()
                                    .frame(width: 10, height: 10)
                                    .frame(width: 16, height: 16)
                                    .fontWeight(.medium)
                                    .foregroundStyle(.primary)

                                energyValue(balance, color: .primary)
                            }
                        }
                        .padding(.trailing, 2)
                        .compositingGroup()
                        .lineLimit(1)
                        .minimumScaleFactor(0.5)
                        .fixedSize(horizontal: false, vertical: true)
                        
                        Spacer(minLength: 2)
                    }
                }
            }
                
            default: EmptyView()
        }
    }

}

extension RectangleBalanceComplicationView {

    private func energyValue(_ amount: Int, color: Color) -> some View {
        HStack(alignment: .lastTextBaseline, spacing: 2) {
            Text(amount, format: .number)
                .font(.system(size: 14, weight: .medium, design: .rounded))
                .foregroundStyle(color)
                .frame(minWidth: 42, alignment: .trailing)

            Text(verbatim: entry.policy.energyUnit.rawValue)
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
        }
    }

    private var balanceSymbol: String {
        switch mode {
            case .now: entry.data.balanceNow > 0 ? "bolt.fill" : entry.data.balanceNow < 0 ? "fork.knife" : "dot"
            case .midnight: entry.data.balanceMidnight >= 0 ? "bolt.fill" : "fork.knife"
        }
    }

    private var burnedTotal: Int {
        switch mode {
            case .now: entry.data.now.burned
            case .midnight: entry.data.midnight.burned
        }
    }

    private var balance: Int {
        switch mode {
            case .now: entry.data.balanceNow
            case .midnight: entry.data.balanceMidnight
        }
    }


}

/// Rectangular balance circle complication for the selected mode.
struct RectangleBalanceComplication<Mode: BalanceComplicationMode>: Widget {

    var body: some WidgetConfiguration {

        StaticConfiguration(kind: kind, provider: HealthDataTimelineProvider()) { entry in
            let balance = Mode.graphMode == .now ? entry.data.balanceNow : entry.data.balanceMidnight
            let color = balance >= 0 ? Settings.shared.burnedColor : Settings.shared.consumedColor

            RectangleBalanceComplicationView(entry: entry, mode: Mode.graphMode)
                .accessibilityHint(entry.isSampleData ? Text("Sample Data") : Text(""))
                .healthSnapshotAvailability(isUnavailable: entry.data.isUnavailable)
                .containerBackground(color.brighten(0.1).gradient, for: .widget)
        }
        .configurationDisplayName(Mode.graphMode == .now ? String("Circle (now)") : String("Circle (midnight)"))
        .description(
            Mode.graphMode == .now
                ? String("Shows current caloric balance.")
                : String("Shows caloric balance at midnight.")
        )
        .supportedFamilies([.accessoryRectangular])
        .contentMarginsDisabled()
    }

}

extension RectangleBalanceComplication {

    private var kind: String {
        Mode.graphMode == .now ? "Balance.rect.now" : "Balance.rect.midnight"
    }

}

#Preview(as: .accessoryRectangular) {
    RectangleBalanceComplication<NowComplicationMode>()
}
timeline: {
    HealthDataEntry(date: .now, data: HealthData.example(for: .now, random: true))
}

#Preview(as: .accessoryRectangular) {
    RectangleBalanceComplication<MidnightComplicationMode>()
}
timeline: {
    HealthDataEntry(date: .now, data: HealthData.example(for: .now))
}
