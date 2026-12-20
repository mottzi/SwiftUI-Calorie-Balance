import SwiftUI
import Charts

struct WeeklyChart: View {

    var showsAlternateLabels = false
    var isRoomy = false

    @EnvironmentObject private var AppSettings: Settings

    @Environment(WeightHistory.self) private var weightHistory
    @Environment(\.colorScheme) private var colorScheme

    @State private var plotSize: CGSize = .zero
    @State private var labelHeight: CGFloat = 0
    @State private var labelWidth: CGFloat = 0

    var body: some View {
        if let dateRange = weightHistory.chartDateRange(for: .weekly) {
            let average = weightHistory.average(for: .weekly)
            Chart {
                // average line horizontal
                RuleMark(y: .value("Value", average))
                    .foregroundStyle(trendColor.opacity(0.8))
                    .lineStyle(StrokeStyle(lineWidth: 1.5, dash: [2, 3]))
                
                // today highlight background
                RectangleMark(
                    xStart: .value("Date", weightHistory.weeklyAverages.last!.date.tomorrow),
                    xEnd: .value("Date", weightHistory.weeklyAverages.last!.date)
                )
                    .foregroundStyle(Color("SecondaryTextColor").opacity(0.1))
                
                let gradient = LinearGradient(
                    stops: [.init(color: trendColor, location: 0.5), .init(color: Color.clear, location: 1.5)],
                    startPoint: .trailing,
                    endPoint: .leading
                )
                
                let validData = weightHistory.validData(.weekly)

                ForEach(Array(validData.enumerated()), id: \.element.id) { (index, item) in
                    let spacing: CGFloat = showsAlternateLabels
                        ? 8
                        : plotSize.width > 0 && labelWidth + 4 > plotSize.width / 7 && index.isMultiple(of: 2) ? 24 : 8
                    LineMark(
                        x: .value("Date", item.date, unit: .weekday),
                        y: .value("Value", item.weightAvg!)
                    )
                    .foregroundStyle(gradient)
                    .interpolationMethod(.monotone)
                    .lineStyle(StrokeStyle(lineWidth: 8))

                    PointMark(
                        x: .value("Date", item.date, unit: .weekday),
                        y: .value("Value", item.weightAvg!)
                    )
                    .foregroundStyle(Color(index == validData.count - 1 ? "SecondaryTextColor1" : "SecondaryTextColor"))
                    .symbolSize(index == validData.count - 1 ? 113 : 50)
                    .annotation(position: weightLabelPosition(
                        for: item.weightAvg!, range: weightHistory.getYRange(.weekly),
                        avoiding: isRoomy ? average : nil, spacing: spacing,
                        plotHeight: plotSize.height, labelHeight: labelHeight
                    ), spacing: spacing) {
                        if !showsAlternateLabels || (validData.count - 1 - index).isMultiple(of: 2) {
                            Text(verbatim: isRoomy
                                ? item.weightAvg!.formatted(.number.precision(.fractionLength(1)))
                                : String(format: "%.1f", item.weightAvg!))
                                .font(isRoomy ? .footnote.weight(.semibold) : .system(size: 11, weight: .semibold))
                                .foregroundStyle(Color(index == validData.count - 1 ? "TextColor" : "SecondaryTextColor"))
                                .fixedSize()
                                .onGeometryChange(for: CGSize.self) { geometry in
                                    geometry.size
                                } action: { size in
                                    labelHeight = size.height
                                    labelWidth = max(labelWidth, size.width)
                                }
                        }
                    }

                    PointMark(
                        x: .value("Date", item.date, unit: .weekday),
                        y: .value("Value", item.weightAvg!)
                    )
                    .foregroundStyle(AppSettings.CardBackground)
                    .symbolSize(index == validData.count - 1 ? 28 : 13)
                }
            }
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            .brightness(level: .primary)
            .saturation(Settings.baseSaturation)
            .chartYScale(domain: weightHistory.getYRange(.weekly))
            .chartPlotStyle { plot in
                plot.onGeometryChange(for: CGSize.self) { geometry in
                    geometry.size
                } action: { size in
                    plotSize = size
                }
            }
            .chartYAxis {
                AxisMarks(values: weightHistory.createYRangeArray(.weekly)) {
                    AxisValueLabel()
                        .font(isRoomy ? .footnote : nil)
                        .foregroundStyle(Color("SecondaryTextColor"))
                }
                
                AxisMarks(values: [weightHistory.getYTopRange(.weekly), weightHistory.getYBottomRange(.weekly)]) {
                    AxisGridLine()
                }
                
            }
            .chartXScale(domain: dateRange)
            .chartXAxis {
                AxisMarks(values: .stride(by: .day)) { day in
                    if day.index != 0 && day.index != day.count - 1 {
                        AxisGridLine()
                    } else {
                        AxisGridLine(stroke: .init(lineWidth: 0.5))
                    }
                    
                    AxisValueLabel(format: .dateTime.weekday(isRoomy ? .abbreviated : .narrow), centered: true)
                        .font(isRoomy ? .footnote : nil)
                        .foregroundStyle(Color("SecondaryTextColor"))
                }
            }
            .id(colorScheme)
        }
    }
    
}

/// Both periods prefer labels above their points. On larger charts, move the
/// label below when the dashed average would cross it and there is room.
func weightLabelPosition(
    for weight: Double, range: ClosedRange<Int>, avoiding average: Double?,
    spacing: CGFloat, plotHeight: CGFloat, labelHeight: CGFloat
) -> AnnotationPosition {
    guard plotHeight > 0, labelHeight > 0 else { return .top }
    let span = Double(range.upperBound - range.lowerBound)
    let spaceAbove = CGFloat((Double(range.upperBound) - weight) / span) * plotHeight
    let requiredSpace = labelHeight + spacing + 6
    guard plotHeight - spaceAbove >= requiredSpace else { return .top }
    if let average {
        let distance = CGFloat((average - weight) / span) * plotHeight
        if (spacing...requiredSpace).contains(distance) { return .bottom }
    }
    return spaceAbove < requiredSpace ? .bottom : .top
}

extension WeeklyChart {

    /// Uses the period trend to select the existing chart color.
    private var trendColor: Color {
        switch weightHistory.trend(for: .weekly) {
            case .orderedAscending: AppSettings.burnedColor
            case .orderedDescending: AppSettings.consumedColor
            default: Color(white: 0.22)
        }
    }

}

#if !WIDGET_EXTENSION
#Preview { PreviewPager }
#endif
