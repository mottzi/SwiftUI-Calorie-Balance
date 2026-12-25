import SwiftUI

/// The local card and mode visible when the user opened the export.
struct CalorieImageSelection: Identifiable {
    let snapshot: CalorieCardSnapshot
    let mode: GraphMode

    var id: UUID { snapshot.id }
}

/// A one-time image export. Browsing here never changes the dashboard or a sharing grant.
struct CalorieImageSheet: View {
    @EnvironmentObject private var settings: Settings
    @Environment(\.colorScheme) private var scheme
    @Environment(\.locale) private var locale

    @State private var date: Date
    @State private var today = Calendar.current.startOfDay(for: .now)
    @State private var mode: GraphMode
    @State private var snapshot: CalorieCardSnapshot
    @State private var showsCalendar = false
    @State private var retry = 0
    @State private var failed = false
    @State private var preview: CalorieImagePreview?

    init(selection: CalorieImageSelection) {
        _date = State(initialValue: selection.snapshot.dayStart)
        _mode = State(initialValue: selection.mode)
        _snapshot = State(initialValue: selection.snapshot)
    }

    private var request: CalorieImageRequest {
        CalorieImageRequest(
            date: date, today: today, mode: mode, scheme: scheme, locale: locale,
            hidesGoalStatus: settings.hideCalorieStatusIcons, retry: retry
        )
    }

    var body: some View {
        let request = request
        SharingSheet {
            SharingSheetScrollView {
                VStack(spacing: 20) {
                    dayPicker
                    if let preview, preview.request == request {
                        Image(uiImage: preview.image)
                            .resizable()
                            .scaledToFit()
                            .clipShape(.rect(cornerRadius: 16))
                            .shadow(color: .black.opacity(0.12), radius: 8, y: 3)
                            .accessibilityLabel(preview.label)
                    } else if failed {
                        ContentUnavailableView {
                            Label("Card unavailable", systemImage: "photo")
                        } actions: {
                            Button("Try again") { retry += 1 }
                        }
                    } else {
                        ProgressView("Loading calories…")
                            .frame(maxWidth: .infinity, minHeight: 180)
                    }

                    if date == today {
                        Picker("Calorie balance", selection: $mode) {
                            Text("Now").tag(GraphMode.now)
                            Text("Midnight").tag(GraphMode.midnight)
                        }
                        .pickerStyle(.segmented)
                        .frame(maxWidth: 300)
                    }

                    if let preview, preview.request == request {
                        let image = Image(uiImage: preview.image)
                        ShareLink(item: image, preview: SharePreview(Text("Calorie balance"), image: image, icon: image)) {
                            Label("Share", systemImage: "square.and.arrow.up")
                                .font(.headline)
                                .frame(maxWidth: .infinity)
                        }
                        .controlSize(.large)
                        .modifier(SharingPrimaryActionAppearance())
                    }
                }
                .frame(maxWidth: 480)
                .frame(maxWidth: .infinity)
            }
            .navigationTitle("Share as Image")
            .navigationBarTitleDisplayMode(.inline)
            .task(id: request) { await load(request) }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)) { _ in
                today = Calendar.current.startOfDay(for: .now)
                date = min(Calendar.current.startOfDay(for: date), today)
            }
        }
    }

    private var dayPicker: some View {
        HStack {
            Button {
                date = date.yesterday
            } label: {
                Label("Previous day", systemImage: "chevron.backward")
                    .labelStyle(.iconOnly)
                    .frame(width: 44, height: 44)
                    .contentShape(.rect)
            }
            Spacer(minLength: 0)
            Button {
                showsCalendar = true
            } label: {
                Label {
                    if date == today || date == today.yesterday {
                        Text(verbatim: date.relative)
                    } else {
                        Text(date, format: .dateTime.day().month().year())
                    }
                } icon: {
                    Image(systemName: "calendar")
                }
            }
            .modifier(SharingActionAppearance())
            .popover(isPresented: $showsCalendar, arrowEdge: .top) {
                DatePicker("Date", selection: $date, in: ...today, displayedComponents: .date)
                    .datePickerStyle(.graphical)
                    .frame(width: 320)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(8)
                    .presentationCompactAdaptation(.popover)
                    .onChange(of: date) {
                        date = Calendar.current.startOfDay(for: date)
                        showsCalendar = false
                    }
            }
            Spacer(minLength: 0)
            Button {
                date = date.tomorrow
            } label: {
                Label("Next day", systemImage: "chevron.forward")
                    .labelStyle(.iconOnly)
                    .frame(width: 44, height: 44)
                    .contentShape(.rect)
            }
            .disabled(date >= today)
        }
        .frame(maxWidth: 300)
    }

    private func load(_ request: CalorieImageRequest) async {
        failed = false
        preview = nil
        if snapshot.dayStart != request.date || (snapshot.midnight != nil) != (request.date == request.today) {
            let sample = await HealthRepository.shared.fetchDailySnapshot(for: request.date, settings: settings)
            guard !Task.isCancelled else { return }
            guard let updated = CalorieCardSnapshotBuilder.build(sample: sample, settings: settings) else {
                failed = true
                return
            }
            snapshot = updated
        }
        preview = request.render(snapshot)
        failed = preview == nil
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
    var retry = 0

    @MainActor
    func render(_ snapshot: CalorieCardSnapshot) -> CalorieImagePreview? {
        guard snapshot.isSupported, date == snapshot.dayStart, date <= today,
              (date == today) == (snapshot.midnight != nil) else { return nil }
        let projection = date == today && mode == .midnight
        let values = projection ? snapshot.midnight ?? snapshot.now : snapshot.now
        let title = date.formatted(.dateTime.day().month(.wide).year().locale(locale))
        let subtitle: String
        if date < today {
            subtitle = String(localized: "Daily balance", locale: locale)
        } else if projection {
            subtitle = String(localized: "Midnight estimate", locale: locale)
        } else {
            let time = snapshot.capturedAt.formatted(.dateTime.hour().minute().locale(locale))
            subtitle = String(localized: "As of \(time)", locale: locale)
        }

        let width: CGFloat = 390
        let renderer = ImageRenderer(content:
            VStack(spacing: 6) {
                HStack {
                    Text(verbatim: title)
                        .foregroundStyle(Color("TextColor"))
                    Spacer()
                    Text(verbatim: subtitle)
                        .foregroundStyle(Color("SecondaryTextColor"))
                }
                .font(.subheadline.weight(.medium))
                .fontDesign(.rounded)
                .padding(.horizontal, 4)

                SharedCalorieCard(
                    hidesGoalStatus: hidesGoalStatus, snapshot: snapshot, mode: projection ? .midnight : .now
                )
            }
            .padding(CardMetrics.horizontalInset)
            .frame(width: width)
            .fixedSize(horizontal: false, vertical: true)
            .background(snapshot.appearance.pageBackground?.color(in: scheme) ?? Color(uiColor: .systemBackground))
            .environment(\.dailyCardMetrics, DailyCardMetrics(width: width, dynamicType: .large))
            .environment(\.colorScheme, scheme)
            .environment(\.locale, locale)
            .environment(\.dynamicTypeSize, .large)
            .environment(\.displayScale, 3)
        )
        renderer.scale = 3
        guard let image = renderer.uiImage else { return nil }
        let unit = snapshot.energyUnit.rawValue
        let balance: LocalizedStringKey = values.balance == 0 ? "Balance" : values.balance > 0 ? "Deficit" : "Surplus"
        let caption = Text(verbatim: "\(title). \(subtitle)")
        let label = Text("\(caption). \(Text(balance)) \(abs(values.balance)) \(unit). Burned \(values.burned) \(unit). Eaten \(values.consumed) \(unit).")
        return CalorieImagePreview(request: self, image: image, label: label)
    }
}

struct CalorieImagePreview {
    let request: CalorieImageRequest
    let image: UIImage
    let label: Text
}
