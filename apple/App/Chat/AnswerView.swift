import TapsCore
import SwiftUI

struct AnswerView: View {
    let text: String

    @ScaledMetric(relativeTo: .body) private var bodySize: CGFloat = 17

    private var answerLineSpacing: CGFloat {
        bodySize * (Metrics.longAnswerLineHeight - 1.2)
    }

    var body: some View {
        let blocks = AnswerContent.blocks(from: text)
        VStack(alignment: .leading, spacing: 12) {
            ForEach(blocks.indices, id: \.self) { index in
                blockView(blocks[index])
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func blockView(_ block: AnswerBlock) -> some View {
        switch block {
        case .heading(let heading):
            Text(AnswerContent.inline(heading))
                .font(TypeToken.sectionTitle.font)
                .foregroundStyle(Palette.textPrimary.color)
                .textSelection(.enabled)
                .accessibilityAddTraits(.isHeader)
        case .paragraph(let paragraph):
            Text(AnswerContent.inline(paragraph))
                .font(TypeToken.body.font)
                .foregroundStyle(Palette.textPrimary.color)
                .lineSpacing(answerLineSpacing)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        case .bullets(let items):
            VStack(alignment: .leading, spacing: 6) {
                ForEach(items.indices, id: \.self) { index in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("•")
                            .font(TypeToken.body.font)
                            .foregroundStyle(Palette.textSecondary.color)
                        Text(AnswerContent.inline(items[index]))
                            .font(TypeToken.body.font)
                            .foregroundStyle(Palette.textPrimary.color)
                            .lineSpacing(answerLineSpacing)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        case .numbered(let items):
            VStack(alignment: .leading, spacing: 6) {
                ForEach(items.indices, id: \.self) { index in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("\(items[index].number).")
                            .font(TypeToken.body.font)
                            .foregroundStyle(Palette.textSecondary.color)
                        Text(AnswerContent.inline(items[index].text))
                            .font(TypeToken.body.font)
                            .foregroundStyle(Palette.textPrimary.color)
                            .lineSpacing(answerLineSpacing)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        case .code(let code):
            ScrollView(.horizontal, showsIndicators: false) {
                Text(code)
                    .font(TypeToken.code.font)
                    .foregroundStyle(Palette.textPrimary.color)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: true, vertical: true)
                    .padding(12)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                Palette.surface.color,
                in: RoundedRectangle(cornerRadius: 14, style: .continuous)
            )
        }
    }
}
