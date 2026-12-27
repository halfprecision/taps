import Foundation
import TapsCore
import SwiftUI

struct SearchOverlay: View {
    let app: AppModel
    let session: SessionModel

    @State private var selectedMemory: SearchResult?
    @FocusState private var searchFocused: Bool

    private var search: SearchModel {
        session.search
    }

    private var trimmedQuery: String {
        search.query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var searchBinding: Binding<String> {
        Binding(
            get: { search.query },
            set: { search.updateQuery($0) }
        )
    }

    var body: some View {
        ZStack {
            Palette.background.color
                .opacity(0.6)
                .ignoresSafeArea()
                .onTapGesture {
                    close()
                }
                .accessibilityHidden(true)
            card
                .frame(maxWidth: 480)
                .padding(.horizontal, Metrics.controlMargin)
        }
        .onKeyPress(.escape) {
            close()
            return .handled
        }
        .onDisappear {
            search.clear()
        }
        .sheet(item: $selectedMemory) { memory in
            MemoryPreviewSheet(memory: memory, app: app)
        }
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 16, weight: .regular))
                    .foregroundStyle(Palette.textSecondary.color)
                    .accessibilityHidden(true)
                TextField(
                    "Search chats, pages, tasks, memories",
                    text: searchBinding,
                    prompt: Text("Search chats, pages, tasks, memories")
                        .foregroundStyle(Palette.textHint.color)
                )
                .font(TypeToken.body.font)
                .foregroundStyle(Palette.textPrimary.color)
                .tint(Palette.action.color)
                .textFieldStyle(.plain)
                .focused($searchFocused)
                .accessibilityLabel("Search chats, pages, tasks, memories")
                RoundButton(
                    systemName: "xmark",
                    label: "Close",
                    fill: Palette.surfaceRaised.color,
                    action: {
                        close()
                    }
                )
            }
            .padding(.leading, 14)
            .frame(minHeight: 48)
            .background(
                Palette.surfaceRaised.color,
                in: RoundedRectangle(cornerRadius: 24, style: .continuous)
            )
            if trimmedQuery.isEmpty {
                Text("Search across chats, messages, pages, tasks, and memories.")
                    .font(TypeToken.secondary.font)
                    .foregroundStyle(Palette.textHint.color)
                    .padding(.horizontal, 4)
            } else {
                CardSeparator()
                ScrollView {
                    SearchResultsList(search: search, onSelect: handleResult)
                }
                .dismissesKeyboardOnScroll()
                .frame(maxHeight: 360)
            }
        }
        .padding(16)
        .background(
            Palette.surface.color,
            in: RoundedRectangle(cornerRadius: 24, style: .continuous)
        )
        .onAppear {
            searchFocused = true
        }
    }

    private func handleResult(_ result: SearchResult) {
        let mainChatId = session.assistant.mainChat.id
        if result.type == .memory {
            SearchNavigation.dispatch(
                result: result,
                navigation: app.navigation,
                mainChatId: mainChatId,
                onShowMemory: { memory in
                    selectedMemory = memory
                }
            )
            return
        }
        SearchNavigation.dispatch(
            result: result,
            navigation: app.navigation,
            mainChatId: mainChatId,
            onShowMemory: { _ in }
        )
        close()
    }

    private func close() {
        search.clear()
        app.navigation.closeOverlay()
    }
}

private extension View {
    @MainActor
    @ViewBuilder
    func dismissesKeyboardOnScroll() -> some View {
        #if os(iOS)
        self.scrollDismissesKeyboard(.interactively)
        #else
        self
        #endif
    }
}
