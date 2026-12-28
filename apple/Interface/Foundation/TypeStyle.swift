import SwiftUI

enum TypeStyle {
    #if os(macOS)
    static let docTitle = Font.system(size: 28, weight: .bold)
    static let heading = Font.system(size: 20, weight: .semibold)
    static let title = Font.system(size: 17, weight: .semibold)
    static let body = Font.system(size: 13, weight: .regular)
    static let reading = Font.system(size: 13, weight: .regular)
    static let second = Font.system(size: 12, weight: .regular)
    static let label = Font.system(size: 12, weight: .semibold)
    static let meta = Font.system(size: 11, weight: .regular)
    static let tab = Font.system(size: 13, weight: .semibold)
    static let code = Font.system(size: 12, weight: .regular, design: .monospaced)
    #else
    static let docTitle = Font.system(.largeTitle, design: .default, weight: .bold)
    static let heading = Font.system(.title3, design: .default, weight: .semibold)
    static let title = Font.system(.body, design: .default, weight: .semibold)
    static let body = Font.system(.body, design: .default, weight: .regular)
    static let reading = Font.system(.body, design: .default, weight: .regular)
    static let second = Font.system(.subheadline, design: .default, weight: .regular)
    static let label = Font.system(.subheadline, design: .default, weight: .semibold)
    static let meta = Font.system(.footnote, design: .default, weight: .regular)
    static let tab = Font.system(size: 13, weight: .semibold)
    static let code = Font.system(.subheadline, design: .monospaced, weight: .regular)
    #endif

    static func fixedDigits(_ font: Font) -> Font {
        font.monospacedDigit()
    }
}

struct ReadingLeadingModifier: ViewModifier {
    @ScaledMetric(relativeTo: .body) private var leading: CGFloat = 3

    func body(content: Content) -> some View {
        content.lineSpacing(leading)
    }
}

extension View {
    /// Text columns stay at most 640 points wide and centred.
    func readingColumn() -> some View {
        frame(maxWidth: GeometryTokens.readingMaxWidth + GeometryTokens.textEdge * 2, alignment: .leading)
            .frame(maxWidth: .infinity)
    }

    func readingLeading() -> some View {
        modifier(ReadingLeadingModifier())
    }
}
