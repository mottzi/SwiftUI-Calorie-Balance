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
                WeightWidgetHeader(page: entry.page)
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

    private var small: Bool { family == .systemSmall }
    private var unit: String { settings.weightUnit == .lbs ? "lbs" : "kg" }

    private var averageTitle: Text {
        if small {
            return page == .weekly ? Text("7-day avg.") : Text("30-day avg.")
        }
        return page == .weekly ? Text("7-day average") : Text("30-day average")
    }

    var body: some View {
        if small {
            // Fit the pair together, including when only one measurement has three digits.
            ViewThatFits(in: .horizontal) {
                header(size: 24)
                header(size: 21)
                header(size: 18)
                header(size: 15)
            }
        } else {
            header(size: 32)
        }
    }

    private func header(size: CGFloat) -> some View {
        let average = history.average(for: page)
        let date = history.latestWeightDate?.relative ?? String(localized: "Last Sample")
        let accent = settings.weightTrendColor(history.trend(for: page))

        return Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 0, verticalSpacing: small ? -2 : -3) {
            GridRow {
                averageTitle
                Spacer(minLength: 0)
                Text(verbatim: date)
            }
            .font(.system(size: small ? 10.5 : 12, weight: .medium, design: .rounded))
            .foregroundStyle(Color("TextColor").opacity(0.84))
            .accessibilityHidden(true)

            GridRow {
                reading(average == 0 ? nil : average, size: size, accent: accent)
                    .accessibilityLabel(page == .weekly ? "Weekly average" : "Monthly average")
                Spacer(minLength: small ? 5 : 10)
                reading(history.latestWeight, size: size)
                    .accessibilityLabel(Text(verbatim: date))
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .lineLimit(1)
        .minimumScaleFactor(0.6)
    }

    private func reading(_ weight: Double?, size: CGFloat, accent: Color? = nil) -> some View {
        let value = weight?.formatted(.number.precision(.fractionLength(1))) ?? "–"
        let number = Text(verbatim: value)
            .font(.system(size: size, weight: .semibold, design: .rounded))
            .minimumScaleFactor(0.4)
            .tracking(-size * 0.025)

        return HStack(alignment: .firstTextBaseline, spacing: small ? 2.5 : 3) {
            if let accent {
                number.foregroundStyle(accent).weightChartAppearance()
            } else {
                number.foregroundStyle(Color("TextColor"))
            }
            if weight != nil {
                Text(verbatim: unit)
                    .font(.system(size: small ? 11 : 15, weight: .medium, design: .rounded))
                    .foregroundStyle(Color("SecondaryTextColor"))
                    .fixedSize()
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityValue(Text(verbatim: weight == nil ? value : "\(value) \(unit)"))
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

