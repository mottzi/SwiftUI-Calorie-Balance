import SwiftUI

struct WeightTopBar: View {

    @Environment(\.dynamicTypeSize) private var dynamicType
    @Environment(\.dashboardContentWidth) private var width
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(WeightHistory.self) private var weightHistory
    @EnvironmentObject private var settings: Settings

    @Binding var pageSelection: PagerSelection?
    var isRoomy = false

    private var unit: String { settings.weightUnit == .lbs ? "lbs" : "kg" }

    var body: some View {
        let stacked = dynamicType.isAccessibilitySize
            || (width > 0 && width < (dynamicType >= .xLarge ? 430 : 370))
            || (isRoomy && width < 620 && dynamicType >= .xxLarge)
        let layout = stacked
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(alignment: .center, spacing: isRoomy ? 24 : 20))
        layout {
            periodControl
                .buttonStyle(.plain)
                .fixedSize(horizontal: true, vertical: false)
                .animation(reduceMotion ? nil : .snappy, value: pageSelection)

            latestSample
                .padding(.leading, stacked ? 12 : 0)
        }
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
    }

    @ViewBuilder
    private var periodControl: some View {
        if isRoomy {
            let tint = settings.weightGoal == .lose ? settings.burnedColor : settings.consumedColor
            HStack(spacing: 0) {
                periodButton(.first)
                periodButton(.second)
            }
            .frame(width: min(width * 0.56, 344))
            .background {
                GeometryReader { geometry in
                    RoundedRectangle(cornerRadius: 9)
                        .stroke(Color("TextColor").opacity(0.2), style: StrokeStyle(lineWidth: 1))
                        .fill(tint.opacity(scheme == .dark ? 0.24 : 0.14))
                        .frame(width: geometry.size.width / 2)
                        .frame(maxWidth: .infinity, alignment: pageSelection == .first ? .leading : .trailing)
                }
            }
            .padding(3)
            .background(Color("TextColor").opacity(0.055), in: .rect(cornerRadius: 12))
        } else {
            // Preserve the compact card's single tap target for switching periods.
            Button {
                pageSelection = pageSelection == .first ? .second : .first
            } label: {
                HStack(spacing: 16) {
                    average(.first)
                    averageSymbol
                        .offset(x: pageSelection == .first ? -8 : 8)
                    average(.second)
                }
                .padding(.horizontal, 14)
                .padding(.top, 8)
                .padding(.bottom, 10)
                .contentShape(.rect)
            }
            .background {
                RoundedRectangle(cornerRadius: 10)
                    .stroke(Color("TextColor").opacity(0.2), lineWidth: 2)

                GeometryReader { geometry in
                    RoundedRectangle(cornerRadius: 10)
                        .stroke(Color("TextColor").opacity(0.6), style: StrokeStyle(lineWidth: 1.5))
                        .fill(Color("TextColor").opacity(scheme == .dark ? 0.1 : 0.05))
                        .brightness(level: .secondary)
                        .frame(width: geometry.size.width / 2 + 15)
                        .frame(maxWidth: .infinity, alignment: pageSelection == .first ? .leading : .trailing)
                }
            }
            .accessibilityValue(pageSelection == .first ? Text("Weekly") : Text("Monthly"))
        }
    }

    private func periodButton(_ page: PagerSelection) -> some View {
        Button {
            pageSelection = page
        } label: {
            average(page)
                .lineLimit(2)
                .multilineTextAlignment(.center)
                .minimumScaleFactor(0.8)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 8)
                .padding(.vertical, 8)
                .contentShape(.rect)
        }
        .accessibilityLabel(averageTitle(page))
        .accessibilityValue(Text(verbatim: "\(averageValue(page)) \(unit)"))
        .accessibilityAddTraits(pageSelection == page ? .isSelected : [])
        .hoverEffect(.highlight)
    }

    private var averageSymbol: some View {
        Image(systemName: "circle.slash")
            .font(.subheadline.bold())
            .foregroundStyle(Color("TextColor"))
            .rotationEffect(.degrees(-90))
            .accessibilityHidden(true)
    }

    private func averageValue(_ page: PagerSelection) -> String {
        let value = page == .first ? weightHistory.weightAvg7 : weightHistory.weightAvg30
        return value == 0 ? "-/-" : formattedWeight(value)
    }

    private func formattedWeight(_ value: Double) -> String {
        isRoomy ? value.formatted(.number.precision(.fractionLength(1))) : String(format: "%.1f", value)
    }

    private func averageTitle(_ page: PagerSelection) -> Text {
        if isRoomy {
            return page == .first ? Text("Weekly average") : Text("Monthly average")
        }
        return page == .first ? Text("Weekly") : Text("Monthly")
    }

    private func average(_ page: PagerSelection) -> some View {
        VStack(spacing: 0) {
            Text(verbatim: averageValue(page))
                .font(isRoomy ? .title2 : .title3)
                .fontWeight(.semibold)

            averageTitle(page)
                .font(isRoomy ? .footnote : .caption)
                .fontWeight(isRoomy ? .medium : .light)
        }
        .foregroundStyle(pageSelection == page ? Color("TextColor") : Color("SecondaryTextColor"))
        .frame(minWidth: 60)
    }

    private var latestSample: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .lastTextBaseline, spacing: 2) {
                Text(verbatim: weightHistory.latestWeight.map(formattedWeight) ?? "-/-")
                    .font(isRoomy ? .title2 : .title3)
                    .foregroundStyle(Color("TextColor"))
                    .fontWeight(.semibold)

                Text(verbatim: unit)
                    .font(.headline)
                    .foregroundStyle(Color("SecondaryTextColor"))
                    .fontWeight(.medium)
            }

            Text(weightHistory.latestWeightDate?.relative ?? "Last Sample")
                .font(isRoomy ? .subheadline : .caption)
                .foregroundStyle(Color("SecondaryTextColor"))
                .fontWeight(.light)
        }
        .padding(2)
        .padding(.vertical, 6)
        .padding(.bottom, 2)
        .accessibilityElement(children: .combine)
    }

}

#Preview { PreviewPager }
