import SwiftUI
import TapsCore

struct PageDiffView: View {
    let chunks: [PageDiff.Chunk]
    let isMarkdown: Bool
    var returnsLabel = "Comes back"
    var goesLabel = "Goes away"

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(chunks) { chunk in
                chunkView(chunk)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func chunkView(_ chunk: PageDiff.Chunk) -> some View {
        switch chunk.kind {
        case .same:
            content(text: chunk.text)
        case .returns:
            content(text: chunk.text)
                .padding(.vertical, 6)
                .padding(.leading, 13)
                .padding(.trailing, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Palette.surfaceRaised.color)
                .overlay(alignment: .leading) {
                    Rectangle()
                        .fill(Palette.primaryFill.color)
                        .frame(width: 3)
                }
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(returnsLabel): \(chunk.text)")
        case .goes:
            Text(verbatim: chunk.text)
                .font(TypeToken.body.font)
                .foregroundStyle(Palette.textSecondary.color)
                .strikethrough(true, color: Palette.textSecondary.color)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityLabel("\(goesLabel): \(chunk.text)")
        }
    }

    @ViewBuilder
    private func content(text: String) -> some View {
        if isMarkdown {
            AnswerView(text: text)
        } else {
            Text(verbatim: text)
                .font(TypeToken.body.font)
                .foregroundStyle(Palette.textPrimary.color)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
