import Foundation

public enum TaskStatus: String, Decodable, Equatable, Hashable, Sendable {
    case queued
    case running
    case waitingApproval = "waiting_approval"
    case completed
    case failed
    case canceled
    case unknown

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        self = TaskStatus(rawValue: raw) ?? .unknown
    }

    public var isFinished: Bool {
        switch self {
        case .completed, .failed, .canceled:
            return true
        case .queued, .running, .waitingApproval, .unknown:
            return false
        }
    }
}

public struct TaskFailure: Decodable, Equatable, Sendable {
    public let code: String
    public let message: String

    public init(code: String, message: String) {
        self.code = code
        self.message = message
    }
}

public struct TaskListItem: Decodable, Equatable, Sendable, Identifiable {
    public let id: String
    public let botId: String
    public let chatId: String?
    public let title: String
    public let status: TaskStatus
    public let summary: String?
    public let error: TaskFailure?
    public let createdAt: Date
    public let updatedAt: Date
    public let startedAt: Date?
    public let completedAt: Date?
    public let routineId: String?

    public init(
        id: String,
        botId: String,
        chatId: String? = nil,
        title: String,
        status: TaskStatus,
        summary: String? = nil,
        error: TaskFailure? = nil,
        createdAt: Date,
        updatedAt: Date,
        startedAt: Date? = nil,
        completedAt: Date? = nil,
        routineId: String? = nil
    ) {
        self.id = id
        self.botId = botId
        self.chatId = chatId
        self.title = title
        self.status = status
        self.summary = summary
        self.error = error
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.startedAt = startedAt
        self.completedAt = completedAt
        self.routineId = routineId
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case botId
        case chatId
        case title
        case status
        case summary
        case error
        case createdAt
        case updatedAt
        case startedAt
        case completedAt
        case routineId
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(String.self, forKey: .id)
        self.botId = try container.decode(String.self, forKey: .botId)
        self.chatId = try container.decodeIfPresent(String.self, forKey: .chatId)
        self.title = try container.decode(String.self, forKey: .title)
        self.status = try container.decode(TaskStatus.self, forKey: .status)
        self.summary = try container.decodeIfPresent(String.self, forKey: .summary)
        self.error = try container.decodeIfPresent(TaskFailure.self, forKey: .error)
        self.createdAt = try container.decode(Date.self, forKey: .createdAt)
        self.updatedAt = try container.decode(Date.self, forKey: .updatedAt)
        self.startedAt = try container.decodeIfPresent(Date.self, forKey: .startedAt)
        self.completedAt = try container.decodeIfPresent(Date.self, forKey: .completedAt)
        self.routineId = try container.decodeIfPresent(String.self, forKey: .routineId)
    }
}

public struct TaskRecord: Decodable, Equatable, Sendable, Identifiable {
    public let item: TaskListItem
    public let prompt: String
    public let result: String?

    public var id: String {
        return item.id
    }

    public init(
        item: TaskListItem,
        prompt: String,
        result: String? = nil
    ) {
        self.item = item
        self.prompt = prompt
        self.result = result
    }

    private enum CodingKeys: String, CodingKey {
        case prompt
        case result
    }

    public init(from decoder: Decoder) throws {
        self.item = try TaskListItem(from: decoder)
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.prompt = try container.decode(String.self, forKey: .prompt)
        self.result = try container.decodeIfPresent(String.self, forKey: .result)
    }
}

public struct TaskEventRecord: Decodable, Equatable, Sendable, Identifiable {
    public enum Kind: String, Decodable, Equatable, Sendable {
        case created
        case started
        case progress
        case completed
        case failed
        case canceled
        case unknown

        public init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            let raw = try container.decode(String.self)
            self = Kind(rawValue: raw) ?? .unknown
        }
    }

    public let id: Int
    public let taskId: String
    public let kind: Kind
    public let message: String
    public let createdAt: Date

    public init(
        id: Int,
        taskId: String,
        kind: Kind,
        message: String,
        createdAt: Date
    ) {
        self.id = id
        self.taskId = taskId
        self.kind = kind
        self.message = message
        self.createdAt = createdAt
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case taskId
        case kind = "type"
        case message
        case createdAt
    }
}

public struct TaskDetail: Decodable, Equatable, Sendable {
    public let task: TaskRecord
    public let events: [TaskEventRecord]

    public init(task: TaskRecord, events: [TaskEventRecord]) {
        self.task = task
        self.events = events
    }
}

public enum TaskStreamEvent: Decodable, Equatable, Sendable {
    case created(TaskListItem)
    case updated(TaskListItem)
    case completed(TaskListItem)
    case failed(TaskListItem)
    case canceled(TaskListItem)
    case deleted(taskId: String, botId: String, chatId: String?)
    case progress(taskId: String, botId: String, chatId: String?, event: TaskEventRecord)
    case approvalCreated(Approval)
    case approvalUpdated(Approval)
    case unknown(type: String)

    public var isTerminal: Bool {
        switch self {
        case .completed, .failed, .canceled, .deleted:
            return true
        case .created, .updated, .progress, .approvalCreated, .approvalUpdated, .unknown:
            return false
        }
    }

    public var task: TaskListItem? {
        switch self {
        case .created(let item),
             .updated(let item),
             .completed(let item),
             .failed(let item),
             .canceled(let item):
            return item
        case .deleted, .progress, .approvalCreated, .approvalUpdated, .unknown:
            return nil
        }
    }

    private enum CodingKeys: String, CodingKey {
        case type
        case task
        case taskId
        case botId
        case chatId
        case event
        case approval
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let type = try container.decode(String.self, forKey: .type)
        switch type {
        case "task.created":
            self = .created(try container.decode(TaskListItem.self, forKey: .task))
        case "task.updated":
            self = .updated(try container.decode(TaskListItem.self, forKey: .task))
        case "task.progress":
            self = .progress(
                taskId: try container.decode(String.self, forKey: .taskId),
                botId: try container.decode(String.self, forKey: .botId),
                chatId: try container.decodeIfPresent(String.self, forKey: .chatId),
                event: try container.decode(TaskEventRecord.self, forKey: .event)
            )
        case "task.completed":
            self = .completed(try container.decode(TaskListItem.self, forKey: .task))
        case "task.failed":
            self = .failed(try container.decode(TaskListItem.self, forKey: .task))
        case "task.canceled":
            self = .canceled(try container.decode(TaskListItem.self, forKey: .task))
        case "task.deleted":
            self = .deleted(
                taskId: try container.decode(String.self, forKey: .taskId),
                botId: try container.decode(String.self, forKey: .botId),
                chatId: try container.decodeIfPresent(String.self, forKey: .chatId)
            )
        case "approval.created":
            self = .approvalCreated(try container.decode(Approval.self, forKey: .approval))
        case "approval.updated":
            self = .approvalUpdated(try container.decode(Approval.self, forKey: .approval))
        default:
            self = .unknown(type: type)
        }
    }
}
