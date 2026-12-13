import Foundation

enum WeightPosition: String, CaseIterable, Identifiable {
    case above, below

    var id: Self { self }

    var title: LocalizedStringResource {
        switch self {
        case .above: "Above daily cards"
        case .below: "Below daily cards"
        }
    }

    var sections: [DashboardSection] {
        switch self {
        case .above: [.weight, .daily]
        case .below: [.daily, .weight]
        }
    }
}

extension Settings {
    var dashboardWeightPosition: WeightPosition {
        get { WeightPosition(rawValue: weightPosition) ?? .below }
        set { weightPosition = newValue.rawValue }
    }
}
