import TapsCore
import SwiftUI

struct DecisionCard: View {
    let decision: PendingDecision
    var actionTitle: String = "Approve"
    var onApprove: (() -> Void)?

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    init(
        decision: PendingDecision,
        actionTitle: String = "Approve",
        onApprove: (() -> Void)? = nil
    ) {
        self.decision = decision
        self.actionTitle = actionTitle
        self.onApprove = onApprove
    }

    var body: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 12) {
                    texts
                    approveButtonIfNeeded
                }
            } else {
                HStack(alignment: .center, spacing: 12) {
                    texts
                    Spacer(minLength: 0)
                    approveButtonIfNeeded
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity, minHeight: Metrics.decisionHeight, alignment: .leading)
        .background(
            Palette.surfaceRaised.color,
            in: RoundedRectangle(cornerRadius: Metrics.decisionRadius, style: .continuous)
        )
    }

    private var texts: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(decision.title)
                .font(TypeToken.body.font)
                .foregroundStyle(Palette.textPrimary.color)
                .accessibilityAddTraits(.isHeader)
            if let secondLine {
                Text(secondLine)
                    .font(TypeToken.secondary.font)
                    .foregroundStyle(Palette.textSecondary.color)
            }
        }
    }

    private var secondLine: String? {
        if onApprove == nil {
            return "This server can't take an answer yet."
        }
        return nil
    }

    @ViewBuilder
    private var approveButtonIfNeeded: some View {
        if let onApprove {
            Button(action: onApprove) {
                Text(actionTitle)
                    .font(TypeToken.secondary.font)
                    .foregroundStyle(Palette.userBubbleText.color)
                    .padding(.horizontal, 16)
                    .frame(minHeight: Metrics.decisionButtonHeight)
                    .background(Palette.action.color, in: Capsule())
            }
            .buttonStyle(.plain)
        }
    }
}
