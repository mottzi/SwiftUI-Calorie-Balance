import AppIntents
import SwiftUI
import WidgetKit

enum BalanceWidgetTime: String, AppEnum {
    case now = "now"
    case midnight = "midnight"

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Balance"
    static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [
        .now: "Now",
        .midnight: "Midnight"
    ]

    var mode: GraphMode { self == .now ? .now : .midnight }
}

struct BalanceWidgetConfiguration: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "Calorie Dashboard"

    @Parameter(title: "Balance", default: .midnight)
    var time: BalanceWidgetTime
}

struct BalanceWidgetProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> HealthDataEntry {
        HealthDataTimelineProvider().placeholder(in: context)
    }

    func snapshot(for configuration: BalanceWidgetConfiguration, in context: Context) async -> HealthDataEntry {
        var entry = placeholder(in: context)
        entry.mode = configuration.time.mode
        return entry
    }

    func timeline(for configuration: BalanceWidgetConfiguration, in context: Context) async -> Timeline<HealthDataEntry> {
        await HealthDataTimelineProvider().timeline(mode: configuration.time.mode)
    }
}

struct BalanceModeIndicator: View {
    let mode: GraphMode

    var body: some View {
        Image(systemName: mode == .now ? "sun.min.fill" : "moon.fill")
            .font(.caption.weight(.regular))
            .foregroundStyle(Color("SecondaryTextColor"))
            .frame(width: 16, height: 16)
            .padding(.top, 10)
            .padding(.trailing, 12)
            .accessibilityLabel(mode == .now ? Text("Now") : Text("Midnight"))
    }
}
