import SwiftUI
import WidgetKit

/// Rectangular energy totals and balance bar for one mode.
struct RectangleBalanceBarComplicationView : View {

    @Environment(\.widgetFamily) var family

    let entry: HealthDataTimelineProvider.Entry
    let mode: GraphMode

    var body: some View {
        switch family {
            case .accessoryRectangular: do {
                VStack(spacing: 6) {
                    HStack(spacing: 4) {
                        HStack(spacing: 0) {
                            Image(systemName: "bolt.fill")
                                .font(.system(size: 11))
                                .fontWeight(.semibold)
                                .foregroundStyle(Settings.shared.burnedColor.brighten(0.1).gradient)
                            
                            Text("\(burnedTotal)")
                                .fontWeight(.medium)
                                .foregroundStyle(Settings.shared.burnedColor.brighten(0.3))
                        }
                        
                        
                        HStack(spacing: 2) {
                            Image(systemName: "fork.knife")
                                .font(.system(size: 11))
                                .fontWeight(.semibold)
                                .foregroundStyle(Settings.shared.consumedColor.brighten(0.1).gradient)
                            
                            Text("\(entry.data.consumed)")
                                .fontWeight(.medium)
                                .foregroundStyle(Settings.shared.consumedColor.brighten(0.3))
                        }
                        
                        Spacer(minLength: 0)
                        
                        HStack(spacing: 0) {
                            Image(systemName: "equal")
                                .font(.system(size: 14))
                                .fontWeight(.regular)
                                .foregroundStyle(.primary)
                                .offset(y: 1)

                            Text("\(balance)")
                                .fontWeight(.medium)
                                .foregroundStyle(.primary)
                        }
                    }
                    .compositingGroup()
                    .lineLimit(1)
                    .font(.system(size: 13, weight: .medium, design: .rounded))
                    .minimumScaleFactor(0.65)
                    .padding(.top, 6)
                    .padding(.bottom, 2)
                    
                    BarBalanceGraphWatch(mode: mode)
                        .environmentObject(Settings.shared)
                        .environment(HealthInterface(entry.data))
                        .padding(.bottom, 8)
                }
                .padding(.horizontal, 6)
            }
                
            default: EmptyView()
        }
    }

}

extension RectangleBalanceBarComplicationView {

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

/// Rectangular balance bar complication for the selected mode.
struct RectangleBalanceBarComplication<Mode: BalanceComplicationMode>: Widget {

    var body: some WidgetConfiguration {

        StaticConfiguration(kind: kind, provider: HealthDataTimelineProvider()) { entry in
            RectangleBalanceBarComplicationView(entry: entry, mode: Mode.graphMode)
                .accessibilityHint(entry.isSampleData ? Text("Sample Data") : Text(""))
                .healthSnapshotAvailability(isUnavailable: entry.data.isUnavailable)
                .containerBackground(Color(red: 30/255, green: 30/255, blue: 30/255), for: .widget)
        }
        .configurationDisplayName(
            Mode.graphMode == .now
                ? LocalizedStringKey("Bar (now)")
                : LocalizedStringKey("Bar (midnight)")
        )
        .description(
            Mode.graphMode == .now
                ? LocalizedStringKey("Shows current caloric balance.")
                : LocalizedStringKey("Shows caloric balance at midnight.")
        )
        .supportedFamilies([.accessoryRectangular])
        .contentMarginsDisabled()
    }

}

extension RectangleBalanceBarComplication {

    private var kind: String {
        Mode.graphMode == .now ? "Balance.rect.bar.now" : "Balance.rect.bar.midnight"
    }

}

#Preview(as: .accessoryRectangular) {
    RectangleBalanceBarComplication<NowComplicationMode>()
}
timeline: {
    HealthDataEntry(date: .now, data: HealthData.example(for: .now))
}

#Preview(as: .accessoryRectangular) {
    RectangleBalanceBarComplication<MidnightComplicationMode>()
}
timeline: {
    HealthDataEntry(date: .now, data: HealthData.example(for: .now))
}
