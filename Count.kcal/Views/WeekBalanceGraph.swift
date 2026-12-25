import SwiftUI

/// Week paging and day selection share the dashboard's calendar navigation.
struct WeekBalanceGraph: View {

    @EnvironmentObject private var settings: Settings

    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.isDashboardDateBrowser) private var isDateBrowser
    @Environment(\.dashboardContentWidth) private var contentWidth

    let navigation: DayPager
    let refreshRevision: Int
    let selectDay: (Date) -> Void

    var body: some View {
        Group {
            if isDateBrowser {
                ScrollViewReader { proxy in
                    weekPager
                        .onGeometryChange(for: CGFloat.self) { geometry in
                            geometry.size.width
                        } action: { width in
                            guard width > 0 else { return }
                            alignWeek(using: proxy)
                        }
                        .onChange(of: navigation.selectedDay) { previous, day in
                            // Cross-week moves already animate through calendarPaging.
                            guard navigation.balanceWeekStart(for: previous) == navigation.balanceWeekStart(for: day)
                            else { return }
                            alignWeek(using: proxy)
                        }
                }
            } else {
                weekPager
            }
        }
        .task(id: refreshKey) { await refreshWeek() }
    }

    /// A restored point offset can represent a different week in a narrower column.
    /// Reanchor by ID after layout without changing the selection or restarting the fetch.
    private func alignWeek(using proxy: ScrollViewProxy) {
        guard !navigation.weekIsScrolling else { return }
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            proxy.scrollTo(navigation.balanceWeekStart(for: navigation.selectedDay), anchor: .center)
        }
    }

    private var weekPager: some View {
        ScrollView(.horizontal) {
            // Loaded weeks retain their identities; SwiftUI creates only nearby charts.
            LazyHStack(spacing: 0) {
                ForEach(navigation.balanceWeeks) { week in
                    WeekBalanceChart(
                        dataPoints: week.days,
                        selectedDay: navigation.selectedDay,
                        selectDay: selectDay
                    )
                    // Keep chart insets inside each page so the pager clips at the screen edge.
                    .padding(.horizontal, isDateBrowser ? WeekGraphMetrics.browserInset : WeekGraphMetrics.compactInset)
                    .containerRelativeFrame(.horizontal) { length, _ in
                        isDateBrowser && contentWidth > 0 ? contentWidth : length
                    }
                    .id(week.id)
                }
            }
            .scrollTargetLayout()
        }
        .scrollIndicators(.hidden)
        .calendarPaging(
            pages: navigation.balanceWeeks,
            selection: navigation.balanceWeekStart(for: navigation.selectedDay),
            animated: true,
            onSelect: { start in
                navigation.selectDay(navigation.day(inBalanceWeek: start), animated: true)
            },
            onActivity: { scrolling in
                navigation.weekIsScrolling = scrolling
                navigation.ensureSelectionBuffer()
            }
        )
        // Keep pager initialization stable; animate ancestor movement as one transform.
        .transaction { $0.animation = nil }
        .geometryGroup()
        .accessibilityScrollAction { edge in
            let offset = edge == .leading ? -7 : edge == .trailing ? 7 : 0
            guard offset != 0 else { return }
            let start = navigation.balanceWeekStart(for: navigation.selectedDay)
            guard let next = Calendar.current.date(byAdding: .day, value: offset, to: start) else { return }
            let day = navigation.day(inBalanceWeek: next)
            navigation.ensurePagesForSelection(day)
            navigation.selectDay(day, animated: true)
        }
    }

}

extension WeekBalanceGraph {

    private var refreshKey: WeekRefreshKey {
        WeekRefreshKey(
            start: navigation.balanceWeekStart(for: navigation.selectedDay),
            today: navigation.weekPages.last!.id,
            active: scenePhase == .active,
            source: settings.dataSource.rawValue,
            unit: settings.energyUnit.rawValue,
            activeGoal: settings.customCalActive,
            passiveGoal: settings.customCalPassive,
            marketingGoals: HealthDataMode.isMarketingDataEnabled
                ? [settings.balanceGoal, settings.proteinGoal, settings.carbsGoal, settings.fatsGoal] : [],
            revision: refreshRevision,
            bufferedWeeks: navigation.balanceWeeks.count
        )
    }

    private func refreshWeek() async {
        let key = refreshKey
        guard key.active else { return }

        let calendar = Calendar.current
        // Load all five buffered weeks, nearest first. Scrolling can change the
        // priority, but each day retains and completes its in-progress load.
        let weeks = navigation.balanceWeeks.filter {
            abs(calendar.dateComponents([.day], from: key.start, to: $0.id).day ?? 0) <= 14
        }.sorted {
            abs($0.id.timeIntervalSince(key.start)) < abs($1.id.timeIntervalSince(key.start))
        }
        for week in weeks {
            guard !Task.isCancelled else { return }
            // Pager owns the latest week's refresh and the selected dashboard day.
            guard week.id != navigation.weekPages.first?.id else { continue }
            let days = week.days.filter { $0.id != navigation.selectedDay }
            // Bound query fan-out instead of starting 7 x 8 HealthKit queries at once.
            for offset in stride(from: 0, to: days.count, by: 2) {
                guard !Task.isCancelled else { return }
                let batch = days[offset..<min(offset + 2, days.count)]
                await withTaskGroup(of: Void.self) { group in
                    for day in batch {
                        group.addTask {
                            guard !Task.isCancelled else { return }
                            await day.updateMetrics(animated: false)
                        }
                    }
                }
            }
            guard !Task.isCancelled else { return }
        }
    }

}

// Both calendar strips use the same native paging and selection policy.
extension View {
    @ViewBuilder
    /// Connects native scroll paging to calendar selection in both directions.
    func calendarPaging<Page: Identifiable>(
        pages: [Page],
        selection: Date,
        animated: Bool,
        onSelect: @escaping (Date) -> Void,
        onActivity: @escaping (Bool) -> Void
    ) -> some View where Page.ID == Date {
        if #available(iOS 18, *) {
            modifier(CalendarPaging(
                pages: pages,
                selection: selection,
                animated: animated,
                onSelect: onSelect,
                onActivity: onActivity
            ))
        } else {
            modifier(LegacyCalendarPaging(
                selection: selection,
                animated: animated,
                onSelect: onSelect,
                onActivity: onActivity
            ))
        }
    }

}

extension View {

    @ViewBuilder
    fileprivate func calendarScrollTargetBehavior(_ behavior: CalendarPagingBehavior) -> some View {
        if #available(iOS 18.4, *) {
            scrollTargetBehavior(behavior)
        } else {
            scrollTargetBehavior(.paging)
        }
    }

}

@available(iOS 18, *)
/// Reads horizontal movement during gestures. Only external requests drive the scroll view.
private struct CalendarPaging<Page: Identifiable>: ViewModifier where Page.ID == Date {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var destination: ScrollPosition
    @State private var phase: ScrollPhase = .idle
    @State private var gestureSelection: Date?
    @State private var redirected = false
    @State private var interruptedAnchor: CGFloat?
    @State private var travel: CGFloat = 0
    @State private var dragOrigin: CGFloat?

    let pages: [Page]
    let selection: Date
    let animated: Bool
    let onSelect: (Date) -> Void
    let onActivity: (Bool) -> Void

    init(
        pages: [Page],
        selection: Date,
        animated: Bool,
        onSelect: @escaping (Date) -> Void,
        onActivity: @escaping (Bool) -> Void
    ) {
        self.pages = pages
        self.selection = selection
        self.animated = animated
        self.onSelect = onSelect
        self.onActivity = onActivity
        _destination = State(initialValue: ScrollPosition(id: selection, anchor: .center))
    }

    // Prepending a week shifts the same date to a new horizontal offset.
    private struct Request: Equatable {
        let selection: Date
        let first: Date?
    }

    func body(content: Content) -> some View {
        ScrollViewReader { proxy in
            content
                .calendarScrollTargetBehavior(CalendarPagingBehavior(
                    travel: travel,
                    origin: dragOrigin,
                    isScrolling: phase == .interacting || phase == .decelerating,
                    interruptedAnchor: interruptedAnchor
                ))
                // Keep the destination one-way. Writing native drag updates back to the
                // last animated position can reset the offset in the middle of a swipe.
                .scrollPosition(.constant(destination), anchor: .center)
                .animation(animated && !reduceMotion ? .easeOut(duration: 0.26) : nil, value: destination)
                .onScrollGeometryChange(for: CalendarPageMotion.self) { geometry in
                    CalendarPageMotion(
                        offset: geometry.contentOffset.x,
                        width: geometry.containerSize.width,
                        origin: dragOrigin,
                        leadingInset: geometry.contentInsets.leading
                    )
                } action: { previous, current in
                    if travel != current.travel { travel = current.travel }
                    guard dragOrigin != nil, interruptedAnchor == nil,
                          phase == .interacting || phase == .decelerating,
                          let index = current.index, pages.indices.contains(index),
                          index != previous.index || current.aligned else { return }
                    selectPage(at: index)
                }
                .onChange(of: Request(selection: selection, first: pages.first?.id)) { previous, current in
                    // A swipe updates the other strip. Its own native deceleration must remain uninterrupted.
                    defer { gestureSelection = nil }
                    guard current.selection != gestureSelection || current.first != previous.first else { return }
                    // A tap takes precedence over any remaining momentum from a swipe.
                    dragOrigin = nil
                    interruptedAnchor = nil
                    travel = 0
                    redirected = phase == .animating && previous.selection != current.selection
                    if previous.selection == current.selection {
                        // Move the existing cards with their IDs as earlier weeks are inserted.
                        alignSelection(using: proxy)
                    } else {
                        destination.scrollTo(id: selection, anchor: .center)
                    }
                }
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { oldWidth, width in
                    // After a resize the last requested date can be several swipes out of date.
                    guard oldWidth > 0, width > 0 else { return }
                    alignSelection(using: proxy)
                }
                .onScrollPhaseChange { previous, current, context in
                    updatePhase(from: previous, to: current, geometry: context.geometry)
                }
        }
    }

    private func selectPage(at index: Int) {
        let id = pages[index].id
        guard id != selection else { return }
        gestureSelection = id
        onSelect(id)
    }

    private func updatePhase(from previous: ScrollPhase, to current: ScrollPhase, geometry: ScrollGeometry) {
        defer {
            if previous == .animating { redirected = false }
            phase = current
            onActivity(current != .idle)
        }
        let x = geometry.contentOffset.x
        let width = geometry.containerSize.width
        if current == .tracking || (current == .interacting && dragOrigin == nil) {
            dragOrigin = x
            travel = 0
        } else if current == .idle {
            dragOrigin = nil
            travel = 0
            if let anchor = interruptedAnchor {
                interruptedAnchor = nil
                let motion = CalendarPageMotion(offset: x, width: width, origin: nil, leadingInset: geometry.contentInsets.leading)
                if previous != .tracking, motion.aligned, abs(x - anchor) <= width + 0.5,
                   let index = motion.index, pages.indices.contains(index) {
                    selectPage(at: index)
                } else {
                    alignSelection()
                }
            }
        }

        guard previous == .animating, width > 0,
              let index = pages.firstIndex(where: { $0.id == selection }) else { return }
        let target = CGFloat(index) * width - geometry.contentInsets.leading
        guard abs(x - target) >= (current == .interacting ? width / 2 : 0.5) else { return }
        if current != .idle {
            // Leave content under the finger alone. Apply the new origin at release.
            interruptedAnchor = target
        } else if redirected && abs(x - (x / width).rounded() * width) < 0.5 {
            // A rapid second tap can leave the first animation running to its old end.
            destination.scrollTo(id: selection, anchor: .center)
        } else {
            // Some inputs send idle before the first drag event.
            dragOrigin = target
            alignSelection()
        }
    }

    private func alignSelection(using proxy: ScrollViewProxy? = nil) {
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            proxy?.scrollTo(selection, anchor: .center)
            destination.scrollTo(id: selection, anchor: .center)
        }
    }
}

/// iOS 17 uses SwiftUI's ID binding for native paging and selection.
private struct LegacyCalendarPaging: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var position: Date?
    @State private var programmaticTarget: Date?

    let selection: Date
    let animated: Bool
    let onSelect: (Date) -> Void
    let onActivity: (Bool) -> Void

    init(
        selection: Date,
        animated: Bool,
        onSelect: @escaping (Date) -> Void,
        onActivity: @escaping (Bool) -> Void
    ) {
        self.selection = selection
        self.animated = animated
        self.onSelect = onSelect
        self.onActivity = onActivity
        _position = State(initialValue: selection)
    }

    func body(content: Content) -> some View {
        content
            .scrollTargetBehavior(.paging)
            .scrollPosition(id: $position, anchor: .center)
            .animation(animated && !reduceMotion ? .smooth : nil, value: position)
            .onChange(of: position) { _, day in
                guard let day else { return }
                if let target = programmaticTarget {
                    if day == target { programmaticTarget = nil }
                } else if day != selection {
                    onSelect(day)
                }
            }
            .onChange(of: selection) { _, day in
                guard position != day else { return }
                programmaticTarget = day
                position = day
            }
    }
}

/// Adapts dashboard health data and preferences to the shared chart drawing.
struct WeekBalanceChart: View {
    @EnvironmentObject private var settings: Settings

    @Environment(Streak.self) private var streak

    let dataPoints: [HealthInterface]
    let selectedDay: Date
    let selectDay: (Date) -> Void

    var body: some View {
        let streakRange = streak.currentRange
        let calendar = Calendar.current
        WeekBalanceChartContent(
            dataPoints: dataPoints.map { point in
                let energy = point.isTodayPage ? point.sample.midnight : point.sample.now
                return .init(
                    id: point.id,
                    balance: point.hasLoadedSnapshot ? energy.balance : nil,
                    color: WeekBalanceChartContent.VBarBalanceGraph.barColor(
                        energy: energy,
                        isToday: point.id.isToday,
                        goalReached: energy.meetsGoal(settings.balanceGoal, isLoss: settings.weightGoal == .lose),
                        burned: settings.burnedColor,
                        consumed: settings.consumedColor
                    ),
                    isInCurrentStreak: streakRange?.contains(calendar.startOfDay(for: point.id)) ?? false
                )
            },
            selectedDay: selectedDay,
            goalBalance: settings.weightGoal == .lose ? settings.balanceGoal : -settings.balanceGoal,
            selectDay: selectDay
        )
    }
}

/// Scale the signed bars, not the one-point gap on each side of the baseline.
@MainActor
struct WeekGraphMetrics {
    static let compactInset = CardMetrics.horizontalInset + 4
    static let browserInset: CGFloat = 8
    static let compact = WeekGraphMetrics(height: 60, valueOffset: 14)

    let height: CGFloat
    let valueOffset: CGFloat

    static func browser(width: CGFloat) -> Self {
        typealias Bar = WeekBalanceChartContent.VBarBalanceGraph
        let phoneBar = Bar.barWidth((390 - 2 * compactInset) / 7, isWide: false)
        let browserBar = Bar.barWidth((width - 2 * browserInset) / 7, isWide: true)
        let scale = max(1, browserBar / phoneBar)
        let maximum = Bar.barHeight(graphHeight: compact.height, ratio: 1) * scale
        return Self(height: 2 * (maximum + Bar.baselineGap), valueOffset: min(20, compact.valueOffset * scale))
    }
}

/// Seven-day balance chart for the dashboard and received calorie cards, with optional day selection.
struct WeekBalanceChartContent: View {

    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @Environment(\.dashboardContentWidth) private var contentWidth
    @Environment(\.dashboardViewportHeight) private var viewportHeight
    @Environment(\.isDashboardDateBrowser) private var isDateBrowser
    @Environment(\.dynamicTypeSize) private var dynamicType

    // Received charts retain their compact dimensions regardless of their host.
    private var usesDateBrowser: Bool { selectDay != nil && isDateBrowser }
    private var isWide: Bool { usesDateBrowser || (selectDay != nil && contentWidth >= 560) }
    private var metrics: WeekGraphMetrics {
        if usesDateBrowser { return .browser(width: contentWidth) }
        guard isWide else { return .compact }
        let preferredHeight = min(112, contentWidth / 7)
        // Leave room for the offset value labels on either side of the baseline.
        let height = viewportHeight > 0 ? min(preferredHeight, max(80, viewportHeight * 0.105)) : preferredHeight
        return WeekGraphMetrics(height: height, valueOffset: 20)
    }

    let dataPoints: [Day]
    let selectedDay: Date
    var calendar = Calendar.current
    var goalBalance: Int? = nil
    var selectDay: ((Date) -> Void)? = nil

    var body: some View {
        let graphHeight = metrics.height
        let energyBalances = dataPoints.map(\.balance)
        let maxEnergy = energyBalances.compactMap { $0 }.map(abs).max() ?? 0
        HStack(spacing: 0) {
            ForEach(dataPoints, id: \.id) { point in
                dayColumn(point, maxEnergy: maxEnergy)
            }
        }
        .background {
            GeometryReader { geometry in
                // Keep the existing max-based scale. An out-of-range goal has
                // no visible reference rather than being clamped to a false value.
                if let goalBalance, goalBalance != 0, abs(goalBalance) <= maxEnergy {
                    let ratio = Double(abs(goalBalance)) / Double(maxEnergy)
                    let direction: CGFloat = goalBalance > 0 ? 1 : -1
                    let baseline = geometry.size.height - graphHeight / 2
                    let goalY = baseline - direction * (VBarBalanceGraph.barHeight(
                        graphHeight: graphHeight,
                        ratio: ratio
                    ) + VBarBalanceGraph.baselineGap)

                    Path { path in
                        path.move(to: CGPoint(x: 0, y: goalY))
                        path.addLine(to: CGPoint(x: geometry.size.width, y: goalY))
                    }
                    .stroke(
                        Color("TextColor").opacity(0.45),
                        style: StrokeStyle(lineWidth: 1.5, lineCap: .round, dash: [0.15, 6])
                    )
                    .mask {
                        // Remove the bar silhouettes from the line itself so
                        // translucent fills cannot let the dots show through.
                        Path { mask in
                            mask.addRect(CGRect(origin: .zero, size: geometry.size))
                            let columnWidth = geometry.size.width / CGFloat(dataPoints.count)
                            let barWidth = VBarBalanceGraph.barWidth(columnWidth, isWide: isWide)
                            for (index, point) in dataPoints.enumerated() {
                                guard let balance = point.balance else { continue }
                                let isDeficit = balance > 0
                                let height = VBarBalanceGraph.barHeight(
                                    graphHeight: graphHeight,
                                    ratio: Double(balance) / Double(maxEnergy)
                                )
                                let barRect = CGRect(
                                    x: CGFloat(layoutDirection == .leftToRight ? index : dataPoints.count - index - 1)
                                        * columnWidth + (columnWidth - barWidth) / 2,
                                    y: isDeficit ? baseline - height - VBarBalanceGraph.baselineGap
                                        : baseline + VBarBalanceGraph.baselineGap,
                                    width: barWidth,
                                    height: height
                                )
                                mask.addPath(VBarBalanceGraph.barShape(isDeficit: isDeficit).path(in: barRect))
                                // In narrow date columns the dotted goal can run through the value
                                // opposite a bar. Leave a gap only at the height of that label.
                                if usesDateBrowser && !dynamicType.isAccessibilitySize {
                                    let labelY = baseline + (isDeficit ? metrics.valueOffset : -metrics.valueOffset)
                                    mask.addRect(CGRect(
                                        x: barRect.midX - columnWidth / 2 + 2, y: labelY - 13,
                                        width: max(0, columnWidth - 4), height: 26
                                    ))
                                }
                            }
                        }
                        .fill(style: FillStyle(eoFill: true))
                    }
                }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .opacity(hasLoadedWeek ? 1 : 0)
        }
        // Data changes animate within the chart, independently of pager layout.
        .transaction(value: energyBalances) { transaction in
            // Initial loads explicitly disable animation; do not override their intent.
            if reduceMotion {
                transaction.animation = nil
            } else if !transaction.disablesAnimations {
                transaction.animation = .snappy
            }
        }
    }

}

extension WeekBalanceChartContent {

    @ViewBuilder
    private func dayColumn(_ point: Day, maxEnergy: Int) -> some View {
        if let selectDay {
            Button { selectDay(point.id) } label: { dayContent(point, maxEnergy: maxEnergy) }
                .buttonStyle(.plain)
                .hoverEffect(.highlight)
        } else {
            dayContent(point, maxEnergy: maxEnergy)
                .transition(.sharingContent())
                .transaction(value: point.isLoaded) { transaction in
                    if !point.isLoaded {
                        transaction.disablesAnimations = true
                        transaction.animation = nil
                    }
                }
        }
    }

    private func dayContent(_ point: Day, maxEnergy: Int) -> some View {
        VStack(spacing: isWide ? 10 : 6) {
            WeekDayLabel(
                date: point.id,
                calendar: calendar,
                isWide: isWide,
                isNarrowBrowser: usesDateBrowser && contentWidth < 400,
                isSelected: isDaySelected(point)
            )
            .padding(.horizontal, usesDateBrowser ? 2 : 0)
            .dynamicTypeSize(...DynamicTypeSize.xxLarge)

            VBarBalanceGraph(
                balance: point.balance ?? 0,
                maxEnergy: maxEnergy,
                color: point.color,
                valueOffset: metrics.valueOffset,
                isWide: isWide,
                usesDateBrowser: usesDateBrowser,
                isSelected: isDaySelected(point),
                isInCurrentStreak: point.isInCurrentStreak,
                showsValue: point.isLoaded
            )
            .frame(height: metrics.height)
            .opacity(point.isLoaded ? 1 : 0)
            .accessibilityHidden(!point.isLoaded)
            .overlay {
                if !point.isLoaded {
                    if selectDay == nil {
                        // Continue the shared axis through gaps without inventing a reading.
                        Rectangle().fill(Color("TextColor").opacity(0.7)).frame(height: 2)
                    } else {
                        Capsule().fill(.quaternary).frame(height: 2)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity)
        .contentShape(.rect)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(point.id.formatted(
            Date.FormatStyle(calendar: calendar, timeZone: calendar.timeZone).weekday(.wide).month().day()
        )))
        .accessibilityValue(point.balance.map { Text("\(abs($0))") }
                            ?? (selectDay == nil ? Text("No data") : Text("Loading calorie data")))
        .accessibilityAddTraits(isDaySelected(point) ? .isSelected : [])
    }

    private var hasLoadedWeek: Bool { dataPoints.allSatisfy(\.isLoaded) }

    private func isDaySelected(_ point: Day) -> Bool {
        (selectDay != nil || point.isLoaded) && calendar.isDate(point.id, inSameDayAs: selectedDay)
    }

}

/// Weekday and date label that distinguishes today from the selected day.
private struct WeekDayLabel: View {

    @Environment(\.colorScheme) private var colorScheme

    @ScaledMetric(relativeTo: .footnote) private var dateDiameter: CGFloat = 24

    let date: Date
    let calendar: Calendar
    let isWide: Bool
    let isNarrowBrowser: Bool
    let isSelected: Bool

    var body: some View {
        let isToday = calendar.isDateInToday(date)
        let todayFill = Color("SecondaryTextColor").opacity(colorScheme == .dark ? 0.28 : 0.15)
        let diameter = isNarrowBrowser ? min(34, dateDiameter * 1.25) : isWide ? dateDiameter * 1.25 : dateDiameter

        VStack(spacing: isWide ? 3 : 0) {
            Text(date.formatted(Date.FormatStyle(calendar: calendar, timeZone: calendar.timeZone).weekday(.abbreviated)))
                .textCase(.uppercase)
                .font(isNarrowBrowser ? .caption.weight(.medium) : isWide ? .footnote.weight(.medium) : .caption2.weight(.medium))
                .foregroundStyle(isSelected ? Color("TextColor") : Color("SecondaryTextColor"))

            Text(date.formatted(Date.FormatStyle(calendar: calendar, timeZone: calendar.timeZone).day()))
                .font(isWide ? .body.weight(.semibold) : .footnote.weight(.semibold))
                .foregroundStyle(isSelected ? Color("BackGroundColor") : Color("TextColor"))
                .frame(maxWidth: .infinity)
                .frame(height: diameter)
                .background {
                    Circle()
                        .fill(isSelected ? Color("TextColor") : todayFill)
                        .frame(maxWidth: diameter)
                        .opacity(isSelected || isToday ? 1 : 0)
                }
        }
        .lineLimit(1)
        .minimumScaleFactor(0.7)
        .animation(nil, value: isSelected)
    }

}

extension WeekBalanceChartContent {

    /// Daily balance bar with goal feedback for past days.
    struct VBarBalanceGraph: View {

        @Environment(\.dynamicTypeSize) private var dynamicType

        @Environment(\.colorScheme) private var scheme
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        /// Current or midnight balance for the selected day.
        let balance: Int
        let maxEnergy: Int
        let color: Color
        let valueOffset: CGFloat
        var isWide = false
        var usesDateBrowser = false
        var isSelected: Bool = false
        var isInCurrentStreak = false
        var showsValue = true

        var body: some View {
            GeometryReader { geo in
                ZStack {
                    Self.barShape(isDeficit: barChartRatio > 0)
                        .fill(color.brighten(0.1).gradient)
                        .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: color)
                        .frame(
                            width: Self.barWidth(geo.size.width, isWide: isWide),
                            height: barChartHeight(graphHeight: geo.size.height)
                        )
                        .overlay {
                            LinearGradient(
                                colors: [scheme == .dark ? .black : .white, color.brighten(0.1)],
                                startPoint: scheme == .dark ? .bottom : .top,
                                endPoint: scheme == .dark ? .top : .bottom
                            )
                                .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: color)
                                .opacity(scheme == .dark ? gradientOpacityDark : gradientOpacityLight)
                                .clipShape(Self.barShape(isDeficit: barChartRatio > 0))
                        }
                        .overlay {
                            if showsValue && barChartRatio != 0 && isInCurrentStreak {
                                DiagonalShine(delay: 0.65)
                                    .clipShape(Self.barShape(isDeficit: barChartRatio > 0))
                            }
                        }
                        .offset(
                            y: barChartRatio > 0
                                ? -barChartHeight(graphHeight: geo.size.height) / 2 - Self.baselineGap
                                : barChartHeight(graphHeight: geo.size.height) / 2 + Self.baselineGap
                        )

                    Rectangle()
                        .frame(width: geo.size.width, height: 2)
                        .foregroundStyle(Color("TextColor").opacity(0.7))
                }
                .frame(width: geo.size.width, height: geo.size.height)
                .overlay {
                    if showsValue && !dynamicType.isAccessibilitySize {
                        Text("\(abs(balance))")
                            .lineLimit(1)
                            .minimumScaleFactor(0.5)
                            .font(valueFont(columnWidth: geo.size.width))
                            .fontDesign(.rounded)
                            .fontWeight(isSelected ? .bold : .semibold)
                            .foregroundStyle(Color("TextColor"))
                            .padding(.horizontal, usesDateBrowser ? 2 : 0)
                            .offset(y: balance > 0 ? valueOffset : -valueOffset)
                    }
                }
            }
        }

        private func valueFont(columnWidth: CGFloat) -> Font {
            if usesDateBrowser && columnWidth < 50 && dynamicType >= .xLarge { return .caption }
            if usesDateBrowser && columnWidth < 60 { return .footnote }
            return isWide ? .subheadline : .caption
        }

    }

}

extension WeekBalanceChartContent.VBarBalanceGraph {

    /// Normalizes the signed balance against the largest magnitude in the week.
    var barChartRatio: Double {
        guard maxEnergy > 0 else { return 0 }
        return min(1, max(-1, Double(balance) / Double(maxEnergy)))
    }

    func barChartHeight(graphHeight: CGFloat) -> CGFloat {
        Self.barHeight(graphHeight: graphHeight, ratio: barChartRatio)
    }

}

extension WeekBalanceChartContent.VBarBalanceGraph {

    /// The goal-line mask must match the centered bar, even at its width limit.
    static func barWidth(_ columnWidth: CGFloat, isWide: Bool) -> CGFloat {
        isWide ? min(68, columnWidth * 0.75) : columnWidth * 0.75
    }

    /// Uses the same balance scale for chart bars and the goal line.
    static func barHeight(graphHeight: CGFloat, ratio: Double) -> CGFloat {
        // Reserve the gap so maximum bars stay inside the scroll view's bounds.
        max(0, graphHeight / 2 - baselineGap) * CGFloat(abs(ratio))
    }

    /// Rounds the end of the bar away from the baseline.
    static func barShape(isDeficit: Bool) -> UnevenRoundedRectangle {
        UnevenRoundedRectangle(
            cornerRadii: RectangleCornerRadii(
                topLeading: isDeficit ? 10 : 0,
                bottomLeading: isDeficit ? 0 : 10,
                bottomTrailing: isDeficit ? 0 : 10,
                topTrailing: isDeficit ? 10 : 0
            )
        )
    }

    /// Resolves the same bar appearance for local and received days.
    static func barColor(
        energy: EnergyBalance,
        isToday: Bool,
        goalReached: Bool,
        burned: Color,
        consumed: Color
    ) -> Color {
        if energy.consumed <= 0 && !isToday { return .secondary }
        let color = energy.balance > 0 ? burned : consumed
        return goalReached && !isToday ? color.brighten(0.3) : color
    }

    static let baselineGap: CGFloat = 1

}

extension WeekBalanceChartContent {

    /// Calendar-day balance, appearance, and streak state for one chart column.
    struct Day: Identifiable {
        let id: Date
        let balance: Int?
        let color: Color
        var isInCurrentStreak = false
        var isLoaded: Bool { balance != nil }
    }

}

/// Calendar and health inputs that trigger a refresh of the buffered balance weeks.
private struct WeekRefreshKey: Hashable {
    var start: Date
    let today: Date
    let active: Bool
    let source: Int
    let unit: String
    let activeGoal: Int
    let passiveGoal: Int
    let marketingGoals: [Int]
    let revision: Int
    let bufferedWeeks: Int
}

private let gradientOpacityLight: Double = 0.10
private let gradientOpacityDark: Double = 0.20

//#Preview
//{
//}

#Preview { PreviewPager }
