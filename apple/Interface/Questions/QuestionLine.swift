import SwiftUI
import TapsCore

struct QuestionLine: View {
    let workspace: Workspace
    let chatId: String?

    @Environment(\.style) private var style
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var questions: [Approval] {
        guard let chatId else {
            return []
        }
        return QuestionAttention.forChat(
            workspace.activity.pendingApprovals,
            chatId: chatId
        )
    }

    var body: some View {
        let items = questions
        if !items.isEmpty {
            Button {
                open(items)
            } label: {
                HStack(alignment: .center, spacing: GeometryTokens.iconToText) {
                    Icon(
                        symbol: .needsYou,
                        size: GeometryTokens.iconSize,
                        scalesWithText: false
                    )
                    .foregroundStyle(style.waiting.color)
                    VStack(alignment: .leading, spacing: GeometryTokens.titleToSecond) {
                        Text(QuestionAttention.lineTitle(items))
                            .font(TypeStyle.title)
                            .foregroundStyle(style.ink.color)
                            .multilineTextAlignment(.leading)
                        if let second = QuestionAttention.lineSubtitle(items) {
                            Text(second)
                                .font(TypeStyle.second)
                                .foregroundStyle(style.quiet.color)
                                .multilineTextAlignment(.leading)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    Spacer(minLength: Spacing.xs)
                    Text("Review")
                        .font(TypeStyle.title)
                        .foregroundStyle(style.link.color)
                        .lineLimit(1)
                }
                .padding(.horizontal, Spacing.md)
                .padding(.vertical, Spacing.sm)
                .frame(maxWidth: .infinity, minHeight: GeometryTokens.rowOneLine, alignment: .leading)
                .background(
                    style.field.color,
                    in: TokenShape(spec: .card())
                )
                .overlay {
                    if style.increasedContrast {
                        TokenShape(spec: .card())
                            .stroke(style.line.color, lineWidth: style.hairlineWidth)
                    }
                }
                .contentShape(TokenShape(spec: .card()))
            }
            .buttonStyle(PressButtonStyle(style: style, reduceMotion: reduceMotion, ringShape: .card))
            .accessibilityElement(children: .combine)
            .accessibilityLabel(accessibilityLabel(for: items))
        }
    }

    private func open(_ items: [Approval]) {
        if items.count == 1, let first = items.first {
            workspace.router.presentSheet(.question(approvalId: first.id))
        } else {
            workspace.router.presentSheet(.question(approvalId: nil))
        }
    }

    private func accessibilityLabel(for items: [Approval]) -> String {
        let title = QuestionAttention.lineTitle(items)
        if let second = QuestionAttention.lineSubtitle(items) {
            return "\(title), \(second), Review"
        }
        return "\(title), Review"
    }
}
