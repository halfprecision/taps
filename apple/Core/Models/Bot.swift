import Foundation

public struct Bot: Decodable, Equatable, Sendable, Identifiable {
    public let id: String
    public let name: String
    public let instructions: String
    public let provider: String
    public let model: String
    public let createdAt: Date
    public let updatedAt: Date

    public init(
        id: String,
        name: String,
        instructions: String,
        provider: String,
        model: String,
        createdAt: Date,
        updatedAt: Date
    ) {
        self.id = id
        self.name = name
        self.instructions = instructions
        self.provider = provider
        self.model = model
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

public struct Provider: Decodable, Equatable, Sendable, Identifiable {
    public let id: String

    public init(id: String) {
        self.id = id
    }
}

public struct ServerHealth: Decodable, Equatable, Sendable {
    public let status: String
    public let version: String
    public let uptimeSeconds: Int

    public init(status: String, version: String, uptimeSeconds: Int) {
        self.status = status
        self.version = version
        self.uptimeSeconds = uptimeSeconds
    }
}
