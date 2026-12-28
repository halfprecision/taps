import CoreGraphics
import Foundation
import SwiftUI
import TapsCore

struct MemoryDetail: View {
    let memoryId: String
    let workspace: Workspace

    @Environment(\.style) private var style
    @Environment(\.placeNavigation) private var placeNavigation
    @State private var finishedLoad = false
    @State private var confirmDelete = false
    @State private var localProblem: String?
    @State private var isDeleting = false
    @State private var lastLoadedAt: Date?

    @MainActor
    private var memory: any MemoryOperations {
        workspace.memory
    }

    private var item: MemoryItem? {
        memory.memory(id: memoryId)
    }

    var body: some View {
        ScreenFrame(
            title: "Memory",
            surface: placeNavigation.surface,
            leading: AnyView(leadingControl),
            trailing: AnyView(moreMenu)
        ) {
            content
        }
        .task(id: memoryId) {
            await loadIfNeeded()
        }
        .deleteConfirmation(
            isPresented: $confirmDelete,
            name: item?.title ?? "memory",
            whatIsLost: "This memory is deleted."
        ) {
            deleteMemory()
        }
    }

    @MainActor
    private func loadIfNeeded() async {
        _ = await memory.loadMemory(id: memoryId)
        if memory.detailProblem == nil, item != nil {
            lastLoadedAt = Date()
        }
        finishedLoad = true
    }

    @ViewBuilder
    private var leadingControl: some View {
        if placeNavigation.canPop {
            RoundAction(
                symbol: .back,
                label: "Back",
                surface: placeNavigation.actionSurface
            ) {
                placeNavigation.pop()
            }
        } else if placeNavigation.presentation == .sheet {
            RoundAction(
                symbol: .close,
                label: "Close",
                surface: placeNavigation.actionSurface
            ) {
                placeNavigation.close()
            }
        }
    }

    private var moreMenu: some View {
        Menu {
            if let item {
                if item.status == .active {
                    Button("Edit") {
                        localProblem = nil
                        memory.beginEdit(item)
                        placeNavigation.push(.memoryForm(memoryId: item.id))
                    }
                    Button("Archive") {
                        archive(item)
                    }
                }
                Button("Delete", role: .destructive) {
                    localProblem = nil
                    confirmDelete = true
                }
            }
        } label: {
            RoundMenuLabel(
                symbol: .more,
                label: "More memory actions",
                surface: placeNavigation.actionSurface
            )
        }
        .disabled(item == nil || isDeleting || memory.isWorking)
    }

    @ViewBuilder
    private var content: some View {
        if let item {
            detailContent(item)
        } else if !finishedLoad || memory.isLoadingDetail {
            VStack {
                DelayedWorkRing()
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.top, 80)
        } else if memory.needsSampleAccess {
            lockedState
        } else if memory.loadProblem == .serverNeedsUpdate {
            StateNote(
                kind: .error(
                    message: "\(DemoMemoryLoadProblem.serverNeedsUpdate.title) \(DemoMemoryLoadProblem.serverNeedsUpdate.advice)"
                ),
                retry: reload
            )
        } else if let problem = memory.detailProblem {
            if ConnectionCopy.isUnreachable(text: problem) {
                StateNote(kind: .offline, retry: reload)
                    .fillsPage()
            } else {
                StateNote(
                    kind: .error(message: ConnectionCopy.message(text: problem)),
                    retry: reload
                )
            }
        } else {
            StateNote(
                kind: .error(message: "That memory no longer exists."),
                retry: reload
            )
        }
    }

    private var lockedState: some View {
        VStack(alignment: .leading, spacing: Spacing.md) {
            Text(DemoMemoryLoadProblem.locked.title)
                .font(TypeStyle.heading)
                .foregroundStyle(style.ink.color)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityLabel("Error: \(DemoMemoryLoadProblem.locked.title). \(DemoMemoryLoadProblem.locked.advice)")
            Text(DemoMemoryLoadProblem.locked.advice)
                .font(TypeStyle.second)
                .foregroundStyle(style.quiet.color)
                .fixedSize(horizontal: false, vertical: true)
            CommitAction(
                title: MemoryCopy.sampleAccessAction,
                role: .primary,
                isEnabled: !memory.isLoading,
                isBusy: memory.isLoading,
                expands: false
            ) {
                Task { @MainActor in
                    await memory.useSampleAccess()
                    reload()
                }
            }
        }
        .padding(.horizontal, GeometryTokens.textEdge)
        .padding(.top, 80)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func detailContent(_ item: MemoryItem) -> some View {
        VStack(spacing: 0) {
            if let problem = memory.loadProblem {
                if ConnectionCopy.isUnreachable(problem) {
                    StateNote(kind: .offline, retry: reload)
                } else if case .connection = problem {
                    StateNote(
                        kind: .inline(
                            message: "Can't update.",
                            lastChecked: lastLoadedAt.map(ConnectionCopy.timeText)
                        ),
                        retry: reload
                    )
                }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: Spacing.sm) {
                    if let problem = localProblem ?? memory.inlineProblem {
                        Text(problem)
                            .font(TypeStyle.second)
                            .foregroundStyle(style.danger.color)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityLabel("Error: \(problem)")
                    }
                    if isDeleting {
                        HStack(spacing: Spacing.xs) {
                            WorkRing()
                            Text("Deleting")
                                .font(TypeStyle.second)
                                .foregroundStyle(style.quiet.color)
                        }
                    }
                    Text(item.title)
                        .font(TypeStyle.docTitle)
                        .foregroundStyle(style.ink.color)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader)
                    ReadingText(text: item.body, isPlainText: true)
                    sourceSection(item)
                    detailsSection(item)
                }
                .padding(.horizontal, GeometryTokens.textEdge)
                .padding(.top, Spacing.lg)
                .padding(.bottom, Spacing.xl)
                .readingColumn()
            }
            if let banner = memory.undoBanner {
                MemoryUndoRow(banner: banner, memory: memory)
                    .padding(.horizontal, GeometryTokens.containerEdge)
                    .padding(.bottom, Spacing.xs)
            }
        }
    }

    @ViewBuilder
    private func sourceSection(_ item: MemoryItem) -> some View {
        if hasSource(item) {
            VStack(alignment: .leading, spacing: Spacing.xs) {
                GroupLabel(title: "Where it comes from")
                if let quote = item.provenance.sourceQuote,
                   !quote.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Text("You said")
                        .font(TypeStyle.label)
                        .foregroundStyle(style.quiet.color)
                    Text("“\(quote)”")
                        .font(TypeStyle.reading)
                        .foregroundStyle(style.ink.color)
                        .readingLeading()
                        .fixedSize(horizontal: false, vertical: true)
                }
                if item.provenance.sourceChatId != nil,
                   item.provenance.sourceMessageId != nil {
                    TextAction(title: "Open chat") {
                        openChat(item)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func detailsSection(_ item: MemoryItem) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            GroupLabel(title: "Details")
            SettingsGroup {
                SettingsRow(showsDivider: true, dividerLeading: Spacing.md) {
                    detailRow(title: "Group", value: item.group.title)
                }
                SettingsRow(showsDivider: true, dividerLeading: Spacing.md) {
                    VStack(alignment: .leading, spacing: Spacing.xxs) {
                        Text("Path")
                            .font(TypeStyle.second)
                            .foregroundStyle(style.quiet.color)
                        Text(item.path)
                            .font(TypeStyle.code)
                            .foregroundStyle(style.ink.color)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.vertical, Spacing.xs)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                SettingsRow(showsDivider: true, dividerLeading: Spacing.md) {
                    detailRow(
                        title: "Ends",
                        value: item.formattedUntil ?? "No end date"
                    )
                }
                SettingsRow(showsDivider: false, dividerLeading: Spacing.md) {
                    detailRow(
                        title: "Shared",
                        value: item.isShared
                            ? "Every chat on this server"
                            : "Only this assistant"
                    )
                }
            }
        }
    }

    private func detailRow(title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: Spacing.xxs) {
            Text(title)
                .font(TypeStyle.second)
                .foregroundStyle(style.quiet.color)
            Text(value)
                .font(TypeStyle.body)
                .foregroundStyle(style.ink.color)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, Spacing.xs)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func hasSource(_ item: MemoryItem) -> Bool {
        let quote = item.provenance.sourceQuote?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return !quote.isEmpty
            || (item.provenance.sourceChatId != nil && item.provenance.sourceMessageId != nil)
    }

    private func openChat(_ item: MemoryItem) {
        guard let chatId = item.provenance.sourceChatId,
              let messageId = item.provenance.sourceMessageId else {
            localProblem = MemoryCopy.sourceGone
            return
        }
        let mainChatId = workspace.session.mainChat.chat?.id
            ?? workspace.session.assistant.mainChat.id
        let returnToWide = placeNavigation.presentation == .page
        if returnToWide {
            workspace.chrome?.wideDestination = nil
        }
        _ = workspace.router.openMemorySource(
            memoryId: item.id,
            query: memory.searchQuery,
            memoryAnchor: "memory-\(item.id)",
            mainChatId: mainChatId,
            chatId: chatId,
            messageId: messageId,
            anchor: "source-\(messageId)",
            returnToWidePlace: returnToWide
        )
    }

    private func archive(_ item: MemoryItem) {
        guard !memory.isWorking else {
            return
        }
        localProblem = nil
        Task { @MainActor in
            let archived = await memory.archive(id: item.id)
            if archived {
                if placeNavigation.canPop {
                    placeNavigation.pop()
                }
            } else {
                localProblem = memory.inlineProblem
                    ?? "The memory couldn't be archived. Try again."
            }
        }
    }

    private func deleteMemory() {
        guard !isDeleting else {
            return
        }
        localProblem = nil
        isDeleting = true
        Task { @MainActor in
            let deleted = await memory.delete(id: memoryId)
            isDeleting = false
            if deleted {
                if placeNavigation.canPop {
                    placeNavigation.pop()
                } else {
                    placeNavigation.close()
                }
            } else {
                localProblem = memory.inlineProblem
                    ?? "The memory couldn't be deleted. Try again."
            }
        }
    }

    private func reload() {
        localProblem = nil
        Task { @MainActor in
            _ = await memory.loadMemory(id: memoryId)
            if memory.detailProblem == nil, item != nil {
                lastLoadedAt = Date()
            }
            finishedLoad = true
        }
    }
}
