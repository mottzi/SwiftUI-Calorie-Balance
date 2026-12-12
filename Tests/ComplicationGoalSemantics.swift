import Foundation

@main
struct ComplicationGoalSemantics {

    static func main() {
        let loss = ComplicationCalorieBudget(burned: 2950, consumed: 1810, balanceGoal: 500, isLoss: true)
        precondition(loss.allowance == 2450 && loss.remaining == 640)
        let gain = ComplicationCalorieBudget(burned: 2950, consumed: 1810, balanceGoal: 500, isLoss: false)
        precondition(gain.allowance == 3450 && gain.remaining == 1640)
        let over = ComplicationCalorieBudget(burned: 2200, consumed: 2400, balanceGoal: 500, isLoss: true)
        precondition(over.remaining == -700 && over.progress.fraction == 1)
        let missing = ComplicationCalorieBudget(burned: 0, consumed: 200, balanceGoal: 500, isLoss: false)
        precondition(missing.remaining == nil && missing.progress.fraction == 0)
        let impossible = ComplicationCalorieBudget(burned: 300, consumed: 100, balanceGoal: 500, isLoss: true)
        precondition(impossible.allowance == 0 && impossible.remaining == nil)

        let kilojoules = ComplicationCalorieBudget(burned: 12343, consumed: 7573, balanceGoal: 2092, isLoss: true)
        precondition(kilojoules.remaining == 2678)
        let negative = ComplicationCalorieBudget(burned: 2200, consumed: -1, balanceGoal: 500, isLoss: true)
        precondition(negative.consumed == 0)

        let exact = ComplicationCalorieBudget(burned: 2950, consumed: 2450, balanceGoal: 500, isLoss: true)
        let largeOver = ComplicationCalorieBudget(burned: 12000, consumed: 22000, balanceGoal: 2000, isLoss: true)
        for identifier in ["de_CH", "en_US", "fr_FR", "es_ES", "zh_Hans_CN"] {
            let locale = Locale(identifier: identifier)
            precondition(missing.circularRemaining(locale: locale) == "–")
            precondition(exact.circularRemaining(locale: locale) == "0")
            precondition(kilojoules.circularRemaining(locale: locale) == "2678")
            precondition(over.circularRemaining(locale: locale) == "−700")
            precondition(largeOver.circularRemaining(locale: locale) == "−12000")
        }

        let steps = ComplicationGoalProgress(amount: 7240, goal: 10000)
        precondition(steps.fraction == 0.724 && steps.remaining == 2760 && !steps.isComplete)
        precondition(steps.fractionForWholePercent == steps.fraction)
        let oneLeft = ComplicationGoalProgress(amount: 9999, goal: 10000)
        precondition(oneLeft.fraction == 0.9999 && oneLeft.remaining == 1)
        precondition(oneLeft.fractionForWholePercent == 0.99 && !oneLeft.isComplete)
        let reached = ComplicationGoalProgress(amount: 10000, goal: 10000)
        precondition(reached.fraction == 1 && reached.remaining == 0 && reached.isComplete)
        precondition(reached.fractionForWholePercent == 1)
        for identifier in ["de_CH", "de_DE", "en_US", "fr_FR", "es_ES", "zh_Hans_CN"] {
            let locale = Locale(identifier: identifier)
            for count in [0, 7999, 8000, 9950, 9999, 10000, 10001, 19999, 20000, 100000] {
                let progress = ComplicationGoalProgress(amount: count, goal: 10000)
                precondition(progress.circularStepCount(locale: locale) == String(count))
            }
        }
        let exceeded = ComplicationGoalProgress(amount: 12000, goal: 10000)
        precondition(exceeded.fraction == 1 && exceeded.remaining == 0 && exceeded.isComplete)
        precondition(exceeded.fractionForWholePercent == 1)
        for goal in [0, -1] {
            let unset = ComplicationGoalProgress(amount: 100, goal: goal)
            precondition(unset.fraction == 0 && unset.remaining == nil && !unset.isComplete)
            precondition(unset.fractionForWholePercent == 0)
        }
        let empty = ComplicationGoalProgress(amount: 0, goal: 140)
        precondition(empty.fraction == 0 && empty.remaining == 140)
        let protein = ComplicationGoalProgress(amount: 106, goal: 140)
        precondition(protein.remaining == 34 && abs(protein.fraction - 106.0 / 140) < 0.00001)
        print("Complication goal checks passed")
    }

}
