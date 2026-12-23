import CloudKit
import Foundation
import OSLog
import UIKit

@MainActor
/// CloudKit-backed transport that uses CloudKit account identity and owner-controlled writes.
/// Setup records carry discovery URLs; each owner's read-only control hierarchy supplies consent.
final class CloudKitSharingTransport: SharingTransport, SharingInvitationTransport, SharingDownloadCache {

    /// Name used in the local account identity and owner-controlled records.
    private let displayName: (String) -> String

    /// Invitations still waiting for recipient acceptance or inviter setup.
    private(set) var pendingInvitations: [SharingPendingInvitation] = []

    var invitationAccountID: String? { currentIdentity?.id }
    private var withdrawals: Set<UUID> = []
    private var restoredInvitations = false
    private var lastLinkCheck: [UUID: Date] = [:]
    private var bindingPeers: [String: UUID] = [:]
    private var establishedIDs: Set<UUID> = []

    func restoreInvitations(from state: SharingLocalState, accountID: String) {
        guard accountID == currentIdentity?.id else { return }
        withdrawals = state.invitationWithdrawals
        establishedIDs.formUnion(state.connections.filter(\.hasAcceptedSharing).map(\.id))
        guard !restoredInvitations else { return }
        restoredInvitations = true
        for invitation in state.pendingInvitations { remember(invitation) }
    }

    func recheckLinks() { lastLinkCheck.removeAll() }

    private func remember(_ invitation: SharingPendingInvitation) {
        pendingInvitations.record(invitation)
    }

    private func forget(_ id: UUID) {
        pendingInvitations.removeAll { $0.id == id }
        lastLinkCheck[id] = nil
    }

    /// Optional CloudKit container supplied by a caller.
    private let injectedContainer: CKContainer?

    /// CloudKit container used by this transport.
    private lazy var container = injectedContainer ?? CKContainer(identifier: Self.containerIdentifier)

    /// Private zone that stores sharing setup, control, and publication records.
    private let zoneID = CKRecordZone.ID(zoneName: "CalorieSharing", ownerName: CKCurrentUserDefaultName)

    /// JSON encoder for encrypted CloudKit payload fields.
    private let encoder = JSONEncoder()

    /// JSON decoder for encrypted CloudKit payload fields.
    private let decoder = JSONDecoder()

    /// Account identity whose records are cached in this transport.
    private var currentIdentity: SharingIdentity?

    private var privateReader: SharingCloudReader?
    private var sharedReader: SharingCloudReader?
    private var readerAccountID: String?
    private var cacheCleanupPending = false

    func prioritize(connectionID: UUID?) {
        sharedReader?.prioritizedZoneIDs = connectionID.flatMap { directories[$0]?.setupID.zoneID }.map { [$0] } ?? []
    }

    private func resetReaders() {
        privateReader?.invalidate()
        sharedReader?.invalidate()
        privateReader = nil
        sharedReader = nil
        readerAccountID = nil
    }

    /// Private and accepted shared setup records cached by connection ID.
    private var directories: [UUID: Directory] = [:]

    /// Resolved connection state cached by connection ID.
    private var connections: [UUID: SharingConnection] = [:]
    // Snapshot or publication work can observe a removal before coordinator discovery.
    private var terminalRetirements: [UUID: Set<SharingGrantKey>] = [:]

    /// Clock used for proposal and CloudKit record timestamps.
    private var clock: () -> Date

    init(container: CKContainer? = nil, clock: @escaping () -> Date = Date.init,
         displayName: @escaping (String) -> String) {
        self.injectedContainer = container
        self.displayName = displayName
        self.clock = clock
    }

    #if DEBUG
    convenience init(container: CKContainer? = nil, displayName: String, clock: @escaping () -> Date = Date.init) {
        self.init(container: container, clock: clock, displayName: { _ in displayName })
    }
    #endif

    /// Also run on cold launch, when there are no live readers to invalidate.
    private func resetAccount(keeping id: String?) {
        resetReaders()
        currentIdentity = nil
        directories = [:]
        connections = [:]
        terminalRetirements = [:]
        pendingInvitations = []
        restoredInvitations = false
        withdrawals = []
        lastLinkCheck = [:]
        bindingPeers = [:]
        establishedIDs = []
        purgeCache(keeping: id)
    }

    private func purgeCache(keeping id: String?) {
        do {
            try SharingCloudCache.purge(in: SharingCloudCache.directory(), keeping: id)
            cacheCleanupPending = false
        } catch {
            cacheCleanupPending = true
            // A file-system error must not hide a confirmed sign-out from the coordinator.
            Logger(subsystem: "com.count.kcal.app", category: "SharingSync").error("Cloud cache cleanup failed: \(error)")
        }
    }

    /// Reports iCloud account status and clears cached records after a known account change.
    func accountStatus() async throws -> SharingAccountStatus {

        switch try await container.accountStatus() {
        case .available:
            let id = try await container.userRecordID().recordName
            let identity = SharingIdentity(id: id, displayName: displayName(id))
            if currentIdentity?.id != id { resetAccount(keeping: id) }
            else if cacheCleanupPending { purgeCache(keeping: id) }
            currentIdentity = identity
            return .available(identity)
        case .noAccount:
            resetAccount(keeping: nil)
            return .signedOut
        default: return .uncertain
        }
    }

    /// Defers private metadata creation until the system prepares invitation delivery.
    func invitation(id: UUID, scopes: Set<SharingScope>, accountID: String) -> SharingCloudInvitation {
        SharingCloudInvitation(id: id, container: container) {
            try await self.prepareInvitation(id: id, scopes: scopes, accountID: accountID)
        }
    }

    /// Saves metadata for one private recipient selected in Apple's invitation sheet.
    func prepareInvitation(id: UUID, scopes: Set<SharingScope>, accountID: String? = nil) async throws -> CKShare {

        let account = try await authenticated()
        guard accountID == nil || accountID == account.id else { throw SharingError.wrongAccount }
        guard !scopes.isEmpty else { throw SharingError.invalidProposal }
        try await ensureZone()
        try configureSubscriptions(accountID: account.id)
        let directoryID = CKRecord.ID(recordName: "directory-\(id)", zoneID: zoneID)
        if let existing = try await optionalRecord(directoryID, database: container.privateCloudDatabase) {
            let directory: Directory = try decode(existing, key: "payload")
            guard directory.ownerID == account.id, let draft = directory.invitation,
                  draft.scopes == scopes else { throw SharingError.invalidConnection }
            guard draft.expiresAt > clock() else { throw SharingError.proposalExpired }
            directories[id] = directory
            let invitation = try await invitation(for: id)
            return try await invitation.prepareShare()
        }
        let root = CKRecord(recordType: RecordType.setup, recordID: CKRecord.ID(recordName: "setup-\(id)", zoneID: zoneID))
        root["connectionID"] = id.uuidString
        let share = CKShare(rootRecord: root)
        share.publicPermission = .none
        share[CKShare.SystemFieldKey.title] = SharingCloudInvitation.previewTitle
        if let thumbnail = SharingCloudInvitation.previewIcon?.pngData() {
            share[CKShare.SystemFieldKey.thumbnailImageData] = thumbnail
        }
        let now = clock()
        let draft = InvitationDraft(
            scopes: scopes,
            proposalID: UUID(),
            mutationID: UUID(),
            createdAt: now,
            expiresAt: now.addingTimeInterval(SharingConsent.requestLifetime)
        )
        // Share only a review copy. The private directory remains parentless and
        // authoritative. Reuse the deployed encrypted directory payload field.
        let offer = CKRecord(recordType: RecordType.directory, recordID: offerID(for: root.recordID))
        offer.parent = CKRecord.Reference(recordID: root.recordID, action: .none)
        try encode(SharingInvitationOffer(
            name: account.displayName, proposalID: draft.proposalID, scopes: scopes,
            createdAt: now, expiresAt: draft.expiresAt
        ), into: offer, key: "payload")
        var directory = Directory(connectionID: id, setupID: root.recordID, ownerID: account.id)
        directory.invitation = draft
        let stored = CKRecord(recordType: RecordType.directory, recordID: directoryID)
        try encode(directory, into: stored, key: "payload")
        try await require(account.id)
        let saved = try await save([root, share, stored, offer], database: container.privateCloudDatabase)
        try await require(account.id)
        guard let result = saved.first(where: { $0.recordID == share.recordID }) as? CKShare,
              result.url != nil else { throw SharingError.unavailable }
        directories[id] = directory
        remember(draft.presentation(id: id, hasRecipient: false))
        return result
    }

    #if DEBUG
    /// Supplies a participant for SDK test tools without changing the native invitation flow.
    func prepareInvitation(id: UUID, email: String, name: String, scopes: Set<SharingScope>) async throws -> URL {

        let share = try await prepareInvitation(id: id, scopes: scopes)
        let participant = try await container.shareParticipant(forEmailAddress: email)
        participant.permission = .readWrite
        share.addParticipant(participant)
        let saved = try await container.privateCloudDatabase.save(share)
        guard let url = (saved as? CKShare)?.url else { throw SharingError.unavailable }
        return url
    }

    func cancelPendingInvitation(id: UUID) async throws {
        try await withdrawInvitation(id: id, account: authenticated())
    }
    #endif

    /// A withdrawal can race the first control write on another iPhone. Never turn it into Remove.
    func withdrawInvitation(id: UUID, account: SharingIdentity) async throws {
        try await require(account.id)
        try await retireInvitation(id: id, account: account, explicit: true)
        withdrawals.remove(id)
    }

    /// Expiry and invalid recipient selection may only retire setup metadata.
    private func retireInvitation(id: UUID, account: SharingIdentity, explicit: Bool) async throws {
        let db = container.privateCloudDatabase
        let directoryID = CKRecord.ID(recordName: "directory-\(id)", zoneID: zoneID)
        guard let stored = try await optionalRecord(directoryID, database: db) else {
            guard currentIdentity?.id == account.id else { throw SharingError.wrongAccount }
            forget(id)
            directories[id] = nil
            return
        }
        var directory: Directory = try decode(stored, key: "payload")
        guard directory.ownerID == account.id, directory.connectionID == id,
              directory.setupID == CKRecord.ID(recordName: "setup-\(id)", zoneID: zoneID)
            else { throw SharingError.wrongAccount }
        if directory.retired {
            try await require(account.id)
            try await delete([directoryID], database: db)
            guard currentIdentity?.id == account.id else { throw SharingError.wrongAccount }
            directories[id] = nil
            forget(id)
            return
        }
        let controlID = CKRecord.ID(recordName: "control-\(id)", zoneID: zoneID)
        if try await optionalRecord(controlID, database: db) != nil {
            guard let connection = try await resolve(directory, account: account) else {
                throw SharingError.unavailable
            }
            if explicit, let proposal = connection.withdrawableInvitation(for: account.id) {
                _ = try await commit(SharingConsentMutation(
                    id: UUID(), connection: connection, actorID: account.id,
                    expectedRevision: connection.revision, action: .cancel(proposalID: proposal.id),
                    createdAt: clock()
                ), as: account)
            }
            if let draft = directory.invitation {
                directory.invitation = nil
                try await updateInvitation(directory, draft: draft)
            }
            directories[id] = directory
        } else if directory.invitation != nil {
            let setup = try await optionalRecord(directory.setupID, database: db)
            guard currentIdentity?.id == account.id, !establishedIDs.contains(id),
                  connections[id] == nil, setup?["inviterControl"] == nil
            else { throw SharingError.staleRevision }
            var deletions: [CKRecord.ID] = []
            if let shareID = setup?.share?.recordID { deletions.append(shareID) }
            if let setup { deletions.append(setup.recordID) }
            if let offer = try await optionalRecord(offerID(for: directory.setupID), database: db) {
                // CloudKit validates the parent even during deletion. The review
                // copy carries no authority; the directory CAS below still decides withdrawal.
                try await require(account.id)
                try await delete([offer.recordID], database: db)
            }
            // The first control writer compares this same directory version in its atomic save.
            directory.retired = true
            directory.invitation = nil
            try encode(directory, into: stored, key: "payload")
            try await require(account.id)
            try await save([stored], deleting: deletions, database: db)
            try await require(account.id)
            directories[id] = nil
            try await delete([directoryID], database: db)
        }
        guard currentIdentity?.id == account.id else { throw SharingError.wrongAccount }
        forget(id)
    }

    /// Writes the current display name to this account's owner-controlled records.
    func updateProfileName(accountID: String) async throws {

        let account = try await authenticated()
        guard account.id == accountID else { throw SharingError.wrongAccount }
        let currentConnections = try await fetchConnections(for: account)
        for connection in currentConnections where !connection.removed {
            guard let directory = directories[connection.id] else { continue }
            let controls = try await controlRecords(directory: directory, connection: connection, account: account)
            if let own = controls.first(where: { $0.ownerID == account.id }) {
                try await writeControl(own.document, existing: own.record, directory: directory, account: account)
            }
        }
    }

    /// Loads the existing private setup share for Apple's invitation sheet.
    func invitation(for connectionID: UUID) async throws -> SharingCloudInvitation {

        let account = try await authenticated()
        guard let directory = directories[connectionID], directory.ownerID == account.id,
              let draft = directory.invitation else { throw SharingError.invalidConnection }
        guard draft.expiresAt > clock() else { throw SharingError.proposalExpired }
        let setup = try await container.privateCloudDatabase.record(for: directory.setupID)
        guard let shareID = setup.share?.recordID,
              let share = try await container.privateCloudDatabase.record(for: shareID) as? CKShare,
              share.publicPermission == .none else { throw SharingError.invalidConnection }
        let prepared = try await prepareInvitationShare(share, expectedID: draft.participantID)
        return SharingCloudInvitation(id: connectionID, share: prepared, container: container)
    }

    /// Returns the URL of a cached setup share for diagnostic tools.
    func invitationURL(for connectionID: UUID) async throws -> URL {

        guard let directory = directories[connectionID] else { throw SharingError.invalidConnection }
        let setup = try await database(for: directory).record(for: directory.setupID)
        guard let shareID = setup.share?.recordID,
              let share = try await database(for: directory).record(for: shareID) as? CKShare,
              let url = share.url else { throw SharingError.unavailable }
        return url
    }

    private func offerID(for setup: CKRecord.ID) -> CKRecord.ID {
        CKRecord.ID(recordName: "offer-\(setup.recordName)", zoneID: setup.zoneID)
    }

    private func preview(_ offer: CKRecord, directory: Directory,
                         account: SharingIdentity) throws -> SharingInvitationPreview {
        guard directory.setupID.recordName == "setup-\(directory.connectionID)",
              directory.setupID.zoneID.ownerName == directory.ownerID,
              offer.recordType == RecordType.directory,
              offer.recordID == offerID(for: directory.setupID),
              offer.parent?.recordID == directory.setupID,
              offer.creatorUserRecordID?.recordName == directory.ownerID,
              offer.lastModifiedUserRecordID?.recordName == directory.ownerID
        else { throw SharingError.invalidProposal }
        let fields: SharingInvitationOffer = try decode(offer, key: "payload")
        return try fields.preview(owner: directory.ownerID, recipient: account.id, now: clock())
    }

    /// Opening the system invitation imports metadata only. In-app acceptance is a
    /// separate action, so no calorie scope becomes active here.
    @discardableResult
    func importInvitation(url: URL, matching native: CKShare.Metadata? = nil) async throws -> UUID {
        guard SharingSetupLink.isSupported(url) else { throw SharingError.invalidConnection }
        let metadata = try await metadataWithRoot(for: url)
        if let native {
            guard native.containerIdentifier == metadata.containerIdentifier,
                  native.share.recordID == metadata.share.recordID,
                  native.hierarchicalRootRecordID == metadata.hierarchicalRootRecordID,
                  native.share.currentUserParticipant?.participantID == metadata.share.currentUserParticipant?.participantID
            else {
                SharingDiagnostics.log.error("Invitation handoff metadata mismatch")
                throw SharingError.invalidConnection
            }
        }
        guard let root = metadata.rootRecord else {
            SharingDiagnostics.log.error("Invitation metadata missing root")
            throw SharingError.invalidConnection
        }
        guard root.recordType == RecordType.setup else {
            SharingDiagnostics.log.error("Invitation metadata has unexpected root type")
            throw SharingError.invalidConnection
        }
        guard metadata.containerIdentifier == Self.containerIdentifier else {
            SharingDiagnostics.log.error("Invitation container mismatch")
            throw SharingError.invalidConnection
        }
        guard metadata.share.publicPermission == .none else {
            SharingDiagnostics.log.error("Invitation setup is not private")
            throw SharingError.invalidConnection
        }
        guard [.readOnly, .readWrite].contains(metadata.participantPermission) else {
            SharingDiagnostics.log.error("Invitation setup permission invalid")
            throw SharingError.invalidConnection
        }
        guard let owner = metadata.ownerIdentity.userRecordID?.recordName else {
            SharingDiagnostics.log.error("Invitation owner missing")
            throw SharingError.invalidConnection
        }
        SharingDiagnostics.log.notice("Invitation setup metadata validated")
        let account = try await authenticated()
        guard owner != account.id else {
            SharingDiagnostics.log.error("Invitation opened by owner")
            throw SharingError.wrongAccount
        }
        guard let participant = metadata.share.currentUserParticipant,
              metadata.participantRole == .privateUser,
              participant.role == .privateUser, participant.permission == metadata.participantPermission,
              participant.acceptanceStatus == metadata.participantStatus,
              SharingSetupLink.canImport(status: metadata.participantStatus,
                                         identity: participant.userIdentity.userRecordID?.recordName,
                                         accountID: account.id, url: url,
                                         oneTimeURL: SharingSetupLink.oneTimeURL(for: metadata)) else {
            SharingDiagnostics.log.error("Invitation participant validation failed")
            throw SharingError.wrongAccount
        }
        guard let rootID = metadata.hierarchicalRootRecordID, root.recordID == rootID,
              let previewID = root["connectionID"] as? String, let id = UUID(uuidString: previewID),
              rootID.recordName == "setup-\(id)" else {
            SharingDiagnostics.log.error("Invitation missing root reference")
            throw SharingError.invalidConnection
        }
        SharingDiagnostics.log.notice("Invitation participant validated")
        if metadata.participantStatus == .pending {
            let participantID = participant.participantID
            var accepted = try await container.accept(metadata)
            try await require(account.id)
            if accepted.currentUserParticipant?.userIdentity.userRecordID == nil
                || accepted.currentUserParticipant?.acceptanceStatus != .accepted {
                SharingDiagnostics.log.notice("Invitation rechecking accepted participant")
                guard let live = try await container.sharedCloudDatabase.record(for: metadata.share.recordID) as? CKShare
                else { throw SharingError.invalidConnection }
                accepted = live
            }
            guard accepted.recordID == metadata.share.recordID, accepted.publicPermission == .none,
                  let bound = accepted.currentUserParticipant, bound.role == .privateUser,
                  bound.participantID == participantID, bound.acceptanceStatus == .accepted,
                  [.readOnly, .readWrite].contains(bound.permission),
                  SharingSetupLink.matchesAccount(bound.userIdentity.userRecordID?.recordName, accountID: account.id)
            else {
                SharingDiagnostics.log.error("Invitation accepted participant mismatch")
                throw SharingError.wrongAccount
            }
        }
        SharingDiagnostics.log.notice("Invitation setup accepted")
        let setup = try await container.sharedCloudDatabase.record(for: rootID)
        guard setup.recordType == RecordType.setup, setup.share?.recordID == metadata.share.recordID else {
            SharingDiagnostics.log.error("Invitation setup record mismatch")
            throw SharingError.invalidConnection
        }
        guard setup["connectionID"] as? String == previewID else {
            SharingDiagnostics.log.error("Invitation setup identifier invalid")
            throw SharingError.invalidConnection
        }
        SharingDiagnostics.log.notice("Invitation setup validated")
        let directory = Directory(connectionID: id, setupID: setup.recordID, ownerID: owner)
        let offer = try await optionalRecord(offerID(for: rootID), database: container.sharedCloudDatabase)
        let review = try offer.map { try preview($0, directory: directory, account: account) }
        try await require(account.id)
        try await saveDirectory(directory, accountID: account.id)
        guard currentIdentity?.id == account.id else { throw SharingError.wrongAccount }
        directories[id] = directory
        if let review {
            remember(SharingPendingInvitation(id: id, stage: .awaitingInviter, preview: review))
        }
        return id
    }

    /// Loads owner directories and resolves each connection from verified control records.
    func discover(for account: SharingIdentity) async throws -> SharingDiscovery {

        try await require(account.id)
        // Creation belongs to the first write. Reading an account with no
        // private zone yet can still discover an accepted shared invitation.
        try configureSubscriptions(accountID: account.id)
        // Readers own discovery checkpoints, including shared-zone additions/deletions.
        try await privateReader?.fetch()
        try await sharedReader?.fetch()
        let own = try await allRecords(in: zoneID, database: container.privateCloudDatabase)
        guard currentIdentity?.id == account.id else { throw SharingError.wrongAccount }
        let cached = Dictionary(uniqueKeysWithValues: own.map { ($0.recordID, $0) })
        for record in own where record.recordType == RecordType.directory && record.parent == nil {
            guard let directory: Directory = try? decode(record, key: "payload"),
                  record.recordID.recordName == "directory-\(directory.connectionID)" else { continue }
            directories[directory.connectionID] = directory
        }
        // A second owner device can withdraw the link. Verify a missing directory live
        // before retiring even a cached row and keep it on a transient read failure.
        for pending in pendingInvitations {
            guard case .outgoing = pending.stage else { continue }
            let id = CKRecord.ID(recordName: "directory-\(pending.id)", zoneID: zoneID)
            guard cached[id] == nil else { continue }
            do {
                let fresh = try await optionalRecord(id, database: container.privateCloudDatabase)
                guard currentIdentity?.id == account.id else { throw SharingError.wrongAccount }
                if let fresh {
                    let directory: Directory = try decode(fresh, key: "payload")
                    guard directory.connectionID == pending.id, directory.ownerID == account.id else { continue }
                    directories[pending.id] = directory
                } else {
                    forget(pending.id)
                    directories[pending.id] = nil
                }
            } catch { continue }
        }
        guard currentIdentity?.id == account.id else { throw SharingError.wrongAccount }
        // accepted metadata survives reinstall in the shared database; discover it
        // independently of the local cache, then verify its owner-controlled control
        for setup in sharedReader?.records ?? [] where setup.recordType == RecordType.setup {
            guard let raw = setup["connectionID"] as? String, let id = UUID(uuidString: raw),
                  setup.parent == nil, setup.recordID.recordName == "setup-\(id)",
                  let owner = setup.creatorUserRecordID?.recordName,
                  owner == setup.recordID.zoneID.ownerName else { continue }
            directories[id] = Directory(connectionID: id, setupID: setup.recordID, ownerID: owner)
        }
        // Only after both incremental reads completed can a restored wait be absent from
        // both private directories and accepted shared setups (e.g. withdrawal after reinstall).
        pendingInvitations.removeMissingWaits(discovered: Set(directories.keys))
        var result = SharingDiscovery()
        let ordered = directories.values.sorted {
            if ($0.invitation == nil) != ($1.invitation == nil) { return $0.invitation == nil }
            return $0.connectionID.uuidString < $1.connectionID.uuidString
        }
        for original in ordered {
            guard currentIdentity?.id == account.id else { throw SharingError.wrongAccount }
            let id = original.connectionID
            if original.retired, original.ownerID == account.id {
                try? await retireInvitation(id: id, account: account, explicit: false)
                continue
            }
            // a verified removal is terminal; the same connection ID cannot be accepted again
            if let removed = connections[original.connectionID], removed.removed {
                forget(id)
                result.connections.append(removed)
                result.retired.formUnion(terminalRetirements[id] ?? [])
                continue
            }
            var directory = original
            if let draft = original.invitation, original.ownerID == account.id {
                guard !withdrawals.contains(id) else { continue }
                remember(draft.presentation(id: id, hasRecipient: draft.participantID != nil))
                let cachedShare = cached[original.setupID]?.share.flatMap { cached[$0.recordID] as? CKShare }
                let selected = cachedShare?.participants.contains { $0.role != .owner } == true
                if !selected, draft.participantID == nil, draft.expiresAt > clock(),
                   clock().timeIntervalSince(draft.createdAt) > 90,
                   let checked = lastLinkCheck[id], clock().timeIntervalSince(checked) < 900 { continue }
                do {
                    let controlID = CKRecord.ID(recordName: "control-\(id)", zoneID: zoneID)
                    guard let prepared = try await bindAcceptedInvitation(
                        original, account: account, cachedControl: cached[controlID] != nil
                    ) else { continue }
                    directory = prepared
                } catch {
                    guard currentIdentity?.id == account.id else { throw SharingError.wrongAccount }
                    // One malformed or temporarily unreachable invitation cannot suppress other people.
                    SharingDiagnostics.log.error("Invitation reconciliation deferred")
                    continue
                }
            }
            do {
                if let resolution = try await resolveWithRetirements(directory, account: account) {
                    let connection = resolution.connection
                    guard currentIdentity?.id == account.id else { throw SharingError.wrongAccount }
                    forget(id)
                    connections[connection.id] = connection
                    result.connections.append(connection)
                    result.retired.formUnion(resolution.retired)
                } else if directory.ownerID != account.id {
                    guard currentIdentity?.id == account.id else { throw SharingError.wrongAccount }
                    let existing = pendingInvitations.first { $0.id == id }?.preview
                    let offer = sharedReader?.records.first { $0.recordID == offerID(for: directory.setupID) }
                    let review = existing ?? offer.flatMap { try? preview($0, directory: directory, account: account) }
                    remember(SharingPendingInvitation(id: id, stage: .awaitingInviter, preview: review))
                }
            } catch where SharingAccess.isUncertain(error) {
                guard currentIdentity?.id == account.id else { throw SharingError.wrongAccount }
                if directory.ownerID != account.id, SharingAccess.isAbsent(error),
                   pendingInvitations.contains(where: { $0.id == id && $0.preview != nil }),
                   !establishedIDs.contains(id),
                   !(sharedReader?.records.contains { $0.recordID == directory.setupID } ?? false) {
                    forget(id)
                    result.withdrawnInvitations.insert(id)
                }
                if original.invitation == nil { result.unverified.insert(id) }
            }
        }
        return result
    }

    /// Stores one consent mutation in this account's control record and advertises its URL.
    func commit(_ mutation: SharingConsentMutation, as account: SharingIdentity) async throws -> SharingConnection {
        try await commit(mutation, as: account, expectedDraftID: nil)
    }

    private func commit(_ mutation: SharingConsentMutation, as account: SharingIdentity,
                        expectedDraftID: UUID?) async throws -> SharingConnection {
        try await require(account.id)
        guard mutation.actorID == account.id else { throw SharingError.wrongAccount }
        try await ensureZone()
        var directory = directories[mutation.connection.id]
        if let expectedDraftID {
            guard directory?.invitation?.proposalID == expectedDraftID,
                  !withdrawals.contains(mutation.connection.id) else { throw SharingError.staleRevision }
        }
        if directory == nil {
            // A missing directory never authorizes creating a replacement for an expansion.
            guard mutation.expectedRevision == 0 else { throw SharingError.unavailable }
            guard mutation.connection.inviter.id == account.id,
                  case .propose = mutation.action else { throw SharingError.invalidConnection }
            directory = try await createSetup(for: mutation.connection, account: account)
            directories[mutation.connection.id] = directory
            try await saveDirectory(directory!, accountID: account.id)
        }
        guard let directory else { throw SharingError.invalidConnection }
        let existing = try await resolve(directory, account: account)
        if existing == nil, mutation.expectedRevision > 0 { throw SharingError.unavailable }
        let controls = try await controlRecords(
            directory: directory,
            connection: existing ?? mutation.connection,
            account: account
        )
        let own = controls.first { $0.ownerID == account.id }
        if let own, own.document.events.contains(where: { $0.id == mutation.id }) {
            guard let existing else { throw SharingError.invalidConnection }
            // a prior attempt may have saved the owner record but failed while
            // advertising its URL. Retry repairs discovery without replaying consent
            try await writeControl(own.document, existing: own.record, directory: directory, account: account)
            return existing
        }
        let updated = try SharingConsent.applying(mutation, to: existing, now: clock())
        var document = own?.document ?? SharingControlDocument(
            connection: mutation.connection,
            events: [],
            receipts: [],
            publisherGeneration: nil
        )
        document.events.append(mutation)
        try await writeControl(document, existing: own?.record, directory: directory, account: account)
        connections[updated.id] = updated
        return updated
    }

    /// Verifies both scope shares and records this account's provisioning receipt.
    func provision(_ request: SharingProvisionRequest) async throws -> SharingProvisionReceipt {

        let account = try await authenticated()
        guard account.id == request.accountID, let directory = directories[request.connection.id],
              let connection = try await resolve(directory, account: account), !connection.removed,
              connection.grants.contains(where: { $0.scope == request.scope && $0.generation == request.generation }),
              let peer = connection.peer(of: account.id) else { throw SharingError.staleGeneration }
        let setup = try await database(for: directory).record(for: directory.setupID)
        let field = scopeField(accountID: account.id, connection: connection, scope: request.scope)
        let rootID = scopeRootID(connectionID: connection.id, scope: request.scope, generation: request.generation)
        var root = try await optionalRecord(rootID, database: container.privateCloudDatabase)
        if root == nil {
            root = CKRecord(recordType: RecordType.scope, recordID: rootID)
            root!["connectionID"] = connection.id.uuidString
            root!["scope"] = request.scope.rawValue
            root!["generation"] = request.generation.uuidString
            root!["senderID"] = account.id
            let share = try await createShare(
                root: root!,
                accountID: account.id,
                peerID: peer.id,
                permission: .readOnly,
                title: String(localized: "Calorie card")
            )
            setup[field] = share.url?.absoluteString
            try await save([setup], database: database(for: directory))
        } else if let shareID = root?.share?.recordID,
                  let share = try await container.privateCloudDatabase.record(for: shareID) as? CKShare,
                  setup[field] as? String != share.url?.absoluteString {
            // a failed mailbox save can leave the previous generation's URL
            setup[field] = share.url?.absoluteString
            try await save([setup], database: database(for: directory))
        }
        let peerField = scopeField(accountID: peer.id, connection: connection, scope: request.scope)
        guard let peerSetup = setup[peerField] else { throw SharingError.peerSetupPending }
        guard let string = peerSetup as? String,
              let url = URL(string: string)
        else { throw SharingError.invalidConnection }
        let incoming = try await verifiedRoot(
            url: url,
            expectedOwner: peer.id,
            account: account,
            connectionID: connection.id,
            expectedRoot: .scope(request.scope, generation: request.generation)
        )
        guard incoming.recordType == RecordType.scope,
              incoming["connectionID"] as? String == connection.id.uuidString,
              incoming["scope"] as? String == request.scope.rawValue,
              incoming["generation"] as? String == request.generation.uuidString,
              incoming["senderID"] as? String == peer.id else { throw SharingError.invalidConnection }
        let receipt = SharingProvisionReceipt(
            connectionID: connection.id,
            accountID: account.id,
            scope: request.scope,
            generation: request.generation
        )
        let controls = try await controlRecords(directory: directory, connection: connection, account: account)
        guard let own = controls.first(where: { $0.ownerID == account.id }) else { throw SharingError.invalidConnection }
        var doc = own.document
        if !doc.receipts.contains(receipt) { doc.receipts.append(receipt) }
        try await writeControl(doc, existing: own.record, directory: directory, account: account)
        return receipt
    }

    /// Deletes the requested scope share and, for outgoing access, its card records.
    func revoke(_ operation: SharingRevocation) async throws {

        let account = try await authenticated()
        guard account.id == operation.accountID else { throw SharingError.wrongAccount }
        let db: CKDatabase
        let shareID: CKRecord.ID?
        switch operation.direction {
        case .outgoing:
            db = container.privateCloudDatabase
            let rootID = scopeRootID(
                connectionID: operation.connectionID,
                scope: operation.scope,
                generation: operation.generation
            )
            guard let root = try await optionalRecord(rootID, database: db) else { return }
            guard root.recordType == RecordType.scope,
                  root["connectionID"] as? String == operation.connectionID.uuidString,
                  root["scope"] as? String == operation.scope.rawValue,
                  root["generation"] as? String == operation.generation.uuidString,
                  root["senderID"] as? String == account.id else { throw SharingError.invalidConnection }
            shareID = root.share?.recordID
        case .incoming:
            db = container.sharedCloudDatabase
            // the deterministic root identity survives restart and mailbox loss
            // leaving cannot depend on fetching connection metadata first
            let incomingZone = CKRecordZone.ID(zoneName: zoneID.zoneName, ownerName: operation.peerID)
            let incomingRoot = CKRecord.ID(
                recordName: scopeRootID(
                    connectionID: operation.connectionID,
                    scope: operation.scope,
                    generation: operation.generation
                ).recordName,
                zoneID: incomingZone
            )
            let root: CKRecord?
            do { root = try await optionalRecord(incomingRoot, database: db) }
            catch let error as CKError where error.code == .permissionFailure { return }
            guard let root else { return }
            guard root["connectionID"] as? String == operation.connectionID.uuidString,
                  root["scope"] as? String == operation.scope.rawValue,
                  root["generation"] as? String == operation.generation.uuidString,
                  root["senderID"] as? String == operation.peerID,
                  let id = root.share?.recordID else { throw SharingError.invalidConnection }
            // delete the CKShare, never the other owner's root or calorie record
            shareID = id
        }
        if let shareID {
            do { try await delete([shareID], database: db) }
            catch let error as CKError where [.unknownItem, .zoneNotFound, .userDeletedZone].contains(error.code) { }
        }
        if operation.direction == .outgoing {
            try await privateReader?.fetch()
            let records = try await allRecords(in: zoneID, database: db)
            let rootID = scopeRootID(
                connectionID: operation.connectionID,
                scope: operation.scope,
                generation: operation.generation
            )
            let children = records.filter { $0.parent?.recordID == rootID }.map(\.recordID)
            // cloudkit validates parent links during deletion; remove children
            // before their root, including retries after the CKShare is gone
            if !children.isEmpty { try await delete(children, database: db) }
            do { try await delete([rootID], database: db) }
            catch where SharingAccess.isAbsent(error) { /* another owner device finished first */ }
        }
    }

    /// Returns this account's lease only if it belongs to the requested device ID.
    func publisherLease(account: SharingIdentity, deviceID: UUID) async throws -> SharingPublisherLease? {

        try await require(account.id)
        guard let record = try await optionalRecord(
            CKRecord.ID(recordName: "publisher", zoneID: zoneID),
            database: container.privateCloudDatabase
        ) else { return nil }
        let lease: SharingPublisherLease = try decode(record, key: "payload")
        return lease.accountID == account.id && lease.deviceID == deviceID ? lease : nil
    }

    /// Claims or reuses a publisher lease, then repairs its generation in accessible controls.
    func claimPublisher(account: SharingIdentity, deviceID: UUID,
                        policy: SharingPublisherClaim = .replaceExisting) async throws -> SharingPublisherLease {

        try await require(account.id)
        try await ensureZone()
        let id = CKRecord.ID(recordName: "publisher", zoneID: zoneID)
        let existing = try await optionalRecord(
            id,
            database: container.privateCloudDatabase
        )
        let old: SharingPublisherLease? = try existing.map { try decode($0, key: "payload") }
        if let old {
            guard old.accountID == account.id else { throw SharingError.wrongAccount }
            if policy == .ifUnclaimed, old.deviceID != deviceID { throw SharingError.publisherNotOwned }
        }
        let record = existing ?? CKRecord(recordType: RecordType.publisher, recordID: id)
        let lease = old.flatMap { $0.accountID == account.id && $0.deviceID == deviceID ? $0 : nil }
            ?? SharingPublisherLease(accountID: account.id, deviceID: deviceID, generation: UUID())
        try encode(lease, into: record, key: "payload")
        record["senderTimeZone"] = TimeZone.current.identifier
        record["lastClaim"] = clock()
        // the publisher record's change tag also rejects a concurrent first-device claim
        try await require(account.id)
        try await save([record], database: container.privateCloudDatabase)
        // retrying the same physical publisher also repairs interrupted metadata propagation
        for directory in directories.values {
            if connections[directory.connectionID]?.removed == true { continue }
            let resolved: (connection: SharingConnection, controls: [VerifiedControl], retired: Set<SharingGrantKey>)
            do {
                guard let current = try await resolveControls(directory, account: account) else { continue }
                resolved = current
            } catch let error as CKError where [
                .unknownItem, .zoneNotFound, .userDeletedZone, .permissionFailure
            ].contains(error.code) {
                // An inaccessible old relationship must not block this account's
                // publisher lease or consent on another, accessible relationship.
                continue
            }
            let publisher = try await verifiedPublisher(account: account, lease: lease)
            _ = try await repairPublisherControl(
                connection: resolved.connection,
                controls: resolved.controls,
                account: account,
                lease: lease,
                publisher: publisher
            )
        }
        return lease
    }

    /// Resolve consent once for the peer, then fetch all permission roots and cards
    /// in one request. Every write includes the current lease and root change tags.
    func publish(_ batch: [SharedSnapshotEnvelope]) async throws {
        guard let first = batch.first else { return }
        let account = try await authenticated()
        if directories[first.connectionID] == nil { _ = try await fetchConnections(for: account) }
        guard let directory = directories[first.connectionID],
              let resolved = try await resolveControls(directory, account: account)
        else { throw SharingError.staleGeneration }
        let connection = resolved.connection
        let now = clock()
        var roots = Set<CKRecord.ID>()
        var cardIDs: [String: CKRecord.ID] = [:]
        for card in batch {
            guard card.connectionID == first.connectionID, card.senderID == account.id,
                  card.publisherGeneration == first.publisherGeneration, cardIDs[card.id] == nil,
                  card.hasCurrentGrant(in: connection),
                  SharingDateWindow.permits(card.snapshot, scope: card.scope, now: now, latestSenderTimeZone: .current)
            else { throw SharingError.staleGeneration }
            roots.insert(scopeRootID(connectionID: card.connectionID, scope: card.scope,
                                     generation: card.consentGeneration))
            if let result = card.snapshot.goalResult {
                roots.insert(scopeRootID(connectionID: card.connectionID, scope: result.calorieScope,
                                         generation: result.calorieGeneration))
            }
            cardIDs[card.id] = CKRecord.ID(
                recordName: "card-\(card.connectionID)-\(card.scope.rawValue)-"
                    + "\(card.consentGeneration)-\(card.snapshot.senderLocalDate)", zoneID: zoneID
            )
        }
        let database = container.privateCloudDatabase
        let publisherID = CKRecord.ID(recordName: "publisher", zoneID: zoneID)
        let fetched = try await database.records(for: [publisherID] + Array(roots) + Array(cardIDs.values))
        func required(_ id: CKRecord.ID) throws -> CKRecord {
            guard let result = fetched[id] else { throw SharingError.unavailable }
            return try result.get()
        }
        var publisher = try required(publisherID)
        let lease: SharingPublisherLease = try decode(publisher, key: "payload")
        guard lease.accountID == account.id, lease.generation == first.publisherGeneration
        else { throw SharingError.publisherNotOwned }
        let permissionRoots = try roots.map { id in
            let root: CKRecord
            do { root = try required(id) }
            catch let error as CKError where error.code == .unknownItem { throw SharingError.staleGeneration }
            guard root.share != nil else { throw SharingError.staleGeneration }
            return root
        }
        var records: [String: CKRecord] = [:]
        var existing: [String: SharedSnapshotEnvelope] = [:]
        for card in batch {
            guard let id = cardIDs[card.id] else { throw SharingError.unavailable }
            do {
                let record = try required(id)
                records[card.id] = record
                if record.parent?.recordID == scopeRootID(connectionID: card.connectionID, scope: card.scope,
                                                         generation: card.consentGeneration) {
                    existing[card.id] = try? decode(record, key: "payload")
                }
            } catch let error as CKError where error.code == .unknownItem {
                records[card.id] = CKRecord(recordType: RecordType.card, recordID: id)
            }
        }
        publisher = try await repairPublisherControl(
            connection: connection, controls: resolved.controls, account: account, lease: lease, publisher: publisher
        )
        let changes = SharedSnapshotEnvelope.changes(in: batch, existing: existing)
        guard !changes.isEmpty else { return }
        let writes = try changes.map { card in
            guard let record = records[card.id] else { throw SharingError.unavailable }
            let root = scopeRootID(connectionID: card.connectionID, scope: card.scope, generation: card.consentGeneration)
            record.parent = CKRecord.Reference(recordID: root, action: .none)
            try encode(card, into: record, key: "payload")
            return record
        }
        try await require(account.id)
        publisher["lastPublication"] = clock()
        publisher["senderTimeZone"] = TimeZone.current.identifier
        try await save([publisher] + writes + permissionRoots, database: database)
        SharingDiagnostics.log.notice("Card batch saved")
    }

    /// Fetches peer cards for matching ready grants and filters them by the sender's date window.
    func fetchSnapshots(
        connection: SharingConnection,
        as account: SharingIdentity
    ) async throws -> SharingSnapshotRead {

        try await require(account.id)
        guard let directory = directories[connection.id],
              let verified = try await resolve(directory, account: account),
              let peer = verified.peer(of: account.id), verified.revision >= connection.revision
        else { throw SharingError.invalidConnection }
        guard !verified.removed else { return SharingSnapshotRead(connection: verified) }
        let setup = try await database(for: directory).record(for: directory.setupID)
        var unverified = Set<SharingScope>()
        var revoked = Set<SharingScope>()
        var result: [SharedSnapshotEnvelope] = []
        var recordsByZone: [CKRecordZone.ID: [CKRecord]] = [:]
        for grant in verified.grants where SharingScope.allCases.contains(grant.scope) && verified.isReady(grant.scope)
            && connection.grants.contains(where: { $0.scope == grant.scope && $0.generation == grant.generation }) {
            let key = scopeField(accountID: peer.id, connection: verified, scope: grant.scope)
            guard let raw = setup[key] as? String, let url = URL(string: raw) else {
                unverified.insert(grant.scope)
                continue
            }
            let root: CKRecord
            do {
                root = try await verifiedRoot(
                    url: url,
                    expectedOwner: peer.id,
                    account: account,
                    connectionID: connection.id,
                    expectedRoot: .scope(grant.scope, generation: grant.generation)
                )
                guard root["connectionID"] as? String == connection.id.uuidString,
                      root["scope"] as? String == grant.scope.rawValue,
                      root["generation"] as? String == grant.generation.uuidString,
                      root["senderID"] as? String == peer.id else { throw SharingError.staleGeneration }
                if recordsByZone[root.recordID.zoneID] == nil {
                    recordsByZone[root.recordID.zoneID] = try await allRecords(
                        in: root.recordID.zoneID, database: container.sharedCloudDatabase
                    )
                }
                for record in recordsByZone[root.recordID.zoneID] ?? []
                where record.recordType == RecordType.card && record.parent?.recordID == root.recordID {
                    let envelope: SharedSnapshotEnvelope = try decode(record, key: "payload")
                    guard envelope.connectionID == verified.id, envelope.senderID == peer.id,
                          envelope.scope == grant.scope, envelope.consentGeneration == grant.generation,
                          envelope.publisherGeneration == verified.publisherGenerations[peer.id],
                          envelope.hasPermittedGoalDate(in: verified) else { continue }
                    guard envelope.snapshot.isSupported else { throw SharingError.unsupportedSchema }
                    guard envelope.snapshot.capturedAt <= clock() else { continue }
                    result.append(envelope)
                }
            } catch SharingError.scopeRevoked(let id, let scope) where id == connection.id && scope == grant.scope {
                revoked.insert(scope)
            } catch where SharingAccess.isUncertain(error) {
                unverified.insert(grant.scope)
            } catch {
                // Preserve any stronger evidence already collected for a sibling scope.
                guard !unverified.isEmpty || !revoked.isEmpty else { throw error }
                unverified.insert(grant.scope)
            }
        }
        let latestZone = result.max(by: { $0.snapshot.capturedAt < $1.snapshot.capturedAt })
            .flatMap { TimeZone(identifier: $0.snapshot.timeZoneIdentifier) }
        let snapshots = result.filter {
            SharingDateWindow.permits(
                $0.snapshot,
                scope: $0.scope,
                now: clock(),
                latestSenderTimeZone: latestZone
            )
        }
        return SharingSnapshotRead(connection: verified, revoked: revoked, snapshots: snapshots, unverified: unverified)
    }

    /// Deletes expired card records in batches fenced by the current publisher record.
    func cleanup(account: SharingIdentity, lease: SharingPublisherLease, now: Date) async throws {

        try await require(account.id)
        var publisher = try await verifiedPublisher(account: account, lease: lease)
        guard let zoneName = publisher["senderTimeZone"] as? String,
              let senderZone = TimeZone(identifier: zoneName) else { throw SharingError.unavailable }
        let connections = try await fetchConnections(for: account)
        let expired = try await allRecords(in: zoneID, database: container.privateCloudDatabase).filter { record in
            guard record.recordType == RecordType.card,
                  let envelope: SharedSnapshotEnvelope = try? decode(record, key: "payload") else { return false }
            if envelope.scope == .goals, let connection = connections.first(where: { $0.id == envelope.connectionID }),
               !envelope.hasPermittedGoalDate(in: connection) { return true }
            return !SharingDateWindow.permits(
                envelope.snapshot,
                scope: envelope.scope,
                now: now,
                latestSenderTimeZone: senderZone
            )
        }.map(\.recordID)
        let targetReader = privateReader
        for start in stride(from: 0, to: expired.count, by: 100) {
            let ids = Array(expired[start..<min(start + 100, expired.count)])
            publisher["lastCleanup"] = now
            // the publisher's change tag fences its generation and sender calendar
            // a takeover or timezone change makes this batch fail atomically
            let result = try await container.privateCloudDatabase.modifyRecords(
                saving: [publisher],
                deleting: ids,
                savePolicy: .ifServerRecordUnchanged,
                atomically: true
            )
            guard let authority = result.saveResults[publisher.recordID] else { throw SharingError.unavailable }
            publisher = try authority.get()
            for id in ids {
                guard let deletion = result.deleteResults[id] else { throw SharingError.unavailable }
                try deletion.get()
            }
            try targetReader?.apply(saving: [publisher], deleting: ids)
        }
    }

    /// CloudKit container used by the app and its validation tools.
    nonisolated static let containerIdentifier = "iCloud.com.count.kcal.app"

}

extension CloudKitSharingTransport {

    /// Applies the fixed setup permission to the one recipient selected by Apple's sheet.
    private func prepareInvitationShare(_ share: CKShare, expectedID: String?) async throws -> CKShare {

        guard let recipient = try SharingCloudInvitation.recipient(
            in: share.participants,
            publicPermission: share.publicPermission,
            expectedID: expectedID
        ) else { return share }
        guard recipient.permission == .readOnly else { return share }

        // the system can save view-only access despite the sheet's edit-only setting
        // this share contains setup metadata only; calorie cards use separate read-only shares
        recipient.permission = .readWrite
        let saved = try await save([share], database: container.privateCloudDatabase)
        guard let prepared = saved.first as? CKShare else { throw SharingError.unavailable }
        guard prepared.participants.first(where: { $0.participantID == recipient.participantID })?.permission == .readWrite
            else { throw SharingError.invalidConnection }
        return prepared
    }

    /// Binds one accepted private participant to the original calorie-sharing proposal.
    private func bindAcceptedInvitation(
        _ original: Directory, account: SharingIdentity, cachedControl: Bool
    ) async throws -> Directory? {

        guard original.ownerID == account.id, var draft = original.invitation else { throw SharingError.wrongAccount }
        let id = original.connectionID
        if draft.expiresAt <= clock() || draft.duplicateOf != nil {
            try await retireInvitation(id: id, account: account, explicit: false)
            return directories[id]
        }
        guard let root = try await optionalRecord(original.setupID, database: container.privateCloudDatabase)
            else { return nil }
        // A crash can leave a valid owner control beside its draft. Verify the original
        // mutation and repair its discovery URL before dropping the bootstrap metadata.
        if cachedControl || root["inviterControl"] != nil || connections[id] != nil,
           let resolved = try await resolveControls(original, account: account),
           let own = resolved.controls.first(where: { $0.ownerID == account.id }),
           own.document.events.contains(where: { $0.id == draft.mutationID }) {
            if root["inviterControl"] == nil {
                try await writeControl(own.document, existing: own.record, directory: original, account: account)
            }
            var completed = original
            completed.invitation = nil
            try await updateInvitation(completed, draft: draft)
            return completed
        }
        guard let shareID = root.share?.recordID,
              let share = try await optionalRecord(shareID, database: container.privateCloudDatabase) as? CKShare else {
            // A missing share on a partial read is not proof of non-delivery.
            return nil
        }
        guard root.recordType == RecordType.setup, root["connectionID"] as? String == original.connectionID.uuidString
            else { throw SharingError.invalidConnection }
        guard currentIdentity?.id == account.id, !withdrawals.contains(id) else { return nil }
        if share.publicPermission != .none {
            try await retireInvitation(id: id, account: account, explicit: false)
            return nil
        }
        guard share.url != nil else { throw SharingError.unavailable }
        let selected: CKShare.Participant?
        do {
            selected = try SharingCloudInvitation.recipient(
                in: share.participants, publicPermission: share.publicPermission, expectedID: draft.participantID
            )
        } catch SharingError.multipleRecipients {
            try await retireInvitation(id: id, account: account, explicit: false)
            return nil
        }
        guard let selected else {
            lastLinkCheck[id] = clock()
            return nil
        }
        remember(draft.presentation(id: id, hasRecipient: true))
        var pinned = original
        if draft.participantID == nil {
            draft.participantID = selected.participantID
            pinned.invitation = draft
            try await updateInvitation(pinned, draft: draft)
        }
        let prepared = try await prepareInvitationShare(share, expectedID: draft.participantID)
        guard let participant = try SharingCloudInvitation.recipient(
            in: prepared.participants, publicPermission: prepared.publicPermission, expectedID: draft.participantID
        ), participant.acceptanceStatus == .accepted,
           let peerID = participant.userIdentity.userRecordID?.recordName else { return nil }
        guard peerID != account.id, peerID != CKCurrentUserDefaultName else { throw SharingError.wrongAccount }
        guard currentIdentity?.id == account.id, !withdrawals.contains(id), bindingPeers[peerID] == nil
            else { return nil }
        // Profile sync and a foreground refresh may have reached the same recipient concurrently.
        bindingPeers[peerID] = id
        defer { if bindingPeers[peerID] == id { bindingPeers[peerID] = nil } }
        for other in connections.values where other.blocksInvitation(id: id, owner: account.id, peer: peerID, now: clock()) {
            guard let existing = directories[other.id],
                  let verified = try await resolve(existing, account: account) else { return nil }
            guard verified.blocksInvitation(id: id, owner: account.id, peer: peerID, now: clock()) else { continue }
            // Persist the decision first so failed cleanup cannot later reactivate a duplicate.
            draft.duplicateOf = verified.id
            pinned.invitation = draft
            try await updateInvitation(pinned, draft: draft)
            try await retireInvitation(id: id, account: account, explicit: false)
            return nil
        }
        let peer = SharingIdentity(id: peerID, displayName: draft.name ?? "")
        let connection = SharingConnection(
            id: original.connectionID,
            containerIdentifier: Self.containerIdentifier,
            inviter: account,
            invitee: peer
        )
        let proposal = SharingProposal(
            id: draft.proposalID,
            proposerID: account.id,
            recipientID: peer.id,
            baseRevision: 0,
            scopes: draft.scopes,
            createdAt: draft.createdAt,
            expiresAt: draft.expiresAt
        )
        _ = try await commit(
            SharingConsentMutation(
                id: draft.mutationID,
                connection: connection,
                actorID: account.id,
                expectedRevision: 0,
                action: .propose(proposal),
                createdAt: draft.createdAt
            ),
            as: account, expectedDraftID: draft.proposalID
        )
        var completed = original
        completed.invitation = nil
        try await updateInvitation(completed, draft: draft)
        return completed
    }
    /// Returns the publisher record only if it still matches this account's lease.
    private func verifiedPublisher(account: SharingIdentity, lease: SharingPublisherLease) async throws -> CKRecord {

        guard lease.accountID == account.id else { throw SharingError.wrongAccount }
        let id = CKRecord.ID(recordName: "publisher", zoneID: zoneID)
        guard let record = try await optionalRecord(id, database: container.privateCloudDatabase),
              let current: SharingPublisherLease = try? decode(record, key: "payload"), current == lease else {
            throw SharingError.publisherNotOwned
        }
        return record
    }

    /// Repairs this account's control document after a publisher lease change.
    private func repairPublisherControl(connection: SharingConnection, controls: [VerifiedControl], account: SharingIdentity,
                                        lease: SharingPublisherLease, publisher: CKRecord) async throws -> CKRecord {

        guard let own = controls.first(where: { $0.ownerID == account.id }) else {
            // an imported invitation has no recipient control until explicit acceptance
            guard connection.scopes.isEmpty else { throw SharingError.invalidConnection }
            return publisher
        }
        guard own.document.publisherGeneration != lease.generation else { return publisher }
        var document = own.document
        document.publisherGeneration = lease.generation
        try encode(document, into: own.record, key: "payload")
        publisher["lastControlUpdate"] = clock()
        try await require(account.id)
        let saved = try await save([publisher, own.record], database: container.privateCloudDatabase)
        guard let updated = saved.first(where: { $0.recordID == publisher.recordID })
        else { throw SharingError.unavailable }
        return updated
    }

    /// Returns the authenticated account or maps a signed-out status to an account error.
    private func authenticated() async throws -> SharingIdentity {

        do {
            guard case .available(let account) = try await accountStatus() else { throw SharingError.accountUnavailable }
            return account
        } catch let error as CKError where error.code == .notAuthenticated {
            throw SharingError.accountUnavailable
        }
    }
    /// Throws if the current CloudKit account does not match the requested ID.
    private func require(_ id: String) async throws {
        guard try await authenticated().id == id else { throw SharingError.wrongAccount }
    }

    func retireDownloads(_ retired: Set<SharingRetiredDownload>, accountID: String) throws {
        try configureSubscriptions(accountID: accountID)
        guard let sharedReader else { throw SharingError.unavailable }
        try sharedReader.retireDownloads(retired)
    }

    /// Reuses the existing subscriptions with one incremental reader per database.
    private func configureSubscriptions(accountID: String) throws {
        guard currentIdentity?.id == accountID else { throw SharingError.wrongAccount }
        if readerAccountID == accountID, privateReader?.isActive == true, sharedReader?.isActive == true { return }
        resetReaders()
        let directory = try SharingCloudCache.directory()
        let own = try SharingCloudReader(database: container.privateCloudDatabase, accountID: accountID,
                                        subscriptionID: "count-sharing-private", directory: directory)
        let shared = try SharingCloudReader(database: container.sharedCloudDatabase, accountID: accountID,
                                           subscriptionID: "count-sharing-shared", directory: directory)
        privateReader = own
        sharedReader = shared
        readerAccountID = accountID
    }

    private func reader(for database: CKDatabase) -> SharingCloudReader? {
        database.databaseScope == .private ? privateReader : sharedReader
    }

    /// Saves the configured private sharing zone.
    private func ensureZone() async throws {
        _ = try await container.privateCloudDatabase.save(CKRecordZone(zoneID: zoneID))
    }

    /// Selects the private database for an owned directory and the shared database for a peer.
    private func database(for directory: Directory) -> CKDatabase {
        directory.ownerID == currentIdentity?.id ? container.privateCloudDatabase : container.sharedCloudDatabase
    }

    /// Never re-create a withdrawn directory or overwrite a different participant pin.
    private func invitationRecord(_ directory: Directory, draft: InvitationDraft) async throws -> CKRecord {
        let id = CKRecord.ID(recordName: "directory-\(directory.connectionID)", zoneID: zoneID)
        let record = try await container.privateCloudDatabase.record(for: id)
        let current: Directory = try decode(record, key: "payload")
        guard current.connectionID == directory.connectionID, current.ownerID == directory.ownerID,
              current.setupID == directory.setupID, let saved = current.invitation,
              saved.proposalID == draft.proposalID,
              saved.duplicateOf == nil || saved.duplicateOf == draft.duplicateOf,
              saved.participantID == nil || saved.participantID == draft.participantID
        else { throw SharingError.staleRevision }
        return record
    }

    private func updateInvitation(_ directory: Directory, draft: InvitationDraft) async throws {
        let record = try await invitationRecord(directory, draft: draft)
        try encode(directory, into: record, key: "payload")
        var deletions: [CKRecord.ID] = []
        if directory.invitation == nil,
           let offer = try await optionalRecord(offerID(for: directory.setupID), database: container.privateCloudDatabase) {
            deletions.append(offer.recordID)
        }
        try await require(directory.ownerID)
        try await save([record], deleting: deletions, database: container.privateCloudDatabase)
        guard currentIdentity?.id == directory.ownerID else { throw SharingError.wrongAccount }
        directories[directory.connectionID] = directory
    }

    /// Persists a directory payload in the private database.
    private func saveDirectory(_ directory: Directory, accountID: String) async throws {

        try await ensureZone()
        let id = CKRecord.ID(recordName: "directory-\(directory.connectionID)", zoneID: zoneID)
        let record = try await optionalRecord(
            id,
            database: container.privateCloudDatabase
        ) ?? CKRecord(
            recordType: RecordType.directory,
            recordID: id
        )
        try encode(directory, into: record, key: "payload")
        // A recipient's private directory names the inviter as owner, so check the caller.
        try await require(accountID)
        try await save([record], database: container.privateCloudDatabase)
    }
    /// Creates or reuses the read-write setup share for the invitee.
    private func createSetup(for connection: SharingConnection, account: SharingIdentity) async throws -> Directory {

        let id = CKRecord.ID(recordName: "setup-\(connection.id)", zoneID: zoneID)
        if try await optionalRecord(id, database: container.privateCloudDatabase) != nil {
            return Directory(connectionID: connection.id, setupID: id, ownerID: account.id)
        }
        let root = CKRecord(recordType: RecordType.setup, recordID: id)
        root["connectionID"] = connection.id.uuidString
        _ = try await createShare(
            root: root,
            accountID: account.id,
            peerID: connection.invitee.id,
            permission: .readWrite,
            title: String(localized: "Invitation to share calorie cards")
        )
        return Directory(connectionID: connection.id, setupID: id, ownerID: account.id)
    }
    /// Saves a private share with the selected permission and optional publisher authority record.
    private func createShare(root: CKRecord, accountID: String, peerID: String,
                             permission: CKShare.ParticipantPermission, title: String,
                             authorities: [CKRecord] = []) async throws -> CKShare {

        let share = CKShare(rootRecord: root)
        share.publicPermission = .none
        share[CKShare.SystemFieldKey.title] = title
        let participant = try await container.shareParticipant(forUserRecordID: CKRecord.ID(recordName: peerID))
        participant.permission = permission
        share.addParticipant(participant)
        try await require(accountID)
        let saved = try await save([root, share] + authorities, database: container.privateCloudDatabase)
        guard let result = saved.first(where: { $0.recordID == share.recordID }) as? CKShare,
              result.url != nil
        else { throw SharingError.unavailable }
        return result
    }
    /// Returns the setup field that advertises the account's control share.
    private func controlField(accountID: String, connection: SharingConnection) -> String {
        accountID == connection.inviter.id ? "inviterControl" : "inviteeControl"
    }

    /// Returns the setup field that advertises the account's share for one scope.
    private func scopeField(accountID: String, connection: SharingConnection, scope: SharingScope) -> String {
        (accountID == connection.inviter.id ? "inviter_" : "invitee_") + scope.rawValue
    }

    /// Builds the deterministic root record ID for one connection scope generation.
    private func scopeRootID(connectionID: UUID, scope: SharingScope, generation: UUID) -> CKRecord.ID {
        CKRecord.ID(recordName: "scope-\(connectionID)-\(scope.rawValue)-\(generation)", zoneID: zoneID)
    }

    /// Saves the owner's control document and advertises its share URL in setup metadata.
    private func writeControl(_ document: SharingControlDocument, existing: CKRecord?, directory: Directory,
                              account: SharingIdentity) async throws {

        let id = CKRecord.ID(recordName: "control-\(directory.connectionID)", zoneID: zoneID)
        let record = existing ?? CKRecord(recordType: RecordType.control, recordID: id)
        record["connectionID"] = directory.connectionID.uuidString
        record["ownerID"] = account.id
        var document = document
        let name = displayName(account.id)
        if !name.isEmpty {
            if document.connection.inviter.id == account.id { document.connection.inviter.displayName = name }
            if document.connection.invitee.id == account.id { document.connection.invitee.displayName = name }
        }
        var publisherAuthority: CKRecord?
        if let publisher = try await optionalRecord(
            CKRecord.ID(recordName: "publisher", zoneID: zoneID),
            database: container.privateCloudDatabase
        ),
           let lease: SharingPublisherLease = try? decode(publisher, key: "payload"), lease.accountID == account.id {
            document.publisherGeneration = lease.generation
            publisher["lastControlUpdate"] = clock()
            publisherAuthority = publisher
        }
        try encode(document, into: record, key: "payload")
        var url: URL?
        if existing == nil {
            guard let peer = document.connection.peer(of: account.id) else { throw SharingError.wrongAccount }
            var authorities = publisherAuthority.map { [$0] } ?? []
            if directory.ownerID == account.id, let draft = directory.invitation {
                let guardRecord = try await invitationRecord(directory, draft: draft)
                guard !withdrawals.contains(directory.connectionID), draft.expiresAt > clock() else {
                    throw SharingError.proposalExpired
                }
                try encode(directory, into: guardRecord, key: "payload")
                authorities.append(guardRecord)
            }
            url = try await createShare(
                root: record,
                accountID: account.id,
                peerID: peer.id,
                permission: .readOnly,
                title: String(localized: "Sharing permissions"),
                authorities: authorities
            ).url
        } else {
            try await require(account.id)
            try await save([record] + (publisherAuthority.map { [$0] } ?? []), database: container.privateCloudDatabase)
            if let shareID = record.share?.recordID,
               let share = try await container.privateCloudDatabase.record(for: shareID) as? CKShare { url = share.url }
        }
        guard let url else { throw SharingError.unavailable }
        let setup = try await database(for: directory).record(for: directory.setupID)
        try await require(account.id)
        setup[controlField(accountID: account.id, connection: document.connection)] = url.absoluteString
        try await save([setup], database: database(for: directory))
    }
    /// The two read-only root kinds, with scope and consent generation kept together.
    private enum ExpectedRoot {
        case control
        case scope(SharingScope, generation: UUID)
    }

    /// Fetches and verifies the current participant and expected share root before returning the record.
    private func verifiedRoot(url: URL, expectedOwner: String, account: SharingIdentity,
                              connectionID: UUID, expectedRoot: ExpectedRoot) async throws -> CKRecord {

        let metadata = try await metadataWithRoot(for: url)
        guard metadata.containerIdentifier == Self.containerIdentifier,
              metadata.ownerIdentity.userRecordID?.recordName == expectedOwner,
              metadata.share.publicPermission == .none else { throw SharingError.wrongAccount }
        if case .scope(let scope, let generation) = expectedRoot {
            let rootName = scopeRootID(connectionID: connectionID, scope: scope, generation: generation).recordName
            let zone = CKRecordZone.ID(zoneName: zoneID.zoneName, ownerName: expectedOwner)
            if SharingAccess.confirmsRemoval(
                status: metadata.participantStatus,
                currentParticipant: metadata.share.currentUserParticipant?.userIdentity.userRecordID?.recordName,
                accountID: account.id, root: metadata.hierarchicalRootRecordID,
                expectedRoot: CKRecord.ID(recordName: rootName, zoneID: zone)
            ) { throw SharingError.scopeRevoked(connectionID: connectionID, scope: scope) }
        }
        guard isCurrentParticipant(metadata, account: account, permission: .readOnly)
        else { throw SharingError.wrongAccount }
        guard let preview = metadata.rootRecord,
              preview["connectionID"] as? String == connectionID.uuidString else { throw SharingError.invalidConnection }
        switch expectedRoot {
        case .scope(let scope, let generation):
            guard preview.recordType == RecordType.scope,
                  preview["scope"] as? String == scope.rawValue,
                  preview["generation"] as? String == generation.uuidString,
                  preview["senderID"] as? String == expectedOwner else { throw SharingError.staleGeneration }
        case .control:
            guard preview.recordType == RecordType.control,
                  preview["ownerID"] as? String == expectedOwner else { throw SharingError.invalidConnection }
        }
        let newlyAccepted = metadata.participantStatus != .accepted
        if newlyAccepted { _ = try await container.accept(metadata) }
        guard let rootID = metadata.hierarchicalRootRecordID else { throw SharingError.invalidConnection }
        try configureSubscriptions(accountID: account.id)
        if newlyAccepted || !(sharedReader?.records.contains(where: { $0.recordID == rootID }) ?? false) {
            try await sharedReader?.fetch()
        }
        let root = try await container.sharedCloudDatabase.record(for: rootID)
        guard root.share?.recordID == metadata.share.recordID else { throw SharingError.invalidConnection }
        return root
    }

    /// Checks the current participant's role, permission, status, and account record ID.
    private func isCurrentParticipant(_ metadata: CKShare.Metadata, account: SharingIdentity,
                                      permission: CKShare.ParticipantPermission) -> Bool {
        guard metadata.participantRole == .privateUser,
              metadata.participantPermission == permission,
              [.pending, .accepted].contains(metadata.participantStatus),
              let participant = metadata.share.currentUserParticipant,
              participant.role == .privateUser, participant.permission == permission,
              let name = participant.userIdentity.userRecordID?.recordName else { return false }
        // cloudkit may use this alias for the authenticated current participant
        // the alias does not identify an arbitrary peer
        return name == account.id || name == CKCurrentUserDefaultName
    }

    /// Fetches share metadata and the requested root fields through a checked continuation.
    private func metadataWithRoot(for url: URL) async throws -> CKShare.Metadata {

        try await withCheckedThrowingContinuation { continuation in
            let reply = MetadataReply(continuation)
            let operation = CKFetchShareMetadataOperation(shareURLs: [url])
            operation.shouldFetchRootRecord = true
            operation.rootRecordDesiredKeys = ["connectionID", "ownerID", "scope", "generation", "senderID"]
            operation.perShareMetadataResultBlock = { _, result in reply.finish(result) }
            operation.fetchShareMetadataResultBlock = { result in
                switch result {
                case .failure(let error): reply.finish(.failure(error))
                case .success: reply.finish(.failure(SharingError.unavailable))
                }
            }
            container.add(operation)
        }
    }

    /// Checks owner-controlled consent and reuses records already fetched by this resolve.
    private func controlRecords(directory: Directory, connection: SharingConnection,
                                account: SharingIdentity, setup suppliedSetup: CKRecord? = nil,
                                inviterControl: CKRecord? = nil) async throws -> [VerifiedControl] {

        let setup: CKRecord
        if let suppliedSetup { setup = suppliedSetup }
        else { setup = try await database(for: directory).record(for: directory.setupID) }
        var result: [VerifiedControl] = []
        for identity in [connection.inviter, connection.invitee] {
            let record: CKRecord
            if identity.id == connection.inviter.id, let inviterControl {
                record = inviterControl
            } else if identity.id == account.id {
                let id = CKRecord.ID(recordName: "control-\(connection.id)", zoneID: zoneID)
                guard let local = try await optionalRecord(id, database: container.privateCloudDatabase) else { continue }
                record = local
            } else {
                guard let raw = setup[controlField(accountID: identity.id, connection: connection)] as? String,
                      let url = URL(string: raw) else { continue }
                record = try await verifiedRoot(
                    url: url,
                    expectedOwner: identity.id,
                    account: account,
                    connectionID: connection.id,
                    expectedRoot: .control
                )
            }
            let doc: SharingControlDocument = try decode(record, key: "payload")
            guard record.recordType == RecordType.control,
                  record["ownerID"] as? String == identity.id,
                  record["connectionID"] as? String == directory.connectionID.uuidString,
                  doc.connection.id == directory.connectionID,
                  doc.connection.inviter.id == connection.inviter.id,
                  doc.connection.invitee.id == connection.invitee.id,
                  doc.connection.containerIdentifier == Self.containerIdentifier,
                  doc.events.allSatisfy({ $0.actorID == identity.id }) else { throw SharingError.invalidConnection }
            result.append(VerifiedControl(ownerID: identity.id, record: record, document: doc))
        }
        return result
    }
    /// Reconstructs connection state from owner-attested controls and the current publisher lease.
    private func resolve(_ directory: Directory, account: SharingIdentity) async throws -> SharingConnection? {

        try await resolveWithRetirements(directory, account: account)?.connection
    }

    private func resolveWithRetirements(
        _ directory: Directory, account: SharingIdentity
    ) async throws -> (connection: SharingConnection, retired: Set<SharingGrantKey>)? {
        guard let resolution = try await resolveControls(directory, account: account) else { return nil }
        var connection = resolution.connection
        // a new lease is authoritative before its control update completes
        if let publisher = try await optionalRecord(
            CKRecord.ID(recordName: "publisher", zoneID: zoneID),
            database: container.privateCloudDatabase
        ),
           let lease: SharingPublisherLease = try? decode(publisher, key: "payload"), lease.accountID == account.id {
            connection.publisherGenerations[account.id] = lease.generation
        }
        guard currentIdentity?.id == account.id else { throw SharingError.wrongAccount }
        if connection.removed { terminalRetirements[connection.id] = resolution.retired }
        connections[connection.id] = connection
        return (connection, resolution.retired)
    }

    /// Publication can use the same attested controls for validation and lease repair.
    private func resolveControls(
        _ directory: Directory, account: SharingIdentity
    ) async throws -> (connection: SharingConnection, controls: [VerifiedControl], retired: Set<SharingGrantKey>)? {
        // recover the initial identity tuple from the inviter's owned control
        let setup = try await database(for: directory).record(for: directory.setupID)
        let seed: CKRecord
        if directory.ownerID == account.id {
            let id = CKRecord.ID(recordName: "control-\(directory.connectionID)", zoneID: zoneID)
            guard let own = try await optionalRecord(id, database: container.privateCloudDatabase) else { return nil }
            seed = own
        } else {
            guard let raw = setup["inviterControl"] as? String, let url = URL(string: raw) else { return nil }
            seed = try await verifiedRoot(
                url: url,
                expectedOwner: directory.ownerID,
                account: account,
                connectionID: directory.connectionID,
                expectedRoot: .control
            )
        }
        let initial: SharingControlDocument = try decode(seed, key: "payload")
        guard initial.connection.id == directory.connectionID,
              initial.connection.inviter.id == directory.ownerID,
              initial.connection.peer(of: account.id) != nil,
              initial.connection.containerIdentifier == Self.containerIdentifier
        else { throw SharingError.invalidConnection }
        let controls = try await controlRecords(
            directory: directory,
            connection: initial.connection,
            account: account,
            setup: setup,
            inviterControl: seed
        )
        guard let resolution = try SharingControlLedger.replay(
            connectionID: directory.connectionID,
            containerIdentifier: Self.containerIdentifier,
            inviterID: directory.ownerID,
            accountID: account.id,
            controls: controls.map { SharingAttestedControl(ownerID: $0.ownerID, document: $0.document) }
        ) else { return nil }
        return (resolution.connection, controls, resolution.retired)
    }

    /// Returns nil for a missing item or zone and propagates other CloudKit errors.
    private func optionalRecord(_ id: CKRecord.ID, database: CKDatabase) async throws -> CKRecord? {
        do { return try await database.record(for: id) }
        catch let error as CKError where [.unknownItem, .zoneNotFound, .userDeletedZone].contains(error.code) { return nil }
    }

    @discardableResult
    /// Saves records atomically only if their server versions have not changed.
    private func save(_ records: [CKRecord], deleting: [CKRecord.ID] = [], database: CKDatabase) async throws -> [CKRecord] {

        let targetReader = reader(for: database)
        let result = try await database.modifyRecords(
            saving: records,
            deleting: deleting,
            savePolicy: .ifServerRecordUnchanged,
            atomically: true
        )
        let saved = try records.map { record in
            guard let result = result.saveResults[record.recordID] else { throw SharingError.unavailable }
            return try result.get()
        }
        for id in deleting {
            guard let deletion = result.deleteResults[id] else { throw SharingError.unavailable }
            try deletion.get()
        }
        try targetReader?.apply(saving: saved, deleting: deleting)
        return saved
    }
    /// Deletes record IDs in batches of 200 and propagates CloudKit errors.
    private func delete(_ ids: [CKRecord.ID], database: CKDatabase) async throws {

        let targetReader = reader(for: database)
        for start in stride(from: 0, to: ids.count, by: 200) {
            let batch = Array(ids[start..<min(start + 200, ids.count)])
            let result = try await database.modifyRecords(
                saving: [],
                deleting: batch,
                atomically: true
            )
            for id in batch {
                guard let deletion = result.deleteResults[id] else { throw SharingError.unavailable }
                try deletion.get()
            }
            try targetReader?.apply(deleting: batch)
        }
    }
    /// Reads the incremental raw cache. Callers still verify live authority and consent.
    private func allRecords(in zone: CKRecordZone.ID, database: CKDatabase) async throws -> [CKRecord] {
        guard let account = currentIdentity else { throw SharingError.accountUnavailable }
        try configureSubscriptions(accountID: account.id)
        guard let reader = reader(for: database) else { throw SharingError.unavailable }
        if !reader.hasFetched { try await reader.fetch() }
        return try reader.records(in: zone)
    }
    /// Encodes a value as UTF-8 JSON in an encrypted record field.
    private func encode<T: Encodable>(_ value: T, into record: CKRecord, key: String) throws {
        record.encryptedValues[key] = String(decoding: try encoder.encode(value), as: UTF8.self)
    }

    /// Decodes a UTF-8 JSON value from an encrypted record field.
    private func decode<T: Decodable>(_ record: CKRecord, key: String) throws -> T {
        guard let payload = record.encryptedValues[key] as? String else { throw SharingError.invalidConnection }
        return try decoder.decode(T.self, from: Data(payload.utf8))
    }

    /// One-shot bridge from CloudKit metadata callbacks to an async continuation.
    private final class MetadataReply: @unchecked Sendable {

        /// Lock that protects the pending continuation from duplicate callbacks.
        private let lock = NSLock()

        /// Continuation resumed by the first metadata result callback.
        private var continuation: CheckedContinuation<CKShare.Metadata, Error>?

        init(_ continuation: CheckedContinuation<CKShare.Metadata, Error>) { self.continuation = continuation }

        /// Resumes the continuation once and ignores later callback results.
        func finish(_ result: Result<CKShare.Metadata, Error>) {

            lock.lock()
            let pending = continuation
            continuation = nil
            lock.unlock()
            pending?.resume(with: result)
        }

    }
}

extension CloudKitSharingTransport {

    /// Local pointer to a setup share and its private invitation draft.
    private struct Directory: Codable {

        /// Connection identifier used by the sharing model.
        var connectionID: UUID

        /// CloudKit root record for the setup share.
        var setupID: CKRecord.ID

        /// Account that owns the setup share.
        var ownerID: String

        /// Original email invitation choices while binding is pending.
        var invitation: InvitationDraft?
        var retired = false

        /// Field names used by the private directory payload.
        private enum CodingKeys: String, CodingKey {

            /// Connection identifier field.
            case connectionID

            /// Setup root record name field.
            case recordName

            /// Setup root zone name field.
            case zoneName

            /// Setup root zone owner field.
            case zoneOwnerName

            /// Setup share owner field.
            case ownerID

            /// Original invitation draft field.
            case invitation, retired

        }

        init(connectionID: UUID, setupID: CKRecord.ID, ownerID: String) {
            self.connectionID = connectionID; self.setupID = setupID; self.ownerID = ownerID
        }

        /// Decodes the setup record ID from its record and zone fields.
        init(from decoder: Decoder) throws {

            let c = try decoder.container(keyedBy: CodingKeys.self)
            connectionID = try c.decode(UUID.self, forKey: .connectionID)
            ownerID = try c.decode(String.self, forKey: .ownerID)
            retired = try c.decodeIfPresent(Bool.self, forKey: .retired) ?? false
            invitation = try c.decodeIfPresent(InvitationDraft.self, forKey: .invitation)
            setupID = CKRecord.ID(
                recordName: try c.decode(String.self, forKey: .recordName),
                zoneID: CKRecordZone.ID(
                    zoneName: try c.decode(String.self, forKey: .zoneName),
                    ownerName: try c.decode(String.self, forKey: .zoneOwnerName)
                )
            )
        }

        /// Encodes the setup record ID as separate record and zone fields.
        func encode(to encoder: Encoder) throws {

            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(connectionID, forKey: .connectionID)
            try c.encode(ownerID, forKey: .ownerID)
            try c.encode(setupID.recordName, forKey: .recordName)
            try c.encode(setupID.zoneID.zoneName, forKey: .zoneName)
            try c.encode(setupID.zoneID.ownerName, forKey: .zoneOwnerName)
            if retired { try c.encode(true, forKey: .retired) }
            try c.encodeIfPresent(invitation, forKey: .invitation)
        }

    }

    /// Scope choices and recipient binding for a private setup invitation.
    private struct InvitationDraft: Codable {

        /// Display label retained for invitations created before native recipient selection.
        var name: String? = nil

        /// Scopes selected by the inviter.
        var scopes: Set<SharingScope>

        /// Recipient identifier verified from the owner's saved private share.
        var participantID: String? = nil

        /// Set only when a separate, live control verifies the same peer.
        var duplicateOf: UUID? = nil

        /// Proposal ID used after the participant accepts the setup share.
        var proposalID: UUID

        /// Mutation ID used to store the initial consent proposal.
        var mutationID: UUID

        /// Time the inviter created this draft.
        var createdAt: Date

        /// Time after which the inviter can no longer bind this draft.
        var expiresAt: Date

        /// Native delivery cannot prove that the recipient opened the message.
        func presentation(id: UUID, hasRecipient: Bool) -> SharingPendingInvitation {
            SharingPendingInvitation(
                id: id,
                stage: .outgoing(
                    name: name,
                    scopes: scopes,
                    createdAt: createdAt,
                    expiresAt: expiresAt,
                    hasRecipient: hasRecipient
                )
            )
        }

    }

    /// CloudKit record paired with the decoded owner-controlled document.
    private struct VerifiedControl {

        /// Account that owns this control record.
        var ownerID: String

        /// CloudKit record used for writes or share verification.
        var record: CKRecord

        /// Decoded consent events and provisioning receipts.
        var document: SharingControlDocument

    }

    /// CloudKit record type names used by this transport.
    private enum RecordType {

        /// Record type for invitation discovery roots.
        static let setup = "CountSharingSetup"

        /// Record type for owner-controlled consent records.
        static let control = "CountSharingControl"

        /// Record type for scope roots that hold calorie cards.
        static let scope = "CountSharingScope"

        /// Record type for shared calorie card payloads.
        static let card = "CountSharingCard"

        /// Record type for the current device's publisher lease.
        static let publisher = "CountSharingPublisher"

        /// Record type for this account's private invitation directory.
        static let directory = "CountSharingDirectory"

    }

}

/// Pending first-joiner shares have a participant-specific URL and no account ID yet.
/// This exception applies only to empty setup shares, never to controls or calorie records.
enum SharingSetupLink {
    static func isSupported(_ url: URL) -> Bool {
        url.scheme == "https" && normalized(url).host == "icloud.com"
            && url.user == nil && url.password == nil && url.port == nil
    }

    static func normalized(_ url: URL) -> URL {
        var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        if let host = components?.host?.lowercased(), host == "www.icloud.com" || host == "icloud.com" {
            components?.host = "icloud.com"
        }
        return components?.url ?? url
    }

    static func oneTimeURL(for metadata: CKShare.Metadata) -> URL? {
        guard metadata.participantStatus == .pending,
              let participant = metadata.share.currentUserParticipant else { return nil }
        if #available(iOS 26, *) {
            return metadata.share.oneTimeURL(for: participant.participantID)
        }
        if #available(iOS 18, *) {
            // The public Objective-C API predates the Swift overlay.
            return metadata.share.__oneTimeURL(forParticipantID: participant.participantID)
        }
        return nil
    }

    static func url(for metadata: CKShare.Metadata) -> URL? {
        guard metadata.containerIdentifier == CloudKitSharingTransport.containerIdentifier,
              metadata.share.publicPermission == .none else { return nil }
        return oneTimeURL(for: metadata) ?? metadata.share.url
    }

    static func matchesAccount(_ identity: String?, accountID: String) -> Bool {
        identity == accountID || identity == CKCurrentUserDefaultName
    }

    static func canImport(status: CKShare.ParticipantAcceptanceStatus, identity: String?,
                          accountID: String, url: URL, oneTimeURL: URL?) -> Bool {
        guard status == .pending || status == .accepted else { return false }
        if let identity { return matchesAccount(identity, accountID: accountID) }
        guard status == .pending, let oneTimeURL else { return false }
        return normalized(oneTimeURL) == normalized(url)
    }
}

@MainActor
/// One invitation whose metadata is created once, on demand, for native delivery.
final class SharingCloudInvitation: Identifiable {

    static var previewTitle: String {
        String(localized: "Count.kcal invitation", comment: "Title of the native sharing invitation preview.")
    }

    static let previewIcon: UIImage? = {
        let icons = Bundle.main.object(forInfoDictionaryKey: "CFBundleIcons") as? [String: Any]
        let primaryIcon = icons?["CFBundlePrimaryIcon"] as? [String: Any]
        let files = primaryIcon?["CFBundleIconFiles"] as? [String]
        return files?.last.flatMap { UIImage(named: $0) } ?? UIImage(named: "icon")
    }()

    /// Stable connection identifier for this invitation.
    let id: UUID

    /// Saved metadata share, or nil before the system requests preparation.
    private(set) var share: CKShare?

    /// CloudKit container that owns the share.
    let container: CKContainer

    private let preparation: (() async throws -> CKShare)?
    private var preparationTask: Task<CKShare, Error>?
    private var closed = false
    private(set) var started = false

    /// Close the provider synchronously. A previously started save can still finish.
    func close() { closed = true }

    @discardableResult
    func waitForPreparation() async -> Bool {
        if let preparationTask { return (try? await preparationTask.value) != nil }
        return share != nil
    }

    init(id: UUID, share: CKShare, container: CKContainer) {
        self.id = id
        self.share = share
        self.container = container
        preparation = nil
    }

    init(id: UUID, container: CKContainer, preparation: @escaping () async throws -> CKShare) {
        self.id = id
        self.container = container
        self.preparation = preparation
    }

    /// Coalesces preparation callbacks and permits retry after a failed save.
    func prepareShare() async throws -> CKShare {

        if let share { return share }
        if let preparationTask { return try await preparationTask.value }
        guard !closed, let preparation else { throw SharingError.invalidConnection }
        started = true
        SharingDiagnostics.log.notice("Invitation preparation started")
        let task = Task { try await preparation() }
        preparationTask = task
        defer { preparationTask = nil }
        let share = try await task.value
        self.share = share
        SharingDiagnostics.log.notice("Invitation metadata saved")
        return share
    }

    /// Checks one private recipient before the owner applies the fixed setup permission.
    static func recipient(
        in participants: [CKShare.Participant],
        publicPermission: CKShare.ParticipantPermission,
        expectedID: String?
    ) throws -> CKShare.Participant? {

        guard publicPermission == .none else { throw SharingError.invalidConnection }
        let peers = participants.filter { $0.role != .owner }
        guard peers.count <= 1 else { throw SharingError.multipleRecipients }
        guard let peer = peers.first else { return nil }
        guard peer.role == .privateUser, [.readOnly, .readWrite].contains(peer.permission)
            else { throw SharingError.wrongAccount }
        if let expectedID {
            guard peer.participantID == expectedID else { throw SharingError.wrongAccount }
        }
        return peer
    }

}
