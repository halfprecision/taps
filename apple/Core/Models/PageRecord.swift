import Foundation

public enum PageContentType: Codable, Hashable, Sendable {
    case markdown
    case jsonBlocks
    case htmlSandbox
    case unknown(String)

    public init(rawValue: String) {
        switch rawValue {
        case "markdown":
            self = .markdown
        case "json-blocks":
            self = .jsonBlocks
        case "html-sandbox":
            self = .htmlSandbox
        default:
            self = .unknown(rawValue)
        }
    }

    public var rawValue: String {
        switch self {
        case .markdown:
            return "markdown"
        case .jsonBlocks:
            return "json-blocks"
        case .htmlSandbox:
            return "html-sandbox"
        case .unknown(let value):
            return value
        }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        self.init(rawValue: raw)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

public enum PageAuthor: Decodable, Hashable, Sendable {
    case user
    case assistant
    case unknown(String)

    public init(rawValue: String) {
        switch rawValue {
        case "user":
            self = .user
        case "assistant":
            self = .assistant
        default:
            self = .unknown(rawValue)
        }
    }

    public var rawValue: String {
        switch self {
        case .user:
            return "user"
        case .assistant:
            return "assistant"
        case .unknown(let value):
            return value
        }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        self.init(rawValue: raw)
    }
}

public struct PageListItem: Decodable, Identifiable, Equatable, Sendable {
    public let id: String
    public let botId: String
    public let chatId: String?
    public let title: String
    public let summary: String
    public let contentType: PageContentType
    public let version: Int
    public let createdAt: Date
    public let updatedAt: Date

    public init(
        id: String,
        botId: String,
        chatId: String?,
        title: String,
        summary: String,
        contentType: PageContentType,
        version: Int,
        createdAt: Date,
        updatedAt: Date
    ) {
        self.id = id
        self.botId = botId
        self.chatId = chatId
        self.title = title
        self.summary = summary
        self.contentType = contentType
        self.version = version
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

public struct PageRecord: Decodable, Identifiable, Equatable, Sendable {
    public let item: PageListItem
    public let content: String

    public var id: String {
        item.id
    }

    public init(item: PageListItem, content: String) {
        self.item = item
        self.content = content
    }

    private enum CodingKeys: String, CodingKey {
        case content
    }

    public init(from decoder: Decoder) throws {
        item = try PageListItem(from: decoder)
        let container = try decoder.container(keyedBy: CodingKeys.self)
        content = try container.decode(String.self, forKey: .content)
    }
}

public struct PageRevisionListItem: Decodable, Identifiable, Equatable, Sendable {
    public let pageId: String
    public let version: Int
    public let title: String
    public let summary: String
    public let contentType: PageContentType
    public let author: PageAuthor
    public let createdAt: Date

    public var id: Int {
        version
    }

    public init(
        pageId: String,
        version: Int,
        title: String,
        summary: String,
        contentType: PageContentType,
        author: PageAuthor,
        createdAt: Date
    ) {
        self.pageId = pageId
        self.version = version
        self.title = title
        self.summary = summary
        self.contentType = contentType
        self.author = author
        self.createdAt = createdAt
    }
}

public struct PageRevision: Decodable, Equatable, Sendable {
    public let item: PageRevisionListItem
    public let content: String

    public init(item: PageRevisionListItem, content: String) {
        self.item = item
        self.content = content
    }

    private enum CodingKeys: String, CodingKey {
        case content
    }

    public init(from decoder: Decoder) throws {
        item = try PageRevisionListItem(from: decoder)
        let container = try decoder.container(keyedBy: CodingKeys.self)
        content = try container.decode(String.self, forKey: .content)
    }
}

public struct PageCreate: Encodable, Equatable, Sendable {
    public var botId: String
    public var title: String
    public var content: String
    public var chatId: String?
    public var summary: String?
    public var contentType: PageContentType?

    public init(
        botId: String,
        title: String,
        content: String,
        chatId: String? = nil,
        summary: String? = nil,
        contentType: PageContentType? = nil
    ) {
        self.botId = botId
        self.title = title
        self.content = content
        self.chatId = chatId
        self.summary = summary
        self.contentType = contentType
    }
}

public struct PageUpdate: Encodable, Equatable, Sendable {
    public var title: String?
    public var summary: String?
    public var contentType: PageContentType?
    public var content: String?
    public var expectedVersion: Int?

    public init(
        title: String? = nil,
        summary: String? = nil,
        contentType: PageContentType? = nil,
        content: String? = nil,
        expectedVersion: Int? = nil
    ) {
        self.title = title
        self.summary = summary
        self.contentType = contentType
        self.content = content
        self.expectedVersion = expectedVersion
    }

    public var isEmpty: Bool {
        title == nil && summary == nil && contentType == nil && content == nil
    }
}
