import SwiftUI

/// Relative update time that refreshes each minute.
struct SharingUpdateLabel: View {
    @Environment(\.locale) private var locale
    @Environment(\.calendar) private var calendar

    let date: Date
    var style: Style = .relative

    var body: some View {
        TimelineView(.periodic(from: date, by: 60)) { context in
            label(
                Text(
                    verbatim: Self.relativeTime(
                        from: date,
                        to: context.date,
                        locale: locale,
                        calendar: calendar
                    )
                )
            )
        }
    }

    /// Wording for a current update, an earlier share, or relative time alone.
    enum Style {
        case updated
        case lastShared
        case relative
    }

}

extension SharingUpdateLabel {

    /// Formats elapsed time in completed minutes from the update.
    static func relativeTime(from date: Date, to now: Date, locale: Locale, calendar: Calendar) -> String {
        let minutes = max(0, floor(now.timeIntervalSince(date) / 60))
        let reference = date.addingTimeInterval(minutes * 60)
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = locale
        formatter.calendar = calendar
        formatter.dateTimeStyle = .named
        formatter.unitsStyle = .full
        return formatter.localizedString(for: date, relativeTo: reference)
    }

}

extension SharingUpdateLabel {

    private func label(_ relativeTime: Text) -> Text {
        switch style {
            case .updated: Text("Updated \(relativeTime)")
            case .lastShared: Text("Last shared \(relativeTime)")
            case .relative: relativeTime.accessibilityLabel(Text("Last shared \(relativeTime)"))
        }
    }

}
