import SwiftUI
import Observation

@MainActor
@Observable
/// Consecutive completed goal days and their chart membership.
final class Streak {

    var showStreaksView = true
    private var result: Result?

    @ObservationIgnored private let repository: HealthRepository
    @ObservationIgnored private let settings: Settings
    private let endingOn: Date?
    @ObservationIgnored private var requestID = 0

    init(repository: HealthRepository? = nil, settings: Settings? = nil, endingOn: Date? = nil) {
        self.endingOn = endingOn
        self.repository = repository ?? .shared
        self.settings = settings ?? .shared
    }

    /// Recounts completed goal days from the last included day until the first break.
    func updateStreaks() async {

        guard !Task.isCancelled else { return }
        requestID += 1
        let currentRequest = requestID
        let key = inputKey
        let calendar = Calendar.current
        let lastDay = calendar.date(byAdding: .day, value: -1, to: key.endExclusive)!
        let history = try? await repository.fetchStreakEnergy(
            endingOn: lastDay,
            days: 200,
            source: key.source,
            energyUnit: key.energyUnit,
            customActive: key.customActive,
            customPassive: key.customPassive
        )
        // A cancelled refresh must leave the last completed count visible.
        guard !Task.isCancelled else { return }
        guard let days = history else {
            if currentRequest == requestID { result = nil }
            return
        }
        guard currentRequest == requestID, inputKey == key else { return }
        let count = days.prefix { qualifies($0, for: key) }.count
        result = Result(key: key, count: count)
    }

}

extension Streak {

    /// The count and membership are available only for their original measurements and goals.
    private var currentResult: Result? {
        guard let result, result.key == inputKey else { return nil }
        return result
    }

    var hasLoadedCount: Bool { currentResult != nil }

    /// Consecutive completed goal days ending yesterday or on the requested historical day.
    var streaks: Int { currentResult?.count ?? 0 }

    /// Range from the oldest counted day up to the next day boundary.
    var currentRange: Range<Date>? {
        guard let result = currentResult else { return nil }
        let calendar = Calendar.current
        let start = calendar.date(byAdding: .day, value: -result.count, to: result.key.endExclusive)!
        return start..<result.key.endExclusive
    }

    /// Includes only completed days that contribute to the count.
    func contains(_ date: Date) -> Bool {
        currentRange?.contains(Calendar.current.startOfDay(for: date)) ?? false
    }

    /// Discards the result and prevents a pending recount from publishing it again.
    func reset() {
        requestID += 1
        result = nil
    }

    /// Shows or hides the streak value.
    func toggleStreaksView() { withAnimation(.snappy) { showStreaksView.toggle() } }

}

extension Streak {

    private var inputKey: InputKey {
        let today = Calendar.current.startOfDay(for: .now)
        return InputKey(
            revision: repository.revision,
            endExclusive: endingOn.map { min(Calendar.current.startOfDay(for: $0).tomorrow, today) } ?? today,
            goal: settings.balanceGoal,
            isLoss: settings.weightGoal == .lose,
            source: settings.dataSource,
            energyUnit: settings.energyUnit,
            customActive: settings.customCalActive,
            customPassive: settings.customCalPassive
        )
    }

    private func qualifies(_ energy: EnergyBalance, for key: InputKey) -> Bool {
        energy.consumed > 0 && energy.meetsGoal(key.goal, isLoss: key.isLoss)
    }

}

extension Streak {

    /// Consecutive qualifying days and the inputs used to count them.
    private struct Result: Equatable {
        let key: InputKey
        let count: Int
    }

    /// Day, data source, and goal settings used to validate a completed count.
    private struct InputKey: Equatable {
        let revision: String
        let endExclusive: Date
        let goal: Int
        let isLoss: Bool
        let source: Settings.DataSources
        let energyUnit: Settings.EnergyUnit
        let customActive: Int
        let customPassive: Int
    }

}
