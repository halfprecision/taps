import Foundation

public struct Provider: Decodable, Equatable, Sendable, Identifiable {
    public let id: String
    public let name: String?
    public let kind: String?
    public let available: Bool?
    public let source: String?
    public let enabled: Bool?
    public let baseUrl: String?
    public let hasApiKey: Bool?
    public let apiKeyPreview: String?
    public let defaultModel: String?
    public let preset: String?

    public init(
        id: String,
        name: String? = nil,
        kind: String? = nil,
        available: Bool? = nil,
        source: String? = nil,
        enabled: Bool? = nil,
        baseUrl: String? = nil,
        hasApiKey: Bool? = nil,
        apiKeyPreview: String? = nil,
        defaultModel: String? = nil,
        preset: String? = nil
    ) {
        self.id = id
        self.name = name
        self.kind = kind
        self.available = available
        self.source = source
        self.enabled = enabled
        self.baseUrl = baseUrl
        self.hasApiKey = hasApiKey
        self.apiKeyPreview = apiKeyPreview
        self.defaultModel = defaultModel
        self.preset = preset
    }

    public var displayName: String {
        if let name, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return name
        }
        return id
    }

    public var isManaged: Bool {
        source == "managed"
    }

    public var usesAPI: Bool {
        kind == "chat-completions"
    }

    public var pickerLabel: String {
        if available == false {
            return "\(displayName) (unavailable)"
        }
        return displayName
    }
}

public struct CommandProvider: Decodable, Equatable, Sendable, Identifiable {
    public let kind: String
    public let name: String
    public let available: Bool

    public var id: String {
        kind
    }

    public init(kind: String, name: String, available: Bool) {
        self.kind = kind
        self.name = name
        self.available = available
    }
}

public struct ProviderListing: Decodable, Equatable, Sendable {
    public let providers: [Provider]
    public let canManageProviders: Bool
    public let requiresAdminToken: Bool
    public let commandProviders: [CommandProvider]
    public let supportsManagement: Bool
    public let presets: [ProviderPreset]
    public let supportsSetup: Bool

    public init(
        providers: [Provider] = [],
        canManageProviders: Bool = false,
        requiresAdminToken: Bool = false,
        commandProviders: [CommandProvider] = [],
        supportsManagement: Bool = false,
        presets: [ProviderPreset] = [],
        supportsSetup: Bool = false
    ) {
        self.providers = providers
        self.canManageProviders = canManageProviders
        self.requiresAdminToken = requiresAdminToken
        self.commandProviders = commandProviders
        self.supportsManagement = supportsManagement
        self.presets = presets
        self.supportsSetup = supportsSetup
    }

    private enum CodingKeys: String, CodingKey {
        case providers
        case canManageProviders
        case requiresAdminToken
        case cliProviders
        case presets
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.providers = try container.decodeIfPresent([Provider].self, forKey: .providers) ?? []
        self.canManageProviders = try container.decodeIfPresent(Bool.self, forKey: .canManageProviders) ?? false
        self.requiresAdminToken = try container.decodeIfPresent(Bool.self, forKey: .requiresAdminToken) ?? false
        self.commandProviders = try container.decodeIfPresent([CommandProvider].self, forKey: .cliProviders) ?? []
        self.supportsManagement = container.contains(.canManageProviders)
        self.presets = try container.decodeIfPresent([ProviderPreset].self, forKey: .presets) ?? []
        self.supportsSetup = container.contains(.presets)
    }
}

public struct ProviderCreate: Encodable, Equatable, Sendable {
    public var kind: String
    public var name: String?
    public var baseUrl: String?
    public var apiKey: String?
    public var defaultModel: String?

    public init(
        kind: String,
        name: String? = nil,
        baseUrl: String? = nil,
        apiKey: String? = nil,
        defaultModel: String? = nil
    ) {
        self.kind = kind
        self.name = name
        self.baseUrl = baseUrl
        self.apiKey = apiKey
        self.defaultModel = defaultModel
    }

    private enum CodingKeys: String, CodingKey {
        case kind
        case name
        case baseUrl
        case apiKey
        case defaultModel
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(kind, forKey: .kind)
        if let name {
            try container.encode(name, forKey: .name)
        }
        if let baseUrl {
            try container.encode(baseUrl, forKey: .baseUrl)
        }
        if let apiKey {
            try container.encode(apiKey, forKey: .apiKey)
        }
        if let defaultModel {
            try container.encode(defaultModel, forKey: .defaultModel)
        }
    }
}

public struct ProviderPatch: Encodable, Equatable, Sendable {
    public enum Change: Equatable, Sendable {
        case keep
        case set(String)
        case remove
    }

    public var name: String?
    public var baseUrl: String?
    public var enabled: Bool?
    public var apiKey: Change
    public var defaultModel: Change

    public init(
        name: String? = nil,
        baseUrl: String? = nil,
        enabled: Bool? = nil,
        apiKey: Change = .keep,
        defaultModel: Change = .keep
    ) {
        self.name = name
        self.baseUrl = baseUrl
        self.enabled = enabled
        self.apiKey = apiKey
        self.defaultModel = defaultModel
    }

    public var isEmpty: Bool {
        name == nil && baseUrl == nil && enabled == nil && apiKey == .keep && defaultModel == .keep
    }

    private enum CodingKeys: String, CodingKey {
        case name
        case baseUrl
        case enabled
        case apiKey
        case defaultModel
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        if let name {
            try container.encode(name, forKey: .name)
        }
        if let baseUrl {
            try container.encode(baseUrl, forKey: .baseUrl)
        }
        if let enabled {
            try container.encode(enabled, forKey: .enabled)
        }
        switch apiKey {
        case .keep:
            break
        case .set(let value):
            try container.encode(value, forKey: .apiKey)
        case .remove:
            try container.encodeNil(forKey: .apiKey)
        }
        switch defaultModel {
        case .keep:
            break
        case .set(let value):
            try container.encode(value, forKey: .defaultModel)
        case .remove:
            try container.encodeNil(forKey: .defaultModel)
        }
    }
}

public struct ProviderDraft: Equatable, Sendable {
    public var kind: String
    public var name: String
    public var baseUrl: String
    public var apiKey: String
    public var removesKey: Bool
    public var defaultModel: String
    public var enabled: Bool

    public init() {
        self.kind = "chat-completions"
        self.name = ""
        self.baseUrl = ""
        self.apiKey = ""
        self.removesKey = false
        self.defaultModel = ""
        self.enabled = true
    }

    public init(provider: Provider) {
        self.kind = provider.kind ?? "chat-completions"
        self.name = provider.name ?? ""
        self.baseUrl = provider.baseUrl ?? ""
        self.apiKey = ""
        self.removesKey = false
        self.defaultModel = provider.defaultModel ?? ""
        self.enabled = provider.enabled ?? true
    }

    private var isAPI: Bool {
        kind == "chat-completions"
    }

    private var trimmedName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var trimmedBaseUrl: String {
        baseUrl.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var trimmedApiKey: String {
        apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var trimmedDefaultModel: String {
        defaultModel.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public func canSave(isNew: Bool) -> Bool {
        if isAPI {
            return !trimmedName.isEmpty && !trimmedBaseUrl.isEmpty
        }
        if isNew {
            return !kind.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        return true
    }

    public func create() -> ProviderCreate {
        let nameValue = trimmedName.isEmpty ? nil : trimmedName
        let modelValue = trimmedDefaultModel.isEmpty ? nil : trimmedDefaultModel
        if isAPI {
            return ProviderCreate(
                kind: "chat-completions",
                name: nameValue,
                baseUrl: trimmedBaseUrl.isEmpty ? nil : trimmedBaseUrl,
                apiKey: trimmedApiKey.isEmpty ? nil : trimmedApiKey,
                defaultModel: modelValue
            )
        }
        return ProviderCreate(
            kind: kind,
            name: nameValue,
            baseUrl: nil,
            apiKey: nil,
            defaultModel: modelValue
        )
    }

    public func patch(from provider: Provider) -> ProviderPatch {
        var patch = ProviderPatch()
        if trimmedName != (provider.name ?? "") {
            patch.name = trimmedName
        }
        if isAPI {
            if trimmedBaseUrl != (provider.baseUrl ?? "") {
                patch.baseUrl = trimmedBaseUrl
            }
            if removesKey {
                patch.apiKey = .remove
            } else if !trimmedApiKey.isEmpty {
                patch.apiKey = .set(trimmedApiKey)
            }
        }
        let existingModel = provider.defaultModel ?? ""
        if trimmedDefaultModel.isEmpty {
            if !existingModel.isEmpty {
                patch.defaultModel = .remove
            }
        } else if trimmedDefaultModel != existingModel {
            patch.defaultModel = .set(trimmedDefaultModel)
        }
        if enabled != (provider.enabled ?? true) {
            patch.enabled = enabled
        }
        return patch
    }
}
