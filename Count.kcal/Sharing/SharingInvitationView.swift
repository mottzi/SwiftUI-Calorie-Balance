import SwiftUI
import CloudKit
import LinkPresentation

/// Scope choices followed by Apple's private recipient selection and delivery sheet.
struct SharingInvitationView: View {

    @Environment(\.dismiss) private var dismiss

    @State private var today = true
    @State private var history = false
    @State private var goals = false
    @State private var isSending = false
    @State private var showsDisclosure = false
    @State private var nativeInvitation: SharingCloudInvitation?
    @State private var handoffCompleted = false
    @State private var handoffError: Error?
    @State private var invitationErrorMessage: String?

    let runtime: SharingRuntime

    private var scopes: Set<SharingScope> {
        Set((today ? [SharingScope.today] : []) + (history ? [.history] : []) + (goals ? [.goals] : []))
    }

    private var actionsAreBusy: Bool { isSending || runtime.isManagingInvitations || runtime.isChangingPublisher }

    /// Retains scope choices after errors and lets the system choose the recipient.
    var body: some View {
        SharingSheet(size: .invitation) {
            if runtime.hasDisplayName {
                invitation
            } else {
                SharingNameEditor(runtime: runtime, onSaved: {})
            }
        }
        .onAppear { runtime.clearError() }
        .onDisappear { runtime.clearInvitation() }
    }

}

extension SharingInvitationView {

    private var invitation: some View {
        SharingCompactSheetBody {
            VStack(alignment: .leading, spacing: 8) {
                Text("Share with each other")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 16)
                    .accessibilityAddTraits(.isHeader)
                VStack(spacing: 0) {
                    Toggle("Today", isOn: $today)
                        .padding(.horizontal, 16)
                        .frame(minHeight: 44)
                    Divider().padding(.leading, 16)
                    Toggle("Previous 6 Days", isOn: $history)
                        .padding(.horizontal, 16)
                        .frame(minHeight: 44)
                    Divider().padding(.leading, 16)
                    Toggle("Goal status & streak", isOn: $goals)
                        .padding(.horizontal, 16)
                        .frame(minHeight: 44)
                }
                .padding(.vertical, 4)
                .background(.background.secondary, in: .rect(cornerRadius: 24))
                .disabled(actionsAreBusy || runtime.invitationCreated || runtime.invitation?.share != nil)
                Group {
                    if scopes.isEmpty {
                        Text("Choose at least one option to continue.")
                    } else if goals && !today && !history {
                        Text("Only your full streak is shared.")
                    } else if goals {
                        Text(
                            "Include goal results for shared days and your full streak. Your numeric goal target stays private."
                        )
                    } else if today && history {
                        Text("You’ll both share today’s card and cards for the previous six completed days.")
                    } else if today {
                        Text("You’ll both share today’s calorie card, including a midnight estimate when available.")
                    } else {
                        Text(
                            "You’ll both share cards for the six completed days before today, including days before you connected."
                        )
                    }
                }
                .font(.footnote)
                .lineLimit(3...)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 16)
            }
            SharingDetailsButton(alignment: .center) { showsDisclosure = true }
                .disabled(isSending)
            if runtime.isFixture, runtime.invitationCreated { Text("Sample invitation created") }
            if runtime.publisherNeedsConfirmation, let coordinator = runtime.coordinator {
                SharingPublisherChoice(runtime: runtime, coordinator: coordinator)
            }
            if let error = invitationErrorMessage {
                Text(error).foregroundStyle(.secondary)
            }
        } actions: {
            Button { sendInvitation() } label: {
                Label {
                    Text("Share invitation…")
                } icon: {
                    Image(systemName: "square.and.arrow.up")
                        .opacity(isSending ? 0 : 1)
                        .overlay {
                            if isSending {
                                ProgressView()
                                    .controlSize(.small)
                                    .tint(.primary)
                            }
                        }
                        .accessibilityHidden(true)
                }
                .frame(maxWidth: .infinity, minHeight: 44)
            }
            .accessibilityValue(isSending ? Text("Preparing invitation…") : Text(""))
            .modifier(SharingPrimaryActionAppearance())
            .disabled(actionsAreBusy || scopes.isEmpty || runtime.invitationCreated)
        }
        .softTopScrollEdge()
        .navigationTitle("Invite someone")
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(isPresented: $showsDisclosure) { SharingDisclosureView() }
        .sheet(
            item: $nativeInvitation,
            onDismiss: {
                guard let provider = runtime.invitation else {
                    isSending = false
                    return
                }
                runtime.finishInvitation(provider, showProgress: handoffError == nil)
                runtime.clearInvitation()
                if let handoffError {
                    invitationErrorMessage = SharingError.message(for: handoffError)
                } else if handoffCompleted || provider.started {
                    dismiss()
                    return
                }
                isSending = false
            }
        ) { invitation in
            SharingNativeInvitationSheet(invitation: invitation) { completed, error in
                handoffCompleted = completed
                handoffError = error
                nativeInvitation = nil
            }
        }
    }

    private func sendInvitation() {
        guard !actionsAreBusy, !scopes.isEmpty, runtime.hasDisplayName else { return }
        isSending = true
        invitationErrorMessage = nil
        Task {
            if runtime.invitation == nil, !runtime.invitationCreated {
                guard await runtime.invite(scopes: scopes) else {
                    isSending = false
                    invitationErrorMessage = runtime.actionError
                    return
                }
            }
            handoffCompleted = false
            handoffError = nil
            guard let invitation = runtime.invitation else {
                // The local sample flow has no system share sheet.
                isSending = false
                return
            }
            nativeInvitation = invitation
        }
    }

}

/// Native invitation delivery with private recipient and setup permissions fixed by the app.
struct SharingNativeInvitationSheet: UIViewControllerRepresentable {

    let invitation: SharingCloudInvitation
    let completion: (Bool, Error?) -> Void

    /// Opens invitation delivery directly instead of the existing-share people manager.
    func makeUIViewController(context: Context) -> UIActivityViewController {

        let configuration = UIActivityItemsConfiguration(itemProviders: [context.coordinator.provider])
        let title = SharingCloudInvitation.previewTitle
        let metadata = LPLinkMetadata()
        metadata.title = title
        if let icon = SharingCloudInvitation.previewIcon {
            metadata.imageProvider = NSItemProvider(object: icon)
        }
        configuration.metadataProvider = { key in
            key == .title ? title : nil
        }
        configuration.perItemMetadataProvider = { _, key in
            key == .linkPresentationMetadata ? metadata : nil
        }
        let controller = UIActivityViewController(activityItemsConfiguration: configuration)
        controller.completionWithItemsHandler = { [weak coordinator = context.coordinator] _, completed, _, error in
            Task { @MainActor in coordinator?.finish(completed: completed, error: error) }
        }
        return controller
    }

    /// Retains the CloudKit provider and the native activity completion for this presentation.
    func makeCoordinator() -> Coordinator { Coordinator(invitation: invitation, completion: completion) }

    /// Preserves the selected activity and preparation task during SwiftUI updates.
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) { }

    @MainActor
    /// Registers fresh preparation separately from saved-share recovery and reports completion once.
    final class Coordinator: NSObject {

        let provider = NSItemProvider()

        private let completion: (Bool, Error?) -> Void
        private var completed = false

        init(invitation: SharingCloudInvitation, completion: @escaping (Bool, Error?) -> Void) {

            self.completion = completion
            super.init()
            let options = CKAllowedSharingOptions(
                allowedParticipantPermissionOptions: .readWrite,
                allowedParticipantAccessOptions: .specifiedRecipientsOnly
            )
            if #available(iOS 26.0, *) {
                options.allowsParticipantsToInviteOthers = false
                options.allowsAccessRequests = false
            }
            provider.suggestedName = SharingCloudInvitation.previewTitle
            if let share = invitation.share {
                provider.registerCKShare(share, container: invitation.container, allowedSharingOptions: options)
            } else {
                provider.registerCKShare(container: invitation.container, allowedSharingOptions: options) {
                    try await invitation.prepareShare()
                }
            }
        }

        /// Reports one delivery result; activity completion does not imply calorie consent.
        func finish(completed: Bool, error: Error?) {
            guard !self.completed else { return }
            self.completed = true
            completion(completed, error)
        }

    }

}

/// Secondary explanation is available without repeating it in each decision sheet.
private struct SharingDetailsButton: View {

    var alignment: Alignment = .leading
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label("How sharing works", systemImage: "info.circle")
                .frame(maxWidth: .infinity, minHeight: 44, alignment: alignment)
        }
        .font(.subheadline)
        .padding(.horizontal, 16)
        .buttonStyle(.borderless)
    }

}

/// Complete sharing explanation kept available before consent and in the profile.
struct SharingDisclosureView: View {

    var body: some View {
        Form { SharingDisclosureText() }
            .softTopScrollEdge()
            .navigationTitle("How sharing works")
            .navigationBarTitleDisplayMode(.inline)
    }

}

/// Card fields, storage, date windows, and access-removal limits.
struct SharingDisclosureText: View {

    @State private var showsSharedInformation = true

    var body: some View {
        Section {
            Label("Calorie cards", systemImage: "rectangle.on.rectangle")
        } footer: {
            Text("Raw Health samples, meals, weight, steps and numeric goal targets are not shared.")
        }
        Section {
            DisclosureGroup(isExpanded: $showsSharedInformation) {
                details {
                    Text(
                        "You both share daily calorie cards with burned and eaten energy, active and resting calories, and balance."
                    )
                    Text("Today can include a midnight estimate. Each card keeps its sender's units and colors.")
                    Text(
                        "Goal status & streak is optional. It shares goal results for the calorie days you share and the full consecutive completed-day count. The count can extend beyond six days. Your numeric goal target stays private."
                    )
                }
            } label: {
                Label("Shared information", systemImage: "rectangle.stack")
            }
        }
        Section {
            DisclosureGroup {
                details {
                    Text(
                        "Cards follow the sender's calendar days. Previous 6 Days covers the six completed days before today, including days before you connected."
                    )
                    Text("Cards update when Count.kcal receives new data. Updates may be delayed.")
                }
            } label: {
                Label("Dates and updates", systemImage: "calendar")
            }
        }
        Section {
            DisclosureGroup {
                details {
                    Text(
                        "Either person can reduce or stop sharing for both of you. Adding days or resuming requires the other person's agreement."
                    )
                    Text(
                        "Reductions take effect on this iPhone when saved. Removing iCloud access may take longer, and older cloud copies can remain accessible until the sender's iPhone removes them."
                    )
                    Text("Downloaded copies and screenshots cannot be erased.")
                }
            } label: {
                Label("Changing sharing", systemImage: "slider.horizontal.3")
            }
        }
        Section {
            DisclosureGroup {
                details {
                    Text(
                        "Choose how to send, then select one person. Sharing starts after they accept. The invitation expires in 7 days."
                    )
                }
            } label: {
                Label("Invitations", systemImage: "envelope")
            }
        }
        Section {
            DisclosureGroup {
                details {
                    Text(
                        "Cards are shared privately through iCloud with the person you connected with. End-to-end protection depends on iCloud settings and sharing conditions."
                    )
                }
            } label: {
                Label("Privacy", systemImage: "hand.raised")
            }
        }
        .tint(.primary)
    }

}

extension SharingDisclosureText {

    private func details<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12, content: content)
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.vertical, 8)
    }

}

/// A specific proposal with separate acceptance and decline actions.
struct SharingRequestConsentView: View {

    @Environment(\.dismiss) private var dismiss

    @State private var showsDisclosure = false
    @Environment(\.dynamicTypeSize) private var dynamicType
    @State private var showsNameSetup = false
    @State private var isSubmitting = false
    @State private var reviewedConnection: SharingConnection?

    let runtime: SharingRuntime
    let coordinator: SharingCoordinator
    let connectionID: UUID
    let isLink: Bool
    let onDecision: ((Bool) -> Void)?

    init(
        runtime: SharingRuntime, coordinator: SharingCoordinator, connectionID: UUID,
        isLink: Bool = false, onDecision: ((Bool) -> Void)? = nil
    ) {
        self.isLink = isLink
        self.onDecision = onDecision
        self.runtime = runtime
        self.coordinator = coordinator
        self.connectionID = connectionID
        _reviewedConnection = State(initialValue: coordinator.incomingRequests.first { $0.id == connectionID })
    }

    var body: some View {
        SharingCompactSheetBody {
            if let connection = displayedConnection, let proposal = connection.proposal {
                VStack(alignment: .leading, spacing: 8) {
                    Text(connection.peer(of: coordinator.identity?.id ?? "")?.displayName ?? "")
                        .font(.title3.bold())
                        .padding(.horizontal, 16)
                    Text("Share with each other")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 16)
                    VStack(spacing: 0) {
                        if proposal.scopes.contains(.today) {
                            scopeRow("Today", alreadyShared: connection.scopes.contains(.today))
                        }
                        if proposal.scopes.contains(.today) && proposal.scopes.contains(.history) {
                            Divider().padding(.leading, 16)
                        }
                        if proposal.scopes.contains(.history) {
                            scopeRow("Previous 6 Days", alreadyShared: connection.scopes.contains(.history))
                        }
                        if proposal.scopes.contains(.goals) {
                            if !proposal.scopes.intersection([.today, .history]).isEmpty {
                                Divider().padding(.leading, 16)
                            }
                            scopeRow("Goal status & streak", alreadyShared: connection.scopes.contains(.goals))
                        }
                    }
                    .padding(.vertical, 4)
                    .background(.background.secondary, in: .rect(cornerRadius: 24))
                    if proposal.scopes.contains(.goals) && proposal.scopes.isDisjoint(with: [.today, .history]) {
                        Text("Only your full streak is shared.")
                            .font(.footnote).foregroundStyle(.secondary).padding(.horizontal, 16)
                    } else if proposal.scopes.contains(.goals) {
                        Text(
                            "Include goal results for shared days and your full streak. Your numeric goal target stays private."
                        )
                            .font(.footnote).foregroundStyle(.secondary).padding(.horizontal, 16)
                    }
                    if connection.scopes.isEmpty, !connection.isInitialRequest {
                        Text("Sharing stays paused until you accept.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 16)
                    }
                }
                SharingDetailsButton { showsDisclosure = true }
                if runtime.publisherNeedsConfirmation {
                    SharingPublisherChoice(runtime: runtime, coordinator: coordinator)
                }
                if let error = runtime.actionError ?? coordinator.lastError {
                    Text(error).foregroundStyle(.secondary)
                }
            } else {
                ContentUnavailableView(
                    "This request is no longer available",
                    systemImage: "person.crop.circle.badge.clock"
                )
            }
        } actions: {
            if displayedConnection?.proposal != nil {
                Button(action: accept) {
                    Text("Accept").frame(maxWidth: .infinity, minHeight: 44)
                }
                .modifier(SharingPrimaryActionAppearance())
                .disabled(isSubmitting)
                Button(role: .destructive, action: decline) {
                    Text("Decline").frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.borderless)
                .disabled(isSubmitting)
            }
        }
        .softTopScrollEdge()
        .navigationTitle(isLink ? "Sharing request" : reviewedConnection?.requestTitle ?? "Sharing request")
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(isPresented: $showsDisclosure) { SharingDisclosureView() }
        .navigationDestination(isPresented: $showsNameSetup) {
            SharingNameEditor(runtime: runtime) {
                showsNameSetup = false
                accept()
            }
        }
        .onAppear { runtime.clearError() }
    }

}

extension SharingRequestConsentView {

    private var connection: SharingConnection? {
        coordinator.incomingRequests.first { $0.id == connectionID }
    }

    private var displayedConnection: SharingConnection? {
        if isSubmitting { return reviewedConnection }
        guard let connection, connection.proposal == reviewedConnection?.proposal else { return nil }
        return connection
    }

    private func scopeRow(_ title: LocalizedStringResource, alreadyShared: Bool) -> some View {
        let vertical = dynamicType.isAccessibilitySize
        let layout = vertical ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2)) : AnyLayout(HStackLayout())
        return layout {
            Text(title)
            if !vertical { Spacer(minLength: 12) }
            if alreadyShared {
                Text("Already shared")
                    .font(.subheadline)
                    .foregroundStyle(.green.secondary)
            } else {
                Text("New")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(Color.accentColor)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, vertical ? 8 : 0)
        .padding(.horizontal, 16)
        .frame(minHeight: 48)
        .accessibilityElement(children: .combine)
    }

    private func accept() {
        guard !isSubmitting, let reviewed = displayedConnection else { return }
        guard runtime.hasDisplayName else {
            showsNameSetup = true
            return
        }
        reviewedConnection = connection
        isSubmitting = true
        let accepted = runtime.applyPermissionChange(on: coordinator) {
            try coordinator.reply(to: reviewed, accept: true)
        }
        if !accepted { isSubmitting = false }
        else if let onDecision { onDecision(true) }
        else { dismiss() }
    }

    private func decline() {
        guard !isSubmitting, let reviewed = displayedConnection else { return }
        reviewedConnection = connection
        isSubmitting = true
        let declined = runtime.applyPermissionChange(on: coordinator) {
            try coordinator.reply(to: reviewed, accept: false)
        }
        if !declined { isSubmitting = false }
        else if let onDecision { onDecision(false) }
        else { dismiss() }
    }

}

/// Content and actions share one scroll container, including while the keyboard is visible.
private struct SharingCompactSheetBody<Content: View, Actions: View>: View {

    let content: Content
    let actions: Actions

    init(@ViewBuilder content: () -> Content, @ViewBuilder actions: () -> Actions) {
        self.content = content()
        self.actions = actions()
    }

    var body: some View {
        SharingSheetScrollView {
            VStack(alignment: .leading, spacing: 12) {
                content
                VStack(spacing: 8) { actions }
            }
        }
    }

}

/// One navigation host per sheet. Content changes never remeasure the detent.
struct SharingSheet<Content: View>: View {
    enum Size {
        case standard, invitation, nameEditor
    }

    @Environment(\.dynamicTypeSize) private var dynamicType
    @Environment(\.dismiss) private var dismiss
    @ScaledMetric(relativeTo: .footnote) private var textScale: CGFloat = 1
    var size: Size = .standard
    @ViewBuilder let content: Content

    private var detents: Set<PresentationDetent> {
        if dynamicType.isAccessibilitySize { return [.large] }
        // Keep room for the fixed-height controls even at smaller text sizes.
        let scale = max(1, textScale)
        switch size {
        case .standard: return [.fraction(0.7), .large]
        case .invitation: return [.height(440 * scale), .large]
        case .nameEditor:
            // A second detent would let the keyboard expand this single field to full screen.
            return [.height(180 * scale)]
        }
    }

    var body: some View {
        NavigationStack {
            content
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        if #available(iOS 26, *) {
                            Button(role: .close) { dismiss() }
                        } else {
                            Button("Done") { dismiss() }
                        }
                    }
                }
        }
        .presentationDetents(detents)
        .presentationDragIndicator(.visible)
    }
}

struct SharingSheetScrollView<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        ScrollView {
            content
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
        }
        .scrollBounceBehavior(.basedOnSize)
        .scrollDismissesKeyboard(.interactively)
    }
}

/// Prominent treatment for sending, accepting, or saving a sharing change.
struct SharingPrimaryActionAppearance: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26, *) {
            content.buttonStyle(.glassProminent)
        } else {
            content.buttonStyle(.borderedProminent)
        }
    }
}
