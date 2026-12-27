import SwiftUI
import TapsCore

struct ApprovalCard: View {
    let approval: Approval
    let session: SessionModel
    let position: String?

    init(approval: Approval, session: SessionModel, position: String? = nil) {
        self.approval = approval
        self.session = session
        self.position = position
    }

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var approvals: ApprovalsModel {
        session.approvals
    }

    private var working: Bool {
        approvals.isWorking(approval)
    }

    var body: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 10) {
                    bodyButton
                    capsuleButton
                }
            } else {
                HStack(alignment: .center, spacing: 12) {
                    bodyButton
                    capsuleButton
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, minHeight: Metrics.decisionHeight, alignment: .leading)
        .background(
            Palette.surfaceRaised.color,
            in: RoundedRectangle(cornerRadius: Metrics.decisionRadius, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: Metrics.decisionRadius, style: .continuous)
                .strokeBorder(Palette.selection.color, lineWidth: 1)
        }
        .accessibilityElement(children: .contain)
    }

    private var bodyButton: some View {
        Button {
            approvals.open(approval)
        } label: {
            HStack(alignment: .center, spacing: 12) {
                ApprovalIconTile(approval: approval)
                texts
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(bodyAccessibilityLabel)
    }

    private var texts: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(approval.title)
                .font(TypeToken.body.font.weight(.semibold))
                .foregroundStyle(Palette.textPrimary.color)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
            if let problem = approvals.problem(for: approval) {
                Text(problem)
                    .font(TypeToken.secondary.font)
                    .foregroundStyle(Palette.attention.color)
                    .lineLimit(1)
            } else if !approval.detail.isEmpty {
                Text(approval.detail)
                    .font(TypeToken.secondary.font)
                    .foregroundStyle(Palette.textSecondary.color)
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var capsuleButton: some View {
        Button {
            if approval.allowsOneTap {
                Task {
                    await approvals.answer(approval, with: .approve(optionId: nil))
                }
            } else {
                approvals.open(approval)
            }
        } label: {
            HStack(spacing: 6) {
                if working {
                    ProgressView()
                        .controlSize(.small)
                        .tint(
                            approval.allowsOneTap
                                ? Palette.userBubbleText.color
                                : Palette.textPrimary.color
                        )
                }
                Text(approval.compactLabel)
                    .font(TypeToken.secondary.font.weight(.semibold))
                    .lineLimit(1)
                    .fixedSize()
                    .foregroundStyle(
                        approval.allowsOneTap
                            ? Palette.userBubbleText.color
                            : Palette.textPrimary.color
                    )
            }
            .padding(.horizontal, 14)
            .frame(minHeight: Metrics.decisionButtonHeight)
            .background(
                (approval.allowsOneTap ? Palette.action : Palette.selection).color,
                in: Capsule()
            )
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(working)
        .accessibilityLabel(approval.compactLabel)
    }

    private var bodyAccessibilityLabel: String {
        var parts: [String] = [approval.title]
        if let problem = approvals.problem(for: approval) {
            parts.append(problem)
        } else if !approval.detail.isEmpty {
            parts.append(approval.detail)
        }
        if let position {
            parts.append(position)
        }
        return parts.joined(separator: ", ")
    }
}
