import SwiftUI

extension EnvironmentValues {
    @Entry var isDashboardDateBrowser: Bool = false
}

/// Calendar that browses months without extending the dashboard's swipe range.
struct CDatePicker: View {

    @Environment(\.dynamicTypeSize) private var dynamicType
    @Environment(\.isDashboardDateBrowser) private var isDashboardDateBrowser
    @EnvironmentObject private var AppSettings: Settings

    @Binding var currentMonth: Date

    let days: [HealthInterface]

    let navigation: DayPager
    let sceneActive: Bool
    let refreshRevision: Int
    let presentedAsPopover: Bool
    let selectDay: (Date) -> Void

    private var isDocked: Bool { isDashboardDateBrowser && !presentedAsPopover }
    private var cellWidth: CGFloat { presentedAsPopover ? 50 : 44 }
    private let spacing: CGFloat = 2
    private var rowSpacing: CGFloat { spacing + 1 }
    private var gridWidth: CGFloat { cellWidth * 7 + spacing * 6 }

    /// Reserve six weeks so a month change never shifts the dashboard below the calendar.
    private var dockedBottomInset: CGFloat {
        let missingWeeks = max(0, 6 - days.count / 7)
        return CGFloat(missingWeeks) * (cellWidth + rowSpacing)
    }

    var body: some View {
        Group {
            if presentedAsPopover {
                // Keep all six weeks reachable even in a shallow window.
                ViewThatFits(in: .vertical) {
                    monthGrid.fixedSize(horizontal: false, vertical: true)
                    ScrollView { monthGrid }
                }
                .frame(width: gridWidth)
                .padding(.horizontal, 16)
                .padding(.top, 12)
            } else {
                monthGrid
            }
        }
        .foregroundStyle(Color("TextColor"))
        .fontDesign(.rounded)
        .geometryGroup()
        .onChange(of: navigation.selectedDay) { _, day in
            guard let first = days.first?.id, let last = days.last?.id else { return }
            if day < first || day > last {
                currentMonth = day
            }
        }
        .task(id: calendarRefreshKey) {
            let cells = navigation.calendarPages(for: currentMonth)
            guard sceneActive else { return }
            let sharedDays = Set(navigation.weekPages.map(\.id) + [navigation.selectedDay])
            let pending = cells.filter { !sharedDays.contains($0.id) }
            // limit concurrent requests for calendar days outside the visible summaries
            for start in stride(from: 0, to: pending.count, by: 4) {
                guard !Task.isCancelled else { return }
                await withTaskGroup(of: Void.self) { group in
                    for cell in pending[start..<min(start + 4, pending.count)] {
                        group.addTask {
                            guard !Task.isCancelled else { return }
                            await cell.updateMetrics()
                        }
                    }
                }
            }
        }

    }

    private var monthGrid: some View {
        let columns = Array(repeating: GridItem(.flexible(), spacing: spacing), count: 7)
        return VStack(spacing: 8) {
            HStack(spacing: 0) {
                monthTitle
                    .foregroundColor(Color("TextColor"))
                    .dynamicTypeSize(...DynamicTypeSize.xxLarge)
                    .accessibilityElement(children: .combine)
                    .accessibilityAddTraits(.isHeader)

                Spacer(minLength: 4)

                monthButton(-1, label: "Previous month", symbol: "chevron.backward")
                monthButton(1, label: "Next month", symbol: "chevron.forward")
            }
            .padding(.leading, 5)

            LazyVGrid(columns: columns, spacing: rowSpacing) {
                ForEach(0..<weekdays.count, id: \.self) { index in
                    Text(verbatim: weekdays[index])
                        .font(isDocked ? .footnote : .callout)
                        .fontWeight(.medium)
                        .fontDesign(.rounded)
                        .lineLimit(1)
                        .padding(.bottom, 6)
                        .foregroundStyle(Color(isDocked ? "SecondaryTextColor" : "TextColor"))
                        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
                }

                ForEach(Array(days.enumerated()), id: \.element.id) { index, day in
                    let selected = isDaySelected(day.id)
                    Button {
                        selectDay(day.id)
                    } label: {
                        CalendarDayLabel(
                            day: day,
                            isCurrentMonth: day.id.isSameMonth(as: currentMonth),
                            isDockedSelection: isDocked && selected
                        )
                        .offset(y: -1)
                        .frame(width: cellWidth, height: cellWidth)
                        .background {
                            if isDocked {
                                if selected {
                                    RoundedRectangle(cornerRadius: 13)
                                        .fill(Color("TextColor"))
                                } else if day.id.isToday {
                                    RoundedRectangle(cornerRadius: 13)
                                        .strokeBorder(Color("SecondaryTextColor"), lineWidth: 1.5)
                                }
                            } else {
                                dayBackground(day.id, index: index, count: days.count)
                            }
                        }
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .hoverEffect(.highlight)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .accessibilityLabel(Text(day.id, format: .dateTime.weekday(.wide).month(.wide).day()))
                }
            }
            .transaction { $0.animation = nil }
        }
        .frame(width: gridWidth)
        .padding(.bottom, isDocked ? dockedBottomInset : 20)
    }

    @ViewBuilder private var monthTitle: some View {
        if isDocked {
            Text(currentMonth, format: .dateTime.month(.wide).year())
                .font(.title3.weight(.semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        } else {
            HStack(alignment: .lastTextBaseline, spacing: 8) {
                Text(verbatim: "\(currentMonth.monthString)")
                    .fontWeight(.medium)

                Text(verbatim: "\(currentMonth.year)")
                    .font(.caption)
                    .fontWeight(.regular)
                    .foregroundColor(Color("SecondaryTextColor"))
            }
        }
    }

    private func monthButton(_ offset: Int, label: LocalizedStringKey, symbol: String) -> some View {
        Button {
            if let month = Calendar.current.date(byAdding: .month, value: offset, to: currentMonth) {
                currentMonth = month
            }
        } label: {
            Image(systemName: symbol)
                .font(.callout.weight(.semibold))
                .dynamicTypeSize(...DynamicTypeSize.xxLarge)
                .frame(width: 44, height: 44)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
        .accessibilityLabel(label)
    }

}

extension CDatePicker {

    func isDaySelected(_ d: Date) -> Bool {
        Calendar.current.startOfDay(for: d) == navigation.selectedDay
    }

    var weekdays: [String] {
        let calendar = Calendar.current
        guard dynamicType.isAccessibilitySize else { return calendar.shortWeekdaySymbolsLocalized }
        let symbols = calendar.veryShortWeekdaySymbols
        let start = calendar.firstWeekday - 1
        return Array(symbols[start...] + symbols[..<start])
    }

    func getDayCellBrightness(d: Date) -> BrightnessLevel {
        if d.isToday {
            return .primary
        }

        return .none
    }

    func getDayCellBackground(d: Date) -> Color {
        if Calendar.current.isDate(d, equalTo: currentMonth, toGranularity: .month) {
            return AppSettings.CardBackground
        }

        return Color.clear
    }

}

extension CDatePicker {

    private var calendarRefreshKey: CalendarRefreshKey {
        CalendarRefreshKey(
            month: currentMonth,
            active: sceneActive,
            source: AppSettings.dataSource.rawValue,
            unit: AppSettings.energyUnit.rawValue,
            activeGoal: AppSettings.customCalActive,
            passiveGoal: AppSettings.customCalPassive,
            revision: refreshRevision
        )
    }

    private func dayBackground(_ date: Date, index: Int, count: Int) -> some View {
        let selected = isDaySelected(date)
        return UnevenRoundedRectangle(
            topLeadingRadius: index == 0 ? 10 : 0,
            bottomLeadingRadius: index == count - 7 ? 10 : 0,
            bottomTrailingRadius: index == count - 1 ? 10 : 0,
            topTrailingRadius: index == 6 ? 10 : 0,
            style: .circular
        )
        .fill(getDayCellBackground(d: date))
        .stroke(Color("TextColor").opacity(selected ? 1 : 0), style: StrokeStyle(lineWidth: selected ? 2 : 0))
        .brightness(level: getDayCellBrightness(d: date))
        .transaction { $0.animation = nil }
    }

}

/// One date and its balance indicator.
private struct CalendarDayLabel: View {

    @EnvironmentObject private var settings: Settings

    @Environment(\.colorScheme) private var scheme

    let day: HealthInterface
    let isCurrentMonth: Bool
    let isDockedSelection: Bool

    var body: some View {
        VStack(spacing: 2) {
            Text(verbatim: "\(day.id.day)")
                .font(.callout)
                .foregroundStyle(Color(isDockedSelection ? "BackGroundColor" : "TextColor"))
                .opacity(isCurrentMonth || isDockedSelection ? 1 : 0.7)
                .fontWeight(isCurrentMonth || isDockedSelection ? .semibold : .medium)
                .dynamicTypeSize(...DynamicTypeSize.xxLarge)

            Circle()
                .fill(balanceColor.gradient)
                .frame(width: 7)
                .brightness(level: scheme == .dark ? .primary : .none)
        }
    }

}

extension CalendarDayLabel {

    private var balanceColor: Color {
        guard day.sample.consumed > 0 else {
            return settings.getGraphEmptyColor(scheme).brighten(-0.1)
        }
        if day.sample.balanceNow > 0 { return settings.burnedColor }
        if day.sample.balanceNow < 0 { return settings.consumedColor }
        return settings.getGraphEmptyColor(scheme).brighten(-0.1)
    }

}

/// Inputs that affect visible calendar dots.
private struct CalendarRefreshKey: Hashable {

    let month: Date
    let active: Bool
    let source: Int
    let unit: String
    let activeGoal: Int
    let passiveGoal: Int
    let revision: Int

}

#Preview {
    PreviewPager
}
