import SwiftUI

/// San Francisco in Dynamic Type sizes, everywhere.
public enum TypeToken: CaseIterable, Sendable {
    case pageTitle
    case sectionTitle
    case body
    case secondary
    case tabLabel
    /// Only for code blocks, commands and paths.
    case code

    public var textStyle: Font.TextStyle {
        switch self {
        case .pageTitle:
            return .largeTitle
        case .sectionTitle:
            return .title3
        case .body:
            return .body
        case .secondary:
            return .subheadline
        case .tabLabel:
            return .footnote
        case .code:
            return .callout
        }
    }

    public var weight: Font.Weight {
        switch self {
        case .pageTitle:
            return .bold
        case .sectionTitle:
            return .semibold
        case .body:
            return .regular
        case .secondary:
            return .regular
        case .tabLabel:
            return .semibold
        case .code:
            return .regular
        }
    }

    public var design: Font.Design {
        switch self {
        case .code:
            return .monospaced
        default:
            return .default
        }
    }

    public var font: Font {
        .system(textStyle, design: design, weight: weight)
    }
}
