import CoreGraphics
import Foundation
import SwiftUI
import TapsCore

struct PagesScreen: View {
    let workspace: Workspace

    @Environment(\.style) private var style
    @State private var searchText = ""
    @State private var searchTask: Task<Void, Never>?
    @State private var isSearchFocused = false
    @State private var lastLoadedAt: Date?

    private var library: PagesModel {
        workspace.session.pageLibrary
    }

    private var trimmedSearch: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var groups: [PageListGroup] {
        PageListSections.groups(library.items)
    }

    var body: some View {
        GeometryReader { proxy in
            let reserve = workspace.screenMetrics.bottomReserve(
                isInnerPage: workspace.router.isInnerPage
            )
            ScreenFrame(
                title: "Pages",
                surface: .canvas,
                leading: AnyView(
                    DrawerButton(workspace: workspace, tab: .pages)
                ),
                trailing: AnyView(
                    RoundAction(
                        symbol: .create,
                        label: "New page",
                        surface: .canvas
                    ) {
                        workspace.router.presentSheet(.pageEditor(pageId: nil))
                    }
                )
            ) {
                VStack(spacing: 0) {
                    content
                    bottomControls(
                        reserve: reserve,
                        availableHeight: max(160, proxy.size.height - 160)
                    )
                }
                .background(style.canvas.color)
            }
        }
        .task(id: "pages-initial-load") {
            await loadIfNeeded()
        }
        .onAppear {
            if searchText != library.query {
                searchText = library.query
            }
        }
        .onChange(of: library.isLoading) { _, isLoading in
            if !isLoading, library.hasLoaded, library.problem == nil {
                lastLoadedAt = Date()
            }
        }
        .onDisappear {
            searchTask?.cancel()
            searchTask = nil
        }
    }

    @ViewBuilder
    private var content: some View {
        if library.items.isEmpty && (library.isLoading || !library.hasLoaded) && library.problem == nil {
            VStack {
                DelayedWorkRing()
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.top, 80)
        } else if library.items.isEmpty {
            if let problem = library.problem {
                if ConnectionCopy.isUnreachable(problem) {
                    StateNote(
                        kind: .offline,
                        retry: retryLoad
                    )
                    .fillsPage()
                } else {
                    StateNote(
                        kind: .error(message: ConnectionCopy.message(problem)),
                        retry: retryLoad
                    )
                }
            } else if !trimmedSearch.isEmpty {
                noResultsView
            } else {
                StateNote(
                    kind: .empty(
                        title: "No pages yet.",
                        message: "Ask Taps to write a report or a list, and it appears here."
                    )
                )
            }
        } else {
            VStack(spacing: 0) {
                if let problem = library.problem {
                    if ConnectionCopy.isUnreachable(problem) {
                        StateNote(kind: .offline, retry: retryLoad)
                    } else {
                        StateNote(
                            kind: .inline(
                                message: "Can't update.",
                                lastChecked: lastLoadedAt.map(ConnectionCopy.timeText)
                            ),
                            retry: retryLoad
                        )
                    }
                }
                pageList
            }
        }
    }

    private var noResultsView: some View {
        Text("Nothing found for “\(trimmedSearch)”.")
            .font(TypeStyle.heading)
            .foregroundStyle(style.ink.color)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: GeometryTokens.readingMaxWidth)
            .padding(.horizontal, GeometryTokens.textEdge)
            .padding(.top, 80)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private var pageList: some View {
        List {
            ForEach(groups) { group in
                GroupLabel(title: group.group.title)
                    .padding(.horizontal, GeometryTokens.textEdge)
                    .listRowInsets(EdgeInsets())
                    .listRowSeparator(.hidden)
                    .listRowBackground(style.canvas.color)
                ForEach(group.pages) { page in
                    pageRow(page)
                        .listRowInsets(EdgeInsets())
                        .listRowSeparator(.hidden)
                        .listRowBackground(style.canvas.color)
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(style.canvas.color)
    }

    private func pageRow(_ page: PageListItem) -> some View {
        let selected = workspace.router.currentRoute(for: .pages) == .page(id: page.id)
        return BrowseRow(
            twoLines: true,
            action: {
                workspace.openDetailRoute(.page(id: page.id), in: .pages)
            }
        ) {
            RowLabel(
                title: page.title,
                second: page.summary,
                time: PageListSections.timeText(for: page.updatedAt)
            )
            .padding(.horizontal, GeometryTokens.textEdge)
            .padding(.vertical, Spacing.xs)
            .frame(minHeight: GeometryTokens.rowTwoLines, alignment: .center)
        }
        .background {
            if selected {
                TokenShape(spec: ContinuousShapeSpec(radius: Radius.row))
                    .fill(style.selected.color)
                    .padding(.horizontal, Spacing.xs)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func bottomControls(
        reserve: CGFloat,
        availableHeight: CGFloat
    ) -> some View {
        VStack(alignment: .leading, spacing: Spacing.xs) {
            BottomField(
                text: $searchText,
                variant: .search(placeholder: "Search pages"),
                isFocused: $isSearchFocused,
                surface: .canvas,
                availableHeight: availableHeight,
                onClear: {
                    searchTask?.cancel()
                    searchText = ""
                }
            )
        }
        .padding(.horizontal, GeometryTokens.containerEdge)
        .padding(.bottom, reserve > 0 ? reserve : Spacing.xs)
        .onChange(of: searchText) { _, newValue in
            scheduleSearch(newValue)
        }
    }

    private func scheduleSearch(_ text: String) {
        searchTask?.cancel()
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed == library.query {
            return
        }
        searchTask = Task { @MainActor in
            if !trimmed.isEmpty || !library.query.isEmpty {
                try? await Task.sleep(nanoseconds: 250_000_000)
            }
            guard !Task.isCancelled else {
                return
            }
            await library.search(trimmed)
        }
    }

    @MainActor
    private func loadIfNeeded() async {
        if !library.hasLoaded {
            await library.load()
        }
    }

    private func retryLoad() {
        Task { @MainActor in
            await library.load()
        }
    }

}

struct PageReader: View {
    let pageId: String
    let workspace: Workspace

    @Environment(\.style) private var style
    @State private var confirmDelete = false
    @State private var actionProblem: String?
    @State private var isDeleting = false
    @State private var lastLoadedAt: Date?

    private var library: PagesModel {
        workspace.session.pageLibrary
    }

    private var record: PageRecord? {
        guard let detail = library.detail, detail.id == pageId else {
            return nil
        }
        return detail
    }

    private var hidesBack: Bool {
        workspace.isSplitFirstDetail(tab: .pages, route: .page(id: pageId))
    }

    var body: some View {
        ScreenFrame(
            title: "Page",
            surface: .canvas,
            leading: hidesBack
                ? nil
                : AnyView(
                    RoundAction(
                        symbol: .back,
                        label: "Back",
                        surface: .canvas
                    ) {
                        _ = workspace.router.pop(in: .pages)
                    }
                ),
            trailing: AnyView(moreMenu)
        ) {
            content
        }
        .task(id: pageId) {
            await loadDetail()
        }
        .deleteConfirmation(
            isPresented: $confirmDelete,
            name: record?.item.title ?? "page",
            whatIsLost: "The page and its history are deleted."
        ) {
            deletePage()
        }
    }

    private var moreMenu: some View {
        Menu {
            if let record {
                Button("Edit") {
                    workspace.router.presentSheet(.pageEditor(pageId: record.id))
                }
                Button("Ask Taps to change it") {
                    askTaps(record)
                }
                Button("History") {
                    workspace.router.presentSheet(.pageHistory(pageId: record.id))
                }
                Button("Export") {
                    workspace.router.presentSheet(
                        .localPreview(.pageExport(pageId: record.id))
                    )
                }
                Divider()
                Button("Delete", role: .destructive) {
                    actionProblem = nil
                    confirmDelete = true
                }
            }
        } label: {
            RoundMenuLabel(
                symbol: .more,
                label: "More page actions",
                surface: .canvas
            )
        }
        .disabled(record == nil || isDeleting)
    }

    @ViewBuilder
    private var content: some View {
        if let record {
            VStack(spacing: 0) {
                if let problem = library.detailProblem {
                    detailProblemNote(problem)
                }
                reader(record)
            }
        } else if library.isLoadingDetail {
            VStack {
                DelayedWorkRing()
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.top, 80)
        } else if let problem = library.detailProblem {
            if ConnectionCopy.isUnreachable(problem) {
                StateNote(kind: .offline, retry: reload)
                    .fillsPage()
            } else {
                StateNote(
                    kind: .error(message: ConnectionCopy.message(problem)),
                    retry: reload
                )
            }
        } else {
            StateNote(
                kind: .error(message: "That page no longer exists."),
                retry: reload
            )
        }
    }

    @ViewBuilder
    private func detailProblemNote(_ problem: ConnectionProblem) -> some View {
        if ConnectionCopy.isUnreachable(problem) {
            StateNote(kind: .offline, retry: reload)
        } else {
            StateNote(
                kind: .inline(
                    message: "Can't update.",
                    lastChecked: lastLoadedAt.map(ConnectionCopy.timeText)
                ),
                retry: reload
            )
        }
    }

    @MainActor
    private func loadDetail() async {
        await library.loadDetail(id: pageId)
        guard !Task.isCancelled else {
            return
        }
        if library.detailProblem == nil, record != nil {
            lastLoadedAt = Date()
        }
    }

    private func reader(_ record: PageRecord) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Spacing.sm) {
                if let actionProblem {
                    Text(actionProblem)
                        .font(TypeStyle.second)
                        .foregroundStyle(style.danger.color)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityLabel("Error: \(actionProblem)")
                }
                if isDeleting {
                    HStack(spacing: Spacing.xs) {
                        WorkRing()
                        Text("Deleting")
                            .font(TypeStyle.second)
                            .foregroundStyle(style.quiet.color)
                    }
                }
                Text(record.item.title)
                    .font(TypeStyle.docTitle)
                    .foregroundStyle(style.ink.color)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                Text(PageListSections.editedText(for: record.item.updatedAt))
                    .font(TypeStyle.meta)
                    .foregroundStyle(style.quiet.color)
                ReadingText(
                    text: displayedContent(record),
                    isPlainText: record.item.contentType != .markdown
                )
                .padding(.top, Spacing.xs)
            }
            .padding(.horizontal, GeometryTokens.textEdge)
            .padding(.top, Spacing.lg)
            .padding(.bottom, Spacing.xl)
            .readingColumn()
        }
    }

    private func displayedContent(_ record: PageRecord) -> String {
        guard record.item.contentType == .markdown else {
            return record.content
        }
        let lines = record.content.split(separator: "\n", omittingEmptySubsequences: false)
        guard let first = lines.first else {
            return record.content
        }
        let firstText = first.trimmingCharacters(in: .whitespaces)
        let hashes = firstText.prefix(while: { $0 == "#" }).count
        guard hashes > 0, hashes <= 6 else {
            return record.content
        }
        let heading = firstText.dropFirst(hashes).trimmingCharacters(in: .whitespaces)
        guard heading == record.item.title.trimmingCharacters(in: .whitespacesAndNewlines) else {
            return record.content
        }
        var rest = Array(lines.dropFirst())
        while let firstLine = rest.first, firstLine.trimmingCharacters(in: .whitespaces).isEmpty {
            rest.removeFirst()
        }
        return rest.map(String.init).joined(separator: "\n")
    }

    private func askTaps(_ record: PageRecord) {
        workspace.session.mainChat.prepareDraft("Change the page “\(record.item.title)”.")
        workspace.router.openChat(.main)
        workspace.chrome?.scrollRequest = .chatNewest
    }

    private func deletePage() {
        guard !isDeleting else {
            return
        }
        actionProblem = nil
        isDeleting = true
        Task { @MainActor in
            let deleted = await library.delete(id: pageId)
            isDeleting = false
            if deleted {
                _ = workspace.router.pop(in: .pages)
            } else {
                actionProblem = library.actionProblem
                    ?? "The page couldn't be deleted. Try again."
            }
        }
    }

    private func reload() {
        actionProblem = nil
        Task { @MainActor in
            await loadDetail()
        }
    }
}
