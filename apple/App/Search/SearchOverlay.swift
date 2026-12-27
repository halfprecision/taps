import Foundation
import TapsCore
import SwiftUI

struct SearchOverlay: View {
    let app: AppModel
    let session: SessionModel

    @State private var query = ""
    @FocusState private var searchFocused: Bool

    private struct Item: Identifiable {
        let id: String
        let title: String
        let isMain: Bool
    }

    var body: some View {
        ZStack {
            Palette.background.color
                .opacity(0.6)
                .ignoresSafeArea()
                .onTapGesture {
                    app.navigation.closeOverlay()
                }
                .accessibilityHidden(true)
            card
                .frame(maxWidth: 480)
                .padding(.horizontal, Metrics.controlMargin)
        }
        .onKeyPress(.escape) {
            app.navigation.closeOverlay()
            return .handled
        }
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 16, weight: .regular))
                    .foregroundStyle(Palette.textSecondary.color)
                TextField(
                    "Search chats",
                    text: $query,
                    prompt: Text("Search chats")
                        .foregroundStyle(Palette.textHint.color)
                )
                .font(TypeToken.body.font)
                .foregroundStyle(Palette.textPrimary.color)
                .tint(Palette.action.color)
                .textFieldStyle(.plain)
                .focused($searchFocused)
                .accessibilityLabel("Search chats")
                RoundButton(
                    systemName: "xmark",
                    label: "Close",
                    fill: Palette.surfaceRaised.color,
                    action: {
                        app.navigation.closeOverlay()
                    }
                )
            }
            .padding(.leading, 14)
            .frame(minHeight: 48)
            .background(
                Palette.surfaceRaised.color,
                in: RoundedRectangle(cornerRadius: 24, style: .continuous)
            )
            Text("Looks in chat titles only.")
                .font(TypeToken.secondary.font)
                .foregroundStyle(Palette.textHint.color)
            if !filteredItems.isEmpty {
                CardSeparator()
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(filteredItems) { item in
                            Button {
                                open(item)
                            } label: {
                                Text(item.title)
                                    .font(TypeToken.body.font)
                                    .foregroundStyle(Palette.textPrimary.color)
                                    .lineLimit(1)
                                    .padding(.vertical, 12)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .dismissesKeyboardOnScroll()
                .frame(maxHeight: 320)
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

    private var allItems: [Item] {
        let main = session.assistant.mainChat
        var items: [Item] = [
            Item(id: main.id, title: main.displayTitle, isMain: true)
        ]
        for chat in session.sideChats {
            items.append(Item(id: chat.id, title: chat.displayTitle, isMain: false))
        }
        return items
    }

    private var filteredItems: [Item] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return allItems
        }
        let needle = folded(trimmed)
        return allItems.filter { folded($0.title).contains(needle) }
    }

    private func folded(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
    }

    private func open(_ item: Item) {
        if item.isMain {
            app.navigation.openMainChat()
        } else {
            app.navigation.openSideChat(id: item.id)
        }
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
