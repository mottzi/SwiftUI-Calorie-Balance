import Network
import CloudKit
import Observation
import OSLog
import SwiftUI
import UserNotifications

@MainActor @Observable
/// Live sharing service or explicitly selected simulator session.
final class SharingRuntime {

    /// Shared runtime used by the app lifecycle and sharing screens.
    static let shared = SharingRuntime()

    #if DEBUG
    /// Exercise the real dashboard back stack with isolated sharing accounts.
    static let usesDashboardFixture = ProcessInfo.processInfo.arguments.contains("--sharing-qa")
        && ProcessInfo.processInfo.arguments.contains("--sharing-qa-dashboard")
    #endif

    /// Coordinator for account-scoped connections and calorie cards.
    private(set) var coordinator: SharingCoordinator?

    /// Error raised while opening the local sharing database.
    private(set) var storageError: String?

    /// Error shown after a sharing action or publication pass.
    private(set) var actionError: String?

    /// Saved metadata share for the native invitation sheet.
    private(set) var invitation: SharingCloudInvitation?

    /// Whether the current invitation request completed.
    private(set) var invitationCreated = false

    /// Invitation operations share one native delivery sheet, but never block leaving it.
    private(set) var isManagingInvitations = false

    /// Prevents duplicate publisher changes without disabling other sharing actions.
    private(set) var isChangingPublisher = false

    /// Whether the first foreground account refresh has finished.
    private(set) var hasLoaded = false

    /// CloudKit invitations that still need user action.
    var pendingInvitations: [SharingPendingInvitation] {
        guard let coordinator else { return [] }
        let known = Set(coordinator.state.connections.map(\.id))
        return coordinator.state.pendingInvitations.filter { !known.contains($0.id) }
    }

    private(set) var checkingInvitationID: UUID?
    private(set) var preparingInvitations: Set<UUID> = []

    var hasIncomingInvitation: Bool {
        guard let coordinator else { return false }
        return !coordinator.incomingRequests.isEmpty || pendingInvitations.contains {
            if case .awaitingInviter = $0.stage { return $0.preview == nil }
            return false
        }
    }

    /// Imported invitation shown for review without dashboard navigation.
    var receivedInvitationID: UUID?
    /// While a link resolves, discovery may already have found the same invitation.
    private(set) var invitationIDsBeforeOpening: Set<UUID>?
    private var importSession: UUID?
    private var importingURL: URL?
    private var importError: String?

    var presentsInvitation: Bool {
        receivedInvitationID != nil || importSession != nil || importError != nil
    }

    func dismissReceivedInvitation() {
        invitationIDsBeforeOpening = nil
        receivedInvitationID = nil
        importSession = nil
        importingURL = nil
        importError = nil
    }

    /// Saved name shown to people invited by this account.
    var displayName: String {
        if isFixture { return fixtureName }
        // Preserve the last verified account's local name while offline. Writes still require verification.
        guard let id = coordinator?.identity?.id else { return "" }
        access(keyPath: \.displayName)
        return Self.name(for: id, defaults: defaults, environment: environment)
    }

    private var fixtureName = ""

    // The legacy global keys have no owner. Never assign them to the next account to sign in.
    private static func name(for id: String, defaults: UserDefaults, environment: SharingEnvironment) -> String {
        defaults.string(forKey: environment.key("sharing.displayName.\(id)")) ?? ""
    }

    /// Whether another publishing iPhone requires explicit replacement.
    private(set) var publisherNeedsConfirmation = false

    /// Notification permission last reported by iOS.
    private(set) var notificationAuthorization = UNAuthorizationStatus.notDetermined

    /// Whether request alerts are enabled.
    var notificationsEnabled: Bool

    /// Whether this runtime uses the simulator fixture.
    let isFixture: Bool

    #if DEBUG
    /// Adds four local people without touching live connections or CloudKit.
    var samplePeopleEnabled: Bool {
        didSet {
            guard samplePeopleEnabled != oldValue else { return }
            defaults.set(samplePeopleEnabled, forKey: "sharing.debugSamplePeople")
            if !samplePeopleEnabled { samplePeople = nil }
            Task { await refreshSamplePeople() }
        }
    }

    private(set) var samplePeople: SharingSamplePeople?
    @ObservationIgnored private var samplePeopleRefreshTask: Task<Void, Never>?
    @ObservationIgnored private var samplePeopleRefreshAgain = false
    #endif

    /// Live CloudKit adapter for this account.
    @ObservationIgnored private var cloud: CloudKitSharingTransport?

    /// Optional profile writer for an isolated sharing session.
    @ObservationIgnored private var profileNameUpdate: (@MainActor (String) async throws -> Void)?
    @ObservationIgnored private var profileNameTask: Task<Void, Never>?

    /// HealthKit observer used by the active publisher.
    @ObservationIgnored private let healthObserver = SharingHealthObserver()

    #if DEBUG
    /// Fake server used by simulator sharing fixtures.
    @ObservationIgnored private var fixtureServer: SharingFakeServer?

    /// Peer coordinator used by simulator sharing fixtures.
    @ObservationIgnored private var fixturePeer: SharingCoordinator?
    #endif

    /// Defaults that store sharing preferences.
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let environment: SharingEnvironment

    /// Health source used to build publication snapshots.
    @ObservationIgnored private let repository: HealthRepository

    /// Whether the runtime completed its first startup pass.
    @ObservationIgnored private var hasStarted = false

    /// Pending debounce task for a publication request.
    @ObservationIgnored private var scheduledPublicationTask: Task<Void, Never>?

    /// Active task that serializes publication passes.
    @ObservationIgnored private var publicationTask: Task<Void, Never>?

    /// Latest settings waiting for the active publication pass.
    @ObservationIgnored private var requestedPublicationSettings: Settings?

    /// Store that claims automatic request alerts before delivery.
    @ObservationIgnored private var notificationStore: SharingStore?

    /// Token that rejects stale invitation completions.
    @ObservationIgnored private var invitationSession = UUID()

    @ObservationIgnored private var networkMonitor: NWPathMonitor?
    @ObservationIgnored private var networkWasAvailable: Bool?
    @ObservationIgnored private var freshness = SharingFreshness()
    @ObservationIgnored private var remoteChangePending = false
    @ObservationIgnored private var remoteRefreshTask: Task<Void, Never>?
    @ObservationIgnored private var deferredPush: Task<Void, Never>?
    @ObservationIgnored private var publicationRetryTask: Task<Void, Never>?
    @ObservationIgnored private var publicationFreshness = SharingFreshness()

    /// Creates the selected live service or simulator fixture.
    private init() {

        defaults = .standard
        environment = SharingEnvironment.configured ?? .development
        repository = .shared
        notificationsEnabled = UserDefaults.standard.bool(forKey: "sharing.notifications")
        #if DEBUG
        samplePeopleEnabled = defaults.bool(forKey: "sharing.debugSamplePeople")
        #endif
        #if DEBUG && targetEnvironment(simulator)
        isFixture = ProcessInfo.processInfo.arguments.contains("--sharing-qa")
        #else
        isFixture = false
        #endif
        do {
            if isFixture {
                #if DEBUG
                let server = SharingFakeServer()
                if ProcessInfo.processInfo.arguments.contains("--sharing-qa-rollover"),
                   let yesterday = Calendar.current.date(byAdding: .day, value: -1, to: .now) {
                    server.clock = { yesterday }
                }
                fixtureServer = server
                fixtureName = ProcessInfo.processInfo.arguments.contains("--sharing-qa-no-name") ? "" : "Alice"
                let store = try SharingStore()
                notificationStore = store
                let transport = server.transport(for: SharingFixtures.alice)
                if ProcessInfo.processInfo.arguments.contains("--sharing-qa-invitations") {
                    let now = Date.now
                    transport.pendingInvitations = [true, false].map { selected in
                        SharingPendingInvitation(id: UUID(), stage: .outgoing(
                            name: nil, scopes: selected ? [.today, .history, .goals] : [.today], createdAt: now,
                            expiresAt: now.addingTimeInterval(SharingConsent.requestLifetime), hasRecipient: selected
                        ))
                    }
                }
                coordinator = SharingCoordinator(store: store, transport: transport, clock: { server.clock() })
                fixturePeer = SharingCoordinator(
                    store: try SharingStore(),
                    transport: server.transport(for: SharingFixtures.bob), clock: { server.clock() }
                )
                #endif
            } else {
                guard let environment = SharingEnvironment.configured else { throw SharingError.unavailable }
                let transport = CloudKitSharingTransport { Self.name(for: $0, defaults: .standard, environment: environment) }
                cloud = transport
                let deviceID = try SharingPublisherDevice.identifier(environment: environment)
                let store = try SharingStore.persistent(environment: environment, root: SharingEnvironment.root())
                notificationStore = store
                coordinator = SharingCoordinator(store: store, transport: transport, deviceID: deviceID)
            }
        } catch {
            storageError = String(
                localized: "Sharing could not open its saved data. Close and reopen Count.kcal to try again."
            )
        }
    }

    /// Restores local preferences for a runtime that uses the supplied coordinator and stores.
    init(
        coordinator: SharingCoordinator,
        store: SharingStore,
        repository: HealthRepository,
        defaults: UserDefaults,
        isFixture: Bool = false,
        profileNameUpdate: (@MainActor (String) async throws -> Void)? = nil
    ) {
        self.coordinator = coordinator
        notificationStore = store
        self.repository = repository
        self.defaults = defaults
        environment = .production
        self.isFixture = isFixture
        self.profileNameUpdate = profileNameUpdate
        if isFixture { fixtureName = coordinator.identity?.displayName ?? "" }
        notificationsEnabled = defaults.bool(forKey: "sharing.notifications")
        #if DEBUG
        samplePeopleEnabled = defaults.bool(forKey: "sharing.debugSamplePeople")
        #endif
    }

    /// Refreshes account and invitation state, then attempts live foreground publication.
    func start(settings: Settings? = nil, refresh: SharingRefresh = .current) async {

        await refreshState(refresh, scheduleNewGrants: false)
        if !isFixture { await publishCurrentWindow(settings: settings ?? .shared) }
    }

    /// Refreshes visible sharing state without waiting for outgoing uploads.
    func refresh() async {

        await refreshState()
    }

    /// Screen state for the imported invitation, from setup through request review or connection.
    enum ReceivedInvitationState: Equatable {
        case opening
        case failed(String)
        case pending
        case settingUp
        case request(UUID)
        case connected(UUID)
        case unavailable
    }

    /// Resolves imported links without treating completed consent as unfinished setup.
    var receivedInvitationState: ReceivedInvitationState {
        if let importError { return .failed(importError) }
        guard let id = receivedInvitationID else { return importSession == nil ? .unavailable : .opening }
        if let connection = coordinator?.connections.first(where: { $0.id == id }) {
            if let proposal = connection.proposal, proposal.recipientID == coordinator?.identity?.id {
                return .request(id)
            }
            if connection.hasAcceptedSharing { return .connected(id) }
            return .unavailable
        }
        if let coordinator, coordinator.incomingRequests.contains(where: { $0.id == id }) {
            return .request(id)
        }
        if coordinator?.acceptedPreviews.contains(where: { $0.id == id }) == true { return .settingUp }
        if pendingInvitations.contains(where: { $0.id == id && $0.preview != nil }) { return .unavailable }
        // Keep a successful handoff pending until discovery actually runs. A redraw
        // at the retry deadline must not dismiss the task that performs that discovery.
        if importSession != nil { return .pending }
        if coordinator?.isRefreshing == true || pendingInvitations.contains(
            where: {
                guard $0.id == id, case .awaitingInviter = $0.stage else { return false }
                return true
            }
        ) { return .pending }
        return .unavailable
    }

    /// Marketing captures omit the Debug labels while keeping sample people active.
    var showsSampleLabels: Bool {
        #if DEBUG && targetEnvironment(simulator)
        if Self.usesDashboardFixture { return false }
        #endif
        let mode = HealthDataMode.shared
        return !(mode.usesSampleData && mode.usesMarketingData)
    }

    /// Real and local sample people use the same screens with their own coordinator.
    var people: [SharingPerson] { people(includingPreviews: false) }

    /// Pending replies appear in the iPhone list only. They never grant access.
    var overviewPeople: [SharingPerson] { people(includingPreviews: true) }

    private func people(includingPreviews: Bool) -> [SharingPerson] {
        var result: [SharingPerson] = coordinator.map { coordinator in
            var connections = coordinator.connections.filter(\.hasAcceptedSharing)
            if includingPreviews { connections += coordinator.acceptedPreviews }
            return connections.map { SharingPerson(connection: $0, coordinator: coordinator) }
        } ?? []
        result.sort {
            let order = $0.name.localizedStandardCompare($1.name)
            return order == .orderedSame ? $0.id.uuidString < $1.id.uuidString : order == .orderedAscending
        }
        #if DEBUG
        if samplePeopleEnabled, let samples = samplePeople {
            result += samples.people
        }
        #endif
        return result
    }

    /// A change of phase restarts a bounded burst. A push or a changed
    /// timestamp within the same phase must not restart it.
    enum SetupWait: Hashable {
        case invitation(UUID, hasRecipient: Bool)
        case consent(UUID)
        case permissions(UUID)
        case firstCards(UUID)
    }

    var setupWaits: Set<SetupWait> {
        guard !isFixture, let coordinator, let identity = coordinator.verifiedAccount else { return [] }
        var waits = Set<SetupWait>()
        for invitation in pendingInvitations {
            guard !coordinator.state.invitationWithdrawals.contains(invitation.id),
                  coordinator.state.invitationReplies[invitation.id]?.accept != false else { continue }
            if invitation.isUnboundLink, invitation.id != checkingInvitationID { continue }
            switch invitation.stage {
            case .outgoing(_, _, _, _, let hasRecipient):
                waits.insert(.invitation(invitation.id, hasRecipient: hasRecipient))
            case .awaitingInviter:
                waits.insert(.invitation(invitation.id, hasRecipient: true))
            }
        }
        for connection in coordinator.connections {
            if let proposal = connection.proposal, proposal.proposerID == identity.id {
                waits.insert(.consent(proposal.id))
            }
            if connection.grants.contains(where: { !connection.isReady($0.scope) }) {
                waits.insert(.permissions(connection.id))
            } else if !connection.grants.isEmpty,
                      coordinator.senderMetadata(connectionID: connection.id) == nil
                        || (connection.sharingStartedAt.map { Date.now.timeIntervalSince($0) < 300 } == true
                            && connection.grants.contains(where: {
                                coordinator.snapshots(connectionID: connection.id, scope: $0.scope).isEmpty
                            })) {
                waits.insert(.firstCards(connection.id))
            }
        }
        return waits
    }

    /// One foreground task also covers a link opened over the dashboard.
    func followSetup() async {
        guard !setupWaits.isEmpty else { return }
        for delay in SharingFreshness.setupDelays {
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            guard !Task.isCancelled, !setupWaits.isEmpty else { return }
            if coordinator?.isRefreshing == false, freshness.shouldCheckSetup(at: .now) {
                await refreshState(source: .setup)
            }
        }
    }

    /// Refreshes while a sharing screen stays visible.
    func observeSharingScreen(connectionID: UUID? = nil) async {
        defer { if connectionID != nil { cloud?.prioritize(connectionID: nil) } }
        while !Task.isCancelled {
            if let connectionID { cloud?.prioritize(connectionID: connectionID) }
            if receivedInvitationID != nil, importSession != nil {
                if let deadline = freshness.serverRetryNotBefore, deadline > .now {
                    do { try await Task.sleep(for: .seconds(max(0, deadline.timeIntervalSinceNow))) }
                    catch { return }
                    continue
                }
                // Join any discovery already started by receiveInvitation.
                await refreshState(.current, source: .invitation)
            } else if isFixture || freshness.shouldRefresh(at: .now) {
                await refreshState(source: .visible)
            }
            if isFixture { return }
            let delay = freshness.nextRefreshDelay(at: .now)
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
        }
    }

    /// A push starts incremental discovery. Only new grants need a first upload.
    func receiveRemoteChange() async -> UIBackgroundFetchResult {
        guard !isFixture, defaults.bool(forKey: environment.key("sharing.used")) else { return .noData }
        SharingDiagnostics.log.notice("Remote change received")
        let before = coordinator?.state
        let previousGrants = readyPublicationGrants
        await refreshState(.changed, scheduleNewGrants: false, source: .push)
        // Start the first upload without delaying iOS's push completion for a
        // whole week of health reads. Foreground activation also retries it.
        if !readyPublicationGrants.subtracting(previousGrants).isEmpty {
            Task { await publishCurrentWindow(settings: .shared) }
        }
        Connectivity.shared.sendSettingsContext()
        if coordinator?.refreshFailure != nil { return .failed }
        return before == coordinator?.state ? .noData : .newData
    }

    /// Restore observer queries before a background HealthKit delivery is processed.
    func prepareHealthObservationAtLaunch() {
        guard !isFixture, defaults.bool(forKey: environment.key("sharing.used")) else { return }
        startConnectivityObservation()
        healthObserver.start { [weak self] in
            guard let self else { return }
            await self.coordinator?.verifyAccount()
            await self.publishCurrentWindow(settings: .shared)
        }
    }

    /// Whether first-use setup has a saved display name.
    var hasDisplayName: Bool { !displayName.isEmpty }

    @discardableResult
    /// Saves the latest name locally; its pending cloud update survives relaunch.
    func saveName(_ draft: String) -> Bool {

        let name = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.count <= 80 else { return false }
        actionError = nil
        if isFixture {
            fixtureName = name
            return true
        }
        guard let id = coordinator?.verifiedAccount?.id else { return false }
        withMutation(keyPath: \.displayName) {
            defaults.set(name, forKey: environment.key("sharing.displayName.\(id)"))
        }
        defaults.set(true, forKey: environment.key("sharing.used"))
        defaults.set(name, forKey: environment.key("sharing.pendingProfileName.\(id)"))
        Task { await syncProfileName() }
        return true
    }

    /// Serialize writes and acknowledge only the same account's unchanged edit.
    func syncProfileName() async {
        guard !isFixture else { return }
        if let profileNameTask { await profileNameTask.value; return }
        let task = Task {
            defer { profileNameTask = nil }
            while let id = coordinator?.verifiedAccount?.id {
                let key = environment.key("sharing.pendingProfileName.\(id)")
                guard let name = defaults.string(forKey: key) else { return }
                do {
                    if let profileNameUpdate { try await profileNameUpdate(name) }
                    else if let cloud { try await cloud.updateProfileName(accountID: id) }
                    else { return }
                } catch {
                    if coordinator?.verifiedAccount?.id != id { continue }
                    return
                }
                if coordinator?.verifiedAccount?.id == id, defaults.string(forKey: key) == name {
                    defaults.removeObject(forKey: key)
                }
            }
        }
        profileNameTask = task
        await task.value
    }

    @discardableResult
    /// Creates one invitation through the selected sharing service.
    func invite(scopes: Set<SharingScope>) async -> Bool {

        guard hasDisplayName, !scopes.isEmpty, !isManagingInvitations, !isChangingPublisher,
              !invitationCreated, invitation == nil else { return false }
        isManagingInvitations = true
        defer { isManagingInvitations = false }
        let session = invitationSession
        let prepared = await perform {
            #if DEBUG
            if self.isFixture && ProcessInfo.processInfo.arguments.contains("--sharing-qa-slow-invite") {
                try await Task.sleep(for: .seconds(5))
            }
            #endif
            guard session == self.invitationSession else { return }
            guard let coordinator = self.coordinator else { throw SharingError.accountUnavailable }
            do {
                try await coordinator.preparePublisher()
            } catch {
                guard session == self.invitationSession else { return }
                throw error
            }
            guard session == self.invitationSession else { return }
            if self.isFixture {
                _ = try await coordinator.propose(to: SharingFixtures.bob, scopes: scopes)
            } else {
                guard let cloud = self.cloud else { throw SharingError.unavailable }
                guard let account = coordinator.verifiedAccount else { throw SharingError.accountUnavailable }
                let invitation = cloud.invitation(id: session, scopes: scopes, accountID: account.id)
                guard session == self.invitationSession else { return }
                self.invitation = invitation
            }
            guard session == self.invitationSession else { return }
            self.invitationCreated = self.isFixture
        }
        return prepared && session == invitationSession
    }

    /// Clears the invitation and invalidates any pending invitation session.
    func clearInvitation() {
        invitationSession = UUID()
        invitation?.close()
        invitation = nil
        invitationCreated = false
    }

    /// The system activity result cannot prove delivery. Let a started save finish even after dismissal.
    func finishInvitation(_ provider: SharingCloudInvitation, showProgress: Bool) {
        provider.close()
        guard provider.started else { return }
        let accountID = coordinator?.identity?.id
        if showProgress, freshness.canCheckInvitations(at: .now) {
            checkingInvitationID = provider.id
            Task {
                try? await Task.sleep(for: .seconds(15))
                if checkingInvitationID == provider.id { checkingInvitationID = nil }
            }
        }
        preparingInvitations.insert(provider.id)
        Task {
            let saved = await provider.waitForPreparation()
            preparingInvitations.remove(provider.id)
            if !saved, checkingInvitationID == provider.id { checkingInvitationID = nil }
            guard accountID == coordinator?.identity?.id else { return }
            coordinator?.cacheInvitations()
            await refreshState(.changed, source: .invitation)
        }
    }

    func refreshInvitationLinks() async {
        guard pendingInvitations.contains(where: \.isUnboundLink),
              freshness.canCheckInvitations(at: .now) else { return }
        cloud?.recheckLinks()
        await refreshState(.changed, source: .invitation)
    }

    /// Clears the latest sharing action error.
    func clearError() { actionError = nil }

    @discardableResult
    /// Cloud confirmation is needed for ownership, but only this action stays busy.
    func useThisPublisher(on coordinator: SharingCoordinator) async -> Bool {
        guard !isChangingPublisher, !isManagingInvitations else { return false }
        isChangingPublisher = true
        defer { isChangingPublisher = false }
        return await perform(on: coordinator) {
            try await coordinator.takeOverPublisher()
            await coordinator.refresh(.changed)
        }
    }

    @discardableResult
    /// Reports local action completion and keeps failed forms available for retry.
    func perform(on actionCoordinator: SharingCoordinator? = nil, _ action: () async throws -> Void) async -> Bool {

        actionError = nil
        do {
            try await action()
            await finishSharingAction(on: actionCoordinator)
            return true
        } catch {
            if error as? SharingError == .publisherNotOwned { publisherNeedsConfirmation = true }
            actionError = SharingError.message(for: error)
            return false
        }
    }

    @discardableResult
    /// A saved permission decision is usable immediately; iCloud sync owns no sheet lock.
    func applyPermissionChange(on coordinator: SharingCoordinator, _ change: () throws -> Void) -> Bool {
        actionError = nil
        do {
            try change()
        } catch {
            actionError = SharingError.message(for: error)
            return false
        }
        Task {
            await coordinator.refresh(.changed)
            if coordinator.refreshFailure as? SharingError == .publisherNotOwned {
                publisherNeedsConfirmation = true
            }
            await finishSharingAction(on: coordinator)
        }
        return true
    }

    func importInvitation(_ metadata: CKShare.Metadata) async {
        guard UIDevice.current.userInterfaceIdiom == .phone else { return }
        guard let url = SharingSetupLink.url(for: metadata) else {
            SharingDiagnostics.log.error("Invitation handoff has no valid private setup link")
            dismissReceivedInvitation()
            importError = SharingError.message(for: SharingError.invalidConnection)
            return
        }
        await receiveInvitation(url: url) {
            guard let cloud = self.cloud else { throw SharingError.unavailable }
            return try await cloud.importInvitation(url: url, matching: metadata)
        }
    }

    func importInvitation(url: URL) async {
        guard SharingSetupLink.isSupported(url) else { return }
        await receiveInvitation(url: url) {
            guard let cloud = self.cloud else { throw SharingError.unavailable }
            return try await cloud.importInvitation(url: url)
        }
    }

    /// Show progress before the first network call. A dismissed or superseded
    /// handoff can still finish syncing, but cannot present a late sheet.
    func receiveInvitation(url: URL, load: () async throws -> UUID) async {
        guard UIDevice.current.userInterfaceIdiom == .phone else { return }
        let identity = SharingSetupLink.normalized(url)
        guard importingURL != identity else { return }
        SharingDiagnostics.log.notice("Invitation link opened")
        if invitationIDsBeforeOpening == nil {
            invitationIDsBeforeOpening = Set(SharingOverviewInvitations(runtime: self).ids)
        }
        let session = UUID()
        importSession = session
        importingURL = identity
        receivedInvitationID = nil
        importError = nil
        defaults.set(true, forKey: environment.key("sharing.used"))
        do {
            let id = try await load()
            SharingDiagnostics.log.notice("Invitation metadata imported")
            guard importSession == session else { return }
            if coordinator?.verifiedAccount == nil { await coordinator?.verifyAccount() }
            guard importSession == session else { return }
            coordinator?.cacheInvitations()
            receivedInvitationID = id
            invitationIDsBeforeOpening = nil
            await refreshState(.changed, source: .invitation)
        } catch {
            if let cloudError = error as? CKError {
                SharingDiagnostics.log.error("Invitation import failed, CloudKit code \(cloudError.code.rawValue, privacy: .public)")
            } else {
                SharingDiagnostics.log.error("Invitation import failed")
            }
            guard importSession == session else { return }
            invitationIDsBeforeOpening = nil
            importSession = nil
            importingURL = nil
            importError = SharingError.message(for: error)
        }
    }

    /// Reads the current system permission when returning from notification settings.
    func refreshNotificationSettings() async {
        guard !isFixture else { return }
        notificationAuthorization = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
        notificationsEnabled = notificationAuthorization == .authorized || notificationAuthorization == .provisional
    }

    /// Requests notification authorization for incoming sharing proposals.
    func requestNotifications() async {

        guard !isFixture else { return }
        notificationAuthorization = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
        guard notificationAuthorization == .notDetermined else { return }
        do {
            notificationsEnabled = try await UNUserNotificationCenter.current().requestAuthorization(
                options: [.alert, .sound, .badge]
            )
            if !isFixture { defaults.set(notificationsEnabled, forKey: "sharing.notifications") }
            notificationAuthorization = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
        } catch {
            notificationsEnabled = false
        }
    }

    /// An ordinary foreground refresh is also the fallback for silent-push delivery.
    func refreshIfUsed(settings: Settings, refresh: SharingRefresh = .current) async {
        guard !isFixture,
              UIDevice.current.userInterfaceIdiom == .phone,
              defaults.bool(forKey: environment.key("sharing.used"))
            else { return }
        await start(settings: settings, refresh: refresh)
    }

    /// Verifies an account notification before refreshing its sharing state.
    func accountDidChange(settings: Settings) async {

        guard !isFixture, UIDevice.current.userInterfaceIdiom == .phone,
              defaults.bool(forKey: environment.key("sharing.used")) else { return }
        dismissReceivedInvitation()
        deferredPush?.cancel()
        deferredPush = nil
        freshness = SharingFreshness()
        publicationFreshness = SharingFreshness()
        publicationRetryTask?.cancel()
        await coordinator?.verifyAccount()
        await refreshIfUsed(settings: settings, refresh: .changed)
    }

    /// Prunes expired proposals and snapshots while the app stays active.
    func expireWhileActive() async {

        guard !isFixture,
              UIDevice.current.userInterfaceIdiom == .phone,
              defaults.bool(forKey: environment.key("sharing.used"))
            else { return }
        while !Task.isCancelled {
            let next = coordinator?.nextExpiryDate() ?? Date.now.addingTimeInterval(60)
            do { try await Task.sleep(for: .seconds(max(0.01, next.timeIntervalSinceNow))) }
            catch { return }
            coordinator?.purgeExpiredCache()
        }
    }

    /// A dashboard pull is a low-priority opportunity. It cannot wake a peer
    /// and must not queue another full pass behind an upload already in flight.
    func dashboardDidRefresh(settings: Settings) {
        guard publicationTask == nil, publicationFreshness.shouldRefresh(at: .now) else { return }
        schedulePublication(settings: settings)
    }

    /// Custom energy estimates advance with time even without a HealthKit change.
    var sharesTimedEnergy: Bool {
        guard !isFixture, let coordinator, coordinator.verifiedAccount != nil, coordinator.isPublisher else { return false }
        return coordinator.connections.contains { $0.isReady(.today) }
    }

    func publishTimedEnergyWhileActive(settings: Settings) async {
        let activeSince = Date.now
        while !Task.isCancelled, sharesTimedEnergy, settings.usesCustomEnergy {
            let delay = publicationFreshness.nextTimedEnergyDelay(at: .now, activeSince: activeSince)
            do { try await Task.sleep(for: .seconds(max(1, delay))) } catch { return }
            guard !Task.isCancelled, sharesTimedEnergy, settings.usesCustomEnergy else { return }
            if let publicationTask {
                await publicationTask.value
            } else if publicationFreshness.nextTimedEnergyDelay(at: .now, activeSince: activeSince) == 0 {
                await publishCurrentWindow(settings: settings)
            }
        }
    }

    /// Debounces publication requests and records settings for an active pass.
    func schedulePublication(settings: Settings) {

        guard !isFixture, defaults.bool(forKey: environment.key("sharing.used")) else { return }
        // an active pass owns its network work so a new trigger requests one more pass with current inputs
        if let deadline = publicationFreshness.retryNotBefore, Date.now < deadline { return }
        if publicationTask != nil {
            requestedPublicationSettings = settings
            return
        }
        scheduledPublicationTask?.cancel()
        scheduledPublicationTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            self?.scheduledPublicationTask = nil
            await self?.publishCurrentWindow(settings: settings)
        }
    }

    /// Runs publication passes and awaits any coalesced follow-up.
    func publishCurrentWindow(settings: Settings) async {

        if let deadline = publicationFreshness.retryNotBefore, Date.now < deadline { return }
        scheduledPublicationTask?.cancel()
        scheduledPublicationTask = nil
        requestedPublicationSettings = settings
        if let publicationTask {
            await publicationTask.value
            return
        }
        let task = Task { [weak self] in
            guard let self else { return }
            defer { self.publicationTask = nil }
            while let settings = self.requestedPublicationSettings {
                self.requestedPublicationSettings = nil
                await self.publishWindow(settings: settings)
                if self.publicationFreshness.retryNotBefore != nil {
                    self.requestedPublicationSettings = nil
                    break
                }
            }
        }
        publicationTask = task
        // wait for the active pass and any coalesced follow-up before returning
        await task.value
    }

}

extension SharingRuntime {

    private enum RefreshSource: String {
        case routine, push, invitation, setup, visible
    }

    /// Loads account, invitation, and request state for startup or a visible refresh.
    private func refreshState(
        _ request: SharingRefresh = .current,
        scheduleNewGrants: Bool = true,
        source: RefreshSource = .routine
    ) async {

        #if DEBUG
        await refreshSamplePeople()
        #endif
        let now = Date.now
        if !isFixture, let deadline = freshness.retryNotBefore, now < deadline {
            let invalidated = source == .invitation || source == .push
            guard invalidated && freshness.shouldRefresh(at: now, changed: true) else {
                let server = freshness.serverRetryNotBefore.map { now < $0 } ?? false
                SharingDiagnostics.log.notice(
                    "Refresh deferred: \(source.rawValue, privacy: .public), server delay: \(server, privacy: .public)"
                )
                if source == .push { deferPushUntilServerDeadline() }
                return
            }
        }
        SharingDiagnostics.log.info("Refresh start: \(source.rawValue, privacy: .public)")
        defer { hasLoaded = true }
        if isFixture, !hasStarted { await prepareFixture() }
        hasStarted = true
        startConnectivityObservation()
        let previousGrants = readyPublicationGrants
        let handoff = receivedInvitationID == nil ? nil : importSession
        await coordinator?.refresh(request)
        if let handoff, importSession == handoff {
            importSession = nil
            if receivedInvitationState == .unavailable, let error = coordinator?.refreshFailure {
                importingURL = nil
                importError = SharingError.message(for: error)
            }
        }
        Task { await syncProfileName() }
        if !readyPublicationGrants.subtracting(previousGrants).isEmpty {
            SharingDiagnostics.log.notice("New sharing permissions ready")
            if scheduleNewGrants { schedulePublication(settings: .shared) }
        }
        if let error = coordinator?.refreshFailure {
            if error as? SharingError == .publisherNotOwned { publisherNeedsConfirmation = true }
            freshness.failed(at: .now, serverDelay: (error as? CKError)?.retryAfterSeconds)
        } else if case .available = coordinator?.accountStatus {
            freshness.succeeded(at: .now)
        } else {
            freshness.failed(at: .now)
        }
        await advanceFixturePeer()
        #if DEBUG
        await refreshSamplePeople()
        #endif
        updateHealthObservation()
        if coordinator?.isPublisher == true { publisherNeedsConfirmation = false }
        await refreshNotificationSettings()
        if cloud != nil { UIApplication.shared.registerForRemoteNotifications() }
        await notifyNewRequests()
    }

    /// New consent needs a first upload; incoming card changes do not.
    private var readyPublicationGrants: Set<String> {
        guard let coordinator, coordinator.isPublisher, let identity = coordinator.identity else { return [] }
        return Set(coordinator.connections.flatMap { connection in
            connection.grants.filter {
                connection.isReady($0.scope)
                    && !coordinator.state.unverifiedGrants.contains(SharingGrantKey(connection.id, $0))
            }.map {
                "\(identity.id)/\(connection.id)/\($0.scope.rawValue)/\($0.generation)"
            }
        })
    }

    /// A deferred push is still an invalidation. An unrelated local failure
    /// must not extend the server deadline for it.
    private func deferPushUntilServerDeadline() {
        guard deferredPush == nil, let deadline = freshness.serverRetryNotBefore else { return }
        deferredPush = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(max(0, deadline.timeIntervalSinceNow))) }
            catch { return }
            guard let self, !Task.isCancelled else { return }
            self.deferredPush = nil
            await self.refreshState(.changed, source: .push)
        }
    }

    /// Coalesces network recovery notifications without republishing incoming cards.
    private func remoteDataChanged() {
        remoteChangePending = true
        guard remoteRefreshTask == nil else { return }
        remoteRefreshTask = Task { [weak self] in
            guard let self else { return }
            defer { self.remoteRefreshTask = nil }
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            while self.remoteChangePending, !Task.isCancelled {
                self.remoteChangePending = false
                if let deadline = self.freshness.retryNotBefore, deadline > .now {
                    do { try await Task.sleep(for: .seconds(deadline.timeIntervalSinceNow)) } catch { return }
                }
                await self.refreshState(.changed)
            }
        }
    }

    private func startConnectivityObservation() {
        guard !isFixture, networkMonitor == nil else { return }
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            let available = path.status == .satisfied
            Task { @MainActor [weak self] in
                guard let self else { return }
                let recovered = self.networkWasAvailable == false && available
                self.networkWasAvailable = available
                if recovered {
                    self.remoteDataChanged()
                    self.schedulePublication(settings: .shared)
                }
            }
        }
        networkMonitor = monitor
        monitor.start(queue: DispatchQueue(label: "com.count.kcal.sharing-connectivity"))
    }

    private func finishSharingAction(on actionCoordinator: SharingCoordinator?) async {
        #if DEBUG
        if actionCoordinator != nil && actionCoordinator === samplePeople?.coordinator {
            await refreshSamplePeople()
            return
        }
        #endif
        await advanceFixturePeer()
        #if DEBUG
        await refreshSamplePeople()
        #endif
        updateHealthObservation()
        schedulePublication(settings: .shared)
        if coordinator?.isPublisher == true { publisherNeedsConfirmation = false }
    }

}

extension SharingRuntime {

    /// Starts HealthKit observation only while this device owns a verified live lease.
    private func updateHealthObservation() {
        if cloud != nil, let coordinator, coordinator.isPublisher,
           case .available = coordinator.accountStatus {
            healthObserver.start { [weak self] in await self?.publishCurrentWindow(settings: .shared) }
        } else { healthObserver.stop() }
    }

    /// Reads permitted days and publishes only measurements from the current policy.
    private func publishWindow(settings: Settings) async {

        guard let coordinator, coordinator.isPublisher,
              case .available = coordinator.accountStatus else { return }
        SharingDiagnostics.log.notice("Publication started")
        let lease = coordinator.state.publisherLease
        let policy = HealthSnapshotPolicy(settings: settings)
        let sourceRevision = repository.revision
        let calendar = Calendar.current
        let now = Date.now
        let needsCards = coordinator.connections.contains { !$0.scopes.intersection([.today, .history]).isEmpty }
        let needsHistory = coordinator.connections.contains { $0.scopes.contains(.history) }
        let needsStreak = coordinator.connections.contains { $0.scopes.contains(.goals) }
        let offsets = needsCards ? [0] + (needsHistory ? (1...SharingDateWindow.historyDayCount).map { -$0 } : []) : []
        var streakSnapshot: CalorieCardSnapshot?
        if needsStreak {
            let summary = await SharingStreakBuilder.build(
                repository: repository,
                settings: settings
            )
            if sourceRevision == repository.revision, policy == HealthSnapshotPolicy(settings: settings),
               Calendar.current.isDateInToday(now), calendar.timeZone == Calendar.current.timeZone,
               coordinator.state.publisherLease == lease {
                streakSnapshot = SharingStreakBuilder.snapshot(summary, settings: settings, now: now)
            }
        }
        var snapshots: [CalorieCardSnapshot] = []
        for offset in offsets {
            guard !Task.isCancelled, coordinator.state.publisherLease == lease,
                  case .available = coordinator.accountStatus,
                  let date = calendar.date(byAdding: .day, value: offset, to: now) else {
                snapshots.removeAll()
                streakSnapshot = nil
                break
            }
            let sample = await repository.fetchDailySnapshot(for: date, policy: policy, now: now)
            // abort if the source, unit, calendar, or publisher authority changed
            guard policy == HealthSnapshotPolicy(settings: settings),
                  sourceRevision == repository.revision,
                  calendar.timeZone == Calendar.current.timeZone,
                  coordinator.state.publisherLease == lease,
                  case .available = coordinator.accountStatus else {
                snapshots.removeAll()
                streakSnapshot = nil
                break
            }
            guard let snapshot = CalorieCardSnapshotBuilder.build(
                sample: sample,
                settings: settings,
                calendar: calendar
            ) else { continue }
            snapshots.append(snapshot)
        }
        // ordinary failures do not stop other dates or peers, and every pass tries retention cleanup
        let failureMessage = String(localized: "Sharing could not finish updating. Count.kcal will retry.")
        do {
            try await coordinator.publish(snapshots: snapshots, streakSnapshot: streakSnapshot)
            SharingDiagnostics.log.notice("Publication completed")
            publicationFreshness.succeeded(at: .now)
            publicationRetryTask?.cancel()
            publicationRetryTask = nil
            if actionError == failureMessage { actionError = nil }
        } catch {
            SharingDiagnostics.log.notice("Publication deferred")
            actionError = failureMessage
            publicationFreshness.failed(at: .now, serverDelay: (error as? CKError)?.retryAfterSeconds)
            publicationRetryTask?.cancel()
            let delay = max(1, publicationFreshness.retryNotBefore?.timeIntervalSinceNow ?? 5)
            let reconcileGrants = error as? SharingError == .staleGeneration
            publicationRetryTask = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(delay)) } catch { return }
                guard !Task.isCancelled, let self else { return }
                // Rebuild a rejected atomic batch with just the grants that survived a reduction.
                if reconcileGrants { await self.refreshState(.changed, scheduleNewGrants: false) }
                guard !Task.isCancelled else { return }
                await self.publishCurrentWindow(settings: settings)
            }
        }
    }

    /// Claims a verified incoming proposal before adding its local notification.
    private func notifyNewRequests() async {

        guard let notificationStore else { return }
        let now = Date.now
        try? notificationStore.expireRequestAlerts(now: now)
        guard !isFixture, notificationsEnabled, let coordinator,
              case .available(let account) = coordinator.accountStatus,
              coordinator.identity?.id == account.id else { return }
        for proposal in coordinator.connections.compactMap(\.proposal) {
            guard (try? notificationStore.claimRequestAlert(
                proposal,
                verifiedAccountID: account.id,
                now: now
            )) == true else { continue }
            let content = UNMutableNotificationContent()
            content.title = String(localized: "Sharing request")
            content.body = String(localized: "Open Sharing in Count.kcal to review a request.")
            content.sound = .default
            try? await UNUserNotificationCenter.current().add(
                UNNotificationRequest(
                    identifier: "\(account.id):\(proposal.id.uuidString)",
                    content: content,
                    trigger: nil
                )
            )
        }
    }
}

extension SharingRuntime {

    #if DEBUG
    /// Serializes sample setup, including rapid toggles and live connection changes.
    func refreshSamplePeople() async {
        if let samplePeopleRefreshTask {
            samplePeopleRefreshAgain = true
            await samplePeopleRefreshTask.value
            return
        }
        let task = Task {
            defer { samplePeopleRefreshTask = nil }
            repeat {
                samplePeopleRefreshAgain = false
                guard samplePeopleEnabled, !isFixture || Self.usesDashboardFixture else {
                    samplePeople = nil
                    return
                }
                do {
                    if samplePeople == nil { samplePeople = try SharingSamplePeople() }
                    try await samplePeople?.refresh()
                } catch {
                    actionError = String(localized: "Sample sharing could not be loaded.")
                }
            } while samplePeopleRefreshAgain
        }
        samplePeopleRefreshTask = task
        await task.value
    }
    #endif


}

extension SharingRuntime {

    /// Synchronizes the synthetic peer after a fixture action.
    private func advanceFixturePeer() async {
        #if DEBUG
        guard isFixture, let coordinator, let peer = fixturePeer,
              !ProcessInfo.processInfo.arguments.contains("--sharing-qa-rollover") else { return }
        do { try await SharingFixtures.synchronize(peer: peer, recipient: coordinator, now: .now) }
        catch { actionError = String(localized: "Sample sharing could not be loaded.") }
        #endif
    }

    /// Creates the selected fake connection and sample cards for simulator runs.
    private func prepareFixture() async {

        #if DEBUG
        guard let coordinator, let peer = fixturePeer else { return }
        await coordinator.verifyAccount()
        await peer.verifyAccount()
        do {
            let arguments = ProcessInfo.processInfo.arguments
            if arguments.contains("--sharing-qa-initial-request"),
               let recipient = coordinator.identity {
                let scopes: Set<SharingScope> = arguments.contains("--sharing-qa-goals-only")
                    ? [.goals] : [.today, .history]
                try await peer.propose(to: recipient, scopes: scopes)
                await coordinator.refresh()
                return
            }
            if arguments.contains("--sharing-qa-empty") {
                if arguments.contains("--sharing-qa-received-invitation") { receivedInvitationID = UUID() }
                return
            }
            var bob = SharingFixtures.bob
            if arguments.contains("--sharing-qa-long-name") { bob.displayName = "Alexandria Charlotte von Winterthur" }
            let scopes: Set<SharingScope> = arguments.contains("--sharing-qa-goals") ? [.today, .history, .goals]
                : arguments.contains("--sharing-qa-goals-only") ? [.goals]
                : arguments.contains("--sharing-qa-outgoing-request") ? [.history]
                : arguments.contains("--sharing-qa-expansion-request") ? [.today]
                : arguments.contains("--sharing-qa-history") ? [.history] : [.today, .history]
            let id = try await coordinator.propose(to: bob, scopes: scopes)
            await peer.refresh()
            if let proposal = peer.connections.first(where: { $0.id == id })?.proposal {
                try await peer.accept(connectionID: id, proposalID: proposal.id)
            }
            await coordinator.refresh()
            await peer.refresh()
            await coordinator.refresh()
            try await coordinator.takeOverPublisher()
            try await peer.takeOverPublisher()
            if arguments.contains("--sharing-qa-rollover"), let server = fixtureServer {
                // Replay the two independent deliveries after a night without publication.
                try await SharingFixtures.synchronize(peer: peer, recipient: coordinator, now: server.clock())
                server.clock = { .now }
                coordinator.purgeExpiredCache()
                receivedInvitationID = id
                if arguments.contains("--sharing-qa-resume") {
                    Task {
                        do {
                            try await Task.sleep(for: .seconds(6))
                            let now = Date.now
                            try await peer.publish(snapshot: SharingFixtures.snapshot(
                                day: now, capturedAt: now, timeZone: .current, consumed: 1750
                            ))
                            await coordinator.refresh()
                            try await Task.sleep(for: .seconds(4))
                            try await SharingFixtures.synchronize(peer: peer, recipient: coordinator, now: .now)
                        } catch {
                            actionError = String(localized: "Sample sharing could not be loaded.")
                        }
                    }
                }
                return
            }
            try await SharingFixtures.synchronize(peer: peer, recipient: coordinator, now: .now)
            if arguments.contains("--sharing-qa-pending") { fixtureServer?.failRevocationDirections = [.incoming] }
            if arguments.contains("--sharing-qa-outgoing-request") {
                try await coordinator.changeScopes(connectionID: id, to: [.today, .history])
            } else if arguments.contains("--sharing-qa-expansion-request") {
                try await peer.changeScopes(connectionID: id, to: [.today, .history])
                await coordinator.refresh()
            } else if arguments.contains("--sharing-qa-request") {
                try await peer.changeScopes(connectionID: id, to: [])
                await coordinator.refresh()
                try await peer.changeScopes(connectionID: id, to: [.today, .history])
                await coordinator.refresh()
            }
            if arguments.contains("--sharing-qa-received-invitation") { receivedInvitationID = id }
        } catch {
            actionError = String(localized: "Sample sharing could not be loaded.")
        }
        #endif
    }

}
