import CoreGraphics
import Foundation
import SwiftUI
import TapsCore

struct SearchScreen: View {
    let workspace: Workspace

    @Environment(\.style) private var style
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.placeNavigation) private var placeNavigation
    @State private var isSearchFocused = false
    @State private var localProblem: String?
    @State private var lastLoadedGroups: [SearchDisplayGroup] = []
    @State private var lastLoadedQuery = ""
    @State private var lastLoadedAt: Date?

    private var search: SearchModel {
        workspace.session.search
    }

    private var trimmedQuery: String {
        search.query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var queryBinding: Binding<String> {
        Binding(
            get: { search.query },
            set: { value in
                localProblem = nil
                search.updateQuery(value)
            }
        )
    }

    var body: some View {
        ScreenFrame(
            title: "Search",
            surface: placeNavigation.surface,
            leading: AnyView(closeButton)
        ) {
            VStack(spacing: 0) {
                if let localProblem {
                    Text(localProblem)
                        .font(TypeStyle.second)
                        .foregroundStyle(style.danger.color)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityLabel("Error: \(localProblem)")
                        .padding(.horizontal, GeometryTokens.textEdge)
                        .padding(.vertical, Spacing.xs)
                        .readingColumn()
                }
                content
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                bottomControls
            }
            .background(style.surface(placeNavigation.surface).color)
        }
        .onAppear {
            syncCacheFromPhase()
            isSearchFocused = true
        }
        .task {
            await Task.yield()
            await MainActor.run {
                if !Task.isCancelled {
                    isSearchFocused = true
                }
            }
        }
        .onChange(of: search.phase) { _, phase in
            if case .loaded = phase {
                let query = trimmedQuery
                lastLoadedGroups = SearchSections.groups(from: search.groups)
                lastLoadedQuery = query
                lastLoadedAt = Date()
            }
        }
        .onChange(of: search.query) { _, newQuery in
            let trimmed = newQuery.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                lastLoadedGroups = []
                lastLoadedQuery = ""
            }
        }
    }

    private var closeButton: some View {
        RoundAction(
            symbol: .close,
            label: "Close",
            surface: placeNavigation.actionSurface
        ) {
            placeNavigation.close()
        }
    }

    @ViewBuilder
    private var content: some View {
        if trimmedQuery.isEmpty {
            emptyPrompt
        } else if case .failed(let problem) = search.phase {
            if lastLoadedGroups.isEmpty {
                if ConnectionCopy.isUnreachable(problem) {
                    StateNote(
                        kind: .offline,
                        retry: {
                            search.retry()
                        }
                    )
                    .fillsPage()
                } else {
                    StateNote(
                        kind: .error(message: ConnectionCopy.message(problem)),
                        retry: {
                            search.retry()
                        }
                    )
                }
            } else {
                VStack(spacing: 0) {
                    if ConnectionCopy.isUnreachable(problem) {
                        StateNote(
                            kind: .offline,
                            retry: {
                                search.retry()
                            }
                        )
                    } else {
                        StateNote(
                            kind: .inline(
                                message: "Can't update.",
                                lastChecked: lastLoadedAt.map(ConnectionCopy.timeText)
                            ),
                            retry: {
                                search.retry()
                            }
                        )
                    }
                    resultList(lastLoadedGroups)
                }
            }
        } else if lastLoadedQuery == trimmedQuery, !lastLoadedGroups.isEmpty {
            resultList(lastLoadedGroups)
        } else if lastLoadedQuery == trimmedQuery, case .loaded = search.phase {
            noResultsView
        } else if !lastLoadedGroups.isEmpty {
            resultList(lastLoadedGroups)
        } else {
            loadingView
        }
    }

    private var loadingView: some View {
        VStack {
            DelayedWorkRing()
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.top, 80)
    }

    private var emptyPrompt: some View {
        Text("Search chats, tasks, pages and memories.")
            .font(TypeStyle.second)
            .foregroundStyle(style.quiet.color)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: GeometryTokens.readingMaxWidth)
            .padding(.horizontal, GeometryTokens.textEdge)
            .padding(.top, 80)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private var noResultsView: some View {
        Text("Nothing found for “\(trimmedQuery)”.")
            .font(TypeStyle.heading)
            .foregroundStyle(style.ink.color)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: GeometryTokens.readingMaxWidth)
            .padding(.horizontal, GeometryTokens.textEdge)
            .padding(.top, 80)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private func resultList(_ groups: [SearchDisplayGroup]) -> some View {
        List {
            ForEach(groups) { group in
                GroupLabel(title: group.title)
                    .padding(.horizontal, GeometryTokens.textEdge)
                    .listRowInsets(EdgeInsets())
                    .listRowSeparator(.hidden)
                    .listRowBackground(style.surface(placeNavigation.surface).color)
                ForEach(group.items) { result in
                    resultRow(result)
                        .listRowInsets(EdgeInsets())
                        .listRowSeparator(.hidden)
                        .listRowBackground(style.surface(placeNavigation.surface).color)
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(style.surface(placeNavigation.surface).color)
    }

    private func resultRow(_ result: SearchResult) -> some View {
        BrowseRow(
            twoLines: true,
            action: {
                open(result)
            }
        ) {
            RowLabel(
                title: result.displayTitle,
                second: result.snippet
            )
            .padding(.horizontal, GeometryTokens.textEdge)
            .padding(.vertical, Spacing.xs)
            .frame(minHeight: GeometryTokens.rowTwoLines, alignment: .center)
            .readingColumn()
        }
        .accessibilityElement(children: .combine)
    }

    private var bottomControls: some View {
        BottomField(
            text: queryBinding,
            variant: .search(placeholder: "Search"),
            isFocused: $isSearchFocused,
            surface: placeNavigation.surface,
            onClear: {
                localProblem = nil
                lastLoadedGroups = []
                lastLoadedQuery = ""
                search.clear()
            }
        )
        .padding(.horizontal, GeometryTokens.containerEdge)
        .padding(.bottom, Spacing.xs)
        .padding(.top, Spacing.xs)
    }

    private func syncCacheFromPhase() {
        guard !trimmedQuery.isEmpty,
              case .loaded = search.phase else {
            return
        }
        lastLoadedGroups = SearchSections.groups(from: search.groups)
        lastLoadedQuery = trimmedQuery
    }

    private func open(_ result: SearchResult) {
        localProblem = nil
        let mainChatId = workspace.session.mainChat.chat?.id
            ?? workspace.session.assistant.mainChat.id
        let destination: PendingDestination
        switch result.type {
        case .chat:
            let chatId = result.chatId ?? result.id
            let place: ChatPlace = chatId == mainChatId
                ? .main
                : .side(id: chatId)
            destination = .chat(place)
        case .message:
            guard let chatId = result.chatId else {
                localProblem = "The original message is gone."
                return
            }
            let messageId = result.messageId ?? result.id
            let place: ChatPlace = chatId == mainChatId
                ? .main
                : .side(id: chatId)
            destination = .chatMessage(
                place: place,
                chatId: chatId,
                messageId: messageId
            )
        case .page:
            let pageId = result.pageId ?? result.id
            destination = .route(tab: .pages, route: .page(id: pageId))
        case .task:
            let taskId = result.taskId ?? result.id
            destination = .route(tab: .tasks, route: .task(id: taskId))
        case .memory:
            let memoryId = result.memoryId ?? result.id
            destination = .sheet(.memoryDetail(id: memoryId))
        }
        workspace.leave(.main) {
            self.workspace.chrome?.wideDestination = nil
            self.workspace.chrome?.isDrawerOpen = false
            _ = self.workspace.router.openFromSheet(destination)
        }
    }
}
