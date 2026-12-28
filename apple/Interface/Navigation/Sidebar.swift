import SwiftUI
import TapsCore

enum SidebarPresentation: Equatable, Sendable {
    case drawer
    case wide(isMac: Bool)
}

struct Sidebar: View {
    let workspace: Workspace
    let chrome: WorkspaceChrome
    let presentation: SidebarPresentation
    var onCollapseSidebar: (() -> Void)? = nil

    @Environment(\.style) private var style
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    #if os(macOS)
    @Environment(\.openSettings) private var openSettings
    #endif

    private var isDrawer: Bool {
        presentation == .drawer
    }

    private var isMacWide: Bool {
        if case .wide(let isMac) = presentation {
            return isMac
        }
        return false
    }

    private var showsDestinations: Bool {
        !isDrawer
    }

    private var sideChats: [Chat] {
        workspace.session.sideChats
    }

    private var pendingQuestionCount: Int {
        workspace.activity.pendingApprovals.count
    }

    private func tasksLabel() -> String {
        guard pendingQuestionCount > 0 else {
            return RootTab.tasks.title
        }
        let unit = pendingQuestionCount == 1 ? "question" : "questions"
        return "Tasks, \(pendingQuestionCount) \(unit)"
    }

    private var mainTitle: String {
        workspace.session.mainChat.chat?.title ?? workspace.session.assistant.mainChat.title
    }

    var body: some View {
        VStack(spacing: 0) {
            if isMacWide {
                topActions
            }
            if isDrawer {
                drawerTop
            }
            ScrollView {
                VStack(spacing: 0) {
                    if showsDestinations {
                        destinationRows
                    }
                    browseRow(
                        title: "Connectors",
                        icon: .connectors,
                        showsArrow: isDrawer,
                        selected: !isDrawer && chrome.wideDestination == .connectors,
                        action: { select(.connectors) }
                    )
                    browseRow(
                        title: "Memory",
                        icon: .memory,
                        showsArrow: isDrawer,
                        selected: !isDrawer && chrome.wideDestination == .memory,
                        action: { select(.memory) }
                    )
                    chatRows
                }
                .padding(.top, Spacing.xs)
                .padding(.bottom, Spacing.lg)
            }
            if !isMacWide {
                footActions
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(style.plane.color.ignoresSafeArea())
    }

    private var drawerTop: some View {
        HStack {
            FlickView(
                look: workspace.flick.look,
                state: .idle,
                width: 28
            )
            Spacer()
        }
        .padding(.horizontal, GeometryTokens.textEdge)
        .padding(.top, Spacing.sm)
        .padding(.bottom, Spacing.xs)
    }

    private var topActions: some View {
        VStack(spacing: 0) {
            browseRow(title: "Search", icon: .search, showsArrow: false, selected: false) {
                present(.search)
            }
            browseRow(title: "New chat", icon: .newChat, showsArrow: false, selected: false) {
                startNewChat()
            }
            if let onCollapseSidebar {
                browseRow(
                    title: "Hide sidebar",
                    icon: .menu,
                    showsArrow: false,
                    selected: false,
                    action: onCollapseSidebar
                )
            }
            browseRow(title: "Settings", icon: .settings, showsArrow: false, selected: false) {
                openSettingsWindow()
            }
        }
        .padding(.top, Spacing.sm)
        .padding(.bottom, Spacing.xs)
        .overlay(alignment: .bottom) {
            RowSeparator(leading: GeometryTokens.textEdge)
        }
    }

    private var footActions: some View {
        VStack(spacing: 0) {
            RowSeparator(leading: GeometryTokens.textEdge)
            browseRow(title: "Settings", icon: .settings, showsArrow: false, selected: false) {
                present(.settings)
            }
            browseRow(title: "Search", icon: .search, showsArrow: false, selected: false) {
                present(.search)
            }
            browseRow(title: "New chat", icon: .newChat, showsArrow: false, selected: false) {
                startNewChat()
            }
        }
        .padding(.bottom, Spacing.xs)
    }

    @ViewBuilder
    private var destinationRows: some View {
        sidebarButton(
            selected: chrome.wideDestination == nil && workspace.router.selectedTab == .chat,
            accessibilityLabel: nil,
            action: { selectTab(.chat) }
        ) {
            RowLabel(title: RootTab.chat.title, icon: .chat, showsArrow: false)
        }
        sidebarButton(
            selected: chrome.wideDestination == nil && workspace.router.selectedTab == .tasks,
            accessibilityLabel: tasksLabel(),
            action: { selectTab(.tasks) }
        ) {
            RowLabel(
                title: RootTab.tasks.title,
                icon: .tasks,
                showsArrow: false,
                waitingDot: pendingQuestionCount > 0
            )
        }
        sidebarButton(
            selected: chrome.wideDestination == nil && workspace.router.selectedTab == .pages,
            accessibilityLabel: nil,
            action: { selectTab(.pages) }
        ) {
            RowLabel(title: RootTab.pages.title, icon: .pages, showsArrow: false)
        }
    }

    private var chatRows: some View {
        VStack(spacing: 0) {
            sidebarButton(
                selected: chrome.wideDestination == nil && workspace.router.selectedTab == .chat && workspace.router.chatPlace == .main,
                action: { selectMainChat() }
            ) {
                RowLabel(title: mainTitle)
            }
            ForEach(sideChats) { chat in
                sidebarButton(
                    selected: chrome.wideDestination == nil && workspace.router.chatPlace == .side(id: chat.id),
                    action: { selectChat(chat) }
                ) {
                    RowLabel(title: chat.title)
                }
            }
        }
    }

    private func icon(for tab: RootTab) -> IconSymbol {
        switch tab {
        case .chat:
            return .chat
        case .tasks:
            return .tasks
        case .pages:
            return .pages
        }
    }

    private func browseRow(
        title: String,
        icon: IconSymbol,
        showsArrow: Bool,
        selected: Bool,
        action: @escaping () -> Void
    ) -> some View {
        sidebarButton(selected: selected, action: action) {
            RowLabel(
                title: title,
                icon: icon,
                showsArrow: showsArrow
            )
        }
    }

    private func sidebarButton<Content: View>(
        selected: Bool,
        accessibilityLabel: String? = nil,
        action: @escaping () -> Void,
        @ViewBuilder content: @escaping () -> Content
    ) -> some View {
        BrowseRow(action: action) {
            content()
                .padding(.horizontal, Spacing.sm)
                .padding(.vertical, Spacing.xxs)
        }
        .background(
            selected ? style.selected.color : Color.clear,
            in: TokenShape(spec: ContinuousShapeSpec(radius: Radius.row))
        )
        .modifier(SidebarAccessibilityModifier(
            label: accessibilityLabel,
            selected: selected
        ))
        .padding(.horizontal, Spacing.xs)
    }

    private func present(_ route: SheetRoute) {
        workspace.leave(.main) {
            closeDrawerIfNeeded()
            workspace.router.presentSheet(route)
        }
    }

    private func openSettingsWindow() {
        #if os(macOS)
        openSettings()
        #else
        present(.settings)
        #endif
    }

    private func closeDrawerIfNeeded() {
        if isDrawer {
            chrome.isDrawerOpen = false
        }
    }

    private func select(_ destination: Destination) {
        if !isDrawer, destination.rootTab == nil,
           chrome.wideDestination == destination {
            return
        }
        workspace.leave(.main) {
            closeDrawerIfNeeded()
            if isDrawer {
                workspace.router.open(destination)
                return
            }
            if let tab = destination.rootTab {
                commitTab(tab)
                return
            }
            chrome.wideDestination = destination
        }
    }

    private func selectTab(_ tab: RootTab) {
        if !isDrawer, chrome.wideDestination == nil,
           workspace.router.selectedTab == tab {
            return
        }
        workspace.leave(.main) {
            closeDrawerIfNeeded()
            commitTab(tab)
        }
    }

    private func commitTab(_ tab: RootTab) {
        chrome.wideDestination = nil
        if !isDrawer {
            workspace.router.selectTab(tab)
        }
    }

    private func selectMainChat() {
        if !isDrawer, chrome.wideDestination == nil,
           workspace.router.selectedTab == .chat,
           workspace.router.chatPlace == .main {
            return
        }
        workspace.leave(.main) {
            closeDrawerIfNeeded()
            chrome.wideDestination = nil
            workspace.router.openChat(.main)
        }
    }

    private func selectChat(_ chat: Chat) {
        let place = ChatPlace.side(id: chat.id)
        if !isDrawer, chrome.wideDestination == nil,
           workspace.router.chatPlace == place {
            return
        }
        workspace.leave(.main) {
            closeDrawerIfNeeded()
            chrome.wideDestination = nil
            workspace.router.openChat(place)
        }
    }

    private func startNewChat() {
        workspace.leave(.main) {
            closeDrawerIfNeeded()
            chrome.wideDestination = nil
            _ = workspace.router.startDraft()
            _ = workspace.session.startDraft()
        }
    }
}


private struct SidebarAccessibilityModifier: ViewModifier {
    let label: String?
    let selected: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if let label {
            content
                .accessibilityLabel(label)
                .accessibilityAddTraits(selected ? .isSelected : [])
        } else {
            content
                .accessibilityAddTraits(selected ? .isSelected : [])
        }
    }
}
