import Foundation

public struct Chat: Decodable, Equatable, Sendable, Identifiable {
    public let id: String
    public let botId: String
    public let title: String
    public let createdAt: Date
    public let updatedAt: Date

    public init(
        id: String,
        botId: String,
        title: String,
        createdAt: Date,
        updatedAt: Date
    ) {
        self.id = id
        self.botId = botId
        self.title = title
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    /// The server allows an empty title.
    public var displayTitle: String {
        title.isEmpty ? "Untitled chat" : title
    }
}
