import Foundation
import SwiftUI
import TapsCore

struct MemoryDetailView: View {
    let app: AppModel
    let session: SessionModel
    let memoryId: String
    let isMac: Bool
    let onBack: (() -> Void)?
    let onRemoved: (() -> Void)?

    @State private var showsDeleteConfirm = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var model: MemoryModel {
        session.memory
    }

    var body: some View {
        Group {
            if let memory = model.memory(id: memoryId) {
                detail(memory)
            } else {
                missingView
            }
        }
        .task(id: memoryId) {
            await model.loadMemory(id: memoryId)
        }
    }

    private var missingView: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let onBack {
                HStack(spacing: 8) {
                    RoundButton(
                        systemName: "chevron.left",
                        label: "Back",
                        fill: Palette.surfaceRaised.color,
                        action: onBack
                    )
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, Metrics.textMargin)
                .padding(.top, 10)
                .padding(.bottom, 6)
            }
            VStack(spacing: 14) {
                if model.isLoadingDetail {
                    ProgressView()
                        .tint(Palette.textPrimary.color)
                } else {
                    Text(model.detailProblem ?? "This memory changed. The list is up to date again.")
                        .font(TypeToken.body.font)
                        .foregroundStyle(Palette.textSecondary.color)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                    Button {
                        Task { @MainActor in
                            await model.loadMemory(id: memoryId)
                        }
                    } label: {
                        Text("Try again")
                            .font(TypeToken.body.font.weight(.semibold))
                            .foregroundStyle(Palette.action.color)
                            .frame(minHeight: 44)
                            .padding(.horizontal, 12)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .frame(maxWidth: 360)
            .padding(.horizontal, onBack == nil ? 24 : Metrics.textMargin)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func detail(_ memory: MemoryRecord) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            header(memory)
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if let problem = model.inlineProblem {
                        Text(problem)
                            .font(TypeToken.secondary.font)
                            .foregroundStyle(Palette.textPrimary.color)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 10)
                            .background(
                                Palette.surfaceRaised.color,
                                in: RoundedRectangle(cornerRadius: 16, style: .continuous)
                            )
                    }
                    VStack(alignment: .leading, spacing: 10) {
                        Text(memory.title)
                            .font(TypeToken.sectionTitle.font)
                            .foregroundStyle(Palette.textPrimary.color)
                            .multilineTextAlignment(.leading)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .accessibilityAddTraits(.isHeader)
                        Text(memory.body)
                            .font(TypeToken.body.font)
                            .foregroundStyle(Palette.textPrimary.color)
                            .multilineTextAlignment(.leading)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    if memory.status == .active && memory.confidence == .inferred {
                        inferredCard(memory)
                    }
                    if memory.provenance.sourceQuote != nil
                        || memory.provenance.sourceChatId != nil {
                        provenanceCard(memory)
                    }
                    metadataCard(memory)
                }
                .frame(maxWidth: 640, alignment: .leading)
                .padding(.horizontal, onBack == nil ? 24 : Metrics.textMargin)
                .padding(.top, 12)
                .padding(.bottom, 32)
                .frame(maxWidth: .infinity, alignment: .center)
            }
        }
        .alert("Delete this memory?", isPresented: $showsDeleteConfirm) {
            Button("Delete", role: .destructive) {
                deleteMemory(memory)
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The memory and its archived versions are deleted from the server. Your chats stay as they are. This can't be undone.")
        }
    }

    private func header(_ memory: MemoryRecord) -> some View {
        HStack(spacing: 8) {
            if let onBack {
                RoundButton(
                    systemName: "chevron.left",
                    label: "Back",
                    fill: Palette.surfaceRaised.color,
                    action: onBack
                )
            }
            Spacer(minLength: 4)
            if memory.status == .active {
                Button {
                    withAnimation(Motion.sheet.animation(reduceMotion: reduceMotion)) {
                        model.beginEdit(memory)
                    }
                } label: {
                    Text("Edit")
                        .font(TypeToken.body.font)
                        .foregroundStyle(Palette.textPrimary.color)
                        .padding(.horizontal, 10)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            Menu {
                if memory.status == .active {
                    Button {
                        archiveMemory(memory)
                    } label: {
                        Label("Archive", systemImage: "archivebox")
                    }
                }
                Button(role: .destructive) {
                    showsDeleteConfirm = true
                } label: {
                    Label("Delete", systemImage: "trash")
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Palette.textPrimary.color)
                    .frame(width: 40, height: 40)
                    .background(Palette.surfaceRaised.color, in: Circle())
                    .frame(width: Metrics.roundButton, height: Metrics.roundButton)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("More")
        }
        .padding(.horizontal, onBack == nil ? 24 : Metrics.textMargin)
        .padding(.top, 10)
        .padding(.bottom, 6)
    }

    private func inferredCard(_ memory: MemoryRecord) -> some View {
        CardGroup {
            VStack(alignment: .leading, spacing: 12) {
                Text("Taps picked this up by itself. Is it right?")
                    .font(TypeToken.body.font)
                    .foregroundStyle(Palette.textPrimary.color)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 10) {
                    Button {
                        Task { @MainActor in
                            _ = await model.confirm(id: memory.id)
                        }
                    } label: {
                        Text("Keep")
                            .font(TypeToken.body.font.weight(.semibold))
                            .foregroundStyle(Palette.primaryText.color)
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .background(Palette.primaryFill.color, in: Capsule())
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    Button {
                        archiveMemory(memory)
                    } label: {
                        Text("Not right")
                            .font(TypeToken.body.font.weight(.semibold))
                            .foregroundStyle(Palette.textPrimary.color)
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .background(Palette.selection.color, in: Capsule())
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func provenanceCard(_ memory: MemoryRecord) -> some View {
        CardGroup {
            VStack(alignment: .leading, spacing: 10) {
                Text("You said")
                    .font(TypeToken.secondary.font)
                    .foregroundStyle(Palette.textSecondary.color)
                if let quote = memory.provenance.sourceQuote {
                    Text("“\(quote)”")
                        .font(TypeToken.body.font)
                        .foregroundStyle(Palette.textPrimary.color)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                if let chatId = memory.provenance.sourceChatId, chatExists(chatId) {
                    Button {
                        openChat(chatId: chatId, messageId: memory.provenance.sourceMessageId)
                    } label: {
                        HStack(spacing: 8) {
                            Text("Open chat")
                                .font(TypeToken.body.font)
                                .foregroundStyle(Palette.textPrimary.color)
                            Spacer(minLength: 0)
                            Image(systemName: "chevron.right")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(Palette.textHint.color)
                        }
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func metadataCard(_ memory: MemoryRecord) -> some View {
        CardGroup {
            VStack(alignment: .leading, spacing: 12) {
                metadataRow("Group", memory.group.title)
                if memory.group == .other {
                    metadataRow("Path", memory.path, isCode: true)
                }
                if memory.isShared {
                    Text("Shared with all assistants on this server")
                        .font(TypeToken.secondary.font)
                        .foregroundStyle(Palette.textSecondary.color)
                        .fixedSize(horizontal: false, vertical: true)
                }
                metadataRow("Added by", memory.provenance.origin.displayLabel)
                metadataRow("Keep until", memory.formattedExpiresAt ?? "No end date")
                metadataRow(
                    "Updated",
                    memory.updatedAt.formatted(date: .abbreviated, time: .omitted)
                )
            }
        }
    }

    private func metadataRow(_ label: String, _ value: String, isCode: Bool = false) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(label)
                .font(TypeToken.secondary.font)
                .foregroundStyle(Palette.textSecondary.color)
            Spacer(minLength: 8)
            Text(value)
                .font(isCode ? TypeToken.code.font : TypeToken.body.font)
                .foregroundStyle(Palette.textPrimary.color)
                .multilineTextAlignment(.trailing)
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
    }

    private func chatExists(_ chatId: String) -> Bool {
        let mainChatId = session.mainChat.chat?.id ?? session.assistant.mainChat.id
        if chatId == mainChatId {
            return true
        }
        return session.sideChats.contains { $0.id == chatId }
    }

    private func openChat(chatId: String, messageId: String?) {
        let mainChatId = session.mainChat.chat?.id ?? session.assistant.mainChat.id
        if chatId == mainChatId {
            app.navigation.openMainChat(messageId: messageId)
        } else {
            app.navigation.openSideChat(id: chatId, messageId: messageId)
        }
    }

    private func archiveMemory(_ memory: MemoryRecord) {
        Task { @MainActor in
            let archived = await model.archive(id: memory.id)
            if archived {
                onRemoved?()
            }
        }
    }

    private func deleteMemory(_ memory: MemoryRecord) {
        Task { @MainActor in
            let deleted = await model.delete(id: memory.id)
            if deleted {
                onRemoved?()
            }
        }
    }
}
