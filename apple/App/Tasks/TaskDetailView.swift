import TapsCore
import SwiftUI

struct TaskDetailView: View {
    let item: WorkItem
    let approval: Approval?
    let maxColumnWidth: CGFloat
    let onClose: () -> Void

    init(
        item: WorkItem,
        approval: Approval? = nil,
        maxColumnWidth: CGFloat,
        onClose: @escaping () -> Void
    ) {
        self.item = item
        self.approval = approval
        self.maxColumnWidth = maxColumnWidth
        self.onClose = onClose
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    RoundButton(
                        systemName: "chevron.left",
                        label: "Back",
                        size: Metrics.roundButton,
                        hitSize: Metrics.roundButton,
                        fill: Palette.surface.color,
                        action: onClose
                    )
                    Spacer(minLength: 0)
                }
                Text(item.title)
                    .font(TypeToken.pageTitle.font)
                    .foregroundStyle(Palette.textPrimary.color)
                    .accessibilityAddTraits(.isHeader)
                if !item.detail.isEmpty {
                    Text(item.detail)
                        .font(TypeToken.body.font)
                        .foregroundStyle(Palette.textSecondary.color)
                }
                if !item.note.isEmpty, !(item.needsAnswer && approval != nil) {
                    Text(item.note)
                        .font(TypeToken.secondary.font)
                        .foregroundStyle(item.needsAnswer ? Palette.attention.color : Palette.textHint.color)
                }
                if item.needsAnswer, let approval {
                    Text("Waiting for your answer since \(Self.timeText(approval.createdAt))")
                        .font(TypeToken.secondary.font)
                        .foregroundStyle(Palette.attention.color)
                    Text(
                        "Without an answer the task stops \(Self.dayText(approval.expiresAt)) at \(Self.timeText(approval.expiresAt)). Nothing is changed."
                    )
                    .font(TypeToken.secondary.font)
                    .foregroundStyle(Palette.textSecondary.color)
                }
                if !item.steps.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Steps")
                            .font(TypeToken.sectionTitle.font)
                            .foregroundStyle(Palette.textPrimary.color)
                            .accessibilityAddTraits(.isHeader)
                        ForEach(item.steps.indices, id: \.self) { index in
                            let step = item.steps[index]
                            VStack(alignment: .leading, spacing: 2) {
                                Text(step.title)
                                    .font(TypeToken.body.font)
                                    .foregroundStyle(Palette.textPrimary.color)
                                if !step.note.isEmpty {
                                    Text(step.note)
                                        .font(TypeToken.secondary.font)
                                        .foregroundStyle(Palette.textSecondary.color)
                                }
                            }
                            .padding(12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(
                                Palette.surface.color,
                                in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                            )
                        }
                    }
                }
            }
            .frame(maxWidth: maxColumnWidth, alignment: .leading)
            .padding(.horizontal, Metrics.textMargin)
            .padding(.vertical, 16)
            .frame(maxWidth: .infinity)
        }
        .dismissesKeyboard()
    }

    private static func timeText(_ date: Date) -> String {
        date.formatted(date: .omitted, time: .shortened)
    }

    private static func dayText(_ date: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(date) {
            return "today"
        }
        if calendar.isDateInTomorrow(date) {
            return "tomorrow"
        }
        return date.formatted(date: .abbreviated, time: .omitted)
    }
}
