import SwiftUI

/// Burned and consumed rings with a shared scale and stable projected-resting segment.
struct CalorieCircleGraph: View {

    let energy: EnergyBalance
    var configuration = CalorieCircleConfiguration()
    let palette: CalorieGraphPalette
    var rendering: CalorieGraphRendering = .live

    var body: some View {
        let values = EnergyGraphValues(energy)
        Group {
            CalorieGraphDrawing(values: values, rendering: rendering) { values in
                CalorieCircleDrawing(
                    values: values, configuration: configuration, palette: palette, rendering: rendering
                )
            }
        }
        .modifier(CalorieGraphAnimation(values: values, duration: configuration.animationDuration))
        .graphColorAppearance()
        .accessibilityHidden(true)
    }

}

extension CalorieCircleGraph {

    /// Burned and consumed rings with the same scale and fitted stroke spacing.
    private struct CalorieCircleDrawing: View {

        let values: EnergyGraphValues
        let configuration: CalorieCircleConfiguration
        let palette: CalorieGraphPalette
        let rendering: CalorieGraphRendering

        var body: some View {
            GeometryReader { geometry in
                let diameter = max(0, min(geometry.size.width, geometry.size.height))
                let fitted = configuration.fitted(to: diameter)
                ZStack {
                    CalorieCircleRing(
                        segments: values.burnedSegments,
                        diameter: diameter - fitted.lineWidth,
                        configuration: fitted,
                        palette: palette,
                        retainsProjection: rendering == .widget
                    )
                    CalorieCircleRing(
                        segments: values.consumedSegments,
                        diameter: diameter - 3 * fitted.lineWidth - 2 * fitted.ringSpacing,
                        configuration: fitted,
                        palette: palette
                    )
                }
                .frame(width: diameter, height: diameter)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }

    }

    /// One segmented ring with transparent space at its internal joins.
    private struct CalorieCircleRing: View {

        let segments: [EnergyGraphValues.Segment]
        let diameter: CGFloat
        let configuration: CalorieCircleConfiguration
        let palette: CalorieGraphPalette
        var retainsProjection = false

        var body: some View {
            let cutout = configuration.openAngle.degrees / 360
            let ring = CircleRingSegments(
                boundaries: [0] + segments.map { $0.range.upperBound },
                radius: diameter / 2,
                cutout: cutout,
                gapWidth: configuration.segmentGap
            )
            ZStack {
                // String IDs preserve arc matching between WidgetKit's archived snapshots.
                ForEach(Array(zip(segments, ring.ranges)), id: \.0.id.rawValue) { segment, range in
                    if retainsProjection, segment.id == .prediction,
                       let projection = WidgetProjectionArc(range: range, radius: diameter / 2, cutout: cutout) {
                        arc(segment.id, range: projection.stroke, cutout: cutout)
                            .clipShape(
                                // Only clip the angular endpoint, leaving both radial edges intact.
                                Circle().trim(from: 0, to: projection.clipEnd)
                                    .rotation(.degrees(90))
                                    .stroke(lineWidth: configuration.lineWidth + 2)
                            )
                    } else {
                        arc(segment.id, range: range, cutout: cutout)
                    }
                }
            }
            .frame(width: diameter, height: diameter)
        }

        private func arc(_ part: EnergyGraphValues.Part, range: ClosedRange<Double>, cutout: Double) -> some View {
            CalorieCircleArc(
                range: range,
                fill: palette.fill(for: part),
                background: palette.empty,
                hasBackground: part != .empty,
                cutout: cutout,
                lineWidth: configuration.lineWidth
            )
        }

    }

    /// One energy arc with a matching track beneath translucent colors.
    private struct CalorieCircleArc: View {

        let range: ClosedRange<Double>
        let fill: CalorieGraphPalette.Fill
        let background: CalorieGraphPalette.Fill
        let hasBackground: Bool
        let cutout: Double
        let lineWidth: CGFloat

        var body: some View {
            ZStack {
                CircleProgressView(
                    progress: range.upperBound,
                    color: background.color,
                    cutout: cutout,
                    lineWidth: lineWidth,
                    startProgress: range.lowerBound
                )
                .brightness(background.brightness)
                .opacity(hasBackground ? background.opacity : 0)

                CircleProgressView(
                    progress: range.upperBound,
                    color: fill.color,
                    cutout: cutout,
                    lineWidth: lineWidth,
                    startProgress: range.lowerBound
                )
                .brightness(fill.brightness)
                .opacity(fill.opacity)
            }
        }

    }

}
