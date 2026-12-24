import SwiftUI

/// Relative update time that refreshes each minute.
struct SharingUpdateLabel: View {
    @Environment(\.locale) private var locale
    @Environment(\.calendar) private var calendar

    let date: Date
    var style: Style = .relative

    var body: some View {
        if case .lastShared(let days) = style {
            Text("Last shared \(Text(verbatim: SharingDateWindow.relativeDay(days, locale: locale)))")
        } else {
            TimelineView(.periodic(from: date, by: 60)) { context in
                let time = Text(verbatim: Self.relativeTime(
                    from: date, to: context.date, locale: locale, calendar: calendar
                ))
                if case .updated = style {
                    Text("Updated \(time)")
                } else {
                    time.accessibilityLabel(Text("Last shared \(time)"))
                }
            }
        }
    }

    /// Wording for a current update, an earlier share, or relative time alone.
    enum Style {
        case updated
        case lastShared(Int)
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

extension SharingCoordinator.CardStatus {
    func headline(for scopes: Set<SharingScope>) -> LocalizedStringResource {
        switch self {
        case .temporarilyUnavailable: "Temporarily unavailable"
        case .unavailable: "No data available"
        default: SharingConnection.sharingStatus(for: scopes)
        }
    }

    var caption: LocalizedStringResource? {
        switch self {
        case .settingUp: "Setting up sharing"
        default: nil
        }
    }
}
