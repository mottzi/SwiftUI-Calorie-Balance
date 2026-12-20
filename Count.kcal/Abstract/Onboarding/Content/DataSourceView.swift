import SwiftUI

struct DataSourceView: View {

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicType

    @EnvironmentObject private var AppSettings: Settings

    
    @State private var activeSlider = 0.0
    @State private var passiveSlider = 0.0
    
    var body: some View {
        VStack(spacing: 30) {
            VStack(spacing: 30) {
                (
                    Text("For")
                        .foregroundStyle(Color("TextColor").opacity(0.8))
                        .fontWeight(.light)
                    +
                    Text(verbatim: " ")
                    +
                    Text("burned calories")
                    +
                    Text(", use ...")
                        .foregroundStyle(Color("TextColor").opacity(0.8))
                        .fontWeight(.light)
                )
                .font(.title)
                .fontWeight(.semibold)
                .fontDesign(.rounded)
                .foregroundStyle(Color("TextColor").gradient)
                
                IconPicker(
                    selection: $AppSettings.dataSource.animation(reduceMotion ? nil : .bouncy),
                    first: .apple,
                    second: .custom,
                    firstLabel: "Apple Health",
                    secondLabel: "Custom Data",
                    firstIcon: "heart.fill",
                    secondIcon: "pencil.and.list.clipboard"
                )
                    .frame(width: 120, height: 40)
                    .scaleEffect(1.4)
                    .sensoryFeedback(.selection, trigger: AppSettings.dataSource)
                
                Text(AppSettings.dataSource == .apple ? String("Apple Health") : String(localized: "Custom Data"))
                    .font(.title)
                    .fontWeight(.semibold)
                    .fontDesign(.rounded)
                    .animation(.linear, value: AppSettings.dataSource)
                    .foregroundStyle(Color("TextColor"))
            }
            
            if AppSettings.dataSource == .custom {
                VStack(spacing: 20) {
                    VStack(spacing: 10) {
                        calorieLabel(
                            "Resting Calories",
                            value: AppSettings.customCalPassive,
                            valid: AppSettings.isPassiveValid
                        )
                        Slider(value: $passiveSlider, in: 1000...4000, step: 50)
                            .accessibilityLabel("Resting Calories")
                            .onChange(of: passiveSlider) { _, n in
                                AppSettings.customCalPassive = Int(n)
                            }
                            .onAppear {
                                passiveSlider = Double(AppSettings.customCalPassive)
                            }
                            .sensoryFeedback(.selection, trigger: passiveSlider)
                    }
                    
                    VStack(spacing: 10) {
                        calorieLabel(
                            "Active Calories",
                            value: AppSettings.customCalActive,
                            valid: AppSettings.isActiveValid
                        )
                        Slider(value: $activeSlider, in: 100...2000, step: 50)
                            .accessibilityLabel("Active Calories")
                            .onChange(of: activeSlider) { _, n in
                                AppSettings.customCalActive = Int(n)
                            }
                            .onAppear {
                                activeSlider = Double(AppSettings.customCalActive)
                            }
                            .sensoryFeedback(.selection, trigger: activeSlider)
                    }
                }
                .geometryGroup()
                .transition(reduceMotion ? .opacity : .slide.combined(with: .opacity))
                .animation(reduceMotion ? nil : .snappy, value: AppSettings.dataSource)
            }
        }
    }

}

extension DataSourceView {

    private func calorieLabel(_ title: LocalizedStringKey, value: Int, valid: Bool) -> some View {
        let layout = dynamicType >= .xxLarge
            ? AnyLayout(VStackLayout(spacing: 4))
            : AnyLayout(HStackLayout(alignment: .lastTextBaseline, spacing: 8))
        return layout {
            HStack(spacing: 8) {
                Text(title)
                    .fixedSize(horizontal: false, vertical: true)

                if !valid {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(Color.red.gradient)
                        .offset(y: -1)
                }
            }

            if dynamicType < .xxLarge { Spacer(minLength: 0) }

            HStack(alignment: .lastTextBaseline, spacing: 8) {
                Text("\(value)")
                Text(verbatim: AppSettings.energyUnit == .kJ ? "kJ" : "kcal")
                    .font(.callout)
                    .fontWeight(.regular)
                    .fontDesign(.rounded)
            }
            .fixedSize()
            .opacity(0.8)
        }
        .font(.title2)
        .fontWeight(.semibold)
        .foregroundStyle(Color("TextColor"))
    }

}

#Preview {
    NavigationView {
        ZStack {
            Settings.shared.AppBackground
                .ignoresSafeArea(.all)
            
            Pager(lb: 5, tb: 1)
        }
    }
    .environmentObject(Settings.shared)
    .environment(WeightHistory())
    .environment(Streak())
}
