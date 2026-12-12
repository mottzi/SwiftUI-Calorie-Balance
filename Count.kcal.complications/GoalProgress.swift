import Foundation

/// Recorded amount and progress toward a positive daily goal.
struct ComplicationGoalProgress: Equatable {

    let amount: Int
    let goal: Int

    var fraction: Double {
        guard goal > 0 else { return 0 }
        return min(max(Double(amount) / Double(goal), 0), 1)
    }

    /// Keep rounding from showing 100% before the goal is reached.
    var fractionForWholePercent: Double {
        isComplete ? 1 : min(fraction, 0.99)
    }

    /// Compact notation can round an unfinished count up to the goal.
    func circularStepCount(locale: Locale = .autoupdatingCurrent) -> String {
        amount.formatted(.number.grouping(.never).locale(locale))
    }

    var remaining: Int? {
        goal > 0 ? max(goal - amount, 0) : nil
    }

    var isComplete: Bool { goal > 0 && amount >= goal }

}

/// Food allowance after the weight goal adjusts the midnight energy estimate.
struct ComplicationCalorieBudget: Equatable {

    let allowance: Int
    let consumed: Int

    init(burned: Int, consumed: Int, balanceGoal: Int, isLoss: Bool) {
        allowance = burned > 0 ? max(burned + (isLoss ? -balanceGoal : balanceGoal), 0) : 0
        self.consumed = max(consumed, 0)
    }

    var remaining: Int? { allowance > 0 ? allowance - consumed : nil }

    /// The sign distinguishes overspending even on a monochrome watch face.
    func circularRemaining(locale: Locale = .autoupdatingCurrent) -> String {
        guard let remaining else { return "–" }
        let amount = abs(remaining).formatted(.number.grouping(.never).locale(locale))
        return remaining < 0 ? "−\(amount)" : amount
    }

    var progress: ComplicationGoalProgress { ComplicationGoalProgress(amount: consumed, goal: allowance) }

}
