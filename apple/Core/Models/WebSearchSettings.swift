import Foundation

public enum WebSearchProvider: String, CaseIterable, Codable, Equatable, Sendable, Identifiable {
    case auto
    case duckduckgo
    case brave
    case tavily
    case searxng

    public var id: String {
        rawValue
    }

    public var displayName: String {
        switch self {
        case .auto:
            return "Auto"
        case .duckduckgo:
            return "DuckDuckGo"
        case .brave:
            return "Brave"
        case .tavily:
            return "Tavily"
        case .searxng:
            return "SearXNG"
        }
    }
}

public enum WebSecretSource: String, Codable, Equatable, Sendable {
    case saved
    case env
    case none

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = (try? container.decode(String.self)) ?? ""
        self = WebSecretSource(rawValue: raw) ?? .none
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

public struct WebSearchStatus: Decodable, Equatable, Sendable {
    public let activeProvider: WebSearchProvider
    public let configuredProvider: WebSearchProvider
    public let provider: WebSearchProvider
    public let hasBraveApiKey: Bool
    public let hasTavilyApiKey: Bool
    public let braveApiKeySource: WebSecretSource
    public let tavilyApiKeySource: WebSecretSource
    public let searxngUrl: String?
    public let searxngUrlSource: WebSecretSource
    public let canManage: Bool
    public let requiresAdminToken: Bool

    public init(
        activeProvider: WebSearchProvider = .duckduckgo,
        configuredProvider: WebSearchProvider = .auto,
        provider: WebSearchProvider? = nil,
        hasBraveApiKey: Bool = false,
        hasTavilyApiKey: Bool = false,
        braveApiKeySource: WebSecretSource = .none,
        tavilyApiKeySource: WebSecretSource = .none,
        searxngUrl: String? = nil,
        searxngUrlSource: WebSecretSource = .none,
        canManage: Bool = false,
        requiresAdminToken: Bool = false
    ) {
        self.activeProvider = activeProvider
        self.configuredProvider = configuredProvider
        self.provider = provider ?? configuredProvider
        self.hasBraveApiKey = hasBraveApiKey
        self.hasTavilyApiKey = hasTavilyApiKey
        self.braveApiKeySource = braveApiKeySource
        self.tavilyApiKeySource = tavilyApiKeySource
        self.searxngUrl = searxngUrl
        self.searxngUrlSource = searxngUrlSource
        self.canManage = canManage
        self.requiresAdminToken = requiresAdminToken
    }

    private enum CodingKeys: String, CodingKey {
        case activeProvider
        case configuredProvider
        case provider
        case hasBraveApiKey
        case hasTavilyApiKey
        case braveApiKeySource
        case tavilyApiKeySource
        case searxngUrl
        case searxngUrlSource
        case canManage
        case requiresAdminToken
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let configured =
            (try? container.decodeIfPresent(WebSearchProvider.self, forKey: .configuredProvider)) ?? .auto
        let active =
            (try? container.decodeIfPresent(WebSearchProvider.self, forKey: .activeProvider)) ?? configured
        let provider =
            (try? container.decodeIfPresent(WebSearchProvider.self, forKey: .provider)) ?? configured
        self.configuredProvider = configured
        self.activeProvider = active
        self.provider = provider
        self.hasBraveApiKey = (try? container.decodeIfPresent(Bool.self, forKey: .hasBraveApiKey)) ?? false
        self.hasTavilyApiKey = (try? container.decodeIfPresent(Bool.self, forKey: .hasTavilyApiKey)) ?? false
        self.braveApiKeySource =
            (try? container.decodeIfPresent(WebSecretSource.self, forKey: .braveApiKeySource)) ?? .none
        self.tavilyApiKeySource =
            (try? container.decodeIfPresent(WebSecretSource.self, forKey: .tavilyApiKeySource)) ?? .none
        if let url = try? container.decode(String.self, forKey: .searxngUrl) {
            self.searxngUrl = url
        } else {
            self.searxngUrl = nil
        }
        self.searxngUrlSource =
            (try? container.decodeIfPresent(WebSecretSource.self, forKey: .searxngUrlSource)) ?? .none
        self.canManage = (try? container.decodeIfPresent(Bool.self, forKey: .canManage)) ?? false
        self.requiresAdminToken =
            (try? container.decodeIfPresent(Bool.self, forKey: .requiresAdminToken)) ?? false
    }
}

public struct WebSearchConfigResponse: Decodable, Equatable, Sendable {
    public let search: WebSearchStatus

    public init(search: WebSearchStatus = WebSearchStatus()) {
        self.search = search
    }

    private enum CodingKeys: String, CodingKey {
        case search
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.search = (try? container.decodeIfPresent(WebSearchStatus.self, forKey: .search)) ?? WebSearchStatus()
    }
}

public struct WebSearchSettingsPatch: Encodable, Equatable, Sendable {
    public var provider: WebSearchProvider?
    public var braveApiKey: ProviderPatch.Change
    public var tavilyApiKey: ProviderPatch.Change
    public var searxngUrl: ProviderPatch.Change

    public init(
        provider: WebSearchProvider? = nil,
        braveApiKey: ProviderPatch.Change = .keep,
        tavilyApiKey: ProviderPatch.Change = .keep,
        searxngUrl: ProviderPatch.Change = .keep
    ) {
        self.provider = provider
        self.braveApiKey = braveApiKey
        self.tavilyApiKey = tavilyApiKey
        self.searxngUrl = searxngUrl
    }

    public var isEmpty: Bool {
        provider == nil
            && braveApiKey == .keep
            && tavilyApiKey == .keep
            && searxngUrl == .keep
    }

    private enum CodingKeys: String, CodingKey {
        case provider
        case braveApiKey
        case tavilyApiKey
        case searxngUrl
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        if let provider {
            try container.encode(provider.rawValue, forKey: .provider)
        }
        switch braveApiKey {
        case .keep:
            break
        case .set(let value):
            try container.encode(value, forKey: .braveApiKey)
        case .remove:
            try container.encodeNil(forKey: .braveApiKey)
        }
        switch tavilyApiKey {
        case .keep:
            break
        case .set(let value):
            try container.encode(value, forKey: .tavilyApiKey)
        case .remove:
            try container.encodeNil(forKey: .tavilyApiKey)
        }
        switch searxngUrl {
        case .keep:
            break
        case .set(let value):
            try container.encode(value, forKey: .searxngUrl)
        case .remove:
            try container.encodeNil(forKey: .searxngUrl)
        }
    }
}
