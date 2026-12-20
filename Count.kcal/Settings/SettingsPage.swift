import SwiftUI
import WidgetKit

/// Settings screen for goals, units, and appearance.
struct SettingsPage: View {

    @Environment(\.locale) private var locale
    @Environment(\.dynamicTypeSize) private var dynamicType
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @EnvironmentObject private var AppSettings: Settings

    @Environment(\.colorScheme) private var scheme: ColorScheme
    @Environment(\.dismiss) private var dismiss

    @FocusState private var focusedField: Field?

    @ScaledMetric(relativeTo: .subheadline) private var minimumColumnWidth: CGFloat = 380

    var body: some View {
        GeometryReader { geometry in
            ScrollView {
                preferences(width: geometry.size.width)

                VStack(spacing: 2) {
                    if UIDevice.current.userInterfaceIdiom == .pad {
                        Label("Sharing is available on iPhone", systemImage: "iphone")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, CardMetrics.horizontalInset)
                            .padding(.vertical, 12)
                    }

                    HStack(spacing: 6) {
                        if !dynamicType.isAccessibilitySize {
                            Image(systemName: "laurel.leading")
                                .font(.system(size: 42))
                                .fontWeight(.black)
                                .foregroundStyle(LinearGradient(
                                    colors: [Color("TextColor"), Color("TextColor").opacity(0.5)],
                                    startPoint: .top,
                                    endPoint: .bottom
                                ))
                        }

                        Link(
                            destination: URL(
                                string: "https://apps.apple.com/us/app/count-kcal/id6476797015?action=write-review"
                            )!
                        ) {
                            VStack(spacing: 4) {
                                (dynamicType.isAccessibilitySize
                                    ? AnyLayout(VStackLayout(alignment: .center, spacing: 4))
                                    : AnyLayout(HStackLayout(spacing: 4))) {
                                    Text("Rate us on the")
                                        .font(.headline)
                                        .fontWeight(.semibold)
                                        .foregroundStyle(Color("TextColor").opacity(0.9))
                                        .fixedSize(horizontal: false, vertical: true)

                                    Text(verbatim: "App Store")
                                        .font(.headline)
                                        .fontWeight(.bold)
                                        .foregroundStyle(Color("TextColor"))
                                        .underline()
                                        .shadow(color: Color("TextColor").opacity(0.4), radius: 10, y: -2)
                                }

                                HStack() {
                                    ForEach(1...5, id: \.self) { i in
                                        Image(systemName: "star.fill")
                                            .font(.subheadline)
                                            .fontWeight(.black)
                                            .foregroundStyle(.yellow.opacity(0.9).gradient)
                                    }
                                    
                                    Text(verbatim: "5 / 5")
                                        .font(.caption)
                                        .fontWeight(.light)
                                        .opacity(0.7)
                                        .offset(x: -2)
                                }
                            }
                        }
                        .buttonStyle(.plain)
                        
                        if !dynamicType.isAccessibilitySize {
                            Image(systemName: "laurel.trailing")
                                .font(.system(size: 42))
                                .fontWeight(.black)
                                .foregroundStyle(LinearGradient(
                                    colors: [Color("TextColor"), Color("TextColor").opacity(0.5)],
                                    startPoint: .top,
                                    endPoint: .bottom
                                ))
                        }
                    }
                    .padding(.top, 10)
                    .foregroundStyle(Color("TextColor"))
                    .dynamicTypeSize(...DynamicTypeSize.accessibility2)
                    
                    Divider()
                        .frame(width: 190)
                        .padding(.vertical, 16)
                        .padding(.top, 4)
                        .padding(.bottom, 6)
                
                    (dynamicType.isAccessibilitySize
                        ? AnyLayout(VStackLayout(alignment: .center, spacing: 12))
                        : AnyLayout(HStackLayout(spacing: 24))) {
                        Link(destination: URL(string: "https://x.com/BerkenSayilir")!) {
                            HStack(spacing: 3) {
                                Text("Contact")
                                    .font(.caption)
                                    .foregroundStyle(Color("SecondaryTextColor"))
                                    .fontWeight(.medium)
                                    .padding(.trailing, 4)
                                
                                Image(systemName: "bubble")
                                    .resizable()
                                    .scaledToFit()
                                    .foregroundStyle(Color("TextColor"))
                                    .frame(height: 14)
                                    .fontWeight(.medium)
                                    .offset(y: 1)
                                
                                Image(scheme == .dark ? "XAppWhite" : "XAppBlack")
                                    .resizable()
                                    .scaledToFit()
                                    .frame(height: 18)
                                    .opacity(0.9)
                            }
                        }
                        .buttonStyle(.plain)
                        
                        Link(destination: websiteURL("help")) {
                            HStack(spacing: 3) {
                                Text("Support")
                                    .font(.caption)
                                    .foregroundStyle(Color("SecondaryTextColor"))
                                    .fontWeight(.medium)
                                
                                Image(systemName: "questionmark.circle")
                                    .foregroundStyle(Color("TextColor"))
                                    .fontWeight(.medium)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                    .dynamicTypeSize(...DynamicTypeSize.accessibility2)
                    .padding(.bottom, 6)

                    Link(destination: websiteURL("privacy")) {
                        Label("Privacy", systemImage: "hand.raised")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(Color("SecondaryTextColor"))
                            .frame(minHeight: 44)
                    }
                    .buttonStyle(.plain)
                    .padding(.bottom)
                }
                .padding(.top, 6)
                .frame(maxWidth: 560)

                #if DEBUG
                DebugSettingsCard()
                    .padding(.top, 16)
                    .padding(.bottom, 24)
                    .frame(maxWidth: 560)
                #endif
            }
            .frame(maxWidth: .infinity)
            .scrollDismissesKeyboard(.interactively)
            .animation(
                reduceMotion ? nil : .smooth,
                value: AppSettings.showCalorieLabelBackgrounds
            )
            .scrollIndicators(.hidden)
            .softTopScrollEdge()
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .navigationBarBackButtonHidden(usesLegacyToolbar)
            .onDisappear {
                WidgetCenter.shared.reloadAllTimelines()
            }
            .toolbar {
                ToolbarItem(placement: .keyboard) {
                    Button("Done") {
                        focusedField = nil
                    }
                    .foregroundStyle(Color("TextColor"))
                }

                if usesLegacyToolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button {
                            dismiss()
                        } label: {
                            HStack {
                                Image(systemName: "chevron.left")
                                    .font(.callout)
                                Text("Back")
                            }
                            .foregroundColor(Color("TextColor"))
                            .fontWeight(.semibold)
                        }
                        .padding(.leading, 16)
                    }
                }
                
            }
        }
        .background(AppSettings.AppBackground.ignoresSafeArea())
    }

}

extension SettingsPage {

    private func preferences(width: CGFloat) -> some View {

        let sideBySide = !dynamicType.isAccessibilitySize && width >= 2 * max(370, minimumColumnWidth)
        let layout = sideBySide
            ? AnyLayout(HStackLayout(alignment: .top, spacing: 0))
            : AnyLayout(VStackLayout(spacing: 30))
        let contentWidth = min(width, sideBySide ? 1024 : 560)

        return layout {
            VStack(spacing: 30) {
                EnergySettingsView(
                    focusedField: _focusedField,
                    width: sideBySide ? contentWidth / 2 : contentWidth,
                    alignsWithCards: sideBySide || width >= 500
                )
                NutrientsCard()
                StepsCard(focusedField: _focusedField)
            }
            .frame(minWidth: 0, maxWidth: .infinity)

            VStack(spacing: 30) {
                UnitsCard()
                OtherSettingsCard()
                ColorsCard()
            }
            .frame(minWidth: 0, maxWidth: .infinity)
        }
        .frame(width: contentWidth)
        .padding(.top, sideBySide ? 12 : 0)
    }

    private func websiteURL(_ page: String) -> URL {
        let language = locale.language.languageCode?.identifier ?? "en"
        let suffix = ["de", "fr", "es"].contains(language) ? "\(language)/" : ""
        return URL(string: "https://count.mottzi.codes/\(page)/\(suffix)")!
    }

    private var usesLegacyToolbar: Bool {
        if #available(iOS 26, *) { false } else { true }
    }

}

enum Field: Int, CaseIterable {

    case balance, carbs, fats, protein, passive, active, steps

}

#Preview {
    NavigationView {
        SettingsPage()
            .environmentObject(Settings.shared)
            .environment(HSlider())
    }
}
