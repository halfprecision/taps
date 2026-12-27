import Foundation

public enum RoutineSchedule: Codable, Equatable, Hashable, Sendable {
    case cron(expression: String)
    case interval(everyMinutes: Int)

    private enum CodingKeys: String, CodingKey {
        case type
        case expression
        case everyMinutes
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let type = try container.decode(String.self, forKey: .type)
        switch type {
        case "cron":
            self = .cron(expression: try container.decode(String.self, forKey: .expression))
        case "interval":
            self = .interval(everyMinutes: try container.decode(Int.self, forKey: .everyMinutes))
        default:
            throw DecodingError.dataCorruptedError(
                forKey: .type,
                in: container,
                debugDescription: "Unknown routine schedule type."
            )
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .cron(let expression):
            try container.encode("cron", forKey: .type)
            try container.encode(expression, forKey: .expression)
        case .interval(let everyMinutes):
            try container.encode("interval", forKey: .type)
            try container.encode(everyMinutes, forKey: .everyMinutes)
        }
    }

    public var isInterval: Bool {
        if case .interval = self {
            return true
        }
        return false
    }
}

public enum RoutineRunStatus: String, Codable, Equatable, Hashable, Sendable {
    case queued
    case running
    case waitingApproval = "waiting_approval"
    case completed
    case failed
    case canceled
    case skipped
    case unknown

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        self = RoutineRunStatus(rawValue: raw) ?? .unknown
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }

    public var isActive: Bool {
        switch self {
        case .queued, .running, .waitingApproval:
            return true
        case .completed, .failed, .canceled, .skipped, .unknown:
            return false
        }
    }

    public var isFinished: Bool {
        switch self {
        case .completed, .failed, .canceled, .skipped:
            return true
        case .queued, .running, .waitingApproval, .unknown:
            return false
        }
    }

    public var label: String {
        switch self {
        case .queued:
            return "Queued"
        case .running:
            return "Running"
        case .waitingApproval:
            return "Waiting for approval"
        case .completed:
            return "Completed"
        case .failed:
            return "Failed"
        case .canceled:
            return "Canceled"
        case .skipped:
            return "Skipped"
        case .unknown:
            return "Unknown"
        }
    }
}

public enum RoutineRunTrigger: String, Codable, Equatable, Hashable, Sendable {
    case scheduled
    case manual
    case unknown

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        self = RoutineRunTrigger(rawValue: raw) ?? .unknown
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }

    public var label: String {
        switch self {
        case .scheduled:
            return "Scheduled"
        case .manual:
            return "Run now"
        case .unknown:
            return "Run"
        }
    }
}

public enum RoutineSkipReason: String, Codable, Equatable, Hashable, Sendable {
    case stillRunning = "still_running"
    case serverOffline = "server_offline"
    case unknown

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        self = RoutineSkipReason(rawValue: raw) ?? .unknown
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }

    public var label: String {
        switch self {
        case .stillRunning:
            return "Skipped because the last run was still going."
        case .serverOffline:
            return "Skipped because the server was off."
        case .unknown:
            return "Skipped."
        }
    }
}

public struct RoutineRun: Codable, Equatable, Sendable, Identifiable {
    public let id: String
    public let routineId: String
    public let taskId: String?
    public let trigger: RoutineRunTrigger
    public let status: RoutineRunStatus
    public let scheduledFor: Date?
    public let skipReason: RoutineSkipReason?
    public let summary: String?
    public let errorMessage: String?
    public let startedAt: Date
    public let completedAt: Date?

    public init(
        id: String,
        routineId: String,
        taskId: String? = nil,
        trigger: RoutineRunTrigger = .scheduled,
        status: RoutineRunStatus,
        scheduledFor: Date? = nil,
        skipReason: RoutineSkipReason? = nil,
        summary: String? = nil,
        errorMessage: String? = nil,
        startedAt: Date,
        completedAt: Date? = nil
    ) {
        self.id = id
        self.routineId = routineId
        self.taskId = taskId
        self.trigger = trigger
        self.status = status
        self.scheduledFor = scheduledFor
        self.skipReason = skipReason
        self.summary = summary
        self.errorMessage = errorMessage
        self.startedAt = startedAt
        self.completedAt = completedAt
    }
}

public struct Routine: Codable, Equatable, Sendable, Identifiable {
    public let id: String
    public let botId: String
    public let title: String
    public let prompt: String
    public let schedule: RoutineSchedule
    public let timeZone: String
    public let enabled: Bool
    public let nextRunAt: Date?
    public let lastRun: RoutineRun?
    public let createdAt: Date
    public let updatedAt: Date

    public init(
        id: String,
        botId: String,
        title: String,
        prompt: String,
        schedule: RoutineSchedule,
        timeZone: String,
        enabled: Bool = true,
        nextRunAt: Date? = nil,
        lastRun: RoutineRun? = nil,
        createdAt: Date,
        updatedAt: Date
    ) {
        self.id = id
        self.botId = botId
        self.title = title
        self.prompt = prompt
        self.schedule = schedule
        self.timeZone = timeZone
        self.enabled = enabled
        self.nextRunAt = nextRunAt
        self.lastRun = lastRun
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    public func with(enabled: Bool, nextRunAt: Date?) -> Routine {
        Routine(
            id: id,
            botId: botId,
            title: title,
            prompt: prompt,
            schedule: schedule,
            timeZone: timeZone,
            enabled: enabled,
            nextRunAt: nextRunAt,
            lastRun: lastRun,
            createdAt: createdAt,
            updatedAt: updatedAt
        )
    }
}

public struct RoutineCreate: Encodable, Equatable, Sendable {
    public var botId: String
    public var title: String
    public var prompt: String
    public var schedule: RoutineSchedule
    public var timeZone: String
    public var enabled: Bool?

    public init(
        botId: String,
        title: String,
        prompt: String,
        schedule: RoutineSchedule,
        timeZone: String,
        enabled: Bool? = nil
    ) {
        self.botId = botId
        self.title = title
        self.prompt = prompt
        self.schedule = schedule
        self.timeZone = timeZone
        self.enabled = enabled
    }
}

public struct RoutinePatch: Encodable, Equatable, Sendable {
    public var title: String?
    public var prompt: String?
    public var schedule: RoutineSchedule?
    public var timeZone: String?
    public var enabled: Bool?

    public init(
        title: String? = nil,
        prompt: String? = nil,
        schedule: RoutineSchedule? = nil,
        timeZone: String? = nil,
        enabled: Bool? = nil
    ) {
        self.title = title
        self.prompt = prompt
        self.schedule = schedule
        self.timeZone = timeZone
        self.enabled = enabled
    }

    public var isEmpty: Bool {
        title == nil && prompt == nil && schedule == nil
            && timeZone == nil && enabled == nil
    }
}
