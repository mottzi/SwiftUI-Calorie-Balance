import SwiftUI

extension AnyTransition {
    /// The surrounding layout may move, but a revoked value must disappear immediately.
    static func sharingContent(insertion: Self = .opacity) -> Self {
        .asymmetric(insertion: insertion, removal: .opacity.animation(.linear(duration: 0)))
    }
}

/// One person's sender-rendered cards and contextual sharing controls.
struct SharingPersonDetail: View {

    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @EnvironmentObject private var settings: Settings

    @State private var mode = GraphMode.now
    @State private var visibleDay: String?
    @State private var cancellation: SharingConnection?

    let runtime: SharingRuntime
    let coordinator: SharingCoordinator
    let connectionID: UUID
    let present: (SharingPersonSheet) -> Void

    private var connection: SharingConnection? {
        coordinator.connections.first { $0.id == connectionID && $0.hasAcceptedSharing }
            ?? coordinator.acceptedPreviews.first { $0.id == connectionID }
    }

    private var cardStatus: SharingCoordinator.CardStatus {
        guard let connection else { return .noCards }
        return coordinator.cardStatus(for: connection, snapshot: coordinator.summarySnapshot(connectionID: connectionID))
    }

    private var peerName: String { connection?.peer(of: coordinator.identity?.id ?? "")?.displayName ?? "" }

    private var streak: CalorieCardSnapshot.StreakSummary? {
        guard let connection, !coordinator.hidesInitialDecorations(for: connection, status: cardStatus) else { return nil }
        return coordinator.streak(connectionID: connectionID)
    }

    private var cards: SharedCardDisplay {
        SharedCardDisplay(
            scopes: connection?.scopes ?? [],
            today: coordinator.snapshots(connectionID: connectionID, scope: .today).first?.snapshot,
            history: coordinator.snapshots(connectionID: connectionID, scope: .history).map(\.snapshot),
            senderTimeZone: coordinator.senderMetadata(connectionID: connectionID).flatMap {
                TimeZone(identifier: $0.timeZoneIdentifier)
            }
        )
    }

    /// Shows permitted daily cards newest first, with any incoming request.
    var body: some View {
        let cards = cards
        let hasCards = cards.today != nil || !cards.history.isEmpty
        let status = cardStatus
        let showSubtitle = status.timestamp != nil || (hasCards && status != .noCards && status != .unavailable)
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                if let connection {
                    if hasCards {
                        cardStack(cards)
                            .transition(.sharingContent(insertion: reduceMotion ? .identity :
                                .opacity.animation(.easeIn(duration: 0.22))))
                    } else if connection.hasAcceptedSharing, let proposal = connection.proposal,
                       proposal.recipientID == coordinator.identity?.id {
                        ContentUnavailableView {
                            Label(connection.requestTitle, systemImage: "person.crop.circle.badge.clock")
                        } actions: {
                            Button("Review request") { present(.request(coordinator, connectionID)) }
                                .buttonStyle(.borderedProminent)
                        }
                        .transition(.sharingContent())
                    } else {
                        ContentUnavailableView {
                            Label(cardStatus.headline(for: connection.displayScopes), systemImage: "person.crop.circle.badge.clock")
                        } description: {
                            if cardStatus != .unavailable && cardStatus != .temporarilyUnavailable {
                                Text(waitingGuidance(connection))
                            }
                        } actions: {
                            if connection.scopes.isEmpty && connection.proposal == nil {
                                Button("Request to resume", action: showPermissions)
                                    .buttonStyle(.bordered)
                                    .controlSize(.large)
                            }
                        }
                        .transition(reduceMotion ? .identity : .opacity.animation(.easeOut(duration: 0.12)))
                    }
                }
            }
            .padding(16)
            .animation(reduceMotion ? nil : .smooth, value: hasCards)
        }
        .task(id: scenePhase == .active) {
            guard scenePhase == .active else { return }
            await runtime.observeSharingScreen(connectionID: connectionID)
        }
        .scrollPosition(id: $visibleDay, anchor: .top)
        .softTopScrollEdge()
        .background(pageBackground(cards).ignoresSafeArea())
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
                if showSubtitle {
                    ToolbarItem(placement: .subtitle) {
                        updateSubtitle(status)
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
                leadingToolbarTitle(subtitle: showSubtitle ? status : nil)
                trailingToolbarItems
            }
        }
        .confirmationDialog(
            peerName,
            isPresented: Binding(get: { cancellation != nil }, set: { if !$0 { cancellation = nil } }),
            titleVisibility: .visible,
            presenting: cancellation
        ) { preview in
            Button("Cancel request", role: .destructive) {
                guard coordinator.acceptedPreviews.contains(preview) else { return }
                runtime.applyPermissionChange(on: coordinator) { try coordinator.cancelReply(to: preview) }
            }
        }
        .onChange(of: connection?.hasAcceptedSharing) { _, _ in cancellation = nil }
        .onChange(of: cards.today?.senderLocalDate) {
            mode = .now
        }
        .modifier(StreakAnimationScope())
    }

}

extension SharingPersonDetail {

    /// Only the chart slides through a clipped boundary. Today stays fully visible as it moves.
    private func cardStack(_ cards: SharedCardDisplay) -> some View {
        // Make room before fading a new card in so it never covers the next date heading.
        let cardInsertion: AnyTransition = reduceMotion ? .identity :
            .opacity.animation(.easeIn(duration: 0.16).delay(0.26))
        return LazyVStack(alignment: .leading, spacing: 0) {
            // Keep the same top scroll target as Today and the chart arrive independently.
            VStack(alignment: .leading, spacing: 0) {
                VStack(spacing: 0) {
                    if let week = cards.chart {
                        SharedWeekBalanceChart(week: week)
                            .padding(.horizontal, 4)
                            .padding(.bottom, 20)
                            .transition(.sharingContent(insertion: .move(edge: .top).combined(with: .opacity)))
                    }
                }
                .frame(maxWidth: .infinity)
                .clipped()
                if let today = cards.today {
                    SharingCardSection(snapshot: today, isToday: true, mode: $mode)
                        .geometryGroup()
                        .transition(.sharingContent(insertion: cardInsertion))
                }
            }
            .id("week")
            ForEach(cards.history, id: \.senderLocalDate) { day in
                SharingCardSection(snapshot: day, isToday: false, mode: .constant(.now))
                    .geometryGroup()
                    .padding(.top, cards.today == nil && day.id == cards.history.first?.id ? 0 : 20)
                    .transition(.sharingContent(insertion: cardInsertion))
            }
        }
        .scrollTargetLayout()
        .animation(reduceMotion ? nil : .smooth(duration: 0.32),
                   value: [cards.today?.senderLocalDate] + cards.history.map(\.senderLocalDate))
    }

    private var navigationTitle: Text {
        if #available(iOS 26, *) {
            return peerName.isEmpty ? Text("Sharing") : Text(verbatim: peerName)
        }
        return Text("")
    }

    private func leadingToolbarTitle(subtitle: SharingCoordinator.CardStatus?) -> some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            VStack(alignment: .leading, spacing: 1) {
                Text(peerName)
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                if let subtitle {
                    updateSubtitle(subtitle)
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

    @ViewBuilder
    private func updateSubtitle(_ status: SharingCoordinator.CardStatus) -> some View {
        if let date = status.timestamp {
            let days = status.previousDays
            SharingUpdateLabel(date: date, style: days.map(SharingUpdateLabel.Style.lastShared) ?? .relative)
                .font(.caption)
                .foregroundStyle(days != nil ? Color.red : Color.secondary)
                .accessibilityValue(days != nil ? Text("No update yet today") : Text(""))
        } else if let connection {
            Text(status.caption ?? status.headline(for: connection.displayScopes))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func showPermissions() {
        guard let connection else { return }
        if connection.isInitialRequest { cancellation = connection }
        else { present(.permissions(coordinator, connection)) }
    }

    private func pageBackground(_ cards: SharedCardDisplay) -> Color {
        let goals = coordinator.snapshots(connectionID: connectionID, scope: .goals).map(\.snapshot)
        let presentation = cards.history + [cards.today].compactMap { $0 } + goals
        guard let latest = presentation.max(by: { $0.capturedAt < $1.capturedAt }),
              let background = latest.appearance.pageBackground else { return settings.AppBackground }
        return background.color(in: scheme)
    }

    private func waitingGuidance(_ connection: SharingConnection) -> LocalizedStringResource {
        if connection.displayScopes.isEmpty { return "Cards stay hidden until both people agree to share." }
        if connection.displayScopes == [.goals] {
            return "Enable Today or Previous 6 Days to share daily goal results."
        }
        if let caption = cardStatus.caption { return caption }
        return "Updates arrive when the other person's iPhone sends them."
    }

}

/// Presented by the navigation stack, independently of the lifetime of a person row.
enum SharingPersonSheet: Identifiable {
    case permissions(SharingCoordinator, SharingConnection)
    case request(SharingCoordinator, UUID)

    var id: String {
        switch self {
        case .permissions(_, let connection): "permissions-\(connection.id)"
        case .request(_, let id): "request-\(id)"
        }
    }

    @MainActor func content(runtime: SharingRuntime, onRemoved: @escaping () -> Void) -> some View {
        SharingSheet {
            switch self {
            case .permissions(let coordinator, let connection):
                SharingPermissionsView(
                    runtime: runtime, coordinator: coordinator, connection: connection, onRemoved: onRemoved
                )
            case .request(let coordinator, let id):
                SharingRequestConsentView(runtime: runtime, coordinator: coordinator, connectionID: id)
            }
        }
    }
}

/// Sharing details use relative days. Exported images keep their calendar date.
struct SharingCardHeader: View {
    @Environment(\.locale) private var locale
    let snapshot: CalorieCardSnapshot
    let isToday: Bool
    let mode: GraphMode
    var forImage = false
    var inlineMode = false

    private var subtitle: String? {
        guard isToday, snapshot.midnight != nil else { return nil }
        if mode == .midnight { return String(localized: "Midnight", locale: locale) }
        guard forImage else { return String(localized: "Now", locale: locale) }
        let calendar = snapshot.senderCalendar
        return snapshot.capturedAt.formatted(Date.FormatStyle(
            date: .omitted, time: .shortened, locale: locale, calendar: calendar, timeZone: calendar.timeZone
        ))
    }

    var body: some View {
        CardHeader(
            title: LocalizedStringKey(String(localized: snapshot.dayTitle(locale: locale, forImage: forImage))),
            secondaryTitle: subtitle,
            inlineSecondaryTitle: inlineMode
        )
        .accessibilityAddTraits(.isHeader)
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
            SharingCardHeader(snapshot: snapshot, isToday: isToday, mode: mode)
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

/// Scope drafts distinguish immediate reductions from requested additions.
private struct SharingPermissionsView: View {

    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var draft: SharingPermissionDraft
    @State private var destination: Destination?
    @State private var showsConflict = false
    @State private var confirmsChanges = false
    @State private var confirmsPause = false
    @State private var confirmsRemoval = false

    let runtime: SharingRuntime
    let coordinator: SharingCoordinator
    let connectionID: UUID
    let peerName: String
    let onRemoved: () -> Void

    init(
        runtime: SharingRuntime, coordinator: SharingCoordinator, connection: SharingConnection,
        onRemoved: @escaping () -> Void
    ) {
        self.onRemoved = onRemoved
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
    private var isStale: Bool { connection.map { !draft.matches($0) } ?? false }
    private var actionIsDisabled: Bool { connection == nil || !draft.isEdited || isStale }
    private var cancelsRequest: Bool { hasOutgoingRequest && scopes == originalScopes }
    private var requestToWithdraw: SharingProposal? {
        guard !draft.isEdited, let proposal = connection?.proposal,
              proposal.proposerID == coordinator.identity?.id else { return nil }
        return proposal
    }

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
                "Ask \(peerName) to add \(Text(additions.sharingDescription)). Your current sharing stays the same until they accept."
            )
        }
        return Text(
            "Ask \(peerName) to add \(Text(additions.sharingDescription)). \(Text(reductions.sharingDescription)) stops when you send the request. New sharing starts only after the request is accepted."
        )
    }

    var body: some View {
        SharingSheetScrollView {
            VStack(alignment: .leading, spacing: 16) {
                actionButtons
                permissionOptions
                if showsConflict {
                    Text("Sharing changed. Please review your selection.")
                        .font(.footnote)
                        .padding(.horizontal, 16)
                        .fixedSize(horizontal: false, vertical: true)
                        .foregroundStyle(.secondary)
                }
                if let proposal = connection?.proposal, proposal.recipientID == coordinator.identity?.id {
                    Button("Review request", systemImage: "envelope") { destination = .request }
                        .buttonStyle(.bordered)
                        .controlSize(.large)
                        .frame(maxWidth: .infinity)
                }
                Button("How sharing works", systemImage: "info.circle") { destination = .disclosure }
                    .font(.subheadline)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .buttonStyle(.borderless)
                if let error = runtime.actionError {
                    Text(error)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                let withdrawal = requestToWithdraw
                if draft.isEdited || withdrawal != nil {
                    Button(role: withdrawal == nil ? nil : .destructive) {
                        if let withdrawal { cancel(withdrawal) }
                        else if reductions.isEmpty && !cancelsRequest { apply() }
                        else { confirmsChanges = true }
                    } label: {
                        Text(withdrawal == nil ? actionTitle : LocalizedStringResource("Cancel request"))
                            .contentTransition(.identity)
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .modifier(SharingPrimaryActionAppearance())
                    .tint(withdrawal == nil ? Color.accentColor : .red)
                    .disabled(withdrawal == nil && actionIsDisabled)
                    .transition(.opacity)
                }
            }
            .disabled(connection == nil)
            .animation(reduceMotion ? nil : .smooth(duration: 0.25), value: hasOutgoingRequest)
        }
        .softTopScrollEdge()
        .navigationTitle("Sharing with \(peerName)")
        .navigationBarTitleDisplayMode(.inline)
        .alert(Text(confirmationTitle), isPresented: $confirmsChanges) {
            Button("Cancel", role: .cancel) { }
            Button(actionTitle, role: reductions.isEmpty ? nil : .destructive) { apply() }
        } message: {
            editConsequence
        }
        .navigationDestination(item: $destination) { destination in
            switch destination {
            case .disclosure:
                SharingDisclosureView()
            case .request:
                SharingRequestConsentView(runtime: runtime, coordinator: coordinator, connectionID: connectionID) { accepted in
                    let wasEditing = draft.isEdited
                    if let connection, connection.proposal == nil {
                        draft = draft.afterReview(of: connection, accountID: coordinator.identity?.id)
                    }
                    if accepted && !wasEditing { dismiss() }
                    else { self.destination = nil }
                }
            }
        }
        .onAppear { runtime.clearError() }
        .onChange(of: connection, initial: true) {
            guard isStale else { return }
            confirmsChanges = false
            confirmsPause = false
            resetDraft(conflict: draft.isEdited)
        }
        .onChange(of: draft.scopes) {
            if draft.isEdited { showsConflict = false }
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
            VStack(alignment: .leading, spacing: 3) {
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
            .animation(nil, value: hasOutgoingRequest)
        }
    }

    private func permissionRow(_ title: LocalizedStringResource, scope: SharingScope, isOn: Binding<Bool>) -> some View {
        let requested = draft.baselineScopes.contains(scope) && !originalScopes.contains(scope)
        return LabeledContent {
            if requested {
                Label("Requested", systemImage: "clock")
                    .labelStyle(.titleAndIcon)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)
                    .accessibilityLabel(Text(title))
                    .accessibilityValue(Text("Requested"))
            } else {
                Toggle(isOn: isOn) { Text(title) }
                    .labelsHidden()
            }
        } label: {
            Text(title).accessibilityHidden(true)
        }
        .animation(nil, value: requested)
        .padding(.horizontal, 16)
        .frame(minHeight: 44)
    }

    private func resetDraft(conflict: Bool = false) {
        guard let connection else { return }
        showsConflict = conflict
        draft = SharingPermissionDraft(connection: connection, accountID: coordinator.identity?.id)
        runtime.clearError()
    }

    /// Sharing instructions or request review from the permissions sheet.
    private enum Destination: Hashable {
        case disclosure, request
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

extension SharingPermissionsView {

    private func cancel(_ proposal: SharingProposal) {
        if runtime.applyPermissionChange(on: coordinator, {
            try coordinator.enqueueCancellation(connectionID: connectionID, proposalID: proposal.id)
        }) { resetDraft() }
    }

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
        let removed = runtime.applyPermissionChange(on: coordinator) {
            try coordinator.enqueueRemoval(connectionID: connectionID)
        }
        if removed { onRemoved() }
    }

    /// Rebase the draft with its own persisted edit before the request is rendered.
    private func apply() {
        let submitted = draft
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

