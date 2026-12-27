import Foundation

public struct ProviderPreset: Decodable, Equatable, Identifiable, Sendable {
    public let id: String
    public let name: String
    public let kind: String
    public let baseUrl: String
    public let needsKey: Bool
    public let keyUrl: URL?

    public init(
        id: String,
        name: String,
        kind: String,
        baseUrl: String,
        needsKey: Bool = true,
        keyUrl: URL? = nil
    ) {
        self.id = id
        self.name = name
        self.kind = kind
        self.baseUrl = baseUrl
        self.needsKey = needsKey
        self.keyUrl = keyUrl
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case name
        case kind
        case baseUrl
        case key
        case keyUrl
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(String.self, forKey: .id)
        self.name = try container.decode(String.self, forKey: .name)
        self.kind = try container.decode(String.self, forKey: .kind)
        self.baseUrl = try container.decode(String.self, forKey: .baseUrl)
        let key = try container.decodeIfPresent(String.self, forKey: .key)
        self.needsKey = key != "none"
        let rawKeyUrl = try container.decodeIfPresent(String.self, forKey: .keyUrl)
        if let rawKeyUrl,
           let url = URL(string: rawKeyUrl),
           url.scheme?.lowercased() == "https",
           let host = url.host,
           !host.isEmpty {
            self.keyUrl = url
        } else {
            self.keyUrl = nil
        }
    }
}

public struct ProviderModelInfo: Decodable, Equatable, Identifiable, Sendable {
    public let id: String
    public let name: String

    public init(id: String, name: String) {
        self.id = id
        self.name = name
    }
}

public struct DetectedProvider: Decodable, Equatable, Identifiable, Sendable {
    public enum State: String, Equatable, Sendable {
        case ready
        case unverified
        case needsStep = "needs_step"
        case notAllowed = "not_allowed"
    }

    public let id: String
    public let kind: String
    public let preset: String?
    public let name: String
    public let baseUrl: String?
    public let state: State
    public let message: String?
    public let models: [ProviderModelInfo]
    public let suggestedModel: String?
    public let providerId: String?

    public init(
        id: String,
        kind: String,
        preset: String? = nil,
        name: String,
        baseUrl: String? = nil,
        state: State = .needsStep,
        message: String? = nil,
        models: [ProviderModelInfo] = [],
        suggestedModel: String? = nil,
        providerId: String? = nil
    ) {
        self.id = id
        self.kind = kind
        self.preset = preset
        self.name = name
        self.baseUrl = baseUrl
        self.state = state
        self.message = message
        self.models = models
        self.suggestedModel = suggestedModel
        self.providerId = providerId
    }

    public var isUsable: Bool {
        state == .ready || state == .unverified
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case kind
        case preset
        case name
        case baseUrl
        case state
        case message
        case models
        case suggestedModel
        case providerId
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(String.self, forKey: .id)
        self.kind = try container.decode(String.self, forKey: .kind)
        self.preset = try container.decodeIfPresent(String.self, forKey: .preset)
        self.name = try container.decode(String.self, forKey: .name)
        self.baseUrl = try container.decodeIfPresent(String.self, forKey: .baseUrl)
        self.state = try container.decodeIfPresent(State.self, forKey: .state) ?? .needsStep
        self.message = try container.decodeIfPresent(String.self, forKey: .message)
        self.models = try container.decodeIfPresent([ProviderModelInfo].self, forKey: .models) ?? []
        self.suggestedModel = try container.decodeIfPresent(String.self, forKey: .suggestedModel)
        self.providerId = try container.decodeIfPresent(String.self, forKey: .providerId)
    }
}

extension DetectedProvider.State: Decodable {
    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let value = try container.decode(String.self)
        self = DetectedProvider.State(rawValue: value) ?? .needsStep
    }
}

public struct ProviderCheck: Encodable, Equatable, Sendable {
    public var kind: String?
    public var baseUrl: String?
    public var providerId: String?
    public var model: String?
    public var apiKey: ProviderPatch.Change
    public var reasoningEffort: ReasoningEffort?

    public init(
        kind: String? = nil,
        baseUrl: String? = nil,
        providerId: String? = nil,
        model: String? = nil,
        apiKey: ProviderPatch.Change = .keep,
        reasoningEffort: ReasoningEffort? = nil
    ) {
        self.kind = kind
        self.baseUrl = baseUrl
        self.providerId = providerId
        self.model = model
        self.apiKey = apiKey
        self.reasoningEffort = reasoningEffort
    }

    private enum CodingKeys: String, CodingKey {
        case kind
        case baseUrl
        case providerId
        case model
        case apiKey
        case reasoningEffort
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        if let kind {
            try container.encode(kind, forKey: .kind)
        }
        if let baseUrl {
            try container.encode(baseUrl, forKey: .baseUrl)
        }
        if let providerId {
            try container.encode(providerId, forKey: .providerId)
        }
        if let model {
            try container.encode(model, forKey: .model)
        }
        switch apiKey {
        case .keep:
            break
        case .set(let value):
            try container.encode(value, forKey: .apiKey)
        case .remove:
            try container.encodeNil(forKey: .apiKey)
        }
        if let reasoningEffort {
            try container.encode(reasoningEffort.rawValue, forKey: .reasoningEffort)
        }
    }
}

public struct ProviderCheckResult: Equatable, Sendable {
    public let keyVerified: Bool
    public let replied: Bool
    public let models: [ProviderModelInfo]
    public let suggestedModel: String?

    public init(
        keyVerified: Bool = false,
        replied: Bool = false,
        models: [ProviderModelInfo] = [],
        suggestedModel: String? = nil
    ) {
        self.keyVerified = keyVerified
        self.replied = replied
        self.models = models
        self.suggestedModel = suggestedModel
    }
}

public enum ProviderCheckReply: Decodable, Equatable, Sendable {
    case passed(ProviderCheckResult)
    case refused(code: String, message: String)

    private enum CodingKeys: String, CodingKey {
        case ok
        case keyVerified
        case reply
        case models
        case suggestedModel
        case error
    }

    private struct ErrorBody: Decodable {
        let code: String
        let message: String
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let ok = try container.decode(Bool.self, forKey: .ok)
        if ok {
            let keyVerified = try container.decodeIfPresent(Bool.self, forKey: .keyVerified) ?? false
            let reply = try container.decodeIfPresent(String.self, forKey: .reply)
            let models = try container.decodeIfPresent([ProviderModelInfo].self, forKey: .models) ?? []
            let suggestedModel = try container.decodeIfPresent(String.self, forKey: .suggestedModel)
            self = .passed(ProviderCheckResult(
                keyVerified: keyVerified,
                replied: reply == "received",
                models: models,
                suggestedModel: suggestedModel
            ))
        } else {
            let error = try container.decode(ErrorBody.self, forKey: .error)
            self = .refused(code: error.code, message: error.message)
        }
    }
}

public enum ProviderCheckOutcome: Equatable, Sendable {
    case passed(ProviderCheckResult)
    case refused(code: String, message: String)
    case failed(String)
    case needsAdminToken
    case cancelled
}
