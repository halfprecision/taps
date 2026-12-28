import SwiftUI

enum StateNoteKind: Equatable, Sendable {
    case empty(title: String, message: String)
    case error(message: String)
    case inline(message: String, lastChecked: String?)
    case offline
}

extension View {
    /// Keeps a one-line note at the top and the field below it at the bottom.
    func fillsPage() -> some View {
        frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}

struct StateNote: View {
    let kind: StateNoteKind
    var retry: (() -> Void)? = nil

    @Environment(\.style) private var style
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        switch kind {
        case .empty(let title, let message):
            VStack(spacing: Spacing.xs) {
                Text(title)
                    .font(TypeStyle.heading)
                    .foregroundStyle(style.ink.color)
                    .multilineTextAlignment(.center)
                Text(message)
                    .font(TypeStyle.second)
                    .foregroundStyle(style.quiet.color)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: GeometryTokens.readingMaxWidth)
            .padding(.horizontal, GeometryTokens.textEdge)
            .padding(.top, 80)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .accessibilityElement(children: .combine)
        case .error(let message):
            VStack(spacing: Spacing.sm) {
                Text(message)
                    .font(TypeStyle.body)
                    .foregroundStyle(style.ink.color)
                    .multilineTextAlignment(.center)
                    .accessibilityLabel("Error: \(message)")
                if let retry {
                    TextAction(title: "Try again", action: retry)
                }
            }
            .frame(maxWidth: GeometryTokens.readingMaxWidth)
            .padding(.horizontal, GeometryTokens.textEdge)
            .padding(.top, 80)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        case .inline(let message, let lastChecked):
            Group {
                if dynamicTypeSize.isAccessibilitySize {
                    VStack(alignment: .leading, spacing: Spacing.xs) {
                        inlineText(message: message, lastChecked: lastChecked)
                        if let retry {
                            TextAction(title: "Try again", action: retry)
                        }
                    }
                } else {
                    HStack(spacing: Spacing.sm) {
                        inlineText(message: message, lastChecked: lastChecked)
                        Spacer(minLength: Spacing.sm)
                        if let retry {
                            TextAction(title: "Try again", action: retry)
                        }
                    }
                }
            }
            .padding(.horizontal, GeometryTokens.textEdge)
            .padding(.vertical, Spacing.xs)
        case .offline:
            Group {
                if dynamicTypeSize.isAccessibilitySize {
                    VStack(alignment: .leading, spacing: Spacing.xs) {
                        offlineText
                        if let retry {
                            TextAction(title: "Try again", action: retry)
                        }
                    }
                } else {
                    HStack(spacing: Spacing.sm) {
                        offlineText
                        Spacer(minLength: Spacing.sm)
                        if let retry {
                            TextAction(title: "Try again", action: retry)
                        }
                    }
                }
            }
            .padding(.horizontal, GeometryTokens.textEdge)
            .padding(.vertical, Spacing.xs)
        }
    }

    private func inlineText(message: String, lastChecked: String?) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(message)
                .font(TypeStyle.second)
                .foregroundStyle(style.quiet.color)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityLabel("Error: \(message)")
            if let lastChecked, !lastChecked.isEmpty {
                Text("Last checked \(lastChecked).")
                    .font(TypeStyle.meta)
                    .foregroundStyle(style.quiet.color)
            }
        }
    }

    private var offlineText: some View {
        Text("Can't reach your server.")
            .font(TypeStyle.second)
            .foregroundStyle(style.quiet.color)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityLabel("Error: Can't reach your server.")
    }
}
