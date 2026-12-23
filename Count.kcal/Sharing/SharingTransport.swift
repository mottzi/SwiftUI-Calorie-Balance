import Foundation
import CloudKit

/// An access-related lookup failure requires fresh verification. Offline transport
/// failures alone retain the usual cached/offline behavior.
enum SharingAccess {
    static func isAbsent(_ error: Error) -> Bool {
        guard let error = error as? CKError else { return false }
        return [.unknownItem, .zoneNotFound, .userDeletedZone].contains(error.code)
    }

    static func confirmsRemoval(status: CKShare.ParticipantAcceptanceStatus, currentParticipant: String?,
                                accountID: String, root: CKRecord.ID?, expectedRoot: CKRecord.ID) -> Bool {
        status == .removed && root == expectedRoot
            && (currentParticipant == accountID || currentParticipant == CKCurrentUserDefaultName)
    }

    static func isUncertain(_ error: Error) -> Bool {
        if let error = error as? CKError {
            switch error.code {
            case .unknownItem, .zoneNotFound, .userDeletedZone, .permissionFailure: return true
            case .partialFailure: return error.partialErrorsByItemID?.values.contains(where: isUncertain) == true
            default: return false
            }
        }
        switch error as? SharingError {
        case .wrongAccount, .invalidConnection, .staleGeneration: return true
        default: return false
        }
    }
}

struct SharingDiscovery {
    var withdrawnInvitations: Set<UUID> = []
    var connections: [SharingConnection] = []
    var retired: Set<SharingGrantKey> = []
    var unverified: Set<UUID> = []
}

struct SharingSnapshotRead {
    let connection: SharingConnection
    var revoked: Set<SharingScope> = []
    var snapshots: [SharedSnapshotEnvelope] = []
    var unverified: Set<SharingScope> = []
}

@MainActor
/// Service-verified identity and owner-controlled consent contract.
/// Consent writes use compare-and-swap revisions; duplicate mutation IDs return their original result.
/// The contract does not allow old grants to be recreated.
protocol SharingTransport {

    /// Reports the service account state and its verified identity.
    func accountStatus() async throws -> SharingAccountStatus

    /// Loads the connections visible to the supplied account.
    func discover(for account: SharingIdentity) async throws -> SharingDiscovery

    /// Commits one consent event under the supplied account's authority.
    func commit(_ mutation: SharingConsentMutation, as account: SharingIdentity) async throws -> SharingConnection

    /// Records this account's readiness for a granted scope generation.
    func provision(_ request: SharingProvisionRequest) async throws -> SharingProvisionReceipt

    /// Removes access described by one durable revocation operation.
    func revoke(_ operation: SharingRevocation) async throws

    /// Returns this device's current publisher lease, if it has one.
    func publisherLease(account: SharingIdentity, deviceID: UUID) async throws -> SharingPublisherLease?

    /// Claims publisher authority for this device and returns its new lease.
    func claimPublisher(account: SharingIdentity, deviceID: UUID,
                        policy: SharingPublisherClaim) async throws -> SharingPublisherLease

    /// Saves one peer’s Today or History cards with their authorized goal overlays atomically.
    func publish(_ batch: [SharedSnapshotEnvelope]) async throws

    /// Returns freshly verified consent with the snapshots the account may read.
    func fetchSnapshots(
        connection: SharingConnection,
        as account: SharingIdentity
    ) async throws -> SharingSnapshotRead

    /// Removes expired outgoing payloads, with no assumption of a server TTL.
    /// The adapter must fence every deletion against this exact publisher lease.
    func cleanup(account: SharingIdentity, lease: SharingPublisherLease, now: Date) async throws

}

/// A recipient's cached copy is scoped by the peer's zone as well as the consent version.
struct SharingRetiredDownload: Codable, Hashable, Sendable {
    let peerID: String
    let grant: SharingGrantKey
}

@MainActor
protocol SharingDownloadCache: AnyObject {
    func retireDownloads(_ retired: Set<SharingRetiredDownload>, accountID: String) throws
}

/// Only the owner of a native setup share can withdraw an unbound invitation.
@MainActor
protocol SharingInvitationTransport: AnyObject {
    var invitationAccountID: String? { get }
    var pendingInvitations: [SharingPendingInvitation] { get }
    func restoreInvitations(from state: SharingLocalState, accountID: String)
    func withdrawInvitation(id: UUID, account: SharingIdentity) async throws
}

/// Authority required to select the iPhone that sends card updates.
enum SharingPublisherClaim: Equatable {

    /// Select this device only if no other device owns publication.
    case ifUnclaimed

    /// Replace an existing publisher after the user confirms the change.
    case replaceExisting

}

extension SharingTransport {
    func fetchConnections(for account: SharingIdentity) async throws -> [SharingConnection] {
        try await discover(for: account).connections
    }

    func publish(_ envelope: SharedSnapshotEnvelope) async throws {
        try await publish([envelope])
    }
}

extension SharedSnapshotEnvelope {
    func hasCurrentGrant(in connection: SharingConnection) -> Bool {
        connection.id == connectionID && connection.isReady(scope)
            && hasValidPublicationPayload && hasPermittedGoalDate(in: connection)
            && connection.grants.contains { $0.scope == scope && $0.generation == consentGeneration }
    }

    /// Only compare against the server's current records. A calorie card and its goal
    /// result must keep matching capture IDs and timestamps, even for a goal-only edit.
    static func changes(
        in batch: [Self], existing: [String: Self]
    ) -> [Self] {
        let days = Dictionary(grouping: batch) { $0.snapshot.senderLocalDate }
        return days.values.flatMap { day -> [Self] in
            let previous = day.compactMap { existing[$0.id] }
            guard let capture = day.first?.snapshot else { return [] }
            if previous.contains(where: { $0.snapshot.capturedAt > capture.capturedAt }) { return [] }
            guard previous.count == day.count, let old = previous.first?.snapshot else { return day }
            // Today's capture time is visible freshness information. Older days can
            // reuse an intact pair when only the read time and capture ID changed.
            let historical = day.contains { $0.scope == .history }
            for var card in day {
                if historical {
                    card.snapshot = card.snapshot.withCapture(of: old)
                }
                if existing[card.id] != card { return day }
            }
            return []
        }
    }
}

private extension CalorieCardSnapshot {
    func withCapture(of previous: Self) -> Self {
        var copy = Self(
            id: previous.id, schemaVersion: schemaVersion, senderLocalDate: senderLocalDate,
            timeZoneIdentifier: timeZoneIdentifier, dayStart: dayStart, dayEnd: dayEnd,
            capturedAt: previous.capturedAt, now: now, midnight: midnight,
            energyUnit: energyUnit, appearance: appearance
        )
        copy.streak = streak
        copy.goalResult = goalResult
        return copy
    }
}
