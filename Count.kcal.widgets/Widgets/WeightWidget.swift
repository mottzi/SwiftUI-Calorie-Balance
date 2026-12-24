import AppIntents
import Charts
import SwiftUI
import WidgetKit

struct WeightWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(
            kind: "WeightProgressWidget",
            intent: WeightWidgetConfiguration.self,
            provider: WeightWidgetProvider()
        ) { entry in
            WeightWidgetContent(entry: entry)
                .containerBackground(Color("BackGroundColorBlack"), for: .widget)
                .environmentObject(Settings.shared)
        }
        .contentMarginsDisabled()
        .configurationDisplayName("Weight Progress")
        .description("Your weekly or monthly weight graph.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

struct WeightWidgetEntry: TimelineEntry {
    let date: Date
    let snapshot: WeightHistorySnapshot?
    let page: WeightPage
    let failed: Bool
}

enum WeightWidgetPeriod: String, AppEnum {
    case weekly = "weekly"
    case monthly = "monthly"

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Weight graph period"
    static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [
        .weekly: "7 days",
        .monthly: "30 days"
    ]

    var page: WeightPage { self == .weekly ? .weekly : .monthly }
}

struct WeightWidgetConfiguration: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "Weight Progress"

    @Parameter(title: "Period", default: .weekly)
    var period: WeightWidgetPeriod
}

struct WeightWidgetProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> WeightWidgetEntry {
        WeightWidgetEntry(date: .now, snapshot: sampleSnapshot(), page: .weekly, failed: false)
    }

    func snapshot(for configuration: WeightWidgetConfiguration, in context: Context) async -> WeightWidgetEntry {
        WeightWidgetEntry(date: .now, snapshot: sampleSnapshot(), page: configuration.period.page, failed: false)
    }

    func timeline(for configuration: WeightWidgetConfiguration, in context: Context) async -> Timeline<WeightWidgetEntry> {
        await timeline(for: configuration.period.page)
    }

    @MainActor
    private func timeline(for page: WeightPage) async -> Timeline<WeightWidgetEntry> {
        let date = Date.now
        let history = WeightHistory()
        await history.fetchData()
        let entry = WeightWidgetEntry(
            date: date,
            snapshot: history.snapshot,
            page: page,
            failed: history.refreshFailed
        )
        let midnight = Calendar.current.nextDate(
            after: date,
            matching: DateComponents(hour: 0, minute: 0, second: 0),
            matchingPolicy: .nextTime
        )!
        return Timeline(
            entries: [entry],
            policy: .after(min(date.addingTimeInterval(15 * 60), midnight))
        )
    }

    private func sampleSnapshot() -> WeightHistorySnapshot {
        let today = Calendar.current.startOfDay(for: .now)
        let start = today.subtractDays(30).lastMonday
        let count = Calendar.current.dateComponents([.day], from: start, to: today).day! + 1
        let values = (0..<count).map { index in
            WeightChartData(
                date: start.addDays(index),
                weightAvg: WeightChartData.roundedWeight(82.4 - Double(index) * 2.8 / Double(count - 1))
            )
        }
        return WeightHistorySnapshot(
            dailyAverages: values,
            latestWeight: values.last?.weightAvg,
            latestWeightDate: today,
            unit: UserDefaults(suiteName: "group.4DXABR577J.com.count.kcal.app")?.string(forKey: "weightUnit") ?? "kg",
            updatedAt: .now
        )
    }
}

private struct WeightPlotFrame: PreferenceKey {
    static var defaultValue: Anchor<CGRect>? { nil }

    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = nextValue() ?? value
    }
}

private struct WeightWidgetContent: View {
    @Environment(\.widgetFamily) private var family

    let entry: WeightWidgetEntry
    let history: WeightHistory

    init(entry: WeightWidgetEntry) {
        self.entry = entry
        let history = WeightHistory()
        if let snapshot = entry.snapshot { history.apply(snapshot) }
        self.history = history
    }

    var body: some View {
        let headerHeight: CGFloat = 44
        let headerInset: CGFloat = family == .systemSmall ? 14 : 18
        Group {
            if history.validData(entry.page).isEmpty {
                WeightWidgetEmptyState(failed: entry.failed)
            } else {
                chart
                    .chartOverlay { proxy in
                        Color.clear.preference(key: WeightPlotFrame.self, value: proxy.plotFrame)
                    }
                    .padding(.top, family == .systemSmall ? 6 : 10)
                    .padding(.leading, family == .systemSmall ? 8 : 15)
                    .padding(.trailing, family == .systemSmall ? 7 : 13)
                    .padding(.bottom, 6)
            }
        }
        .padding(.top, headerHeight)
        .overlayPreferenceValue(WeightPlotFrame.self) { plot in
            GeometryReader { geometry in
                // Align the average with the plot, excluding the variable-width axis labels.
                let trailing = plot.map { geometry.size.width - geometry[$0].maxX } ?? headerInset
                WeightWidgetHeader(
                    page: entry.page,
                    average: history.average(for: entry.page),
                    latestWeight: history.latestWeight,
                    latestWeightDate: history.latestWeightDate
                )
                .frame(height: headerHeight)
                .padding(.leading, headerInset)
                .padding(.trailing, trailing)
                .accessibilitySortPriority(1)
            }
        }
        .padding(.top, family == .systemSmall ? 9 : 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .environment(history)
        .dynamicTypeSize(...DynamicTypeSize.large)
    }

    @ViewBuilder
    private var chart: some View {
        if entry.page == .weekly {
            WeeklyChart(showsAlternateLabels: family == .systemSmall)
        } else {
            MonthlyChart(showsAlternateLabels: family == .systemSmall)
        }
    }
}

private struct WeightWidgetHeader: View {
    @Environment(\.widgetFamily) private var family
    @EnvironmentObject private var settings: Settings

    let page: WeightPage
    let average: Double
    let latestWeight: Double?
    let latestWeightDate: Date?

    private var small: Bool { family == .systemSmall }
    private var unit: String { settings.weightUnit == .lbs ? "lbs" : "kg" }

    var body: some View {
        HStack(alignment: .bottom, spacing: 0) {
            VStack(alignment: .leading, spacing: 1) {
                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    Text(verbatim: weight(latestWeight))
                        .font(.system(size: small ? 21 : 25, weight: .semibold, design: .rounded))
                        .foregroundStyle(Color("TextColor"))
                    Text(verbatim: unit)
                        .font(.system(size: small ? 11 : 13, weight: .medium))
                }

                Text(latestWeightDate?.relative ?? String(localized: "Last Sample"))
            }
            .accessibilityElement(children: .combine)

            Spacer(minLength: 6)

            VStack(alignment: .trailing, spacing: 1) {
                Text(verbatim: averageText)
                    .font(.system(size: small ? 18 : 21, weight: .medium, design: .rounded))
                Text(page == .weekly ? "7-day avg." : "30-day avg.")
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(page == .weekly ? "Weekly average" : "Monthly average")
            .accessibilityValue(Text(verbatim: average == 0 ? averageText : "\(averageText) \(unit)"))
        }
        .font(.system(size: small ? 11 : 12))
        .foregroundStyle(Color("SecondaryTextColor"))
        .lineLimit(1)
        .minimumScaleFactor(0.75)
    }

    private var averageText: String { weight(average == 0 ? nil : average) }

    private func weight(_ value: Double?) -> String {
        value?.formatted(.number.precision(.fractionLength(1))) ?? "–"
    }
}

private struct WeightWidgetEmptyState: View {
    let failed: Bool

    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: "scalemass")
                .font(.title3)
            Text(failed ? "Weight data unavailable" : "No weight measurements")
                .font(.caption2)
                .multilineTextAlignment(.center)
        }
        .foregroundStyle(Color("SecondaryTextColor"))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

