import SwiftUI
import Observation

@MainActor
@Observable
/// Health metrics for one calendar day.
final class HealthInterface: Identifiable, Hashable {

    /// The fixed start of the day used by lists and equality.
    @ObservationIgnored nonisolated let id: Date

    /// The last complete health snapshot published for this day.
    private(set) var sample: HealthData

    @ObservationIgnored private let repository: HealthRepository
    @ObservationIgnored private let settings: Settings
    @ObservationIgnored private var requestID = 0
    @ObservationIgnored private var loadedKey: SnapshotKey?
    @ObservationIgnored private var pendingKey: SnapshotKey?
    @ObservationIgnored private var pendingLoad: Task<Void, Never>?

    /// Sets the day identity to local midnight and uses it for the initial sample.
    init(_ healthData: HealthData, repository: HealthRepository? = nil, settings: Settings? = nil) {
        let day = Calendar.current.startOfDay(for: healthData.date)
        id = day
        var initial = healthData
        initial.date = day
        sample = initial
        self.repository = repository ?? .shared
        self.settings = settings ?? .shared
    }

    /// Creates a day model with the shared repository and settings.
    convenience init(data: HealthData) { self.init(data) }

    /// Shares a day load across callers unless a forced refresh replaces the pending load.
    func updateMetrics(animated: Bool = true, force: Bool = false) async {

        guard !Task.isCancelled else { return }
        let key = snapshotKey
        if !force, pendingKey == key, let pendingLoad {
            await pendingLoad.value
            return
        }
        let lifetime: TimeInterval = isTodayPage ? 15 : 60
        if !force, loadedKey == key, let synced = sample.lastDataSync,
           Date.now.timeIntervalSince(synced) < lifetime { return }

        pendingLoad?.cancel()
        requestID += 1
        let currentRequest = requestID
        pendingKey = key
        // The day owns this finite load. A cancelled view task must not discard
        // measurements that another chart or the next swipe can still use.
        let load = Task { @MainActor in
            let updated = await repository.fetchDailySnapshot(for: id, settings: settings)
            guard currentRequest == requestID else { return }
            pendingLoad = nil
            pendingKey = nil
            guard !Task.isCancelled, snapshotKey == key else { return }

            loadedKey = updated.isUnavailable ? nil : key
            if animated, sample.lastDataSync != nil {
                withAnimation(.snappy) { sample = updated }
            } else {
                var transaction = Transaction(animation: nil)
                transaction.disablesAnimations = true
                withTransaction(transaction) { sample = updated }
            }
        }
        pendingLoad = load
        await load.value
    }

}

extension HealthInterface {

    /// An empty query result is loaded data; the initial zero snapshot is not.
    var hasLoadedSnapshot: Bool { sample.lastDataSync != nil && !sample.isUnavailable }

    /// The previous sample can stay visible during a measurement-only refresh.
    var hasDisplayableSnapshot: Bool { hasLoadedSnapshot && loadedKey?.policy == snapshotPolicy }

    /// Publication requires measurements calculated with the current units and source policy.
    var hasCurrentSnapshot: Bool { hasLoadedSnapshot && loadedKey == snapshotKey }

    /// Tells views whether this model is the current calendar day.
    var isTodayPage: Bool { id.isToday }

    /// Replaces the isolated onboarding snapshot without changing repository measurements.
    func randomizeDemoData() {

        pendingLoad?.cancel()
        pendingLoad = nil
        pendingKey = nil
        requestID += 1
        sample = .example(for: id, random: true)
    }

}

extension HealthInterface {

    /// Compares fixed calendar-day identities.
    nonisolated static func == (lhs: HealthInterface, rhs: HealthInterface) -> Bool { lhs.id == rhs.id }

    /// Hashes the same fixed day used by equality.
    nonisolated func hash(into hasher: inout Hasher) { hasher.combine(id) }

}

extension HealthInterface {

    private var snapshotKey: SnapshotKey {
        SnapshotKey(policy: snapshotPolicy, measurementRevision: repository.measurementRevision)
    }

    private var snapshotPolicy: SnapshotPolicy {
        SnapshotPolicy(
            revision: repository.revision,
            timeZoneIdentifier: Calendar.current.timeZone.identifier,
            source: settings.dataSource.rawValue,
            unit: settings.energyUnit.rawValue,
            active: settings.customCalActive,
            passive: settings.customCalPassive,
            marketingGoals: repository.usesMarketingSamples
                ? [settings.balanceGoal, settings.proteinGoal, settings.carbsGoal, settings.fatsGoal] : []
        )
    }

}

extension HealthInterface {

    /// Source policy and measurement revision for one day load.
    private struct SnapshotKey: Equatable {
        let policy: SnapshotPolicy
        let measurementRevision: Int
    }

    /// Source, calendar, units, and goals that determine whether a day can stay on screen.
    private struct SnapshotPolicy: Equatable {
        let revision: String

        /// Time zone used to calculate the loaded day.
        let timeZoneIdentifier: String
        let source: Int
        let unit: String
        let active: Int
        let passive: Int
        let marketingGoals: [Int]
    }

}
