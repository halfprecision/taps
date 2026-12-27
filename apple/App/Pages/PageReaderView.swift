import Foundation
import TapsCore
import SwiftUI

struct PageReaderView: View {
    let page: PageDocument
    let problem: ConnectionProblem?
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
                if let problem {
                    EmptyNote(title: problem.title, message: problem.advice)
                } else if page.isPlainText {
                    Text(verbatim: page.body)
                        .font(TypeToken.body.font)
                        .foregroundStyle(Palette.textPrimary.color)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    AnswerView(text: page.body)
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
