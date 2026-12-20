import SwiftUI

struct MacroCard: View {

    @EnvironmentObject private var AppSettings: Settings

    @Environment(HealthInterface.self) private var DataViewModel
    @Environment(\.dailyCardMetrics) private var metrics

    var goals: NutrientGoals? = nil

    var body: some View {
        Card("Nutrients") {
            let layout = metrics.spansCalories
                ? AnyLayout(HStackLayout(spacing: 16))
                : AnyLayout(VStackLayout(spacing: metrics.isRoomy ? 20 : 16))
            layout {
                ForEach(AppSettings.macros) { macro in
                    ReachableView(
                        macro.title,
                        consumedValue: macro.consumed(in: DataViewModel.sample),
                        goalValue: goal(for: macro),
                        color: AppSettings.consumedColor,
                        graphHeight: metrics.isRoomy ? 12 : 10,
                        labelFont: metrics.isRoomy ? .subheadline : .caption,
                        stacksLabel: metrics.spansCalories,
                        isLoading: isLoading
                    )
                    .frame(maxWidth: .infinity, maxHeight: metrics.usesColumns ? .infinity : nil)
                }
            }
            .padding(.horizontal, 11)
            .padding(.bottom, metrics.spansCalories ? 6 : 8)
            .modifier(HealthLoadingPlaceholder(
                isLoading: isLoading,
                label: "Loading nutrient data"
            ))
        }
    }

    private func goal(for macro: MacroNutrient) -> Int {
        guard let goals else { return macro.goal(in: AppSettings) }
        switch macro {
        case .carbs: return goals.carbs
        case .fats: return goals.fats
        case .protein: return goals.protein
        }
    }

    private var isLoading: Bool {
        !DataViewModel.hasLoadedSnapshot || (goals == nil && AppSettings.calorieDataState == .loading)
    }

}

struct NutrientGoals {

    let carbs: Int
    let fats: Int
    let protein: Int

}

#Preview { PreviewPager }
