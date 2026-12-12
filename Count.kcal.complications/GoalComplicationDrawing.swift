import SwiftUI
import WidgetKit

/// Open progress ring with a separate track for tinted watch faces.
struct ComplicationProgressRing: View {

    let fraction: Double
    let color: Color
    var lineWidth: CGFloat = 4

    var body: some View {
        ZStack {
            Circle()
                .trim(from: 0, to: 0.78)
                .stroke(.primary.opacity(0.18), style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
            Circle()
                .trim(from: 0, to: min(max(fraction, 0), 1) * 0.78)
                .stroke(color, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .widgetAccentable()
        }
        .rotationEffect(.degrees(129.6))
        .padding(lineWidth / 2)
        .accessibilityHidden(true)
    }

}

/// Fits the labels inside the stroke of a circular watch face slot.
struct CircularGoalDial<Header: View>: View {

    let fraction: Double
    let color: Color
    let value: String?
    var caption: LocalizedStringKey? = nil
    @ViewBuilder var header: (CGFloat) -> Header

    var body: some View {
        let ring = ComplicationProgressRing(fraction: fraction, color: color)
        ring.overlay {
            GeometryReader { geometry in
                let diameter = min(geometry.size.width, geometry.size.height)
                // A 44 pt slot leaves 36 pt inside the ring. Size text at its
                // final resolution so it stays sharp on larger and smaller faces.
                let scale = max(0, diameter - 2 * ring.lineWidth) / 36
                ZStack {
                    header(scale)
                        .frame(width: 23 * scale)
                        .offset(y: (caption == nil ? -7 : -9.5) * scale)
                    if let value {
                        Text(value)
                            .font(.system(size: 16 * scale, weight: .semibold, design: .rounded))
                            // Leave room for six-digit step counts without shrinking the labels.
                            .minimumScaleFactor(0.4)
                            .frame(width: (caption == nil ? 27 : 30) * scale)
                            .offset(y: (caption == nil ? 6 : 2.5) * scale)
                    }
                    if let caption {
                        // Without a reading the message can use the center of the dial.
                        Text(caption)
                            .font(.system(size: 7.5 * scale, weight: .medium))
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .lineLimit(value == nil ? 2 : 1)
                            .frame(width: (value == nil ? 27 : 19) * scale)
                            .offset(y: (value == nil ? 5 : 16) * scale)
                    }
                }
                .minimumScaleFactor(0.55)
                .lineLimit(1)
                .position(x: geometry.size.width / 2, y: geometry.size.height / 2)
            }
        }
    }

}

/// Twenty equal segments measure progress toward one daily allowance.
struct ComplicationSegmentedMeter: View {

    let fraction: Double
    let color: Color

    var body: some View {
        HStack(spacing: 2) {
            ForEach(0..<20) { segment in
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(.primary.opacity(0.18))
                    .overlay(alignment: .leading) {
                        GeometryReader { geometry in
                            RoundedRectangle(cornerRadius: 1.5)
                                .fill(color)
                                .frame(width: geometry.size.width * min(max(fraction * 20 - Double(segment), 0), 1))
                                .widgetAccentable()
                        }
                    }
            }
        }
        .frame(height: 9)
        .accessibilityHidden(true)
    }

}
