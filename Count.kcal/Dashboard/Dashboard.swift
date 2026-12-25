import SwiftUI

extension EnvironmentValues {
    /// The pager's usable width including the cards' outer margins.
    @Entry var dashboardContentWidth: CGFloat = 0
    @Entry var dailyCardMetrics = DailyCardMetrics(width: 0, dynamicType: .large)
}

/// Only daily cards opt into these metrics. Received calorie cards retain the compact presentation.
struct DailyCardMetrics {
    static let spacing: CGFloat = 20

    let isDailyDashboard: Bool
    let usesColumns: Bool
    let isRoomy: Bool
    let isNarrow: Bool
    let ringDiameter: CGFloat
    let spansCalories: Bool

    var usesLargeCalorieText: Bool { ringDiameter >= 154 }

    init(width: CGFloat, dynamicType: DynamicTypeSize, cards: [DailyDashboardCard] = []) {
        let minimumWidth: CGFloat
        switch dynamicType {
        case .xLarge: minimumWidth = 800
        case .xxLarge: minimumWidth = 840
        case .xxxLarge: minimumWidth = 880
        default: minimumWidth = 720
        }
        isDailyDashboard = width > 0
        usesColumns = width >= minimumWidth && !dynamicType.isAccessibilitySize
        spansCalories = usesColumns && cards.count == 3 && cards.last == .calories
        isRoomy = width >= 500
        isNarrow = width > 0 && width < (dynamicType >= .xLarge ? 420 : 365)
        let available = width - 2 * CardMetrics.horizontalInset
        let faceWidth = usesColumns ? (available - Self.spacing) / 2 : available
        if isNarrow {
            ringDiameter = min(130, max(110, (faceWidth * 0.39).rounded()))
        } else {
            ringDiameter = isRoomy ? min(204, max(130, (faceWidth * 0.4).rounded())) : 130
        }
    }
}

/// Daily energy, nutrient, and step summary.
struct Dashboard: View {

    @EnvironmentObject private var settings: Settings

    @Environment(HealthInterface.self) private var day
    @Environment(\.dashboardContentWidth) private var width
    @Environment(\.dynamicTypeSize) private var dynamicType

    @Binding var todayPageMode: TodayPageMode

    var nutrientGoals: NutrientGoals? = nil
    
    var body: some View {
        if day.sample.isUnavailable {
            ContentUnavailableView(
                "Health data unavailable",
                systemImage: "exclamationmark.icloud",
                description: Text("Pull down to try again.")
            )
        } else {
            cards
        }
    }

}

extension Dashboard {

    private var cards: some View {
        let visible = settings.dailyCards.filter { $0 != .steps || settings.showDashboardSteps }
        let metrics = DailyCardMetrics(width: width, dynamicType: dynamicType, cards: visible)
        let layout = metrics.usesColumns
            ? AnyLayout(DailyCardColumns(spansCalories: metrics.spansCalories))
            : AnyLayout(VStackLayout(spacing: DailyCardMetrics.spacing))
        return layout {
            ForEach(visible) { card in
                Group {
                    switch card {
                        case .calories: DashboardCalories(todayPageMode: $todayPageMode)
                        case .nutrients: MacroCard(goals: nutrientGoals)
                        case .steps: DashboardSteps()
                    }
                }
                .accessibilityElement(children: .contain)
                .accessibilitySortPriority(-Double(visible.firstIndex(of: card) ?? 0))
                .layoutValue(key: DailyCardKey.self, value: card)
            }
        }
        .accessibilityElement(children: .contain)
        .environment(\.dailyCardMetrics, metrics)
    }

}

private struct DailyCardKey: LayoutValueKey {
    static let defaultValue: DailyDashboardCard = .calories
}

/// Give Calories a full column. Keep Steps at its natural height and distribute any
/// extra space in the opposite column across the three nutrient rows.
struct DailyCardColumns: Layout {
    let spansCalories: Bool

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 760
        let frames = frames(width: width, subviews: subviews)
        return CGSize(width: width, height: frames.map(\.maxY).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (view, frame) in zip(subviews, frames(width: bounds.width, subviews: subviews)) {
            view.place(
                at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                anchor: .topLeading,
                proposal: ProposedViewSize(frame.size)
            )
        }
    }

    private func frames(width: CGFloat, subviews: Subviews) -> [CGRect] {
        frames(width: width, cards: subviews.map { $0[DailyCardKey.self] }) { index, width in
            subviews[index].sizeThatFits(ProposedViewSize(width: width, height: nil)).height
        }
    }

    func frames(
        width: CGFloat, cards: [DailyDashboardCard], measure: (Int, CGFloat) -> CGFloat
    ) -> [CGRect] {
        // Every Card already supplies an inset on both sides of the central gutter.
        let spacing = DailyCardMetrics.spacing
        let gutter = spacing - 2 * CardMetrics.horizontalInset
        let columnWidth = max(0, width - gutter) / 2
        // With Calories last, keep both progress cards above it in reading order.
        if spansCalories, cards.count == 3 {
            let firstWidth = (width - gutter) * (cards.first == .nutrients ? 2 : 1) / 3
            let secondWidth = width - gutter - firstWidth
            let height = max(measure(0, firstWidth), measure(1, secondWidth))
            return [
                CGRect(x: 0, y: 0, width: firstWidth, height: height),
                CGRect(x: firstWidth + gutter, y: 0, width: secondWidth, height: height),
                CGRect(x: 0, y: height + spacing, width: width, height: measure(2, width))
            ]
        }
        let heights = cards.indices.map { measure($0, columnWidth) }
        guard let calories = cards.firstIndex(of: .calories) else { return [] }
        let stack = cards.indices.filter { $0 != calories }
        let stackHeight = stack.reduce(0) { $0 + heights[$1] } + CGFloat(stack.count - 1) * spacing
        let height = max(heights[calories], stackHeight)
        var y: CGFloat = 0
        return cards.indices.map { index in
            let isCalories = index == calories
            let leading = isCalories == (calories == 0)
            let x = leading ? 0 : width - columnWidth
            if isCalories {
                return CGRect(x: x, y: 0, width: columnWidth, height: height)
            }
            let extra = cards[index] == .nutrients ? height - stackHeight : 0
            let frame = CGRect(x: x, y: y, width: columnWidth, height: heights[index] + extra)
            y = frame.maxY + spacing
            return frame
        }
    }
}

/// Daily calorie card and the Today mode control.
private struct DashboardCalories: View {

    @Environment(Streak.self) private var streak
    @Environment(HealthInterface.self) private var day
    @Environment(\.dailyCardMetrics) private var metrics
    @EnvironmentObject private var settings: Settings
    @State private var imageSelection: CalorieImageSelection?

    @Binding var todayPageMode: TodayPageMode

    var body: some View {
        Card(
            "Calories",
            level: metrics.usesColumns && !day.isTodayPage ? .primary : .clear,
            secondaryTitle: subtitle,
            innerPadding: 0
        ) {
            Group {
                if day.isTodayPage {
                    CaloriesMidnightCard(todayPageMode: $todayPageMode)
                } else {
                    CaloriesCard(mode: .now)
                        // The card background fills this reserved depth in the column layout.
                        .padding(.bottom, CaloriesMidnightCard.rimDepth)
                }
            }
            .modifier(HealthLoadingPlaceholder(
                isLoading: !day.hasLoadedSnapshot,
                label: "Loading calorie data",
                showsProgressIndicator: true
            ))
            .contentShape(.contextMenuPreview, .rect(cornerRadius: CardMetrics.cornerRadius))
            .contextMenu {
                if day.hasLoadedSnapshot && day.id <= .now {
                    Button("Share as Image", systemImage: "square.and.arrow.up") {
                        guard let snapshot = CalorieCardSnapshotBuilder.build(sample: day.sample, settings: settings)
                        else { return }
                        let midnight = day.isTodayPage && todayPageMode.selection == .second
                        imageSelection = CalorieImageSelection(
                            snapshot: snapshot, mode: midnight ? .midnight : .now,
                            currentStreak: SharingStreakBuilder.summary(streak, settings: settings)
                        )
                    }
                }
            }
        }
        .sheet(item: $imageSelection) { CalorieImageSheet(selection: $0) }
    }

}

extension DashboardCalories {

    private var subtitle: String {
        guard day.hasLoadedSnapshot else { return "" }
        if day.isTodayPage {
            if todayPageMode.selection == .second {
                return String(localized: "Midnight")
            } else {
                return String(localized: "Now, \((day.sample.lastDataSync ?? .now).shortTime)")
            }
        }
        
        return String("")
    }

}

/// Step progress for the current day's health snapshot.
private struct DashboardSteps: View {

    @EnvironmentObject private var settings: Settings
    @Environment(\.dailyCardMetrics) private var metrics

    @Environment(HealthInterface.self) private var day

    var body: some View {
        Card("Steps") {
            ReachableView(
                "Steps",
                context: .app,
                consumedValue: day.sample.steps,
                goalValue: settings.stepsGoal,
                unit: "",
                numberFormat: .number,
                color: settings.burnedColor,
                graphHeight: metrics.isRoomy ? 12 : 10,
                labelFont: metrics.isRoomy ? .subheadline : .caption,
                emphasizesTotal: metrics.isRoomy,
                isLoading: !day.hasLoadedSnapshot
            )
            .frame(maxHeight: metrics.spansCalories ? .infinity : nil)
            .padding(.horizontal, 11)
            .padding(.bottom, 6)
            .modifier(HealthLoadingPlaceholder(isLoading: !day.hasLoadedSnapshot, label: "Loading step data"))
        }
    }

}

#Preview { PreviewPager }
