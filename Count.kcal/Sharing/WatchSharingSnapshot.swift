import Foundation

/// A companion-device projection of already permitted data. The iPhone owns consent.
struct WatchSharingSnapshot: Codable, Equatable, Sendable {
    var accountID: String?
    var people: [Person] = []
    var hidesGoalStatus = false

    /// Cached sharing state for one connection, including its cards and consent revision.
    struct Person: Codable, Equatable, Sendable, Identifiable {
        let id: UUID
        var name: String
        var revision: Int
        var scopes: Set<SharingScope>
        var isReady: Bool
        var nameColor: CalorieCardSnapshot.AdaptiveColor?
        var today: CalorieCardSnapshot?
        var history: [CalorieCardSnapshot]
        var streak: CalorieCardSnapshot.StreakSummary?
        var streakExpiresAt: Date?
        var senderTimeZone: String?
        var lastSharedAt: Date?
        var isRemovingAccess = false

        func previousUpdateDays(at date: Date) -> Int? {
            guard isReady, scopes.contains(.today), today == nil, let lastSharedAt else { return nil }
            return SharingDateWindow.previousDayCount(since: lastSharedAt, now: date, timeZone: senderTimeZone)
        }

        /// A disconnected watch must expire dates without waiting for another phone update.
        func current(at date: Date) -> Self {
            var result = self
            let zone = senderTimeZone.flatMap(TimeZone.init(identifier:))
            if !scopes.contains(.today) || today.map({
                !SharingDateWindow.permits($0, scope: .today, now: date, latestSenderTimeZone: zone)
            }) == true { result.today = nil }
            result.history = scopes.contains(.history) ? history.filter {
                SharingDateWindow.permits($0, scope: .history, now: date, latestSenderTimeZone: zone)
            } : []
            if !scopes.contains(.goals) {
                result.today = result.today?.withoutGoalInformation()
                result.history = result.history.map { $0.withoutGoalInformation() }
            }
            if !scopes.contains(.goals) || streakExpiresAt.map({ date >= $0 }) != false {
                result.streak = nil
            }
            return result
        }

        /// Whether any sharing scope remains active for the watch to pause.
        var canPause: Bool { !scopes.isEmpty }

        /// The Today card takes priority if that scope is shared, even if the card is missing.
        var summary: CalorieCardSnapshot? {
            scopes.contains(.today) ? today : history.first
        }
    }
}

/// The revision prevents an old, delayed pause from undoing a later consent decision.
struct WatchSharingPauseRequest: Codable, Equatable, Sendable, Identifiable {
    var id = UUID()
    let accountID: String
    let connectionID: UUID
    let revision: Int
}

/// The iPhone's response to a watch pause request.
struct WatchSharingPauseReply: Codable, Equatable, Sendable {
    let requestID: UUID
    let result: Result

    /// Outcome of checking or saving a watch pause on iPhone.
    enum Result: String, Codable, Sendable {
        case saved
        case changed
        case failed
    }
}
