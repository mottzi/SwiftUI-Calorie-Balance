import SwiftUI

/// Setup flow for Health access, goals, and the energy data source.
struct Onboarding: View {

    @Environment(\.dynamicTypeSize) private var dynamicType
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @EnvironmentObject private var AppSettings: Settings

    @State private var selection: OnboardingState = .welcome
    @State private var showButton = false

    var body: some View {
        GeometryReader { geometry in
            let compact = geometry.size.width < 500
                && geometry.size.height < 940
                && !dynamicType.isAccessibilitySize
            let pinned = dynamicType.isAccessibilitySize && geometry.size.height >= 460
            ScrollViewReader { scroll in
                ScrollView {
                    VStack(spacing: compact ? 0 : 36) {
                        if selection == .welcome {
                            OnboardingWelcome()
                                .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: -200)))
                            if compact { Spacer(minLength: 24) }
                        }

                        OnboardingContent(selection: selection)
                            .padding(.top, compact && selection != .welcome ? 30 : 0)
                            .offset(y: compact && selection == .welcome ? -10 : 0)
                            .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.1)))

                        if compact { Spacer(minLength: 24) }

                        if !pinned {
                            actions(compact: compact)
                        }
                    }
                    .frame(maxWidth: 520)
                    .padding(.top, compact ? (geometry.size.height < 700 ? 30 : 60) : 24)
                    .padding(.bottom, compact ? (selection == .welcome ? 60 : 4) : 24)
                    .frame(maxWidth: .infinity, minHeight: pinned ? nil : geometry.size.height)
                    .id("setup")
                }
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    if pinned {
                        actions(compact: false)
                            .padding(.bottom, 12)
                            .frame(maxWidth: .infinity)
                            .background(AppSettings.AppBackground)
                    }
                }
                .scrollBounceBehavior(.basedOnSize)
                .onChange(of: selection) { scroll.scrollTo("setup", anchor: .top) }
            }
        }
        .task {
            // stop the delayed entrance if the setup view leaves the hierarchy
            do { try await Task.sleep(for: .seconds(1.6)) }
            catch { return }
            withAnimation(reduceMotion ? nil : .smooth(duration: 1.5)) {
                showButton = true
            }
        }
    }

}

extension Onboarding {

    private func actions(compact: Bool) -> some View {
        let visible = showButton || reduceMotion || dynamicType.isAccessibilitySize
        return OnboardingButton(selection: $selection)
            .disabled(!visible)
            .frame(maxWidth: 520)
            .opacity(visible || compact ? 1 : 0)
            .offset(y: visible ? 0 : compact ? 300 : 60)
    }

}

struct OnboardingContent: View {

    @Environment(\.dynamicTypeSize) private var dynamicType

    let selection: OnboardingState

    var body: some View {
        Group {
            switch selection {
                case .welcome:
                    if !dynamicType.isAccessibilitySize {
                        WelcomeView()
                    }

                case .applehealth:
                    AppleHealthView()

                case .maingoal:
                    MaingoalView()

                case .datasource:
                    DataSourceView()

                case .balancegoal:
                    BalanceGoalView()
            }
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, selection == .welcome ? 0 : dynamicType.isAccessibilitySize ? 24 : 40)
    }

}

enum OnboardingState: Int, CaseIterable {

    case welcome = 0
    case applehealth = 1
    case maingoal = 2
    case datasource = 3
    case balancegoal = 4
    
    var buttonText: String {
        switch self {
            case .welcome: String(localized: "Start")
            case .applehealth: String(localized: "Allow")
            case .maingoal: String(localized: "Next")
            case .datasource: String(localized: "Next")
            case .balancegoal: String(localized: "Finish")
        }
    }

}

#Preview { PreviewPager }
