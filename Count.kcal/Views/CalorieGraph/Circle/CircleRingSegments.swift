import SwiftUI

/// Ordered ring ranges with gaps that narrow around small energy segments.
struct CircleRingSegments {

    let ranges: [ClosedRange<Double>]

    /// Converts proportional boundaries into arc ranges with gaps limited by segment size.
    init(
        boundaries: [Double],
        radius: CGFloat,
        cutout: Double = 0.25,
        gapWidth: CGFloat = 2
    ) {
        let arcLength = max(0, radius) * 2 * .pi * (1 - min(max(cutout, 0), 1))
        let halfGap = arcLength > 0 ? max(0, gapWidth) / (2 * arcLength) : 0
        ranges = zip(boundaries.indices.dropLast(), boundaries.indices.dropFirst()).map { lower, upper in
            let start = boundaries[lower]
            let end = boundaries[upper]
            let segmentLimit = (end - start) / 4
            let leading = min(halfGap, segmentLimit, start / 4)
            let trailing = min(halfGap, segmentLimit, (1 - end) / 4)
            return (start + leading)...(end - trailing)
        }
    }

}

/// Keep both native trims nonempty when the widget switches to Now.
/// The stroke extends into the opening. A clip starting at six o'clock
/// hides that extension and exposes only the original segment, including its gaps.
struct WidgetProjectionArc {
    let stroke: ClosedRange<Double>
    let clipEnd: Double

    init?(range: ClosedRange<Double>, radius: CGFloat, cutout: Double) {
        guard radius > 0, cutout > 0, cutout < 1 else { return nil }
        let sweep = 1 - cutout
        // Separate coincident antialiased edges by one point when fully hidden.
        let clearance = min(1 / (2 * .pi * radius), cutout / 8)
        let offset = range.lowerBound == range.upperBound ? clearance / sweep : 0
        // Stroke progress is relative to the open ring, clip progress to a full turn.
        stroke = (range.lowerBound + offset)...(1 + cutout / 4 / sweep)
        clipEnd = cutout / 2 + range.upperBound * sweep
    }
}
