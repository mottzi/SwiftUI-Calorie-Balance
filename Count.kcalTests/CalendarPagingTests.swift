import Foundation
import SwiftUI
import Testing
import UIKit
@testable import Count_kcal

struct CalendarPagingTests {

    @available(iOS 18, *)
    @MainActor @Test(.serialized, arguments: [
        [25, 18, 11, 17, 23, 29, 8, 25, 18, 11],
        [25, 1, 25, 24, 25],
        [25, 4, 11, 18, 2, 25, 23, 25]
    ])
    func calendarJumpsKeepBothStripsAligned(days: [Int]) async throws {

        let calendar = Calendar.current
        let today = calendar.date(from: DateComponents(year: 2026, month: 12, day: 25))!
        let navigation = DayPager(past: 5, future: 1, today: today)
        let rendered = RenderedCalendarPages()
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: ClippedCalendar(navigation: navigation, rendered: rendered))
        window.isHidden = false
        defer { window.isHidden = true }

        func select(_ target: Date) {
            navigation.ensurePagesForSelection(target)
            navigation.selectDay(target, animated: true)
        }

        func requireAlignment(on target: Date) async throws {
            let week = navigation.balanceWeekStart(for: target)
            let deadline = ContinuousClock.now + .seconds(3)
            while (rendered.day != target || rendered.week != week) && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(16))
            }
            try #require(rendered.day == target)
            try #require(rendered.week == week)
            #expect(navigation.selectedDay == target)
        }

        // Inserting whole weeks can put the destination at the old page's offset.
        for day in days {
            let target = calendar.date(byAdding: .day, value: day - 25, to: today)!
            select(target)
            try await requireAlignment(on: target)
        }

        // Reverse a jump as soon as the starting page moves, before the animation settles.
        let start = navigation.selectedDay
        select(calendar.date(byAdding: .day, value: -7, to: today)!)
        let deadline = ContinuousClock.now + .seconds(3)
        while rendered.day == start && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(16))
        }
        try #require(rendered.day != start)
        select(start)
        try await requireAlignment(on: start)

        // After a return to Today, check the actual offset during the next swipe.
        // Checking only the final selection would miss a jump back at the midpoint.
        select(today)
        try await requireAlignment(on: today)
        let root = try #require(window.rootViewController?.view)
        let strip = try #require(dayStrip(in: root))
        let origin = strip.contentOffset.x
        let width = strip.bounds.width
        let yesterday = calendar.date(byAdding: .day, value: -1, to: today)!
        strip.delegate?.scrollViewWillBeginDragging?(strip)
        for fraction: CGFloat in [0.1, 0.4, 0.55, 0.8, 1] {
            let x = origin - width * fraction
            strip.contentOffset.x = x
            try await Task.sleep(for: .milliseconds(50))
            #expect(abs(strip.contentOffset.x - x) < 0.5)
            #expect(navigation.selectedDay == (fraction < 0.5 ? today : yesterday))
        }
        strip.delegate?.scrollViewDidEndDragging?(strip, willDecelerate: false)
        try await requireAlignment(on: yesterday)
        select(today)
        try await requireAlignment(on: today)
    }

    @MainActor
    private func dayStrip(in view: UIView) -> UIScrollView? {
        if let scroll = view as? UIScrollView, scroll.bounds.height == ClippedCalendar.dayHeight,
           scroll.contentSize.width > scroll.bounds.width { return scroll }
        for child in view.subviews {
            if let strip = dayStrip(in: child) { return strip }
        }
        return nil
    }

    @Test func horizontalMotionSeparatesTheDragThresholdFromThePageMidpoint() {
        let origin: CGFloat = 20 * 402
        for direction: CGFloat in [-1, 1] {
            let start = CalendarPageMotion(offset: origin + direction * 117, width: 402, origin: origin)
            #expect(start.index == 20)
            #expect(start.travel == direction * 100)
            #expect(!start.aligned)
            let crossing = CalendarPageMotion(offset: origin + direction * 202, width: 402, origin: origin)
            #expect(crossing.index == 20 + Int(direction))
            #expect(!crossing.aligned)
            let finish = CalendarPageMotion(offset: origin + direction * 402, width: 402, origin: origin)
            #expect(finish.index == crossing.index)
            #expect(finish.aligned)
        }
        #expect(CalendarPageMotion(offset: 0, width: 0, origin: nil).index == nil)
    }

    @Test func aSwipeDuringTheReturnToTodayMovesAtMostOneDay() {
        let width: CGFloat = 402
        let today = 41 * width
        for direction: CGFloat in [-1, 1] {
            // The jump is still showing an intermediate date under the finger.
            let origin = (24 - direction * 0.45) * width
            func page(travel: CGFloat, velocity: CGFloat) -> CGFloat {
                CalendarPagingBehavior.destination(
                    original: today, native: 24 * width, travel: travel,
                    pageWidth: width, contentWidth: 56 * width,
                    interruptedOrigin: origin, velocity: velocity
                )
            }
            #expect(page(travel: 0, velocity: 0) == today)
            #expect(page(travel: direction * 100, velocity: 0) == today + direction * width)
            #expect(page(travel: direction * 20, velocity: direction) == today + direction * width)
        }
    }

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

    @MainActor @Test func openingMonthKeepsDayAndWeekOffsetsStable() {
        let calendar = Calendar.current
        let today = calendar.date(from: DateComponents(year: 2026, month: 12, day: 25))!
        let navigation = DayPager(past: 5, future: 1, today: today)
        let firstDay = navigation.pages.first?.id
        let firstWeek = navigation.balanceWeeks.first?.id
        let first = calendar.date(byAdding: .day, value: -21, to: today)!
        navigation.ensurePagesForSelection(first)
        #expect(navigation.pages.first?.id == firstDay)
        #expect(navigation.balanceWeeks.first?.id == firstWeek)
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

/// Tracks actual horizontal alignment independently of SwiftUI's requested scroll position.
@MainActor
private final class RenderedCalendarPages {
    var day: Date?
    var week: Date?
}

/// The month and week leave less than half of the day visible in the vertical viewport.
private struct ClippedCalendar: View {

    static let dayHeight: CGFloat = 500
    let navigation: DayPager
    let rendered: RenderedCalendarPages

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                Color.clear.frame(height: 100)
                strip(navigation.balanceWeeks.map(\.id), height: 80, page: \.week)
                    .calendarPaging(
                        pages: navigation.balanceWeeks,
                        selection: navigation.balanceWeekStart(for: navigation.selectedDay),
                        animated: true,
                        onSelect: { navigation.selectDay(navigation.day(inBalanceWeek: $0), animated: true) },
                        onActivity: { navigation.weekIsScrolling = $0 }
                    )
                    .transaction { $0.animation = nil }
                    .geometryGroup()
                strip(navigation.pages.map(\.id), height: Self.dayHeight, page: \.day)
                    .calendarPaging(
                        pages: navigation.pages,
                        selection: navigation.selectedDay,
                        animated: navigation.animatesDayScroll,
                        onSelect: { navigation.selectDay($0) },
                        onActivity: { navigation.dayIsScrolling = $0 }
                    )
            }
        }
        .frame(height: 300)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func strip(
        _ dates: [Date],
        height: CGFloat,
        page: ReferenceWritableKeyPath<RenderedCalendarPages, Date?>
    ) -> some View {
        ScrollView(.horizontal) {
            LazyHStack(spacing: 0) {
                ForEach(dates, id: \.self) { date in
                    Color.blue.frame(height: height)
                        .containerRelativeFrame(.horizontal)
                        .id(date)
                        .onGeometryChange(for: Bool.self) { geometry in
                            abs(geometry.frame(in: .scrollView(axis: .horizontal)).minX) < 0.5
                        } action: { aligned in
                            if aligned {
                                rendered[keyPath: page] = date
                            } else if rendered[keyPath: page] == date {
                                rendered[keyPath: page] = nil
                            }
                        }
                }
            }
            .scrollTargetLayout()
        }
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
