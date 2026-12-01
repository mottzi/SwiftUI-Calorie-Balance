import SwiftUI

/// Personal calorie dashboard with controls in the ring and toolbar to switch the balance mode.
struct CaloriesTab: View {

    @EnvironmentObject private var AppSettings: Settings

    @Environment(HealthInterface.self) private var Interface

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    
    let mode: GraphMode
    let toggleMode: () -> Void
    let balanceNamespace: Namespace.ID
    let balanceInToolbar: Bool
    
    var body: some View {
        WatchCalorieDashboard(
            burned: mode == .now ? Interface.sample.now.burned : Interface.sample.midnight.burned,
            consumed: Interface.sample.consumed,
            burnedColor: AppSettings.burnedColor,
            consumedColor: AppSettings.consumedColor
        ) {
            Button(action: toggleMode) {
                CircleBalanceGraphWatch(mode: mode)
                    .matchedGeometryEffect(
                        id: "balance",
                        in: balanceNamespace,
                        properties: reduceMotion ? [] : .frame,
                        isSource: !balanceInToolbar
                    )
                    // Supply the large frame while the shared toolbar copy draws the graph.
                    .opacity(reduceMotion ? 1 : 0)
                    .overlay {
                        CircleBalanceGraphOverlay(
                            balance: balance,
                            isSampleData: Interface.sample.isSampleData,
                            isMarketingMode: HealthDataMode.isMarketingDataEnabled
                        )
                    }
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint(mode == .now ? "Midnight" : "Now")
        }
        .containerBackground(bgColor.brighten(-0.3).gradient, for: .tabView)
        .padding(.top, 18)
        .scenePadding(.horizontal)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button(action: toggleMode) {
                    Label(
                        mode == .now ? "Midnight" : "Now",
                        systemImage: mode == .now ? "sun.min.fill" : "moon.stars.fill"
                    )
                    .labelStyle(.iconOnly)
                    .foregroundStyle(.white.opacity(0.9))
                    .contentTransition(.symbolEffect(.replace))
                }
            }
        }
    }

}

extension CaloriesTab {

    /// Uses the page background to signal the current mode's calorie balance.
    var bgColor: Color {
        balance >= 0 ? AppSettings.burnedColor : AppSettings.consumedColor
    }

}

extension CaloriesTab {

    private var balance: Int {
        mode == .now ? Interface.sample.balanceNow : Interface.sample.balanceMidnight
    }

}

#Preview {
    ContentView(Interface: HealthInterface(.example(for: .now, balance: .deficit)))
        .environmentObject(Settings.shared)
        .environment(WatchSharingStore())
}
