import CoreGraphics
import Foundation
import TapsCore

enum RootTab: String, CaseIterable, Codable, Hashable, Sendable, Identifiable {
    case chat
    case tasks
    case pages

    var id: String {
        rawValue
    }

    var title: String {
        switch self {
        case .chat:
            return "Chat"
        case .tasks:
            return "Tasks"
        case .pages:
            return "Pages"
        }
    }

}

enum Destination: String, CaseIterable, Codable, Hashable, Sendable, Identifiable {
    case chat
    case tasks
    case pages
    case connectors
    case memory

    var id: String {
        rawValue
    }

    var title: String {
        switch self {
        case .chat:
            return "Chat"
        case .tasks:
            return "Tasks"
        case .pages:
            return "Pages"
        case .connectors:
            return "Connectors"
        case .memory:
            return "Memory"
        }
    }

    var rootTab: RootTab? {
        switch self {
        case .chat:
            return .chat
        case .tasks:
            return .tasks
        case .pages:
            return .pages
        case .connectors, .memory:
            return nil
        }
    }

    var sheetRoute: SheetRoute? {
        switch self {
        case .connectors:
            return .connectors
        case .memory:
            return .memory
        case .chat, .tasks, .pages:
            return nil
        }
    }
}

enum Route: Hashable, Codable, Sendable {
    case task(id: String)
    case page(id: String)
    case routines
    case routine(id: String)

    var identifier: String {
        switch self {
        case .task(let id), .page(let id), .routine(let id):
            return id
        case .routines:
            return "routines"
        }
    }
}

struct RouteToken: Equatable, Hashable, Sendable, Identifiable {
    let id: UUID
    let route: Route

    init(id: UUID = UUID(), route: Route) {
        self.id = id
        self.route = route
    }
}

enum SheetRoute: Hashable, Codable, Sendable {
    case question(approvalId: String?)
    case connectors
    case connector(id: String)
    case connectorAdd(presetId: String?)
    case connectorEdit(id: String)
    case memory
    case memoryDetail(id: String)
    case memoryOptions
    case memoryForm(memoryId: String?)
    case settings
    case settingsMemory
    case webSearch
    case licences
    case flick
    case search
    case newTask
    case newRoutine
    case routine(id: String)
    case routineEditor(routineId: String?)
    case pageEditor(pageId: String?)
    case pageHistory(pageId: String)
    case chatRename(chatId: String)
    case localPreview(LocalPreviewKind)

    var isQuestion: Bool {
        if case .question = self {
            return true
        }
        return false
    }

    var isFullHeight: Bool {
        !isQuestion
    }
}

enum ChatPlace: Equatable, Hashable, Codable, Sendable {
    case main
    case side(id: String)
    case draft(id: UUID)

    var draftID: UUID? {
        if case .draft(let id) = self {
            return id
        }
        return nil
    }

    var isMain: Bool {
        if case .main = self {
            return true
        }
        return false
    }
}

enum TabTapAction: Equatable, Sendable {
    case switched
    case poppedToRoot
    case scrollToTop
    case scrollToNewest
}

enum PendingDestination: Equatable, Sendable {
    case route(tab: RootTab, route: Route)
    case chat(ChatPlace)
    case chatMessage(place: ChatPlace, chatId: String, messageId: String)
    case destination(Destination)
    case sheet(SheetRoute)
}

struct PendingMessageJump: Equatable, Sendable {
    let chatId: String
    let messageId: String

    init(chatId: String, messageId: String) {
        self.chatId = chatId
        self.messageId = messageId
    }
}

struct MemoryReturnToken: Equatable, Sendable {
    let token: UUID
    let memoryId: String
    let sheetStack: [SheetRoute]
    let query: String
    let anchor: String?
    let memoryAnchor: String?
    let returnToWidePlace: Bool

    init(
        token: UUID = UUID(),
        memoryId: String,
        sheetStack: [SheetRoute],
        query: String,
        anchor: String? = nil,
        memoryAnchor: String? = nil,
        returnToWidePlace: Bool = false
    ) {
        self.token = token
        self.memoryId = memoryId
        self.sheetStack = sheetStack
        self.query = query
        self.anchor = anchor
        self.memoryAnchor = memoryAnchor
        self.returnToWidePlace = returnToWidePlace
    }
}

enum SearchOpenOutcome: Equatable, Sendable {
    case opened
    case sourceGone
    case memory(id: String)
}

struct WorkspaceRouter: Equatable, Sendable {
    private(set) var selectedTab: RootTab = .chat
    private(set) var chatPlace: ChatPlace = .main
    private var paths: [RootTab: [Route]] = [:]
    private var tokens: [RootTab: [RouteToken]] = [:]
    private(set) var sheetStack: [SheetRoute] = []
    private(set) var pendingDestination: PendingDestination?
    private(set) var pendingMessageJump: PendingMessageJump?
    private(set) var memoryReturnToken: MemoryReturnToken?
    private(set) var anchors: [String: String] = [:]
    private(set) var layout: WorkspaceLayout
    private(set) var lastLayoutChange: Int = 0

    init(
        selectedTab: RootTab = .chat,
        chatPlace: ChatPlace = .main,
        layout: WorkspaceLayout = WorkspaceLayout.resolve(windowWidth: 393)
    ) {
        self.selectedTab = selectedTab
        self.chatPlace = chatPlace
        self.layout = layout
    }

    var sheet: SheetRoute? {
        sheetStack.first
    }

    var topSheet: SheetRoute? {
        sheetStack.last
    }

    var hasSheet: Bool {
        !sheetStack.isEmpty
    }

    var isInnerPage: Bool {
        !(paths[selectedTab] ?? []).isEmpty
    }

    var canReturnToMemory: Bool {
        memoryReturnToken != nil && selectedTab == .chat
    }

    func path(for tab: RootTab) -> [Route] {
        paths[tab] ?? []
    }

    func routeTokens(for tab: RootTab) -> [RouteToken] {
        tokens[tab] ?? []
    }

    func currentRoute(for tab: RootTab) -> Route? {
        paths[tab]?.last
    }

    func currentToken(for tab: RootTab) -> RouteToken? {
        tokens[tab]?.last
    }

    @discardableResult
    mutating func push(_ route: Route, in tab: RootTab? = nil) -> RouteToken {
        let target = tab ?? selectedTab
        selectedTab = target
        var stack = paths[target] ?? []
        stack.append(route)
        paths[target] = stack
        var stackTokens = tokens[target] ?? []
        let token = RouteToken(route: route)
        stackTokens.append(token)
        tokens[target] = stackTokens
        return token
    }

    @discardableResult
    mutating func pop(in tab: RootTab? = nil) -> Route? {
        let target = tab ?? selectedTab
        guard var stack = paths[target], let removed = stack.popLast() else {
            return nil
        }
        paths[target] = stack
        var stackTokens = tokens[target] ?? []
        if !stackTokens.isEmpty {
            stackTokens.removeLast()
        }
        tokens[target] = stackTokens
        return removed
    }

    mutating func popToRoot(in tab: RootTab? = nil) {
        let target = tab ?? selectedTab
        paths[target] = []
        tokens[target] = []
    }

    @discardableResult
    mutating func tapTab(_ tab: RootTab) -> TabTapAction {
        if tab != selectedTab {
            selectedTab = tab
            if tab != .chat {
                leaveChat()
            }
            return .switched
        }
        if !path(for: tab).isEmpty {
            popToRoot(in: tab)
            return .poppedToRoot
        }
        return tab == .chat ? .scrollToNewest : .scrollToTop
    }

    mutating func selectTab(_ tab: RootTab) {
        if tab != selectedTab {
            selectedTab = tab
            if tab != .chat {
                leaveChat()
            }
        }
    }

    mutating func openChat(_ place: ChatPlace) {
        if place != chatPlace {
            memoryReturnToken = nil
            pendingMessageJump = nil
        }
        chatPlace = place
        selectedTab = .chat
        popToRoot(in: .chat)
    }

    @discardableResult
    mutating func startDraft() -> UUID {
        let id = UUID()
        openChat(.draft(id: id))
        return id
    }

    mutating func adoptChat(draftID: UUID, chatId: String) {
        if chatPlace == .draft(id: draftID) {
            chatPlace = .side(id: chatId)
        }
        if let jump = pendingMessageJump, jump.chatId == chatId {
            pendingMessageJump = jump
        }
        let oldKey = anchorKey(
            tab: .chat,
            place: .draft(id: draftID),
            route: nil
        )
        if let anchor = anchors.removeValue(forKey: oldKey) {
            anchors[anchorKey(tab: .chat, place: .side(id: chatId), route: nil)] = anchor
        }
    }

    func anchorKey(tab: RootTab, place: ChatPlace? = nil, route: Route? = nil) -> String {
        let chatPart: String
        if let place {
            chatPart = String(describing: place)
        } else if tab == .chat {
            chatPart = String(describing: chatPlace)
        } else {
            chatPart = "-"
        }
        let routePart = route?.identifier ?? path(for: tab).last?.identifier ?? "-"
        return "\(tab.rawValue)|\(chatPart)|\(routePart)"
    }

    mutating func setAnchor(_ anchor: String, for key: String) {
        anchors[key] = anchor
    }

    func anchor(for key: String) -> String? {
        anchors[key]
    }

    mutating func presentSheet(_ route: SheetRoute) {
        sheetStack = [route]
    }

    mutating func pushSheet(_ route: SheetRoute) {
        if sheetStack.isEmpty {
            sheetStack = [route]
        } else if sheetStack.last != route {
            sheetStack.append(route)
        }
    }

    @discardableResult
    mutating func popSheet() -> SheetRoute? {
        guard sheetStack.count > 1 else {
            return nil
        }
        return sheetStack.removeLast()
    }

    mutating func dismissSheet(force: Bool = false, hasUnsavedChanges: Bool = false) -> Bool {
        guard !sheetStack.isEmpty else {
            return false
        }
        if hasUnsavedChanges && !force {
            return false
        }
        sheetStack.removeAll()
        return true
    }

    mutating func finishSheetDismissal() {
        guard sheetStack.isEmpty, let pending = pendingDestination else {
            return
        }
        pendingDestination = nil
        apply(pending)
    }

    mutating func openFromSheet(
        _ destination: PendingDestination,
        hasUnsavedChanges: Bool = false
    ) -> Bool {
        guard !sheetStack.isEmpty else {
            apply(destination)
            return true
        }
        if hasUnsavedChanges {
            return false
        }
        pendingDestination = destination
        sheetStack.removeAll()
        return true
    }

    mutating func open(_ destination: Destination) {
        if let tab = destination.rootTab {
            openChatOrTab(tab)
            return
        }
        if let sheet = destination.sheetRoute {
            presentSheet(sheet)
        }
    }

    private mutating func openChatOrTab(_ tab: RootTab) {
        selectedTab = tab
        if tab != .chat {
            leaveChat()
        }
    }

    private mutating func apply(_ destination: PendingDestination) {
        switch destination {
        case .route(let tab, let route):
            selectedTab = tab
            if tab != .chat {
                leaveChat()
            }
            if layout.kind == .wide, layout.showsSplit {
                _ = select(route, in: tab)
            } else {
                _ = push(route, in: tab)
            }
        case .chat(let place):
            openChat(place)
        case .chatMessage(let place, let chatId, let messageId):
            openChat(place)
            pendingMessageJump = PendingMessageJump(chatId: chatId, messageId: messageId)
        case .destination(let destination):
            open(destination)
        case .sheet(let sheet):
            presentSheet(sheet)
        }
    }

    mutating func openPage(id: String) {
        _ = push(.page(id: id), in: .pages)
    }

    mutating func select(_ route: Route, in tab: RootTab) {
        selectedTab = tab
        if tab != .chat {
            leaveChat()
        }
        paths[tab] = [route]
        tokens[tab] = [RouteToken(route: route)]
    }

    mutating func openRoutine(id: String) {
        _ = push(.routine(id: id), in: .tasks)
    }

    @discardableResult
    mutating func openSearchResult(
        _ result: SearchResult,
        mainChatId: String,
        messageExists: (String) -> Bool
    ) -> SearchOpenOutcome {
        switch result.type {
        case .chat:
            let chatId = result.chatId ?? result.id
            let place: ChatPlace = chatId == mainChatId ? .main : .side(id: chatId)
            openChat(place)
            return .opened
        case .message:
            guard let chatId = result.chatId else {
                return .sourceGone
            }
            let messageId = result.messageId ?? result.id
            guard messageExists(messageId) else {
                return .sourceGone
            }
            let place: ChatPlace = chatId == mainChatId ? .main : .side(id: chatId)
            openChat(place)
            pendingMessageJump = PendingMessageJump(chatId: chatId, messageId: messageId)
            return .opened
        case .page:
            let pageId = result.pageId ?? result.id
            selectedTab = .pages
            paths[.pages] = [.page(id: pageId)]
            tokens[.pages] = [RouteToken(route: .page(id: pageId))]
            leaveChat()
            return .opened
        case .task:
            let taskId = result.taskId ?? result.id
            selectedTab = .tasks
            paths[.tasks] = [.task(id: taskId)]
            tokens[.tasks] = [RouteToken(route: .task(id: taskId))]
            leaveChat()
            return .opened
        case .memory:
            let id = result.memoryId ?? result.id
            presentSheet(.memoryDetail(id: id))
            return .memory(id: id)
        }
    }

    mutating func clearPendingMessageJump() {
        pendingMessageJump = nil
    }

    @discardableResult
    mutating func openMemorySource(
        memoryId: String,
        query: String,
        memoryAnchor: String? = nil,
        mainChatId: String,
        chatId: String,
        messageId: String,
        anchor: String? = nil,
        returnToWidePlace: Bool = false
    ) -> MemoryReturnToken {
        let returnStack: [SheetRoute]
        if returnToWidePlace {
            returnStack = []
        } else if sheetStack.isEmpty {
            returnStack = [.memory, .memoryDetail(id: memoryId)]
        } else {
            returnStack = sheetStack
        }
        let token = MemoryReturnToken(
            memoryId: memoryId,
            sheetStack: returnStack,
            query: query,
            anchor: anchor,
            memoryAnchor: memoryAnchor,
            returnToWidePlace: returnToWidePlace
        )
        memoryReturnToken = token
        sheetStack.removeAll()
        let place: ChatPlace = chatId == mainChatId ? .main : .side(id: chatId)
        chatPlace = place
        selectedTab = .chat
        popToRoot(in: .chat)
        pendingMessageJump = PendingMessageJump(chatId: chatId, messageId: messageId)
        return token
    }

    @discardableResult
    mutating func backToMemory() -> MemoryReturnToken? {
        guard let token = memoryReturnToken else {
            return nil
        }
        memoryReturnToken = nil
        pendingMessageJump = nil
        sheetStack = token.sheetStack
        return token
    }

    mutating func leaveChat() {
        memoryReturnToken = nil
        pendingMessageJump = nil
    }

    @discardableResult
    mutating func resize(toWidth width: CGFloat, isMac: Bool = false) -> WorkspaceLayout {
        let next = WorkspaceLayout.resolve(windowWidth: width, isMac: isMac)
        if next != layout {
            layout = next
            lastLayoutChange += 1
        }
        return layout
    }
}
