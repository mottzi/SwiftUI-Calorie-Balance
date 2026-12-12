import SwiftUI
import Charts

/// Weekly and monthly weight trends with iPhone history if available.
struct WeightTab: View {

    @Environment(WeightHistory.self) private var history

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                if history.updatedAt != nil {
                    WeightSection(period: .weekly)
                    WeightSection(period: .monthly)
                } else if history.isLoading {
                    ProgressView()
                        .frame(maxWidth: .infinity)
                } else {
                    (history.refreshFailed ? Text("Weight unavailable") : Text("No weight data"))
                        .font(.body)
                        .foregroundStyle(.secondary)
                        .scenePadding(.horizontal)
                }

                if history.refreshFailed {
                    Text("Could not refresh weight")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .scenePadding(.horizontal)
                }

                if let updatedAt = history.supplementUpdatedAt ?? history.updatedAt, !updatedAt.isToday {
                    Text("Updated: \(updatedAt.relative)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .scenePadding(.horizontal)
                }
            }
            .padding(.bottom, 12)
        }
        .containerBackground(.black.gradient, for: .tabView)
    }

}

/// Weekly or monthly weight average and chart with a notice for limited history.
private struct WeightSection: View {

    @Environment(WeightHistory.self) private var history

    @EnvironmentObject private var settings: Settings

    @ScaledMetric(relativeTo: .body) private var chartHeight = 120

    @State private var plotInsets = EdgeInsets()

    let period: WeightPage

    var body: some View {
        VStack(alignment: .leading, spacing: weightChartLabelSpacing) {
            HStack(alignment: .center, spacing: 4) {
                Image(systemName: "circle.slash")
                    .font(.caption2.weight(.medium))
                    .imageScale(.small)
                    .rotationEffect(.degrees(-90))
                    .foregroundStyle(.secondary)
                let title = Text(period == .weekly ? "Weekly" : "Monthly")
                    .foregroundStyle(weightChartAxisLabelColor)
                if history.dataLoaded, !history.validData(period).isEmpty {
                    let average = Text(history.average(for: period), format: .number.precision(.fractionLength(1)))
                        .fontWeight(.semibold)
                        .foregroundStyle(.white)
                    let unit = Text(settings.weightUnit.rawValue)
                        .font(.system(size: weightChartValueLabelSize, weight: .regular))
                        .foregroundStyle(.white)
                    Text("\(title) \(average)\u{2009}\(unit)")
                        .monospacedDigit()
                } else {
                    title
                }
                Spacer(minLength: 0)
            }
            .font(.subheadline.weight(.medium))
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .padding(plotInsets)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(period == .weekly ? Text("Weekly average") : Text("Monthly average"))
            .accessibilityValue(
                history.dataLoaded && !history.validData(period).isEmpty
                    ? Text(
                        """
                        \(history.average(for: period), format: .number.precision(.fractionLength(1))) \
                        \(settings.weightUnit.rawValue)
                        """
                    )
                    : Text("No weight data")
            )

            if let dateRange = history.chartDateRange(for: period),
               history.dataLoaded, !history.validData(period).isEmpty {
                WeightChart(period: period, dateRange: dateRange, plotInsets: $plotInsets)
                    .frame(height: chartHeight)
            } else {
                Text("No weight data")
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .scenePadding(.horizontal)
            }

            if history.hasLimitedHistory(for: period) {
                Text("Limited history")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(plotInsets)
            }
        }
        .padding(.leading, 4)
        .padding(.trailing, 12)
    }

}

/// Daily weight averages with a period average line and selected reading labels.
private struct WeightChart: View {

    @Environment(WeightHistory.self) private var history

    @EnvironmentObject private var settings: Settings

    let period: WeightPage
    let dateRange: ClosedRange<Date>

    @Binding var plotInsets: EdgeInsets

    var body: some View {
        let labelledData = history.labelledData(period)
        let labelledDates = Set(labelledData.map(\.id))
        Chart {
            let data = history.validData(period)
            let gradient = LinearGradient(
                stops: [.init(color: trendColor, location: 0.5), .init(color: .clear, location: 1.5)],
                startPoint: .trailing,
                endPoint: .leading
            )

            RuleMark(y: .value("Average", history.average(for: period)))
                .foregroundStyle(trendColor.opacity(0.8))
                .lineStyle(StrokeStyle(lineWidth: 1.5, dash: [2, 3]))
                .accessibilityLabel(Text("Average"))
                .accessibilityValue(
                    Text(
                        """
                        \(history.average(for: period), format: .number.precision(.fractionLength(1))) \
                        \(settings.weightUnit.rawValue)
                        """
                    )
                )

            if let last = history.averages(for: period).last {
                RectangleMark(
                    xStart: .value("Date", period == .weekly ? last.date : last.date.lastMonday),
                    xEnd: .value("Date", dateRange.upperBound)
                )
                .foregroundStyle(.white.opacity(0.05))
                .accessibilityHidden(true)
            }

            ForEach(data) { day in
                if let weight = day.weightAvg {
                    LineMark(
                        x: .value("Date", day.date, unit: .day),
                        y: .value("Weight", weight)
                    )
                    .foregroundStyle(gradient)
                    .interpolationMethod(.monotone)
                    .lineStyle(StrokeStyle(lineWidth: period == .weekly ? 8 : 7))
                    .accessibilityLabel(Text(day.date, format: .dateTime.month().day().year()))
                    .accessibilityValue(
                        Text("\(weight, format: .number.precision(.fractionLength(1))) \(settings.weightUnit.rawValue)")
                    )

                    if labelledDates.contains(day.id) {
                        PointMark(
                            x: .value("Date", day.date, unit: .day),
                            y: .value("Weight", weight)
                        )
                        .foregroundStyle(.white.opacity(day.id == data.last?.id ? 1 : 0.6))
                        .symbolSize(day.id == data.last?.id ? 80 : 28)
                        .accessibilityHidden(true)

                        PointMark(
                            x: .value("Date", day.date, unit: .day),
                            y: .value("Weight", weight)
                        )
                        .foregroundStyle(.black)
                        .symbolSize(day.id == data.last?.id ? 20 : 7)
                        .accessibilityHidden(true)
                    } else {
                        PointMark(
                            x: .value("Date", day.date, unit: .day),
                            y: .value("Weight", weight)
                        )
                        .foregroundStyle(.white.opacity(0.45))
                        .symbolSize(7)
                        .accessibilityHidden(true)
                    }
                }
            }
        }
        .chartXScale(domain: dateRange)
        .chartYScale(domain: history.getYRange(period))
        .chartPlotStyle { plot in
            plot.overlay {
                Rectangle()
                    .strokeBorder(.white.opacity(0.2), lineWidth: 0.5)
                    .allowsHitTesting(false)
            }
        }
        .chartXAxis {
            AxisMarks(values: .stride(by: .day, count: period == .weekly ? 1 : 7)) { value in
                if let date = value.as(Date.self), date > dateRange.lowerBound, date < dateRange.upperBound {
                    AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5, dash: [2, 2]))
                        .foregroundStyle(.white.opacity(0.3))
                }

                if period == .weekly {
                    AxisValueLabel(
                        format: .dateTime.weekday(.narrow),
                        centered: true,
                        verticalSpacing: weightChartLabelSpacing
                    )
                        .font(.system(.caption, design: .rounded, weight: .medium))
                        .foregroundStyle(weightChartAxisLabelColor)
                } else {
                    AxisValueLabel(
                        format: .dateTime.day(.twoDigits),
                        verticalSpacing: weightChartLabelSpacing
                    )
                        .font(.system(.caption, design: .rounded, weight: .medium))
                        .foregroundStyle(weightChartAxisLabelColor)
                }
            }
        }
        .chartYAxis(.hidden)
        .chartOverlay { proxy in
            valueLabels(for: labelledData, proxy: proxy)
                .onGeometryChange(for: EdgeInsets.self) { geometry in
                    guard let anchor = proxy.plotFrame else { return EdgeInsets() }
                    let frame = geometry[anchor]
                    return EdgeInsets(
                        top: 0,
                        leading: frame.minX,
                        bottom: 0,
                        trailing: geometry.size.width - frame.maxX
                    )
                } action: { insets in
                    plotInsets = insets
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .font(.caption)
        .accessibilityLabel(period == .weekly ? Text("Weekly weight") : Text("Monthly weight"))
    }

}

extension WeightChart {

    private var trendColor: Color {
        switch history.trend(for: period) {
            case .orderedAscending: settings.burnedColor
            case .orderedDescending: settings.consumedColor
            default: .white.opacity(0.8)
        }
    }

    /// Draw in the plot overlay because mark annotations can disappear on watchOS.
    private func valueLabels(for days: [WeightChartData], proxy: ChartProxy) -> some View {
        let average = history.average(for: period)
        return GeometryReader { geometry in
            if let anchor = proxy.plotFrame {
                let plot = geometry[anchor]
                Canvas { context, _ in
                    var occupied: [CGRect] = []
                    // Give the latest reading priority, then label alternate readings in the week.
                    for (index, day) in days.reversed().enumerated() {
                        guard period == .monthly || index.isMultiple(of: 2), let weight = day.weightAvg else { continue }
                        // The marks use unit: .day, so their centers are halfway between day boundaries.
                        let center = day.date.addingTimeInterval(day.date.tomorrow.timeIntervalSince(day.date) / 2)
                        guard let point = proxy.position(for: (x: center, y: weight)) else { continue }
                        let text = Text(weight, format: .number.precision(.fractionLength(1)))
                            .font(.system(size: weightChartValueLabelSize, weight: .semibold, design: .rounded))
                            .foregroundStyle(.white.opacity(index == 0 ? 1 : 0.6))
                        let label = context.resolve(text)
                        let size = label.measure(in: plot.size)
                        let x = min(max(plot.minX + point.x - size.width / 2, plot.minX), plot.maxX - size.width)
                        let y = plot.minY + point.y
                        let above = y - 11 - size.height
                        let below = y + 11
                        let preferBelow = period == .monthly && weight < average
                        for top in preferBelow ? [below, above] : [above, below] {
                            let frame = CGRect(origin: CGPoint(x: x, y: top), size: size)
                            guard plot.contains(frame), !occupied.contains(where: { $0.intersects(frame) }) else { continue }
                            context.draw(label, in: frame)
                            occupied.append(frame.insetBy(dx: -2, dy: -1))
                            break
                        }
                    }
                }
            }
        }
    }

}

private let weightChartLabelSpacing: CGFloat = 4
private let weightChartValueLabelSize: CGFloat = 11
private let weightChartAxisLabelColor = Color(white: 0.75)
