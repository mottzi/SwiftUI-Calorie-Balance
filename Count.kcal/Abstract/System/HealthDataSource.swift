import HealthKit

/// Measurement queries and change notifications used by the health repository.
protocol HealthDataSource: Sendable {

    /// Returns measured totals by day in the requested unit.
    func dailySums(
        _ type: HKQuantityTypeIdentifier,
        from start: Date,
        to end: Date,
        unit: HKUnit
    ) async throws -> [Date: Double]

    /// Returns energy totals by date in the requested unit.
    func energySums(
        _ type: HKQuantityTypeIdentifier,
        from start: Date,
        to end: Date,
        unit: HKUnit
    ) async throws -> [Date: Double]

    /// Returns energy totals by interval for the calorie contour.
    func energyIntervals(
        _ type: HKQuantityTypeIdentifier,
        from start: Date,
        to end: Date,
        unit: HKUnit
    ) async throws -> [Date: Double]

    /// Returns dated weight averages for the requested period.
    func weights(from start: Date, to end: Date, unit: HKUnit) async throws -> [WeightChartData]

    /// Returns the latest weight and sample date before the upper bound.
    func latestWeight(before end: Date, unit: HKUnit) async throws -> (Double?, Date?)

    /// Earliest weight date the source permits the app to read.
    var earliestWeightSampleDate: Date? { get }

    /// Signals that the stored weight history can have new values.
    func weightChanges() -> AsyncStream<Void>

    /// Signals that cached energy, nutrient, or step totals need a fresh read.
    func measurementChanges() -> AsyncStream<Void>

    /// Returns whether the authorization request completed successfully.
    func requestPermission() async -> Bool

}

extension HealthDataSource {

    /// Sources without time records do not supply a contour.
    func energyIntervals(
        _ type: HKQuantityTypeIdentifier,
        from start: Date,
        to end: Date,
        unit: HKUnit
    ) async throws -> [Date: Double] { [:] }

    /// Uses daily totals for sources without a separate energy query.
    func energySums(
        _ type: HKQuantityTypeIdentifier,
        from start: Date,
        to end: Date,
        unit: HKUnit
    ) async throws -> [Date: Double] {
        try Task.checkCancellation()
        return try await dailySums(type, from: start, to: end, unit: unit)
    }

    // Sample fixtures have no platform retention limit or external updates.
    /// Sources without a retention limit supply no earliest date.
    var earliestWeightSampleDate: Date? { nil }

    /// Finishes without events for sources with fixed weight samples.
    func weightChanges() -> AsyncStream<Void> { AsyncStream { $0.finish() } }

    /// Finishes without events for sources with fixed measurements.
    func measurementChanges() -> AsyncStream<Void> { AsyncStream { $0.finish() } }

}
