import SwiftUI

/// Styled card with an optional title and secondary title.
struct Card<Content: View>: View {

    @EnvironmentObject private var settings: Settings

    private let title: LocalizedStringKey?
    private let secondaryTitle: String?
    private let innerPadding: CGFloat
    private let level: CardLevel
    private let content: Content

    init(
        _ title: LocalizedStringKey? = nil,
        level: CardLevel = .primary,
        secondaryTitle: String? = nil,
        innerPadding: CGFloat = 16,
        @ViewBuilder content: () -> Content
    ) {
        self.title = title
        self.secondaryTitle = secondaryTitle
        self.level = level
        self.innerPadding = innerPadding
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let title {
                CardHeader(title: title, secondaryTitle: secondaryTitle)
            }

            content
                .frame(maxWidth: .infinity)
                .padding(innerPadding)
                .background(level == .clear ? .clear : settings.CardBackground)
                .clipShape(.rect(cornerRadius: CardMetrics.cornerRadius))
        }
        .padding(.horizontal, CardMetrics.horizontalInset)
    }

}

/// Adapts the card's heading without observing content or settings changes.
struct CardHeader: View {

    @Environment(\.dynamicTypeSize) private var dynamicType
    @Environment(\.dashboardContentWidth) private var dashboardWidth

    let title: LocalizedStringKey
    let secondaryTitle: String?
    var inlineSecondaryTitle = false

    var body: some View {
        let isRoomy = dashboardWidth >= 500
        let layout = dynamicType.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2))
            : AnyLayout(HStackLayout(spacing: inlineSecondaryTitle ? 8 : 0))
        layout {
            Text(title)
                .font(isRoomy ? .headline.weight(.semibold) : .subheadline.weight(.medium))
                .foregroundStyle(Color("TextColor"))
                .accessibilityAddTraits(isRoomy ? .isHeader : [])

            if let secondaryTitle {
                if !dynamicType.isAccessibilitySize && !inlineSecondaryTitle { Spacer() }
                Text(secondaryTitle.isEmpty ? " " : secondaryTitle)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(Color("SecondaryTextColor"))
                    .transaction { $0.animation = nil }
                    .accessibilityHidden(secondaryTitle.isEmpty)
            }
        }
        .fontDesign(.rounded)
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.leading, 4)
        .padding(.trailing, 8)
    }

}

enum CardLevel {

    case clear
    case primary

}

enum CardMetrics {
    static let cornerRadius: CGFloat = 10
    static let horizontalInset: CGFloat = 16
}

#Preview { PreviewPager }
