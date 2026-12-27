import Foundation
import SwiftUI
import TapsCore

struct MemoryArchiveView: View {
    let app: AppModel
    let session: SessionModel
    let isWide: Bool
    let onBack: (() -> Void)?

    @State private var deleteTarget: MemoryRecord?

    private var model: MemoryModel {
        session.memory
    }

    private var horizontalMargin: CGFloat {
        isWide ? 24 : Metrics.textMargin
    }

    private var deleteBinding: Binding<Bool> {
        Binding(
            get: { deleteTarget != nil },
            set: { isPresented in
                if !isPresented {
                    deleteTarget = nil
                }
            }
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let onBack {
                header(onBack: onBack)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if onBack == nil {
                        Text("Archive")
                            .font(TypeToken.sectionTitle.font)
                            .foregroundStyle(Palette.textPrimary.color)
                            .accessibilityAddTraits(.isHeader)
                    }
                    Text("Taps does not use archived memories. Restore one to use it again.")
                        .font(TypeToken.secondary.font)
                        .foregroundStyle(Palette.textSecondary.color)
                        .fixedSize(horizontal: false, vertical: true)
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
                    if !model.hasLoadedArchive {
                        if model.isLoadingArchive {
                            ProgressView()
                                .tint(Palette.textPrimary.color)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 32)
                        } else if let problem = model.archiveProblem {
                            VStack(spacing: 12) {
                                Text(problem)
                                    .font(TypeToken.body.font)
                                    .foregroundStyle(Palette.textSecondary.color)
                                    .multilineTextAlignment(.center)
                                    .fixedSize(horizontal: false, vertical: true)
                                Button {
                                    Task { @MainActor in
                                        await model.loadArchive()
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
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 32)
                        }
                    } else if model.archived.isEmpty {
                        Text("Archive is empty")
                            .font(TypeToken.body.font)
                            .foregroundStyle(Palette.textSecondary.color)
                            .frame(maxWidth: .infinity, alignment: .center)
                            .padding(.vertical, 32)
                    } else {
                        VStack(spacing: 10) {
                            ForEach(model.archived) { memory in
                                archiveRow(memory)
                            }
                        }
                    }
                }
                .frame(maxWidth: 640, alignment: .leading)
                .padding(.horizontal, horizontalMargin)
                .padding(.top, onBack == nil ? 16 : 8)
                .padding(.bottom, 32)
                .frame(maxWidth: .infinity, alignment: .center)
            }
            .refreshable {
                await model.loadArchive()
            }
        }
        .task {
            await model.loadArchive()
        }
        .alert("Delete this memory?", isPresented: deleteBinding) {
            Button("Delete", role: .destructive) {
                confirmDelete()
            }
            Button("Cancel", role: .cancel) {
                deleteTarget = nil
            }
        } message: {
            Text("The memory and its archived versions are deleted from the server. Your chats stay as they are. This can't be undone.")
        }
    }

    private func header(onBack: @escaping () -> Void) -> some View {
        HStack(spacing: 10) {
            RoundButton(
                systemName: "chevron.left",
                label: "Back",
                fill: Palette.surfaceRaised.color,
                action: onBack
            )
            Text("Archive")
                .font(TypeToken.sectionTitle.font)
                .foregroundStyle(Palette.textPrimary.color)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, horizontalMargin)
        .padding(.top, 10)
        .padding(.bottom, 6)
    }

    private func archiveRow(_ memory: MemoryRecord) -> some View {
        CardGroup {
            VStack(alignment: .leading, spacing: 8) {
                MemoryRowContent(record: memory)
                HStack(spacing: 10) {
                    Text(memory.archiveReason?.displayLabel ?? "Archived")
                        .font(TypeToken.secondary.font)
                        .foregroundStyle(Palette.textHint.color)
                    Spacer(minLength: 8)
                    Button {
                        restore(memory)
                    } label: {
                        Text("Restore")
                            .font(TypeToken.secondary.font.weight(.semibold))
                            .foregroundStyle(Palette.primaryText.color)
                            .padding(.horizontal, 14)
                            .frame(minHeight: 36)
                            .background(Palette.primaryFill.color, in: Capsule())
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    Button {
                        deleteTarget = memory
                    } label: {
                        Image(systemName: "trash")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(Palette.destructive.color)
                            .frame(width: 36, height: 36)
                            .background(Palette.selection.color, in: Circle())
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Delete")
                }
            }
        }
    }

    private func restore(_ memory: MemoryRecord) {
        Task { @MainActor in
            _ = await model.restore(id: memory.id)
        }
    }

    private func confirmDelete() {
        guard let target = deleteTarget else {
            return
        }
        deleteTarget = nil
        Task { @MainActor in
            _ = await model.delete(id: target.id)
        }
    }
}
