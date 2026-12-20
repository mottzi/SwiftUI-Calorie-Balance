import SwiftUI

/// Reads the selected date independently of the other toolbar controls.
struct SelectedDateToolbarLabel: View {

    let navigation: DayPager
    let controlsDisabled: Bool
    var showsFullDate = false

    var body: some View {
        #if DEBUG
        Button(action: randomizeSelectedDay) {
            dateText
        }
        .buttonStyle(.plain)
        .accessibilityHint("Randomize this day's health data")
        .disabled(controlsDisabled)
        #else
        dateText
        #endif
    }

    private var dateText: some View {
        Group {
            if showsFullDate {
                Text(navigation.selectedDay, format: .dateTime.weekday(.wide).month(.wide).day().year())
                    .font(.title.bold())
                    .multilineTextAlignment(.leading)
                    .accessibilityAddTraits(.isHeader)
            } else {
                Text(navigation.page(for: navigation.selectedDay)?.id.relative ?? "")
                    .fontWeight(.semibold)
                    .lineLimit(1)
                    // Keep the date from compressing to a symbol-sized item.
                    .fixedSize(horizontal: true, vertical: false)
            }
        }
        .fontDesign(.rounded)
        .foregroundStyle(Color("TextColor"))
        .transaction { $0.animation = nil }
    }

    #if DEBUG
    private func randomizeSelectedDay() {
        HealthRepository.shared.replaceDevelopmentMeasurements(
            .example(for: navigation.selectedDay, random: true),
            energyUnit: .kcal
        )
    }
    #endif

}
