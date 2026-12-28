import SwiftUI
import TapsCore

struct ReadingText: View {
    let text: String
    var isPlainText = false

    @Environment(\.style) private var style

    var body: some View {
        Group {
            if isPlainText {
                literalText
            } else {
                blockContent
            }
        }
        .frame(maxWidth: GeometryTokens.readingMaxWidth, alignment: .leading)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var literalText: some View {
        Text(verbatim: text)
            .font(TypeStyle.reading)
            .foregroundStyle(style.ink.color)
            .readingLeading()
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var blockContent: some View {
        let blocks = AnswerContent.blocks(from: text)
        return VStack(alignment: .leading, spacing: Spacing.sm) {
            ForEach(blocks.indices, id: \.self) { index in
                blockView(blocks[index])
            }
        }
    }

    @ViewBuilder
    private func blockView(_ block: AnswerBlock) -> some View {
        switch block {
        case .heading(let heading):
            inlineText(heading)
                .font(TypeStyle.title)
                .foregroundStyle(style.ink.color)
                .tint(style.link.color)
                .textSelection(.enabled)
                .accessibilityAddTraits(.isHeader)
        case .paragraph(let paragraph):
            inlineText(paragraph)
                .font(TypeStyle.reading)
                .foregroundStyle(style.ink.color)
                .tint(style.link.color)
                .readingLeading()
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        case .bullets(let items):
            VStack(alignment: .leading, spacing: Spacing.xs) {
                ForEach(items.indices, id: \.self) { index in
                    listRow(marker: "•", content: items[index])
                }
            }
        case .numbered(let items):
            VStack(alignment: .leading, spacing: Spacing.xs) {
                ForEach(items.indices, id: \.self) { index in
                    listRow(
                        marker: "\(items[index].number).",
                        content: items[index].text
                    )
                }
            }
        case .code(let code):
            codeBlock(code)
        }
    }

    private func inlineText(_ text: String) -> Text {
        Text(AnswerContent.inline(text))
    }

    private func listRow(marker: String, content: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Spacing.xs) {
            Text(verbatim: marker)
                .font(TypeStyle.reading)
                .foregroundStyle(style.quiet.color)
            inlineText(content)
                .font(TypeStyle.reading)
                .foregroundStyle(style.ink.color)
                .tint(style.link.color)
                .readingLeading()
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func codeBlock(_ code: String) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            Text(verbatim: code)
                .font(TypeStyle.code)
                .foregroundStyle(style.ink.color)
                .textSelection(.enabled)
                .fixedSize(horizontal: true, vertical: true)
                .padding(Spacing.sm)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            style.plane.color,
            in: TokenShape(spec: ContinuousShapeSpec(radius: Radius.row))
        )
    }
}
