import Foundation

/// Foreground reconciliation policy, independent of view lifetime and wall-clock timers.
struct SharingFreshness {
    static let visibleInterval: TimeInterval = 60

    // Six foreground checks per phase. Missed pushes should not cost a
    // full minute on each handshake step, or keep a quiet phone polling.
    static let setupDelays: [TimeInterval] = [4, 6, 8, 12, 20, 30]

    func shouldCheckSetup(at now: Date) -> Bool {
        if let retryNotBefore { return now >= retryNotBefore }
        return lastSuccess.map { now.timeIntervalSince($0) >= 3 } ?? true
    }

    static let timedEnergyInterval: TimeInterval = 15 * 60

    func nextTimedEnergyDelay(at now: Date, activeSince: Date) -> TimeInterval {
        let due = (lastSuccess ?? activeSince).addingTimeInterval(Self.timedEnergyInterval)
        return max(0, max(retryNotBefore ?? due, due).timeIntervalSince(now))
    }

    private(set) var lastSuccess: Date?
    private(set) var retryNotBefore: Date?
    private(set) var failures = 0
    private(set) var serverRetryNotBefore: Date?

    /// A new handoff or a manual check supersedes local backoff, but not CloudKit throttling.
    func canCheckInvitations(at now: Date) -> Bool {
        shouldRefresh(at: now, changed: true)
    }

    func shouldRefresh(at now: Date, changed: Bool = false) -> Bool {
        // A newly received change can invalidate a local failure on another peer.
        // A server deadline still applies to every source of refresh.
        if changed { return serverRetryNotBefore.map { now >= $0 } ?? true }
        if let retryNotBefore, now < retryNotBefore { return false }
        return lastSuccess.map { now.timeIntervalSince($0) >= Self.visibleInterval } ?? true
    }

    func nextRefreshDelay(at now: Date) -> TimeInterval {
        if let retryNotBefore { return max(1, retryNotBefore.timeIntervalSince(now)) }
        return max(1, (lastSuccess?.addingTimeInterval(Self.visibleInterval) ?? now).timeIntervalSince(now))
    }

    mutating func succeeded(at now: Date) {
        lastSuccess = now
        retryNotBefore = nil
        serverRetryNotBefore = nil
        failures = 0
    }

    mutating func failed(at now: Date, serverDelay: TimeInterval? = nil) {
        failures = min(failures + 1, 8)
        let backoff = min(300, 5 * pow(2, Double(failures - 1)))
        if let serverDelay {
            serverRetryNotBefore = max(serverRetryNotBefore ?? now, now.addingTimeInterval(serverDelay))
        }
        retryNotBefore = max(now.addingTimeInterval(backoff), serverRetryNotBefore ?? now)
    }
}
