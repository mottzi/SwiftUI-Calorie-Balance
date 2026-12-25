import LinkPresentation
import SwiftUI

/// The local card and mode visible when the user opened the export.
struct CalorieImageSelection: Identifiable {
    let snapshot: CalorieCardSnapshot
    let mode: GraphMode
    let currentStreak: CalorieCardSnapshot.StreakSummary?

    var id: UUID { snapshot.id }
}

/// Browsing the export has its own selection and never moves the dashboard.
struct CalorieImageSheet: View {
    @EnvironmentObject private var settings: Settings
    @Environment(\.colorScheme) private var scheme
    @Environment(\.locale) private var locale
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicType
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var navigation: DayPager
    @State private var today = Calendar.current.startOfDay(for: .now)
    @State private var mode: GraphMode
    @State private var toolbarActivations = 0
    @State private var initialSnapshot: CalorieCardSnapshot?
    @State private var showsCalendar = false
    @State private var preview: CalorieImagePreview?
    @State private var pendingShare: CalorieImageRequest?
    @State private var shareCompleted = false
    @State private var shareFailed = false
    @State private var activityError: String?
    @State private var streakFailed = false
    @State private var includesStreak = false
    @State private var streaks: [Date: CalorieCardSnapshot.StreakSummary] = [:]

    init(selection: CalorieImageSelection) {
        _navigation = State(initialValue: DayPager(past: 20, future: 14, today: selection.snapshot.dayStart))
        _mode = State(initialValue: selection.mode)
        _initialSnapshot = State(initialValue: selection.snapshot)
        if let streak = selection.currentStreak {
            _streaks = State(initialValue: [Calendar.current.startOfDay(for: .now).yesterday: streak])
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 20) {
                    dayStrip
                    shareButton
                        .padding(.horizontal, CardMetrics.horizontalInset)
                }
                .frame(maxWidth: CalorieImageArtwork.size.width + 2 * CardMetrics.horizontalInset)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 16)
            }
            .scrollBounceBehavior(.basedOnSize, axes: .vertical)
            .navigationTitle("Share")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { toolbar }
            .sheet(item: $preview, onDismiss: {
                if shareCompleted { dismiss() }
            }) { item in
                CalorieImageActivity(item: item) { completed, error in
                    // Some activities report completion after UIKit has closed the share sheet.
                    if completed && preview == nil {
                        dismiss()
                        return
                    }
                    shareCompleted = completed
                    preview = nil
                    activityError = error
                }
            }
            .alert("Could not share image", isPresented: Binding(
                get: { activityError != nil },
                set: { if !$0 { activityError = nil } }
            )) {
                Button("Try again") { pendingShare = request(for: navigation.selectedDay) }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(verbatim: activityError ?? "")
            }
            .alert("Card unavailable", isPresented: $shareFailed) {
                Button("Try again") { pendingShare = request(for: navigation.selectedDay) }
                Button("Cancel", role: .cancel) {}
            }
            .alert("Streak unavailable", isPresented: $streakFailed) {
                Button("Try again") { includesStreak = true }
                Button("Cancel", role: .cancel) {}
            }
            .task(id: missingStreakDay) {
                if let missingStreakDay { await loadStreak(endingOn: missingStreakDay) }
            }
            .task(id: readyShare) {
                if let readyShare { await prepareShare(readyShare) }
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { updateToday() }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)) { _ in
                updateToday()
            }
        }
        .presentationDetents(dynamicType.isAccessibilitySize ? [.large] : [.height(440)])
        .presentationDragIndicator(.hidden)
        .interactiveDismissDisabled()
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            CalorieModeToolbarButton(mode: navigation.selectedDay == today ? mode : nil) {
                if navigation.selectedDay == today {
                    withAnimation(reduceMotion ? nil : .snappy) {
                        mode = mode == .now ? .midnight : .now
                        toolbarActivations += 1
                    }
                } else {
                    selectDate(today)
                }
            }
        }
        if #available(iOS 26, *) {
            ToolbarSpacer(.fixed, placement: .topBarLeading)
        }
        ToolbarItem(placement: .topBarLeading) { streakToggle }

        ToolbarItem(placement: .topBarTrailing) { calendarButton }
        if #available(iOS 26, *) {
            ToolbarSpacer(.fixed, placement: .topBarTrailing)
        }
        ToolbarItem(placement: .topBarTrailing) {
            if #available(iOS 26, *) {
                Button(role: .close) { dismiss() }
            } else {
                Button("Close", systemImage: "xmark") { dismiss() }
                    .labelStyle(.iconOnly)
            }
        }
        .keepVisibleWhenConstrained()
    }

    private var dayStrip: some View {
        // Reserve the same space for loaded, loading and unavailable cards.
        Color.clear
            .aspectRatio(CalorieImageArtwork.size, contentMode: .fit)
            .padding(.horizontal, CardMetrics.horizontalInset)
            .overlay {
                GeometryReader { geometry in
                    let scale = geometry.size.height / CalorieImageArtwork.size.height
                    DayPageStrip(navigation: navigation, lastDay: today) { day in
                        page(for: day)
                            .frame(width: CalorieImageArtwork.size.width, height: CalorieImageArtwork.size.height)
                            .clipShape(.rect(cornerRadius: 16))
                            .scaleEffect(scale)
                            .frame(width: geometry.size.width, height: geometry.size.height)
                    }
                    .task(id: navigation.selectedDay) { await loadNearbyDays() }
                    .id(ObjectIdentifier(navigation))
                }
            }
            .onChange(of: navigation.selectedDay) {
                navigation.ensureSelectionBuffer()
            }
    }

    @ViewBuilder
    private func page(for day: HealthInterface) -> some View {
        if let snapshot = snapshot(for: day) {
            let request = request(for: day.id)
            CalorieImageArtwork(
                request: request, snapshot: snapshot,
                streak: request.streakDay.flatMap { streaks[$0] },
                interactiveMode: day.id == today ? $mode : nil, toolbarActivations: toolbarActivations
            )
        } else if day.sample.isUnavailable || day.hasLoadedSnapshot {
            ContentUnavailableView {
                Label("Card unavailable", systemImage: "photo")
            } actions: {
                Button("Try again") { Task { await day.updateMetrics(animated: false, force: true) } }
            }
        } else {
            ProgressView("Loading calories…")
        }
    }

    private var calendarButton: some View {
        CalendarToolbarButton(controlsDisabled: false) {
            showsCalendar = true
        }
        .popover(isPresented: $showsCalendar, arrowEdge: .top) {
            DatePicker(
                "Date", selection: Binding(get: { navigation.selectedDay }, set: selectDate),
                in: ...today, displayedComponents: .date
            )
            .datePickerStyle(.graphical)
            .frame(width: 320)
            .fixedSize(horizontal: false, vertical: true)
            .padding(8)
            .presentationCompactAdaptation(.popover)
        }
    }

    private func selectDate(_ date: Date) {
        showsCalendar = false
        let day = Calendar.current.startOfDay(for: date)
        if navigation.pages.contains(where: { $0.id == day }) {
            navigation.selectDay(day, animated: !reduceMotion)
        } else {
            // Jump directly instead of allocating every day between distant months.
            resetPager(at: day)
        }
    }

    private func updateToday() {
        let start = Calendar.current.startOfDay(for: .now)
        guard start != today else { return }
        let selected = min(start, Calendar.current.startOfDay(for: navigation.selectedDay))
        today = start
        streaks.removeAll()
        initialSnapshot = nil
        resetPager(at: selected)
    }

    private func resetPager(at date: Date) {
        pendingShare = nil
        navigation = DayPager(past: 20, future: 14, today: date)
    }

    /// Load the selected day first, then prepare its neighbors for the next gesture.
    private func loadNearbyDays() async {
        let date = navigation.selectedDay
        for target in [date, date.yesterday, date.tomorrow] where target <= today {
            guard !Task.isCancelled else { return }
            guard target != initialSnapshot?.dayStart, let day = navigation.page(for: target),
                  !day.hasLoadedSnapshot else { continue }
            await day.updateMetrics(animated: false)
        }
    }

    private func snapshot(for day: HealthInterface) -> CalorieCardSnapshot? {
        if let initialSnapshot, day.id == initialSnapshot.dayStart { return initialSnapshot }
        guard day.hasLoadedSnapshot else { return nil }
        return CalorieCardSnapshotBuilder.build(sample: day.sample, settings: settings)
    }

    private func request(for date: Date) -> CalorieImageRequest {
        CalorieImageRequest(
            date: date, today: today, mode: date == today ? mode : .now,
            scheme: scheme, locale: locale, hidesGoalStatus: settings.hideCalorieStatusIcons,
            includesStreak: includesStreak
        )
    }

    private var streakToggle: some View {
        let color = settings.weightGoal == .lose ? settings.burnedColor : settings.consumedColor
        return Button {
            withAnimation(reduceMotion ? nil : .snappy) { includesStreak.toggle() }
        } label: {
            StreakFlameIcon(color: includesStreak ? color : .gray, isAnimating: includesStreak)
        }
        .accessibilityLabel("Show streak")
        .accessibilityAddTraits(includesStreak ? .isSelected : [])
        .accessibilityValue(streakAccessibilityValue)
    }

    private var streakAccessibilityValue: Text {
        guard includesStreak, let streakDay else { return Text("") }
        guard let streak = streaks[streakDay] else { return Text("Loading streak") }
        return Text("\(streak.days) days")
    }

    // Keep loading the tapped day's streak even if the pager is still moving.
    private var streakDay: Date? {
        (pendingShare ?? request(for: navigation.selectedDay)).streakDay
    }

    private var missingStreakDay: Date? {
        guard let streakDay, streaks[streakDay] == nil else { return nil }
        return streakDay
    }

    private var readyShare: CalorieImageRequest? {
        missingStreakDay == nil ? pendingShare : nil
    }

    private func loadStreak(endingOn day: Date) async {
        let streak = await SharingStreakBuilder.build(repository: .shared, settings: settings, endingOn: day)
        guard !Task.isCancelled else { return }
        if let streak {
            streaks[day] = streak
        } else {
            pendingShare = nil
            includesStreak = false
            streakFailed = true
        }
    }

    private var shareButton: some View {
        Button {
            pendingShare = request(for: navigation.selectedDay)
        } label: {
            Label("Share", systemImage: "square.and.arrow.up")
                .font(.headline)
                .frame(maxWidth: .infinity)
                .overlay(alignment: .trailing) {
                    if pendingShare != nil { ProgressView().controlSize(.small) }
                }
        }
        .controlSize(.large)
        .modifier(SharingPrimaryActionAppearance())
    }

    /// Capture the selected day at the tap, even if a horizontal swipe is still settling.
    private func prepareShare(_ request: CalorieImageRequest) async {
        guard let day = navigation.page(for: request.date) else {
            pendingShare = nil
            shareFailed = true
            return
        }
        if initialSnapshot?.dayStart != day.id && !day.hasLoadedSnapshot {
            await day.updateMetrics(animated: false)
        }
        guard !Task.isCancelled, pendingShare == request else { return }
        pendingShare = nil
        let streak = request.streakDay.flatMap { streaks[$0] }
        preview = snapshot(for: day).flatMap { request.render($0, streak: streak) }
        shareFailed = preview == nil
    }
}

/// A rendered image is only usable for the exact selection that produced it.
struct CalorieImageRequest: Equatable {
    let date: Date
    let today: Date
    let mode: GraphMode
    let scheme: ColorScheme
    let locale: Locale
    let hidesGoalStatus: Bool
    var includesStreak = false

    var streakDay: Date? {
        includesStreak ? min(date, today.yesterday) : nil
    }

    @MainActor
    func render(_ snapshot: CalorieCardSnapshot, streak: CalorieCardSnapshot.StreakSummary? = nil) -> CalorieImagePreview? {
        guard snapshot.isSupported, date == snapshot.dayStart, date <= today,
              !includesStreak || streak != nil,
              (date == today) == (snapshot.midnight != nil) else { return nil }
        let renderer = ImageRenderer(content: CalorieImageArtwork(request: self, snapshot: snapshot, streak: streak))
        renderer.scale = 3
        guard let image = renderer.uiImage else { return nil }
        let title = String(localized: "Calorie balance", locale: locale)
        let day = String(localized: snapshot.dayTitle(locale: locale, forImage: true))
        return CalorieImagePreview(image: image, title: "\(title) · \(day)")
    }
}

/// The preview and the exported bitmap use the same layout. Only today's live card responds to taps.
private struct CalorieImageArtwork: View {
    static let size = CGSize(width: 390, height: 280)

    let request: CalorieImageRequest
    let snapshot: CalorieCardSnapshot
    let streak: CalorieCardSnapshot.StreakSummary?
    var interactiveMode: Binding<GraphMode>? = nil
    var toolbarActivations = 0

    private var visibleStreak: CalorieCardSnapshot.StreakSummary? {
        guard request.includesStreak, let streak, streak.days > 0 else { return nil }
        return streak
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                SharingCardHeader(
                    snapshot: snapshot, isToday: request.date == request.today,
                    mode: request.mode, forImage: true, inlineMode: visibleStreak != nil
                )
                if let visibleStreak {
                    SharingStreakBadge(streak: visibleStreak, placement: .image)
                        .fontDesign(.rounded)
                        .padding(.trailing, 6)
                }
            }

            if let interactiveMode {
                SharedTodayCalorieCard(
                    hidesGoalStatus: request.hidesGoalStatus, mode: interactiveMode, snapshot: snapshot,
                    toolbarActivations: toolbarActivations
                )
            } else {
                SharedCalorieCard(
                    hidesGoalStatus: request.hidesGoalStatus, snapshot: snapshot,
                    mode: request.date == request.today ? request.mode : .now
                )
                .padding(.bottom, RecessedCardStyle.rimDepth)
            }
        }
        .padding(CardMetrics.horizontalInset)
        .frame(width: Self.size.width, height: Self.size.height)
        .background(snapshot.appearance.pageBackground?.color(in: request.scheme) ?? Color(uiColor: .systemBackground))
        .environment(\.dashboardContentWidth, 0)
        .environment(\.dailyCardMetrics, DailyCardMetrics(width: Self.size.width, dynamicType: .large))
        .environment(\.colorScheme, request.scheme)
        .environment(\.locale, request.locale)
        .environment(\.dynamicTypeSize, .large)
        .environment(\.displayScale, 3)
    }
}

/// Only the share sheet uses the thumbnail. Every destination receives the original image.
final class CalorieImagePreview: NSObject, Identifiable, UIActivityItemSource {
    let image: UIImage
    private let title: String

    init(image: UIImage, title: String) {
        self.image = image
        self.title = title
    }

    func activityViewControllerPlaceholderItem(_ activityViewController: UIActivityViewController) -> Any {
        image
    }

    func activityViewController(
        _ activityViewController: UIActivityViewController, itemForActivityType activityType: UIActivity.ActivityType?
    ) -> Any? {
        image
    }

    func activityViewControllerLinkMetadata(_ activityViewController: UIActivityViewController) -> LPLinkMetadata? {
        let metadata = LPLinkMetadata()
        metadata.title = title
        let thumbnail = image.preparingThumbnail(of: CGSize(width: 256, height: 256)) ?? image
        metadata.iconProvider = NSItemProvider(object: thumbnail)
        metadata.imageProvider = NSItemProvider(object: thumbnail)
        return metadata
    }
}

private struct CalorieImageActivity: UIViewControllerRepresentable {
    let item: CalorieImagePreview
    let onCompletion: @MainActor (Bool, String?) -> Void

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: [item], applicationActivities: nil)
        controller.completionWithItemsHandler = { [onCompletion] _, completed, _, error in
            guard (error as? CocoaError)?.code != .userCancelled,
                  (error as? URLError)?.code != .cancelled else { return }
            Task { @MainActor in
                onCompletion(completed && error == nil, error?.localizedDescription)
            }
        }
        return controller
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
