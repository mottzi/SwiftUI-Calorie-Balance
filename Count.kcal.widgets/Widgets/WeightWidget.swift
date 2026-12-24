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
        let headerInset: CGFloat = family == .systemSmall ? 13 : 18
        let chartTrailingInset: CGFloat = family == .systemSmall ? 7 : 13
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
                    .padding(.trailing, chartTrailingInset)
                    .padding(.bottom, 6)
            }
        }
        .padding(.top, headerHeight)
        .overlayPreferenceValue(WeightPlotFrame.self) { plot in
            GeometryReader { geometry in
                // End the header halfway across the Y-axis label column, excluding the outer margin.
                let trailing = plot.map { anchor in
                    let axisWidth = geometry.size.width - chartTrailingInset - geometry[anchor].maxX
                    return chartTrailingInset + axisWidth / 2
                } ?? headerInset
                let width = max(0, geometry.size.width - headerInset - trailing)
                WeightWidgetHeader(page: entry.page, width: width)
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
    @Environment(WeightHistory.self) private var history

    let page: WeightPage
    let width: CGFloat

    private var small: Bool { family == .systemSmall }
    private var unit: String { settings.weightUnit == .lbs ? "lbs" : "kg" }
    private var measuredToday: Bool {
        history.latestWeightDate.map { Calendar.current.isDateInToday($0) } ?? false
    }

    var body: some View {
        HStack(spacing: 0) {
            latestMeasurement
            Spacer(minLength: small ? 4 : 12)
            averageSummary
                .frame(width: small ? max(38, width * 0.36) : width * 0.54, alignment: .trailing)
        }
        .foregroundStyle(Color("SecondaryTextColor"))
        .lineLimit(1)
        .minimumScaleFactor(0.6)
    }

    private var latestMeasurement: some View {
        let date = history.latestWeightDate?.relative ?? String(localized: "Last Sample")
        let value = weight(history.latestWeight)
        let size: CGFloat = measuredToday ? (small ? 32 : 40) : (small ? 24 : 26)
        let unitSize: CGFloat = small ? (value.count > 4 ? 10 : 13) : 18
        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: small ? 2.5 : 4) {
                Text(verbatim: value)
                    .font(.system(size: size, weight: .semibold, design: .rounded))
                    .minimumScaleFactor(0.4)
                    .tracking(small ? -0.9 : -1.25)
                    .foregroundStyle(Color("TextColor"))
                if history.latestWeight != nil {
                    Text(verbatim: unit)
                        .font(.system(size: unitSize, weight: .medium, design: .rounded))
                        .fixedSize()
                }
            }

            if !measuredToday {
                Text(date)
                    .font(.system(size: small ? 11 : 12))
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(date))
        .accessibilityValue(Text(verbatim: history.latestWeight == nil ? value : "\(value) \(unit)"))
    }

    private var averageSummary: some View {
        let average = history.average(for: page)
        let value = weight(average == 0 ? nil : average)
        let label = Text(page == .weekly ? "7-day avg." : "30-day avg.")
            .font(.system(size: small ? 10 : 13, weight: .medium))
        let number = Text(verbatim: value)
            .font(.system(size: small ? 16 : 21, weight: .semibold, design: .rounded))
            .foregroundStyle(Color("TextColor").opacity(0.9))

        return Group {
            if small {
                VStack(alignment: .trailing, spacing: 0) {
                    label
                    number
                }
            } else {
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    if average != 0 {
                        averageLine
                    }
                    label
                    number
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(page == .weekly ? "Weekly average" : "Monthly average")
        .accessibilityValue(Text(verbatim: average == 0 ? value : "\(value) \(unit)"))
    }

    private var averageLine: some View {
        let color: Color = switch history.trend(for: page) {
        case .orderedAscending: settings.burnedColor
        case .orderedDescending: settings.consumedColor
        default: Color(white: 0.22)
        }
        return HStack(spacing: 3) {
            ForEach(0..<4) { _ in
                Rectangle().frame(width: 2.5, height: 2)
            }
        }
        .foregroundStyle(color.opacity(0.8))
        .alignmentGuide(.firstTextBaseline) { _ in 6 }
    }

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

