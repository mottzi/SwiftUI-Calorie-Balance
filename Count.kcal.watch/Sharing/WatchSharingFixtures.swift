#if DEBUG
import Foundation

/// Simulator sharing data for watch interface checks.
enum WatchSharingFixtures {
    @MainActor
    /// Loads sample people and cards into a dedicated watch sharing store.
    static func makeStore() -> WatchSharingStore {
        let defaults = UserDefaults(suiteName: "watch.sharing.qa")!
        defaults.removePersistentDomain(forName: "watch.sharing.qa")
        let store = WatchSharingStore(defaults: defaults)
        let args = ProcessInfo.processInfo.arguments
        if args.contains("--watch-sharing-unsynced") { return store }
        let now = Date.now.addingTimeInterval(-300)
        let calendar = Calendar.current
        let start = calendar.startOfDay(for: now)
        let end = calendar.date(byAdding: .day, value: 1, to: start)!

        func color(_ r: Double, _ g: Double, _ b: Double) -> CalorieCardSnapshot.AdaptiveColor {
            let rgba = CalorieCardSnapshot.RGBA(red: r, green: g, blue: b)
            return .init(light: rgba, dark: rgba)
        }
        let blue = color(0.42, 0.69, 1)
        let orange = color(1, 0.5, 0.23)
        let purple = color(0.72, 0.54, 1)
        var card = CalorieCardSnapshot(
            senderLocalDate: CalorieCardSnapshot.localDate(for: start, calendar: calendar),
            timeZoneIdentifier: calendar.timeZone.identifier,
            dayStart: start,
            dayEnd: end,
            capturedAt: now,
            now: .init(energy: .init(active: 700, resting: 1610, consumed: 2120), visibleGoalReached: false),
            midnight: .init(
                energy: .init(active: 700, resting: 1610, restingRemaining: 410, consumed: 2120),
                visibleGoalReached: true
            ),
            energyUnit: args.contains("--watch-sharing-large-values") ? .kJ : .kcal,
            appearance: .init(
                burned: purple,
                consumed: color(0.3, 0.85, 0.46),
                cardBackground: color(0.1, 0.1, 0.1),
                graphEmpty: color(0.25, 0.25, 0.25),
                nameColor: purple
            )
        )

        if args.contains("--watch-sharing-large-values") {
            card.now = .init(energy: .init(active: 3000, resting: 6800, consumed: 8071), visibleGoalReached: false)
            card.midnight = .init(
                energy: .init(active: 3000, resting: 6800, restingRemaining: 1700, consumed: 8071),
                visibleGoalReached: true
            )
        }

        let history = (1...6).map { offset -> CalorieCardSnapshot in
            let day = calendar.date(byAdding: .day, value: -offset, to: start)!
            return .init(
                senderLocalDate: CalorieCardSnapshot.localDate(for: day, calendar: calendar),
                timeZoneIdentifier: calendar.timeZone.identifier,
                dayStart: day,
                dayEnd: calendar.date(byAdding: .day, value: 1, to: day)!,
                capturedAt: now,
                now: .init(
                    energy: .init(active: 500, resting: 1800, consumed: 1740 + offset * 40),
                    visibleGoalReached: true
                ),
                midnight: nil,
                energyUnit: .kcal,
                appearance: card.appearance
            )
        }

        var people: [WatchSharingSnapshot.Person] = [
            .init(
                id: UUID(),
                name: "Ommtzi",
                revision: 3,
                scopes: [.today, .history, .goals],
                isReady: true,
                nameColor: purple,
                today: card,
                history: history,
                streak: .init(days: 8, color: purple),
                streakExpiresAt: end,
                senderTimeZone: calendar.timeZone.identifier,
                lastSharedAt: now
            )
        ]

        card.appearance.nameColor = orange
        card.appearance = .init(
            burned: blue,
            consumed: orange,
            cardBackground: card.appearance.cardBackground,
            graphEmpty: card.appearance.graphEmpty,
            nameColor: orange
        )
        card.now = .init(energy: .init(active: 500, resting: 1600, consumed: 2474), visibleGoalReached: true)
        let jonas = WatchSharingSnapshot.Person(
            id: UUID(),
            name: "Jonas",
            revision: 3,
            scopes: [.today, .goals],
            isReady: true,
            nameColor: orange,
            today: card,
            history: [],
            streak: .init(days: 22, color: orange),
            streakExpiresAt: end,
            senderTimeZone: calendar.timeZone.identifier,
            lastSharedAt: now
        )
        people.append(jonas)
        people.append(
            .init(
                id: UUID(),
                name: "Berken",
                revision: 3,
                scopes: [.today, .history],
                isReady: true,
                nameColor: blue,
                today: nil,
                history: history.map { $0.withoutGoalInformation() },
                streak: nil,
                streakExpiresAt: nil,
                senderTimeZone: calendar.timeZone.identifier,
                lastSharedAt: now.addingTimeInterval(-4 * 86400)
            )
        )
        people.append(
            .init(
                id: UUID(),
                name: "Maya",
                revision: 4,
                scopes: [],
                isReady: true,
                nameColor: purple,
                today: nil,
                history: [],
                streak: nil,
                streakExpiresAt: nil,
                senderTimeZone: nil,
                lastSharedAt: nil
            )
        )

        if args.contains("--watch-sharing-limited") {
            people[0].scopes = [.goals]
            people[0].today = nil
            people[0].history = []
            people[1].scopes = [.history]
            people[1].today = nil
            people[1].history = history.map { $0.withoutGoalInformation() }
            people[1].streak = nil
            people[2].isReady = false
            people[2].history = []
            people[2].lastSharedAt = nil
            people[3].isRemovingAccess = true
        }
        if args.contains("--watch-sharing-long-name") {
            people[0].name = "Alexandra Winterthur"
        }
        if args.contains("--watch-sharing-no-streak") {
            people[0].scopes = [.goals]
            people[0].today = nil
            people[0].history = []
            people[0].streak = nil
        }

        store.receive(
            .init(
                accountID: "watch-qa",
                people: args.contains("--watch-sharing-empty") ? [] : people,
                hidesGoalStatus: args.contains("--watch-sharing-hide-goals")
            )
        )
        if args.contains("--watch-sharing-pause-failed"), let person = store.snapshot?.people.first,
           let request = store.requestPause(for: person) {
            store.receive(WatchSharingPauseReply(requestID: request.id, result: .failed))
        }
        if args.contains("--watch-sharing-revoke-history") {
            // Allow time to open yesterday's card before the simulated phone update.
            Task {
                do {
                    try await Task.sleep(for: .seconds(10))
                } catch {
                    return
                }
                guard var snapshot = store.snapshot else { return }
                for index in snapshot.people.indices {
                    snapshot.people[index].scopes.remove(.history)
                    snapshot.people[index].history = []
                }
                store.receive(snapshot)
            }
        }
        return store
    }
}

extension WatchSharingFixtures {

    /// Enables sample sharing data if the simulator uses the watch QA launch argument.
    static var isActive: Bool {
        #if targetEnvironment(simulator)
        ProcessInfo.processInfo.arguments.contains("--watch-sharing-qa")
        #else
        false
        #endif
    }

}
#endif
