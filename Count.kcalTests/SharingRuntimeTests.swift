import Foundation
import CloudKit
import HealthKit
import SwiftUI
import Testing
import UIKit
@testable import Count_kcal

@Suite(.serialized, .timeLimit(.minutes(1)))
@MainActor
/// Runtime tests for action overlap, removal, and publication coordination.
struct SharingRuntimeTests {

    @Test
    func manualInvitationChecksRespectServerThrottlingButCanRetryLocalFailures() {
        let now = Date.now
        var freshness = SharingFreshness()
        freshness.failed(at: now)
        #expect(!freshness.shouldRefresh(at: now))
        #expect(freshness.canCheckInvitations(at: now))
        freshness.failed(at: now, serverDelay: 120)
        #expect(!freshness.canCheckInvitations(at: now.addingTimeInterval(119)))
        #expect(freshness.canCheckInvitations(at: now.addingTimeInterval(120)))
    }

    @Test
    func missingIncomingSetupClearsOnlyItsOwnWaitAfterSuccessfulDiscovery() {
        let removed = SharingPendingInvitation(id: UUID(), stage: .awaitingInviter)
        let waiting = SharingPendingInvitation(id: UUID(), stage: .awaitingInviter)
        let link = savedLink()
        let selected = savedLink(selected: true)
        var rows = [removed, waiting, link, selected]
        rows.removeMissingWaits(discovered: [waiting.id])
        #expect(rows == [waiting, link, selected])
    }

    @Test
    func duplicateRequiresADifferentLiveConnectionForTheExactSameAccountPair() async throws {
        let session = try RuntimeSession()
        defer { session.cleanUp() }
        await session.alice.verifyAccount()
        let alice = SharingFixtures.alice.id
        let bob = SharingFixtures.bob.id
        let id = try await session.alice.propose(to: SharingFixtures.bob)
        var connection = try #require(session.alice.connections.first)
        let other = UUID()
        let now = Date.now
        #expect(!connection.blocksInvitation(id: id, owner: alice, peer: bob, now: now))
        #expect(!connection.blocksInvitation(id: other, owner: alice, peer: "another-account", now: now))
        #expect(!connection.blocksInvitation(id: other, owner: "another-owner", peer: bob, now: now))
        #expect(connection.blocksInvitation(id: other, owner: alice, peer: bob, now: now))
        connection.proposal?.expiresAt = now
        #expect(!connection.blocksInvitation(id: other, owner: alice, peer: bob, now: now))
        connection.proposal = nil
        connection.firstAcceptedAt = now
        #expect(connection.blocksInvitation(id: other, owner: alice, peer: bob, now: now))
        connection.removed = true
        #expect(!connection.blocksInvitation(id: other, owner: alice, peer: bob, now: now))
    }

    @Test
    func closingUnusedProviderRejectsLatePreparation() async throws {
        var saves = 0
        let provider = SharingCloudInvitation(
            id: UUID(), container: CKContainer(identifier: CloudKitSharingTransport.containerIdentifier)
        ) {
            saves += 1
            return CKShare(rootRecord: CKRecord(recordType: "Setup"))
        }
        provider.close()
        await #expect(throws: SharingError.invalidConnection) { try await provider.prepareShare() }
        #expect(!provider.started)
        #expect(saves == 0)
    }

    @Test
    func closingProviderDoesNotDiscardAnInFlightSave() async throws {
        let gate = SharingFakeGate()
        let share = CKShare(rootRecord: CKRecord(recordType: "Setup"))
        let provider = SharingCloudInvitation(
            id: UUID(), container: CKContainer(identifier: CloudKitSharingTransport.containerIdentifier)
        ) {
            await gate.suspend()
            return share
        }
        let preparing = Task { try await provider.prepareShare() }
        await gate.waitUntilSuspended()
        provider.close()
        #expect(provider.started && provider.share == nil)
        gate.resume()
        await provider.waitForPreparation()
        #expect(try await preparing.value === share)
        #expect(provider.share === share)
    }

    private func savedLink(id: UUID = UUID(), selected: Bool = false, expiry: Date = .distantFuture)
        -> SharingPendingInvitation {
        SharingPendingInvitation(id: id, stage: .outgoing(
            name: nil, scopes: [.history], createdAt: .now, expiresAt: expiry, hasRecipient: selected
        ))
    }

    @Test
    func selectedRecipientSurvivesEmptyReadAndOtherLinksRemainIndependent() async throws {
        let session = try RuntimeSession()
        defer { session.cleanUp() }
        let first = savedLink()
        let second = savedLink()
        let confirmed = savedLink(id: first.id, selected: true)
        session.aliceTransport.pendingInvitations = [first, second, savedLink(expiry: .distantPast)]
        await session.alice.refresh()
        #expect(session.alice.outgoingInvitations?.drafts == [first.id, second.id])
        #expect(session.runtime.setupWaits.isEmpty)
        session.aliceTransport.pendingInvitations.record(confirmed)
        session.aliceTransport.pendingInvitations.record(first)
        await session.alice.refresh()
        #expect(session.alice.outgoingInvitations?.drafts == [first.id, second.id])
        #expect(!session.runtime.hasIncomingInvitation)
        session.server.failFetch = true
        await session.alice.refresh()
        #expect(session.runtime.pendingInvitations == [confirmed, second])
        let restored = SharingCoordinator(store: try SharingStore(path: session.database.path),
            transport: session.server.transport(for: SharingFixtures.alice))
        await restored.refresh()
        #expect(restored.state.pendingInvitations == [confirmed, second])
    }

    @Test
    func offlineWithdrawalSurvivesRelaunchAndRetriesOnlyForItsOwner() async throws {
        let session = try RuntimeSession()
        defer { session.cleanUp() }
        let link = savedLink()
        session.aliceTransport.pendingInvitations = [link]
        await session.alice.refresh()
        session.aliceTransport.status = .uncertain
        await session.alice.verifyAccount()
        try session.alice.enqueueInvitationCancellations(#require(session.alice.outgoingInvitations))
        await session.alice.refresh()
        #expect(session.aliceTransport.withdrawnIDs.isEmpty)
        let store = try SharingStore(path: session.database.path)
        let transport = session.server.transport(for: SharingFixtures.alice)
        let restored = SharingCoordinator(store: store, transport: transport)
        transport.failWithdrawal = true
        await restored.refresh()
        #expect(restored.state.invitationWithdrawals == [link.id])
        #expect(restored.state.pendingInvitations == [link])
        transport.status = .signedOut
        await restored.verifyAccount()
        #expect(restored.state.pendingInvitations.isEmpty)
        #expect(try store.load(accountID: SharingFixtures.alice.id).invitationWithdrawals == [link.id])
        transport.status = .available(SharingFixtures.alice)
        transport.failWithdrawal = false
        await restored.refresh()
        #expect(transport.withdrawnIDs == [link.id])
        #expect(restored.state.pendingInvitations.isEmpty)
        #expect(restored.state.invitationWithdrawals.isEmpty)
    }

    @Test
    func proposalSupersedesMetadataAndPausedSharingIsNeverWithdrawnAsAnInvitation() async throws {
        let session = try RuntimeSession()
        defer { session.cleanUp() }
        await session.alice.verifyAccount()
        let id = try await session.alice.propose(to: SharingFixtures.bob)
        session.aliceTransport.pendingInvitations = [savedLink(id: id, selected: true)]
        await session.alice.refresh()
        let batch = try #require(session.alice.outgoingInvitations)
        #expect(batch.drafts.isEmpty)
        var connection = try #require(session.alice.connections.first)
        #expect(batch.proposals[id] == connection.proposal?.id)
        #expect(connection.withdrawableInvitation(for: SharingFixtures.bob.id) == nil)
        connection.firstAcceptedAt = .now
        #expect(connection.withdrawableInvitation(for: SharingFixtures.alice.id) == nil)
    }

    @Test
    func uncertainAccountRetainsOfflineNameAndConsentButBlocksProfileWrites() async throws {
        var uploads: [String] = []
        let session = try RuntimeSession(profileNameUpdate: { uploads.append($0) })
        defer { session.cleanUp() }
        await session.bob.verifyAccount()
        let id = try await session.bob.propose(to: SharingFixtures.alice)
        await session.alice.refresh()
        let proposal = try #require(session.alice.connections.first?.proposal)
        session.aliceTransport.status = .uncertain
        await session.alice.verifyAccount()
        #expect(session.runtime.hasDisplayName)
        #expect(session.runtime.displayName == "Alice")
        #expect(!session.runtime.saveName("Offline edit"))
        session.defaults.set("Alice", forKey: "sharing.pendingProfileName.\(SharingFixtures.alice.id)")
        await session.runtime.syncProfileName()
        #expect(uploads.isEmpty)
        try session.alice.enqueueAcceptance(connectionID: id, proposalID: proposal.id)
        #expect(session.alice.state.pendingMutations.count == 1)
        session.aliceTransport.status = .available(SharingFixtures.alice)
        await session.alice.refresh()
        await session.runtime.syncProfileName()
        #expect(uploads == ["Alice"])
        #expect(session.server.connections[id]?.scopes == [.today])
        session.aliceTransport.status = .signedOut
        await session.alice.verifyAccount()
        #expect(session.runtime.displayName.isEmpty)
    }

    @Test
    func profileEditsStayWithTheirVerifiedAccountAcrossAnInFlightSwitch() async throws {
        let gate = SharingFakeGate()
        var uploaded: [String] = []
        let session = try RuntimeSession(profileNameUpdate: { name in
            uploaded.append(name)
            if uploaded.count == 1 { await gate.suspend() }
        })
        defer { session.cleanUp() }
        session.defaults.set("Unowned", forKey: "sharing.displayName")
        session.defaults.set("Unowned", forKey: "sharing.pendingProfileName")
        #expect(session.runtime.displayName.isEmpty)
        #expect(!session.runtime.saveName("Unverified"))
        await session.alice.verifyAccount()
        #expect(session.runtime.saveName("Alice Pending"))
        await gate.waitUntilSuspended()
        session.aliceTransport.status = .available(SharingFixtures.bob)
        await session.alice.verifyAccount()
        #expect(session.runtime.displayName.isEmpty)
        #expect(session.runtime.saveName("Bob Updated"))
        gate.resume()
        await session.runtime.syncProfileName()
        #expect(uploaded == ["Alice Pending", "Bob Updated"])
        #expect(session.defaults.string(forKey: "sharing.pendingProfileName.\(SharingFixtures.alice.id)") == "Alice Pending")
        session.aliceTransport.status = .signedOut
        await session.alice.verifyAccount()
        #expect(session.runtime.displayName.isEmpty)
        session.aliceTransport.status = .available(SharingFixtures.alice)
        await session.alice.verifyAccount()
        #expect(session.runtime.displayName == "Alice Pending")
        await session.runtime.syncProfileName()
        #expect(uploaded == ["Alice Pending", "Bob Updated", "Alice Pending"])
    }

    @Test
    func refreshStaysActiveUntilSharedCardsFinishLoading() async throws {
        let session = try RuntimeSession()
        defer { session.cleanUp() }
        _ = try await session.connect(scopes: [.today])
        await session.alice.refresh()
        session.server.pauseNextFetch = true
        let refresh = Task { await session.alice.refresh() }
        await session.server.fetchGate.waitUntilSuspended()
        #expect(session.alice.isRefreshing)
        session.server.fetchGate.resume()
        await refresh.value
        #expect(!session.alice.isRefreshing)
    }

    @Test
    /// Checks that a queued pause removes shared values before the phone builds the watch snapshot.
    func pendingWatchPauseChangesObservedInputsBeforeSnapshotIsBuilt() async throws {
        let session = try RuntimeSession()
        defer { session.cleanUp() }
        let id = try await session.connect(scopes: [.today, .history, .goals])
        let connection = try #require(session.alice.connections.first)
        let request = WatchSharingPauseRequest(
            accountID: SharingFixtures.alice.id,
            connectionID: id,
            revision: connection.revision
        )
        session.defaults.set(try PropertyListEncoder().encode([request]), forKey: "sharing.watchPauses")
        let phone = WatchSharingPhone(defaults: session.defaults)
        let before = WatchSharingSource(session.alice)
        session.server.pauseNextFetch = true

        phone.processPending(runtime: session.runtime)
        let snapshot = try #require(WatchSharingSnapshot(runtime: session.runtime, hidesGoalStatus: false))
        let person = try #require(snapshot.people.first { $0.id == id })
        #expect(person.scopes.isEmpty)
        #expect(person.today == nil && person.history.isEmpty && person.streak == nil)
        #expect(person.isRemovingAccess)
        #expect(WatchSharingSource(session.alice) != before)
        let after = WatchSharingSource(session.alice)
        phone.processPending(runtime: session.runtime)
        #expect(WatchSharingSource(session.alice) == after)

        await session.server.fetchGate.waitUntilSuspended()
        session.server.fetchGate.resume()
        await session.alice.refresh(.changed)
    }

    @Test
    /// Checks that the phone saves access removal locally and accepts a duplicate pause request.
    func watchPauseUsesDurableQueueBeforeCloudReturns() async throws {
        let session = try RuntimeSession()
        defer { session.cleanUp() }
        let id = try await session.connect(scopes: [.today, .history, .goals])
        let connection = try #require(session.alice.connections.first)
        let request = WatchSharingPauseRequest(
            accountID: SharingFixtures.alice.id,
            connectionID: id,
            revision: connection.revision
        )
        session.server.pauseNextFetch = true
        #expect(WatchSharingPhone.apply(request, runtime: session.runtime) == .saved)
        #expect(session.alice.connections.first?.scopes.isEmpty == true)
        #expect(!session.alice.pendingRevocations.isEmpty)
        #expect(WatchSharingPhone.apply(request, runtime: session.runtime) == .saved)
        await session.server.fetchGate.waitUntilSuspended()
        session.server.fetchGate.resume()
        await session.alice.refresh(.changed)
    }

    @Test
    /// Checks that an old account or consent revision cannot pause the current connection.
    func watchPauseRejectsWrongAccountAndChangedConsent() async throws {
        let session = try RuntimeSession()
        defer { session.cleanUp() }
        let id = try await session.connect(scopes: [.today])
        let revision = try #require(session.alice.connections.first?.revision)
        let wrongAccount = WatchSharingPauseRequest(accountID: "other", connectionID: id, revision: revision)
        let oldConsent = WatchSharingPauseRequest(
            accountID: SharingFixtures.alice.id,
            connectionID: id,
            revision: revision - 1
        )
        #expect(WatchSharingPhone.apply(wrongAccount, runtime: session.runtime) == .changed)
        #expect(WatchSharingPhone.apply(oldConsent, runtime: session.runtime) == .changed)
        #expect(session.alice.connections.first?.scopes == [.today])
    }

    @Test
    /// Checks that the watch receives permitted content and the viewer’s goal-icon preference.
    func watchProjectionUsesOnlyPermittedCardsAndHonorsViewerPreference() async throws {
        let session = try RuntimeSession()
        defer { session.cleanUp() }
        let id = try await session.connect(scopes: [.today])
        try await session.bob.preparePublisher()
        let now = Date.now
        try await session.bob.publish(snapshot: SharingFixtures.snapshot(day: now, capturedAt: now, goalReached: true))
        await session.alice.refresh()
        let watch = try #require(WatchSharingSnapshot(runtime: session.runtime, hidesGoalStatus: true))
        let person = try #require(watch.people.first)
        #expect(person.id == id)
        #expect(person.today != nil)
        #expect(person.today?.now.visibleGoalReached == nil)
        #expect(person.streak == nil)
        #expect(watch.hidesGoalStatus)
        #expect(person.history.isEmpty)
        try session.alice.enqueueScopeChange(connectionID: id, to: [])
        let paused = try #require(WatchSharingSnapshot(runtime: session.runtime, hidesGoalStatus: false)?.people.first)
        #expect(paused.today == nil)
        #expect(paused.history.isEmpty)
        #expect(paused.streak == nil)
        #expect(!paused.canPause)
    }

    @Test
    /// Checks that the new display name is visible and saved locally while the cloud write is pending.
    func nameSaveFinishesBeforeCloudProfileWrite() async throws {
        let gate = SharingFakeGate()
        let session = try RuntimeSession(profileNameUpdate: { _ in await gate.suspend() })
        await session.alice.verifyAccount()
        defer { session.cleanUp() }
        #expect(session.runtime.saveName("Alice Updated"))
        #expect(session.runtime.displayName == "Alice Updated")
        #expect(session.defaults.string(forKey: "sharing.displayName.\(SharingFixtures.alice.id)") == "Alice Updated")
        await gate.waitUntilSuspended()
        gate.resume()
        await session.runtime.syncProfileName()
    }

    @Test
    /// Checks that local permission decisions take effect while the server refresh is suspended.
    func localPermissionActionsFinishBeforeCloudRefresh() async throws {
        for action in ["pause", "remove", "cancel"] {
            let session = try RuntimeSession()
            defer { session.cleanUp() }
            let id: UUID
            if action == "cancel" {
                await session.alice.verifyAccount()
                id = try await session.alice.propose(to: SharingFixtures.bob)
            } else {
                id = try await session.connect(scopes: [.today])
            }
            let proposalID = session.alice.connections.first?.proposal?.id
            session.server.pauseNextFetch = true
            let saved = session.runtime.applyPermissionChange(on: session.alice) {
                switch action {
                    case "pause": try session.alice.enqueueScopeChange(connectionID: id, to: [])
                    case "remove": try session.alice.enqueueRemoval(connectionID: id)
                    default: try session.alice.enqueueCancellation(connectionID: id, proposalID: try #require(proposalID))
                }
            }
            await session.server.fetchGate.waitUntilSuspended()
            #expect(saved)
            switch action {
                case "pause": #expect(session.alice.connections.first?.scopes.isEmpty == true)
                case "remove": #expect(session.alice.connections.isEmpty)
                default: #expect(session.alice.connections.first?.proposal == nil)
            }
            session.server.fetchGate.resume()
            await session.alice.refresh(.changed)
        }
    }

    @Test
    /// Checks that relaunch restores the pending profile edit and uploads the latest saved name.
    func failedProfileUpdateSurvivesRelaunchAndRetriesLatestName() async throws {
        let session = try RuntimeSession(profileNameUpdate: { _ in throw SharingError.unavailable })
        await session.alice.verifyAccount()
        defer { session.cleanUp() }
        #expect(session.runtime.saveName("Alice Updated"))
        await session.runtime.syncProfileName()
        #expect(session.defaults.string(forKey: "sharing.pendingProfileName.\(SharingFixtures.alice.id)") == "Alice Updated")
        var uploaded: [String] = []
        let restored = SharingRuntime(
            coordinator: session.alice,
            store: try SharingStore(path: session.database.path),
            repository: session.repository,
            defaults: session.defaults,
            profileNameUpdate: { uploaded.append($0) }
        )
        #expect(restored.displayName == "Alice Updated")
        #expect(restored.saveName("Latest Name"))
        await restored.syncProfileName()
        #expect(uploaded == ["Latest Name"])
        #expect(session.defaults.string(forKey: "sharing.pendingProfileName.\(SharingFixtures.alice.id)") == nil)
    }

    @Test
    /// Checks that a newer name is sent after the pending write for the previous name finishes.
    func newerNameWinsWhileEarlierProfileWriteIsHeld() async throws {
        let gate = SharingFakeGate()
        var uploaded: [String] = []
        let session = try RuntimeSession(
            profileNameUpdate: { name in
                uploaded.append(name)
                if uploaded.count == 1 { await gate.suspend() }
            }
        )
        await session.alice.verifyAccount()
        defer { session.cleanUp() }
        #expect(session.runtime.saveName("First Name"))
        await gate.waitUntilSuspended()
        #expect(session.runtime.saveName("Latest Name"))
        #expect(session.runtime.displayName == "Latest Name")
        gate.resume()
        await session.runtime.syncProfileName()
        #expect(uploaded == ["First Name", "Latest Name"])
        #expect(session.defaults.string(forKey: "sharing.pendingProfileName.\(SharingFixtures.alice.id)") == nil)
    }

    @Test
    /// Checks that dismissed invitation work cannot create a connection or present a late invitation.
    func dismissedInvitationCannotCreateOrPresentALateRequest() async throws {
        let session = try RuntimeSession()
        defer { session.cleanUp() }
        await session.alice.verifyAccount()
        let runtime = SharingRuntime(
            coordinator: session.alice,
            store: try SharingStore(),
            repository: session.repository,
            defaults: session.defaults,
            isFixture: true
        )
        session.server.pauseNextPublisherClaim = true
        let invitation = Task { await runtime.invite(scopes: [.today]) }
        await session.server.publisherGate.waitUntilSuspended()
        #expect(runtime.isManagingInvitations)
        runtime.clearInvitation()
        session.server.publisherGate.resume()
        #expect(!(await invitation.value))
        #expect(!runtime.isManagingInvitations)
        #expect(!runtime.invitationCreated && runtime.invitation == nil)
        #expect(session.server.connections.isEmpty)
        #expect(await runtime.invite(scopes: [.today]))
    }

    @Test
    /// Checks that local name and permission edits remain available during a publisher change.
    func publisherChangeDoesNotBlockNameSaveOrPermissionChanges() async throws {
        let session = try RuntimeSession()
        defer { session.cleanUp() }
        let id = try await session.connect(scopes: [.today])
        session.server.pauseNextPublisherClaim = true
        let change = Task { await session.runtime.useThisPublisher(on: session.alice) }
        await session.server.publisherGate.waitUntilSuspended()
        #expect(session.runtime.isChangingPublisher)
        #expect(session.runtime.saveName("New Name"))
        #expect(session.runtime.applyPermissionChange(on: session.alice) {
            try session.alice.enqueueScopeChange(connectionID: id, to: [])
        })
        #expect(session.alice.connections.first?.scopes.isEmpty == true)
        #expect(session.runtime.displayName == "New Name")
        session.server.publisherGate.resume()
        #expect(await change.value)
        #expect(!session.runtime.isChangingPublisher)
        await session.runtime.syncProfileName()
    }

    @Test
    /// Checks that a saved permission request can be withdrawn before synchronization completes.
    func permissionRequestDoesNotLockTheSheetWhileSyncIsHeld() async throws {
        let session = try RuntimeSession()
        defer { session.cleanUp() }
        let id = try await session.connect(scopes: [.today, .history])
        var draft = SharingPermissionDraft(
            connection: try #require(session.alice.connections.first),
            accountID: SharingFixtures.alice.id
        )
        draft.goals = true
        let scopes = draft.scopes
        session.server.pauseNextFetch = true
        let saved = session.runtime.applyPermissionChange(on: session.alice) {
            try session.alice.enqueueScopeChange(connectionID: id, to: scopes)
        }
        #expect(saved)
        if saved {
            draft = SharingPermissionDraft(
                connection: try #require(session.alice.connections.first),
                accountID: SharingFixtures.alice.id
            )
        }
        await session.server.fetchGate.waitUntilSuspended()
        #expect(session.alice.connections.first?.proposal?.scopes == scopes)
        let current = try #require(session.alice.connections.first)
        #expect(!draft.isEdited && draft.matches(current))
        let proposal = try #require(draft.proposal)
        #expect(session.runtime.applyPermissionChange(on: session.alice) {
            try session.alice.enqueueCancellation(connectionID: id, proposalID: proposal.id)
        })
        #expect(session.alice.connections.first?.proposal == nil)
        #expect(try SharingStore(path: session.database.path).load(accountID: SharingFixtures.alice.id).pendingMutations.contains {
            if case .cancel = $0.action { return true }; return false
        })
        session.server.fetchGate.resume()
        await session.alice.refresh(.changed)
        #expect(session.server.connections[id]?.proposal == nil)
    }

    @Test
    /// Checks that acceptance enters the local queue before the server confirms the new scopes.
    func acceptingRequestCompletesBeforeNetworkRefresh() async throws {
        let session = try RuntimeSession()
        defer { session.cleanUp() }
        await session.bob.verifyAccount()
        let id = try await session.bob.propose(to: SharingFixtures.alice, scopes: [.today, .goals])
        await session.alice.refresh()
        let proposal = try #require(session.alice.connections.first?.proposal)
        session.server.pauseNextFetch = true
        let accepted = session.runtime.applyPermissionChange(on: session.alice) {
            try session.alice.enqueueAcceptance(connectionID: id, proposalID: proposal.id)
        }
        #expect(accepted)
        let saved = try SharingStore(path: session.database.path).load(accountID: SharingFixtures.alice.id)
        #expect(saved.pendingMutations.contains {
            if case .accept(let id) = $0.action { return id == proposal.id }; return false
        })
        await session.server.fetchGate.waitUntilSuspended()
        #expect(accepted)
        session.server.fetchGate.resume()
        await session.alice.refresh(.changed)
        #expect(session.alice.isPublisher)
        #expect(session.server.connections[id]?.scopes == [.today, .goals])
        #expect(session.alice.state.pendingMutations.isEmpty)
    }

    @Test
    /// Checks that relaunch delivers a pending acceptance and keeps the original publisher lease.
    func savedAcceptanceRetriesAfterRelaunchAndPreservesThePublisher() async throws {
        let session = try RuntimeSession()
        defer { session.cleanUp() }
        await session.bob.verifyAccount()
        let id = try await session.bob.propose(to: SharingFixtures.alice, scopes: [.today])
        await session.alice.refresh()
        let proposal = try #require(session.alice.connections.first?.proposal)
        session.server.failCommits = true
        try session.alice.enqueueAcceptance(connectionID: id, proposalID: proposal.id)
        await session.alice.refresh(.changed)
        #expect(session.alice.state.pendingMutations.count == 1)
        let lease = try #require(session.server.leases[SharingFixtures.alice.id])
        let restored = SharingCoordinator(
            store: try SharingStore(path: session.database.path),
            transport: session.server.transport(for: SharingFixtures.alice),
            deviceID: session.alice.deviceID
        )
        session.server.failCommits = false
        await restored.refresh(.changed)
        #expect(restored.state.pendingMutations.isEmpty)
        #expect(session.server.connections[id]?.scopes == [.today])
        #expect(session.server.leases[SharingFixtures.alice.id] == lease)
    }

    @Test
    /// Checks that an acceptance stays queued if a different iPhone owns the publisher lease.
    func queuedAcceptanceDoesNotReplaceAnotherPublishingIPhone() async throws {
        let session = try RuntimeSession()
        defer { session.cleanUp() }
        await session.bob.verifyAccount()
        let id = try await session.bob.propose(to: SharingFixtures.alice)
        await session.alice.refresh()
        let proposal = try #require(session.alice.connections.first?.proposal)
        let other = SharingCoordinator(
            store: try SharingStore(),
            transport: session.server.transport(for: SharingFixtures.alice)
        )
        await other.verifyAccount()
        try await other.preparePublisher()
        let lease = try #require(session.server.leases[SharingFixtures.alice.id])
        try session.alice.enqueueAcceptance(connectionID: id, proposalID: proposal.id)
        await session.alice.refresh(.changed)
        #expect(session.alice.refreshFailure as? SharingError == .publisherNotOwned)
        #expect(session.alice.state.pendingMutations.count == 1)
        #expect(session.server.connections[id]?.proposal?.id == proposal.id)
        #expect(session.server.leases[SharingFixtures.alice.id] == lease)
    }

    @Test
    /// Checks that adding a scope to a pending request preserves earlier selections.
    func pendingDraftPreservesRequestedScopesWhenAddingAnotherOption() async throws {
        let session = try RuntimeSession()
        defer { session.cleanUp() }
        let id = try await session.connect(scopes: [.history])
        try await session.alice.changeScopes(connectionID: id, to: [.today, .history])
        let connection = try #require(session.alice.connections.first)
        var draft = SharingPermissionDraft(connection: connection, accountID: SharingFixtures.alice.id)
        #expect(draft.today && draft.history && !draft.goals)
        #expect(!draft.isEdited)
        draft.goals = true
        #expect(draft.isEdited)
        #expect(draft.matches(connection))
        try await session.alice.changeScopes(connectionID: id, to: draft.scopes)
        #expect(session.server.connections[id]?.proposal?.scopes == [.today, .history, .goals])
        #expect(session.alice.connections.first?.scopes == [.history])
        #expect(!draft.matches(try #require(session.alice.connections.first)))
    }

    @Test(arguments: [true, false])
    func reviewingAProposalPreservesUnrelatedDraftChanges(accept: Bool) async throws {
        let session = try RuntimeSession()
        defer { session.cleanUp() }
        let id = try await session.connect(scopes: [.today])
        try await session.bob.changeScopes(connectionID: id, to: [.today, .history])
        await session.alice.refresh()
        let request = try #require(session.alice.incomingRequests.first)
        let accountID = SharingFixtures.alice.id
        var draft = SharingPermissionDraft(connection: request, accountID: accountID)
        draft.goals = true
        try session.alice.reply(to: request, accept: accept)
        let current = try #require(session.alice.connections.first)
        #expect(!draft.matches(current))
        let updated = draft.afterReview(of: current, accountID: accountID)
        #expect(updated.matches(current))
        #expect(updated.history == accept)
        #expect(updated.today)
        #expect(updated.additions == [.goals])
        #expect(updated.reductions.isEmpty)
    }

    @Test
    /// Checks that a draft distinguishes immediate reductions from changes to the accepted grant.
    func permissionDraftDetectsAcceptanceAndKeepsImmediateReductions() async throws {
        let session = try RuntimeSession()
        defer { session.cleanUp() }
        let id = try await session.connect(scopes: [.today, .history])
        try await session.alice.changeScopes(connectionID: id, to: [.today, .history, .goals])
        let connection = try #require(session.alice.connections.first)
        var draft = SharingPermissionDraft(connection: connection, accountID: SharingFixtures.alice.id)
        draft.history = false
        #expect(draft.reductions == [.history])
        #expect(draft.scopes == [.today, .goals])
        await session.bob.refresh()
        try await session.bob.accept(connectionID: id, proposalID: try #require(connection.proposal).id)
        await session.alice.refresh()
        #expect(!draft.matches(try #require(session.alice.connections.first)))
        let current = SharingPermissionDraft(
            connection: try #require(session.alice.connections.first),
            accountID: SharingFixtures.alice.id
        )
        #expect(!current.isEdited)
        #expect(current.acceptedScopes == [.today, .history, .goals])
    }

    @Test
    /// Checks that a never-accepted connection stays hidden and can be invited again after rejection.
    func neverAcceptedRequestsStayOutOfPeopleAndAllowAnotherInvitation() async throws {
        for decline in [false, true] {
            let session = try RuntimeSession()
            defer { session.cleanUp() }
            await session.alice.verifyAccount()
            let id = try await session.alice.propose(to: SharingFixtures.bob)
            #expect(session.runtime.people.isEmpty)
            #expect(session.alice.connections.first?.blocksNewInvitation == true)
            let proposal = try #require(session.alice.connections.first?.proposal)
            if decline {
                await session.bob.refresh()
                try await session.bob.decline(connectionID: id, proposalID: proposal.id)
                await session.alice.refresh()
            } else {
                try await session.alice.cancel(connectionID: id, proposalID: proposal.id)
            }
            #expect(session.runtime.people.isEmpty)
            // The native CloudKit binding and coordinator share this duplicate rule.
            #expect(session.alice.connections.first?.blocksNewInvitation == false)
            let next = try await session.alice.propose(to: SharingFixtures.bob)
            #expect(next != id)
            #expect(session.runtime.people.isEmpty)
        }
    }

    @Test
    /// Checks that a previously accepted person remains in the list after sharing pauses.
    func genuinelyPausedPeopleRemainVisible() async throws {
        let session = try RuntimeSession()
        defer { session.cleanUp() }
        let id = try await session.connect(scopes: [.today])
        try await session.alice.changeScopes(connectionID: id, to: [])
        #expect(session.runtime.people.map(\.id) == [id])
        #expect(session.alice.connections.first?.firstAcceptedAt != nil)
        #expect(session.alice.connections.first?.blocksNewInvitation == true)
        try await session.alice.remove(connectionID: id)
        #expect(session.server.connections[id]?.blocksNewInvitation == false)
    }

    @Test
    func setupPollingIsBoundedAndHonorsRecentReadsAndServerBackoff() {
        let now = Date.now
        var policy = SharingFreshness()
        #expect(SharingFreshness.setupDelays.reduce(0, +) <= 90)
        policy.succeeded(at: now)
        #expect(!policy.shouldCheckSetup(at: now.addingTimeInterval(1)))
        #expect(policy.shouldCheckSetup(at: now.addingTimeInterval(4)))
        policy.failed(at: now, serverDelay: 120)
        #expect(!policy.shouldCheckSetup(at: now.addingTimeInterval(89)))
        #expect(policy.shouldCheckSetup(at: now.addingTimeInterval(120)))
    }

    @Test
    func regrantChecksForConsentUntilThePeerResponds() async throws {
        let session = try RuntimeSession()
        defer { session.cleanUp() }
        let id = try await session.connect(scopes: [.today, .history])
        try await session.alice.changeScopes(connectionID: id, to: [.today])
        await session.bob.refresh()
        try await session.alice.changeScopes(connectionID: id, to: [.today, .history])
        await session.bob.refresh()
        let request = try #require(session.bob.connections.first?.proposal)
        #expect(session.runtime.setupWaits.contains(.consent(request.id)))
        try await session.bob.accept(connectionID: id, proposalID: request.id)
        await session.alice.refresh()
        #expect(!session.runtime.setupWaits.contains(.consent(request.id)))
    }

    @Test
    func setupWaitEndsWhenPeerCardArrives() async throws {
        let session = try RuntimeSession()
        defer { session.cleanUp() }
        let id = try await session.connect(scopes: [.today])
        #expect(session.runtime.setupWaits == [.firstCards(id)])
        try await session.bob.takeOverPublisher()
        try await session.bob.publish(snapshot: SharingFixtures.snapshot(day: .now, capturedAt: .now, timeZone: .current))
        await session.alice.refresh()
        #expect(session.runtime.setupWaits.isEmpty)
    }

    @Test
    func importedInvitationWaitsInsteadOfShowingAnEarlierRateLimitError() async throws {
        let session = try RuntimeSession()
        defer { session.cleanUp() }
        await session.bob.verifyAccount()
        let id = try await session.bob.propose(to: SharingFixtures.alice)
        session.aliceTransport.connectionFetchError = CKError(.requestRateLimited, userInfo: [CKErrorRetryAfterKey: 1.0])
        await session.runtime.refresh()
        #expect(session.alice.refreshFailure != nil)
        let before = session.server.connectionFetchCount
        session.aliceTransport.connectionFetchError = nil
        let url = try #require(URL(string: "https://www.icloud.com/share/test"))
        await session.runtime.receiveInvitation(url: url) { id }
        #expect(session.server.connectionFetchCount == before)
        #expect(session.runtime.receivedInvitationState == .pending)
        // A redraw between the end of the server delay and the first scheduled retry
        // must leave the observer alive, even though local backoff lasts five seconds.
        try await Task.sleep(for: .milliseconds(1_050))
        #expect(session.runtime.receivedInvitationState == .pending)
        let observer = Task { await session.runtime.observeSharingScreen() }
        defer { observer.cancel() }
        for _ in 0..<100 {
            if session.runtime.receivedInvitationState == .request(id) { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(session.runtime.receivedInvitationState == .request(id))
    }

    @Test
    func importedInvitationReachesReviewAfterLocalRefreshFailure() async throws {
        let session = try RuntimeSession()
        defer { session.cleanUp() }
        await session.bob.verifyAccount()
        let id = try await session.bob.propose(to: SharingFixtures.alice)
        session.server.failFetch = true
        await session.runtime.refresh()
        #expect(session.alice.refreshFailure != nil)
        #expect(session.alice.connections.isEmpty)
        session.server.failFetch = false
        let url = try #require(URL(string: "https://www.icloud.com/share/test"))
        await session.runtime.receiveInvitation(url: url) { id }
        #expect(session.runtime.receivedInvitationState == .request(id))
        #expect(session.alice.refreshFailure == nil)
    }

    @Test
    func pendingSetupWithoutIdentityRequiresTheExactParticipantLink() throws {
        let token = try #require(URL(string: "https://www.icloud.com/share/example?claim=one"))
        let alias = try #require(URL(string: "https://icloud.com/share/example?claim=one"))
        let ordinary = try #require(URL(string: "https://icloud.com/share/example"))
        let other = try #require(URL(string: "https://icloud.com/share/example?claim=two"))
        func allowed(_ url: URL, token: URL?) -> Bool {
            SharingSetupLink.canImport(status: .pending, identity: nil, accountID: "alice",
                                       url: url, oneTimeURL: token)
        }
        #expect(allowed(alias, token: token))
        #expect(!allowed(ordinary, token: token))
        #expect(!allowed(other, token: token))
        #expect(!allowed(token, token: nil))
    }

    @Test
    func acceptedSetupRequiresTheCurrentAccountEvenWithAOneTimeLink() throws {
        let url = try #require(URL(string: "https://icloud.com/share/example"))
        func allowed(_ status: CKShare.ParticipantAcceptanceStatus, _ identity: String?) -> Bool {
            SharingSetupLink.canImport(status: status, identity: identity, accountID: "alice",
                                       url: url, oneTimeURL: url)
        }
        #expect(!allowed(.pending, "bob"))
        #expect(!allowed(.accepted, nil))
        #expect(!allowed(.accepted, "bob"))
        #expect(!allowed(.removed, "alice"))
        #expect(!allowed(.unknown, "alice"))
        #expect(allowed(.pending, "alice"))
        #expect(allowed(.accepted, "alice"))
        #expect(allowed(.accepted, CKCurrentUserDefaultName))
        #expect(!SharingSetupLink.matchesAccount(nil, accountID: "alice"))
        #expect(!SharingSetupLink.matchesAccount("bob", accountID: "alice"))
    }

    @Test
    func setupLinkOnlyNormalizesTheICloudHost() throws {
        let canonical = try #require(URL(string: "https://icloud.com/share/AbC?token=XYZ"))
        let alias = try #require(URL(string: "https://WWW.iCloud.com/share/AbC?token=XYZ"))
        #expect(SharingSetupLink.isSupported(alias))
        #expect(SharingSetupLink.normalized(alias) == canonical)
        for invalid in ["http://icloud.com/share", "https://icloud.com.example.org/share",
                        "https://name@icloud.com/share", "https://icloud.com:123/share"] {
            let url = try #require(URL(string: invalid))
            #expect(!SharingSetupLink.isSupported(url))
        }
    }

    @Test
    func invitationOpensImmediatelyAndDismissalIgnoresLateCallbacks() async throws {
        let session = try RuntimeSession()
        defer { session.cleanUp() }
        let runtime = session.runtime
        let url = try #require(URL(string: "https://www.icloud.com/share/test"))
        let gate = SharingFakeGate()
        let first = Task {
            await runtime.receiveInvitation(url: url) {
                await gate.suspend()
                throw SharingError.wrongAccount
            }
        }
        await gate.waitUntilSuspended()
        #expect(runtime.presentsInvitation)
        #expect(runtime.receivedInvitationState == .opening)
        let alias = try #require(URL(string: "https://icloud.com/share/test"))
        await runtime.receiveInvitation(url: alias) {
            Issue.record("Duplicate callback started a second import")
            return UUID()
        }
        await session.bob.verifyAccount()
        let discovered = try await session.bob.propose(to: SharingFixtures.alice)
        await session.alice.refresh()
        #expect(SharingOverviewInvitations(runtime: runtime).isEmpty)
        runtime.dismissReceivedInvitation()
        #expect(SharingOverviewInvitations(runtime: runtime).ids == [discovered])
        gate.resume()
        await first.value
        #expect(!runtime.presentsInvitation)
        #expect(SharingOverviewInvitations(runtime: runtime).ids == [discovered])
        await runtime.receiveInvitation(url: url) { throw SharingError.wrongAccount }
        #expect(runtime.receivedInvitationState == .failed(SharingError.message(for: SharingError.wrongAccount)))
        runtime.dismissReceivedInvitation()
        #expect(!runtime.presentsInvitation)
    }

    @Test
    func pendingTodayKeepsMissingCardLabelAndAddsSetupCaption() async throws {
        let session = try RuntimeSession()
        defer { session.cleanUp() }
        let id = try await session.connect(scopes: [.today])
        var connection = try #require(session.alice.connections.first { $0.id == id })
        #expect(connection.sharingStatus == LocalizedStringResource("No update yet"))
        #expect(session.alice.cardStatus(connectionID: id).caption == LocalizedStringResource("Setting up sharing"))
        connection.grants[0].readyAccountIDs.removeAll()
        #expect(connection.sharingStatus == LocalizedStringResource("No update yet"))
        #expect(session.alice.cardStatus(for: connection, snapshot: nil).caption == LocalizedStringResource("Setting up sharing"))
        connection.grants.removeAll()
        #expect(connection.sharingStatus == LocalizedStringResource("Sharing paused"))
        #expect(session.alice.cardStatus(for: connection, snapshot: nil).caption == nil)
    }

    @Test
    func unavailableCardsMakeNoUpdatePromise() {
        let status = SharingCoordinator.CardStatus.unavailable
        #expect(status.headline(for: [.today]) == LocalizedStringResource("No data available"))
        #expect(status.headline(for: [.history]) == LocalizedStringResource("No data available"))
        #expect(status.caption == nil)
        #expect(status.timestamp == nil)
    }

    private func recordingWindow(_ runtime: SharingRuntime) throws -> UIWindow? {
        guard ProcessInfo.processInfo.environment["SHARING_RECORD_TRANSITIONS"] == "1" else { return nil }
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView:
            SharingStack(runtime: runtime, startsInSharing: true) { SharingOverviewView(runtime: runtime) }
                .environmentObject(Settings.shared)
                .fontDesign(.rounded)
        )
        window.makeKeyAndVisible()
        return window
    }

    private func captureInterval(_ window: UIWindow?) async throws {
        if window != nil { try await Task.sleep(for: .seconds(1)) }
    }

    /// A refresh can discover the proposal before the link import returns its ID.
    @Test
    func linkOpeningKeepsNewRequestsOutOfTheBackground() async throws {
        let session = try RuntimeSession(isFixture: true)
        defer { session.cleanUp() }
        let runtime = session.runtime
        await runtime.start()
        await session.bob.verifyAccount()
        let window = try recordingWindow(runtime)
        defer { window?.isHidden = true }
        let url = try #require(URL(string: "https://www.icloud.com/share/test"))
        try await captureInterval(window)
        await runtime.receiveInvitation(url: url) {
            try await captureInterval(window)
            let id = try await session.bob.propose(to: SharingFixtures.alice)
            await session.alice.refresh()
            #expect(runtime.receivedInvitationState == .opening)
            #expect(session.alice.incomingRequests.map(\.id) == [id])
            #expect(SharingOverviewInvitations(runtime: runtime).isEmpty)
            try await captureInterval(window)
            return id
        }
        let id = try #require(runtime.receivedInvitationID)
        #expect(runtime.receivedInvitationState == .request(id))
        #expect(SharingOverviewInvitations(runtime: runtime).isEmpty)
        try await captureInterval(window)
        runtime.dismissReceivedInvitation()
        #expect(SharingOverviewInvitations(runtime: runtime).ids == [id])
        try await captureInterval(window)
    }

    @Test
    func openingLinkPreservesExistingRequestsAndReleasesOthersOnFailure() async throws {
        let session = try RuntimeSession()
        defer { session.cleanUp() }
        let runtime = session.runtime
        await session.bob.verifyAccount()
        let existing = try await session.bob.propose(to: SharingFixtures.alice)
        await session.alice.refresh()
        let other = SharingCoordinator(
            store: try SharingStore(),
            transport: session.server.transport(for: SharingIdentity(id: "other", displayName: "Other"))
        )
        await other.verifyAccount()
        let url = try #require(URL(string: "https://www.icloud.com/share/test"))
        await runtime.receiveInvitation(url: url) {
            try await other.propose(to: SharingFixtures.alice)
            await session.alice.refresh()
            #expect(session.alice.incomingRequests.count == 2)
            #expect(SharingOverviewInvitations(runtime: runtime).ids == [existing])
            throw SharingError.invalidConnection
        }
        #expect(SharingOverviewInvitations(runtime: runtime).ids.count == 2)
        runtime.dismissReceivedInvitation()
        #expect(SharingOverviewInvitations(runtime: runtime).ids.count == 2)
    }

    /// Replay the remote side of a removal without a live account. Optional recording
    /// mode holds each real view state long enough for simctl to capture its transition.
    @Test
    func remoteRemovalClearsValuesBeforeThePersonDisappears() async throws {
        let session = try RuntimeSession(isFixture: true)
        defer { session.cleanUp() }
        let runtime = session.runtime
        await runtime.start()
        let window = try recordingWindow(runtime)
        defer { window?.isHidden = true }
        try await captureInterval(window)
        let id = try await session.connect(scopes: [.today, .history, .goals])
        try await session.bob.takeOverPublisher()
        try await captureInterval(window)
        let overview = window?.rootViewController
        if let window {
            window.rootViewController = UIHostingController(rootView:
                NavigationStack {
                    SharingPersonDetail(runtime: runtime, coordinator: session.alice, connectionID: id, present: { _ in })
                }
                .environmentObject(Settings.shared)
                .fontDesign(.rounded)
            )
            try await captureInterval(window)
        }
        let now = Date.now
        try await session.bob.publish(snapshot: SharingFixtures.snapshot(day: now, capturedAt: now, timeZone: .current))
        await session.alice.refresh()
        #expect(session.alice.summarySnapshot(connectionID: id) != nil)
        #expect(session.alice.snapshots(connectionID: id, scope: .history).isEmpty)
        try await captureInterval(window)
        try await SharingFixtures.synchronize(peer: session.bob, recipient: session.alice, now: .now)
        #expect(session.alice.snapshots(connectionID: id, scope: .history).count == 6)
        try await captureInterval(window)
        // Exercise remote revocation with no permissions sheet covering Today's card.
        try await session.bob.changeScopes(connectionID: id, to: [.today, .goals])
        await session.alice.refresh()
        #expect(session.alice.snapshots(connectionID: id, scope: .history).isEmpty)
        #expect(session.alice.summarySnapshot(connectionID: id) != nil)
        try await captureInterval(window)
        window?.rootViewController = overview
        try await captureInterval(window)
        session.server.uncertainConnections = [id]
        session.server.failSnapshotConnections = [id]
        await session.alice.refresh()
        #expect(runtime.overviewPeople.map(\.id) == [id])
        #expect(session.alice.summarySnapshot(connectionID: id) == nil)
        let status = session.alice.cardStatus(connectionID: id)
        #expect(status == .temporarilyUnavailable)
        #expect(status.headline(for: [.today]).key == "Temporarily unavailable")
        #expect(status.timestamp == nil && status.caption == nil)
        try await captureInterval(window)
        session.server.uncertainConnections = []
        session.server.failSnapshotConnections = []
        try await session.bob.remove(connectionID: id)
        await session.alice.refresh()
        #expect(runtime.overviewPeople.isEmpty)
        try await captureInterval(window)
    }

    @Test
    func openLinkHidesOnlyItsOwnInvitationUntilDismissed() async throws {
        let session = try RuntimeSession()
        defer { session.cleanUp() }
        await session.bob.verifyAccount()
        let id = try await session.bob.propose(to: SharingFixtures.alice)
        await session.alice.refresh()
        let runtime = session.runtime
        runtime.receivedInvitationID = UUID()
        #expect(SharingOverviewInvitations(runtime: runtime).ids == [id])
        runtime.receivedInvitationID = id
        #expect(SharingOverviewInvitations(runtime: runtime).isEmpty)
        #expect(runtime.receivedInvitationState == .request(id))
        runtime.dismissReceivedInvitation()
        #expect(SharingOverviewInvitations(runtime: runtime).ids == [id])
    }

    @Test
    /// Checks that reopening an invitation selects the screen for the current connection state.
    func reopenedInvitationRoutesAcceptedPausedAndRemovedConnections() async throws {
        let session = try RuntimeSession()
        defer { session.cleanUp() }
        let id = try await session.connect(scopes: [.today])
        session.runtime.receivedInvitationID = id
        #expect(session.runtime.receivedInvitationState == .connected(id))
        try await session.alice.changeScopes(connectionID: id, to: [])
        #expect(session.runtime.receivedInvitationState == .connected(id))
        await session.bob.refresh()
        try await session.bob.changeScopes(connectionID: id, to: [.history])
        await session.alice.refresh()
        #expect(session.runtime.receivedInvitationState == .request(id))
        let proposal = try #require(session.alice.connections.first?.proposal)
        try await session.alice.decline(connectionID: id, proposalID: proposal.id)
        #expect(session.runtime.receivedInvitationState == .connected(id))
        try await session.alice.remove(connectionID: id)
        #expect(session.runtime.receivedInvitationState == .unavailable)
        session.runtime.receivedInvitationID = UUID()
        #expect(session.runtime.receivedInvitationState == .unavailable)
    }

    @Test
    /// Checks that a declined first invitation cannot reopen the request.
    func reopenedDeclinedInitialInvitationIsUnavailable() async throws {
        let session = try RuntimeSession()
        defer { session.cleanUp() }
        await session.bob.verifyAccount()
        let id = try await session.bob.propose(to: SharingFixtures.alice)
        await session.alice.refresh()
        session.runtime.receivedInvitationID = id
        #expect(session.runtime.receivedInvitationState == .request(id))
        let proposal = try #require(session.alice.connections.first?.proposal)
        try await session.alice.decline(connectionID: id, proposalID: proposal.id)
        #expect(session.runtime.receivedInvitationState == .unavailable)
    }

    @Test
    /// Checks that the full sender streak is shared regardless of the viewer’s icon setting.
    func senderStreakUsesFullHistoryIndependentlyOfViewerIcons() async throws {
        let settings = Settings.shared
        let original = (settings.hideCalorieStatusIcons, settings.balanceGoal, settings.weightGoal,
                        settings.dataSource, settings.energyUnit)
        defer {
            settings.hideCalorieStatusIcons = original.0
            settings.balanceGoal = original.1
            settings.weightGoal = original.2
            settings.dataSource = original.3
            settings.energyUnit = original.4
        }
        settings.hideCalorieStatusIcons = false
        settings.balanceGoal = 300
        settings.weightGoal = .lose
        settings.dataSource = .apple
        settings.energyUnit = .kcal
        let session = try RuntimeSession(source: ConsistentStreakHealthSource())
        defer { session.cleanUp() }
        let id = try await session.connect(scopes: [.goals])
        try await session.alice.takeOverPublisher()
        let full = try #require(await SharingStreakBuilder.build(
            repository: session.repository,
            settings: settings
        ))
        #expect(full.days == 200)
        await session.runtime.publishCurrentWindow(settings: settings)
        await session.bob.refresh()
        #expect(session.bob.streak(connectionID: id)?.days == 200)
        #expect(session.server.publicationAttempts.allSatisfy { $0.scope == .goals && $0.snapshot.now.energy.isEmpty })
        settings.hideCalorieStatusIcons = true
        await session.runtime.publishCurrentWindow(settings: settings)
        await session.bob.refresh()
        #expect(session.bob.streak(connectionID: id)?.days == 200)
        let summary = try #require(session.bob.snapshots(connectionID: id, scope: .goals).first)
        #expect(summary.snapshot.goalResult == nil)
        #expect(summary.snapshot.now.energy.isEmpty)
    }

    @Test
    /// Checks that adding sample people to the list leaves the real connection’s stored data intact.
    func fourSamplePeopleStayAlongsideRealConnectionWithoutChangingItsStore() async throws {
        let session = try RuntimeSession()
        defer { session.cleanUp() }
        let id = try await session.connect(scopes: [.today])
        let before = session.alice.state
        @Bindable var runtime = session.runtime
        $runtime.samplePeopleEnabled.wrappedValue.toggle()
        await session.runtime.refreshSamplePeople()
        #expect(session.runtime.people.count == 5)
        #expect(session.runtime.people.filter(\.isSample).count == 4)
        #expect(session.runtime.people.contains { $0.id == id && !$0.isSample })
        #expect(session.alice.state == before)
        #expect(try SharingStore(path: session.database.path).load(accountID: SharingFixtures.alice.id) == before)
        #expect(session.server.connections.count == 1)
        #expect(session.server.publicationAttempts.isEmpty)
        let themes = ["Jonas": 1, "Lea": 3, "Noah": 5, "Maya": 8]
        let backgrounds: [String: Settings.AppBackgrounds] = ["Jonas": .black, "Lea": .dark, "Noah": .dark, "Maya": .light]
        #expect(Set(session.runtime.people.filter(\.isSample).map(\.name)) == Set(themes.keys))
        #expect(session.runtime.people.filter(\.isSample).map(\.name) == ["Lea", "Jonas", "Maya", "Noah"])
        for person in session.runtime.people.filter(\.isSample) {
            let theme = Settings.Themes[try #require(themes[person.name]) - 1]
            let snapshot = try #require(person.coordinator.snapshots(connectionID: person.id, scope: .today).first?.snapshot)
            #expect(snapshot.appearance.burned == CalorieCardSnapshotBuilder.adaptive(theme.burned))
            #expect(snapshot.appearance.consumed == CalorieCardSnapshotBuilder.adaptive(theme.consumed))
            let background = try #require(backgrounds[person.name])
            #expect(snapshot.appearance.cardBackground == CalorieCardSnapshotBuilder.adaptive(background.cardColor))
            #expect(snapshot.appearance.pageBackground == CalorieCardSnapshotBuilder.adaptive(background.pageColor))
            let normalAppearance = CalorieCardSnapshotBuilder.appearance(settings: .shared, background: background)
            #expect(snapshot.appearance.graphEmpty == normalAppearance.graphEmpty)
            #expect(snapshot.appearance.labelBackground == normalAppearance.labelBackground)
            #expect(person.connection.scopes == [.today, .history, .goals])
            #expect(person.coordinator.streak(connectionID: person.id) != nil)
            #expect(snapshot.streak == nil)
            #expect(person.coordinator.snapshots(connectionID: person.id, scope: .today).count == 1)
            #expect(person.coordinator.snapshots(connectionID: person.id, scope: .history).count == 6)
        }
        let restored = SharingRuntime(
            coordinator: session.alice,
            store: try SharingStore(),
            repository: session.repository,
            defaults: session.defaults
        )
        #expect(restored.samplePeopleEnabled)
        await restored.refreshSamplePeople()
        #expect(restored.people.count == 5)
        session.runtime.samplePeopleEnabled = false
        await session.runtime.refreshSamplePeople()
        #expect(session.runtime.people.map(\.id) == [id])
        #expect(session.runtime.samplePeople == nil)
        #expect(!session.defaults.bool(forKey: "sharing.debugSamplePeople"))
        #expect(session.alice.state == before)
    }

    @Test
    /// Checks that actions on a sample person affect only the sample coordinator.
    func samplePeopleKeepActionsLocalAlongsideRealConnections() async throws {
        let session = try RuntimeSession()
        defer { session.cleanUp() }
        let realID = try await session.connect(scopes: [.today])
        let before = session.alice.state
        session.runtime.samplePeopleEnabled = true
        await session.runtime.refreshSamplePeople()
        let person = try #require(session.runtime.people.first(where: { $0.isSample }))
        #expect(await session.runtime.perform(on: person.coordinator) {
            try await person.coordinator.changeScopes(connectionID: person.id, to: [])
        })
        #expect(person.coordinator.snapshots(connectionID: person.id, scope: .today).isEmpty)
        #expect(await session.runtime.perform(on: person.coordinator) {
            try await person.coordinator.changeScopes(connectionID: person.id, to: [.history])
        })
        #expect(person.coordinator.snapshots(connectionID: person.id, scope: .history).count == 6)
        #expect(await session.runtime.perform(on: person.coordinator) {
            try await person.coordinator.remove(connectionID: person.id)
        })
        #expect(!session.runtime.people.contains { $0.id == person.id })
        #expect(session.runtime.people.count == 5)
        #expect(session.alice.state == before)
        #expect(session.server.publicationAttempts.isEmpty)
        let samples = try #require(session.runtime.samplePeople)
        try await samples.refresh()
        #expect(samples.coordinator.connections.count == 4)
        #expect(await session.runtime.perform(on: session.alice) {
            try await session.alice.remove(connectionID: realID)
        })
        #expect(session.runtime.people.count == 4)
        #expect(session.runtime.people.allSatisfy { $0.isSample })
        session.runtime.samplePeopleEnabled = false
        await session.runtime.refreshSamplePeople()
    }

    @Test
    /// Checks that each sample person has a repeatable week of supported cards.
    func samplePeopleHaveDistinctRepeatableSupportedHistories() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Europe/Zurich"))
        let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 11, day: 1, hour: 18)))
        let histories = SampleHealthProfile.allCases.map {
            SharingSamplePeople.snapshots(profile: $0, now: now, calendar: calendar)
        }
        #expect(Set(histories.compactMap { $0.first?.now.consumed }).count == 4)
        for (index, history) in histories.enumerated() {
            #expect(history.count == 7)
            #expect(history.allSatisfy { $0.isSupported })
            #expect(history == SharingSamplePeople.snapshots(
                profile: SampleHealthProfile.allCases[index],
                now: now,
                calendar: calendar
            ))
            #expect(history.first?.midnight != nil)
            #expect(history.dropFirst().allSatisfy { $0.midnight == nil })
        }
    }

    @Test
    /// Keeps cancelled delivery preparation free of CloudKit saves and reuses saved metadata.
    func invitationPreparationIsLazyAndReusesItsSavedShare() async throws {

        var saves = 0
        let share = CKShare(rootRecord: CKRecord(recordType: "Setup"))
        let container = CKContainer(identifier: CloudKitSharingTransport.containerIdentifier)
        let id = UUID()
        let invitation = SharingCloudInvitation(id: id, container: container) {
            saves += 1
            return share
        }
        #expect(saves == 0)
        #expect(invitation.share == nil)
        #expect(invitation.id == id)
        #expect(try await invitation.prepareShare() === share)
        #expect(try await invitation.prepareShare() === share)
        #expect(saves == 1)
        #expect(invitation.share === share)
    }

    @Test
    /// Gives simultaneous native preparation callbacks the same saved invitation.
    func invitationPreparationCoalescesOverlappingCallbacks() async throws {

        let gate = SharingFakeGate()
        var saves = 0
        let share = CKShare(rootRecord: CKRecord(recordType: "Setup"))
        let invitation = SharingCloudInvitation(
            id: UUID(),
            container: CKContainer(identifier: CloudKitSharingTransport.containerIdentifier)
        ) {
            saves += 1
            await gate.suspend()
            return share
        }
        let first = Task { try await invitation.prepareShare() }
        await gate.waitUntilSuspended()
        let second = Task { try await invitation.prepareShare() }
        await Task.yield()
        gate.resume()
        #expect(try await first.value === share)
        #expect(try await second.value === share)
        #expect(saves == 1)
    }

    @Test
    /// Retries a failed preparation without changing the invitation identity.
    func invitationPreparationRetriesFailureWithTheSameIdentity() async throws {

        var attempts = 0
        let share = CKShare(rootRecord: CKRecord(recordType: "Setup"))
        let id = UUID()
        let invitation = SharingCloudInvitation(
            id: id,
            container: CKContainer(identifier: CloudKitSharingTransport.containerIdentifier)
        ) {
            attempts += 1
            if attempts == 1 { throw SharingError.unavailable }
            return share
        }
        await #expect(throws: SharingError.unavailable) { try await invitation.prepareShare() }
        #expect(invitation.share == nil)
        #expect(try await invitation.prepareShare() === share)
        #expect(attempts == 2)
        #expect(invitation.id == id)
    }

    @available(iOS 18.0, *)
    @Test
    /// Rejects public access, extra recipients, changed recipients, and inaccessible setup permissions.
    func nativeInvitationRequiresOnePrivateRecipient() throws {

        #expect(try SharingCloudInvitation.recipient(in: [], publicPermission: .none, expectedID: nil) == nil)
        let peer = CKShare.Participant.oneTimeURLParticipant()
        peer.permission = .readWrite
        let recipient = try SharingCloudInvitation.recipient(
            in: [peer],
            publicPermission: .none,
            expectedID: peer.participantID
        )
        #expect(recipient?.participantID == peer.participantID)
        #expect(throws: SharingError.wrongAccount) {
            try SharingCloudInvitation.recipient(in: [peer], publicPermission: .none, expectedID: "another-participant")
        }
        let extra = CKShare.Participant.oneTimeURLParticipant()
        extra.permission = .readWrite
        #expect(throws: SharingError.multipleRecipients) {
            try SharingCloudInvitation.recipient(in: [peer, extra], publicPermission: .none, expectedID: nil)
        }
        peer.permission = .readOnly
        #expect(try SharingCloudInvitation.recipient(
            in: [peer],
            publicPermission: .none,
            expectedID: peer.participantID
        )?.participantID == peer.participantID)
        peer.permission = .none
        #expect(throws: SharingError.wrongAccount) {
            try SharingCloudInvitation.recipient(in: [peer], publicPermission: .none, expectedID: nil)
        }
        #expect(throws: SharingError.invalidConnection) {
            try SharingCloudInvitation.recipient(in: [], publicPermission: .readOnly, expectedID: nil)
        }
    }

    @Test
    /// Returns failure so an action sheet can retain its draft for retry.
    func failedActionsReportFailureAndClearTheErrorAfterSuccess() async throws {

        let session = try RuntimeSession()
        defer { session.cleanUp() }
        let completed = await session.runtime.perform { throw SharingError.unavailable }
        #expect(!completed)
        #expect(session.runtime.actionError != nil)
        #expect(await session.runtime.perform { })
        #expect(session.runtime.actionError == nil)
        await session.runtime.publishCurrentWindow(settings: .shared)
    }

    @Test
    /// Rejects invalid names and saves only the committed trimmed name.
    func profileDraftValidationPreservesTheSavedName() async throws {

        let session = try RuntimeSession()
        await session.alice.verifyAccount()
        defer { session.cleanUp() }
        #expect(!session.runtime.saveName("   "))
        #expect(!session.runtime.saveName(String(repeating: "a", count: 81)))
        #expect(session.runtime.displayName == "Alice")
        #expect(session.runtime.saveName("  Alice Example  "))
        #expect(session.runtime.displayName == "Alice Example")
        #expect(session.defaults.string(forKey: "sharing.displayName.\(SharingFixtures.alice.id)") == "Alice Example")
        await session.runtime.publishCurrentWindow(settings: .shared)
    }

    @Test
    /// Submits History alone without adding Today or claiming another phone's lease.
    func invitationPreservesIndependentScopeSelection() async throws {

        let session = try RuntimeSession()
        defer { session.cleanUp() }
        await session.alice.verifyAccount()
        let runtime = SharingRuntime(
            coordinator: session.alice,
            store: try SharingStore(),
            repository: session.repository,
            defaults: session.defaults,
            isFixture: true
        )
        #expect(!(await runtime.invite(scopes: [])))
        #expect(session.server.leases.isEmpty)
        #expect(await runtime.invite(scopes: [.history]))
        #expect(runtime.invitationCreated)
        #expect(session.alice.connections.first?.proposal?.scopes == [.history])
        #expect(session.alice.isPublisher)
    }

    @Test
    /// Verifies that removal hides cards and stores revocations during other work.
    func removalHidesCardsAndPersistsBeforeUnrelatedWorkFinishes() async throws {

        let session = try RuntimeSession()
        defer { session.cleanUp() }
        let id = try await session.connect(scopes: [.today])
        try await session.bob.takeOverPublisher()
        try await session.bob.publish(snapshot: SharingFixtures.snapshot(day: .now, capturedAt: .now, timeZone: .current))
        await session.alice.refresh()
        #expect(session.alice.cachedSnapshots.count == 1)
        let gate = SharingFakeGate()
        let unrelated = Task { await session.runtime.perform { await gate.suspend() } }
        await gate.waitUntilSuspended()
        session.server.failCommits = true
        session.server.failRevocationDirections = [.outgoing, .incoming]
        #expect(await session.runtime.perform { try await session.alice.remove(connectionID: id) })
        #expect(session.alice.cachedSnapshots.isEmpty)
        let restored = try SharingStore(path: session.database.path).load(accountID: SharingFixtures.alice.id)
        #expect(restored.snapshots.isEmpty)
        #expect(restored.connections.first?.removed == true)
        #expect(restored.pendingMutations.count == 1)
        #expect(Set(restored.pendingRevocations.map(\.direction)) == [.outgoing, .incoming])
        gate.resume()
        _ = await unrelated.value
        await session.runtime.publishCurrentWindow(settings: .shared)
    }

    @Test
    /// Verifies that invitation handoff work enters while another action is suspended.
    func invitationHandoffWorkIsNotDroppedDuringAnotherAction() async throws {

        let session = try RuntimeSession()
        defer { session.cleanUp() }
        let gate = SharingFakeGate()
        let unrelated = Task { await session.runtime.perform { await gate.suspend() } }
        await gate.waitUntilSuspended()
        // invitation import enters the same perform interface; this checks handoff without a real CloudKit import
        var receivedURL: URL?
        let invitation = URL(string: "https://www.icloud.com/share/test-handoff")!
        #expect(await session.runtime.perform { receivedURL = invitation })
        #expect(receivedURL == invitation)
        gate.resume()
        _ = await unrelated.value
        await session.runtime.publishCurrentWindow(settings: .shared)
    }

    @Test
    func timedEnergyFollowsTheLastPublicationAndServerBackoff() {
        let start = Date.now
        var policy = SharingFreshness()
        #expect(policy.nextTimedEnergyDelay(at: start, activeSince: start) == 900)
        policy.succeeded(at: start.addingTimeInterval(600))
        #expect(policy.nextTimedEnergyDelay(at: start.addingTimeInterval(900), activeSince: start) == 600)
        #expect(policy.nextTimedEnergyDelay(at: start.addingTimeInterval(1500), activeSince: start) == 0)
        policy.failed(at: start.addingTimeInterval(1500), serverDelay: 120)
        #expect(policy.nextTimedEnergyDelay(at: start.addingTimeInterval(1500), activeSince: start) == 120)
    }

    @Test
    func dashboardPullsDoNotQueueDuplicateUploadsAndTimedEnergyRequiresToday() async throws {
        let session = try RuntimeSession()
        defer { session.cleanUp() }
        let id = try await session.connect(scopes: [.today, .history])
        #expect(!session.runtime.sharesTimedEnergy)
        try await session.alice.takeOverPublisher()
        #expect(session.runtime.sharesTimedEnergy)
        await Settings.shared.updateShow(repository: session.repository)
        session.server.pauseNextPublication = true
        let publication = Task { await session.runtime.publishCurrentWindow(settings: .shared) }
        await session.server.publicationGate.waitUntilSuspended()
        for _ in 0..<3 { session.runtime.dashboardDidRefresh(settings: .shared) }
        session.server.publicationGate.resume()
        await publication.value
        session.runtime.dashboardDidRefresh(settings: .shared)
        try await Task.sleep(for: .milliseconds(600))
        #expect(session.server.cleanupAttempts.count == 1)
        try await session.alice.changeScopes(connectionID: id, to: [.history])
        #expect(!session.runtime.sharesTimedEnergy)
    }

    @Test
    func rejectedBatchReconcilesRevokedGoalPermissionBeforeRetry() async throws {
        let session = try RuntimeSession()
        defer { session.cleanUp() }
        let id = try await session.connect(scopes: [.today, .goals])
        try await session.alice.takeOverPublisher()
        await Settings.shared.updateShow(repository: session.repository)
        session.server.pauseNextPublication = true
        let publication = Task { await session.runtime.publishCurrentWindow(settings: .shared) }
        await session.server.publicationGate.waitUntilSuspended()
        try await session.bob.changeScopes(connectionID: id, to: [.today])
        session.runtime.schedulePublication(settings: .shared)
        session.server.publicationGate.resume()
        await publication.value
        #expect(session.server.cleanupAttempts.count == 1)
        #expect(session.server.publishedBatches.isEmpty)
        let deadline = ContinuousClock.now.advanced(by: .seconds(8))
        while session.server.publishedBatches.isEmpty, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(session.server.publishedBatches.count == 1)
        #expect(session.server.publishedBatches.first?.map(\.scope) == [.today])
    }

    @Test
    /// Foreground refresh publishes once on iPhone and never on iPad, including after the debounce.
    func foregroundRefreshPublishesOnceWithoutADelayedDuplicate() async throws {

        let session = try RuntimeSession()
        defer { session.cleanUp() }
        _ = try await session.connect(scopes: [.today])
        try await session.alice.takeOverPublisher()
        let expectedAttempts = UIDevice.current.userInterfaceIdiom == .phone ? 1 : 0
        await session.runtime.refreshIfUsed(settings: .shared)
        #expect(session.server.publicationAttempts.count == expectedAttempts)
        // keep the event loop running past the debounce deadline; the former refresh/start chain added a second pass
        try await Task.sleep(for: .milliseconds(600))
        #expect(session.server.publicationAttempts.count == expectedAttempts)
    }

    @Test
    /// Finishes a visible refresh while an outgoing CloudKit upload remains suspended.
    func pullRefreshDoesNotWaitForOutgoingPublication() async throws {

        let session = try RuntimeSession()
        defer { session.cleanUp() }
        let id = try await session.connect(scopes: [.today])
        try await session.bob.takeOverPublisher()
        try await session.bob.publish(snapshot: SharingFixtures.snapshot(day: .now, capturedAt: .now, timeZone: .current))
        try await session.alice.takeOverPublisher()
        await Settings.shared.updateShow(repository: session.repository)
        session.server.pauseNextPublication = true
        let publication = Task { await session.runtime.publishCurrentWindow(settings: .shared) }
        await session.server.publicationGate.waitUntilSuspended()

        var refreshFinished = false
        let refresh = Task {
            await session.runtime.refresh()
            refreshFinished = true
        }
        // bound the assertion so a failure does not leave the upload suspended
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while !refreshFinished && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(refreshFinished, "Pull-to-refresh must finish before the outgoing upload is released")
        #expect(session.alice.snapshots(connectionID: id, scope: .today).count == 1)
        session.server.publicationGate.resume()
        await publication.value
        await refresh.value
    }

    @Test
    /// Incoming reconciliation does not start uploads or retention network work.
    func incomingRefreshLeavesCleanupForPublication() async throws {
        let session = try RuntimeSession()
        defer { session.cleanUp() }
        _ = try await session.connect(scopes: [.today])
        try await session.alice.takeOverPublisher()
        await session.runtime.refresh()
        #expect(session.server.publicationAttempts.isEmpty)
        #expect(try SharingStore(path: session.database.path).load(accountID: SharingFixtures.alice.id).cleanupPending)
        await session.runtime.publishCurrentWindow(settings: .shared)
        #expect(!session.alice.state.cleanupPending)
    }

    @Test
    /// Discards a changed health batch but still attempts fenced retention cleanup.
    func changedHealthPolicyDoesNotSkipCleanup() async throws {

        let settings = Settings.shared
        let original = settings.customCalActive
        defer { settings.customCalActive = original }
        let source = PolicyChangingHealthSource { settings.customCalActive = original + 1 }
        let session = try RuntimeSession(source: source)
        defer { session.cleanUp() }
        _ = try await session.connect(scopes: [.today])
        try await session.alice.takeOverPublisher()
        await session.runtime.publishCurrentWindow(settings: settings)
        #expect(settings.customCalActive == original + 1)
        #expect(session.server.publicationAttempts.isEmpty)
        #expect(session.server.cleanupAttempts.count == 1)
        #expect(!session.alice.state.cleanupPending)
    }

    @Test
    /// Verifies that overlapping triggers await the upload for the latest visibility policy.
    func overlappingTriggersCoalesceAndAllCallersAwaitLatestPolicy() async throws {

        let session = try RuntimeSession()
        defer { session.cleanUp() }
        _ = try await session.connect(scopes: [.today])
        try await session.alice.takeOverPublisher()
        let settings = Settings.shared
        let originalVisibility = settings.hideCalorieStatusIcons
        defer { settings.hideCalorieStatusIcons = originalVisibility }
        settings.hideCalorieStatusIcons = false
        // settle the host's initial goal estimates before holding an upload
        // a unit change during startup correctly aborts a mismatched read
        await settings.updateShow(repository: session.repository)
        try #require(session.alice.isPublisher)
        try #require(session.alice.connections.first?.isReady(.today) == true)
        session.server.pauseNextPublication = true
        var firstFinished = false, secondFinished = false
        let first = Task {
            await session.runtime.publishCurrentWindow(settings: settings)
            firstFinished = true
            print("Publication regression: first caller finished, attempts \(session.server.publicationAttempts.count), error \(session.runtime.actionError ?? "none")")
        }
        print("Publication regression: waiting for the first upload")
        await session.server.publicationGate.waitUntilSuspended()
        print("Publication regression: first upload held")
        let (entered, signal) = AsyncStream<Void>.makeStream()
        let second = Task {
            signal.yield(())
            signal.finish()
            await session.runtime.publishCurrentWindow(settings: settings)
            secondFinished = true
        }
        for await _ in entered { break }
        settings.hideCalorieStatusIcons = true
        session.runtime.schedulePublication(settings: settings)
        session.runtime.schedulePublication(settings: settings)
        #expect(session.server.publicationAttempts.count == 1)
        #expect(!firstFinished && !secondFinished)

        session.server.pauseNextCleanup = true
        session.server.publicationGate.resume()
        await session.server.cleanupGate.waitUntilSuspended()
        print("Publication regression: first cleanup held")
        session.server.pauseNextPublication = true
        session.server.cleanupGate.resume()
        await session.server.publicationGate.waitUntilSuspended()
        print("Publication regression: latest-policy upload held")
        #expect(session.server.publicationAttempts.count == 2)
        #expect(session.server.publicationAttempts.first?.snapshot.now.visibleGoalReached == nil)
        #expect(session.server.publicationAttempts.last?.snapshot.now.visibleGoalReached == nil)
        #expect(!firstFinished && !secondFinished)
        session.server.publicationGate.resume()
        await first.value
        await second.value
        #expect(firstFinished && secondFinished)
        #expect(session.server.publicationAttempts.count == 2)
        #expect(session.runtime.actionError == nil)
    }

}

/// A known long streak, independent of the app's sample mode and current calendar date.
private struct ConsistentStreakHealthSource: HealthDataSource {
    func dailySums(
        _ type: HKQuantityTypeIdentifier,
        from start: Date,
        to end: Date,
        unit: HKUnit
    ) async throws -> [Date: Double] {
        let kcal: Double
        switch type {
            case .activeEnergyBurned: kcal = 500
            case .basalEnergyBurned: kcal = 1800
            case .dietaryEnergyConsumed: kcal = 1600
            default: return [:]
        }
        let value = HKQuantity(unit: .kilocalorie(), doubleValue: kcal).doubleValue(for: unit)
        var day = Calendar.current.startOfDay(for: start)
        var values: [Date: Double] = [:]
        while day < end {
            values[day] = value
            day = Calendar.current.date(byAdding: .day, value: 1, to: day)!
        }
        return values
    }
    func weights(from start: Date, to end: Date, unit: HKUnit) async throws -> [WeightChartData] { [] }
    func latestWeight(before end: Date, unit: HKUnit) async throws -> (Double?, Date?) { (nil, nil) }
    func requestPermission() async -> Bool { true }
}

@MainActor
/// Per-test database, accounts, runtime, and fake server.
private struct RuntimeSession {

    /// Temporary directory that contains this session's database.
    let directory: URL

    /// SQLite file used by the local sharing store.
    let database: URL

    /// Isolated defaults suite used by the runtime.
    let suiteName: String

    /// Defaults values for the runtime session.
    let defaults: UserDefaults

    /// In-memory server shared by both fixture accounts.
    let server: SharingFakeServer

    /// Coordinator for the Alice fixture account.
    let alice: SharingCoordinator
    let aliceTransport: FakeSharingTransport

    /// Coordinator for the Bob fixture account.
    let bob: SharingCoordinator

    /// Sample health repository used for publication tests.
    let repository: HealthRepository

    /// Runtime that coordinates Alice's sharing work.
    let runtime: SharingRuntime

    /// Creates fixture accounts and injects their test dependencies.
    init(source: any HealthDataSource = SampleHealthDataSource(), isFixture: Bool = false,
         profileNameUpdate: (@MainActor (String) async throws -> Void)? = nil) throws {

        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        database = directory.appendingPathComponent("sharing.sqlite")
        suiteName = "SharingRuntimeTests." + UUID().uuidString
        defaults = UserDefaults(suiteName: suiteName)!
        defaults.set(true, forKey: "sharing.used")
        defaults.set("Alice", forKey: "sharing.displayName.\(SharingFixtures.alice.id)")
        let server = SharingFakeServer()
        self.server = server
        let store = try SharingStore(path: database.path)
        aliceTransport = server.transport(for: SharingFixtures.alice)
        alice = SharingCoordinator(store: store, transport: aliceTransport)
        bob = SharingCoordinator(store: try SharingStore(), transport: server.transport(for: SharingFixtures.bob))
        repository = HealthRepository(source: source)
        runtime = SharingRuntime(
            coordinator: alice,
            store: store,
            repository: repository,
            defaults: defaults,
            isFixture: isFixture,
            profileNameUpdate: profileNameUpdate
        )
    }

    /// Proposes, accepts, and refreshes a connection between the fixture accounts.
    func connect(scopes: Set<SharingScope>) async throws -> UUID {

        await alice.verifyAccount()
        let id = try await alice.propose(to: SharingFixtures.bob, scopes: scopes)
        await bob.refresh()
        let proposal = try #require(bob.connections.first?.proposal)
        try await bob.accept(connectionID: id, proposalID: proposal.id)
        await alice.refresh()
        await bob.refresh()
        return id
    }

    /// Removes this session's defaults domain after the test.
    func cleanUp() {
        defaults.removePersistentDomain(forName: suiteName)
        // sqlite connections can outlive this scope through completed tasks
        // let the simulator discard its temporary files after the host exits
    }

}

/// Changes the captured policy during the first measurement read.
private actor PolicyChangingHealthSource: HealthDataSource {

    /// User setting change applied during the read.
    let change: @MainActor @Sendable () -> Void

    /// Whether the first measurement has triggered the setting change.
    var changed = false

    init(change: @escaping @MainActor @Sendable () -> Void) { self.change = change }

    /// Applies the setting change once and returns deterministic measurements.
    func dailySums(
        _ type: HKQuantityTypeIdentifier,
        from start: Date,
        to end: Date,
        unit: HKUnit
    ) async throws -> [Date: Double] {

        if !changed { changed = true; await change() }
        return try await SampleHealthDataSource().dailySums(type, from: start, to: end, unit: unit)
    }

    /// Supplies no weights because publication reads energy only.
    func weights(from start: Date, to end: Date, unit: HKUnit) async throws -> [WeightChartData] { [] }

    /// Supplies no weight because publication reads energy only.
    func latestWeight(before end: Date, unit: HKUnit) async throws -> (Double?, Date?) { (nil, nil) }

    /// Allows synthetic reads without a HealthKit authorization prompt.
    func requestPermission() async -> Bool { true }

}

@Suite @MainActor
/// Cloud record persistence, checkpoint recovery, and refresh timing tests.
struct SharingCloudPersistenceTests {
    @Test
    func retiredDownloadsStayGoneAcrossLateDeltasAndColdLaunch() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("cache.json")
        let id = UUID(), old = UUID(), replacement = UUID()
        func record(_ generation: UUID, peer: String = "bob", scope: String = "history",
                    connection: UUID? = nil, root: Bool = false) -> CKRecord {
            let zone = CKRecordZone.ID(zoneName: "CalorieSharing", ownerName: peer)
            let suffix = "\(connection ?? id)-\(scope)-\(generation)"
            let name = root ? "scope-" + suffix : "card-" + suffix + "-2026-12-22"
            let record = CKRecord(recordType: root ? "CountSharingScope" : "CountSharingCard",
                                  recordID: CKRecord.ID(recordName: name, zoneID: zone))
            record.encryptedValues["payload"] = "test"
            return record
        }
        let stale = record(old)
        let retained = [record(replacement), record(old, peer: "charlie"), record(old, scope: "today"),
                        record(old, connection: UUID()), record(replacement, root: true)]
        let expected = Set(retained.map(\.recordID))
        let cache = try SharingCloudCache(file: file, accountID: "alice")
        let token = Data([1, 2, 3])
        cache.apply(saving: retained + [stale])
        try cache.persist(checkpoint: token)
        let upgraded = try SharingCloudCache(file: file, accountID: "alice")
        #expect(upgraded.records[stale.recordID] != nil)
        let key = SharingGrantKey(id, SharingGrant(scope: .history, generation: old))
        try upgraded.retireDownloads([SharingRetiredDownload(peerID: "bob", grant: key)])
        #expect(Set(upgraded.records.keys) == expected)
        let restored = try SharingCloudCache(file: file, accountID: "alice")
        #expect(restored.checkpoint == token)
        #expect(Set(restored.records.keys) == expected)
        restored.apply(saving: [stale, record(old, root: true)])
        #expect(Set(restored.records.keys) == expected)
    }

    @Test
    func coldCacheCleanupKeepsOnlyCurrentFilesAndExcludesBackups() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appendingPathComponent("CloudCache", isDirectory: true)
        var retained: Set<String> = []
        for account in ["alice", "bob"] {
            for scope in [CKDatabase.Scope.private, .shared] {
                let filename = SharingCloudCache.filename(accountID: account, scope: scope)
                if account == "bob" { retained.insert(filename) }
                let file = folder.appendingPathComponent(filename)
                let cache = try SharingCloudCache(file: file, accountID: account)
                try cache.persist(checkpoint: nil)
                try cache.persist(checkpoint: nil)
                #expect(try file.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
            }
        }
        let database = root.appendingPathComponent("sharing.sqlite")
        let store = try SharingStore(path: database.path)
        var state = SharingLocalState()
        state.cleanupPending = true
        try store.save(state, accountID: "alice")
        try Data().write(to: folder.appendingPathComponent("obsolete.json"))
        try SharingCloudCache.purge(in: folder, keeping: "bob")
        #expect(try Set(FileManager.default.contentsOfDirectory(atPath: folder.path)) == retained)
        #expect(try folder.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
        try SharingCloudCache.purge(in: folder, keeping: nil)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
        #expect(try SharingStore(path: database.path).load(accountID: "alice") == state)
    }

    @Test
    func corruptRecordsAndCheckpointsRestartFromAnEmptyCache() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let record = CKRecord(recordType: "CountSharingCard")
        for payload in ["invalid", #"{"accountID":"alice","records":["AQ=="]}"#,
                        #"{"accountID":"bob","records":[]}"#] {
            try Data(payload.utf8).write(to: file)
            let cache = try SharingCloudReader.openCache(file: file, accountID: "alice")
            #expect(cache.records.isEmpty)
            #expect(cache.checkpoint == nil)
            #expect(!FileManager.default.fileExists(atPath: file.path))
        }
        for token in ["invalid", #"{"databaseToken":"AQ==","zones":[]}"#,
                      #"{"zones":[{"name":"a","owner":"b","token":"AQ=="}]}"#] {
            let cache = try SharingCloudCache(file: file, accountID: "alice")
            cache.apply(saving: [record])
            try cache.persist(checkpoint: Data(token.utf8))
            let restored = try SharingCloudReader.openCache(file: file, accountID: "alice")
            #expect(restored.records.isEmpty)
            #expect(restored.checkpoint == nil)
            restored.apply(saving: [record])
            try restored.persist(checkpoint: Data(#"{"zones":[]}"#.utf8))
            #expect(try SharingCloudReader.openCache(file: file, accountID: "alice").records.count == 1)
        }
    }

    @Test
    /// Checks that reopening the cache restores the saved checkpoint and record fields together.
    func recordsAndCheckpointSurviveTogether() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("cache.json")
        let zone = CKRecordZone.ID(zoneName: "test", ownerName: CKCurrentUserDefaultName)
        let id = CKRecord.ID(recordName: "card", zoneID: zone)
        let record = CKRecord(recordType: "CountSharingCard", recordID: id)
        record.encryptedValues["payload"] = "private snapshot"
        record["scope"] = "today"
        record.parent = CKRecord.Reference(recordID: CKRecord.ID(recordName: "root", zoneID: zone), action: .none)
        let checkpoint = Data("checkpoint".utf8)
        let cache = try SharingCloudCache(file: file, accountID: "alice")
        cache.apply(saving: [record])
        try cache.persist(checkpoint: checkpoint)
        let restored = try SharingCloudCache(file: file, accountID: "alice")
        #expect(restored.checkpoint == checkpoint)
        #expect(restored.records[id]?.encryptedValues["payload"] as? String == "private snapshot")
        #expect(restored.records[id]?["scope"] as? String == "today")
        #expect(restored.records[id]?.parent?.recordID == record.parent?.recordID)
        #expect(throws: SharingError.wrongAccount) { try SharingCloudCache(file: file, accountID: "bob") }
        restored.apply(deletedZones: [zone])
        try restored.persist(checkpoint: Data("after deletion".utf8))
        #expect(try SharingCloudCache(file: file, accountID: "alice").records.isEmpty)
        try restored.clear()
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    @Test
    /// Checks that a failed save preserves the in-memory checkpoint.
    func failedPersistenceDoesNotAdvanceCheckpoint() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data().write(to: folder)
        let cache = try SharingCloudCache(file: folder.appendingPathComponent("cache.json"), accountID: "alice")
        #expect(throws: (any Error).self) { try cache.persist(checkpoint: Data("new".utf8)) }
        #expect(cache.checkpoint == nil)
    }

    @Test
    /// Checks the visible refresh interval and the delay imposed by a server retry.
    func visibleRefreshAndServerBackoff() {
        var policy = SharingFreshness()
        let now = Date(timeIntervalSince1970: 1_000)
        #expect(policy.shouldRefresh(at: now))
        policy.succeeded(at: now)
        #expect(!policy.shouldRefresh(at: now.addingTimeInterval(59)))
        #expect(policy.nextRefreshDelay(at: now.addingTimeInterval(45)) == 15)
        #expect(policy.shouldRefresh(at: now.addingTimeInterval(60)))
        #expect(policy.shouldRefresh(at: now, changed: true))
        policy.failed(at: now, serverDelay: 120)
        #expect(!policy.shouldRefresh(at: now.addingTimeInterval(119), changed: true))
        #expect(policy.nextRefreshDelay(at: now.addingTimeInterval(60)) == 60)
        #expect(policy.shouldRefresh(at: now.addingTimeInterval(120), changed: true))
        policy.succeeded(at: now.addingTimeInterval(121))
        #expect(policy.retryNotBefore == nil)
        #expect(policy.failures == 0)
    }
}
