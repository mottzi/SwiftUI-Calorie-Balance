import SwiftUI

/// Weight history with weekly and monthly chart pages.
struct WeightCard: View {

    @State private var pageSelection: PagerSelection? = .first

    @Environment(\.scenePhase) private var scenePhase
    @Environment(WeightHistory.self) private var weights

    var body: some View {
        Card("Weight", innerPadding: 0) {
            VStack(spacing: 0) {
                WeightTopBar(pageSelection: $pageSelection)
                    .padding(.horizontal, 27)
                    .padding(.top, 20)

                ScrollView(.horizontal) {
                    HStack(spacing: 0) {
                        chartPage(.weekly)
                            .id(PagerSelection.first)
                        chartPage(.monthly)
                            .id(PagerSelection.second)
                    }
                    .scrollTargetLayout()
                }
                .scrollPosition(id: $pageSelection)
                .scrollTargetBehavior(.paging)
                .scrollIndicators(.hidden)
                .animation(.snappy, value: pageSelection)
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
        WeightChart(page: page)
            // Reserve space for labels above the highest weekly point.
            .padding(.top, 22)
            .frame(height: 130)
            .padding(.top, 2)
            .padding(.leading, 22)
            .padding(.trailing, 16)
            .containerRelativeFrame(.horizontal)
    }
}

struct WeightChart: View {

    @Environment(WeightHistory.self) private var weights

    let page: WeightPage

    var body: some View {
        if weights.validData(page).isEmpty {
            if weights.isLoading || (weights.updatedAt == nil && !weights.refreshFailed) {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                VStack(spacing: 8) {
                    Image(systemName: "scalemass")
                        .font(.title3)
                        .accessibilityHidden(true)
                    Text("No weight measurements")
                        .font(.footnote)
                }
                .foregroundStyle(Color("SecondaryTextColor"))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        } else if page == .weekly {
            WeeklyChart()
                .accessibilityLabel("Weekly weight history")
        } else {
            MonthlyChart()
                .accessibilityLabel("Monthly weight history")
        }
    }

}

#Preview { PreviewPager }
