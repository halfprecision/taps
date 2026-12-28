import CoreGraphics
import Foundation
import SwiftUI
import TapsCore

struct PageHistoryView: View {
    let pageId: String
    let workspace: Workspace

    @Environment(\.style) private var style
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.placeNavigation) private var placeNavigation
    @State private var selectedVersion: Int?
    @State private var loadedRevision: PageRevision?
    @State private var isLoadingVersion = false
    @State private var versionProblem: String?
    @State private var titleChunks: [PageDiff.Chunk] = []
    @State private var contentChunks: [PageDiff.Chunk] = []
    @State private var restoreProblem: String?
    @State private var isRestoring = false
    @State private var lastLoadedAt: Date?

    private var library: PagesModel {
        workspace.session.pageLibrary
    }

    private var editor: PageEditor {
        workspace.session.pageEditor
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

    var body: some View {
        ScreenFrame(
            title: headerTitle,
            surface: .plane,
            leading: AnyView(leadingButton)
        ) {
            if let selectedVersion {
                revisionContent(version: selectedVersion)
            } else {
                listContent
            }
        }
        .task(id: pageId) {
            await loadHistory()
        }
    }

    @MainActor
    private func loadHistory() async {
        if library.detail?.id != pageId {
            await library.loadDetail(id: pageId)
        }
        await library.loadRevisions(pageId: pageId)
        if library.revisionsProblem == nil {
            lastLoadedAt = Date()
        }
    }

    private var headerTitle: String {
        if let selectedVersion {
            return "Version \(selectedVersion)"
        }
        return "History"
    }

    @ViewBuilder
    private var leadingButton: some View {
        if selectedVersion != nil {
            RoundAction(
                symbol: .back,
                label: "Back to history",
                surface: .plane
            ) {
                backToList()
            }
        } else {
            RoundAction(
                symbol: placeNavigation.canPop ? .back : .close,
                label: placeNavigation.canPop ? "Back" : "Close",
                surface: .plane
            ) {
                if placeNavigation.canPop {
                    placeNavigation.pop()
                } else {
                    placeNavigation.close()
                }
            }
        }
    }

    @ViewBuilder
    private var listContent: some View {
        if library.isLoadingRevisions && library.revisions.isEmpty {
            VStack {
                DelayedWorkRing()
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.top, 80)
        } else if let problem = library.revisionsProblem, library.revisions.isEmpty {
            if ConnectionCopy.isUnreachable(text: problem) {
                StateNote(kind: .offline, retry: reloadHistory)
                    .fillsPage()
            } else {
                StateNote(
                    kind: .error(message: ConnectionCopy.message(text: problem)),
                    retry: reloadHistory
                )
            }
        } else if library.revisions.isEmpty {
            StateNote(
                kind: .empty(
                    title: "No versions yet.",
                    message: "Changes to this page will appear here."
                )
            )
        } else {
            VStack(spacing: 0) {
                if let problem = library.revisionsProblem {
                    if ConnectionCopy.isUnreachable(text: problem) {
                        StateNote(kind: .offline, retry: reloadHistory)
                    } else {
                        StateNote(
                            kind: .inline(
                                message: "Can't update.",
                                lastChecked: lastLoadedAt.map(ConnectionCopy.timeText)
                            ),
                            retry: reloadHistory
                        )
                    }
                }
                revisionList
            }
        }
    }

    private var revisionList: some View {
        let groups = PageHistory.groups(revisions: library.revisions)
        return List {
            ForEach(groups) { group in
                GroupLabel(title: group.title)
                    .padding(.horizontal, GeometryTokens.textEdge)
                    .listRowInsets(EdgeInsets())
                    .listRowSeparator(.hidden)
                    .listRowBackground(style.plane.color)
                ForEach(group.revisions) { revision in
                    revisionRow(revision)
                        .listRowInsets(EdgeInsets())
                        .listRowSeparator(.hidden)
                        .listRowBackground(style.plane.color)
                }
            }
            if library.hasMoreRevisions {
                showOlderRow
                    .listRowInsets(EdgeInsets())
                    .listRowSeparator(.hidden)
                    .listRowBackground(style.plane.color)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(style.plane.color)
    }

    private func revisionRow(_ revision: PageRevisionListItem) -> some View {
        let isCurrent = revision.version == currentVersion
        return BrowseRow(
            twoLines: true,
            action: {
                openVersion(revision.version)
            }
        ) {
            HStack(alignment: .center, spacing: Spacing.sm) {
                VStack(alignment: .leading, spacing: GeometryTokens.titleToSecond) {
                    Text(PageHistory.timeText(for: revision.createdAt))
                        .font(TypeStyle.body)
                        .foregroundStyle(style.ink.color)
                    Text(PageHistory.byline(author: revision.author, version: revision.version))
                        .font(TypeStyle.second)
                        .foregroundStyle(style.quiet.color)
                }
                Spacer(minLength: Spacing.xs)
                if isCurrent {
                    Text("Current")
                        .font(TypeStyle.second)
                        .foregroundStyle(style.quiet.color)
                }
            }
            .padding(.horizontal, GeometryTokens.textEdge)
            .padding(.vertical, Spacing.xs)
            .frame(minHeight: GeometryTokens.rowTwoLines, alignment: .center)
        }
        .accessibilityElement(children: .combine)
    }

    private var showOlderRow: some View {
        Button {
            Task { @MainActor in
                await library.loadOlderRevisions()
            }
        } label: {
            HStack(spacing: Spacing.xs) {
                if library.isLoadingRevisions {
                    WorkRing()
                }
                Text("Show older versions")
                    .font(TypeStyle.title)
                    .foregroundStyle(style.link.color)
            }
            .frame(maxWidth: .infinity, minHeight: GeometryTokens.minimumTouch)
            .contentShape(Rectangle())
        }
        .buttonStyle(PlainFocusButtonStyle(shape: .row))
        .disabled(library.isLoadingRevisions)
        .padding(.horizontal, GeometryTokens.textEdge)
        .padding(.vertical, Spacing.xs)
    }

    @ViewBuilder
    private func revisionContent(version: Int) -> some View {
        if isLoadingVersion && loadedRevision == nil {
            VStack {
                DelayedWorkRing()
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.top, 80)
        } else if let versionProblem, loadedRevision == nil {
            if ConnectionCopy.isUnreachable(text: versionProblem) {
                StateNote(
                    kind: .offline,
                    retry: {
                        Task { @MainActor in
                            await loadRevision(version)
                        }
                    }
                )
                .fillsPage()
            } else {
                StateNote(
                    kind: .error(message: ConnectionCopy.message(text: versionProblem)),
                    retry: {
                        Task { @MainActor in
                            await loadRevision(version)
                        }
                    }
                )
            }
        } else if let revision = loadedRevision, revision.item.version == version {
            revisionDetail(revision)
        } else {
            VStack {
                DelayedWorkRing()
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.top, 80)
        }
    }

    private func revisionDetail(_ revision: PageRevision) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Spacing.md) {
                Text(revision.item.title)
                    .font(TypeStyle.docTitle)
                    .foregroundStyle(style.ink.color)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                Text("\(PageHistory.byline(author: revision.item.author, version: revision.item.version)) · \(PageHistory.timeText(for: revision.item.createdAt))")
                    .font(TypeStyle.meta)
                    .foregroundStyle(style.quiet.color)
                if let current = currentRecord, revision.item.version != current.item.version {
                    Text("Comes back and goes away show what restoring this version changes.")
                        .font(TypeStyle.second)
                        .foregroundStyle(style.quiet.color)
                        .fixedSize(horizontal: false, vertical: true)
                    if !titleChunks.isEmpty {
                        PageHistoryDiffView(
                            chunks: titleChunks,
                            isMarkdown: false
                        )
                    }
                    PageHistoryDiffView(
                        chunks: contentChunks,
                        isMarkdown: revision.item.contentType == .markdown
                    )
                } else {
                    ReadingText(
                        text: revision.content,
                        isPlainText: revision.item.contentType != .markdown
                    )
                }
                if let problem = restoreProblem ?? editor.problem {
                    Text(ConnectionCopy.message(text: problem))
                        .font(TypeStyle.second)
                        .foregroundStyle(style.danger.color)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityLabel("Error: \(ConnectionCopy.message(text: problem))")
                }
                if let current = currentRecord, revision.item.version != current.item.version {
                    CommitAction(
                        title: "Restore this version",
                        role: .primary,
                        isEnabled: !isRestoring && !editor.isSaving,
                        isBusy: isRestoring
                    ) {
                        restore(revision, current: current)
                    }
                    .padding(.top, Spacing.xs)
                }
            }
            .padding(.horizontal, GeometryTokens.textEdge)
            .padding(.top, Spacing.lg)
            .padding(.bottom, Spacing.xl)
            .readingColumn()
        }
    }

    private func openVersion(_ version: Int) {
        selectedVersion = version
        loadedRevision = nil
        isLoadingVersion = false
        versionProblem = nil
        restoreProblem = nil
        titleChunks = []
        contentChunks = []
        Task { @MainActor in
            await loadRevision(version)
        }
    }

    private func backToList() {
        selectedVersion = nil
        loadedRevision = nil
        isLoadingVersion = false
        versionProblem = nil
        restoreProblem = nil
        titleChunks = []
        contentChunks = []
        Task { @MainActor in
            await library.loadRevisions(pageId: pageId)
        }
    }

    @MainActor
    private func loadRevision(_ version: Int) async {
        isLoadingVersion = true
        versionProblem = nil
        loadedRevision = nil
        restoreProblem = nil
        let revision = await library.revision(pageId: pageId, version: version)
        guard !Task.isCancelled, selectedVersion == version else {
            return
        }
        isLoadingVersion = false
        if let revision {
            loadedRevision = revision
            versionProblem = nil
            prepareDiff(for: revision)
        } else {
            versionProblem = library.revisionsProblem ?? "That version could not be read."
        }
    }

    private func prepareDiff(for revision: PageRevision) {
        guard let current = currentRecord else {
            titleChunks = []
            contentChunks = []
            return
        }
        titleChunks = current.item.title == revision.item.title
            ? []
            : PageDiff.chunks(from: current.item.title, to: revision.item.title)
        contentChunks = PageDiff.chunks(from: current.content, to: revision.content)
    }

    private func restore(_ revision: PageRevision, current: PageRecord) {
        guard !isRestoring, !editor.isSaving else {
            return
        }
        restoreProblem = nil
        isRestoring = true
        Task { @MainActor in
            let restored = await editor.restore(revision, current: current)
            isRestoring = false
            if restored {
                workspace.dirtyForms.refresh()
                placeNavigation.finish()
            } else {
                restoreProblem = editor.problem ?? "That didn't work. Try again."
            }
        }
    }

    private func reloadHistory() {
        Task { @MainActor in
            if library.detail?.id != pageId {
                await library.loadDetail(id: pageId)
            }
            await library.loadRevisions(pageId: pageId)
            if library.revisionsProblem == nil {
                lastLoadedAt = Date()
            }
        }
    }
}

private struct PageHistoryDiffView: View {
    let chunks: [PageDiff.Chunk]
    let isMarkdown: Bool

    @Environment(\.style) private var style

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.sm) {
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
            VStack(alignment: .leading, spacing: Spacing.xxs) {
                Text("Comes back")
                    .font(TypeStyle.label)
                    .foregroundStyle(style.link.color)
                content(text: chunk.text)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Comes back: \(chunk.text)")
        case .goes:
            VStack(alignment: .leading, spacing: Spacing.xxs) {
                Text("Goes away")
                    .font(TypeStyle.label)
                    .foregroundStyle(style.quiet.color)
                Text(verbatim: chunk.text)
                    .font(isMarkdown ? TypeStyle.reading : TypeStyle.body)
                    .strikethrough(true, color: style.quiet.color)
                    .foregroundStyle(style.quiet.color)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Goes away: \(chunk.text)")
        }
    }

    @ViewBuilder
    private func content(text: String) -> some View {
        if isMarkdown {
            ReadingText(text: text)
        } else {
            Text(verbatim: text)
                .font(TypeStyle.reading)
                .foregroundStyle(style.ink.color)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
