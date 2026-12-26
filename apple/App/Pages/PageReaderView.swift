import Foundation
import TapsCore
import SwiftUI

struct PageReaderView: View {
    let page: PageDocument
    let maxColumnWidth: CGFloat
    let onClose: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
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
                Text(page.title)
                    .font(TypeToken.pageTitle.font)
                    .foregroundStyle(Palette.textPrimary.color)
                    .accessibilityAddTraits(.isHeader)
                Text("Edited \(page.edited.formatted(date: .abbreviated, time: .omitted))")
                    .font(TypeToken.secondary.font)
                    .foregroundStyle(Palette.textSecondary.color)
                AnswerView(text: page.body)
            }
            .frame(maxWidth: maxColumnWidth, alignment: .leading)
            .padding(.horizontal, Metrics.textMargin)
            .padding(.vertical, 16)
            .frame(maxWidth: .infinity)
        }
    }
}
