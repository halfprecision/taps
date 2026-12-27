import Foundation
import SwiftUI
import TapsCore

struct PageEditorView: View {
    let editor: PageEditor
    let controller: MarkdownEditorController
    let maxColumnWidth: CGFloat

    private var titleBinding: Binding<String> {
        Binding(
            get: { editor.title },
            set: { editor.title = $0 }
        )
    }

    private var contentBinding: Binding<String> {
        Binding(
            get: { editor.content },
            set: { editor.content = $0 }
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            TextField(
                "Title",
                text: titleBinding,
                prompt: Text("Title").foregroundStyle(Palette.textHint.color),
                axis: .vertical
            )
            .font(TypeToken.pageTitle.font)
            .foregroundStyle(Palette.textPrimary.color)
            .tint(Palette.action.color)
            .textFieldStyle(.plain)
            .lineLimit(1...6)
            if editor.canEditContent {
                MarkdownTextView(text: contentBinding, controller: controller)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                plainContent
            }
        }
        .frame(maxWidth: maxColumnWidth, alignment: .leading)
        .frame(maxHeight: .infinity, alignment: .top)
        .padding(.horizontal, Metrics.textMargin)
        .padding(.top, 16)
        .padding(.bottom, 8)
        .frame(maxWidth: .infinity)
    }

    private var plainContent: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text(verbatim: editor.content)
                    .font(TypeToken.body.font)
                    .foregroundStyle(Palette.textPrimary.color)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text("Only the title can be changed here.")
                    .font(TypeToken.secondary.font)
                    .foregroundStyle(Palette.textSecondary.color)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
