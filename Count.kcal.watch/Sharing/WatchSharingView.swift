import SwiftUI

/// Watch list of shared people with access to calorie cards and pause controls.
struct WatchSharingView: View {
    @Environment(WatchSharingStore.self) private var store
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            if let snapshot = store.snapshot, !snapshot.people.isEmpty {
                List(snapshot.people) { person in
                    NavigationLink {
                        WatchSharingPersonView(connectionID: person.id)
                    } label: {
                        WatchSharingRow(
                            person: person.current(at: context.date),
                            hidesGoalStatus: snapshot.hidesGoalStatus,
                            pauseRequested: store.pendingPauses.contains { $0.connectionID == person.id },
                            pauseFailed: store.failedPauses.contains(person.id)
                        )
                    }
                }
                .listStyle(.plain)
                .animation(reduceMotion ? nil : .smooth, value: snapshot.people)
            } else if store.snapshot == nil {
                ContentUnavailableView {
                    Label("Waiting for iPhone", systemImage: "iphone")
                } description: {
                    Text("Open Count.kcal on your iPhone to sync sharing.")
                }
            } else {
                ContentUnavailableView {
                    Label("No shared people", systemImage: "person.2")
                } description: {
                    Text("Invite people from Sharing on your iPhone.")
                }
            }
        }
        .navigationTitle("Sharing")
        .toolbarTitleDisplayMode(.large)
        .task { Connectivity.shared.requestSharingUpdate() }
    }
}

/// Sharing list row with a calorie summary, shared streak, or connection status.
private struct WatchSharingRow: View {
    @Environment(\.dynamicTypeSize) private var dynamicType
    @Environment(\.isLuminanceReduced) private var isLuminanceReduced
    let person: WatchSharingSnapshot.Person
    let hidesGoalStatus: Bool
    let pauseRequested: Bool
    let pauseFailed: Bool

    var body: some View {
        let streak = person.scopes == [.goals] && person.isReady && !pauseRequested ? person.streak : nil
        HStack(spacing: 8) {
            if !dynamicType.isAccessibilitySize {
                if pauseFailed {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.title3)
                        .foregroundStyle(.orange)
                        .frame(width: 28)
                        .accessibilityHidden(true)
                } else if let streak {
                    StreakFlameIcon(
                        color: streak.days > 0 ? streak.color.color(in: .dark) : .secondary,
                        isAnimating: streak.days > 0 && !isLuminanceReduced
                    )
                    .dynamicTypeSize(.large)
                    .frame(width: 28)
                } else if let snapshot = person.summary, !pauseRequested {
                    WatchSharingRing(snapshot: snapshot, hidesGoalStatus: hidesGoalStatus)
                } else {
                    Image(systemName: statusSymbol)
                        .font(.title3)
                        .foregroundStyle(.secondary)
                        .frame(width: 28)
                        .accessibilityHidden(true)
                }
            }
            VStack(alignment: .leading, spacing: 0) {
                Text(person.name)
                    .font(.headline)
                    .foregroundStyle(person.nameColor?.color(in: .dark) ?? .primary)
                    .lineLimit(dynamicType.isAccessibilitySize ? nil : 2)
                    .minimumScaleFactor(dynamicType.isAccessibilitySize ? 1 : 0.85)
                    .fixedSize(horizontal: false, vertical: true)
                if pauseRequested {
                    Text("Pause requested").font(.caption2)
                    Text("Waiting for iPhone").font(.caption2).foregroundStyle(.secondary)
                } else if pauseFailed {
                    Text("Pause failed").font(.caption2).foregroundStyle(.orange)
                    Text("Try again").font(.caption2).foregroundStyle(.secondary)
                } else if let streak {
                    Text("\(streak.days) day streak")
                        .font(.footnote)
                        .fixedSize(horizontal: false, vertical: true)
                } else if let snapshot = person.summary {
                    WatchSharingBalanceText(values: snapshot.now, unit: snapshot.energyUnit.rawValue)
                    if person.scopes.contains(.today) {
                        WatchSharingTimestamp(date: snapshot.capturedAt, isMissing: false)
                    } else {
                        Text(snapshot.dayTitle())
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                } else {
                    Text(person.status).font(.caption2).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if person.scopes.contains(.today), let date = person.lastSharedAt {
                        WatchSharingTimestamp(date: date, isMissing: true)
                    } else if person.scopes.isEmpty && person.isRemovingAccess {
                        Text("Waiting for iCloud").font(.caption2).foregroundStyle(.secondary)
                    } else {
                        Text(person.scopes.isEmpty ? "Resume on iPhone" : "Updates from iPhone")
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
        .accessibilityValue(goalAccessibility)
    }

}

extension WatchSharingRow {

    private var statusSymbol: String {
        if pauseRequested { return "iphone.and.arrow.forward" }
        if person.scopes.isEmpty { return "pause.circle" }
        if !person.isReady { return "arrow.triangle.2.circlepath" }
        if person.scopes.contains(.today) { return "clock" }
        if person.scopes.contains(.history) { return "calendar" }
        return "flame"
    }

    private var goalAccessibility: Text {
        guard !pauseRequested, !pauseFailed else { return Text("") }
        return person.summary?.now.goalAccessibility(hidesGoalStatus: hidesGoalStatus) ?? Text("")
    }

}

/// Shared calorie details for one person, with a message if the connection is unavailable.
struct WatchSharingPersonView: View {
    @Environment(WatchSharingStore.self) private var store
    let connectionID: UUID

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            if let person = store.snapshot?.people.first(where: { $0.id == connectionID })?.current(at: context.date) {
                Group {
                    if store.pendingPauses.contains(where: { $0.connectionID == connectionID }) {
                        WatchSharingPendingPause()
                    } else {
                        WatchSharingPersonContent(
                            person: person,
                            hidesGoalStatus: store.snapshot?.hidesGoalStatus ?? true,
                            pauseFailed: store.failedPauses.contains(connectionID)
                        )
                    }
                }
                .navigationTitle(person.name)
                .containerBackground((person.nameColor?.color(in: .dark) ?? .gray).opacity(0.18).gradient, for: .navigation)
            } else {
                ContentUnavailableView("Sharing ended", systemImage: "person.2.slash")
            }
        }
        .toolbarTitleDisplayMode(.inline)
    }
}

/// Shared calorie cards, streak if available, and pause controls for one person.
private struct WatchSharingPersonContent: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isLuminanceReduced) private var isLuminanceReduced

    @State private var mode = GraphMode.now

    let person: WatchSharingSnapshot.Person
    let hidesGoalStatus: Bool
    let pauseFailed: Bool

    var body: some View {
        List {
            if pauseFailed { pauseControl }

            if showsCardOrStatus || (person.streak?.days ?? 0) > 0 {
                VStack(spacing: 16) {
                    if person.scopes == [.goals] {
                        if let streak = person.streak {
                            WatchSharingStreakDetail(streak: streak)
                        } else {
                            Text(person.status)
                                .font(.headline)
                                .lineLimit(nil)
                                .fixedSize(horizontal: false, vertical: true)
                                .multilineTextAlignment(.center)
                                .padding(.vertical)
                        }
                    } else {
                        calorieContent
                    }
                }
                .frame(maxWidth: .infinity)
                .scenePadding(.horizontal)
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
            }

            if !person.history.isEmpty {
                WatchSharingHistory(
                    connectionID: person.id,
                    snapshots: person.history,
                    hidesGoalStatus: hidesGoalStatus
                )
            }

            if !pauseFailed { pauseControl }
        }
        .listStyle(.plain)
        .toolbar {
            if person.today?.midnight != nil {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(action: toggleMode) {
                        Label(
                            mode == .now ? "Show midnight estimate" : "Show current balance",
                            systemImage: mode == .now ? "sun.min.fill" : "moon.stars.fill"
                        )
                        .labelStyle(.iconOnly)
                        .foregroundStyle(.white.opacity(0.9))
                        .contentTransition(.symbolEffect(.replace))
                    }
                }
            }
        }
        .sensoryFeedback(.selection, trigger: mode)
    }

}

extension WatchSharingPersonContent {

    private var pauseControl: some View {
        WatchSharingPauseControl(person: person)
            .frame(maxWidth: .infinity)
            .listRowBackground(Color.clear)
    }

    /// A missing Today card matters only if Today was shared or there's no history to show.
    private var showsCardOrStatus: Bool {
        person.scopes.contains(.today) || person.history.isEmpty
    }

    @ViewBuilder
    private var calorieContent: some View {
        if let today = person.today {
            WatchSharingDayCard(
                snapshot: today,
                mode: mode,
                hidesGoalStatus: hidesGoalStatus,
                toggleMode: today.midnight == nil ? nil : toggleMode
            )
        } else if showsCardOrStatus {
            WatchSharingEmptyPerson(person: person)
        }
        if let streak = person.streak, streak.days > 0 {
            HStack(spacing: 5) {
                StreakFlameIcon(
                    color: streak.color.color(in: .dark),
                    isAnimating: !isLuminanceReduced
                )
                Text(streak.days, format: .number)
                    .font(.callout.weight(.medium))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(.quaternary, in: .capsule)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text("\(streak.days) day streak"))
        }
    }

    private func toggleMode() {
        withAnimation(reduceMotion ? nil : .bouncy(duration: 0.6)) {
            mode = mode == .now ? .midnight : .now
        }
    }

}

/// The streak is the entire shared reading when neither calorie scope is enabled.
private struct WatchSharingStreakDetail: View {
    @Environment(\.isLuminanceReduced) private var isLuminanceReduced
    let streak: CalorieCardSnapshot.StreakSummary

    var body: some View {
        VStack(spacing: 0) {
            StreakFlameIcon(
                color: streak.days > 0 ? streak.color.color(in: .dark) : .secondary,
                isAnimating: streak.days > 0 && !isLuminanceReduced,
                height: 61
            )
            Text("\(streak.days) days")
                .font(.system(.title2, design: .rounded, weight: .semibold))
                .minimumScaleFactor(0.8)
                .padding(.top, 4)
            Text("Current streak")
                .font(.system(.caption, design: .rounded))
                .foregroundStyle(.secondary)
        }
        .multilineTextAlignment(.center)
        .padding(.top, 14)
        .padding(.bottom, 24)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("\(streak.days) day streak"))
    }
}

/// Sharing status and the available last update time if today's card is missing.
private struct WatchSharingEmptyPerson: View {
    let person: WatchSharingSnapshot.Person

    var body: some View {
        VStack(spacing: 4) {
            if person.scopes.isEmpty {
                Image(systemName: "pause.circle")
                    .font(.title2).foregroundStyle(.secondary).accessibilityHidden(true)
            } else if !person.isReady {
                ProgressView().controlSize(.small).accessibilityHidden(true)
            } else {
                Image(systemName: person.scopes.contains(.today) ? "clock" : "calendar")
                    .font(.title3).foregroundStyle(.secondary).accessibilityHidden(true)
            }
            Text(person.status).font(.headline)
            if person.scopes.contains(.today), let date = person.lastSharedAt {
                Text("Last shared \(Text(date, format: .relative(presentation: .named)))")
                    .font(.caption2).foregroundStyle(.secondary)
            }
        }
        .lineLimit(nil)
        .fixedSize(horizontal: false, vertical: true)
        .multilineTextAlignment(.center)
        .padding(.vertical, 4)
    }
}

/// Shared calorie reading with its capture time and an optional midnight estimate.
private struct WatchSharingDayCard: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isLuminanceReduced) private var isLuminanceReduced
    @Environment(\.dynamicTypeSize) private var dynamicType
    let snapshot: CalorieCardSnapshot
    let mode: GraphMode
    let hidesGoalStatus: Bool
    var toggleMode: (() -> Void)? = nil

    var body: some View {
        VStack(spacing: 16) {
            if dynamicType.isAccessibilitySize {
                WatchSharingLargeBalance(
                    values: values,
                    unit: snapshot.energyUnit.rawValue,
                    hidesGoalStatus: hidesGoalStatus
                )
                WatchSharingEnergyTotal(
                    title: "Burned",
                    symbol: "bolt.fill",
                    value: values.burned,
                    color: snapshot.appearance.burned.color(in: .dark)
                )
                WatchSharingEnergyTotal(
                    title: "Eaten",
                    symbol: "fork.knife",
                    value: values.consumed,
                    color: snapshot.appearance.consumed.color(in: .dark)
                )
            } else {
                GeometryReader { _ in
                    WatchCalorieDashboard(
                        burned: values.burned,
                        consumed: values.consumed,
                        burnedColor: snapshot.appearance.burned.color(in: .dark),
                        consumedColor: snapshot.appearance.consumed.color(in: .dark),
                        unit: snapshot.energyUnit.rawValue,
                        totalsOffset: -2
                    ) {
                        if let toggleMode {
                            Button(action: toggleMode) {
                                dashboardBalance
                            }
                            .buttonStyle(.plain)
                            .accessibilityHint(mode == .now ? "Show midnight estimate" : "Show current balance")
                        } else {
                            dashboardBalance
                        }
                    }
                }
                .aspectRatio(1.15, contentMode: .fit)
                .padding(.top, 24)
                .padding(.bottom, 10)
            }

            VStack(spacing: 2) {
                if mode == .midnight && snapshot.midnight != nil {
                    Text("Midnight estimate")
                        .font(.footnote.weight(.medium))
                }
                let age = Text(snapshot.capturedAt, format: .relative(presentation: .named, unitsStyle: .abbreviated))
                Text("Updated \(age)")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
        }
        .animation(reduceMotion || isLuminanceReduced ? nil : .smooth, value: values)
    }
}

extension WatchSharingDayCard {

    private var values: CalorieCardSnapshot.ModeValues {
        mode == .midnight ? snapshot.midnight ?? snapshot.now : snapshot.now
    }

    /// Use the dashboard label while retaining the shared unit and permitted goal status for VoiceOver.
    private var dashboardBalance: some View {
        WatchCalorieDashboardRing(
            energy: values.energy,
            palette: .init(
                burned: snapshot.appearance.burned.color(in: .dark),
                consumed: snapshot.appearance.consumed.color(in: .dark),
                empty: snapshot.appearance.graphEmpty.color(in: .dark)
            )
        )
        .overlay {
            CircleBalanceGraphOverlay(balance: values.balance)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 32)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("\(abs(values.balance)) \(snapshot.energyUnit.rawValue) \(Text(values.balanceTitle))"))
        .accessibilityValue(values.goalAccessibility(hidesGoalStatus: hidesGoalStatus))
    }

}

/// Shared balance and goal status in a text layout for accessibility sizes.
private struct WatchSharingLargeBalance: View {
    let values: CalorieCardSnapshot.ModeValues
    let unit: String
    let hidesGoalStatus: Bool

    var body: some View {
        VStack(spacing: 4) {
            Text(abs(values.balance), format: .number)
                .font(.system(.title, design: .rounded, weight: .semibold))
                .lineLimit(1).minimumScaleFactor(0.8)
            Text("\(unit) \(Text(values.balanceTitle))")
                .font(.body).foregroundStyle(.secondary)
            if !hidesGoalStatus, !values.energy.isEmpty, let reached = values.visibleGoalReached {
                Label(reached ? "Goal reached" : "Goal not reached", systemImage: reached ? "checkmark" : "xmark")
                    .font(.caption2).foregroundStyle(.secondary)
            }
        }
        .multilineTextAlignment(.center)
        .padding(.vertical, 8)
        .accessibilityElement(children: .combine)
    }
}

/// One labeled energy total for the accessibility text layout.
private struct WatchSharingEnergyTotal: View {
    let title: LocalizedStringResource
    let symbol: String
    let value: Int
    let color: Color

    var body: some View {
        VStack(spacing: 2) {
            Label { Text(value, format: .number).monospacedDigit() } icon: {
                Image(systemName: symbol).foregroundStyle(color)
            }
            .font(.callout.weight(.medium))
            .lineLimit(1).minimumScaleFactor(0.8)
            Text(title).font(.caption2).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }
}

/// Available shared readings from the previous six days, each with a link to its card.
private struct WatchSharingHistory: View {
    let connectionID: UUID
    let snapshots: [CalorieCardSnapshot]
    let hidesGoalStatus: Bool

    var body: some View {
        Section("Previous 6 Days") {
            ForEach(snapshots) { snapshot in
                NavigationLink {
                    WatchSharingHistoryDay(connectionID: connectionID, day: snapshot.senderLocalDate)
                } label: {
                    WatchSharingHistoryRow(snapshot: snapshot, hidesGoalStatus: hidesGoalStatus)
                }
            }
        }
    }
}

/// Recheck the selected day when the phone updates access or the sender's day changes.
private struct WatchSharingHistoryDay: View {
    @Environment(WatchSharingStore.self) private var store
    @Environment(\.locale) private var locale
    let connectionID: UUID
    let day: String

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            if let data = store.snapshot,
               let person = data.people.first(where: { $0.id == connectionID })?.current(at: context.date) {
                if let snapshot = person.history.first(where: { $0.senderLocalDate == day }) {
                    ScrollView {
                        WatchSharingDayCard(snapshot: snapshot, mode: .now, hidesGoalStatus: data.hidesGoalStatus)
                            .scenePadding(.horizontal)
                    }
                    .navigationTitle(historyTitle(for: snapshot, personName: person.name))
                } else if person.scopes.isEmpty {
                    ContentUnavailableView("Sharing paused", systemImage: "pause.circle")
                        .navigationTitle(person.name)
                } else {
                    ContentUnavailableView("Card unavailable", systemImage: "calendar")
                        .navigationTitle(person.name)
                }
            } else {
                ContentUnavailableView("Sharing ended", systemImage: "person.2.slash")
            }
        }
        .toolbarTitleDisplayMode(.inline)
    }

    /// Keep both the sender and date in the inline title without moving the dashboard.
    private func historyTitle(for snapshot: CalorieCardSnapshot, personName: String) -> Text {
        let calendar = snapshot.senderCalendar
        let format = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
            .month(.twoDigits).day(.twoDigits)
        let day = snapshot.dayStart.formatted(format)
        return Text(verbatim: "\(day) · \(personName)")
    }
}

/// Day and balance preview with the goal result for VoiceOver if visible.
private struct WatchSharingHistoryRow: View {
    @Environment(\.dynamicTypeSize) private var dynamicType
    let snapshot: CalorieCardSnapshot
    let hidesGoalStatus: Bool

    var body: some View {
        HStack(spacing: 8) {
            if !dynamicType.isAccessibilitySize {
                WatchSharingRing(snapshot: snapshot, hidesGoalStatus: hidesGoalStatus)
            }
            VStack(alignment: .leading, spacing: 0) {
                Text(snapshot.dayTitle())
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(dynamicType.isAccessibilitySize ? nil : 1)
                    .minimumScaleFactor(dynamicType.isAccessibilitySize ? 1 : 0.8)
                WatchSharingBalanceText(values: snapshot.now, unit: snapshot.energyUnit.rawValue)
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
        .accessibilityValue(snapshot.now.goalAccessibility(hidesGoalStatus: hidesGoalStatus))
    }
}

/// Keep a queued pause visible until the phone confirms or rejects it.
private struct WatchSharingPendingPause: View {
    var body: some View {
        ScrollView {
            VStack(spacing: 8) {
                Image(systemName: "iphone.and.arrow.forward")
                    .font(.title2).foregroundStyle(.secondary).accessibilityHidden(true)
                Text("Pause requested").font(.headline)
                Text("Sharing will pause when your iPhone connects. You can leave this screen.")
                    .font(.caption2).foregroundStyle(.secondary)
            }
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .scenePadding(.horizontal)
            .padding(.vertical, 4)
        }
    }
}

/// Pause confirmation, retry and resumption guidance.
private struct WatchSharingPauseControl: View {
    @Environment(WatchSharingStore.self) private var store

    @State private var confirmsPause = false
    let person: WatchSharingSnapshot.Person

    var body: some View {
        VStack(spacing: 8) {
            if person.isRemovingAccess && person.scopes.isEmpty {
                // The paused heading is already visible above this explanation.
                Text("iCloud access removal is pending. Your iPhone will retry automatically.")
                    .font(.caption2).foregroundStyle(.secondary)
            } else if person.canPause {
                if store.failedPauses.contains(person.id) {
                    Text("Could not pause. Open Sharing on your iPhone or try again.")
                        .font(.caption2).foregroundStyle(.orange)
                }
                Button {
                    confirmsPause = true
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "pause.fill").accessibilityHidden(true)
                        Text("Pause sharing")
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .font(.footnote.weight(.medium))
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
            } else {
                Text("Resume sharing on your iPhone.")
                    .font(.caption2).foregroundStyle(.secondary)
            }
        }
        .multilineTextAlignment(.center)
        .confirmationDialog("Pause sharing with \(person.name)?", isPresented: $confirmsPause, titleVisibility: .visible) {
            Button("Pause sharing", role: .destructive) {
                store.requestPause(for: person)
            }
            Button("Cancel", role: .cancel) { }
        } message: {
            Text("Pauses both ways when iPhone connects. Resume on iPhone.")
        }
    }
}

/// Compact calorie rings for the people and history lists.
private struct WatchSharingRing: View {
    let snapshot: CalorieCardSnapshot?
    let hidesGoalStatus: Bool

    var body: some View {
        let size: CGFloat = 28
        let values = snapshot?.now
        let configuration = configuration(for: size)
        CalorieCircleGraph(
            energy: values?.energy ?? EnergyBalance(active: 0, resting: 0, consumed: 0),
            configuration: configuration,
            palette: .init(
                burned: snapshot?.appearance.burned.color(in: .dark) ?? .clear,
                consumed: snapshot?.appearance.consumed.color(in: .dark) ?? .clear,
                empty: snapshot?.appearance.graphEmpty.color(in: .dark) ?? Color(white: 0.28)
            )
        )
        .frame(width: size, height: size)
        .overlay {
            if !hidesGoalStatus, let values, !values.energy.isEmpty, let reached = values.visibleGoalReached {
                let outerRadius = (size - configuration.fitted(to: size).lineWidth) / 2
                Image(systemName: reached ? "checkmark" : "xmark")
                    .font(.system(size: 6, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .offset(y: outerRadius - 2)
            }
        }
        .offset(y: 2)
        .accessibilityHidden(true)
    }

    private func configuration(for size: CGFloat) -> CalorieCircleConfiguration {
        var configuration = GraphContext.circle.configuration(for: size, cutout: 0.2)
        configuration.segmentGap = configuration.ringSpacing
        return configuration
    }
}

/// Keep the value and unit together, with the direction underneath if space is tight.
private struct WatchSharingBalanceText: View {
    @Environment(\.dynamicTypeSize) private var dynamicType
    let values: CalorieCardSnapshot.ModeValues
    let unit: String

    var body: some View {
        let amount = Text("\(Text(abs(values.balance), format: .number)) \(unit)")
        let direction = Text(values.balanceTitle).foregroundStyle(.secondary)

        ViewThatFits(in: .horizontal) {
            HStack(spacing: 3) {
                amount
                direction
            }
            VStack(alignment: .leading, spacing: 0) {
                amount
                direction
            }
        }
        .font(.footnote.monospacedDigit())
        .lineLimit(nil)
        .minimumScaleFactor(dynamicType.isAccessibilitySize ? 1 : 0.8)
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// Relative time for a shared card or the last update if today's card is missing.
private struct WatchSharingTimestamp: View {
    let date: Date
    let isMissing: Bool

    var body: some View {
        Text(date, format: .relative(presentation: .named, unitsStyle: .abbreviated))
            .font(.caption2)
            .foregroundStyle(isMissing ? Color.red : .secondary)
            .lineLimit(1)
    }
}

extension CalorieCardSnapshot.ModeValues {

    fileprivate var balanceTitle: LocalizedStringResource {
        balance == 0 ? "Balance" : balance > 0 ? "Deficit" : "Surplus"
    }

    fileprivate func goalAccessibility(hidesGoalStatus: Bool) -> Text {
        guard !hidesGoalStatus, !energy.isEmpty, let reached = visibleGoalReached else { return Text("") }
        return reached ? Text("Goal reached") : Text("Goal not reached")
    }

}

extension WatchSharingSnapshot.Person {

    fileprivate var status: LocalizedStringResource {
        if scopes.isEmpty { return "Sharing paused" }
        if !isReady { return "Connecting" }
        if scopes.contains(.today) { return "No update today" }
        if scopes.contains(.history) { return "No recent cards" }
        return "Goal status & streak"
    }

}
