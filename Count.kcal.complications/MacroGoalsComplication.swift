import AppIntents
import SwiftUI
import WidgetKit

extension MacroNutrient: AppEnum {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Nutrient"
    static let caseDisplayRepresentations: [MacroNutrient: DisplayRepresentation] = [
        .protein: "Protein",
        .carbs: "Carbs",
        .fats: "Fats"
    ]
}

/// Each circular slot has its own selection. Existing slots default to protein.
struct MacroGoalIntent: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "Macro goals"

    @Parameter(title: "Nutrient", default: .protein)
    var nutrient: MacroNutrient

    static var parameterSummary: some ParameterSummary {
        When(widgetFamily: .equalTo, .accessoryCircular) {
            Summary { \.$nutrient }
        } otherwise: {
            Summary { }
        }
    }

    init() {}

    init(nutrient: MacroNutrient) {
        self.nutrient = nutrient
    }
}

struct MacroGoalProvider: AppIntentTimelineProvider {
    struct Entry: TimelineEntry {
        let goals: GoalComplicationEntry
        let nutrient: MacroNutrient
        var date: Date { goals.date }
    }

    func recommendations() -> [AppIntentRecommendation<MacroGoalIntent>] {
        // Earlier watchOS versions only support preconfigured choices.
        if #available(watchOS 26, *) { return [] }
        return [.protein, .carbs, .fats].map { (nutrient: MacroNutrient) in
            AppIntentRecommendation(intent: MacroGoalIntent(nutrient: nutrient), description: nutrient.title)
        }
    }

    func placeholder(in context: Context) -> Entry {
        Entry(goals: .preview, nutrient: .protein)
    }

    func snapshot(for configuration: MacroGoalIntent, in context: Context) async -> Entry {
        let goals = context.isPreview ? GoalComplicationEntry.preview : await GoalComplicationEntry.current()
        return Entry(goals: goals, nutrient: configuration.nutrient)
    }

    func timeline(for configuration: MacroGoalIntent, in context: Context) async -> Timeline<Entry> {
        let goals = await GoalComplicationEntry.current()
        let entry = Entry(goals: goals, nutrient: configuration.nutrient)
        return Timeline(entries: [entry], policy: goals.reloadPolicy)
    }
}

/// The rectangular slot always shows all three goals.
struct MacroGoalsComplication: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: "Goals.macros", intent: MacroGoalIntent.self, provider: MacroGoalProvider()) { entry in
            MacroGoalsComplicationView(entry: entry.goals, nutrient: entry.nutrient)
                .containerBackground(.clear, for: .widget)
                .accessibilityHint(entry.goals.isSampleData ? Text("Sample Data") : Text(""))
                .healthSnapshotAvailability(isUnavailable: entry.goals.data.isUnavailable)
        }
        .configurationDisplayName("Macro goals")
        .description("Choose a nutrient for a round slot. Rectangular slots show all three goals.")
        .supportedFamilies([.accessoryRectangular, .accessoryCircular])
        .contentMarginsDisabled()
    }
}

@MainActor
private extension MacroNutrient {
    var dialColor: Color {
        switch self {
        case .protein: Settings.shared.consumedColor.brighten(0.2)
        case .carbs: .cyan
        case .fats: Settings.shared.burnedColor.brighten(0.3)
        }
    }
}

struct MacroGoalsComplicationView: View {
    @Environment(\.widgetFamily) private var family

    let entry: GoalComplicationEntry
    let nutrient: MacroNutrient

    var body: some View {
        if family == .accessoryCircular {
            let progress = entry.progress(for: nutrient)
            CircularGoalDial(
                fraction: progress.fraction,
                color: nutrient.dialColor,
                value: progress.amount.formatted(.number.grouping(.never))
            ) { scale in
                Text(nutrient.shortTitle)
                    .font(.system(size: 11 * scale, weight: .bold, design: .rounded))
                    .foregroundStyle(nutrient.dialColor)
                    .widgetAccentable()
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text("\(Text(nutrient.title)), \(progress.amount) grams, goal \(progress.goal) grams"))
        } else {
            HStack(alignment: .top, spacing: 3) {
                ForEach([MacroNutrient.protein, .carbs, .fats]) { macro in
                    MacroGoalDial(
                        title: macro.title,
                        compactTitle: macro == .carbs ? "watch.complication.carbs.short" : nil,
                        progress: entry.progress(for: macro),
                        color: macro.dialColor
                    )
                }
            }
            .padding(.horizontal, 4)
            .padding(.vertical, 5)
        }
    }
}


private struct MacroGoalDial: View {

    let title: LocalizedStringKey
    var compactTitle: LocalizedStringKey? = nil
    let progress: ComplicationGoalProgress
    let color: Color

    var body: some View {
        VStack(spacing: 3) {
            Text(compactTitle ?? title)
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(color)
                .widgetAccentable()
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            ZStack {
                ComplicationProgressRing(fraction: progress.fraction, color: color, lineWidth: 3.5)
                Text(progress.amount.formatted())
                    .font(.system(size: 18, weight: .semibold, design: .rounded))
                    .minimumScaleFactor(0.45)
                    .lineLimit(1)
                    .padding(.horizontal, 6.5)
            }
            .aspectRatio(1, contentMode: .fit)
            Group {
                if progress.goal > 0 {
                    Text("of \(progress.goal) g")
                } else {
                    Text("No goal")
                }
            }
                .font(.system(size: 9, weight: .medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("\(Text(title)), \(progress.amount) grams, goal \(progress.goal) grams"))
    }

}

#Preview(as: .accessoryRectangular) { MacroGoalsComplication() } timeline: {
    MacroGoalProvider.Entry(goals: .preview, nutrient: .protein)
}

#Preview(as: .accessoryCircular) { MacroGoalsComplication() } timeline: {
    MacroGoalProvider.Entry(goals: .preview, nutrient: .protein)
    MacroGoalProvider.Entry(goals: .preview, nutrient: .carbs)
    MacroGoalProvider.Entry(goals: .preview, nutrient: .fats)
}
