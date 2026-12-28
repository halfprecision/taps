import CoreGraphics
import Foundation
import SwiftUI
import TapsCore

struct MemoryScreen: View {
    let workspace: Workspace

    @Environment(\.style) private var style
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.placeNavigation) private var placeNavigation
    @State private var isSearchFocused = false
    @State private var localProblem: String?
    @State private var lastLoadedAt: Date?

    @MainActor
    private var memory: any MemoryOperations {
        workspace.memory
    }

    private var trimmedQuery: String {
        memory.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        ScreenFrame(
            title: "Memory",
            surface: placeNavigation.surface,
            leading: AnyView(leadingControl),
            trailing: AnyView(addButton)
        ) {
            content
        }
        .task(id: "memory-screen-load") {
            await loadIfNeeded()
        }
    }

    @MainActor
    private func loadIfNeeded() async {
        if !memory.hasLoaded && !memory.isLoading {
            await memory.load()
            if memory.hasLoaded, memory.loadProblem == nil {
                lastLoadedAt = Date()
            }
        }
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

    @ViewBuilder
    private var addButton: some View {
        if memory.loadProblem != .locked && memory.loadProblem != .serverNeedsUpdate {
            RoundAction(
                symbol: .create,
                label: "Add memory",
                surface: placeNavigation.actionSurface
            ) {
                memory.beginNewMemory()
                placeNavigation.push(.memoryForm(memoryId: nil))
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        if memory.loadProblem == .locked && !memory.hasLoaded {
            lockedState
        } else if memory.loadProblem == .serverNeedsUpdate && !memory.hasLoaded {
            needsUpdateState
        } else if !memory.hasLoaded && (memory.isLoading || memory.loadProblem == nil) {
            loadingState
        } else if !memory.hasLoaded, let problem = memory.loadProblem {
            if ConnectionCopy.isUnreachable(problem) {
                StateNote(kind: .offline, retry: loadAgain)
                    .fillsPage()
            } else {
                StateNote(
                    kind: .error(message: "\(problem.title). \(problem.advice)"),
                    retry: loadAgain
                )
            }
        } else {
            loadedContent
        }
    }

    private var loadingState: some View {
        VStack {
            DelayedWorkRing()
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.top, 80)
    }

    private var lockedState: some View {
        VStack(alignment: .leading, spacing: Spacing.md) {
            Text(DemoMemoryLoadProblem.locked.title)
                .font(TypeStyle.heading)
                .foregroundStyle(style.ink.color)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityLabel("Error: \(DemoMemoryLoadProblem.locked.title). \(DemoMemoryLoadProblem.locked.advice)")
                .accessibilityAddTraits(.isHeader)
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
                }
            }
        }
        .padding(.horizontal, GeometryTokens.textEdge)
        .padding(.top, 80)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .readingColumn()
    }

    private var needsUpdateState: some View {
        StateNote(
            kind: .error(
                message: "\(DemoMemoryLoadProblem.serverNeedsUpdate.title) \(DemoMemoryLoadProblem.serverNeedsUpdate.advice)"
            ),
            retry: loadAgain
        )
    }

    private var loadedContent: some View {
        VStack(spacing: 0) {
            if let problem = memory.loadProblem {
                if ConnectionCopy.isUnreachable(problem) {
                    StateNote(kind: .offline, retry: loadAgain)
                } else {
                    StateNote(
                        kind: .inline(
                            message: "Can't update.",
                            lastChecked: lastLoadedAt.map(ConnectionCopy.timeText)
                        ),
                        retry: loadAgain
                    )
                }
            }
            memoryList
            bottomControls
        }
    }

    private var memoryList: some View {
        List {
            learningRow
            if let problem = localProblem ?? memory.inlineProblem {
                Text(problem)
                    .font(TypeStyle.second)
                    .foregroundStyle(style.danger.color)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel("Error: \(problem)")
                    .padding(.horizontal, GeometryTokens.textEdge)
                    .padding(.vertical, Spacing.xs)
                    .listRowInsets(EdgeInsets())
                    .listRowSeparator(.hidden)
                    .listRowBackground(placeNavigation.surface == .plane ? style.plane.color : style.canvas.color)
            }
            if !memory.filteredToCheck.isEmpty {
                groupHeader("To check")
                ForEach(memory.filteredToCheck) { item in
                    toCheckRow(item)
                        .listRowInsets(EdgeInsets())
                        .listRowSeparator(.hidden)
                        .listRowBackground(pageBackground)
                }
            }
            if memory.hasNoSearchResults {
                noResultsRow
                    .listRowInsets(EdgeInsets())
                    .listRowSeparator(.hidden)
                    .listRowBackground(pageBackground)
            } else if memory.isEmpty && !memory.hasSearchQuery {
                emptyRow
                    .listRowInsets(EdgeInsets())
                    .listRowSeparator(.hidden)
                    .listRowBackground(pageBackground)
            } else {
                ForEach(memory.filteredGroups) { section in
                    groupHeader(section.group.title)
                    ForEach(section.items) { item in
                        memoryRow(item)
                            .listRowInsets(EdgeInsets())
                            .listRowSeparator(.hidden)
                            .listRowBackground(pageBackground)
                    }
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(pageBackground)
    }

    private var pageBackground: Color {
        style.surface(placeNavigation.surface == .plane ? .plane : .canvas).color
    }

    private var learningBinding: Binding<Bool> {
        Binding(
            get: { memory.isLearningOn },
            set: { enabled in
                Task { @MainActor in
                    await memory.setLearningEnabled(enabled)
                }
            }
        )
    }

    private var learningRow: some View {
        VStack(alignment: .leading, spacing: Spacing.xs) {
            SettingsGroup {
                SettingsRow(showsDivider: true, dividerLeading: Spacing.md) {
                    HStack(spacing: Spacing.xs) {
                        Toggle(isOn: learningBinding) {
                            Text(MemoryCopy.learningOn)
                        }
                        .toggleStyle(GroupToggleStyle(style: style))
                        .disabled(memory.isSavingSettings)
                        if memory.isSavingSettings {
                            WorkRing()
                        }
                    }
                    .padding(.vertical, Spacing.xs)
                }
                SettingsRow(showsDivider: false, dividerLeading: Spacing.md) {
                    Button {
                        localProblem = nil
                        placeNavigation.push(.memoryOptions)
                    } label: {
                        RowLabel(
                            title: MemoryCopy.optionsRow,
                            showsArrow: true
                        )
                        .padding(.vertical, Spacing.xs)
                        .frame(
                            maxWidth: .infinity,
                            minHeight: GeometryTokens.rowOneLine,
                            alignment: .leading
                        )
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(PlainFocusButtonStyle(shape: .row))
                }
            }
            if let problem = memory.settingsProblem {
                Text(problem)
                    .font(TypeStyle.second)
                    .foregroundStyle(style.danger.color)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel("Error: \(problem)")
            }
            Text(MemoryCopy.learningExplanation)
                .font(TypeStyle.second)
                .foregroundStyle(style.quiet.color)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, GeometryTokens.containerEdge)
        .padding(.top, Spacing.md)
        .readingColumn()
        .listRowInsets(EdgeInsets())
        .listRowSeparator(.hidden)
        .listRowBackground(pageBackground)
    }

    private func groupHeader(_ title: String) -> some View {
        GroupLabel(title: title)
            .padding(.horizontal, GeometryTokens.textEdge)
            .listRowInsets(EdgeInsets())
            .listRowSeparator(.hidden)
            .listRowBackground(pageBackground)
    }

    private func toCheckRow(_ item: MemoryItem) -> some View {
        VStack(alignment: .leading, spacing: Spacing.xs) {
            Text(item.title)
                .font(TypeStyle.title)
                .foregroundStyle(style.ink.color)
                .fixedSize(horizontal: false, vertical: true)
            Text(item.body)
                .font(TypeStyle.reading)
                .foregroundStyle(style.ink.color)
                .readingLeading()
                .fixedSize(horizontal: false, vertical: true)
            if dynamicTypeSize.isAccessibilitySize {
                VStack(spacing: Spacing.xs) {
                    CommitAction(
                        title: "Not right",
                        role: .secondary,
                        isEnabled: !memory.isWorking,
                        expands: true
                    ) {
                        archiveItem(item)
                    }
                    CommitAction(
                        title: "Keep",
                        role: .secondary,
                        isEnabled: !memory.isWorking,
                        expands: true
                    ) {
                        keepItem(item)
                    }
                }
            } else {
                HStack(spacing: Spacing.sm) {
                    CommitAction(
                        title: "Not right",
                        role: .secondary,
                        isEnabled: !memory.isWorking
                    ) {
                        archiveItem(item)
                    }
                    CommitAction(
                        title: "Keep",
                        role: .secondary,
                        isEnabled: !memory.isWorking
                    ) {
                        keepItem(item)
                    }
                }
            }
        }
        .padding(.horizontal, GeometryTokens.textEdge)
        .padding(.vertical, Spacing.sm)
        .frame(maxWidth: .infinity, alignment: .leading)
        .readingColumn()
        .accessibilityElement(children: .contain)
    }

    private func memoryRow(_ item: MemoryItem) -> some View {
        BrowseRow(
            twoLines: true,
            action: {
                localProblem = nil
                placeNavigation.push(.memoryDetail(id: item.id))
            }
        ) {
            RowLabel(title: item.title, second: item.body)
                .padding(.horizontal, GeometryTokens.textEdge)
                .padding(.vertical, Spacing.xs)
                .frame(minHeight: GeometryTokens.rowTwoLines, alignment: .center)
                .readingColumn()
        }
        .trailingRowActions([
            RowAction(title: "Archive") {
                archiveItem(item)
            }
        ])
        .rowContextActions([
            RowAction(title: "Archive") {
                archiveItem(item)
            }
        ])
        .accessibilityElement(children: .combine)
        .accessibilityAction(named: Text("Archive")) {
            archiveItem(item)
        }
    }

    private var noResultsRow: some View {
        Text(MemoryCopy.noResults(query: trimmedQuery))
            .font(TypeStyle.heading)
            .foregroundStyle(style.ink.color)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, GeometryTokens.textEdge)
            .padding(.top, 64)
            .padding(.bottom, Spacing.lg)
    }

    private var emptyRow: some View {
        VStack(spacing: Spacing.xs) {
            Text(MemoryCopy.emptyTitle)
                .font(TypeStyle.heading)
                .foregroundStyle(style.ink.color)
                .multilineTextAlignment(.center)
            Text(MemoryCopy.emptyText)
                .font(TypeStyle.second)
                .foregroundStyle(style.quiet.color)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, GeometryTokens.textEdge)
        .padding(.top, 64)
        .padding(.bottom, Spacing.lg)
        .accessibilityElement(children: .combine)
    }

    private var searchBinding: Binding<String> {
        Binding(
            get: { memory.searchQuery },
            set: { value in
                localProblem = nil
                memory.updateSearchQuery(value)
            }
        )
    }

    private var bottomControls: some View {
        VStack(alignment: .leading, spacing: Spacing.xs) {
            if let banner = memory.undoBanner {
                MemoryUndoRow(banner: banner, memory: memory)
            }
            if memory.isSearchingRemote {
                HStack(spacing: Spacing.xs) {
                    WorkRing()
                    Text("Searching older memories")
                        .font(TypeStyle.second)
                        .foregroundStyle(style.quiet.color)
                }
            }
            if memory.showsLimitNotice && !memory.hasSearchQuery {
                Text(MemoryCopy.limitNotice)
                    .font(TypeStyle.second)
                    .foregroundStyle(style.quiet.color)
                    .fixedSize(horizontal: false, vertical: true)
            }
            BottomField(
                text: searchBinding,
                variant: .search(placeholder: "Search memories"),
                isFocused: $isSearchFocused,
                surface: placeNavigation.surface,
                onClear: {
                    localProblem = nil
                    memory.updateSearchQuery("")
                }
            )
        }
        .padding(.horizontal, GeometryTokens.containerEdge)
        .padding(.bottom, Spacing.xs)
    }

    private func archiveItem(_ item: MemoryItem) {
        guard !memory.isWorking else {
            return
        }
        localProblem = nil
        Task { @MainActor in
            let archived = await memory.archive(id: item.id)
            if !archived {
                localProblem = memory.inlineProblem
                    ?? "The memory couldn't be archived. Try again."
            }
        }
    }

    private func keepItem(_ item: MemoryItem) {
        guard !memory.isWorking else {
            return
        }
        localProblem = nil
        Task { @MainActor in
            let kept = await memory.confirm(id: item.id)
            if !kept {
                localProblem = memory.inlineProblem
                    ?? "The memory couldn't be kept. Try again."
            }
        }
    }

    private func loadAgain() {
        localProblem = nil
        Task { @MainActor in
            await memory.load()
            if memory.hasLoaded, memory.loadProblem == nil {
                lastLoadedAt = Date()
            }
        }
    }
}

struct MemoryUndoRow: View {
    let banner: DemoMemoryUndoBanner
    let memory: any MemoryOperations

    @Environment(\.style) private var style
    @AccessibilityFocusState private var isFocused: Bool

    var body: some View {
        Button {
            Task { @MainActor in
                _ = await memory.undoArchive()
            }
        } label: {
            HStack(spacing: Spacing.sm) {
                Text(banner.title)
                    .font(TypeStyle.second)
                    .foregroundStyle(style.quiet.color)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                Spacer(minLength: Spacing.xs)
                Text(banner.actionLabel)
                    .font(TypeStyle.title)
                    .foregroundStyle(style.link.color)
                    .multilineTextAlignment(.trailing)
            }
            .padding(.horizontal, Spacing.sm)
            .frame(maxWidth: .infinity, minHeight: GeometryTokens.minimumTouch, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(PlainFocusButtonStyle(shape: .row))
        .disabled(memory.isWorking)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(banner.title). \(banner.actionLabel)")
        .accessibilityAddTraits(.isButton)
        .accessibilityFocused($isFocused)
        .onChange(of: isFocused) { _, focused in
            memory.setUndoFocused(focused)
        }
        .onDisappear {
            memory.setUndoFocused(false)
        }
    }
}
