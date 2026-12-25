import SwiftUI

/// Composes the dashboard controls and their toolbar placement.
struct DashboardToolbar<CalendarContent: View>: ToolbarContent {

    let navigation: DayPager
    @Binding var todayPageMode: TodayPageMode
    @Binding var showCalendar: Bool
    @Binding var showSettings: Bool
    @Binding var currentMonth: Date
    let usesBrowser: Bool
    let prepareCalendar: () -> Void
    let isWide: Bool
    let calendarContent: () -> CalendarContent
    let controlsDisabled: Bool
    let streakColor: Color
    let selectDay: (Date) -> Void

    @Environment(\.dynamicTypeSize) private var dynamicType
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some ToolbarContent {
        if isWide {
            ToolbarItemGroup(placement: .topBarLeading) {
                Button("Previous day", systemImage: "chevron.backward") {
                    selectDay(navigation.selectedDay.yesterday)
                }
                .labelStyle(.iconOnly)
                .keyboardShortcut(.leftArrow, modifiers: .command)
                .disabled(controlsDisabled)

                Button("Next day", systemImage: "chevron.forward") {
                    selectDay(navigation.selectedDay.tomorrow)
                }
                .labelStyle(.iconOnly)
                .keyboardShortcut(.rightArrow, modifiers: .command)
                .disabled(controlsDisabled)
            }
            if #available(iOS 26, *) {
                ToolbarSpacer(.fixed, placement: .topBarLeading)
            }
        }

        ToolbarItem(placement: .topBarLeading) {
            TodayToolbarButton(
                navigation: navigation,
                todayPageMode: $todayPageMode,
                currentMonth: $currentMonth,
                controlsDisabled: controlsDisabled,
                selectDay: selectDay
            )
        }

        if !usesBrowser || !showCalendar {
            ToolbarItem(placement: .topBarLeading) {
                SelectedDateToolbarLabel(
                    navigation: navigation,
                    controlsDisabled: controlsDisabled
                )
            }
            .withoutGlassBackground()
            .keepVisibleWhenConstrained()
        }

        // During setup, keep the only usable action out of the system overflow menu.
        if controlsDisabled {
            ToolbarItem(placement: .topBarTrailing) {
                SettingsToolbarButton(showSettings: $showSettings)
            }
            .keepVisibleWhenConstrained()
        } else if #available(iOS 26, *) {
            ToolbarItemGroup(placement: .topBarTrailing) {
                StreakToolbarButton(color: streakColor, controlsDisabled: controlsDisabled)

                if dynamicType.isAccessibilitySize && !isWide {
                    DashboardToolbarActionsMenu(
                        showSettings: $showSettings,
                        toggleCalendar: toggleCalendar
                    )
                } else {
                    calendarButton
                    SettingsToolbarButton(showSettings: $showSettings)
                }
            }
            .sharedBackgroundVisibility(.visible)
            .yieldToDateWhenConstrained()
        } else {
            ToolbarItem(placement: .topBarTrailing) {
                StreakToolbarButton(color: streakColor, controlsDisabled: controlsDisabled)
            }

            ToolbarItem(placement: .topBarTrailing) {
                calendarButton
            }

            ToolbarItem(placement: .topBarTrailing) {
                SettingsToolbarButton(showSettings: $showSettings)
                    .padding(.trailing, 16)
            }
        }
    }

    private var calendarButton: some View {
        CalendarToolbarButton(
            showCalendar: showCalendar,
            controlsDisabled: controlsDisabled,
            toggleCalendar: toggleCalendar
        )
        .popover(isPresented: Binding(
            get: { isWide && !usesBrowser && showCalendar },
            set: { if isWide && !usesBrowser { showCalendar = $0 } }
        ), content: calendarContent)
    }

    private func toggleCalendar() {
        // Populate the grid before insertion so its first layout has every row.
        if !showCalendar { prepareCalendar() }
        withAnimation(reduceMotion ? nil : .snappy) {
            showCalendar.toggle()
        }
    }

}

extension ToolbarContent {

    @ToolbarContentBuilder
    func withoutGlassBackground() -> some ToolbarContent {
        if #available(iOS 26, *) {
            sharedBackgroundVisibility(.hidden)
        } else {
            self
        }
    }

    @ToolbarContentBuilder
    func keepVisibleWhenConstrained() -> some ToolbarContent {
        if #available(iOS 27, *) {
            visibilityPriority(.high)
        } else {
            self
        }
    }

    @ToolbarContentBuilder
    fileprivate func yieldToDateWhenConstrained() -> some ToolbarContent {
        if #available(iOS 27, *) {
            visibilityPriority(.low)
        } else {
            self
        }
    }

}
