import Foundation
import SwiftUI
import TapsCore

struct PageHistoryView: View {
    let library: PagesModel
    let editor: PageEditor
    let pageId: String

    @State private var selectedVersion: Int?
    @State private var showChanges = true
    @State private var loadedRevision: PageRevision?
    @State private var isLoadingVersion = false
    @State private var versionProblem: String?
    @State private var titleDiffChunks: [PageDiff.Chunk] = []
    @State private var contentDiffChunks: [PageDiff.Chunk] = []
    @State private var isComputingDiff = false
    @State private var restoreProblem: String?
    @State private var isRestoring = false
    #if os(iOS)
    @State private var selectedDetent: PresentationDetent = .fraction(0.62)
    #endif

    var body: some View {
        #if os(iOS)
        content
            .background(Palette.surface.color.ignoresSafeArea())
            .presentationDetents([.fraction(0.62), .large], selection: $selectedDetent)
            .presentationBackground(Palette.surface.color)
        #else
        content
            .background(Palette.surface.color.ignoresSafeArea())
            .frame(minWidth: 420, minHeight: 520)
        #endif
    }

    private var content: some View {
        Group {
            if let selectedVersion {
                versionView(selectedVersion)
            } else {
                listView
            }
        }
        .task(id: pageId) {
            await library.loadRevisions(pageId: pageId)
        }
    }

    private var currentRecord: PageRecord? {
        guard let detail = library.detail, detail.id == pageId else {
            return nil
        }
        return detail
    }

    private var currentVersion: Int? {
        currentRecord?.item.version
    }

    private var listView: some View {
        VStack(spacing: 0) {
            listHeader
            listContent
        }
    }

    private var listHeader: some View {
        ZStack {
            Text("Version history")
                .font(TypeToken.body.font.weight(.semibold))
                .foregroundStyle(Palette.textPrimary.color)
            HStack {
                RoundButton(
                    systemName: "xmark",
                    label: "Close version history",
                    fill: Palette.surfaceRaised.color,
                    action: closeSheet
                )
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, Metrics.controlMargin)
        .padding(.top, 14)
        .padding(.bottom, 10)
    }

    @ViewBuilder
    private var listContent: some View {
        if let problem = library.revisionsProblem, library.revisions.isEmpty {
            problemState(problem) {
                Task { @MainActor in
                    await library.loadRevisions(pageId: pageId)
                }
            }
        } else if library.isLoadingRevisions && library.revisions.isEmpty {
            loadingState
        } else if library.revisions.isEmpty {
            Text("No versions yet.")
                .font(TypeToken.secondary.font)
                .foregroundStyle(Palette.textSecondary.color)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            revisionList
        }
    }

    private var revisionList: some View {
        let groups = PageHistory.groups(
            revisions: library.revisions,
            calendar: .current,
            locale: .current,
            now: Date()
        )
        return ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                ForEach(groups) { group in
                    VStack(alignment: .leading, spacing: 8) {
                        Text(group.title)
                            .font(TypeToken.secondary.font)
                            .foregroundStyle(Palette.textSecondary.color)
                            .padding(.horizontal, 4)
                            .accessibilityAddTraits(.isHeader)
                        CardGroup {
                            SeparatedRows(group.revisions) { revision in
                                revisionRow(revision)
                            }
                        }
                    }
                }
                if let problem = library.revisionsProblem, !problem.isEmpty {
                    VStack(spacing: 6) {
                        Text(problem)
                            .font(TypeToken.secondary.font)
                            .foregroundStyle(Palette.textPrimary.color)
                            .multilineTextAlignment(.center)
                        Button {
                            Task { @MainActor in
                                await library.loadRevisions(pageId: pageId)
                            }
                        } label: {
                            Text("Try again")
                                .font(TypeToken.secondary.font)
                                .foregroundStyle(Palette.action.color)
                                .frame(minHeight: Metrics.roundButton)
                                .padding(.horizontal, 12)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    .frame(maxWidth: .infinity)
                }
                if library.hasMoreRevisions {
                    Button {
                        Task { @MainActor in
                            await library.loadOlderRevisions()
                        }
                    } label: {
                        HStack(spacing: 8) {
                            if library.isLoadingRevisions {
                                ProgressView()
                                    .controlSize(.small)
                                    .tint(Palette.textSecondary.color)
                            } else {
                                Text("Show older versions")
                                    .font(TypeToken.body.font)
                                    .foregroundStyle(Palette.textPrimary.color)
                            }
                        }
                        .frame(minHeight: Metrics.roundButton)
                        .frame(maxWidth: .infinity)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(library.isLoadingRevisions)
                }
            }
            .padding(.horizontal, Metrics.controlMargin)
            .padding(.bottom, 24)
        }
    }

    private func revisionRow(_ revision: PageRevisionListItem) -> some View {
        let isCurrent = revision.version == currentVersion
        return Group {
            if isCurrent {
                revisionRowContent(revision, isCurrent: true)
            } else {
                Button {
                    openVersion(revision.version)
                } label: {
                    revisionRowContent(revision, isCurrent: false)
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func revisionRowContent(
        _ revision: PageRevisionListItem,
        isCurrent: Bool
    ) -> some View {
        HStack(spacing: 12) {
            Image(systemName: revision.author == .assistant ? "sparkle" : "person")
                .font(.system(size: 16, weight: .regular))
                .foregroundStyle(Palette.textSecondary.color)
                .frame(width: 22)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(PageHistory.timeText(for: revision.createdAt))
                    .font(TypeToken.body.font)
                    .foregroundStyle(Palette.textPrimary.color)
                Text(PageHistory.byline(author: revision.author, version: revision.version))
                    .font(TypeToken.secondary.font)
                    .foregroundStyle(Palette.textSecondary.color)
            }
            Spacer(minLength: 8)
            if isCurrent {
                Text("Now")
                    .font(TypeToken.secondary.font)
                    .foregroundStyle(Palette.textHint.color)
            } else {
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Palette.textHint.color)
                    .accessibilityHidden(true)
            }
        }
        .frame(minHeight: 52)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private func openVersion(_ version: Int) {
        selectedVersion = version
        showChanges = true
        loadedRevision = nil
        versionProblem = nil
        restoreProblem = nil
        titleDiffChunks = []
        contentDiffChunks = []
        #if os(iOS)
        selectedDetent = .large
        #endif
    }

    private func backToList() {
        selectedVersion = nil
        loadedRevision = nil
        versionProblem = nil
        restoreProblem = nil
        titleDiffChunks = []
        contentDiffChunks = []
        #if os(iOS)
        selectedDetent = .fraction(0.62)
        #endif
        Task { @MainActor in
            await library.loadRevisions(pageId: pageId)
        }
    }

    private func closeSheet() {
        editor.presentation.isShowingHistory = false
    }

    private var versionDiffKey: String {
        let current = currentVersion ?? -1
        let revision = loadedRevision?.item.version ?? -1
        return "\(pageId)-\(revision)-\(current)-\(showChanges ? 1 : 0)"
    }

    private func versionView(_ version: Int) -> some View {
        VStack(spacing: 0) {
            versionHeader(version)
            if isLoadingVersion && loadedRevision == nil {
                loadingState
            } else if let versionProblem, loadedRevision == nil {
                problemState(versionProblem) {
                    Task { @MainActor in
                        await loadRevision(version)
                    }
                }
            } else if let revision = loadedRevision, revision.item.version == version {
                Toggle(isOn: $showChanges) {
                    Text("Show what changed since")
                        .font(TypeToken.body.font)
                }
                .toggleStyle(TapsToggleStyle())
                .padding(.horizontal, Metrics.controlMargin)
                .padding(.bottom, 4)
                revisionBody(revision)
            } else {
                loadingState
            }
        }
        .task(id: version) {
            await loadRevision(version)
        }
    }

    private func versionHeader(_ version: Int) -> some View {
        HStack(spacing: 8) {
            RoundButton(
                systemName: "chevron.left",
                label: "Back",
                fill: Palette.surfaceRaised.color,
                action: backToList
            )
            Spacer(minLength: 4)
            HStack(spacing: 8) {
                Text("Version \(version)")
                    .font(TypeToken.body.font.weight(.semibold))
                    .foregroundStyle(Palette.textPrimary.color)
                if let loadedRevision, loadedRevision.item.version == version {
                    Text(PageHistory.timeText(for: loadedRevision.item.createdAt))
                        .font(TypeToken.secondary.font)
                        .foregroundStyle(Palette.textSecondary.color)
                }
            }
            .layoutPriority(1)
            Spacer(minLength: 4)
            RoundButton(
                systemName: "xmark",
                label: "Close version history",
                fill: Palette.surfaceRaised.color,
                action: closeSheet
            )
        }
        .padding(.horizontal, Metrics.controlMargin)
        .padding(.top, 14)
        .padding(.bottom, 10)
    }

    @ViewBuilder
    private func revisionBody(_ revision: PageRevision) -> some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if showChanges {
                        if isComputingDiff {
                            HStack {
                                Spacer(minLength: 0)
                                ProgressView()
                                    .tint(Palette.textPrimary.color)
                                Spacer(minLength: 0)
                            }
                            .padding(.vertical, 30)
                        } else {
                            if !titleDiffChunks.isEmpty {
                                PageDiffView(
                                    chunks: titleDiffChunks,
                                    isMarkdown: revision.item.contentType == .markdown
                                )
                                .accessibilityAddTraits(.isHeader)
                            }
                            PageDiffView(
                                chunks: contentDiffChunks,
                                isMarkdown: revision.item.contentType == .markdown
                            )
                        }
                    } else {
                        Text(revision.item.title)
                            .font(TypeToken.pageTitle.font)
                            .foregroundStyle(Palette.textPrimary.color)
                            .accessibilityAddTraits(.isHeader)
                        if revision.item.contentType == .markdown {
                            AnswerView(text: revision.content)
                        } else {
                            Text(verbatim: revision.content)
                                .font(TypeToken.body.font)
                                .foregroundStyle(Palette.textPrimary.color)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
                .padding(.horizontal, Metrics.textMargin)
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .task(id: versionDiffKey) {
                await computeDiff()
            }
            footer(revision: revision)
        }
    }

    private func footer(revision: PageRevision) -> some View {
        VStack(spacing: 10) {
            if let restoreProblem {
                Text(restoreProblem)
                    .font(TypeToken.secondary.font)
                    .foregroundStyle(Palette.textPrimary.color)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
            }
            if showChanges {
                Text("Bright lines come back, crossed out lines go.")
                    .font(TypeToken.secondary.font)
                    .foregroundStyle(Palette.textSecondary.color)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
            }
            PillButton(
                title: "Restore this version",
                style: .primary,
                isWorking: isRestoring || editor.isSaving,
                isEnabled: currentRecord != nil && !isComputingDiff,
                action: {
                    restore(revision)
                }
            )
        }
        .padding(.horizontal, Metrics.controlMargin)
        .padding(.top, 10)
        .padding(.bottom, 16)
        .background(Palette.surface.color)
    }

    private func loadRevision(_ version: Int) async {
        isLoadingVersion = true
        versionProblem = nil
        let revision = await library.revision(pageId: pageId, version: version)
        guard !Task.isCancelled, selectedVersion == version else {
            return
        }
        isLoadingVersion = false
        if let revision {
            loadedRevision = revision
            versionProblem = nil
        } else {
            loadedRevision = nil
            versionProblem = library.revisionsProblem ?? "That version could not be read."
        }
    }

    private func computeDiff() async {
        guard showChanges, let revision = loadedRevision, let current = currentRecord else {
            isComputingDiff = false
            return
        }
        let currentTitle = current.item.title
        let oldTitle = revision.item.title
        let currentContent = current.content
        let oldContent = revision.content
        let expectedVersion = revision.item.version
        isComputingDiff = true
        let result = await Task.detached(priority: .userInitiated) { () -> VersionDiff in
            let titleChunks = currentTitle == oldTitle
                ? []
                : PageDiff.chunks(from: currentTitle, to: oldTitle)
            let contentChunks = PageDiff.chunks(from: currentContent, to: oldContent)
            return VersionDiff(title: titleChunks, content: contentChunks)
        }.value
        guard !Task.isCancelled else {
            return
        }
        guard selectedVersion == expectedVersion,
              revision.item.version == expectedVersion else {
            return
        }
        titleDiffChunks = result.title
        contentDiffChunks = result.content
        isComputingDiff = false
    }

    private func restore(_ revision: PageRevision) {
        guard let current = currentRecord, !isRestoring, !editor.isSaving else {
            return
        }
        isRestoring = true
        restoreProblem = nil
        Task { @MainActor in
            let saved = await editor.restore(revision, current: current)
            isRestoring = false
            if saved {
                selectedVersion = nil
                editor.presentation.isShowingHistory = false
            } else {
                restoreProblem = editor.problem ?? "That didn't work. Try again."
            }
        }
    }

    private var loadingState: some View {
        HStack {
            Spacer(minLength: 0)
            ProgressView()
                .tint(Palette.textPrimary.color)
            Spacer(minLength: 0)
        }
        .padding(.vertical, 40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func problemState(
        _ message: String,
        retry: @escaping () -> Void
    ) -> some View {
        VStack(spacing: 10) {
            Text(message)
                .font(TypeToken.body.font)
                .foregroundStyle(Palette.textPrimary.color)
                .multilineTextAlignment(.center)
            Button(action: retry) {
                Text("Try again")
                    .font(TypeToken.secondary.font)
                    .foregroundStyle(Palette.action.color)
                    .frame(minHeight: Metrics.roundButton)
                    .padding(.horizontal, 12)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, Metrics.textMargin)
    }
}

private struct VersionDiff: Sendable {
    let title: [PageDiff.Chunk]
    let content: [PageDiff.Chunk]
}
