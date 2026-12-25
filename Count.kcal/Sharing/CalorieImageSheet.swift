import SwiftUI
import LinkPresentation

/// The local card and mode visible when the user opened the export.
struct CalorieImageSelection: Identifiable {
    let snapshot: CalorieCardSnapshot
    let mode: GraphMode

    var id: UUID { snapshot.id }
}

/// Browsing the export has its own selection and never moves the dashboard.
struct CalorieImageSheet: View {
    @EnvironmentObject private var settings: Settings
    @Environment(\.colorScheme) private var scheme
    @Environment(\.locale) private var locale
    @Environment(\.scenePhase) private var scenePhase

    @State private var navigation: DayPager
    @State private var today = Calendar.current.startOfDay(for: .now)
    @State private var mode: GraphMode
    @State private var initialSnapshot: CalorieCardSnapshot?
    @State private var showsCalendar = false
    @State private var preview: CalorieImagePreview?
    @State private var pendingShare: CalorieImageRequest?
    @State private var shareFailed = false

    init(selection: CalorieImageSelection) {
        _navigation = State(initialValue: DayPager(past: 20, future: 14, today: selection.snapshot.dayStart))
        _mode = State(initialValue: selection.mode)
        _initialSnapshot = State(initialValue: selection.snapshot)
    }

    var body: some View {
        SharingSheet(detents: [.height(430)], allowsInteractiveDismissal: false) {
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
            .navigationTitle(Text(navigation.selectedDay, format: .dateTime.day().month(.wide).year()))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { calendarButton }
            }
            .sheet(item: $preview) { item in
                CalorieImageActivity(image: item.image)
            }
            .alert("Card unavailable", isPresented: $shareFailed) {
                Button("Try again") { pendingShare = request(for: navigation.selectedDay) }
                Button("Cancel", role: .cancel) {}
            }
            .task(id: pendingShare) {
                if let pendingShare { await prepareShare(pendingShare) }
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { updateToday() }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)) { _ in
                updateToday()
            }
        }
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
            CalorieImageArtwork(
                request: request(for: day.id), snapshot: snapshot,
                interactiveMode: day.id == today ? $mode : nil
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
        CalendarToolbarButton(showCalendar: $showsCalendar, controlsDisabled: false) {
            showsCalendar.toggle()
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
            navigation.selectDay(day, animated: true)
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
            scheme: scheme, locale: locale, hidesGoalStatus: settings.hideCalorieStatusIcons
        )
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
        preview = snapshot(for: day).flatMap(request.render)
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

    @MainActor
    func render(_ snapshot: CalorieCardSnapshot) -> CalorieImagePreview? {
        guard snapshot.isSupported, date == snapshot.dayStart, date <= today,
              (date == today) == (snapshot.midnight != nil) else { return nil }
        let renderer = ImageRenderer(content: CalorieImageArtwork(request: self, snapshot: snapshot))
        renderer.scale = 3
        guard let image = renderer.uiImage else { return nil }
        return CalorieImagePreview(image: image)
    }
}

/// The preview and the exported bitmap use the same layout. Only today's live card responds to taps.
private struct CalorieImageArtwork: View {
    static let size = CGSize(width: 390, height: 280)

    let request: CalorieImageRequest
    let snapshot: CalorieCardSnapshot
    var interactiveMode: Binding<GraphMode>? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            SharingCardHeader(
                snapshot: snapshot, isToday: request.date == request.today,
                mode: request.mode, now: request.today
            )

            if let interactiveMode {
                SharedTodayCalorieCard(
                    hidesGoalStatus: request.hidesGoalStatus, mode: interactiveMode, snapshot: snapshot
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

struct CalorieImagePreview: Identifiable {
    let id = UUID()
    let image: UIImage
}

/// Provide the same bitmap for the system thumbnail and the outgoing attachment.
private struct CalorieImageActivity: UIViewControllerRepresentable {
    let image: UIImage

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let provider = NSItemProvider(object: image)
        let title = String(localized: "Calorie balance")
        let metadata = LPLinkMetadata()
        metadata.title = title
        metadata.imageProvider = provider
        metadata.iconProvider = provider
        let configuration = UIActivityItemsConfiguration(itemProviders: [provider])
        configuration.metadataProvider = { key in key == .title ? title : nil }
        configuration.perItemMetadataProvider = { _, key in
            key == .linkPresentationMetadata ? metadata : nil
        }
        return UIActivityViewController(activityItemsConfiguration: configuration)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
