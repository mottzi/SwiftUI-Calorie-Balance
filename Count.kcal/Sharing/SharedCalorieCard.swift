import SwiftUI

/// Sender-calorie card using the local layout and no recipient calorie preferences.
struct SharedCalorieCard: View {

    /// Appearance used to resolve the sender's portable colors.
    @Environment(\.colorScheme) private var scheme

    var hidesGoalStatus = false

    /// Immutable values and appearance supplied by the sender.
    let snapshot: CalorieCardSnapshot

    /// Card mode selected by the recipient.
    let mode: GraphMode

    /// Whether values animate after a local mode selection.
    var animateNumericValues = false

    /// Shows sender values or an unavailable message for an unsupported snapshot.
    var body: some View {
        if snapshot.isSupported {
            let values = mode == .midnight ? snapshot.midnight ?? snapshot.now : snapshot.now
            CalorieCardContent(
                energy: values.energy,
                energyUnit: snapshot.energyUnit.rawValue,
                burnedColor: snapshot.appearance.burned.color(in: scheme),
                consumedColor: snapshot.appearance.consumed.color(in: scheme),
                graphEmptyColor: snapshot.appearance.graphEmpty.color(in: scheme),
                cardBackground: snapshot.appearance.cardBackground.color(in: scheme),
                visibleGoalReached: hidesGoalStatus ? nil : values.visibleGoalReached,
                labelBackground: snapshot.appearance.labelBackground?.color(in: scheme),
                animateNumericValues: animateNumericValues
            )
        } else {
            Text("Card unavailable")
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
                .padding()
        }
    }

}

/// Today's received card uses the dashboard's recessed mode-switching button.
struct SharedTodayCalorieCard: View {

    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var hidesGoalStatus = false

    @Binding var mode: GraphMode

    @State private var feedback = RecessedCardFeedback()

    let snapshot: CalorieCardSnapshot
    var toolbarActivations = 0

    var body: some View {
        Button {
            feedback.activate()
            mode = mode == .now ? .midnight : .now
        } label: {
            SharedCalorieCard(hidesGoalStatus: hidesGoalStatus, snapshot: snapshot, mode: mode, animateNumericValues: true)
                .animation(reduceMotion ? nil : .smooth(duration: CalorieGraphAnimation.defaultDuration), value: mode)
                .contentShape(.rect(cornerRadius: 10))
        }
        .buttonStyle(RecessedCardStyle(
            background: snapshot.appearance.cardBackground.color(in: scheme),
            feedback: feedback,
            pulse: toolbarActivations
        ))
        .accessibilityLabel("Calories")
        .accessibilityValue(accessibilityValue)
        .accessibilityHint(mode == .now ? "Show the midnight estimate" : "Show the current balance")
        .accessibilityInputLabels(["Calories", "Calorie balance"])
    }

}

extension SharedTodayCalorieCard {

    private var accessibilityValue: Text {
        let values = mode == .midnight ? snapshot.midnight ?? snapshot.now : snapshot.now
        let modeTitle: LocalizedStringKey = mode == .now ? "Now" : "Midnight"
        let balanceTitle: LocalizedStringKey = values.balance == 0 ? "Balance" : values.balance > 0 ? "Deficit" : "Surplus"
        return Text(
            "\(Text(modeTitle)). \(Text(balanceTitle)) \(abs(values.balance)) \(snapshot.energyUnit.rawValue). Burned \(values.burned) \(snapshot.energyUnit.rawValue). Eaten \(values.consumed) \(snapshot.energyUnit.rawValue)."
        )
    }

}

/// Sender-local dates and streak membership, limited to the permitted seven-day view.
struct SharedCalorieWeek {
    let calendar: Calendar
    let today: Date
    let days: [Day]

    /// Selects the latest matching capture per sender day and marks the streak up to yesterday.
    init(snapshots: [CalorieCardSnapshot], includeToday: Bool = true, now: Date = .now,
         senderTimeZone: TimeZone? = nil) {
        let snapshots = snapshots.filter { $0.isSupported && $0.capturedAt <= now }
        let latest = snapshots.max { $0.capturedAt < $1.capturedAt }
        var calendar = latest?.senderCalendar ?? Calendar(identifier: .gregorian)
        if let senderTimeZone { calendar.timeZone = senderTimeZone }
        let today = calendar.startOfDay(for: now)
        self.calendar = calendar
        self.today = today
        var days = (-SharingDateWindow.historyDayCount...0).compactMap { offset -> Day? in
            guard let date = calendar.date(byAdding: .day, value: offset, to: today) else { return nil }
            let label = CalorieCardSnapshot.localDate(for: date, calendar: calendar)
            let snapshot = snapshots.filter {
                $0.senderLocalDate == label
            }.max { $0.capturedAt < $1.capturedAt }
            return Day(id: date, snapshot: snapshot)
        }
        // Today never contributes to the completed-day streak. Missing or hidden results break it.
        for index in days.indices.dropLast().reversed() {
            guard let snapshot = days[index].snapshot,
                  snapshot.now.consumed > 0, snapshot.now.visibleGoalReached == true else { break }
            days[index].isInCurrentStreak = true
        }
        self.days = includeToday ? days : Array(days.dropLast())
    }

    /// Use the newest visible day's unit for the axis, even while a unit change is syncing.
    func balance(for day: Day) -> Int? {
        guard let snapshot = day.snapshot else { return nil }
        let values = day.id == today ? snapshot.midnight ?? snapshot.now : snapshot.now
        let unit = days.last { $0.snapshot != nil }?.snapshot?.energyUnit
        guard snapshot.energyUnit != unit else { return values.balance }
        let factor = snapshot.energyUnit == .kcal ? 4.184 : 1 / 4.184
        return Int((Double(values.balance) * factor).rounded())
    }

    /// A sender-local day with its optional card and completed-streak membership.
    struct Day: Identifiable {
        let id: Date
        let snapshot: CalorieCardSnapshot?
        var isInCurrentStreak = false
    }
}

/// The chart and cards use the same permitted dates. A real zero still counts as a day.
struct SharedCardDisplay {
    let today: CalorieCardSnapshot?
    let history: [CalorieCardSnapshot]
    let chart: SharedCalorieWeek?

    init(scopes: Set<SharingScope>, today: CalorieCardSnapshot?, history: [CalorieCardSnapshot],
         now: Date = .now, senderTimeZone: TimeZone? = nil) {
        let includesToday = scopes.contains(.today)
        self.today = includesToday ? today.flatMap {
            SharingDateWindow.permits($0, scope: .today, now: now, latestSenderTimeZone: senderTimeZone) ? $0 : nil
        } : nil
        guard scopes.contains(.history), !history.isEmpty else {
            chart = nil
            self.history = []
            return
        }

        let previous = history.filter {
            SharingDateWindow.permits($0, scope: .history, now: now, latestSenderTimeZone: senderTimeZone)
        }
        let week = SharedCalorieWeek(
            snapshots: previous + [self.today].compactMap { $0 }, includeToday: includesToday,
            now: now, senderTimeZone: senderTimeZone
        )
        let dates = week.days.dropLast(includesToday ? 1 : 0)
        self.history = dates.reversed().compactMap(\.snapshot)
        chart = self.history.isEmpty ? nil : week
    }
}

/// The dashboard chart drawing with sender values and no day-selection action.
struct SharedWeekBalanceChart: View {
    @Environment(\.colorScheme) private var scheme
    let week: SharedCalorieWeek

    var body: some View {
        WeekBalanceChartContent(
            dataPoints: week.days.map { day in
                guard let snapshot = day.snapshot else {
                    return .init(id: day.id, balance: nil, color: .clear)
                }
                let isToday = day.id == week.today
                let values = isToday ? snapshot.midnight ?? snapshot.now : snapshot.now
                let energy = values.energy
                return .init(
                    id: day.id,
                    balance: week.balance(for: day),
                    color: WeekBalanceChartContent.VBarBalanceGraph.barColor(
                        energy: energy,
                        isToday: isToday,
                        goalReached: values.visibleGoalReached == true,
                        burned: snapshot.appearance.burned.color(in: scheme),
                        consumed: snapshot.appearance.consumed.color(in: scheme)
                    ),
                    isInCurrentStreak: day.isInCurrentStreak
                )
            },
            selectedDay: week.today,
            calendar: week.calendar
        )
    }
}
