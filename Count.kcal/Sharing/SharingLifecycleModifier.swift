import SwiftUI
import CloudKit

/// Dashboard lifecycle hooks for sharing refresh side effects.
struct SharingLifecycleModifier: ViewModifier {

    /// Current app activity state used to gate foreground refresh.
    @Environment(\.scenePhase) private var scenePhase

    /// Settings used to schedule publication after value changes.
    @EnvironmentObject private var settings: Settings

    /// Whether the user has opened sharing before.
    @AppStorage("sharing.used") private var hasUsedSharing = false

    /// Runtime that handles sharing refresh, publication, and invitation work.
    let runtime: SharingRuntime

    let showSharing: () -> Void
    @State private var openSharingAfterDismissal = false

    /// Routes dashboard lifecycle, settings, calendar, account, and invitation events to sharing.
    func body(content: Content) -> some View {
        content
            .modifier(WatchSharingSync(runtime: runtime))
            .task(id: scenePhase == .active && hasUsedSharing) {
                guard scenePhase == .active, hasUsedSharing else { return }
                await runtime.refreshIfUsed(settings: settings)
                await runtime.expireWhileActive()
            }
            .task(id: scenePhase == .active ? runtime.setupWaits : []) {
                guard scenePhase == .active else { return }
                await runtime.followSetup()
            }
            .task(id: scenePhase == .active && hasUsedSharing && settings.usesCustomEnergy && runtime.sharesTimedEnergy) {
                guard scenePhase == .active, hasUsedSharing else { return }
                await runtime.publishTimedEnergyWhileActive(settings: settings)
            }
            .onChange(of: HealthRepository.shared.revision) { runtime.schedulePublication(settings: settings) }
            .onChange(of: publicationSettings) { runtime.schedulePublication(settings: settings) }
            .onReceive(
                NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange)
            ) { _ in runtime.schedulePublication(settings: settings) }
            .onReceive(
                NotificationCenter.default.publisher(for: .NSCalendarDayChanged)
            ) { _ in runtime.schedulePublication(settings: settings) }
            .onReceive(NotificationCenter.default.publisher(for: .CKAccountChanged)) { _ in
                Task { await runtime.accountDidChange(settings: settings) }
            }
            .onOpenURL { url in Task { await runtime.importInvitation(url: url) } }
            .sheet(
                isPresented: Binding(
                    get: { runtime.presentsInvitation },
                    set: { if !$0 { runtime.dismissReceivedInvitation() } }
                ),
                onDismiss: {
                    guard openSharingAfterDismissal else { return }
                    openSharingAfterDismissal = false
                    if !runtime.presentsInvitation { showSharing() }
                }
            ) {
                SharingReceivedInvitationView(runtime: runtime) {
                    openSharingAfterDismissal = true
                }
            }
    }

}

extension SharingLifecycleModifier {

    /// Compare published inputs, not every notification from the settings object.
    private var publicationSettings: PublicationSettings {
        PublicationSettings(
            policy: HealthSnapshotPolicy(settings: settings),
            burned: settings.burnedColor,
            consumed: settings.consumedColor,
            background: settings.appBackground,
            labelBackground: settings.showCalorieLabelBackgrounds ? settings.calorieLabelBackground : nil
        )
    }

    /// Calculation policy and colors that trigger new card publication if they change.
    private struct PublicationSettings: Equatable {
        let policy: HealthSnapshotPolicy
        let burned: Color
        let consumed: Color
        let background: Settings.AppBackgrounds
        let labelBackground: Settings.AppBackgrounds?
    }
}

/// Reviews the invitation here. The dashboard owns navigation after acceptance.
struct SharingReceivedInvitationView: View {

    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dismiss) private var dismiss

    @State private var requestConnectionID: UUID?

    let runtime: SharingRuntime

    var onAccepted: () -> Void = {}

    private func finishAcceptance() {
        onAccepted()
        dismiss()
    }

    private var incomingConnectionID: UUID? {
        guard case .request(let id) = runtime.receivedInvitationState else { return nil }
        return id
    }

    var body: some View {
        Group {
            if let coordinator = runtime.coordinator,
               let requestConnectionID = incomingConnectionID ?? requestConnectionID,
               requestConnectionID == runtime.receivedInvitationID {
                SharingRequestConsentView(
                    runtime: runtime, coordinator: coordinator, connectionID: requestConnectionID,
                    onAccepted: finishAcceptance
                )
            } else if runtime.receivedInvitationState == .settingUp {
                // Reopening an already accepted link while the first cards are still in transit.
                Color.clear.onAppear(perform: finishAcceptance)
            } else if let coordinator = runtime.coordinator, case .connected(let id) = runtime.receivedInvitationState {
                NavigationStack {
                    SharingPersonDetail(runtime: runtime, coordinator: coordinator, connectionID: id)
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button("Done") { dismiss() }
                            }
                        }
                }
            } else {
                NavigationStack {
                    Group {
                        switch runtime.receivedInvitationState {
                        case .opening:
                            ProgressView("Opening invitation…")
                        case .pending:
                            ProgressView("Preparing invitation…")
                        case .failed(let message):
                            ContentUnavailableView {
                                Label("Couldn’t open invitation", systemImage: "envelope.badge")
                            } description: {
                                Text(message)
                            }
                        default:
                            ContentUnavailableView(
                                "This request is no longer available",
                                systemImage: "person.crop.circle.badge.clock"
                            )
                        }
                    }
                        .navigationTitle("Sharing request")
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button("Done") { dismiss() }
                            }
                        }
                }
            }
        }
        .task(id: scenePhase == .active && runtime.receivedInvitationState == .pending) {
            guard scenePhase == .active, runtime.receivedInvitationState == .pending else { return }
            await runtime.observeSharingScreen()
        }
        .onChange(of: incomingConnectionID, initial: true) {
            if let incomingConnectionID { requestConnectionID = incomingConnectionID }
        }
    }

}
