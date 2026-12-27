import Foundation

public enum ConnectorTransport: Decodable, Equatable, Sendable {
    case streamableHTTP
    case stdio
    case unknown(String)

    public init(_ text: String) {
        switch text {
        case "streamable-http":
            self = .streamableHTTP
        case "stdio":
            self = .stdio
        default:
            self = .unknown(text)
        }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let text = try container.decode(String.self)
        self.init(text)
    }

    public var text: String {
        switch self {
        case .streamableHTTP:
            return "streamable-http"
        case .stdio:
            return "stdio"
        case .unknown(let text):
            return text
        }
    }
}

public enum ConnectorSource: Decodable, Equatable, Sendable {
    case config
    case managed
    case unknown(String)

    public init(_ text: String) {
        switch text {
        case "config":
            self = .config
        case "managed":
            self = .managed
        default:
            self = .unknown(text)
        }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let text = try container.decode(String.self)
        self.init(text)
    }

    public var text: String {
        switch self {
        case .config:
            return "config"
        case .managed:
            return "managed"
        case .unknown(let text):
            return text
        }
    }
}

public enum ConnectorStatus: Decodable, Equatable, Sendable {
    case connected
    case error
    case disabled
    case disconnected
    case unknown(String)

    public init(_ text: String) {
        switch text {
        case "connected":
            self = .connected
        case "error":
            self = .error
        case "disabled":
            self = .disabled
        case "disconnected":
            self = .disconnected
        default:
            self = .unknown(text)
        }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let text = try container.decode(String.self)
        self.init(text)
    }

    public var text: String {
        switch self {
        case .connected:
            return "connected"
        case .error:
            return "error"
        case .disabled:
            return "disabled"
        case .disconnected:
            return "disconnected"
        case .unknown(let text):
            return text
        }
    }
}

public enum ConnectorApprovalMode: Decodable, Equatable, Sendable {
    case changes
    case always
    case never
    case unknown(String)

    public init(_ text: String) {
        switch text {
        case "changes":
            self = .changes
        case "always":
            self = .always
        case "never":
            self = .never
        default:
            self = .unknown(text)
        }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let text = try container.decode(String.self)
        self.init(text)
    }

    public var text: String {
        switch self {
        case .changes:
            return "changes"
        case .always:
            return "always"
        case .never:
            return "never"
        case .unknown(let text):
            return text
        }
    }

    public var title: String {
        switch self {
        case .changes:
            return "Changes"
        case .always:
            return "Always"
        case .never:
            return "Never"
        case .unknown(let text):
            return text
        }
    }

    public var detail: String {
        switch self {
        case .changes:
            return "Before it changes something"
        case .always:
            return "Before everything it does"
        case .never:
            return "It never asks"
        case .unknown:
            return ""
        }
    }

    public var isUnknown: Bool {
        if case .unknown = self {
            return true
        }
        return false
    }
}

public struct ConnectorTool: Decodable, Equatable, Sendable, Identifiable {
    public let name: String
    public let description: String
    public let offeredAs: String
    public let access: String?

    public var id: String {
        offeredAs
    }

    public init(
        name: String,
        description: String = "",
        offeredAs: String,
        access: String? = nil
    ) {
        self.name = name
        self.description = description
        self.offeredAs = offeredAs
        self.access = access
    }

    private enum CodingKeys: String, CodingKey {
        case name
        case description
        case offeredAs
        case access
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.name = try container.decode(String.self, forKey: .name)
        self.description = try container.decodeIfPresent(String.self, forKey: .description) ?? ""
        self.offeredAs = try container.decode(String.self, forKey: .offeredAs)
        self.access = try container.decodeIfPresent(String.self, forKey: .access)
    }
}

public struct ConnectorKeyPreview: Decodable, Equatable, Sendable {
    public let name: String
    public let preview: String

    public init(name: String, preview: String) {
        self.name = name
        self.preview = preview
    }
}

public struct Connector: Decodable, Equatable, Sendable, Identifiable {
    public let id: String
    public let name: String
    public let transport: ConnectorTransport
    public let enabled: Bool
    public let approval: ConnectorApprovalMode
    /// False for an older server that does not send the setting: it never asks first and refuses the field.
    public let supportsApproval: Bool
    public let source: ConnectorSource
    public let status: ConnectorStatus
    public let lastError: String?
    public let tools: [ConnectorTool]
    public let url: String?
    public let headers: [ConnectorKeyPreview]?
    public let command: String?
    public let args: [String]?
    public let env: [ConnectorKeyPreview]?
    public let createdAt: Date?
    public let updatedAt: Date?

    public init(
        id: String,
        name: String,
        transport: ConnectorTransport,
        enabled: Bool,
        approval: ConnectorApprovalMode = .changes,
        supportsApproval: Bool = true,
        source: ConnectorSource,
        status: ConnectorStatus,
        lastError: String? = nil,
        tools: [ConnectorTool] = [],
        url: String? = nil,
        headers: [ConnectorKeyPreview]? = nil,
        command: String? = nil,
        args: [String]? = nil,
        env: [ConnectorKeyPreview]? = nil,
        createdAt: Date? = nil,
        updatedAt: Date? = nil
    ) {
        self.id = id
        self.name = name
        self.transport = transport
        self.enabled = enabled
        self.approval = approval
        self.supportsApproval = supportsApproval
        self.source = source
        self.status = status
        self.lastError = lastError
        self.tools = tools
        self.url = url
        self.headers = headers
        self.command = command
        self.args = args
        self.env = env
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case name
        case transport
        case enabled
        case approval
        case source
        case status
        case lastError
        case tools
        case url
        case headers
        case command
        case args
        case env
        case createdAt
        case updatedAt
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(String.self, forKey: .id)
        self.name = try container.decode(String.self, forKey: .name)
        self.transport = try container.decode(ConnectorTransport.self, forKey: .transport)
        self.enabled = try container.decode(Bool.self, forKey: .enabled)
        // A shape this app does not know counts as no setting at all, and must not hide the connector.
        let sentApproval = try? container.decodeIfPresent(ConnectorApprovalMode.self, forKey: .approval)
        self.approval = sentApproval ?? .changes
        self.supportsApproval = sentApproval != nil
        self.source = try container.decode(ConnectorSource.self, forKey: .source)
        self.status = try container.decode(ConnectorStatus.self, forKey: .status)
        self.lastError = try container.decodeIfPresent(String.self, forKey: .lastError)
        self.tools = try container.decodeIfPresent([ConnectorTool].self, forKey: .tools) ?? []
        self.url = try container.decodeIfPresent(String.self, forKey: .url)
        self.headers = try container.decodeIfPresent([ConnectorKeyPreview].self, forKey: .headers)
        self.command = try container.decodeIfPresent(String.self, forKey: .command)
        self.args = try container.decodeIfPresent([String].self, forKey: .args)
        self.env = try container.decodeIfPresent([ConnectorKeyPreview].self, forKey: .env)
        self.createdAt = try container.decodeIfPresent(Date.self, forKey: .createdAt)
        self.updatedAt = try container.decodeIfPresent(Date.self, forKey: .updatedAt)
    }

    public var isManaged: Bool {
        source == .managed
    }

    public var displayName: String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            return trimmed
        }
        return id
    }
}

public struct ConnectorListing: Decodable, Equatable, Sendable {
    public let connectors: [Connector]
    public let canManageConnectors: Bool
    public let requiresAdminToken: Bool
    public let stdioConnectorsAllowed: Bool

    public init(
        connectors: [Connector] = [],
        canManageConnectors: Bool = false,
        requiresAdminToken: Bool = false,
        stdioConnectorsAllowed: Bool = false
    ) {
        self.connectors = connectors
        self.canManageConnectors = canManageConnectors
        self.requiresAdminToken = requiresAdminToken
        self.stdioConnectorsAllowed = stdioConnectorsAllowed
    }
}

public struct ConnectorCreate: Encodable, Equatable, Sendable {
    public enum Connection: Equatable, Sendable {
        case http(url: String, headers: [String: String])
        case stdio(command: String, args: [String], env: [String: String])
    }

    public var name: String
    public var id: String?
    public var enabled: Bool?
    public var approval: ConnectorApprovalMode?
    public var connection: Connection

    public init(
        name: String,
        id: String? = nil,
        enabled: Bool? = nil,
        approval: ConnectorApprovalMode? = nil,
        connection: Connection
    ) {
        self.name = name
        self.id = id
        self.enabled = enabled
        self.approval = approval
        self.connection = connection
    }

    private enum CodingKeys: String, CodingKey {
        case name
        case id
        case enabled
        case approval
        case transport
        case url
        case headers
        case command
        case args
        case env
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(name, forKey: .name)
        if let id {
            try container.encode(id, forKey: .id)
        }
        if let enabled {
            try container.encode(enabled, forKey: .enabled)
        }
        if let approval {
            try container.encode(approval.text, forKey: .approval)
        }
        switch connection {
        case .http(let url, let headers):
            try container.encode("streamable-http", forKey: .transport)
            try container.encode(url, forKey: .url)
            if !headers.isEmpty {
                try container.encode(headers, forKey: .headers)
            }
        case .stdio(let command, let args, let env):
            try container.encode("stdio", forKey: .transport)
            try container.encode(command, forKey: .command)
            if !args.isEmpty {
                try container.encode(args, forKey: .args)
            }
            if !env.isEmpty {
                try container.encode(env, forKey: .env)
            }
        }
    }
}

private struct PatchValue: Encodable {
    let value: String?

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        if let value {
            try container.encode(value)
        } else {
            try container.encodeNil()
        }
    }
}

public struct ConnectorPatch: Encodable, Equatable, Sendable {
    public enum Values: Equatable, Sendable {
        case keep
        case merge([String: String?])
        case removeAll
    }

    public var name: String?
    public var enabled: Bool?
    public var approval: ConnectorApprovalMode?
    public var url: String?
    public var headers: Values
    public var command: String?
    public var args: [String]?
    public var env: Values

    public init(
        name: String? = nil,
        enabled: Bool? = nil,
        approval: ConnectorApprovalMode? = nil,
        url: String? = nil,
        headers: Values = .keep,
        command: String? = nil,
        args: [String]? = nil,
        env: Values = .keep
    ) {
        self.name = name
        self.enabled = enabled
        self.approval = approval
        self.url = url
        self.headers = headers
        self.command = command
        self.args = args
        self.env = env
    }

    public var isEmpty: Bool {
        name == nil && enabled == nil && approval == nil && url == nil
            && Self.isEmptyValues(headers) && command == nil && args == nil
            && Self.isEmptyValues(env)
    }

    /// The only change the server accepts for a connector from its configuration file.
    public var isApprovalOnly: Bool {
        guard approval != nil else {
            return false
        }
        var rest = self
        rest.approval = nil
        return rest.isEmpty
    }

    private static func isEmptyValues(_ values: Values) -> Bool {
        switch values {
        case .keep:
            return true
        case .merge(let entries):
            return entries.isEmpty
        case .removeAll:
            return false
        }
    }

    private enum CodingKeys: String, CodingKey {
        case name
        case enabled
        case approval
        case url
        case headers
        case command
        case args
        case env
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        if let name {
            try container.encode(name, forKey: .name)
        }
        if let enabled {
            try container.encode(enabled, forKey: .enabled)
        }
        if let approval {
            try container.encode(approval.text, forKey: .approval)
        }
        if let url {
            try container.encode(url, forKey: .url)
        }
        switch headers {
        case .keep:
            break
        case .merge(let entries):
            if !entries.isEmpty {
                try container.encode(
                    entries.mapValues { PatchValue(value: $0) },
                    forKey: .headers
                )
            }
        case .removeAll:
            try container.encodeNil(forKey: .headers)
        }
        if let command {
            try container.encode(command, forKey: .command)
        }
        if let args {
            try container.encode(args, forKey: .args)
        }
        switch env {
        case .keep:
            break
        case .merge(let entries):
            if !entries.isEmpty {
                try container.encode(
                    entries.mapValues { PatchValue(value: $0) },
                    forKey: .env
                )
            }
        case .removeAll:
            try container.encodeNil(forKey: .env)
        }
    }
}
