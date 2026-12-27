import Foundation
import SwiftUI
import TapsCore

struct MemoryPreviewSheet: View {
    let memory: SearchResult
    let app: AppModel

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(memory.displayTitle)
                .font(TypeToken.sectionTitle.font)
                .foregroundStyle(Palette.textPrimary.color)
                .multilineTextAlignment(.leading)
            if !memory.snippet.isEmpty {
                ScrollView {
                    Text(memory.snippet)
                        .font(TypeToken.body.font)
                        .foregroundStyle(Palette.textPrimary.color)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                }
                .frame(maxHeight: 260)
            }
            Text(memory.updatedAt.formatted(date: .abbreviated, time: .shortened))
                .font(TypeToken.secondary.font)
                .foregroundStyle(Palette.textHint.color)
            Spacer(minLength: 0)
            HStack(spacing: 12) {
                if let chatId = memory.chatId {
                    Button {
                        openRelatedChat(chatId: chatId)
                    } label: {
                        Text("Open related chat")
                            .font(TypeToken.body.font)
                            .foregroundStyle(Palette.action.color)
                            .frame(minHeight: Metrics.roundButton)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                Spacer(minLength: 0)
                Button {
                    dismiss()
                } label: {
                    Text("Close")
                        .font(TypeToken.body.font)
                        .foregroundStyle(Palette.textSecondary.color)
                        .frame(minHeight: Metrics.roundButton)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(20)
        #if os(macOS)
        .frame(minWidth: 360, idealWidth: 420, minHeight: 220)
        #endif
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Palette.surface.color.ignoresSafeArea())
        .presentationBackground(Palette.surface.color)
    }

    private func openRelatedChat(chatId: String) {
        if let mainChatId = app.session?.assistant.mainChat.id, chatId == mainChatId {
            app.navigation.openMainChat(messageId: memory.messageId)
        } else {
            app.navigation.openSideChat(id: chatId, messageId: memory.messageId)
        }
        dismiss()
    }
}
