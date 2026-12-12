import SwiftUI
import WidgetKit

/// Burned and consumed energy rings sized for the watch app or its complications.
struct CircleBalanceGraphWatch: View {

    @Environment(\.colorScheme) private var scheme
    @Environment(HealthInterface.self) private var day

    @EnvironmentObject private var settings: Settings
    
    var mode: GraphMode
    var rendering: WidgetRenderingMode = .fullColor
    var context: GraphContext = .app
    var cutout = 0.28

    var body: some View {
        if context == .app {
            WatchCalorieDashboardRing(
                energy: mode == .now ? day.sample.now : day.sample.midnight,
                palette: palette,
                cutout: cutout
            )
        } else {
            GeometryReader { geometry in
                let diameter = min(geometry.size.width, geometry.size.height)

                CalorieCircleGraph(
                    energy: mode == .now ? day.sample.now : day.sample.midnight,
                    configuration: context.configuration(for: diameter, cutout: cutout),
                    palette: palette,
                    rendering: context == .app || context == .toolbar ? .live : .widget
                )
                .frame(width: diameter, height: diameter)
                .frame(width: geometry.size.width, height: geometry.size.height)
            }
        }
    }

}

extension CircleBalanceGraphWatch {

    private var palette: CalorieGraphPalette {

        var palette = CalorieGraphPalette(
            burned: settings.burnedColor,
            consumed: settings.consumedColor,
            empty: settings.getGraphEmptyColor(scheme)
        )

        if rendering != .fullColor {
            palette.resting.opacity = 0.7
            palette.empty.opacity = 0.2
            // The forecast sits over the 20% track. Composite it to 58% of the face tint.
            palette.prediction.color = .white
            palette.prediction.opacity = (0.58 - palette.empty.opacity) / (1 - palette.empty.opacity)
        }

        return palette
    }

}

/// Watch graph positions and complication sizes.
enum GraphContext {
    case app
    case toolbar
    case circle
    case circleThick
    case circleFull
    case circleFuller

    /// Sizes rings for the watch surface and uses a fraction of a turn for the opening.
    func configuration(for diameter: CGFloat, cutout: Double) -> CalorieCircleConfiguration {
        let (lineWidth, ringSpacing): (CGFloat, CGFloat) = switch self {
            case .app: (diameter * 0.08, diameter * 0.08 * 0.25)
            case .toolbar: (diameter * 0.13, diameter * 0.13 * 0.25)
            case .circle: (4, 1)
            case .circleThick: (6, 2.5)
            case .circleFull: (8, 2)
            case .circleFuller: (10, 2.5)
        }
        var configuration = CalorieCircleConfiguration(
            lineWidth: lineWidth,
            ringSpacing: ringSpacing,
            openAngle: .degrees(cutout * 360)
        )
        // The rectangular complication scales both gaps with the full circular graph's stroke.
        configuration.segmentGap = self == .circleFuller ? ringSpacing : min(configuration.segmentGap, ringSpacing)
        return configuration
    }
}
