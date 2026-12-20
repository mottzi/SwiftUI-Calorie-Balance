import SwiftUI

/// Weight history with weekly and monthly chart pages.
struct WeightCard: View {

    @State private var pageSelection: PagerSelection? = .first

    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dashboardContentWidth) private var width
    @Environment(\.dashboardViewportHeight) private var viewportHeight
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(WeightHistory.self) private var weights

    private var isRoomy: Bool { width >= 550 }

    static func chartHeight(for width: CGFloat, viewportHeight: CGFloat = 0) -> CGFloat {
        let ideal = min(270, max(130, (width - 2 * CardMetrics.horizontalInset) * 0.26))
        guard viewportHeight > 0 else { return ideal }
        // Short, wide windows still need room for both axes and the point labels.
        return min(ideal, max(176, (viewportHeight * 0.23).rounded()))
    }

    var body: some View {
        Card("Weight", innerPadding: 0) {
            VStack(spacing: isRoomy ? 4 : 0) {
                WeightTopBar(pageSelection: $pageSelection, isRoomy: isRoomy)
                    .padding(.leading, isRoomy ? 28 : 27)
                    .padding(.trailing, isRoomy ? 24 : 27)
                    .padding(.top, isRoomy ? 18 : 20)

                ScrollViewReader { proxy in
                    ScrollView(.horizontal) {
                        HStack(spacing: 0) {
                            chartPage(.weekly)
                                .id(PagerSelection.first)
                            chartPage(.monthly)
                                .id(PagerSelection.second)
                        }
                        .scrollTargetLayout()
                    }
                    .scrollPosition(id: $pageSelection, anchor: .center)
                    .scrollTargetBehavior(.paging)
                    .scrollIndicators(.hidden)
                    .animation(reduceMotion ? nil : .snappy, value: pageSelection)
                    .onGeometryChange(for: CGFloat.self) { geometry in
                        geometry.size.width
                    } action: { pageWidth in
                        // A retained pixel offset can straddle both pages after a resize.
                        guard pageWidth > 0, let pageSelection else { return }
                        var transaction = Transaction(animation: nil)
                        transaction.disablesAnimations = true
                        withTransaction(transaction) {
                            proxy.scrollTo(pageSelection, anchor: .center)
                        }
                    }
                }
                .padding(.bottom, 18)
            }
        }
        .task(id: scenePhase == .active ? HealthRepository.shared.revision : nil) {
            guard scenePhase == .active else { return }
            for await _ in HealthRepository.shared.weightChanges() {
                guard !Task.isCancelled else { return }
                await weights.fetchData()
            }
        }
    }

    private func chartPage(_ page: WeightPage) -> some View {
        WeightChart(page: page, isRoomy: isRoomy)
            // Reserve space for labels above the highest weekly point.
            .padding(.top, isRoomy ? 18 : 22)
            .frame(height: Self.chartHeight(for: width, viewportHeight: viewportHeight))
            .padding(.top, 2)
            .padding(.leading, isRoomy ? 28 : 22)
            .padding(.trailing, isRoomy ? 24 : 16)
            .containerRelativeFrame(.horizontal)
    }
}

struct WeightChart: View {

    @Environment(WeightHistory.self) private var weights

    let page: WeightPage
    var isRoomy = false

    var body: some View {
        if weights.validData(page).isEmpty {
            if weights.isLoading || (weights.updatedAt == nil && !weights.refreshFailed) {
                ProgressView()
                    .accessibilityLabel("Loading weight history")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                VStack(spacing: 8) {
                    Image(systemName: "scalemass")
                        .font(isRoomy ? .largeTitle : .title3)
                        .accessibilityHidden(true)
                    Text("No weight measurements")
                        .font(isRoomy ? .body : .footnote)
                        .multilineTextAlignment(.center)
                }
                .foregroundStyle(Color("SecondaryTextColor"))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        } else if page == .weekly {
            WeeklyChart(isRoomy: isRoomy)
                .accessibilityLabel("Weekly weight history")
        } else {
            MonthlyChart(isRoomy: isRoomy)
                .accessibilityLabel("Monthly weight history")
        }
    }

}

#Preview { PreviewPager }
