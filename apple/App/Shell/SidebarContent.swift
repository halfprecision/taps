import Foundation
import SwiftUI
import TapsCore

struct SidebarContent: View {
    let app: AppModel
    let session: SessionModel
    let showsSections: Bool
    let showsMainRows: Bool
    let showsShortcuts: Bool
    let isMacLayout: Bool
    let isPhoneLayout: Bool
    let topPadding: CGFloat
    let onNavigate: () -> Void

    #if os(macOS)
    @Environment(\.openSettings) private var openSettings
    #endif

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            searchBar
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 4) {
                    if isSearching {
                        SearchResultsList(search: session.search, onSelect: handleResult)
                    } else {
                        if showsSections {
                            ForEach(AppSection.allCases) { section in
                                let selected = !app.navigation.isShowingMemory
                                    && app.navigation.section == section
                                rowButton(
                                    title: section.title,
                                    symbol: sectionSymbolName(for: section, selected: selected),
                                    selected: selected,
                                    showsDot: section == .tasks && session.pendingDecision != nil,
                                    shortcut: shortcutHint(for: section)
                                ) {
                                    app.navigation.select(section)
                                    onNavigate()
                                }
                            }
                            rowButton(
                                title: "Memory",
                                symbol: app.navigation.isShowingMemory ? "brain.fill" : "brain",
                                selected: app.navigation.isShowingMemory,
                                showsDot: false,
                                shortcut: showsShortcuts ? "5" : nil
                            ) {
                                app.navigation.openMemory()
                                onNavigate()
                            }
                        } else if showsMainRows {
                            rowButton(
                                title: "Main chat",
                                symbol: "bubble.left",
                                selected: app.navigation.section == .chat
                                    && app.navigation.chatPlace == .main
                                    && !app.navigation.isShowingMemory,
                                large: isPhoneLayout
                            ) {
                                app.navigation.openMainChat()
                                onNavigate()
                            }
                            if session.pendingDecision != nil {
                                rowButton(
                                    title: "Needs you",
                                    symbol: "checkmark.circle",
                                    selected: false,
                                    showsDot: true,
                                    large: isPhoneLayout
                                ) {
                                    app.navigation.select(.tasks)
                                    onNavigate()
                                }
                            }
                            rowButton(
                                title: "Memory",
                                symbol: "brain",
                                selected: app.navigation.isShowingMemory,
                                showsDot: false,
                                large: isPhoneLayout
                            ) {
                                app.navigation.openMemory()
                                onNavigate()
                            }
                        }
                        recentSection
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            bottomBar
        }
        .padding(.horizontal, 12)
        .padding(.top, topPadding)
        .padding(.bottom, 16)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private var isSearching: Bool {
        !session.search.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var searchBinding: Binding<String> {
        Binding(
            get: { session.search.query },
            set: { session.search.updateQuery($0) }
        )
    }

    private var searchBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: isMacLayout ? 12 : 14, weight: .regular))
                .foregroundStyle(Palette.textHint.color)
                .accessibilityHidden(true)
            TextField(
                "Search",
                text: searchBinding,
                prompt: Text("Search").foregroundStyle(Palette.textHint.color)
            )
            .font(TypeToken.body.font)
            .foregroundStyle(Palette.textPrimary.color)
            .tint(Palette.action.color)
            .textFieldStyle(.plain)
            .accessibilityLabel("Search")
            if !session.search.query.isEmpty {
                Button {
                    session.search.clear()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: isMacLayout ? 13 : 15, weight: .regular))
                        .foregroundStyle(Palette.textHint.color)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 10)
        .frame(minHeight: isMacLayout ? 34 : 40)
        .background(
            Palette.surfaceRaised.color,
            in: RoundedRectangle(
                cornerRadius: isMacLayout ? 10 : 12,
                style: .continuous
            )
        )
    }

    private func handleResult(_ result: SearchResult) {
        if result.type == .memory {
            app.navigation.openMemory(id: result.memoryId ?? result.id)
            session.search.clear()
            onNavigate()
            return
        }
        let mainChatId = session.assistant.mainChat.id
        SearchNavigation.dispatch(
            result: result,
            navigation: app.navigation,
            mainChatId: mainChatId,
            onShowMemory: { _ in }
        )
        session.search.clear()
        onNavigate()
    }

    @ViewBuilder
    private var recentSection: some View {
        if showsSections || showsMainRows {
            Text("Recent")
                .font(TypeToken.secondary.font)
                .foregroundStyle(Palette.textSecondary.color)
                .accessibilityAddTraits(.isHeader)
                .padding(.horizontal, 12)
                .padding(.top, 10)
                .padding(.bottom, 2)
        }
        if let problem = session.sideChatsProblem {
            VStack(alignment: .leading, spacing: 2) {
                Text(problem.title)
                    .font(TypeToken.secondary.font)
                    .foregroundStyle(Palette.textPrimary.color)
                Button {
                    Task {
                        await session.refresh()
                    }
                } label: {
                    Text("Try again")
                        .font(TypeToken.secondary.font)
                        .foregroundStyle(Palette.action.color)
                        .frame(minHeight: isMacLayout ? 32 : Metrics.roundButton)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 12)
        }
        if session.sideChats.isEmpty {
            if session.sideChatsProblem == nil {
                Text("Side chats will show here.")
                    .font(TypeToken.secondary.font)
                    .foregroundStyle(Palette.textHint.color)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
            }
        } else {
            ForEach(session.sideChats) { chat in
                rowButton(
                    title: chat.displayTitle,
                    symbol: "bubble.left",
                    selected: app.navigation.section == .chat
                        && app.navigation.chatPlace == .side(chat.id),
                    shortcut: nil
                ) {
                    app.navigation.openSideChat(id: chat.id)
                    onNavigate()
                }
            }
        }
    }

    private func shortcutHint(for section: AppSection) -> String? {
        guard showsShortcuts,
              let index = AppSection.allCases.firstIndex(of: section) else {
            return nil
        }
        return "\(index + 1)"
    }

    private func rowButton(
        title: String,
        symbol: String,
        selected: Bool,
        showsDot: Bool = false,
        shortcut: String? = nil,
        large: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        let rowHeight: CGFloat = isMacLayout ? 30 : (large ? 56 : 44)
        let iconSize: CGFloat = isMacLayout ? 13 : (large ? 20 : 17)
        let titleFont = large ? TypeToken.sectionTitle.font : TypeToken.body.font
        return Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: symbol)
                    .font(.system(size: iconSize, weight: .regular))
                    .foregroundStyle(
                        (selected ? Palette.textPrimary : Palette.textSecondary).color
                    )
                    .frame(width: isMacLayout ? 16 : 22)
                Text(title)
                    .font(titleFont)
                    .foregroundStyle(
                        (selected ? Palette.textPrimary : Palette.textSecondary).color
                    )
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 0)
                if showsDot {
                    Circle()
                        .fill(Palette.attention.color)
                        .frame(width: 7, height: 7)
                }
                if let shortcut {
                    Text(shortcut)
                        .font(TypeToken.secondary.font)
                        .foregroundStyle(Palette.textHint.color)
                }
            }
            .padding(.horizontal, 12)
            .frame(minHeight: rowHeight)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                Palette.selection.color.opacity(selected ? 1 : 0),
                in: RoundedRectangle(
                    cornerRadius: isMacLayout ? 8 : 12,
                    style: .continuous
                )
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var bottomBar: some View {
        let pillHeight: CGFloat = isMacLayout ? 32 : Metrics.roundButton
        let buttonSize: CGFloat = isMacLayout ? 32 : Metrics.roundButton
        let iconSize: CGFloat = isMacLayout ? 13 : 17
        return HStack(spacing: 10) {
            Button {
                _ = session.startDraft()
                app.navigation.openDraft()
                onNavigate()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "square.and.pencil")
                        .font(.system(size: isMacLayout ? 12 : 15, weight: .semibold))
                        .foregroundStyle(Palette.userBubbleText.color)
                    Text("New")
                        .font(TypeToken.body.font)
                        .foregroundStyle(Palette.userBubbleText.color)
                }
                .padding(.horizontal, isMacLayout ? 12 : 20)
                .frame(minHeight: pillHeight)
                .background(Palette.action.color, in: Capsule())
            }
            .buttonStyle(.plain)
            Spacer(minLength: 0)
            HStack(spacing: 0) {
                Button {
                    onNavigate()
                    app.navigation.openSearch()
                } label: {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: iconSize, weight: .semibold))
                        .foregroundStyle(Palette.textPrimary.color)
                        .frame(width: buttonSize, height: buttonSize)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Search")
                Button {
                    settingsTapped()
                } label: {
                    Image(systemName: "gearshape")
                        .font(.system(size: iconSize, weight: .semibold))
                        .foregroundStyle(Palette.textPrimary.color)
                        .frame(width: buttonSize, height: buttonSize)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Settings")
            }
            .padding(.horizontal, 2)
            .frame(minHeight: pillHeight)
            .tapsGlass(.searchAndSettings, cornerRadius: isMacLayout ? 16 : 24)
        }
    }

    private func settingsTapped() {
        #if os(macOS)
        if isMacLayout {
            onNavigate()
            openSettings()
            return
        }
        #endif
        onNavigate()
        app.navigation.openSettings()
    }
}
