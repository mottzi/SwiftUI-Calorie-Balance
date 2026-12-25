import SwiftUI
import WidgetKit
import StoreKit

extension EnvironmentValues {
    /// Height available to the dashboard before its content scrolls.
    @Entry var dashboardViewportHeight: CGFloat = 0
}

/// Keep enough room for both daily columns before docking the calendar beside them.
enum DashboardDateBrowser: Equatable {
    case unavailable, collapsed, sidebar, header

    static let sidebarWidth: CGFloat = 380
    static let monthWidth: CGFloat = 320

    var isExpanded: Bool { self == .sidebar || self == .header }

    init(size: CGSize, regularPad: Bool, dynamicType: DynamicTypeSize, showsWeek: Bool, collapsed: Bool) {
        guard regularPad, !dynamicType.isAccessibilitySize else {
            self = .unavailable
            return
        }
        let detailWidth = size.width - Self.sidebarWidth
        if size.height >= 600 && DailyCardMetrics(width: detailWidth, dynamicType: dynamicType).usesColumns {
            self = collapsed ? .collapsed : .sidebar
        } else if showsWeek, size.width >= 744, size.height >= 1000,
                  DailyCardMetrics(width: size.width, dynamicType: dynamicType).usesColumns {
            self = collapsed ? .collapsed : .header
        } else {
            self = .unavailable
        }
    }

    func contentWidth(in width: CGFloat) -> CGFloat {
        let available = width - (self == .sidebar ? Self.sidebarWidth : 0)
        let inset = min(12, max(0, (available - 880) / 12))
        return min(1140, max(0, available - 2 * inset))
    }
}

/// Daily dashboard with calendar, streak, and settings controls.
struct Pager: View {

    @State private var navigation: DayPager
    @State private var todayPageMode = TodayPageMode()
    
    @State private var browserCollapsed = false
    @State private var showCalendar: Bool = false
    @State private var showSettings: Bool = false
    @State private var currentMonth = Calendar.current.startOfDay(for: .now)
    @State private var calendarDays: [HealthInterface] = []

    @EnvironmentObject private var AppSettings: Settings

    @Environment(WeightHistory.self) private var weightHistory
    @Environment(Streak.self) private var streak
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var dynamicType
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.requestReview) private var requestReview
    
    @State private var SliderData = HSlider()
    @State private var manualRefresh = 0
    @State private var calendarRefresh = 0

    private let repository = HealthRepository.shared
    
    init(lb: Int, tb: Int) {
        navigation = DayPager(past: lb, future: tb)
    }

    var body: some View {
        Group {
            if AppSettings.showWelcome {
                Onboarding()
                    .environment(SliderData)
            } else {
                GeometryReader { geometry in
                    let browser = DashboardDateBrowser(
                        size: geometry.size,
                        regularPad: isRegularPad && AppSettings.calorieDataState != .incomplete,
                        dynamicType: dynamicType,
                        showsWeek: streak.showStreaksView,
                        collapsed: browserCollapsed
                    )
                    dashboard(browser: browser, width: browser.contentWidth(in: geometry.size.width))
                        .environment(\.dashboardViewportHeight, geometry.size.height)
                        .toolbar { toolbar(browser: browser) }
                        .onChange(of: browser, initial: true) { previous, current in
                            if current != .unavailable { showCalendar = false }
                            if current.isExpanded && (!previous.isExpanded || calendarDays.isEmpty) {
                                displayMonth(navigation.selectedDay)
                            }
                        }
                        .onChange(of: navigation.selectedDay) { _, day in
                            if browser.isExpanded { displayMonth(day) }
                            // Extend the range without animating inserted pages.
                            withTransaction(Transaction(animation: nil)) {
                                navigation.ensureSelectionBuffer()
                            }
                        }
                }
                .onChange(of: scenePhase) { _, newPhase in
                    if newPhase == .active {
                        navigation.rolloverIfNeeded()
                        repository.invalidateMeasurements()
                    } else if newPhase == .inactive {
                        WidgetCenter.shared.reloadAllTimelines()
                    }
                }
                .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in
                    navigation.rolloverIfNeeded()
                }
                .onChange(of: repository.revision) {
                    // Keep the visible day's model and refresh it with the new source revision.
                    weightHistory.reset()
                    streak.reset()
                    manualRefresh += 1
                    calendarRefresh += 1
                }
                .onChange(of: repository.measurementRevision) {
                    manualRefresh += 1
                    calendarRefresh += 1
                }
                .task(id: selectedRefreshKey) { await refreshSelectedDay() }
                .task(id: summaryRefreshKey) { await refreshSummary() }
                .task(id: HealthObservationKey(active: scenePhase == .active, source: repository.revision)) {
                    guard scenePhase == .active else { return }
                    await repository.observeMeasurementChanges()
                }
            }
        }
        // Keep navigation attached while onboarding replaces the dashboard.
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(AppSettings.showWelcome ? .hidden : .visible, for: .navigationBar)
        .navigationDestination(for: DashboardRoute.self) { route in
            switch route {
            case .sharing:
                SharingOverviewView(runtime: .shared) {
                    guard let day = navigation.page(for: .now),
                          let snapshot = CalorieCardSnapshotBuilder.buildForTodayDisplay(from: day, settings: AppSettings)
                    else { return nil }
                    return (snapshot, SharingStreakBuilder.summary(streak, settings: AppSettings))
                }
                .environment(\.dashboardContentWidth, 0)
            }
        }
        .navigationDestination(isPresented: $showSettings) { settingsDestination }
        .safeAreaPadding(.top, AppSettings.showWelcome ? 0 : 10)
    }

}

extension Pager {

    private var usesWideToolbar: Bool { horizontalSizeClass == .regular }
    private var isRegularPad: Bool { usesWideToolbar && UIDevice.current.userInterfaceIdiom == .pad }

    // SharingRuntime can only publish and accept invitations on iPhone.
    private var supportsSharing: Bool { UIDevice.current.userInterfaceIdiom == .phone }

    private func dashboard(browser: DashboardDateBrowser, width: CGFloat) -> some View {
        // Keep one detail scroll view and one set of stateful cards through every resize.
        HStack(spacing: 0) {
            if browser == .sidebar {
                ScrollView {
                    VStack(spacing: 18) {
                        browserCalendar
                        if streak.showStreaksView {
                            Divider().frame(width: DashboardDateBrowser.monthWidth)
                            browserWeek(width: DashboardDateBrowser.monthWidth + 16)
                        }
                    }
                    .padding(.vertical, 8)
                    .frame(maxWidth: .infinity)
                }
                .softTopScrollEdge()
                .frame(width: DashboardDateBrowser.sidebarWidth)
                .background(Color("TextColor").opacity(0.025))
                .overlay(alignment: .trailing) { Divider() }
            }

            ScrollView(showsIndicators: false) {
                dashboardContent(browser: browser, width: width)
                    .frame(width: width)
                    .environment(\.dashboardContentWidth, width)
                    .frame(maxWidth: .infinity)
            }
            .refreshable {
                // All cached days, including calendar cells, belong to this new read generation.
                repository.invalidateMeasurements()
                await refreshSelectedDay()
                await refreshSummary()
                SharingRuntime.shared.dashboardDidRefresh(settings: AppSettings)
            }
            .softTopScrollEdge()
            .scrollDisabled(AppSettings.calorieDataState == .incomplete)
        }
    }

    private func dashboardContent(browser: DashboardDateBrowser, width: CGFloat) -> some View {
        VStack(spacing: 0) {
            if AppSettings.calorieDataState != .incomplete {
                switch browser {
                case .sidebar:
                    selectedDateHeading
                        .padding(.horizontal, CardMetrics.horizontalInset + 4)
                        .padding(.vertical, 12)
                case .header:
                    let weekWidth = width - DashboardDateBrowser.monthWidth - 2 * CardMetrics.horizontalInset - 16
                    HStack(spacing: 24) {
                        browserCalendar
                        VStack(spacing: 24) {
                            selectedDateHeading.padding(.horizontal, 8)
                            browserWeek(width: weekWidth)
                        }
                    }
                    .padding(.leading, CardMetrics.horizontalInset)
                    .padding(.trailing, CardMetrics.horizontalInset - 8)
                    .padding(.bottom, 16)
                case .unavailable, .collapsed:
                    if showCalendar && !usesWideToolbar {
                        calendarPicker(.inline)
                    }
                    if streak.showStreaksView {
                        weekGraph
                            .frame(width: width)
                            .clipped()
                            .padding(.bottom, 14)
                    }
                }

                ForEach(AppSettings.dashboardWeightPosition.sections) { section in
                    switch section {
                        case .daily:
                            DayPageStrip(navigation: navigation) { _ in
                                Dashboard(todayPageMode: $todayPageMode)
                            }
                            .padding(.bottom, 20)
                            .frame(width: width)
                            .clipped()
                        case .weight:
                            VStack(spacing: 20) {
                                WeightCard()
                                if supportsSharing {
                                    NavigationLink(value: DashboardRoute.sharing) {
                                        Label("Sharing", systemImage: "person.2.fill")
                                    }
                                    .modifier(SharingActionAppearance())
                                    .padding(.top, 14)
                                    .accessibilityHint("Open shared calorie cards and requests")
                                }
                            }
                            .padding(.bottom, !supportsSharing || AppSettings.dashboardWeightPosition == .above ? 20 : 0)
                    }
                }
            } else {
                ContentUnavailableView {
                    Label("Calorie data incomplete", systemImage: "gear.badge.xmark")
                } description: {
                    Text("Set up calorie data and goals")
                } actions: {
                    Button("Settings") { showSettings = true }
                        .buttonStyle(.borderedProminent)
                }
                .padding(.top, 35)
            }
        }
    }

    private var selectedDateHeading: some View {
        SelectedDateToolbarLabel(navigation: navigation, controlsDisabled: false, showsFullDate: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var weekGraph: some View {
        WeekBalanceGraph(
            navigation: navigation,
            refreshRevision: manualRefresh + calendarRefresh,
            selectDay: { selectDay($0) }
        )
    }

    private func browserWeek(width: CGFloat) -> some View {
        weekGraph
            .frame(width: width)
            .clipped()
            .environment(\.dashboardContentWidth, width)
            .environment(\.isDashboardDateBrowser, true)
    }

    private var browserCalendar: some View {
        calendarPicker(.docked)
            .frame(width: DashboardDateBrowser.monthWidth)
            .environment(\.isDashboardDateBrowser, true)
    }

    /// Keep the month and its cells in sync without reloading on every day swipe.
    private func displayMonth(_ month: Date) {
        guard calendarDays.isEmpty || !month.isSameMonth(as: currentMonth) else { return }
        currentMonth = month
        calendarDays = navigation.calendarPages(for: month)
    }

    private var calendarMonth: Binding<Date> {
        Binding(get: { currentMonth }, set: displayMonth)
    }

    private enum CalendarPresentation { case inline, docked, popover }

    private func calendarPicker(_ presentation: CalendarPresentation) -> some View {
        CDatePicker(
            currentMonth: calendarMonth,
            days: calendarDays,
            navigation: navigation,
            sceneActive: scenePhase == .active,
            refreshRevision: calendarRefresh,
            presentedAsPopover: presentation == .popover,
            selectDay: { date in
                // Jump directly between dates when comparing days in the docked calendar.
                selectDay(date, animated: presentation != .docked)
                if presentation == .popover && !isRegularPad { showCalendar = false }
            }
        )
    }

    /// Selects a day, optionally animating the dashboard scroll.
    private func selectDay(_ date: Date, animated: Bool = true) {
        let day = Calendar.current.startOfDay(for: date)
        // prepare scroll targets without animating inserted pages
        withTransaction(Transaction(animation: nil)) {
            navigation.ensurePagesForSelection(day)
        }
        if animated && !reduceMotion {
            withAnimation(.smooth) { navigation.selectDay(day, animated: true) }
        } else {
            var transaction = Transaction(animation: nil)
            transaction.disablesAnimations = true
            withTransaction(transaction) { navigation.selectDay(day) }
        }
    }

    private var selectedRefreshKey: DayRefreshKey {
        DayRefreshKey(
            day: navigation.selectedDay,
            active: scenePhase == .active,
            source: AppSettings.dataSource.rawValue,
            unit: AppSettings.energyUnit.rawValue,
            activeGoal: AppSettings.customCalActive,
            passiveGoal: AppSettings.customCalPassive,
            revision: manualRefresh,
            healthRevision: repository.revision,
            marketingGoals: HealthDataMode.isMarketingDataEnabled
                ? [AppSettings.balanceGoal, AppSettings.proteinGoal, AppSettings.carbsGoal, AppSettings.fatsGoal] : []
        )
    }

    /// Prioritizes the visible day while shared loads survive rapid swipes.
    private func refreshSelectedDay() async {
        guard scenePhase == .active, let selectedPage else { return }
        await selectedPage.updateMetrics(animated: false)
        guard !Task.isCancelled else { return }
        if selectedPage.id == Calendar.current.startOfDay(for: .now) {
            WidgetCenter.shared.reloadAllTimelines()
        }
    }

    private var selectedPage: HealthInterface? { navigation.page(for: navigation.selectedDay) }

    private var summaryRefreshKey: SummaryRefreshKey {
        SummaryRefreshKey(
            today: navigation.weekPages.last?.id ?? Calendar.current.startOfDay(for: .now),
            active: scenePhase == .active,
            source: AppSettings.dataSource.rawValue,
            unit: AppSettings.energyUnit.rawValue,
            weightUnit: AppSettings.weightUnit.rawValue,
            weightGoal: AppSettings.weightGoal.rawValue,
            balanceGoal: AppSettings.balanceGoal,
            activeGoal: AppSettings.customCalActive,
            passiveGoal: AppSettings.customCalPassive,
            revision: manualRefresh,
            healthRevision: repository.revision
        )
    }

    /// Refreshes Today summary data when its inputs change, independent of historical swipes.
    private func refreshSummary() async {
        guard scenePhase == .active else { return }
        let weekPages = navigation.weekPages.filter { $0.id != navigation.selectedDay }
        // Marketing nutrients use the goals derived from the sample energy budget.
        // Resolve those goals before starting the week's snapshots.
        let marketing = repository.usesMarketingSamples
        if marketing { await AppSettings.updateShow() }
        guard !Task.isCancelled else { return }
        // Start independent summaries together so estimates cannot delay the visible cards.
        async let estimatesRefresh: Void = marketing ? () : AppSettings.updateShow()
        async let weightRefresh: Void = weightHistory.fetchData()
        async let streakRefresh: Void = streak.updateStreaks()
        await withTaskGroup(of: Void.self) { group in
            for page in weekPages {
                group.addTask {
                    guard !Task.isCancelled else { return }
                    await page.updateMetrics()
                }
            }
        }
        _ = await (estimatesRefresh, weightRefresh, streakRefresh)
    }

    private func toolbar(browser: DashboardDateBrowser) -> some ToolbarContent {
        let usesBrowser = browser != .unavailable
        let expanded = Binding(get: { !browserCollapsed }, set: { browserCollapsed = !$0 })
        return DashboardToolbar(
            navigation: navigation,
            todayPageMode: $todayPageMode,
            showCalendar: usesBrowser ? expanded : $showCalendar,
            showSettings: $showSettings,
            currentMonth: calendarMonth,
            usesBrowser: usesBrowser,
            prepareCalendar: { displayMonth(usesWideToolbar ? navigation.selectedDay : currentMonth) },
            isWide: usesWideToolbar,
            calendarContent: { calendarPicker(.popover) },
            controlsDisabled: AppSettings.showWelcome || AppSettings.calorieDataState == .incomplete,
            streakColor: AppSettings.weightGoal == .lose ? AppSettings.burnedColor : AppSettings.consumedColor,
            selectDay: { selectDay($0) }
        )
    }

    private var settingsDestination: some View {
        SettingsPage()
            .environmentObject(AppSettings)
            .environment(SliderData)
            .onDisappear {
                AppSettings.closedSettings += 1
                repository.invalidateMeasurements()
                Task {
                    #if !DEBUG
                    if AppSettings.isSettingsInputValid && AppSettings.closedSettings >= 1 {
                        try? await Task.sleep(for: .seconds(0.2))
                        requestReview()
                        AppSettings.closedSettings = 0
                    }
                    #endif
                }
            }
    }

}

/// Horizontal day targets that keep their calendar-day identity while browsing.
struct DayPageStrip<Content: View>: View {
    let navigation: DayPager
    var lastDay: Date? = nil
    @ViewBuilder let content: (HealthInterface) -> Content

    var body: some View {
        let pages = lastDay.map { end in Array(navigation.pages.prefix { $0.id <= end }) } ?? navigation.pages
        ScrollView(.horizontal) {
            LazyHStack(alignment: .top, spacing: 0) {
                ForEach(pages) { page in
                    content(page)
                        .containerRelativeFrame(.horizontal)
                        .environment(page)
                        .id(page.id)
                }
            }
            .scrollTargetLayout()
        }
        .scrollIndicators(.hidden)
        .calendarPaging(
            pages: pages,
            selection: navigation.selectedDay,
            animated: navigation.animatesDayScroll,
            onSelect: { navigation.selectDay($0) },
            onActivity: { scrolling in
                navigation.dayIsScrolling = scrolling
                navigation.ensureSelectionBuffer()
            }
        )
    }
}

extension View {

    @ViewBuilder
    /// Softens the top scroll edge on iOS 26 and later.
    func softTopScrollEdge() -> some View {
        if #available(iOS 26, *) {
            scrollEdgeEffectStyle(.soft, for: .top)
        } else {
            self
        }
    }

}

/// Scene activity and health source revision that control dashboard measurement observation.
private struct HealthObservationKey: Equatable {
    let active: Bool
    let source: String
}

/// Values that can change the selected day's HealthKit result.
private struct DayRefreshKey: Hashable {

    let day: Date
    let active: Bool
    let source: Int
    let unit: String
    let activeGoal: Int
    let passiveGoal: Int
    let revision: Int
    let healthRevision: String
    let marketingGoals: [Int]

}

/// Inputs for Today charts, streak, and weight summaries.
private struct SummaryRefreshKey: Hashable {

    let today: Date
    let active: Bool
    let source: Int
    let unit: String
    let weightUnit: String
    let weightGoal: Int
    let balanceGoal: Int
    let activeGoal: Int
    let passiveGoal: Int
    let revision: Int
    let healthRevision: String

}

#Preview { PreviewPager }
