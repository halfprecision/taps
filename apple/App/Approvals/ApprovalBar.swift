import SwiftUI
import TapsCore

@MainActor
func approvalBarItems(session: SessionModel, openTaskId: String?) -> [Approval] {
    if let openTaskId {
        return session.approvals.pending(taskId: openTaskId)
    }
    return session.approvals.pending
}

struct ApprovalBar: View {
    let approvals: [Approval]
    let session: SessionModel

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var sorted: [Approval] {
        approvals.sorted { first, second in
            if first.createdAt != second.createdAt {
                return first.createdAt < second.createdAt
            }
            return first.id < second.id
        }
    }

    var body: some View {
        let items = sorted
        ZStack(alignment: .top) {
            if let top = items.first {
                if items.count > 1 {
                    RoundedRectangle(cornerRadius: Metrics.decisionRadius, style: .continuous)
                        .fill(Palette.surfaceRaised.color)
                        .overlay {
                            RoundedRectangle(cornerRadius: Metrics.decisionRadius, style: .continuous)
                                .strokeBorder(Palette.selection.color, lineWidth: 1)
                        }
                        .frame(height: 64)
                        .padding(.horizontal, 10)
                        .accessibilityHidden(true)
                }
                ApprovalCard(
                    approval: top,
                    session: session,
                    position: items.count > 1 ? "1 of \(items.count)" : nil
                )
                .id(top.id)
                .padding(.top, items.count > 1 ? 8 : 0)
                .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity)
        .animation(Motion.sheet.animation(reduceMotion: reduceMotion), value: items.map(\.id))
        .accessibilityElement(children: .contain)
    }
}
