import Foundation

public enum TurnEvent: Decodable, Equatable, Sendable {
    case turnStarted(turnId: String, chatId: String, message: Message)
    case messageStarted(turnId: String, message: Message)
    case blockStarted(turnId: String, messageId: String, index: Int, block: MessageBlock)
    case blockDelta(turnId: String, messageId: String, index: Int, text: String)
    case blockCompleted(turnId: String, messageId: String, index: Int, block: MessageBlock)
    case messageCompleted(turnId: String, message: Message)
    case messageFailed(turnId: String, message: Message, error: TurnFailure)
    case turnCompleted(turnId: String)
    case turnFailed(turnId: String, error: TurnFailure)
    case unknown(type: String)

    public var isTerminal: Bool {
        switch self {
        case .turnCompleted, .turnFailed:
            return true
        default:
            return false
        }
    }

    private enum CodingKeys: String, CodingKey {
        case type
        case turnId
        case chatId
        case message
        case messageId
        case index
        case block
        case delta
        case error
    }

    private enum DeltaKeys: String, CodingKey {
        case type
        case text
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let type = try container.decode(String.self, forKey: .type)
        switch type {
        case "turn.started":
            self = .turnStarted(
                turnId: try container.decode(String.self, forKey: .turnId),
                chatId: try container.decode(String.self, forKey: .chatId),
                message: try container.decode(Message.self, forKey: .message)
            )
        case "message.started":
            self = .messageStarted(
                turnId: try container.decode(String.self, forKey: .turnId),
                message: try container.decode(Message.self, forKey: .message)
            )
        case "block.started":
            self = .blockStarted(
                turnId: try container.decode(String.self, forKey: .turnId),
                messageId: try container.decode(String.self, forKey: .messageId),
                index: try container.decode(Int.self, forKey: .index),
                block: try container.decode(MessageBlock.self, forKey: .block)
            )
        case "block.delta":
            let delta = try container.nestedContainer(keyedBy: DeltaKeys.self, forKey: .delta)
            let deltaType = try delta.decode(String.self, forKey: .type)
            guard deltaType == "text" else {
                self = .unknown(type: "block.delta")
                return
            }
            self = .blockDelta(
                turnId: try container.decode(String.self, forKey: .turnId),
                messageId: try container.decode(String.self, forKey: .messageId),
                index: try container.decode(Int.self, forKey: .index),
                text: try delta.decode(String.self, forKey: .text)
            )
        case "block.completed":
            self = .blockCompleted(
                turnId: try container.decode(String.self, forKey: .turnId),
                messageId: try container.decode(String.self, forKey: .messageId),
                index: try container.decode(Int.self, forKey: .index),
                block: try container.decode(MessageBlock.self, forKey: .block)
            )
        case "message.completed":
            self = .messageCompleted(
                turnId: try container.decode(String.self, forKey: .turnId),
                message: try container.decode(Message.self, forKey: .message)
            )
        case "message.failed":
            self = .messageFailed(
                turnId: try container.decode(String.self, forKey: .turnId),
                message: try container.decode(Message.self, forKey: .message),
                error: try container.decode(TurnFailure.self, forKey: .error)
            )
        case "turn.completed":
            self = .turnCompleted(
                turnId: try container.decode(String.self, forKey: .turnId)
            )
        case "turn.failed":
            self = .turnFailed(
                turnId: try container.decode(String.self, forKey: .turnId),
                error: try container.decode(TurnFailure.self, forKey: .error)
            )
        default:
            self = .unknown(type: type)
        }
    }
}
