import SwiftUI
import WidgetKit

/// A labeled total and goal with a progress bar, shared by the apps and widgets.
struct ReachableView: View {

    @Environment(\.colorScheme) private var scheme

    @EnvironmentObject private var settings: Settings

    private let context: ViewContext
    private let consumedValue: Int
    private let goalValue: Int
    private let key: LocalizedStringKey
    private let unit: String
    private let numberFormat: IntegerFormatStyle<Int>
    private let color: Color
    private let graphHeight: CGFloat
    private let labelFont: Font
    private let stacksLabel: Bool
    private let emphasizesTotal: Bool
    private let isLoading: Bool

    init(
        _ key: LocalizedStringKey,
        context: ViewContext = .app,
        consumedValue: Int,
        goalValue: Int,
        unit: String = "g",
        numberFormat: IntegerFormatStyle<Int> = .number.grouping(.never),
        color: Color = Color("SecondaryTextColor"),
        graphHeight: CGFloat = 18,
        labelFont: Font = .caption,
        stacksLabel: Bool = false,
        emphasizesTotal: Bool = false,
        isLoading: Bool = false
    ) {
        self.key = key
        self.context = context
        self.consumedValue = consumedValue
        self.goalValue = goalValue
        self.unit = unit
        self.numberFormat = numberFormat
        self.color = color
        self.graphHeight = graphHeight
        self.labelFont = labelFont
        self.stacksLabel = stacksLabel
        self.emphasizesTotal = emphasizesTotal
        self.isLoading = isLoading
    }

    var body: some View {
        VStack(alignment: .leading, spacing: emphasizesTotal ? 6 : 3) {
            if emphasizesTotal {
                totalAndGoal
                    .accessibilityRepresentation { header }
            } else {
                header
            }

            ReachableBar(
                progress: !isLoading && goalValue > 0 ? Double(consumedValue) / Double(goalValue) : 0,
                color: color,
                emptyColor: settings.getGraphEmptyColor(scheme),
                height: graphHeight
            )
            .opacity(isLoading ? 0.6 : 1)
        }
        .accessibilityElement(children: .combine)
    }

    private var header: some View {
        ReachableHeader(
            key: key,
            consumedValue: consumedValue,
            goalValue: goalValue,
            unit: unit,
            numberFormat: numberFormat,
            stacksLabel: stacksLabel,
            animatesValues: context != .app,
            isLoading: isLoading
        )
        .font(labelFont.bold())
    }

    /// The Steps card title already names the metric. Let the goal wrap below the total if needed.
    private var totalAndGoal: some View {
        let total = Text(verbatim: isLoading ? "100" : consumedValue.formatted(numberFormat))
            .font(.title2.bold())
        let goal = Text("Goal \(goalValue.formatted(numberFormat))")
            .font(labelFont.weight(.semibold))
        return ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline) {
                total
                    .fixedSize(horizontal: true, vertical: false)
                if goalValue > 0 {
                    Spacer(minLength: 8)
                    goal
                        .fixedSize(horizontal: true, vertical: false)
                }
            }
            VStack(alignment: .leading, spacing: 2) {
                total
                if goalValue > 0 { goal }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .fontDesign(.rounded)
        .foregroundStyle(Color("TextColor"))
        .padding(.horizontal, 4)
        .redacted(reason: isLoading ? .placeholder : [])
        .transaction { $0.animation = nil }
    }

}

/// Keeps the numeric total together and gives it space before the label.
private struct ReachableHeader: View {

    @Environment(\.dynamicTypeSize) private var dynamicType

    let key: LocalizedStringKey
    let consumedValue: Int
    let goalValue: Int
    let unit: String
    let numberFormat: IntegerFormatStyle<Int>
    let stacksLabel: Bool
    let animatesValues: Bool
    let isLoading: Bool

    var body: some View {
        let stacked = stacksLabel || dynamicType.isAccessibilitySize
        let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2)) : AnyLayout(HStackLayout())
        layout {
            Text(key)
                .lineLimit(stacked ? nil : 1)
                .transaction { $0.animation = nil }

            values
                .contentTransition(.numericText(value: Double(consumedValue)))
                .lineLimit(nil)
                .fixedSize(horizontal: false, vertical: true)
                .layoutPriority(1)
                .frame(maxWidth: .infinity, alignment: stacked ? .leading : .trailing)
                .transaction { if !animatesValues { $0.animation = nil } }
        }
        .fontDesign(.rounded)
        .padding(.horizontal, 4)
        #if !os(watchOS)
        .foregroundStyle(Color("TextColor"))
        #endif
    }

}

extension ReachableHeader {

    @ViewBuilder
    private var values: some View {
        if isLoading {
            Text(
                verbatim: goalValue > 0
                    ? "100 / \(goalValue.formatted(numberFormat)) \(unit)"
                    : "100 \(unit)"
            )
                .foregroundStyle(Color("SecondaryTextColor"))
                .redacted(reason: .placeholder)
        } else if goalValue > 0 {
            Text(
                """
                \(consumedValue, format: numberFormat) / \
                \(goalValue, format: numberFormat) \(unit)
                """
            )
        } else {
            Text("\(consumedValue, format: numberFormat) \(unit)")
        }
    }

}

/// Progress toward a goal, with the fill limited to the bar's length.
private struct ReachableBar: View {

    @Environment(\.colorScheme) private var scheme
    @Environment(\.widgetRenderingMode) private var renderingMode

    let progress: Double
    let color: Color
    let emptyColor: Color
    let height: CGFloat

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(emptyColor.brighten(scheme == .light ? 0.15 : -0.05))
                    .opacity(palette.empty.opacity)

                Capsule()
                    .fill(color.brighten(0.1))
                    .saturation(Settings.baseSaturation - 0.2)
                    .frame(width: geometry.size.width * min(max(progress, 0), 1))
                    .overlay {
                        LinearGradient(
                            colors: [scheme == .dark ? .black : .white, color.brighten(0.1)],
                            startPoint: scheme == .dark ? .bottom : .top,
                            endPoint: scheme == .dark ? .top : .bottom
                        )
                        .opacity(scheme == .dark ? 0.20 : 0.10)
                        .clipShape(Capsule())
                    }
                    .compositingGroup()
                    .opacity(palette.consumed.opacity)
            }
            .clipShape(Capsule())
        }
        .frame(height: height)
        .accessibilityHidden(true)
    }

}

extension ReachableBar {

    private var palette: CalorieGraphPalette {
        var palette = CalorieGraphPalette(burned: color, consumed: color, empty: emptyColor)
        if renderingMode == .accented {
            palette.applyAccentedAppearance()
        }
        return palette
    }

}

/// App or widget context that controls animation of the displayed total.
enum ViewContext: Hashable {

    case app
    case widget(WidgetFamily)

}
