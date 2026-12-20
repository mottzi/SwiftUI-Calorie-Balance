import SwiftUI

struct OnboardingButton: View {

    @Environment(\.dynamicTypeSize) private var dynamicType
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @EnvironmentObject private var AppSettings: Settings
    
    @Binding var selection: OnboardingState
    
    var body: some View {
        VStack(spacing: 12) {
            if !dynamicType.isAccessibilitySize { progressDots }
            advanceButton
                .keyboardShortcut(.defaultAction)
            if dynamicType.isAccessibilitySize { progressDots }
            if selection != .welcome {
                backButton
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(.horizontal, dynamicType.isAccessibilitySize ? 24 : 55)
        .sensoryFeedback(.selection, trigger: selection)
    }

    private var advanceButton: some View {
        Button {
            if selection == .applehealth {
                Task { @MainActor in
                    _ = await HealthRepository.shared.requestPermission()
                    // keep a later navigation choice if permission completed after the user moved back
                    guard selection == .applehealth else { return }
                    withAnimation(reduceMotion ? nil : .default) {
                        selection = .maingoal
                    }
                }
                
                return
            }
            
            if let new = OnboardingState(rawValue: selection.rawValue + 1) {
                withAnimation(reduceMotion ? nil : .default) {
                    selection = new
                }
            } else {
                withAnimation(reduceMotion ? nil : .smooth(duration: 4)) {
                    AppSettings.showWelcome = false
                }
            }
        } label: {
            Text(selection.buttonText)
                .font(.title3)
                .fontWeight(.medium)
                .fontDesign(.rounded)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
        .tint(selection == .balancegoal ? Color("ConsumedDefault") : .blue)
        .foregroundStyle(Color("TextColor"))
    }

    private var progressDots: some View {
        HStack(spacing: 8) {
            ForEach(1..<OnboardingState.allCases.count, id: \.self) { i in
                Circle()
                    .fill(Color("TextColor"))
                    .frame(width: 8, height: 8)
                    .opacity(selection.rawValue >= i ? 1 : 0.25)
            }
        }
        .accessibilityRepresentation {
            ProgressView(value: Double(selection.rawValue), total: Double(OnboardingState.allCases.count - 1))
        }
    }

    private var backButton: some View {
        Button {
            if let new = OnboardingState(rawValue: selection.rawValue - 1) {
                withAnimation(reduceMotion ? nil : .bouncy) {
                    selection = new
                }
            }
        } label: {
            Text("Back")
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(.rect)
                .tint(selection == .balancegoal ? Color("ConsumedDefault").brighten(0.1) : .blue)
        }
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
