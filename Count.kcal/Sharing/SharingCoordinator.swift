import Foundation
import Observation
import OSLog

/// Event times and origin only. Never log links, users, permissions, record keys or health data.
enum SharingDiagnostics {
    static let log = Logger(subsystem: "com.count.kcal.app", category: "SharingSync")
}

@MainActor @Observable
/// Account-scoped coordinator for UI state and durable consent work.
final class SharingCoordinator {

    /// Verified account state used by sharing actions.
    private(set) var accountStatus: SharingAccountStatus = .uncertain

    /// Account identity last verified by the transport.
    private(set) var identity: SharingIdentity?

    /// Persisted connections, snapshots, and durable operations.
    private(set) var state = SharingLocalState()

    /// Error from the latest coordinator refresh.
    private(set) var lastError: String?

    /// Underlying failure retained for silent retry scheduling.
    private(set) var refreshFailure: Error?

    /// Identifier of this publishing device.
    let deviceID: UUID

    /// CloudKit container expected by this coordinator.
    let containerIdentifier: String

    /// Local database for this account's sharing state.
    @ObservationIgnored private let store: SharingStore

    /// Service used for account, consent, and snapshot operations.
    @ObservationIgnored private let transport: any SharingTransport

    /// Clock used for consent and date-window checks.
    @ObservationIgnored private let clock: () -> Date

    /// Generation that rejects work started for a prior account.
    @ObservationIgnored private var accountEpoch = 0

    /// Restored connections stay cold until this transport actually discovers them.
    @ObservationIgnored private var undiscoveredConnections: Set<UUID> = []

    /// Sequence that rejects older account-status responses.
    @ObservationIgnored private var verificationSequence = 0

    /// Sequence that rejects older publisher-lease claims.
    @ObservationIgnored private var publisherSequence = 0

    /// Whether another refresh arrived during the active pass.
    @ObservationIgnored private var refreshAgain = false

    /// Shared refresh task whose lifetime does not depend on a requesting view.
    private var refreshTask: Task<Void, Never>?

    init(
        store: SharingStore,
        transport: any SharingTransport,
        containerIdentifier: String = "iCloud.com.count.kcal.app",
        deviceID: UUID = UUID(),
        clock: @escaping () -> Date = { .now }
    ) {
        self.store = store
        self.transport = transport
        self.containerIdentifier = containerIdentifier
        self.deviceID = deviceID
        self.clock = clock
    }

    /// Shares active reads and repeats only after an explicit invalidation.
    func refresh(_ request: SharingRefresh = .current) async {
        if let refreshTask {
            if request == .changed { refreshAgain = true }
            await refreshTask.value
            return
        }
        refreshAgain = false
        let task = Task {
            defer { refreshTask = nil }
            while true {
                await performRefresh()
                guard refreshAgain else { return }
                refreshAgain = false
            }
        }
        refreshTask = task
        await task.value
    }

    /// Whether an incoming read is in progress, including invitation discovery.
    var isRefreshing: Bool { refreshTask != nil }

    /// Connections that have not been removed.
    var connections: [SharingConnection] { state.connections.filter { !$0.removed } }

    /// Share removals that still need transport confirmation.
    var pendingRevocations: [SharingRevocation] { state.pendingRevocations }

    /// Cached snapshots that still pass consent and date checks.
    var cachedSnapshots: [SharedSnapshotEnvelope] { state.snapshots.filter { canDisplay($0) } }

    /// Whether local state names this device as the stored identity's publisher.
    var isPublisher: Bool { state.publisherLease?.deviceID == deviceID && identity?.id == state.publisherLease?.accountID }

    /// Verifies the account and discards state from other accounts.
    func verifyAccount() async {

        verificationSequence += 1
        let verification = verificationSequence
        var confirmedSignOut = false
        do {
            let status = try await transport.accountStatus()
            guard verification == verificationSequence else { return }
            switch status {
                case .uncertain:
                    accountStatus = .uncertain
                    purgeExpiredCache()
                case .signedOut:
                    confirmedSignOut = true
                    accountEpoch += 1
                    identity = nil
                    undiscoveredConnections = []
                    state = SharingLocalState()
                    accountStatus = .signedOut
                    try store.clearOtherAccounts(keeping: nil)
                case .available(let account):
                    if identity?.id != account.id {
                        var restored: SharingLocalState
                        do {
                            try store.clearOtherAccounts(keeping: account.id)
                            restored = try store.load(accountID: account.id)
                        } catch {
                            // The previous account is no longer current. Never give an empty
                            // replacement state a persistence key for the unreadable row.
                            accountEpoch += 1
                            identity = nil
                            undiscoveredConnections = []
                            state = SharingLocalState()
                            throw error
                        }
                        accountEpoch += 1
                        restored.publisherLease = nil
                        undiscoveredConnections = Set(restored.connections.map(\.id))
                        identity = account
                        state = restored
                        for envelope in state.snapshots { observeSenderCalendar(envelope) }
                    } else {
                        identity = account
                        try store.clearOtherAccounts(keeping: account.id)
                    }
                    invitationTransport?.restoreInvitations(from: state, accountID: account.id)
                    accountStatus = .available(account)
                    do { try retireConfirmedDownloads(account: account) }
                    catch { SharingDiagnostics.log.error("Download cache cleanup deferred until next verification") }
                    let epoch = accountEpoch
                    let publisher = publisherSequence
                    let lease = try await transport.publisherLease(account: account, deviceID: deviceID)
                    guard verification == verificationSequence, isCurrent(account, epoch: epoch) else { return }
                    guard lease == nil || (lease?.accountID == account.id && lease?.deviceID == deviceID)
                        else { throw SharingError.wrongAccount }
                    if publisher == publisherSequence { state.publisherLease = lease }
                    _ = try retireObsoleteGrants(account: account)
                    purgeExpiredCache()
            }
            lastError = nil
            refreshFailure = nil
        } catch {
            guard verification == verificationSequence else { return }
            accountStatus = confirmedSignOut ? .signedOut : .uncertain
            refreshFailure = error
            lastError = SharingError.message(for: error)
            purgeExpiredCache()
        }
    }

    @discardableResult
    /// Queues a proposal to share the selected scopes with a peer.
    func propose(to peer: SharingIdentity, scopes: Set<SharingScope> = [.today]) async throws -> UUID {

        guard let account = verifiedAccount else { throw SharingError.accountUnavailable }
        guard peer.id != account.id, !peer.id.isEmpty, !scopes.isEmpty, scopes.isSubset(of: Set(SharingScope.allCases)),
              !connections.contains(where: { $0.peer(of: account.id)?.id == peer.id && $0.blocksNewInvitation })
            else { throw SharingError.invalidConnection }
        let connection = SharingConnection(
            id: UUID(),
            containerIdentifier: containerIdentifier,
            inviter: account,
            invitee: peer
        )
        let proposal = makeProposal(connection: connection, scopes: scopes, account: account)
        try enqueue(connection: connection, action: .propose(proposal), account: account)
        await refresh(.changed)
        return connection.id
    }

    /// Previews can drive the consent UI, never the ledger, publisher or Watch.
    var invitationPreviews: [SharingConnection] {
        guard let account = identity else { return [] }
        var seen = Set<String>()
        let pending = state.pendingInvitations.sorted {
            state.invitationReplies[$0.id]?.accept == true && state.invitationReplies[$1.id]?.accept != true
        }
        return pending.compactMap { item in
            guard state.invitationReplies[item.id]?.accept != false, let preview = item.preview, preview.proposal.recipientID == account.id,
                  preview.proposal.expiresAt > clock(),
                  !state.connections.contains(where: { $0.id == item.id }),
                  !hasOtherConnection(id: item.id, owner: preview.proposal.proposerID, account: account),
                  seen.insert(preview.proposal.proposerID).inserted else { return nil }
            return preview.review(id: item.id, container: containerIdentifier, recipient: account)
        }
    }

    private func hasOtherConnection(id: UUID, owner: String, account: SharingIdentity) -> Bool {
        connections.contains { $0.blocksInvitation(id: id, owner: account.id, peer: owner, now: clock()) }
    }

    var incomingRequests: [SharingConnection] {
        guard let account = verifiedAccount else { return [] }
        return connections.filter { $0.proposal?.recipientID == account.id }
            + invitationPreviews.filter { state.invitationReplies[$0.id] == nil }
    }

    var acceptedPreviews: [SharingConnection] {
        invitationPreviews.filter { state.invitationReplies[$0.id]?.accept == true }
    }

    /// A reply is local until a matching proposal arrives from the owner's control.
    func reply(to reviewed: SharingConnection, accept: Bool) throws {
        guard let account = verifiedAccount, let proposal = reviewed.proposal,
              proposal.recipientID == account.id, proposal.expiresAt > clock(),
              incomingRequests.contains(where: { $0.id == reviewed.id && $0.proposal == proposal })
        else { throw SharingError.invalidProposal }
        if connections.contains(where: { $0.id == reviewed.id }) {
            if accept { try enqueueAcceptance(connectionID: reviewed.id, proposalID: proposal.id) }
            else { try enqueueDecline(connectionID: reviewed.id, proposalID: proposal.id) }
            return
        }
        try saveReply(id: reviewed.id, proposal: proposal, accept: accept, account: account)
    }

    func cancelReply(to reviewed: SharingConnection) throws {
        guard let account = identity, let proposal = reviewed.proposal,
              proposal.recipientID == account.id,
              state.invitationReplies[reviewed.id] == SharingInvitationReply(proposal: proposal, accept: true)
        else { throw SharingError.invalidProposal }
        try saveReply(id: reviewed.id, proposal: proposal, accept: false, account: account)
    }

    private func saveReply(id: UUID, proposal: SharingProposal, accept: Bool, account: SharingIdentity) throws {
        var updated = state
        updated.invitationReplies[id] = SharingInvitationReply(proposal: proposal, accept: accept)
        try store.save(updated, accountID: account.id)
        state = updated
    }

    private func reconcileReplies(_ discovery: SharingDiscovery, account: SharingIdentity) throws {
        for id in discovery.withdrawnInvitations { state.invitationReplies[id] = nil }
        for remote in discovery.connections {
            let id = remote.id
            guard let reply = state.invitationReplies[id], !discovery.unverified.contains(id) else { continue }
            let prior = state
            state.invitationReplies[id] = nil
            guard valid(remote, account: account), !remote.removed, !remote.hasAcceptedSharing,
                  remote.invitee.id == account.id, remote.inviter.id == reply.proposal.proposerID,
                  remote.proposal == reply.proposal, reply.proposal.recipientID == account.id,
                  reply.proposal.expiresAt > clock(), connections.contains(remote),
                  !hasOtherConnection(id: id, owner: remote.inviter.id, account: account)
            else { continue }
            let action: SharingConsentAction = reply.accept ? .accept(proposalID: reply.proposal.id)
                : .decline(proposalID: reply.proposal.id)
            do { try enqueue(connection: remote, action: action, account: account) }
            catch {
                state = prior
                throw error
            }
            refreshAgain = true
        }
    }

    /// Queues the recipient's acceptance of a proposal.
    func accept(connectionID: UUID, proposalID: UUID) async throws {
        try enqueueAcceptance(connectionID: connectionID, proposalID: proposalID)
        await refresh(.changed)
    }

    /// Persists consent before publisher setup or network work.
    func enqueueAcceptance(connectionID: UUID, proposalID: UUID) throws {
        let (connection, account) = try context(connectionID)
        guard let proposal = connection.proposal, proposal.scopes.isSubset(of: Set(SharingScope.allCases))
            else { throw SharingError.invalidProposal }
        try enqueue(connection: connection, action: .accept(proposalID: proposalID), account: account)
    }

    /// Queues the recipient's rejection of a proposal.
    func decline(connectionID: UUID, proposalID: UUID) async throws {
        try enqueueDecline(connectionID: connectionID, proposalID: proposalID)
        await refresh(.changed)
    }

    /// Persists rejection before any network work.
    func enqueueDecline(connectionID: UUID, proposalID: UUID) throws {
        let (connection, account) = try context(connectionID)
        try enqueue(connection: connection, action: .decline(proposalID: proposalID), account: account)
    }

    private var invitationTransport: (any SharingInvitationTransport)? {
        transport as? any SharingInvitationTransport
    }

    /// Capture the account and recipients of the confirmation. Later invitations are independent.
    struct OutgoingInvitations: Equatable {
        let accountID: String
        var drafts: Set<UUID> = []
        var proposals: [UUID: UUID] = [:]
        var isEmpty: Bool { drafts.isEmpty && proposals.isEmpty }
    }

    var outgoingInvitations: OutgoingInvitations? {
        guard let account = identity else { return nil }
        var batch = OutgoingInvitations(accountID: account.id)
        let now = clock()
        for invitation in state.pendingInvitations {
            guard case .outgoing(_, _, _, let expiry, _) = invitation.stage, expiry > now,
                  !state.invitationWithdrawals.contains(invitation.id),
                  !state.connections.contains(where: { $0.id == invitation.id }) else { continue }
            batch.drafts.insert(invitation.id)
        }
        for connection in connections {
            if let proposal = connection.withdrawableInvitation(for: account.id), proposal.expiresAt > now {
                batch.proposals[connection.id] = proposal.id
            }
        }
        return batch.isEmpty ? nil : batch
    }

    /// Commit both stages together before starting any network work. A draft may have
    /// advanced to a first proposal while the dialog was open, or been accepted already.
    func enqueueInvitationCancellations(_ confirmed: OutgoingInvitations) throws {
        guard identity?.id == confirmed.accountID else { throw SharingError.wrongAccount }
        guard let current = outgoingInvitations else { return }
        var updated = state
        updated.invitationWithdrawals.formUnion(current.drafts.intersection(confirmed.drafts))
        let now = clock()
        for index in updated.connections.indices {
            let connection = updated.connections[index]
            guard let id = current.proposals[connection.id],
                  confirmed.proposals[connection.id] == id || confirmed.drafts.contains(connection.id) else { continue }
            let mutation = SharingConsentMutation(
                id: UUID(), connection: connection, actorID: confirmed.accountID,
                expectedRevision: connection.revision, action: .cancel(proposalID: id), createdAt: now
            )
            updated.connections[index] = try SharingConsent.applying(mutation, to: connection, now: now)
            updated.pendingMutations.append(mutation)
        }
        try store.save(updated, accountID: confirmed.accountID)
        state = updated
        invitationTransport?.restoreInvitations(from: state, accountID: confirmed.accountID)
    }

    /// Update the account cache after native preparation or an incremental CloudKit pass.
    func cacheInvitations() {
        guard let invitationTransport, let identity, invitationTransport.invitationAccountID == identity.id else { return }
        let now = clock()
        let pending = invitationTransport.pendingInvitations.filter { ($0.expiresAt ?? .distantFuture) > now }
        guard state.pendingInvitations != pending else { return }
        state.pendingInvitations = pending
        try? persist()
    }

    /// Queues the inviter's cancellation of a proposal.
    func cancel(connectionID: UUID, proposalID: UUID) async throws {
        try enqueueCancellation(connectionID: connectionID, proposalID: proposalID)
        await refresh(.changed)
    }

    /// Persists cancellation before any network work.
    func enqueueCancellation(connectionID: UUID, proposalID: UUID) throws {
        let (connection, account) = try context(connectionID)
        try enqueue(connection: connection, action: .cancel(proposalID: proposalID), account: account)
    }

    /// Remove first, then request additions against the reduced revision.
    func changeScopes(connectionID: UUID, to scopes: Set<SharingScope>) async throws {
        try enqueueScopeChange(connectionID: connectionID, to: scopes)
        await refresh(.changed)
    }

    /// Persists the reduced grant and requested addition without waiting for iCloud.
    func enqueueScopeChange(connectionID: UUID, to scopes: Set<SharingScope>) throws {
        guard scopes.isSubset(of: Set(SharingScope.allCases)) else { throw SharingError.invalidProposal }
        var (connection, account) = try context(connectionID)
        let retained = connection.scopes.intersection(scopes)
        if retained != connection.scopes || (connection.proposal != nil && scopes.isSubset(of: connection.scopes)) {
            SharingDiagnostics.log.notice("Local permission edit queued")
            try enqueueReduction(connection: connection, to: retained, account: account, removing: false)
            connection = try context(connectionID).0
        }
        if !scopes.subtracting(connection.scopes).isEmpty {
            try enqueue(
                connection: connection,
                action: .propose(makeProposal(connection: connection, scopes: scopes, account: account)),
                account: account
            )
        }
    }

    /// Hides the connection locally and queues both revocation directions.
    func remove(connectionID: UUID) async throws {
        try enqueueRemoval(connectionID: connectionID)
        await refresh(.changed)
    }

    /// Hides the person and persists access removal before any network work.
    func enqueueRemoval(connectionID: UUID) throws {
        let (connection, account) = try context(connectionID)
        SharingDiagnostics.log.notice("Local removal queued")
        try enqueueReduction(connection: connection, to: [], account: account, removing: true)
    }

    /// Retries pending sharing work through a refresh.
    func retry() async { await refresh(.changed) }

    /// Claims the publisher lease for this device and records its generation.
    func takeOverPublisher() async throws {

        try await claimPublisher(.replaceExisting)
    }

    /// Selects this iPhone for first use without replacing another publishing device.
    func preparePublisher() async throws {
        try await claimPublisher(.ifUnclaimed)
    }

    /// Successful reads may publish independently. Failed reads supply no snapshot.
    func publish(snapshot: CalorieCardSnapshot) async throws {
        try await publish(snapshots: [snapshot])
    }

    /// Every publication opportunity also retries retention maintenance, including
    /// opportunities where no read succeeded or every upload failed.
    func publish(snapshots: [CalorieCardSnapshot], streakSnapshot: CalorieCardSnapshot? = nil) async throws {

        let (account, lease, epoch) = try publicationContext()
        var firstError: Error?
        let now = clock()
        var days: [String: CalorieCardSnapshot] = [:]
        for var snapshot in snapshots {
            if let streakSnapshot { snapshot.streak = streakSnapshot.streak }
            guard snapshot.isSupported else {
                firstError = firstError ?? SharingError.unsupportedSchema
                continue
            }
            if let prior = days[snapshot.senderLocalDate], prior.capturedAt > snapshot.capturedAt { continue }
            days[snapshot.senderLocalDate] = snapshot
        }
        var today = days.values.filter { SharingDateWindow.permits($0.withoutGoalInformation(), scope: .today, now: now) }
        let history = days.values.filter { SharingDateWindow.permits($0.withoutGoalInformation(), scope: .history, now: now) }
        let goalsOnly = today.isEmpty
        if goalsOnly, let streakSnapshot {
            if streakSnapshot.isSupported { today = [streakSnapshot] }
            else { firstError = firstError ?? SharingError.unsupportedSchema }
        }

        // Prioritize Today across all peers. A failed peer or historical upload
        // cannot block another peer's current card. Re-read grants after each await.
        for (window, onlyGoals) in [(today, goalsOnly), (history, false)] where !window.isEmpty {
            for id in state.connections.map(\.id) {
                try requirePublicationAuthority(account: account, lease: lease, epoch: epoch)
                guard let connection = state.connections.first(where: { $0.id == id && !$0.removed }) else { continue }
                let batch = window.flatMap {
                    envelopes(for: $0, connection: connection, account: account, lease: lease,
                              goalsOnly: onlyGoals)
                }
                guard !batch.isEmpty else { continue }
                guard connection.publisherGenerations[account.id] == lease.generation
                else { throw SharingError.publisherNotOwned }
                do {
                    try await transport.publish(batch)
                } catch {
                    try requirePublicationAuthority(account: account, lease: lease, epoch: epoch)
                    if Self.isAuthorityFailure(error) { throw error }
                    firstError = firstError ?? error
                }
            }
        }
        try requirePublicationAuthority(account: account, lease: lease, epoch: epoch)
        do {
            try await cleanupPublishedWindow()
        } catch {
            try requirePublicationAuthority(account: account, lease: lease, epoch: epoch)
            if Self.isAuthorityFailure(error) { throw error }
            firstError = firstError ?? error
        }
        if let firstError { throw firstError }
    }

    /// Local pending state survives ordinary failures. The adapter checks the same
    /// lease atomically with its deletion batches, including after delayed work.
    func cleanupPublishedWindow() async throws {

        let (account, lease, epoch) = try publicationContext()
        state.cleanupPending = true
        try persist()
        try await transport.cleanup(account: account, lease: lease, now: clock())
        try requirePublicationAuthority(account: account, lease: lease, epoch: epoch)
        state.cleanupPending = false
        try persist()
    }

    /// Returns snapshots that remain valid for the connection and scope.
    func snapshots(connectionID: UUID, scope: SharingScope) -> [SharedSnapshotEnvelope] {

        // Validate only this connection's requested cards and goal overlays, once
        // per read. Revalidating the entire cache for every history card makes
        // watch synchronization and view evaluation grow quadratically.
        let includesGoals = scope == .today || scope == .history
        let valid = state.snapshots.filter {
            $0.connectionID == connectionID
                && ($0.scope == scope || (includesGoals && $0.scope == .goals))
                && canDisplay($0)
        }
        let raw = valid.filter { $0.scope == scope }
        let snapshots = raw.map { envelope in
            guard scope == .today || scope == .history else { return envelope }
            var display = envelope
            display.snapshot = envelope.snapshot.withoutGoalInformation()
            let dailyGoal = valid.first {
                guard $0.scope == .goals else { return false }
                return $0.snapshot.senderLocalDate == envelope.snapshot.senderLocalDate
            }
            if let dailyGoal {
                display.snapshot = display.snapshot.displayingGoalInformation(from: dailyGoal.snapshot)
            }
            return display
        }
        if scope == .today {
            return Array(snapshots.sorted { $0.snapshot.capturedAt > $1.snapshot.capturedAt }.prefix(1))
        }
        return snapshots.sorted { $0.snapshot.senderLocalDate > $1.snapshot.senderLocalDate }
    }

    /// The card represented by both the overview and the detail's update label.
    func summarySnapshot(connectionID: UUID) -> CalorieCardSnapshot? {
        guard let connection = connections.first(where: { $0.id == connectionID }) else { return nil }
        let scope: SharingScope = connection.scopes.contains(.today) ? .today : .history
        return snapshots(connectionID: connectionID, scope: scope).first?.snapshot
    }

    /// Presentation only. Consent and first delivery are separate events.
    enum CardStatus: Equatable {
        case noCards
        case settingUp
        case temporarilyUnavailable
        case unavailable
        case current(Date)
        case previousDay(Date, days: Int)

        var previousDays: Int? {
            if case .previousDay(_, let days) = self { return days }
            return nil
        }

        var timestamp: Date? {
            switch self {
            case .current(let date), .previousDay(let date, _): date
            default: nil
            }
        }
    }

    func cardStatus(for connection: SharingConnection, snapshot: CalorieCardSnapshot?) -> CardStatus {
        if let snapshot { return snapshot.isSupported ? .current(snapshot.capturedAt) : .unavailable }
        let scopes = connection.displayScopes
        guard !scopes.isDisjoint(with: [.today, .history]) else { return .noCards }
        if !connection.hasAcceptedSharing { return .settingUp }
        let primary: SharingScope = scopes.contains(.today) ? .today : .history
        guard let grant = connection.grants.first(where: { $0.scope == primary }) else { return .unavailable }
        let key = SharingGrantKey(connection.id, grant)
        guard !state.unverifiedGrants.contains(key) else { return .temporarilyUnavailable }
        guard primary == .today, let date = state.lastTodayUpdates[key] else { return .settingUp }
        guard connection.isReady(.today),
              let days = SharingDateWindow.previousDayCount(
                since: date, now: clock(), timeZone: senderMetadata(connectionID: connection.id)?.timeZoneIdentifier
              ) else { return .unavailable }
        return .previousDay(date, days: days)
    }

    /// Avoid revealing the order in which name color, streak and calories arrive.
    func hidesInitialDecorations(for connection: SharingConnection, status: CardStatus) -> Bool {
        guard status == .settingUp, connection.firstAcceptedAt == connection.sharingStartedAt,
              Set(connection.grants.map(\.generation)).count <= 1 else { return false }
        return true
    }

    func cardStatus(connectionID: UUID) -> CardStatus {
        guard let connection = connections.first(where: { $0.id == connectionID }) else { return .noCards }
        return cardStatus(for: connection, snapshot: summarySnapshot(connectionID: connectionID))
    }

    func summaryUpdatedAt(connectionID: UUID) -> Date? {
        cardStatus(connectionID: connectionID).timestamp
    }

    /// Full sender count is available only through its own current consent grant.
    func streak(connectionID: UUID) -> CalorieCardSnapshot.StreakSummary? {
        snapshots(connectionID: connectionID, scope: .goals).first {
            let zone = senderMetadata(connectionID: connectionID).flatMap { TimeZone(identifier: $0.timeZoneIdentifier) }
                ?? $0.snapshot.senderCalendar.timeZone
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = zone
            return $0.snapshot.senderLocalDate == CalorieCardSnapshot.localDate(for: clock(), calendar: calendar)
        }?.snapshot.streak
    }

    /// Last trusted update metadata remains available while sharing is active.
    func senderMetadata(connectionID: UUID) -> SharingSenderCalendar? {
        guard let identity,
              let connection = connections.first(where: { $0.id == connectionID }),
              connection.grants.contains(where: {
                  !state.unverifiedGrants.contains(SharingGrantKey(connection.id, $0))
              }),
              let sender = connection.peer(of: identity.id) else { return nil }
        return state.senderCalendars[sender.id]
    }

    /// A known person's color remains recognizable when sharing is paused.
    func senderNameColor(connectionID: UUID) -> CalorieCardSnapshot.AdaptiveColor? {
        guard let identity,
              let connection = connections.first(where: { $0.id == connectionID }),
              connection.hasAcceptedSharing,
              let sender = connection.peer(of: identity.id) else { return nil }
        return state.senderNameColors[sender.id] ?? state.senderCalendars[sender.id]?.nameColor
    }

    /// Wake exactly at known sender midnight/request expiry, with a minute cap
    /// so wall-clock changes while foregrounded cannot leave stale dates visible.
    func nextExpiryDate() -> Date {

        let now = clock()
        var next = now.addingTimeInterval(60)
        for expiry in state.pendingInvitations.compactMap(\.expiresAt) where expiry > now {
            next = min(next, expiry)
        }
        for proposal in state.connections.compactMap(\.proposal) where proposal.expiresAt > now {
            next = min(next, proposal.expiresAt)
        }
        for sender in state.senderCalendars.values {
            guard let zone = TimeZone(identifier: sender.timeZoneIdentifier) else { continue }
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = zone
            if let midnight = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now)) {
                next = min(next, midnight)
            }
        }
        return next
    }

    /// Removes expired requests and cached snapshots outside current consent.
    func purgeExpiredCache() {

        let now = clock()
        state.invitationReplies = state.invitationReplies.filter { $0.value.proposal.expiresAt > now }
        state.pendingInvitations.removeAll { ($0.expiresAt ?? .distantFuture) <= now }
        let expired = Set(state.connections.compactMap { connection in
            connection.proposal.flatMap { $0.expiresAt <= now ? $0.id : nil }
        })
        for index in state.connections.indices
            where state.connections[index].proposal.map({ expired.contains($0.id) }) == true {
            state.connections[index].proposal = nil
        }
        // A cancellation retains the original proposal even if an older version
        // already discarded the proposal's retry. Roll back the whole dependent chain.
        var expiredBases: [UUID: Int] = [:]
        for mutation in state.pendingMutations {
            let base: Int
            switch mutation.action {
                case .propose(let proposal) where proposal.expiresAt <= now:
                    base = proposal.baseRevision
                case .cancel(let id):
                    guard let proposal = mutation.connection.proposal, proposal.id == id,
                          proposal.expiresAt <= now else { continue }
                    base = proposal.baseRevision
                case .accept(let id) where expired.contains(id):
                    base = mutation.expectedRevision
                default: continue
            }
            let id = mutation.connection.id
            expiredBases[id] = min(expiredBases[id] ?? base, base)
        }
        for (id, base) in expiredBases {
            discardDecisions(connectionID: id, from: base)
            // Preserve the local effect of a later pause or removal until it reconciles.
            guard !state.pendingMutations.contains(where: { $0.connection.id == id && $0.expectedRevision >= base }),
                  let index = state.connections.firstIndex(where: { $0.id == id }),
                  state.connections[index].revision > base else { continue }
            state.connections[index].proposal = nil
            state.connections[index].revision = base
        }
        // Older caches kept the name color only beside the sender's calendar.
        for (sender, metadata) in state.senderCalendars where state.senderNameColors[sender] == nil {
            if let color = metadata.nameColor { state.senderNameColors[sender] = color }
        }
        let knownSenders = Set(connections.filter(\.hasAcceptedSharing).compactMap { connection in
            identity.flatMap { connection.peer(of: $0.id)?.id }
        })
        state.senderNameColors = state.senderNameColors.filter { knownSenders.contains($0.key) }
        let permittedSenders = Set(state.connections.filter { !$0.removed && !$0.scopes.isEmpty }.compactMap { connection in
            identity.flatMap { connection.peer(of: $0.id)?.id }
        })
        let calendars = state.senderCalendars.filter { permittedSenders.contains($0.key) }
        state.senderCalendars = calendars
        if !state.unverifiedGrants.isEmpty || !state.lastTodayUpdates.isEmpty {
            let active = Set(connections.flatMap { connection in
                connection.grants.map { SharingGrantKey(connection.id, $0) }
            })
            state.unverifiedGrants.formIntersection(active)
            state.lastTodayUpdates = state.lastTodayUpdates.filter { active.contains($0.key) }
        }
        let permittedSnapshots = state.snapshots.filter { canDisplay($0) }
        state.snapshots = permittedSnapshots.map { envelope in
            var clean = envelope
            if envelope.scope == .today || envelope.scope == .history {
                clean.snapshot = envelope.snapshot.withoutGoalInformation()
            }
            return clean
        }
        try? persist()
    }

}

extension SharingCoordinator {

    /// Refreshes the verified account's queued operations and remote state.
    private func performRefresh() async {

        SharingDiagnostics.log.info("Incoming pass started")
        defer { SharingDiagnostics.log.info("Incoming pass finished") }
        await verifyAccount()
        guard let account = verifiedAccount else { return }
        let epoch = accountEpoch
        var firstError: Error?
        do {
            if let invitationTransport {
                for id in state.invitationWithdrawals {
                    do {
                        try await invitationTransport.withdrawInvitation(id: id, account: account)
                        guard isCurrent(account, epoch: epoch) else { return }
                        state.invitationWithdrawals.remove(id)
                        state.pendingInvitations.removeAll { $0.id == id }
                        try persist()
                    } catch {
                        guard isCurrent(account, epoch: epoch) else { return }
                        firstError = firstError ?? error
                    }
                }
            }
            let pendingError = await flushPending(account: account, epoch: epoch)
            firstError = firstError ?? pendingError
            guard isCurrent(account, epoch: epoch) else { return }
            SharingDiagnostics.log.info("Discovery started")
            let discovery = try await transport.discover(for: account)
            SharingDiagnostics.log.info("Discovery finished")
            guard isCurrent(account, epoch: epoch) else { return }
            applyDiscovery(discovery, account: account, firstError: &firstError)
            if try retireObsoleteGrants(account: account) { refreshAgain = true }
            try persist()
            var attemptedProvision = false
            for connection in state.connections where !connection.removed {
                // A saved reply can enqueue an acceptance during discovery, after
                // this pass flushed mutations. Provision only committed grants.
                if state.pendingMutations.contains(where: { mutation in
                    guard mutation.connection.id == connection.id else { return false }
                    if case .accept = mutation.action { return true }
                    return false
                }) { continue }
                for grant in connection.grants where !grant.readyAccountIDs.contains(account.id) {
                    do {
                        let request = SharingProvisionRequest(
                            connection: connection,
                            accountID: account.id,
                            scope: grant.scope,
                            generation: grant.generation
                        )
                        attemptedProvision = true
                        let receipt = try await transport.provision(request)
                        guard isCurrent(account, epoch: epoch) else { return }
                        guard receipt.connectionID == connection.id,
                              receipt.accountID == account.id,
                              receipt.scope == grant.scope,
                              receipt.generation == grant.generation
                            else { throw SharingError.invalidConnection }
                        guard let index = state.connections.firstIndex(where: { $0.id == connection.id }),
                              let grantIndex = state.connections[index].grants.firstIndex(
                                where: { $0.scope == grant.scope && $0.generation == grant.generation }
                              ) else { continue }
                        state.connections[index].grants[grantIndex].readyAccountIDs.insert(account.id)
                        try persist()
                    } catch SharingError.peerSetupPending {
                        // the next refresh can complete setup after the peer publishes its URL
                    } catch {
                        guard isCurrent(account, epoch: epoch) else { return }
                        firstError = firstError ?? error
                    }
                }
            }
            if attemptedProvision {
                SharingDiagnostics.log.info("Setup pass finished, checking for changes")
                let provisioned = try await transport.discover(for: account)
                guard isCurrent(account, epoch: epoch) else { return }
                applyDiscovery(provisioned, account: account, firstError: &firstError)
                if try retireObsoleteGrants(account: account) { refreshAgain = true }
            }
            for connection in state.connections
                where !connection.removed && connection.grants.contains(where: { connection.isReady($0.scope) }) {
                do {
                    SharingDiagnostics.log.info("Card verification started")
                    // A request may have arrived during discovery. Its proposed revision
                    // is not yet a server revision. Verify the unchanged grants at their
                    // last committed revision, still honoring genuine access loss.
                    var base = connection
                    if let mutation = state.pendingMutations.first(where: { $0.connection.id == connection.id }),
                       mutation.connection.grants == connection.grants {
                        switch mutation.action {
                        case .propose, .cancel, .decline: base = mutation.connection
                        default: break
                        }
                    }
                    let incoming = try await transport.fetchSnapshots(connection: base, as: account)
                    guard isCurrent(account, epoch: epoch) else { return }
                    let verified = incoming.connection
                    guard verified.id == connection.id, valid(verified, account: account),
                          verified.revision >= base.revision else { throw SharingError.invalidConnection }
                    mergeVerified([verified], account: account)
                    if try retireObsoleteGrants(account: account) { refreshAgain = true }
                    for grant in connection.grants where connection.isReady(grant.scope) {
                        let key = SharingGrantKey(connection.id, grant)
                        guard verified.isReady(grant.scope),
                              verified.grants.contains(where: { SharingGrantKey(connection.id, $0) == key })
                        else { continue }
                        if incoming.unverified.contains(grant.scope) {
                            state.unverifiedGrants.insert(key)
                            firstError = firstError ?? SharingError.unavailable
                        } else {
                            state.unverifiedGrants.remove(key)
                        }
                    }
                    if !incoming.unverified.isEmpty {
                        SharingDiagnostics.log.notice("Scope access uncertain, verification deferred")
                        purgeExpiredCache()
                    }
                    if !incoming.revoked.isEmpty,
                       let current = state.connections.first(where: { $0.id == connection.id && !$0.removed }) {
                        // A delayed response for an earlier grant cannot revoke its replacement.
                        let losses = current.grants.filter { grant in
                            incoming.revoked.contains(grant.scope) && connection.grants.contains {
                                $0.scope == grant.scope && $0.generation == grant.generation
                            }
                        }
                        if !losses.isEmpty {
                            SharingDiagnostics.log.notice("Automatic reduction after verified participant removal")
                            // A pending proposal is discarded by the reduction. Use
                            // the verified revision when it still has the same grants.
                            let target = verified.grants == current.grants && verified.revision < current.revision
                                ? verified : current
                            try enqueueReduction(connection: target, to: current.scopes.subtracting(losses.map(\.scope)),
                                                 account: account, removing: false)
                            refreshAgain = true
                        }
                    }
                    for envelope in incoming.snapshots where isTrustedEnvelope(envelope) { observeSenderCalendar(envelope) }
                    for envelope in incoming.snapshots where canDisplay(envelope) { replaceCached(envelope) }
                    SharingDiagnostics.log.info("Verified card read applied")
                } catch {
                    guard isCurrent(account, epoch: epoch) else { return }
                    if SharingAccess.isUncertain(error) { quarantine(connection) }
                    firstError = firstError ?? error
                }
            }
            purgeExpiredCache()
            if isPublisher {
                state.cleanupPending = true
                try persist()
            }
            // A peer can reduce calendar access while our own Health data is idle.
            // Retry on subsequent refreshes only until this reduction is cleaned.
            if isPublisher, state.goalCleanupDue {
                do {
                    try await cleanupPublishedWindow()
                    guard isCurrent(account, epoch: epoch) else { return }
                    state.goalCleanupDue = false
                    try persist()
                } catch {
                    guard isCurrent(account, epoch: epoch) else { return }
                    firstError = firstError ?? error
                }
            }
            refreshFailure = firstError
            lastError = firstError.map(SharingError.message(for:))
        } catch {
            if isCurrent(account, epoch: epoch) {
                if SharingAccess.isUncertain(error) {
                    for connection in connections { quarantine(connection) }
                }
                refreshFailure = firstError ?? error
                lastError = SharingError.message(for: firstError ?? error)
                try? persist()
            }
        }
    }

}

extension SharingCoordinator {

    /// Records a server-verified claim and rejects completions from a prior account.
    private func claimPublisher(_ policy: SharingPublisherClaim) async throws {

        guard let account = verifiedAccount else { throw SharingError.accountUnavailable }
        let epoch = accountEpoch
        publisherSequence += 1
        let publisher = publisherSequence
        let lease = try await transport.claimPublisher(account: account, deviceID: deviceID, policy: policy)
        guard publisher == publisherSequence,
              isCurrent(account, epoch: epoch),
              lease.accountID == account.id,
              lease.deviceID == deviceID
            else { throw SharingError.wrongAccount }
        state.publisherLease = lease
        for index in state.connections.indices {
            state.connections[index].publisherGenerations[account.id] = lease.generation
        }
        try persist()
    }

    /// Derives both halves of a card from the same grants and capture.
    private func envelopes(
        for snapshot: CalorieCardSnapshot, connection: SharingConnection, account: SharingIdentity,
        lease: SharingPublisherLease, goalsOnly: Bool
    ) -> [SharedSnapshotEnvelope] {
        let now = clock()
        let ready = connection.grants.filter {
            connection.isReady($0.scope) && !state.unverifiedGrants.contains(SharingGrantKey(connection.id, $0))
        }
        let calorieGrant = goalsOnly ? nil : ready.first {
            ($0.scope == .today || $0.scope == .history)
                && SharingDateWindow.permits(snapshot.withoutGoalInformation(), scope: $0.scope, now: now)
        }
        return ready.compactMap { grant in
            guard !goalsOnly || grant.scope == .goals else { return nil }
            var payload = snapshot.payload(for: grant.scope, calorieGrant: calorieGrant)
            if grant.scope == .goals && calorieGrant?.scope == .history { payload.streak = nil }
            guard SharingDateWindow.permits(payload, scope: grant.scope, now: now) else { return nil }
            return SharedSnapshotEnvelope(
                connectionID: connection.id, senderID: account.id, scope: grant.scope,
                consentGeneration: grant.generation, publisherGeneration: lease.generation, snapshot: payload
            )
        }
    }

    /// Returns the verified account, owned lease, and generation for publication.
    private func publicationContext() throws -> (SharingIdentity, SharingPublisherLease, Int) {

        guard let account = verifiedAccount else { throw SharingError.accountUnavailable }
        guard let lease = state.publisherLease,
              lease.deviceID == deviceID,
              lease.accountID == account.id
            else { throw SharingError.publisherNotOwned }
        return (account, lease, accountEpoch)
    }

    /// Rejects publication work after its account or lease authority changes.
    private func requirePublicationAuthority(account: SharingIdentity, lease: SharingPublisherLease, epoch: Int) throws {

        guard isCurrent(account, epoch: epoch) else { throw SharingError.accountUnavailable }
        guard state.publisherLease == lease else { throw SharingError.publisherNotOwned }
    }
}

extension SharingCoordinator {

    /// Identifies errors that invalidate the active publication authority.
    private static func isAuthorityFailure(_ error: Error) -> Bool {

        guard let error = error as? SharingError else { return false }
        switch error {
            case .accountUnavailable, .wrongAccount, .publisherNotOwned: return true
            default: return false
        }
    }
}

extension SharingCoordinator {

    /// Returns the available account only when it matches the current identity.
    var verifiedAccount: SharingIdentity? {

        guard case .available(let account) = accountStatus, account.id == identity?.id else { return nil }
        return account
    }

    /// Checks whether work still belongs to the verified account generation.
    private func isCurrent(_ account: SharingIdentity, epoch: Int) -> Bool {

        accountEpoch == epoch && verifiedAccount?.id == account.id
    }

    /// Returns a connection and account for an action, including offline reductions.
    private func context(_ connectionID: UUID) throws -> (SharingConnection, SharingIdentity) {

        // offline reductions remain possible while account verification is uncertain
        guard let account = identity else { throw SharingError.accountUnavailable }
        guard let connection = state.connections.first(where: { $0.id == connectionID && !$0.removed }),
              connection.peer(of: account.id) != nil else { throw SharingError.invalidConnection }
        return (connection, account)
    }

    /// Creates a proposal against the connection's current revision and request lifetime.
    private func makeProposal(
        connection: SharingConnection,
        scopes: Set<SharingScope>,
        account: SharingIdentity
    ) -> SharingProposal {

        let createdAt = clock()
        return SharingProposal(
            id: UUID(),
            proposerID: account.id,
            recipientID: connection.peer(of: account.id)!.id,
            baseRevision: connection.revision,
            scopes: scopes,
            createdAt: createdAt,
            expiresAt: createdAt.addingTimeInterval(SharingConsent.requestLifetime)
        )
    }

    /// Stop the removed development scope through the normal durable revocation path.
    private func retireObsoleteGrants(account: SharingIdentity) throws -> Bool {
        let supported = Set(SharingScope.allCases)
        var retired = false
        for connection in state.connections where !connection.removed {
            guard !connection.scopes.isSubset(of: supported)
                    || connection.proposal.map({ !$0.scopes.isSubset(of: supported) }) == true else { continue }
            SharingDiagnostics.log.notice("Automatic reduction for obsolete permissions")
            try enqueueReduction(
                connection: connection,
                to: connection.scopes.intersection(supported),
                account: account,
                removing: false
            )
            retired = true
        }
        return retired
    }

    /// Applies a consent action locally and saves it for retry.
    private func enqueue(connection: SharingConnection, action: SharingConsentAction, account: SharingIdentity) throws {

        let mutation = SharingConsentMutation(
            id: UUID(),
            connection: connection,
            actorID: account.id,
            expectedRevision: connection.revision,
            action: action,
            createdAt: clock()
        )
        let updated = try SharingConsent.applying(mutation, to: connection, now: clock())
        state.connections.removeAll { $0.id == connection.id }
        state.connections.append(updated)
        state.pendingMutations.append(mutation)
        try persist()
    }

    /// Later decisions depend on the discarded revision. Restrictions must still
    /// reach the server, even if they need to be retried against an earlier revision.
    private func discardDecisions(connectionID: UUID, from revision: Int) {
        state.pendingMutations.removeAll { mutation in
            guard mutation.connection.id == connectionID, mutation.expectedRevision >= revision else { return false }
            switch mutation.action {
                case .reduce, .remove: return false
                case .propose, .accept, .cancel, .decline: return true
            }
        }
    }

    private func applyDiscovery(_ discovery: SharingDiscovery, account: SharingIdentity, firstError: inout Error?) {
        cacheInvitations()
        for connection in state.connections where discovery.unverified.contains(connection.id) {
            quarantine(connection)
            firstError = firstError ?? SharingError.unavailable
        }
        mergeVerified(discovery.connections, account: account)
        do {
            try reconcileReplies(discovery, account: account)
            try reconcileRetirements(discovery, account: account)
        }
        catch { firstError = firstError ?? error }
    }

    private func quarantine(_ connection: SharingConnection) {
        SharingDiagnostics.log.notice("Connection access uncertain, verification deferred")
        state.unverifiedGrants.formUnion(connection.grants.map { SharingGrantKey(connection.id, $0) })
        purgeExpiredCache()
    }

    private func retireConfirmedDownloads(account: SharingIdentity) throws {
        guard let cache = transport as? SharingDownloadCache else { return }
        var retired = Set<SharingRetiredDownload>()
        for operation in state.confirmedRevocations where operation.direction == .incoming && operation.accountID == account.id {
            let grant = SharingGrant(scope: operation.scope, generation: operation.generation)
            let key = SharingGrantKey(operation.connectionID, grant)
            if let local = state.connections.first(where: { $0.id == operation.connectionID }) {
                guard local.peer(of: account.id)?.id == operation.peerID,
                      !local.grants.contains(where: { SharingGrantKey(local.id, $0) == key }) else { continue }
            }
            retired.insert(SharingRetiredDownload(peerID: operation.peerID, grant: key))
        }
        if !retired.isEmpty { try cache.retireDownloads(retired, accountID: account.id) }
    }

    /// The other participant can leave a share, but only its owner can remove the
    /// private hierarchy. Replay also repairs reductions missed by an older build.
    private func reconcileRetirements(_ discovery: SharingDiscovery, account: SharingIdentity) throws {
        var retired = Set<SharingRetiredDownload>()
        for key in discovery.retired {
            guard let remote = discovery.connections.first(where: { $0.id == key.connectionID }),
                  valid(remote, account: account),
                  let peer = remote.peer(of: account.id),
                  let local = state.connections.first(where: { $0.id == key.connectionID }),
                  local.peer(of: account.id)?.id == peer.id,
                  remote.revision >= local.revision,
                  !(local.grants + remote.grants).contains(where: { SharingGrantKey(key.connectionID, $0) == key })
            else { continue }
            // Previously completed owner cleanup does not imply the downloaded copy was purged.
            retired.insert(SharingRetiredDownload(peerID: peer.id, grant: key))
            guard !(state.pendingRevocations + state.confirmedRevocations).contains(where: {
                      $0.connectionID == key.connectionID && $0.accountID == account.id && $0.direction == .outgoing
                          && $0.scope == key.scope && $0.generation == key.generation
                  }) else { continue }
            state.pendingRevocations.append(SharingRevocation(
                id: UUID(), connectionID: key.connectionID, accountID: account.id, peerID: peer.id,
                scope: key.scope, generation: key.generation, direction: .outgoing
            ))
            SharingDiagnostics.log.notice("Owner cleanup queued from verified consent history")
            refreshAgain = true
        }
        if !retired.isEmpty {
            try (transport as? SharingDownloadCache)?.retireDownloads(retired, accountID: account.id)
        }
    }

    /// Records scope revocations before queueing a reduced consent revision.
    private func enqueueReduction(
        connection: SharingConnection,
        to scopes: Set<SharingScope>,
        account: SharingIdentity,
        removing: Bool
    ) throws {

        for grant in connection.grants where !scopes.contains(grant.scope) {
            for direction in SharingDirection.allCases {
                let recorded = state.pendingRevocations + state.confirmedRevocations
                if recorded.contains(
                    where: {
                        $0.connectionID == connection.id && $0.accountID == account.id
                            && $0.scope == grant.scope && $0.generation == grant.generation && $0.direction == direction
                    }
                ) { continue }
                state.pendingRevocations.append(SharingRevocation(
                    id: UUID(),
                    connectionID: connection.id,
                    accountID: account.id,
                    peerID: connection.peer(of: account.id)!.id,
                    scope: grant.scope,
                    generation: grant.generation,
                    direction: direction
                ))
            }
        }
        // A reduction or removal clears the proposal itself, superseding any queued reply.
        discardDecisions(connectionID: connection.id, from: 0)
        // the reduction targets the last server revision if its pending proposal was dropped
        var base = connection
        if let proposal = connection.proposal,
           !state.pendingMutations.contains(where: { $0.connection.id == connection.id }) {
            base.revision = min(base.revision, proposal.baseRevision + 1)
        }
        try enqueue(
            connection: base,
            action: removing ? .remove : .reduce(to: scopes),
            account: account
        )
        purgeExpiredCache()
    }

    /// Retries queued revocations and consent mutations in order.
    private func flushPending(account: SharingIdentity, epoch: Int) async -> Error? {

        // each deletion is recorded separately so a failed incoming leave cannot repeat a confirmed outgoing deletion
        var firstError: Error?
        for operation in state.pendingRevocations {
            do {
                try await transport.revoke(operation)
                guard isCurrent(account, epoch: epoch) else { return firstError }
                state.pendingRevocations.removeAll { $0.id == operation.id }
                state.confirmedRevocations.append(operation)
                try persist()
                if operation.direction == .incoming { try retireConfirmedDownloads(account: account) }
            } catch {
                firstError = firstError ?? error
            }
        }
        guard isCurrent(account, epoch: epoch) else { return firstError }
        if state.pendingMutations.contains(where: {
            $0.expectedRevision > 0 && undiscoveredConnections.contains($0.connection.id)
        }) {
            do {
                let discovered = try await transport.fetchConnections(for: account)
                guard isCurrent(account, epoch: epoch) else { return firstError }
                mergeVerified(discovered, account: account)
            } catch {
                return firstError ?? error
            }
        }
        for mutation in state.pendingMutations {
            // a preceding conflict or reentrant reduction may have canceled this request
            guard state.pendingMutations.contains(where: { $0.id == mutation.id }) else { continue }
            do {
                if case .accept = mutation.action, !isPublisher {
                    // First-use setup retries with the persisted acceptance, without holding a sheet open.
                    try await preparePublisher()
                    guard isCurrent(account, epoch: epoch) else { return firstError }
                    guard state.pendingMutations.contains(where: { $0.id == mutation.id }) else { continue }
                }
                let remote = try await transport.commit(mutation, as: account)
                guard isCurrent(account, epoch: epoch) else { return firstError }
                guard valid(remote, account: account), remote.id == mutation.connection.id
                    else { throw SharingError.invalidConnection }
                state.pendingMutations.removeAll { $0.id == mutation.id }
                // queued work already contains this result's revision
                if !state.pendingMutations.contains(where: { $0.connection.id == remote.id }) {
                    state.connections.removeAll { $0.id == remote.id }
                    state.connections.append(remote)
                }
                try persist()
            } catch let error as SharingError where error == .staleRevision || error == .invalidConnection
                || error == .invalidProposal || error == .proposalExpired || error == .staleGeneration {
                firstError = firstError ?? error
                do {
                    let remote = try await transport.fetchConnections(for: account)
                    guard isCurrent(account, epoch: epoch) else { return firstError }
                    guard state.pendingMutations.contains(where: { $0.id == mutation.id }) else { continue }
                    // A partial read cannot prove rejection or removal.
                    guard let current = remote.first(where: { $0.id == mutation.connection.id }),
                          valid(current, account: account) else { continue }
                    switch mutation.action {
                        case .reduce, .remove:
                            // A discarded offline proposal can put the local revision ahead of the server.
                            break
                        default:
                            guard current.removed || current.revision >= mutation.expectedRevision else { continue }
                            if error == .invalidConnection,
                               (try? SharingConsent.applying(mutation, to: current, now: clock())) != nil {
                                // Discovery caught up during reconciliation. Retry the original decision.
                                continue
                            }
                    }
                    state.pendingMutations.removeAll { $0.id == mutation.id }
                    if current.removed {
                        state.pendingMutations.removeAll { $0.connection.id == current.id }
                        state.connections.removeAll { $0.id == current.id }
                        state.connections.append(current)
                    } else {
                        switch mutation.action {
                            case .reduce(let scopes):
                                try enqueueReduction(
                                    connection: current,
                                    to: scopes.intersection(current.scopes),
                                    account: account,
                                    removing: false
                                )
                            case .remove:
                                try enqueueReduction(connection: current, to: [], account: account, removing: true)
                            default:
                                discardDecisions(connectionID: current.id, from: mutation.expectedRevision)
                                if !state.pendingMutations.contains(where: { $0.connection.id == current.id }) {
                                    state.connections.removeAll { $0.id == current.id }
                                    state.connections.append(current)
                                    if current.scopes.contains(.goals),
                                       !mutation.connection.scopes.subtracting(current.scopes).isDisjoint(with: [.today, .history]) {
                                        state.goalCleanupDue = true
                                    }
                                }
                        }
                    }
                    purgeExpiredCache()
                    try persist()
                } catch let reconciliationError {
                    firstError = firstError ?? reconciliationError
                }
            } catch {
                firstError = firstError ?? error
            }
        }
        return firstError
    }

    /// Saves the current state under its known account identity.
    private func persist() throws {

        if let identity { try store.save(state, accountID: identity.id) }
    }
}

extension SharingCoordinator {

    /// Checks that a connection belongs to this container and account.
    private func valid(_ connection: SharingConnection, account: SharingIdentity) -> Bool {

        connection.containerIdentifier == containerIdentifier && connection.peer(of: account.id) != nil
    }

    /// Applies returned removals and retains queued or newer active state.
    private func mergeVerified(_ remote: [SharingConnection], account: SharingIdentity) {

        for connection in remote where valid(connection, account: account) {
            undiscoveredConnections.remove(connection.id)
            if let local = state.connections.first(where: { $0.id == connection.id }),
               connection.revision >= local.revision, !local.scopes.isSubset(of: connection.scopes) {
                SharingDiagnostics.log.notice("Remote permission reduction observed")
                // A newer reduction supersedes an unsent expansion. Do not let
                // that optimistic proposal keep the peer's revoked cards visible.
                if let mutation = state.pendingMutations.first(where: { $0.connection.id == connection.id }),
                   case .propose = mutation.action, mutation.expectedRevision + 1 == local.revision {
                    discardDecisions(connectionID: connection.id, from: mutation.expectedRevision)
                }
                if connection.scopes.contains(.goals),
                   !local.scopes.subtracting(connection.scopes).isDisjoint(with: [.today, .history]) {
                    state.goalCleanupDue = true
                }
            }
            if connection.removed {
                state.pendingMutations.removeAll { $0.connection.id == connection.id }
                state.connections.removeAll { $0.id == connection.id }
                state.connections.append(connection)
                continue
            }
            if state.pendingMutations.contains(where: { $0.connection.id == connection.id }) { continue }
            if let local = state.connections.first(where: { $0.id == connection.id }),
               local.revision > connection.revision { continue }
            state.connections.removeAll { $0.id == connection.id }
            state.connections.append(connection)
        }
        // missing connections do not prove removal because reads can be partial
        purgeExpiredCache()
    }

    /// Checks an envelope against current identity, consent, publisher, and snapshot metadata.
    private func isTrustedEnvelope(_ envelope: SharedSnapshotEnvelope) -> Bool {

        guard let account = identity,
              let connection = state.connections.first(where: { $0.id == envelope.connectionID }),
              connection.peer(of: account.id)?.id == envelope.senderID,
              SharingScope.allCases.contains(envelope.scope),
              connection.isReady(envelope.scope),
              !state.unverifiedGrants.contains(where: { key in
                  key.connectionID == connection.id && (key.scope == envelope.scope
                      || key.scope == envelope.snapshot.goalResult?.calorieScope)
              }),
              connection.grants.contains(
                where: { $0.scope == envelope.scope && $0.generation == envelope.consentGeneration }
              ),
              connection.publisherGenerations[envelope.senderID] == envelope.publisherGeneration,
              envelope.snapshot.isSupported, envelope.snapshot.capturedAt <= clock(),
              envelope.hasPermittedGoalDate(in: connection),
              envelope.scope != .history || envelope.snapshot.midnight == nil else { return false }
        return true
    }

    /// Checks trust and sender-local date eligibility before displaying a snapshot.
    private func canDisplay(_ envelope: SharedSnapshotEnvelope) -> Bool {

        guard isTrustedEnvelope(envelope) else { return false }
        let latestZone = state.senderCalendars[envelope.senderID].flatMap { TimeZone(identifier: $0.timeZoneIdentifier) }
        return SharingDateWindow.permits(
            envelope.snapshot,
            scope: envelope.scope,
            now: clock(),
            latestSenderTimeZone: latestZone
        )
    }

    /// Updates sender calendar metadata from a trusted newer snapshot.
    private func observeSenderCalendar(_ envelope: SharedSnapshotEnvelope) {

        guard isTrustedEnvelope(envelope) else { return }
        // Record independently of sender-wide metadata. Goals may arrive before
        // the matching calorie card, even with the same capture time.
        if envelope.scope == .today,
           let grant = connections.first(where: { $0.id == envelope.connectionID })?.grants.first(where: { $0.scope == .today }) {
            let key = SharingGrantKey(envelope.connectionID, grant)
            if envelope.snapshot.capturedAt > (state.lastTodayUpdates[key] ?? .distantPast) {
                state.lastTodayUpdates[key] = envelope.snapshot.capturedAt
            }
        }
        if let current = state.senderCalendars[envelope.senderID],
           current.capturedAt > envelope.snapshot.capturedAt
            || (current.capturedAt == envelope.snapshot.capturedAt
                && current.nameColor == envelope.snapshot.appearance.resolvedNameColor) { return }
        state.senderCalendars[envelope.senderID] = SharingSenderCalendar(
            timeZoneIdentifier: envelope.snapshot.timeZoneIdentifier,
            capturedAt: envelope.snapshot.capturedAt,
            snapshotID: envelope.snapshot.id,
            nameColor: envelope.snapshot.appearance.resolvedNameColor
        )
        state.senderNameColors[envelope.senderID] = envelope.snapshot.appearance.resolvedNameColor
    }

    /// Replaces a cached envelope unless the existing copy is newer.
    private func replaceCached(_ envelope: SharedSnapshotEnvelope) {

        if let existing = state.snapshots.first(where: { $0.id == envelope.id }),
           existing.snapshot.capturedAt > envelope.snapshot.capturedAt { return }
        state.snapshots.removeAll { $0.id == envelope.id }
        state.snapshots.append(envelope)
    }
}

/// Whether a caller needs the current read or invalidates an in-flight read.
enum SharingRefresh {

    /// Joins a read already in progress.
    case current

    /// Requires a follow-up if a read is already in progress.
    case changed

}
