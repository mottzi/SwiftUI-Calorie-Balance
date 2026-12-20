import SwiftUI
import WidgetKit

/// Watch navigation for personal health and shared calorie cards.
struct ContentView: View {

    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(WatchSharingStore.self) private var sharing
    
    @State private var Watch = Connectivity.shared
    @State private var Interface: HealthInterface
    @State private var weightHistory = WeightHistory()

    @State private var healthDataMode = HealthDataMode.shared
    @State private var refreshRevision = 0
    @State private var healthAccessRequested = false
    #if DEBUG && targetEnvironment(simulator)
    @State private var tabSelection: WatchTab = WatchSharingFixtures.isActive
        && ProcessInfo.processInfo.arguments.contains("--watch-sharing-open") ? .sharing : .calories
    #else
    @State private var tabSelection: WatchTab = .calories
    #endif
    @State private var modeSelection: GraphMode = .now

    @Namespace private var balanceNamespace

    init(Interface: HealthInterface) {
        _Interface = State(initialValue: Interface)
    }
    
    var body: some View {
        NavigationStack {
            TabView(selection: $tabSelection) {
                CaloriesTab(
                    mode: modeSelection,
                    toggleMode: toggleMode,
                    balanceNamespace: balanceNamespace,
                    balanceInToolbar: tabSelection == .macros
                )
                    .sensoryFeedback(.selection, trigger: modeSelection)
                    .tag(WatchTab.calories)

                MacrosTab(mode: modeSelection)
                    .tag(WatchTab.macros)

                WeightTab()
                    .tag(WatchTab.weight)

                WatchSharingView()
                    .tag(WatchTab.sharing)
            }
            .toolbar {
                if tabSelection == .calories || tabSelection == .macros {
                    // Render the moving graph here so page blur doesn't duplicate it.
                    ToolbarItem(placement: .topBarLeading) {
                        CircleBalanceGraphWatch(mode: modeSelection)
                            .matchedGeometryEffect(
                                id: "balance",
                                in: balanceNamespace,
                                properties: reduceMotion ? [] : .frame,
                                isSource: tabSelection == .macros
                            )
                            .frame(width: 28, height: 28)
                            .opacity(!reduceMotion || tabSelection == .macros ? 1 : 0)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
            }
            .opacity(Interface.sample.isUnavailable && tabSelection.needsHealthData ? 0 : 1)
            .accessibilityHidden(Interface.sample.isUnavailable && tabSelection.needsHealthData)
            .overlay {
                if Interface.sample.isUnavailable, tabSelection.needsHealthData {
                    Text("Health data unavailable")
                        .font(.caption)
                        .padding()
                        .background(.background, in: .rect(cornerRadius: 12))
                }
            }
            .tabViewStyle(.verticalPage)
            .toolbar(tabSelection == .weight ? .hidden : .visible, for: .navigationBar)
            .task(id: healthDataMode.usesSampleData) {
                healthAccessRequested = false
                weightHistory.reset()
                // Sample reads bypass authorization; returning to HealthKit requests access.
                _ = await HealthRepository.shared.requestPermission()
                guard !Task.isCancelled else { return }
                healthAccessRequested = true
                refreshRevision += 1
            }
            .task(id: refreshRevision) {
                guard scenePhase == .active, healthAccessRequested else { return }
                async let metrics: Void = Interface.updateMetrics()
                async let weight: Void = weightHistory.fetchData(
                    supplement: healthDataMode.usesSampleData ? nil : Watch.receivedWeightHistory
                )
                _ = await (metrics, weight)
            }
            .task(id: scenePhase == .active && healthAccessRequested && !healthDataMode.usesSampleData) {
                guard scenePhase == .active, healthAccessRequested, !healthDataMode.usesSampleData else { return }
                for await _ in HealthRepository.shared.weightChanges() {
                    guard !Task.isCancelled else { return }
                    refreshRevision += 1
                }
            }
            .onChange(of: Watch.lastReceivedSettingsContext, initial: true) { _, newValue in
                guard newValue != nil else { return }
                refreshRevision += 1
            }
            .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in
                updateDay()
                refreshRevision += 1
            }
            .onChange(of: scenePhase) { oldPhase, newPhase in
                // cancel the previous refresh whenever the scene changes phase
                refreshRevision += 1
                if newPhase == .active {
                    updateDay()
                } else if oldPhase == .active && newPhase == .inactive {
                    // make sure that the next timeline reload fetches live data
                    
                    // force timeline reload
                    WidgetCenter.shared.reloadAllTimelines()
                }
            }
        }
        .fontDesign(.rounded)
        .environment(Interface)
        .environment(weightHistory)
        .modifier(WatchSharingReceiver(store: sharing, connectivity: Watch))
    }

}

extension ContentView {

    private func toggleMode() {
        withAnimation(reduceMotion ? nil : .bouncy(duration: 0.6)) {
            modeSelection = modeSelection == .now ? .midnight : .now
        }
    }

    /// Replaces the daily model after the calendar day changes.
    private func updateDay() {
        if Interface.id != Calendar.current.startOfDay(for: .now) {
            Interface = HealthInterface(.empty(for: .now))
        }
    }

}

/// Daily carb, fat, and protein totals with progress toward each configured goal.
private struct MacrosTab: View {

    @EnvironmentObject private var settings: Settings

    @Environment(HealthInterface.self) private var health

    let mode: GraphMode

    var body: some View {
        VStack(spacing: 24) {
            ReachableView(
                "Carbs",
                shortKey: "watch.complication.carbs.short",
                consumedValue: health.sample.carbs,
                goalValue: settings.carbsGoal,
                color: settings.consumedColor,
                graphHeight: 10
            )

            ReachableView(
                "Fats",
                consumedValue: health.sample.fats,
                goalValue: settings.fatsGoal,
                color: settings.consumedColor,
                graphHeight: 10
            )

            ReachableView(
                "Protein",
                consumedValue: health.sample.protein,
                goalValue: settings.proteinGoal,
                color: settings.consumedColor,
                graphHeight: 10
            )
        }
        .dynamicTypeSize(...DynamicTypeSize.large)
        .minimumScaleFactor(0.8)
        .padding(.top, 10)
        .scenePadding()
        .containerBackground(background.brighten(-0.3).gradient, for: .tabView)
    }

}

extension MacrosTab {

    private var background: Color {
        let balance = mode == .now ? health.sample.balanceNow : health.sample.balanceMidnight
        return balance >= 0 ? settings.burnedColor : settings.consumedColor
    }

}

/// Watch pages and their health data requirements.
private enum WatchTab {
    case calories
    case macros
    case weight
    case sharing

    var needsHealthData: Bool {
        self == .calories || self == .macros
    }
}

#Preview {
    ContentView(Interface: HealthInterface(.example(for: .now, balance: .deficit)))
        .environmentObject(Settings.shared)
        .environment(WatchSharingStore())
}
