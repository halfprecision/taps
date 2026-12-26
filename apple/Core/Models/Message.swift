import Foundation

public struct TurnFailure: Decodable, Equatable, Sendable {
    public let code: String
    public let message: String

    public init(code: String, message: String) {
        self.code = code
        self.message = message
    }
}

public enum TurnStatus: String, Decodable, Equatable, Sendable {
    case running
    case completed
    case failed
    case aborted
}

public struct MessageTurn: Decodable, Equatable, Sendable {
    public let id: String
    public let status: TurnStatus
    public let error: TurnFailure?

    public init(id: String, status: TurnStatus, error: TurnFailure? = nil) {
        self.id = id
        self.status = status
        self.error = error
    }
}

public struct Message: Decodable, Equatable, Sendable, Identifiable {
    public enum Role: String, Decodable, Equatable, Sendable {
        case user
        case assistant
    }

    public enum Status: String, Decodable, Equatable, Sendable {
        case streaming
        case complete
        case failed
        case aborted
    }

    public let id: String
    public let chatId: String
    public let turnId: String
    public let seq: Int
    public let role: Role
    public let status: Status
    public let blocks: [MessageBlock]
    public let createdAt: Date
    public let completedAt: Date?
    public let turn: MessageTurn?

    public init(
        id: String,
        chatId: String,
        turnId: String,
        seq: Int,
        role: Role,
        status: Status,
        blocks: [MessageBlock],
        createdAt: Date,
        completedAt: Date? = nil,
        turn: MessageTurn? = nil
    ) {
        self.id = id
        self.chatId = chatId
        self.turnId = turnId
        self.seq = seq
        self.role = role
        self.status = status
        self.blocks = blocks
        self.createdAt = createdAt
        self.completedAt = completedAt
        self.turn = turn
    }

    public var text: String {
        blocks.compactMap { block in
            if case .text(let text) = block {
                return text
            }
            return nil
        }.joined(separator: "\n\n")
    }

    public var attachments: [AttachmentReference] {
        blocks.compactMap { block in
            switch block {
            case .image(let reference), .file(let reference):
                return reference
            default:
                return nil
            }
        }
    }
}

public struct MessagePage: Decodable, Equatable, Sendable {
    public let messages: [Message]
    public let nextBefore: Int?

    public init(messages: [Message], nextBefore: Int? = nil) {
        self.messages = messages
        self.nextBefore = nextBefore
    }
}
