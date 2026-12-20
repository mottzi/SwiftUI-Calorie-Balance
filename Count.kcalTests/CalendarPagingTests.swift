import Foundation
import SwiftUI
import Testing
@testable import Count_kcal

struct CalendarPagingTests {

    @MainActor @Test(arguments: [-4, -1, 0, 1, 4])
    func selectingDaysWithinPreparedWeekKeepsScrollTargetsStable(weekOffset: Int) {
        let calendar = Calendar.current
        // This week also exercises calendar-day arithmetic across the autumn DST change.
        let today = calendar.date(from: DateComponents(year: 2026, month: 10, day: 25))!
        let navigation = DayPager(past: 5, future: 1, today: today)
        let start = calendar.date(
            byAdding: .day, value: weekOffset * 7,
            to: navigation.balanceWeekStart(for: today)
        )!
        let edge = navigation.day(inBalanceWeek: start)
        navigation.selectDay(edge, animated: true)
        // Both scroll strips have settled after displaying the destination week.
        navigation.ensureSelectionBuffer()
        let targets = navigation.pages.map(\.id)

        for offset in [0, 6, 1, 5, 2, 4, 3] {
            let day = calendar.date(byAdding: .day, value: offset, to: start)!
            navigation.ensurePagesForSelection(day)
            navigation.selectDay(day, animated: true)
            navigation.ensureSelectionBuffer()
            #expect(navigation.pages.map(\.id) == targets)
            #expect(navigation.page(for: day) != nil)
        }
    }

    @MainActor @Test func initialWeekAlreadyHasStableScrollTargets() {
        let calendar = Calendar.current
        let today = calendar.date(from: DateComponents(year: 2026, month: 3, day: 29))!
        let navigation = DayPager(past: 5, future: 1, today: today)
        let targets = navigation.pages.map(\.id)
        let start = navigation.balanceWeekStart(for: today)

        for offset in 0..<7 {
            let day = calendar.date(byAdding: .day, value: offset, to: start)!
            navigation.ensurePagesForSelection(day)
            #expect(navigation.pages.map(\.id) == targets)
        }
    }

    @Test(arguments: [-117.0, -100.0, 100.0, 117.0])
    func stoppedDragAdvancesToAdjacentDay(travel: Double) {

        let width: CGFloat = 402
        let movement = CGFloat(travel)
        let original = 14 * width
        let destination = CalendarPagingBehavior.destination(
            original: original,
            native: original,
            travel: movement,
            pageWidth: width,
            contentWidth: 29 * width
        )
        let expected = original + (movement > 0 ? width : -width)
        #expect(destination == expected)
    }

    @Test(arguments: [-99.9, -62.0, -20.0, 0.0, 20.0, 62.0, 99.9])
    func smallStoppedMovementKeepsNativeCancellation(travel: Double) {
        #expect(CalendarPagingBehavior.destination(
            original: 804,
            native: 804,
            travel: travel,
            pageWidth: 402,
            contentWidth: 4_020
        ) == 804)
    }

    @Test(arguments: [-1.0, 1.0])
    func nativeFlickAdvancesEvenWithSmallMovement(direction: Double) {

        let original: CGFloat = 2_010
        let native = original + CGFloat(direction) * 402
        #expect(CalendarPagingBehavior.destination(
            original: original,
            native: native,
            travel: CGFloat(direction) * 25,
            pageWidth: 402,
            contentWidth: 4_020
        ) == native)
    }

    @Test func nativeReverseFlickOverridesEarlierDragDirection() {
        #expect(CalendarPagingBehavior.destination(
            original: 804,
            native: 402,
            travel: 150,
            pageWidth: 402,
            contentWidth: 4_020
        ) == 402)
    }

    @Test(arguments: [-2_000.0, 2_000.0])
    func fastFlickCannotSkipSeveralDays(travel: Double) {
        #expect(CalendarPagingBehavior.destination(
            original: 2_010,
            native: 2_010 + travel,
            travel: travel,
            pageWidth: 402,
            contentWidth: 4_020
        ) == (travel > 0 ? 2_412 : 1_608))
    }

    @Test func cannotScrollBeyondBufferedPages() {
        #expect(CalendarPagingBehavior.destination(
            original: 0,
            native: 0,
            travel: -117,
            pageWidth: 402,
            contentWidth: 1_206
        ) == 0)
        #expect(CalendarPagingBehavior.destination(
            original: 804,
            native: 804,
            travel: 117,
            pageWidth: 402,
            contentWidth: 1_206
        ) == 804)
    }

    @Test(arguments: [200.0, 600.0])
    func slowDragThresholdUsesPointsRegardlessOfPageWidth(width: Double) {

        let pageWidth = CGFloat(width)
        let nextPage = pageWidth * 2
        #expect(CalendarPagingBehavior.destination(
            original: pageWidth,
            native: pageWidth,
            travel: 100,
            pageWidth: pageWidth,
            contentWidth: pageWidth * 5
        ) == nextPage)
        #expect(CalendarPagingBehavior.destination(
            original: pageWidth,
            native: pageWidth,
            travel: 99,
            pageWidth: pageWidth,
            contentWidth: pageWidth * 5
        ) == pageWidth)
    }

    @Test func unlaidOutStripKeepsItsPosition() {
        #expect(CalendarPagingBehavior.destination(
            original: 804,
            native: 804,
            travel: 117,
            pageWidth: 0,
            contentWidth: 1_206
        ) == 804)
    }

}

struct DashboardLayoutTests {

    private func browser(
        _ width: CGFloat, _ height: CGFloat, regularPad: Bool = true, dynamicType: DynamicTypeSize = .large,
        showsWeek: Bool = true, collapsed: Bool = false
    ) -> DashboardDateBrowser {
        DashboardDateBrowser(
            size: CGSize(width: width, height: height), regularPad: regularPad, dynamicType: dynamicType,
            showsWeek: showsWeek, collapsed: collapsed
        )
    }

    @Test func sidebarPreservesDailyColumnsAndCanCollapse() {
        let landscape = browser(1366, 920)
        #expect(landscape == .sidebar)
        #expect(landscape.contentWidth(in: 1366) < 1366 - DashboardDateBrowser.sidebarWidth)
        #expect(browser(1100, 700, showsWeek: false) == .sidebar)
        #expect(landscape.contentWidth(in: 1100) == 720)
        #expect(browser(1099, 700) == .unavailable)
        #expect(browser(1194, 740, dynamicType: .xxLarge) == .unavailable)
        #expect(browser(1366, 920, dynamicType: .xxxLarge) == .sidebar)
        let collapsed = browser(1366, 920, collapsed: true)
        #expect(collapsed == .collapsed)
        #expect(!collapsed.isExpanded)
        #expect(collapsed.contentWidth(in: 1366) == 1140)
    }

    @Test func tallWindowsPairCalendarWithWeekAboveTheCards() {
        let portrait = browser(834, 1100)
        #expect(portrait == .header)
        #expect(portrait.contentWidth(in: 834) == 834)
        #expect(browser(800, 1000).isExpanded)
        #expect(browser(744, 1040) == .header)
        #expect(browser(744, 1040, dynamicType: .xLarge) == .unavailable)
        #expect(browser(834, 1100, showsWeek: false) == .unavailable)
        #expect(browser(834, 1100, collapsed: true) == .collapsed)
        #expect(browser(834, 1100, dynamicType: .xxxLarge) == .unavailable)
    }

    @Test func smallWindowsPhonesAndAccessibilitySizesKeepTheTransientCalendar() {
        #expect(browser(743, 1050) == .unavailable)
        #expect(browser(1133, 599) == .unavailable)
        #expect(browser(834, 999) == .unavailable)
        #expect(browser(430, 900, regularPad: false) == .unavailable)
        // A wide phone such as the open Duo still uses the calendar popover.
        #expect(browser(951, 669, regularPad: false) == .unavailable)
        #expect(browser(1366, 920, regularPad: false) == .unavailable)
        #expect(browser(1366, 920, dynamicType: .accessibility1) == .unavailable)
        #expect(browser(1024, 1220, dynamicType: .accessibility2) == .unavailable)
        #expect(browser(600, 820, collapsed: true) == .unavailable)
    }

    @Test func dashboardRespondsToWindowWidthAndTextSize() {
        let phone = DailyCardMetrics(width: 430, dynamicType: .large)
        #expect(!phone.usesColumns)
        #expect(phone.ringDiameter == 130)
        #expect(!phone.usesLargeCalorieText)
        #expect(!DailyCardMetrics(width: 744, dynamicType: .large).usesLargeCalorieText)
        #expect(DailyCardMetrics(width: 834, dynamicType: .large).usesLargeCalorieText)
        #expect(DailyCardMetrics(width: 867, dynamicType: .large).usesLargeCalorieText)
        #expect(!DailyCardMetrics(width: 700, dynamicType: .large).usesColumns)
        #expect(DailyCardMetrics(width: 720, dynamicType: .large).usesColumns)
        #expect(!DailyCardMetrics(width: 744, dynamicType: .xxLarge).usesColumns)
        #expect(DailyCardMetrics(width: 900, dynamicType: .xxxLarge).usesColumns)
        #expect(!DailyCardMetrics(width: 1140, dynamicType: .accessibility1).usesColumns)
        #expect(DailyCardMetrics(width: 1000, dynamicType: .large).ringDiameter > phone.ringDiameter)
    }

    @Test(arguments: [
        "calories,nutrients,steps", "calories,steps,nutrients",
        "nutrients,calories,steps", "steps,calories,nutrients",
        "nutrients,steps,calories", "steps,nutrients,calories"
    ])
    func dailyCardsKeepReadingOrderAndAlignedEdges(order: String) {
        let saved = DailyDashboardCard.orderedCards(from: order)
        for showsSteps in [true, false] {
            let cards = saved.filter { showsSteps || $0 != .steps }
            for width: CGFloat in [720, 1140] {
                let metrics = DailyCardMetrics(width: width, dynamicType: .large, cards: cards)
                let layout = DailyCardColumns(spansCalories: metrics.spansCalories)
                let frames = layout.frames(width: width, cards: cards) { index, _ in
                    switch cards[index] {
                    case .calories: width > 900 ? 330 : 260
                    case .nutrients: metrics.spansCalories ? 110 : 202
                    case .steps: 96
                    }
                }
                let faces = frames.map { $0.insetBy(dx: CardMetrics.horizontalInset, dy: 0) }
                #expect(faces.count == cards.count)
                #expect(faces.first?.minX == CardMetrics.horizontalInset)
                #expect(faces.map(\.maxX).max() == width - CardMetrics.horizontalInset)
                for (index, face) in faces.enumerated() {
                    for next in faces.dropFirst(index + 1) {
                        #expect(!face.intersects(next))
                        #expect(face.minY < next.minY || (face.minY == next.minY && face.minX < next.minX))
                    }
                }
                #expect(abs(faces[1].minX - faces[0].maxX - DailyCardMetrics.spacing) < 0.001)
                if cards.count == 2 {
                    #expect(faces[0].height == faces[1].height)
                } else if cards.last == .calories {
                    #expect(faces[0].maxY == faces[1].maxY)
                    #expect(faces[2].minY == faces[0].maxY + DailyCardMetrics.spacing)
                    #expect(frames[2].width == width)
                } else {
                    let calories = cards.firstIndex(of: .calories)!
                    #expect(faces[calories].maxY == faces[2].maxY)
                    #expect(faces[2].minY == faces[1 - calories].maxY + DailyCardMetrics.spacing)
                }
            }
        }
    }

    @MainActor @Test func sidebarWeekUsesCompactBarHeightAndLabelOffset() {
        let sidebar = WeekGraphMetrics.browser(width: 336)
        #expect(sidebar.height == 60)
        #expect(sidebar.valueOffset == 14)
        #expect(WeekBalanceChartContent.VBarBalanceGraph.barHeight(graphHeight: sidebar.height, ratio: 1) == 29)
    }

    @MainActor @Test func portraitWeekKeepsPhoneBarProportionsUpToTheBarWidthLimit() {
        typealias Bar = WeekBalanceChartContent.VBarBalanceGraph
        for width: CGFloat in [410, 632, 900] {
            let metrics = WeekGraphMetrics.browser(width: width)
            let barWidth = Bar.barWidth((width - 16) / 7, isWide: true)
            let maximum = Bar.barHeight(graphHeight: metrics.height, ratio: 1)
            #expect(abs(maximum / barWidth - 29 / 37.5) < 0.001)
            #expect(metrics.valueOffset > 14 && metrics.valueOffset <= 20)
        }
        #expect(WeekGraphMetrics.browser(width: 900).height == WeekGraphMetrics.browser(width: 1200).height)
    }

    @MainActor @Test func weightChartScalesWithinBounds() {
        #expect(WeightCard.chartHeight(for: 430) == 130)
        #expect(WeightCard.chartHeight(for: 720) > 130)
        #expect(WeightCard.chartHeight(for: 1000) > WeightCard.chartHeight(for: 720))
        #expect(WeightCard.chartHeight(for: 1140) == 270)
    }

    @MainActor @Test func weightChartCapsShortWideWindowsAndRetainsLabelSpace() {
        #expect(WeightCard.chartHeight(for: 1140, viewportHeight: 936) == 215)
        #expect(WeightCard.chartHeight(for: 1140, viewportHeight: 460) == 176)
        #expect(WeightCard.chartHeight(for: 1140, viewportHeight: 0) == 270)
        #expect(WeightCard.chartHeight(for: 1000, viewportHeight: 1240) == WeightCard.chartHeight(for: 1000))
        #expect(WeightCard.chartHeight(for: 430, viewportHeight: 380) == 130)
    }

}
