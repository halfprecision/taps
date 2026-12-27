import TapsCore
import SwiftUI

struct TaskDetailView: View {
    let item: WorkItem
    let maxColumnWidth: CGFloat
    let onClose: () -> Void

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
                if !item.note.isEmpty {
                    Text(item.note)
                        .font(TypeToken.secondary.font)
                        .foregroundStyle(Palette.textHint.color)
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
}
