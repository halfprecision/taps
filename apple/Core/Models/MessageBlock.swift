import Foundation

public enum MessageBlock: Decodable, Equatable, Sendable {
    public enum StatusState: String, Decodable, Equatable, Sendable {
        case info
        case working
        case done
        case error
    }

    public enum ApprovalState: String, Decodable, Equatable, Sendable {
        case pending
        case approved
        case denied
    }

    case text(String)
    case toolCall(callId: String, name: String, arguments: [String: JSONValue])
    case toolResult(callId: String, name: String, ok: Bool, output: String)
    case status(state: StatusState, text: String)
    case approval(
        approvalId: String,
        title: String,
        state: ApprovalState,
        answeredAt: Date?,
        outcome: String?,
        choice: String?
    )
    case image(AttachmentReference)
    case file(AttachmentReference)
    case unknown(type: String)

    private enum CodingKeys: String, CodingKey {
        case type
        case text
        case callId
        case name
        case arguments
        case ok
        case output
        case state
        case approvalId
        case title
        case answeredAt
        case outcome
        case choice
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let type = try container.decode(String.self, forKey: .type)
        switch type {
        case "text":
            self = .text(try container.decode(String.self, forKey: .text))
        case "tool_call":
            self = .toolCall(
                callId: try container.decode(String.self, forKey: .callId),
                name: try container.decode(String.self, forKey: .name),
                arguments: try container.decode([String: JSONValue].self, forKey: .arguments)
            )
        case "tool_result":
            self = .toolResult(
                callId: try container.decode(String.self, forKey: .callId),
                name: try container.decode(String.self, forKey: .name),
                ok: try container.decode(Bool.self, forKey: .ok),
                output: try container.decode(String.self, forKey: .output)
            )
        case "status":
            self = .status(
                state: try container.decode(StatusState.self, forKey: .state),
                text: try container.decode(String.self, forKey: .text)
            )
        case "approval":
            self = .approval(
                approvalId: try container.decode(String.self, forKey: .approvalId),
                title: try container.decode(String.self, forKey: .title),
                state: try container.decode(ApprovalState.self, forKey: .state),
                answeredAt: try container.decodeIfPresent(Date.self, forKey: .answeredAt),
                outcome: try container.decodeIfPresent(String.self, forKey: .outcome),
                choice: try container.decodeIfPresent(String.self, forKey: .choice)
            )
        case "image":
            self = .image(try AttachmentReference(from: decoder))
        case "file":
            self = .file(try AttachmentReference(from: decoder))
        default:
            self = .unknown(type: type)
        }
    }
}
