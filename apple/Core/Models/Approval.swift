import Foundation

public enum ApprovalKind: String, Decodable, Equatable, Hashable, Sendable {
    case action
    case choice
    case unknown

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        self = ApprovalKind(rawValue: raw) ?? .unknown
    }
}

public enum ApprovalRisk: String, Decodable, Equatable, Hashable, Sendable {
    case normal
    case permanent
    case unknown

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        self = ApprovalRisk(rawValue: raw) ?? .unknown
    }
}

public enum ApprovalStatus: String, Decodable, Equatable, Hashable, Sendable {
    case pending
    case approved
    case denied
    case expired
    case canceled
    case unknown

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        self = ApprovalStatus(rawValue: raw) ?? .unknown
    }
}

public enum ApprovalExecution: String, Decodable, Equatable, Hashable, Sendable {
    case none
    case ready
    case running
    case succeeded
    case failed
    case unknown
    case skipped

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        self = ApprovalExecution(rawValue: raw) ?? .unknown
    }
}

public struct ApprovalFact: Decodable, Equatable, Sendable, Identifiable {
    public let id: Int
    public let label: String
    public let value: String

    public init(id: Int = 0, label: String, value: String) {
        self.id = id
        self.label = label
        self.value = value
    }

    private enum CodingKeys: String, CodingKey {
        case label
        case value
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = 0
        self.label = try container.decode(String.self, forKey: .label)
        self.value = try container.decode(String.self, forKey: .value)
    }

    public static func == (lhs: ApprovalFact, rhs: ApprovalFact) -> Bool {
        lhs.label == rhs.label && lhs.value == rhs.value
    }
}

public struct ApprovalOption: Decodable, Equatable, Sendable, Identifiable {
    public let id: String
    public let label: String
    public let detail: String

    public init(id: String, label: String, detail: String = "") {
        self.id = id
        self.label = label
        self.detail = detail
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case label
        case detail
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(String.self, forKey: .id)
        self.label = try container.decode(String.self, forKey: .label)
        self.detail = try container.decodeIfPresent(String.self, forKey: .detail) ?? ""
    }
}

public enum ApprovalAnswer: Encodable, Equatable, Sendable {
    case approve(optionId: String?)
    case deny

    private enum CodingKeys: String, CodingKey {
        case decision
        case optionId
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .approve(let optionId):
            try container.encode("approve", forKey: .decision)
            if let optionId {
                try container.encode(optionId, forKey: .optionId)
            }
        case .deny:
            try container.encode("deny", forKey: .decision)
        }
    }
}

public struct Approval: Decodable, Equatable, Sendable, Identifiable {
    public let id: String
    public let botId: String
    public let chatId: String?
    public let taskId: String?
    public let kind: ApprovalKind
    public let title: String
    public let detail: String
    public let facts: [ApprovalFact]
    public let factsCut: Bool
    public let connectorId: String?
    public let connectorName: String?
    public let toolName: String?
    public let actionLabel: String
    public let risk: ApprovalRisk
    public let options: [ApprovalOption]
    public let recommendedOptionId: String?
    public let selectedOptionId: String?
    public let status: ApprovalStatus
    public let execution: ApprovalExecution
    public let createdAt: Date
    public let expiresAt: Date
    public let answeredAt: Date?

    public init(
        id: String,
        botId: String,
        chatId: String? = nil,
        taskId: String? = nil,
        kind: ApprovalKind,
        title: String,
        detail: String = "",
        facts: [ApprovalFact] = [],
        factsCut: Bool = false,
        connectorId: String? = nil,
        connectorName: String? = nil,
        toolName: String? = nil,
        actionLabel: String,
        risk: ApprovalRisk = .normal,
        options: [ApprovalOption] = [],
        recommendedOptionId: String? = nil,
        selectedOptionId: String? = nil,
        status: ApprovalStatus = .pending,
        execution: ApprovalExecution = .none,
        createdAt: Date,
        expiresAt: Date,
        answeredAt: Date? = nil
    ) {
        self.id = id
        self.botId = botId
        self.chatId = chatId
        self.taskId = taskId
        self.kind = kind
        self.title = title
        self.detail = detail
        self.facts = facts
        self.factsCut = factsCut
        self.connectorId = connectorId
        self.connectorName = connectorName
        self.toolName = toolName
        self.actionLabel = actionLabel
        self.risk = risk
        self.options = options
        self.recommendedOptionId = recommendedOptionId
        self.selectedOptionId = selectedOptionId
        self.status = status
        self.execution = execution
        self.createdAt = createdAt
        self.expiresAt = expiresAt
        self.answeredAt = answeredAt
    }

    private struct FactPayload: Decodable {
        let label: String
        let value: String
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case botId
        case chatId
        case taskId
        case kind
        case title
        case detail
        case facts
        case factsCut
        case connectorId
        case connectorName
        case toolName
        case actionLabel
        case risk
        case options
        case recommendedOptionId
        case selectedOptionId
        case status
        case execution
        case createdAt
        case expiresAt
        case answeredAt
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(String.self, forKey: .id)
        self.botId = try container.decode(String.self, forKey: .botId)
        self.chatId = try container.decodeIfPresent(String.self, forKey: .chatId)
        self.taskId = try container.decodeIfPresent(String.self, forKey: .taskId)
        self.kind = try container.decodeIfPresent(ApprovalKind.self, forKey: .kind) ?? .unknown
        self.title = try container.decodeIfPresent(String.self, forKey: .title) ?? ""
        self.detail = try container.decodeIfPresent(String.self, forKey: .detail) ?? ""
        let rawFacts = try container.decodeIfPresent([FactPayload].self, forKey: .facts) ?? []
        self.facts = rawFacts.enumerated().map { index, fact in
            ApprovalFact(id: index, label: fact.label, value: fact.value)
        }
        self.factsCut = try container.decodeIfPresent(Bool.self, forKey: .factsCut) ?? false
        self.connectorId = try container.decodeIfPresent(String.self, forKey: .connectorId)
        self.connectorName = try container.decodeIfPresent(String.self, forKey: .connectorName)
        self.toolName = try container.decodeIfPresent(String.self, forKey: .toolName)
        self.actionLabel = try container.decodeIfPresent(String.self, forKey: .actionLabel) ?? ""
        self.risk = try container.decodeIfPresent(ApprovalRisk.self, forKey: .risk) ?? .unknown
        self.options = try container.decodeIfPresent([ApprovalOption].self, forKey: .options) ?? []
        self.recommendedOptionId = try container.decodeIfPresent(String.self, forKey: .recommendedOptionId)
        self.selectedOptionId = try container.decodeIfPresent(String.self, forKey: .selectedOptionId)
        self.status = try container.decodeIfPresent(ApprovalStatus.self, forKey: .status) ?? .unknown
        self.execution = try container.decodeIfPresent(ApprovalExecution.self, forKey: .execution) ?? .unknown
        self.createdAt = try container.decode(Date.self, forKey: .createdAt)
        self.expiresAt = try container.decode(Date.self, forKey: .expiresAt)
        self.answeredAt = try container.decodeIfPresent(Date.self, forKey: .answeredAt)
    }

    public var allowsOneTap: Bool {
        kind == .action && risk == .normal && !factsCut && status == .pending
    }

    public var compactLabel: String {
        if allowsOneTap {
            return actionLabel
        }
        if kind == .choice {
            return "Choose"
        }
        return "Review"
    }

    public var declineLabel: String {
        if kind == .choice {
            return "None of these"
        }
        if risk == .permanent
            && (actionLabel.hasPrefix("Delete") || actionLabel.hasPrefix("Remove")) {
            return facts.count >= 2 ? "Keep them" : "Keep it"
        }
        return "Don't do it"
    }

    public func confirmLabel(selected: ApprovalOption?) -> String {
        guard kind == .choice else {
            return actionLabel
        }
        guard let selected else {
            return actionLabel
        }
        let short = selected.label
            .split(separator: ",", maxSplits: 1, omittingEmptySubsequences: false)
            .first
            .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) } ?? selected.label
        if short.isEmpty {
            return actionLabel
        }
        if actionLabel.isEmpty {
            return short
        }
        return "\(actionLabel) \(short)"
    }

    public var serviceLine: String {
        guard let name = connectorName ?? connectorId else {
            return ""
        }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return ""
        }
        return "Taps wants to do this in \(trimmed)."
    }

    public var warning: String? {
        risk == .permanent ? "This can't be undone from Taps." : nil
    }

    public var imageName: String? {
        ConnectorDirectory.match(id: connectorId, name: connectorName)?.imageName
    }
}
