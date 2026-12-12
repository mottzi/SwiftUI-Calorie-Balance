import SwiftUI

/// One person's sender-rendered cards and contextual sharing controls.
struct SharingPersonDetail: View {

    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dismiss) private var dismiss

    @EnvironmentObject private var settings: Settings

    @State private var mode = GraphMode.now
    @State private var presentedSheet: Sheet?

    let runtime: SharingRuntime
    let coordinator: SharingCoordinator
    let connectionID: UUID

    private var connection: SharingConnection? { coordinator.connections.first { $0.id == connectionID } }

    private var peerName: String { connection?.peer(of: coordinator.identity?.id ?? "")?.displayName ?? "" }

    private var streak: CalorieCardSnapshot.StreakSummary? { coordinator.streak(connectionID: connectionID) }

    private var snapshots: [SharedSnapshotEnvelope] {
        let today = coordinator.snapshots(connectionID: connectionID, scope: .today)
        let history = coordinator.snapshots(connectionID: connectionID, scope: .history)
        return (today + history).sorted { $0.snapshot.dayStart > $1.snapshot.dayStart }
    }

    /// Shows permitted daily cards newest first, with requests and access warnings above them.
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                if let connection {
                    if coordinator.pendingRevocations.contains(where: { $0.connectionID == connectionID }) {
                        SharingPendingRemovalView(runtime: runtime, coordinator: coordinator, connectionID: connectionID)
                    }
                    if connection.scopes.isSuperset(of: [.today, .history]), !snapshots.isEmpty {
                        SharedWeekBalanceChart(snapshots: snapshots.map(\.snapshot))
                            .padding(.horizontal, 4)
                    }
                    if snapshots.isEmpty, let proposal = connection.proposal,
                       proposal.recipientID == coordinator.identity?.id {
                        ContentUnavailableView {
                            Label(connection.requestTitle, systemImage: "person.crop.circle.badge.clock")
                        } actions: {
                            Button("Review request") { presentedSheet = .request }
                                .buttonStyle(.borderedProminent)
                        }
                    } else if snapshots.isEmpty {
                        ContentUnavailableView {
                            Label(connection.sharingStatus, systemImage: "person.crop.circle.badge.clock")
                        } description: {
                            Text(waitingGuidance(connection))
                        } actions: {
                            if connection.scopes.isEmpty && connection.proposal == nil {
                                Button("Request to resume", action: showPermissions)
                                    .buttonStyle(.bordered)
                                    .controlSize(.large)
                            }
                        }
                    } else {
                        ForEach(snapshots) { envelope in
                            SharingCardSection(
                                snapshot: envelope.snapshot,
                                isToday: envelope.scope == .today,
                                mode: envelope.scope == .today ? $mode : .constant(.now)
                            )
                        }
                    }
                }
            }
            .padding(16)
        }
        .task(id: scenePhase == .active) {
            guard scenePhase == .active else { return }
            await runtime.observeSharingScreen(connectionID: connectionID)
        }
        .softTopScrollEdge()
        .background(pageBackground.ignoresSafeArea())
        .navigationTitle(navigationTitle)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if #available(iOS 26, *) {
                if connection != nil {
                    ToolbarItem(placement: .title) {
                        Button(action: showPermissions) {
                            HStack(spacing: 4) {
                                navigationTitle.font(.headline).lineLimit(1)
                                Image(systemName: "chevron.down")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                    .accessibilityHidden(true)
                            }
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(navigationTitle)
                        .accessibilityHint("Open sharing settings")
                    }
                }
                if let updatedAt = coordinator.summaryUpdatedAt(connectionID: connectionID) {
                    ToolbarItem(placement: .subtitle) {
                        updateSubtitle(date: updatedAt)
                            .lineLimit(1)
                            .allowsHitTesting(false)
                    }
                }
                if let streak {
                    ToolbarItem(placement: .topBarTrailing) {
                        SharingStreakBadge(streak: streak)
                    }
                    .sharedBackgroundVisibility(.visible)
                }
            } else {
                leadingToolbarTitle
                trailingToolbarItems
            }
        }
        .sheet(
            item: $presentedSheet,
            onDismiss: {
                if connection == nil { dismiss() }
            }
        ) { sheet in
            switch sheet {
                case .permissions(let connection):
                    SharingPermissionsView(runtime: runtime, coordinator: coordinator, connection: connection)
                case .request:
                    SharingRequestConsentView(runtime: runtime, coordinator: coordinator, connectionID: connectionID)
            }
        }
        .onChange(of: snapshots.first(where: { $0.scope == .today })?.snapshot.senderLocalDate) {
            mode = .now
        }
        .onChange(of: connection == nil) { _, isMissing in
            guard isMissing else { return }
            if presentedSheet == nil { dismiss() }
            else { presentedSheet = nil }
        }
        .modifier(StreakAnimationScope())
    }

}

extension SharingPersonDetail {

    private var navigationTitle: Text {
        if #available(iOS 26, *) {
            return peerName.isEmpty ? Text("Sharing") : Text(verbatim: peerName)
        }
        return Text("")
    }

    private var leadingToolbarTitle: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            VStack(alignment: .leading, spacing: 1) {
                Text(peerName)
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                if let updatedAt = coordinator.summaryUpdatedAt(connectionID: connectionID) {
                    updateSubtitle(date: updatedAt)
                }
            }
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .accessibilityElement(children: .combine)
        }
    }

    private var trailingToolbarItems: some ToolbarContent {
        ToolbarItemGroup(placement: .topBarTrailing) {
            if let streak {
                SharingStreakBadge(streak: streak)
            }
            Button(action: showPermissions) {
                Image(systemName: "gearshape.fill")
                    .foregroundStyle(Color("TextColor"))
                    .fontWeight(.medium)
            }
            .accessibilityLabel("Settings")
            .disabled(connection == nil)
        }
    }

    private func updateSubtitle(date: Date) -> some View {
        SharingUpdateLabel(date: date)
            .font(.caption)
            .foregroundStyle(isMissingToday ? Color.red : Color.secondary)
            .accessibilityValue(isMissingToday ? Text("No update yet today") : Text(""))
    }

    private func showPermissions() {
        if let connection { presentedSheet = .permissions(connection) }
    }

    private var pageBackground: Color {
        let presentation = snapshots + coordinator.snapshots(connectionID: connectionID, scope: .goals)
        guard let latest = presentation.max(by: { $0.snapshot.capturedAt < $1.snapshot.capturedAt })?.snapshot,
              let background = latest.appearance.pageBackground else { return settings.AppBackground }
        return background.color(in: scheme)
    }

    private var isMissingToday: Bool {
        connection?.scopes.contains(.today) == true
            && coordinator.snapshots(connectionID: connectionID, scope: .today).isEmpty
    }

    private func waitingGuidance(_ connection: SharingConnection) -> LocalizedStringResource {
        if connection.scopes.isEmpty { return "Cards stay hidden until both people agree to share." }
        if !connection.scopes.isEmpty && connection.scopes.isDisjoint(with: [.today, .history]) {
            return "Enable Today or Previous 6 Days to share daily goal results."
        }
        if connection.grants.contains(where: { !connection.isReady($0.scope) }) {
            return "Cards appear when both iPhones finish setting up sharing."
        }
        return "Updates arrive when the other person's iPhone sends them."
    }

    /// Permissions or request review for the selected person.
    private enum Sheet: Identifiable {
        case permissions(SharingConnection)
        case request

        var id: String {
            switch self {
                case .permissions: "permissions"
                case .request: "request"
            }
        }
    }

}

/// Sender-dated card with a mode switch if a midnight estimate is available today.
struct SharingCardSection: View {

    @EnvironmentObject private var settings: Settings

    @Environment(\.locale) private var locale

    @Binding var mode: GraphMode

    let snapshot: CalorieCardSnapshot
    let isToday: Bool

    init(snapshot: CalorieCardSnapshot, isToday: Bool, mode: Binding<GraphMode>) {
        self.snapshot = snapshot
        self.isToday = isToday
        _mode = mode
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            CardHeader(
                title: LocalizedStringKey(String(localized: snapshot.dayTitle(locale: locale))),
                secondaryTitle: isToday && snapshot.midnight != nil
                    ? String(localized: mode == .now ? "Now" : "Midnight") : nil
            )
            .accessibilityAddTraits(.isHeader)
            if isToday && snapshot.midnight != nil && snapshot.isSupported {
                SharedTodayCalorieCard(hidesGoalStatus: settings.hideCalorieStatusIcons, mode: $mode, snapshot: snapshot)
            } else {
                SharedCalorieCard(hidesGoalStatus: settings.hideCalorieStatusIcons, snapshot: snapshot, mode: .now)
                    .padding(.bottom, RecessedCardStyle.rimDepth)
            }
            if snapshot.timeZoneIdentifier != TimeZone.current.identifier {
                Text(snapshot.senderCalendar.timeZone.localizedName(for: .generic, locale: locale)
                     ?? snapshot.timeZoneIdentifier)
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

}

/// Shows pending access removal while automatic retries continue.
struct SharingPendingRemovalView: View {

    let runtime: SharingRuntime
    let coordinator: SharingCoordinator
    var connectionID: UUID?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Access removal pending", systemImage: "exclamationmark.icloud")
                .font(.headline)
            if let connectionID, let connection = coordinator.connections.first(where: { $0.id == connectionID }) {
                if connection.scopes.isEmpty {
                    Text("Sharing is paused").font(.subheadline)
                } else {
                    Text("Currently sharing \(Text(connection.scopes.sharingDescription)) on this iPhone.")
                        .font(.subheadline)
                }
            } else {
                Text("Sharing was reduced or stopped on this iPhone.").font(.subheadline)
            }
            Text(
                "iCloud access removal is still pending. The other person may still be able to access earlier cloud copies."
            )
                .font(.subheadline).foregroundStyle(.secondary)

        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .contain)
    }

}

/// Scope drafts distinguish immediate reductions from requested additions.
private struct SharingPermissionsView: View {

    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    @State private var draft: SharingPermissionDraft
    @State private var presentedSheet: Sheet?
    @State private var confirmsChanges = false
    @State private var confirmsPause = false
    @State private var confirmsRemoval = false
    @State private var contentHeight: CGFloat = 300
    @State private var navigationHeight: CGFloat = 0

    let runtime: SharingRuntime
    let coordinator: SharingCoordinator
    let connectionID: UUID
    let peerName: String

    init(runtime: SharingRuntime, coordinator: SharingCoordinator, connection: SharingConnection) {
        self.runtime = runtime
        self.coordinator = coordinator
        connectionID = connection.id
        peerName = connection.peer(of: coordinator.identity?.id ?? "")?.displayName ?? ""
        _draft = State(initialValue: SharingPermissionDraft(connection: connection, accountID: coordinator.identity?.id))
    }

    private var scopes: Set<SharingScope> { draft.scopes }
    private var originalScopes: Set<SharingScope> { draft.acceptedScopes }
    private var additions: Set<SharingScope> { draft.additions }
    private var reductions: Set<SharingScope> { draft.reductions }
    private var connection: SharingConnection? { coordinator.connections.first { $0.id == connectionID } }
    private var hasOutgoingRequest: Bool { draft.proposal?.proposerID == coordinator.identity?.id }
    private var isStale: Bool { connection.map { !draft.matches($0) } ?? true }
    private var actionIsDisabled: Bool { !draft.isEdited || isStale }
    private var cancelsRequest: Bool { hasOutgoingRequest && scopes == originalScopes }

    private var actionTitle: LocalizedStringResource {
        if cancelsRequest { return "Cancel request" }
        if scopes.isEmpty { return "Pause sharing" }
        if !additions.isEmpty && !reductions.isEmpty { return "Save and send request" }
        if hasOutgoingRequest && !additions.isEmpty { return "Update request" }
        if originalScopes.isEmpty { return "Request to resume" }
        return additions.isEmpty ? "Reduce sharing" : "Send request"
    }

    private var confirmationTitle: LocalizedStringResource {
        if cancelsRequest { return "Cancel request?" }
        if scopes.isEmpty { return "Pause sharing with \(peerName)?" }
        return "Reduce sharing with \(peerName)?"
    }

    private var editConsequence: Text {
        if cancelsRequest {
            if originalScopes.isEmpty { return Text("Sharing is paused") }
            return Text("Still sharing \(Text(originalScopes.sharingDescription))")
        }
        if scopes.isEmpty {
            return Text("Sharing pauses for both of you. Resuming requires \(peerName)'s approval.")
        }
        if originalScopes.isEmpty {
            return Text(
                "Ask \(peerName) to resume sharing \(Text(scopes.sharingDescription)). Sharing stays paused until the request is accepted."
            )
        }
        if additions.isEmpty {
            return Text(
                "Both of you stop sharing \(Text(reductions.sharingDescription)). \(Text(scopes.sharingDescription)) stays shared. To restore removed options, \(peerName) must agree."
            )
        }
        if reductions.isEmpty {
            return Text(
                "Ask \(peerName) to add \(Text(additions.sharingDescription)). \(Text(originalScopes.sharingDescription)) stays shared until the request is accepted."
            )
        }
        return Text(
            "Ask \(peerName) to add \(Text(additions.sharingDescription)). \(Text(reductions.sharingDescription)) stops when you send the request. New sharing starts only after the request is accepted."
        )
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    actionButtons
                    if let connection, let proposal = connection.proposal {
                        if proposal.recipientID == coordinator.identity?.id {
                            Button("Review request", systemImage: "envelope") { presentedSheet = .request }
                                .buttonStyle(.bordered)
                                .controlSize(.large)
                                .frame(maxWidth: .infinity)
                        } else {
                            SharingPendingRequestSettings(
                                runtime: runtime,
                                coordinator: coordinator,
                                connection: connection,
                                proposal: proposal,
                                peerName: peerName,
                                onCancelled: resetDraft
                            )
                            .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: -8)))
                        }
                    }
                    permissionOptions
                    Button("How sharing works", systemImage: "info.circle") { presentedSheet = .disclosure }
                        .font(.subheadline)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .buttonStyle(.borderless)
                    if isStale {
                        Button("Use current settings", action: resetDraft)
                            .frame(minHeight: 44)
                    }
                    if let error = runtime.actionError {
                        Text(error)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if draft.isEdited {
                        Button {
                            if reductions.isEmpty && !cancelsRequest { apply() }
                            else { confirmsChanges = true }
                        } label: {
                            Text(actionTitle)
                                .frame(maxWidth: .infinity, minHeight: 44)
                        }
                        .modifier(SharingPrimaryActionAppearance())
                        .disabled(actionIsDisabled)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 16)
                .animation(reduceMotion ? nil : .smooth(duration: 0.3), value: connection?.proposal?.id)
                .onGeometryChange(for: CGFloat.self) { geometry in
                    ceil(geometry.size.height)
                } action: { height in
                    withAnimation(reduceMotion ? nil : .smooth(duration: 0.3)) { contentHeight = height }
                }
            }
            .onGeometryChange(for: CGFloat.self) { geometry in
                geometry.safeAreaInsets.top
            } action: { navigationHeight = $0 }
            .softTopScrollEdge()
            .navigationTitle("Sharing with \(peerName)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if #available(iOS 26, *) {
                        Button(role: .cancel) { dismiss() }
                    } else {
                        Button("Cancel", role: .cancel) { dismiss() }
                    }
                }
            }
            .alert(Text(confirmationTitle), isPresented: $confirmsChanges) {
                Button("Cancel", role: .cancel) { }
                Button(actionTitle, role: reductions.isEmpty ? nil : .destructive) { apply() }
            } message: {
                editConsequence
            }
            .sheet(item: $presentedSheet) { sheet in
                switch sheet {
                    case .disclosure:
                        SharingDisclosureView()
                    case .request:
                        SharingRequestConsentView(runtime: runtime, coordinator: coordinator, connectionID: connectionID)
                }
            }
        }
        .presentationDetents([.height(contentHeight + navigationHeight)])
        .presentationDragIndicator(.visible)
        .onAppear { runtime.clearError() }
        .onChange(of: connection) {
            if !draft.isEdited { resetDraft() }
        }
    }

}

extension SharingPermissionsView {

    private var actionButtons: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                stackedActions
            } else {
                ViewThatFits(in: .horizontal) {
                    SharingActionRow {
                        pauseAction
                        removeAction
                    }
                    .buttonStyle(SharingPermissionActionStyle())

                    stackedActions
                }
            }
        }
        .alert("Pause sharing with \(peerName)?", isPresented: $confirmsPause) {
            Button("Cancel", role: .cancel) { }
            Button("Pause sharing", role: .destructive) { pause() }
        } message: {
            Text(
                "Sharing pauses for both of you. Resuming needs the other person's agreement. Removing iCloud access may take longer. Saved copies cannot be erased."
            )
        }
        .alert("Remove \(peerName)?", isPresented: $confirmsRemoval) {
            Button("Cancel", role: .cancel) { }
            Button("Remove person", role: .destructive) { remove() }
        } message: {
            Text(
                "Sharing ends for both of you. Reconnecting needs a new invitation. Removing iCloud access may take longer. Saved copies cannot be erased."
            )
        }
    }

    private var stackedActions: some View {
        VStack(spacing: 0) {
            pauseAction
            Divider().padding(.leading, 12)
            removeAction
        }
        .buttonStyle(SharingPermissionActionStyle(stacked: true))
        .background(.background.secondary, in: .rect(cornerRadius: 24))
    }

    private var pauseAction: some View {
        Button("Pause") { confirmsPause = true }
            .disabled(connection?.scopes.isEmpty != false)
    }

    private var removeAction: some View {
        Button("Remove", role: .destructive) { confirmsRemoval = true }
            .disabled(connection == nil)
    }

    private var permissionOptions: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Share with each other")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 16)
                .accessibilityAddTraits(.isHeader)
            VStack(spacing: 0) {
                permissionRow("Today", scope: .today, isOn: $draft.today)
                Divider().padding(.leading, 16)
                permissionRow("Previous 6 Days", scope: .history, isOn: $draft.history)
                Divider().padding(.leading, 16)
                permissionRow("Goal status & streak", scope: .goals, isOn: $draft.goals)
            }
            .padding(.vertical, 4)
            .background(.background.secondary, in: .rect(cornerRadius: 24))
            Group {
                if draft.isEdited && !isStale {
                    editConsequence
                } else {
                    if originalScopes == [.goals] {
                        Text("Only your full streak is shared.")
                    } else if originalScopes.contains(.goals) {
                        Text(
                            "Include goal results for shared days and your full streak. Your numeric goal target stays private."
                        )
                    }
                    if originalScopes.isEmpty {
                        Text("Sharing is paused")
                    } else if let connection, !connection.scopes.isEmpty,
                              let startedAt = connection.sharingStartedAt {
                        SharingDurationView(peerName: peerName, startedAt: startedAt)
                    }
                }
            }
            .font(.footnote)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 16)
        }
    }

    private func permissionRow(_ title: LocalizedStringResource, scope: SharingScope, isOn: Binding<Bool>) -> some View {
        Group {
            if draft.baselineScopes.contains(scope) && !originalScopes.contains(scope) {
                LabeledContent {
                    Label("Requested", systemImage: "clock")
                        .labelStyle(.titleAndIcon)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.secondary)
                } label: {
                    Text(title)
                }
                .accessibilityElement(children: .combine)
            } else {
                Toggle(isOn: isOn) { Text(title) }
            }
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 44)
    }

    private func resetDraft() {
        guard let connection else { return }
        draft = SharingPermissionDraft(connection: connection, accountID: coordinator.identity?.id)
        runtime.clearError()
    }

    /// Sharing instructions or request review from the permissions sheet.
    private enum Sheet: String, Identifiable {
        case disclosure, request

        var id: Self { self }
    }

}

/// A row gives both action buttons equal space and fits the wider label.
private struct SharingActionRow: Layout {

    private let gap: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        let minimumWidth = (sizes.map(\.width).max() ?? 0) * CGFloat(subviews.count) + spacing(for: subviews)
        let width = proposal.width.flatMap { $0.isFinite ? max($0, minimumWidth) : nil } ?? minimumWidth
        return CGSize(width: width, height: sizes.map(\.height).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard !subviews.isEmpty else { return }
        let width = max(0, bounds.width - spacing(for: subviews)) / CGFloat(subviews.count)
        for (index, subview) in subviews.enumerated() {
            let centerX = bounds.minX + CGFloat(index) * (width + gap) + width / 2
            subview.place(
                at: CGPoint(x: centerX, y: bounds.midY),
                anchor: .center,
                proposal: ProposedViewSize(width: width, height: bounds.height)
            )
        }
    }

    private func spacing(for subviews: Subviews) -> CGFloat {
        gap * CGFloat(max(0, subviews.count - 1))
    }

}

/// Shares the typography and touch target between the individual and grouped buttons.
private struct SharingPermissionActionStyle: ButtonStyle {

    @Environment(\.isEnabled) private var isEnabled

    var stacked = false

    func makeBody(configuration: Configuration) -> some View {
        let tint: Color = configuration.role == .destructive ? .red : .accentColor
        configuration.label
            .font(.body.weight(.semibold))
            .foregroundStyle(isEnabled ? tint : Color.secondary)
            .lineLimit(stacked ? nil : 1)
            .multilineTextAlignment(stacked ? .leading : .center)
            .fixedSize(horizontal: !stacked, vertical: true)
            .padding(.horizontal, 12)
            .padding(.vertical, 11)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: stacked ? .leading : .center)
            .background {
                if !stacked { RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.background.secondary) }
            }
            .contentShape(.rect)
            .opacity(configuration.isPressed ? 0.6 : 1)
    }

}

/// Request management lives alongside the permissions it changes.
private struct SharingPendingRequestSettings: View {

    let runtime: SharingRuntime
    let coordinator: SharingCoordinator
    let connection: SharingConnection
    let proposal: SharingProposal
    let peerName: String
    let onCancelled: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 6) {
                    if connection.scopes.isEmpty {
                        Text("Request to share \(Text(proposal.scopes.sharingDescription))")
                            .font(.headline)
                    } else {
                        Text("Request to add \(Text(proposal.scopes.subtracting(connection.scopes).sharingDescription))")
                            .font(.headline)
                    }
                    Text("Waiting for \(peerName)'s approval")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
                Divider().padding(.horizontal, 16)
                Button(role: .destructive) {
                    if runtime.applyPermissionChange(
                        on: coordinator,
                        {
                            try coordinator.enqueueCancellation(connectionID: connection.id, proposalID: proposal.id)
                        }
                    ) { onCancelled() }
                } label: {
                    Text("Cancel request")
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .contentShape(.rect)
                }
                .buttonStyle(.borderless)
                .padding(.horizontal, 16)
                .padding(.vertical, 4)
            }
            .background(.background.secondary, in: .rect(cornerRadius: 24))
            Group {
                if connection.scopes.isEmpty {
                    Text("Sharing remains paused until the request is accepted.")
                } else {
                    Text("Still sharing \(Text(connection.scopes.sharingDescription))")
                }
            }
            .font(.footnote)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 16)
        }
    }

}

extension SharingPermissionsView {

    private func pause() {
        if runtime.applyPermissionChange(
            on: coordinator,
            {
                try coordinator.enqueueScopeChange(connectionID: connectionID, to: [])
            }
        ) {
            resetDraft()
        }
    }

    private func remove() {
        runtime.applyPermissionChange(on: coordinator) {
            try coordinator.enqueueRemoval(connectionID: connectionID)
        }
    }

    /// Rebase the draft with its own persisted edit before the request is rendered.
    private func apply() {
        let submitted = draft
        withAnimation(reduceMotion ? nil : .smooth(duration: 0.3)) {
            let saved = runtime.applyPermissionChange(on: coordinator) {
                guard let current = connection, submitted.matches(current)
                else { throw SharingError.staleRevision }
                if submitted.scopes == submitted.acceptedScopes,
                   let proposal = submitted.proposal, proposal.proposerID == coordinator.identity?.id {
                    try coordinator.enqueueCancellation(connectionID: connectionID, proposalID: proposal.id)
                } else {
                    try coordinator.enqueueScopeChange(connectionID: connectionID, to: submitted.scopes)
                }
            }
            if saved { resetDraft() }
        }
    }

}

