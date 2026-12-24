import SwiftUI
import CloudKit

/// Dashboard lifecycle hooks for sharing refresh side effects.
struct SharingLifecycleModifier: ViewModifier {

    /// Current app activity state used to gate foreground refresh.
    @Environment(\.scenePhase) private var scenePhase

    /// Settings used to schedule publication after value changes.
    @EnvironmentObject private var settings: Settings

    /// Whether the user has opened sharing before.
    @AppStorage((SharingEnvironment.configured ?? .development).key("sharing.used")) private var hasUsedSharing = false

    /// Runtime that handles sharing refresh, publication, and invitation work.
    let runtime: SharingRuntime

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

/// A value route lets both a list tap and an already accepted link open the same detail.
struct SharingPersonRoute: Hashable {
    let id: UUID
}

/// The stack stays mounted when a removed person's detail disappears underneath its sheet.
struct SharingStack<Root: View>: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var path = NavigationPath()
    @State private var personSheet: SharingPersonSheet?
    @State private var afterDismissal: SharingDestination?

    let runtime: SharingRuntime
    var startsInSharing = false
    @ViewBuilder let root: Root

    private var overviewPath: NavigationPath {
        var result = NavigationPath()
        if !startsInSharing { result.append(DashboardRoute.sharing) }
        return result
    }

    /// Return under the permissions sheet. Dismiss it when the detail has left the stack.
    private func leavePerson() {
        guard path.count > overviewPath.count else { return }
        withAnimation(reduceMotion ? nil : .default) { path = overviewPath }
    }

    var body: some View {
        NavigationStack(path: $path) {
            root
                .navigationDestination(for: SharingPersonRoute.self) { route in
                    let person = runtime.overviewPeople.first { $0.id == route.id }
                    ZStack {
                        if let person {
                            SharingPersonDetail(
                                runtime: runtime, coordinator: person.coordinator, connectionID: route.id,
                                present: { personSheet = $0 }
                            )
                        } else {
                            Color(.systemGroupedBackground)
                                .ignoresSafeArea()
                        }
                    }
                    // Keep the bar inline even when the revoked detail leaves the stack.
                    .navigationBarTitleDisplayMode(.inline)
                    .onDisappear {
                        if path.count <= overviewPath.count { personSheet = nil }
                    }
                    .onChange(of: person == nil, initial: true) {
                        if person == nil { leavePerson() }
                    }
                }
        }
        .onChange(of: runtime.presentsInvitation) {
            if runtime.presentsInvitation { afterDismissal = nil }
        }
        .sheet(item: $personSheet) { sheet in
            sheet.content(runtime: runtime, onRemoved: leavePerson)
        }
        .sheet(
            isPresented: Binding(
                get: { runtime.presentsInvitation },
                set: { if !$0 { runtime.dismissReceivedInvitation() } }
            ),
            onDismiss: {
                defer { afterDismissal = nil }
                guard let afterDismissal, !runtime.presentsInvitation else { return }
                var destination = overviewPath
                if case .person(let id) = afterDismissal,
                   runtime.overviewPeople.contains(where: { $0.id == id }) {
                    destination.append(SharingPersonRoute(id: id))
                }
                withAnimation(reduceMotion ? nil : .default) { path = destination }
            }
        ) {
            SharingReceivedInvitationView(runtime: runtime) { destination in
                afterDismissal = destination
                runtime.dismissReceivedInvitation()
            }
        }
    }
}

private enum SharingDestination {
    case overview
    case person(UUID)
}

/// Hold the last visible screen during dismissal. Clearing the import session is immediate.
private struct SharingReceivedInvitationView: View {

    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var screen = SharingRuntime.ReceivedInvitationState.opening

    let runtime: SharingRuntime
    let finish: (SharingDestination?) -> Void

    private var activeScreen: SharingRuntime.ReceivedInvitationState? {
        runtime.presentsInvitation ? runtime.receivedInvitationState : nil
    }

    var body: some View {
        SharingSheet {
            ZStack {
                switch screen {
                case .request(let id):
                    if let coordinator = runtime.coordinator {
                        SharingRequestConsentView(
                            runtime: runtime, coordinator: coordinator, connectionID: id, isLink: true
                        ) { accepted in
                            finish(accepted ? .overview : nil)
                        }
                        .id(id)
                        .transition(.sharingContent())
                    }
                case .failed(let message):
                    ContentUnavailableView {
                        Label("Couldn’t open invitation", systemImage: "envelope.badge")
                    } description: {
                        Text(message)
                    }
                    .transition(.sharingContent())
                case .unavailable:
                    ContentUnavailableView(
                        "This request is no longer available",
                        systemImage: "person.crop.circle.badge.clock"
                    )
                    .transition(.sharingContent())
                case .opening, .pending, .settingUp, .connected:
                    ProgressView("Opening invitation…")
                        .transition(.sharingContent())
                }
            }
            .animation(reduceMotion ? nil : .smooth(duration: 0.25), value: screen)
            .navigationTitle("Sharing request")
            .navigationBarTitleDisplayMode(.inline)
            .disabled(!runtime.presentsInvitation)
        }
        .onChange(of: activeScreen, initial: true) {
            guard let activeScreen else { return }
            // The consent view handles withdrawal in place, including while help is open.
            if case .request(let id) = screen, runtime.receivedInvitationID == id,
               activeScreen == .unavailable { return }
            switch activeScreen {
            case .settingUp: finish(.overview)
            case .connected(let id): finish(.person(id))
            default: screen = activeScreen
            }
        }
        .task(id: scenePhase == .active && activeScreen == .pending) {
            guard scenePhase == .active, activeScreen == .pending else { return }
            await runtime.observeSharingScreen()
        }
    }
}
