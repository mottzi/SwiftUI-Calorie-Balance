import SwiftUI

/// The strips have full-width, zero-spacing pages. Vertical clipping by the month
/// calendar has no bearing on which page is closest to the horizontal center.
struct CalendarPageMotion: Equatable {
    let index: Int?
    let aligned: Bool
    let travel: CGFloat

    init(offset: CGFloat, width: CGFloat, origin: CGFloat?, leadingInset: CGFloat = 0) {
        let x = offset + leadingInset
        index = width > 0 ? Int(exactly: (x / width).rounded()) : nil
        aligned = index.map { abs(x - CGFloat($0) * width) < 0.5 } ?? false
        travel = origin.map { CalendarPagingBehavior.thresholdTravel(offset - $0) } ?? 0
    }
}

/// Calendar paging that accepts native flicks and 100-point slow drags.
struct CalendarPagingBehavior: ScrollTargetBehavior {

    let travel: CGFloat
    let origin: CGFloat?
    let isScrolling: Bool
    let interruptedAnchor: CGFloat?

    /// Keep the normal paging rules unless a swipe took over a calendar jump.
    func updateTarget(_ target: inout ScrollTarget, context: TargetContext) {

        PagingScrollTargetBehavior().updateTarget(&target, context: context)
        let width = context.containerSize.width
        guard isScrolling else { return }
        guard let origin else { return }
        guard context.axes.contains(.horizontal), width > 0 else { return }
        guard abs(context.originalTarget.rect.width - width) <= 0.5 else { return }
        let start = context.originalTarget.rect.minX
        if interruptedAnchor == nil {
            guard abs(origin - (origin / width).rounded() * width) <= 0.5,
                  abs(origin - start) <= 0.5 else { return }
        }
        target.rect.origin.x = Self.destination(
            original: interruptedAnchor ?? start,
            native: target.rect.minX,
            travel: travel,
            pageWidth: width,
            contentWidth: context.contentSize.width,
            interruptedOrigin: interruptedAnchor == nil ? nil : origin,
            velocity: context.velocity.dx
        )
    }

    @available(iOS 18.4, *)
    /// Uses the native SwiftUI paging properties for calendar strips.
    func properties(context: PropertiesContext) -> Properties {
        PagingScrollTargetBehavior().properties(context: context)
    }

}

extension CalendarPagingBehavior {

    /// Only direction and crossing 100 points affect the slow-drag rule.
    static func thresholdTravel(_ travel: CGFloat) -> CGFloat {
        abs(travel) >= 100 ? (travel > 0 ? 100 : -100) : 0
    }

    /// Keeps native flick targets and accepts slow drags of at least 100 points.
    static func destination(
        original: CGFloat,
        native: CGFloat,
        travel: CGFloat,
        pageWidth: CGFloat,
        contentWidth: CGFloat,
        interruptedOrigin: CGFloat? = nil,
        velocity: CGFloat = 0
    ) -> CGFloat {

        guard pageWidth > 0 else { return original }
        let start = (original / pageWidth).rounded() * pageWidth
        // A swipe interrupted a jump. Carry the flick direction to the requested
        // date without treating a stationary snap to the nearest page as a flick.
        let destination: CGFloat
        if let origin = interruptedOrigin {
            let flick = (native - origin) * velocity > 0 && abs(native - origin) > 0.5
            let direction = flick ? velocity : thresholdTravel(travel)
            destination = start + (direction == 0 ? 0 : direction > 0 ? pageWidth : -pageWidth)
        } else if abs(native - start) <= 0.5, abs(travel) >= 100 {
            destination = start + (travel > 0 ? pageWidth : -pageWidth)
        } else {
            destination = native
        }
        let lower = max(start - pageWidth, 0)
        let upper = min(start + pageWidth, max(contentWidth - pageWidth, 0))
        return min(max(destination, lower), upper)
    }

}
