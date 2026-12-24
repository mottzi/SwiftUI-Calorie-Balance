import SwiftUI

struct CalendarToolbarButton: View {

    @Binding var showCalendar: Bool

    let controlsDisabled: Bool
    let toggleCalendar: () -> Void

    var body: some View {
        Button(action: toggleCalendar) {
            Label("Calendar", image: showCalendar ? .customCalendarSlashFill : .customCalendarFill)
                .symbolRenderingMode(.monochrome)
                .foregroundStyle(Color("TextColor"))
                .fontWeight(.medium)
        }
        .disabled(controlsDisabled)
        .labelStyle(.iconOnly)
        .accessibilityAddTraits(showCalendar ? .isSelected : [])
    }

}
