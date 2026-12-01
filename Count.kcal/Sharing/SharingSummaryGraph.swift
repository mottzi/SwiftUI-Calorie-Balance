import SwiftUI

/// Burned and eaten calories in rings that transition to bars.
struct SharingSummaryGraph: View, Animatable {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @ScaledMetric(relativeTo: .body) private var barHeight: CGFloat = 24
    @ScaledMetric(relativeTo: .body) private var barCenterLift: CGFloat = 2
    @ScaledMetric(relativeTo: .body) private var barGoalSpacing: CGFloat = 6
    @ScaledMetric(relativeTo: .body) private var goalSymbolSize: CGFloat = 10

    var values: EnergyGraphValues
    let palette: CalorieGraphPalette
    let goalReached: Bool?
    var progress: CGFloat

    var body: some View {
        GeometryReader { geometry in
            let tracks = SharingTrackGeometry(
                size: geometry.size,
                progress: progress,
                barHeight: barHeight,
                barOffset: -barCenterLift,
                scheme: scheme
            )
            ZStack {
                ZStack {
                    track(.burned, geometry: tracks)
                    track(.consumed, geometry: tracks)
                }
                .drawingGroup()
                .transaction {
                    // Geometry and calorie values are already interpolated by this view.
                    $0.animation = nil
                    $0.disablesAnimations = true
                }
                .scaleEffect(x: layoutDirection == .rightToLeft ? -1 : 1, y: 1)

                if let goalReached {
                    let ringGoalOffset = tracks.ringOffset + 2
                    let barGoalOffset = tracks.barBottomOffset + barGoalSpacing + goalSymbolSize / 2
                    Image(systemName: goalReached ? "checkmark" : "xmark")
                        .font(.system(size: goalSymbolSize, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: goalSymbolSize, height: goalSymbolSize)
                        .offset(y: ringGoalOffset + progress * (barGoalOffset - ringGoalOffset))
                        .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
                }
            }
        }
    }

    /// Interpolates the ring-to-bar transition and calorie values together.
    var animatableData: AnimatablePair<CGFloat, EnergyGraphValues.AnimatableData> {
        get { AnimatablePair(progress, values.animatableData) }
        set { (progress, values.animatableData) = (newValue.first, newValue.second) }
    }

}

extension SharingSummaryGraph {

    private func track(_ side: EnergyGraphValues.Side, geometry: SharingTrackGeometry) -> some View {
        let segments = values.segments(for: side)
        let ranges = CircleRingSegments(
            boundaries: [0] + segments.map { $0.range.upperBound },
            radius: geometry.ringRadius(for: side),
            cutout: geometry.rings.openAngle.degrees / 360,
            gapWidth: geometry.rings.segmentGap
        ).ranges
        let bands = zip(segments, ranges).map { segment, ringRange in
            let range = geometry.range(from: ringRange, to: segment.range)
            return (id: segment.id, path: geometry.band(range, side: side))
        }
        let occupied = segments.last?.range.lowerBound ?? 0
        let occupiedShape = geometry.band(0...occupied, side: side, rounded: true)
        // Rings have gaps between segments. A flat bar has one uninterrupted track.
        let background = geometry.flatness == 1 ? geometry.band(0...1, side: side) : Path { path in
            for band in bands { path.addPath(band.path) }
        }
        return ZStack {
            background.fill(palette.empty.color)
                .opacity(palette.empty.opacity * (scheme == .light ? 1 - 0.6 * geometry.flatness : 1))
            ForEach(bands.dropLast(), id: \.id) { band in
                let fill = palette.fill(for: band.id)
                band.path.fill(fill.color.gradient, style: FillStyle(antialiased: geometry.flatness < 1))
                    .brightness(fill.brightness)
                    .opacity(fill.opacity)
                    .graphColorAppearance()
            }
            .clipShape(occupiedShape)
        }
        .clipShape(geometry.band(0...1, side: side, rounded: true))
    }

}

extension SharingSummaryGraph {

    static let visibleRingHeightRatio: CGFloat = (1 + cos(rings.openAngle.radians / 2)) / 2
    fileprivate static let rings = CalorieCircleConfiguration(lineWidth: 6, ringSpacing: 2, segmentGap: 2)

}

/// Each cross section stays perpendicular to the spine so the tracks keep their separation throughout the turn.
private struct SharingTrackGeometry {
    let size: CGSize
    let progress: CGFloat
    let flatness: CGFloat
    let rings: CalorieCircleConfiguration
    let ringOffset: CGFloat
    let barBottomOffset: CGFloat
    private let apexY: CGFloat
    private let spineRadius: CGFloat
    private let leading: Bend
    private let trailing: Bend
    private let gap: CGFloat
    private let thickness: CGFloat

    init(
        size: CGSize,
        progress: CGFloat,
        barHeight: CGFloat,
        barOffset: CGFloat,
        scheme: ColorScheme
    ) {
        self.size = size
        self.progress = progress
        flatness = min(1, max(0, progress))
        let diameter = min(size.width, size.height)
        rings = SharingSummaryGraph.rings.fitted(to: diameter)
        ringOffset = diameter * (1 - SharingSummaryGraph.visibleRingHeightRatio) / 2
        spineRadius = diameter / 2 - rings.lineWidth - rings.ringSpacing / 2
        let rowSpacing: CGFloat = scheme == .light ? 1 : 2
        let bottomInset: CGFloat = scheme == .light ? 1 : 0
        barBottomOffset = barOffset + barHeight / 2 - bottomInset
        let ringApex = ringOffset - spineRadius
        apexY = size.height / 2 + ringApex + progress * (barOffset - bottomInset / 2 - ringApex)
        gap = rings.ringSpacing + flatness * (rowSpacing - rings.ringSpacing)
        let barThickness = (barHeight - bottomInset - rowSpacing) / 2
        thickness = rings.lineWidth + flatness * (barThickness - rings.lineWidth)
        // The leading half releases first. The two arcs always meet with the same horizontal tangent.
        let lead = 0.75 * flatness * (1 - flatness)
        let halfSweep = .pi - rings.openAngle.radians / 2
        let outerOffset = gap / 2 + thickness
        leading = Bend(angle: halfSweep * (1 - progress - lead), halfWidth: size.width / 2, outerOffset: outerOffset)
        trailing = Bend(angle: halfSweep * (1 - progress + lead), halfWidth: size.width / 2, outerOffset: outerOffset)
    }

    func ringRadius(for side: EnergyGraphValues.Side) -> CGFloat {
        spineRadius + (side == .burned ? 1 : -1) * (rings.lineWidth + rings.ringSpacing) / 2
    }

    func range(from ring: ClosedRange<Double>, to bar: ClosedRange<Double>) -> ClosedRange<CGFloat> {
        let start = CGFloat(ring.lowerBound) + flatness * CGFloat(bar.lowerBound - ring.lowerBound)
        let end = CGFloat(ring.upperBound) + flatness * CGFloat(bar.upperBound - ring.upperBound)
        return start...end
    }

    func band(_ range: ClosedRange<CGFloat>, side: EnergyGraphValues.Side, rounded: Bool = false) -> Path {
        let start = range.lowerBound, end = range.upperBound
        guard end > start, size.width > 0 else { return Path() }
        let sign: CGFloat = side == .burned ? 1 : -1
        let inner = sign * gap / 2, outer = inner + sign * thickness
        let radius = rounded ? min(CalorieBarConfiguration().cornerRadius * flatness, thickness, size.width * (end - start) / 2) : 0
        var path = Path()
        path.move(to: point(start, inner))
        path.addLine(to: point(start, outer - sign * radius))
        path.addQuadCurve(to: point(start + radius / size.width, outer), control: point(start, outer))
        edge(&path, from: start + radius / size.width, to: end - radius / size.width, offset: outer)
        path.addQuadCurve(to: point(end, outer - sign * radius), control: point(end, outer))
        path.addLine(to: point(end, inner))
        edge(&path, from: end, to: start, offset: inner)
        path.closeSubpath()
        return path
    }

}

extension SharingTrackGeometry {

    private func edge(_ path: inout Path, from start: CGFloat, to end: CGFloat, offset: CGFloat) {
        let steps = max(1, Int(ceil(abs(end - start) * (1 - flatness) * 40)))
        for step in 1...steps {
            let u = start + (end - start) * CGFloat(step) / CGFloat(steps)
            path.addLine(to: point(u, offset))
        }
    }

    private func point(_ u: CGFloat, _ normalOffset: CGFloat) -> CGPoint {
        let position = 2 * u - 1
        let bend = position < 0 ? leading : trailing
        let angle = position * bend.angle
        let chord = position * bend.length * Bend.sinc(angle / 2)
        return CGPoint(
            x: size.width / 2 + chord * cos(angle / 2) + normalOffset * sin(angle),
            y: apexY + chord * sin(angle / 2) - normalOffset * cos(angle)
        )
    }

    /// Arc length has a finite limit as the curve straightens, including during spring overshoot.
    private struct Bend {
        let angle: CGFloat
        let length: CGFloat

        init(angle: CGFloat, halfWidth: CGFloat, outerOffset: CGFloat) {
            self.angle = angle
            let magnitude = abs(angle)
            let span = magnitude < .pi / 2 ? 1 / Self.sinc(magnitude) : magnitude
            length = max(0, halfWidth * span - outerOffset * magnitude)
        }

        static func sinc(_ x: CGFloat) -> CGFloat {
            abs(x) < 0.0001 ? 1 - x * x / 6 : sin(x) / x
        }
    }
}
