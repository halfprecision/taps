import Foundation

public enum SearchResultType: String, Codable, CaseIterable, Equatable, Hashable, Sendable {
    case chat
    case message
    case page
    case task
    case memory

    public var queryName: String {
        switch self {
        case .chat:
            return "chats"
        case .message:
            return "messages"
        case .page:
            return "pages"
        case .task:
            return "tasks"
        case .memory:
            return "memories"
        }
    }
}

public struct SearchResult: Decodable, Equatable, Hashable, Sendable, Identifiable {
    public let type: SearchResultType
    public let id: String
    public let title: String
    public let snippet: String
    public let updatedAt: Date
    public let chatId: String?
    public let messageId: String?
    public let pageId: String?
    public let taskId: String?
    public let memoryId: String?

    public init(
        type: SearchResultType,
        id: String,
        title: String,
        snippet: String,
        updatedAt: Date,
        chatId: String? = nil,
        messageId: String? = nil,
        pageId: String? = nil,
        taskId: String? = nil,
        memoryId: String? = nil
    ) {
        self.type = type
        self.id = id
        self.title = title
        self.snippet = snippet
        self.updatedAt = updatedAt
        self.chatId = chatId
        self.messageId = messageId
        self.pageId = pageId
        self.taskId = taskId
        self.memoryId = memoryId
    }

    public var displayTitle: String {
        if title.isEmpty {
            return type == .chat || type == .message ? "Untitled chat" : "Untitled"
        }
        return title
    }
}

public struct SearchResponse: Decodable, Equatable, Sendable {
    public let query: String
    public let results: [SearchResult]

    public init(query: String, results: [SearchResult]) {
        self.query = query
        self.results = results
    }
}

public enum SearchResultGroupKind: String, CaseIterable, Equatable, Hashable, Sendable, Identifiable {
    case chatsAndMessages
    case pages
    case tasks
    case memories

    public var id: String {
        rawValue
    }

    public var title: String {
        switch self {
        case .chatsAndMessages:
            return "Chats & Messages"
        case .pages:
            return "Pages"
        case .tasks:
            return "Tasks"
        case .memories:
            return "Memories"
        }
    }
}

public struct SearchResultGroup: Equatable, Sendable, Identifiable {
    public let kind: SearchResultGroupKind
    public let title: String
    public let items: [SearchResult]

    public var id: SearchResultGroupKind {
        kind
    }

    public init(kind: SearchResultGroupKind, title: String, items: [SearchResult]) {
        self.kind = kind
        self.title = title
        self.items = items
    }

    public init(kind: SearchResultGroupKind, items: [SearchResult]) {
        self.init(kind: kind, title: kind.title, items: items)
    }
}
