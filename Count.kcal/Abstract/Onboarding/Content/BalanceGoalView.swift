import SwiftUI

struct BalanceGoalView: View {

    @Environment(\.dynamicTypeSize) private var dynamicType
    @EnvironmentObject private var AppSettings: Settings

    
    @State private var balanceSlider = 0.0
    
    var body: some View {
        VStack(spacing: dynamicType.isAccessibilitySize ? 16 : 30) {
            TitleSegment
            ControllerSegment
            InfoSegment
        }
    }

}

extension BalanceGoalView {

    var TitleSegment: some View {
        (
            Text("What is your")
                .foregroundStyle(Color("TextColor").opacity(0.8))
                .fontWeight(.light)
            +
            Text(verbatim: " ")
            +
            Text((String(localized: AppSettings.weightGoal == .lose ? "Calorie Deficit" : "Calorie Surplus")))
            +
            Text(verbatim: " ")
            +
            Text("goal")
                .foregroundStyle(Color("TextColor").opacity(0.8))
                .fontWeight(.light)
            +
            Text(verbatim: "?")
                .foregroundStyle(Color("TextColor").opacity(0.8))
                .fontWeight(.light)
        )
        .font(.title)
        .fontWeight(.semibold)
        .fontDesign(.rounded)
        .foregroundStyle(Color("TextColor").gradient)
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
    }
    
    var ControllerSegment: some View {
        VStack(spacing: 10) {
            HStack(alignment: .lastTextBaseline, spacing: 8) {
                Text("\(AppSettings.balanceGoal)")
                    .font(.title2)
                    .fontWeight(.semibold)
                    .foregroundStyle(Color("TextColor"))
                    .opacity(0.8)
                    .fixedSize()
                
                Text(verbatim: AppSettings.energyUnit == .kJ ? "kJ" : "kcal")
                    .font(.callout)
                    .fontWeight(.regular)
                    .fontDesign(.rounded)
                    .foregroundStyle(Color("TextColor"))
                    .opacity(0.8)
            }
            
            Slider(value: $balanceSlider, in: 0...1350, step: 50)
                .accessibilityLabel(Text(AppSettings.weightGoal == .lose ? "Calorie Deficit" : "Calorie Surplus"))
                .onChange(of: balanceSlider) { _, n in
                    AppSettings.balanceGoal = Int(n)
                }
                .onAppear {
                    balanceSlider = Double(AppSettings.balanceGoal)
                }
                .tint(Color("ConsumedDefault"))
                .sensoryFeedback(.selection, trigger: balanceSlider)
        }
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
    }
    
    var InfoSegment: some View {
        Text("\(balanceGoalDescription)")
            .font(.headline)
            .foregroundStyle(Color("TextColor"))
            .fontWeight(.regular)
            .fontDesign(.rounded)
            .dynamicTypeSize(...DynamicTypeSize.accessibility2)
            .padding(.top, dynamicType.isAccessibilitySize ? 8 : 25)
    }

}

extension BalanceGoalView {

    var balanceGoalDescription: String {
        switch AppSettings.weightGoal {
            case .lose:
                String(
                    localized: "This deficit equates to a weight loss of \(weightChange7) per week or \(weightChange30) per month."
                )
            case .gain:
                String(
                    localized: "This surplus equates to a weight gain of \(weightChange7) per week or \(weightChange30) per month."
                )
        }
    }
    
    var weightChange7: String {
        let unit = AppSettings.weightUnit
        let conversionFactor = unit == .kg ? 1.0 : 2.20462
        
        let kcal = Double(AppSettings.balanceGoal) / (AppSettings.energyUnit == .kJ ? 4.184 : 1.0)
        let weightChange = kcal * 7 / 7700.0 * conversionFactor
        
        return String(format: "%.2f \(unit.rawValue)", weightChange)
    }
    
    var weightChange30: String {
        let unit = AppSettings.weightUnit
        let conversionFactor = unit == .kg ? 1.0 : 2.20462
        
        let kcal = Double(AppSettings.balanceGoal) / (AppSettings.energyUnit == .kJ ? 4.184 : 1.0)
        let weightChange = kcal * 30 / 7700.0 * conversionFactor
        
        return String(format: "%.2f \(unit.rawValue)", weightChange)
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
