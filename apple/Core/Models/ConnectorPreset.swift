import Foundation

public struct ConnectorPreset: Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let url: String?
    public let addressPlaceholder: String?
    public let keyUrl: URL?
    public let hint: String

    public init(
        id: String,
        name: String,
        url: String?,
        addressPlaceholder: String? = nil,
        keyUrl: URL? = nil,
        hint: String
    ) {
        self.id = id
        self.name = name
        self.url = url
        self.addressPlaceholder = addressPlaceholder
        self.keyUrl = keyUrl
        self.hint = hint
    }

    public var needsAddress: Bool {
        url == nil
    }

    public var defaultAddress: String? {
        url
    }

    public var placeholder: String? {
        addressPlaceholder ?? url
    }

    public var hasKeyPage: Bool {
        keyUrl != nil
    }
}

public enum ConnectorService {
    public static let authorizationHeader = "Authorization"

    public static let presets: [ConnectorPreset] = [
        ConnectorPreset(
            id: "github",
            name: "GitHub",
            url: "https://api.githubcopilot.com/mcp/",
            keyUrl: URL(string: "https://github.com/settings/personal-access-tokens"),
            hint: "“Read issues” is enough to start."
        ),
        ConnectorPreset(
            id: "linear",
            name: "Linear",
            url: "https://mcp.linear.app/mcp",
            keyUrl: URL(string: "https://linear.app/settings/account/security"),
            hint: "A read-only key is enough to start."
        ),
        ConnectorPreset(
            id: "notion",
            name: "Notion",
            url: "https://mcp.notion.com/mcp",
            keyUrl: URL(string: "https://www.notion.so/profile/integrations"),
            hint: "A workspace owner has to make it."
        ),
        ConnectorPreset(
            id: "home-assistant",
            name: "Home Assistant",
            url: nil,
            addressPlaceholder: "http://homeassistant.local:8123/api/mcp",
            keyUrl: nil,
            hint: "Make a long-lived access token in your Home Assistant profile, under Security."
        ),
    ]

    public static func preset(id: String) -> ConnectorPreset? {
        presets.first { $0.id == id }
    }

    public static func preset(for info: ConnectorInfo) -> ConnectorPreset? {
        preset(id: info.id)
    }

    public static func match(host: String) -> ConnectorPreset? {
        let lowered = host.lowercased()
        return presets.first { preset in
            guard let address = preset.url,
                  let presetHost = URLComponents(string: address)?.host else {
                return false
            }
            return presetHost.lowercased() == lowered
        }
    }

    public static func authorizationHeaders(key: String) -> [String: String] {
        [authorizationHeader: "Bearer \(key)"]
    }
}
