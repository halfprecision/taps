import Foundation

public struct ConnectorEntry: Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let summary: String
    public let note: String
    public let imageName: String?
    public let isAttention: Bool
    public let isDimmed: Bool

    public init(
        id: String,
        name: String,
        summary: String,
        note: String,
        imageName: String?,
        isAttention: Bool = false,
        isDimmed: Bool = false
    ) {
        self.id = id
        self.name = name
        self.summary = summary
        self.note = note
        self.imageName = imageName
        self.isAttention = isAttention
        self.isDimmed = isDimmed
    }
}

public enum ConnectorDirectory {
    public static let authErrorMessage = "The connector refused the credentials."

    public static func match(_ connector: Connector) -> ConnectorInfo? {
        if let info = match(candidates: [connector.name, connector.id]) {
            return info
        }
        if let urlText = connector.url,
           let host = URLComponents(string: urlText)?.host,
           !host.isEmpty,
           let preset = ConnectorService.match(host: host),
           let info = ConnectorCatalog.all.first(where: { $0.id == preset.id }) {
            return info
        }
        return nil
    }

    public static func match(id: String?, name: String?) -> ConnectorInfo? {
        match(candidates: [id, name].compactMap { $0 })
    }

    private static func match(candidates: [String]) -> ConnectorInfo? {
        for candidate in candidates {
            let normalised = normalise(candidate)
            if normalised.isEmpty {
                continue
            }
            if let info = ConnectorCatalog.all.first(where: { info in
                normalise(info.name) == normalised || normalise(info.id) == normalised
            }) {
                return info
            }
        }
        return nil
    }

    public static func entry(for connector: Connector) -> ConnectorEntry {
        ConnectorEntry(
            id: "server:" + connector.id,
            name: connector.displayName,
            summary: summary(for: connector),
            note: note(for: connector.source),
            imageName: match(connector)?.imageName,
            isAttention: connector.status == .error,
            isDimmed: false
        )
    }

    public static func entry(for info: ConnectorInfo) -> ConnectorEntry {
        ConnectorEntry(
            id: "planned:" + info.id,
            name: info.name,
            summary: info.summary,
            note: "You can't connect this from the app yet.",
            imageName: info.imageName,
            isAttention: false,
            isDimmed: false
        )
    }

    public static func signInEntry(for info: ConnectorInfo) -> ConnectorEntry {
        ConnectorEntry(
            id: "planned:" + info.id,
            name: info.name,
            summary: "Needs a sign-in page",
            note: info.reason,
            imageName: info.imageName,
            isAttention: false,
            isDimmed: true
        )
    }

    public static func server(
        _ connectors: [Connector],
        search: String,
        category: ConnectorInfo.Category?
    ) -> [ConnectorEntry] {
        let query = ConnectorCatalog.folded(
            search.trimmingCharacters(in: .whitespacesAndNewlines)
        )
        return connectors.filter { connector in
            let matched = match(connector)
            if let category {
                guard let matched, matched.category == category else {
                    return false
                }
            }
            guard !query.isEmpty else {
                return true
            }
            if ConnectorCatalog.folded(connector.displayName).contains(query) {
                return true
            }
            if let matched {
                if ConnectorCatalog.folded(matched.name).contains(query)
                    || ConnectorCatalog.folded(matched.summary).contains(query) {
                    return true
                }
            }
            return connector.tools.contains { tool in
                ConnectorCatalog.folded(tool.name).contains(query)
            }
        }.map { entry(for: $0) }
    }

    public static func planned(
        _ connectors: [Connector],
        search: String,
        category: ConnectorInfo.Category?
    ) -> [ConnectorEntry] {
        let matchedIDs = Set(connectors.compactMap { match($0)?.id })
        return ConnectorCatalog.search(search, category: category)
            .filter { !matchedIDs.contains($0.id) }
            .map { entry(for: $0) }
    }

    public static func connectable(
        _ connectors: [Connector],
        search: String,
        category: ConnectorInfo.Category?
    ) -> [ConnectorEntry] {
        let matchedIDs = Set(connectors.compactMap { match($0)?.id })
        return ConnectorCatalog.search(search, category: category)
            .filter { !matchedIDs.contains($0.id) && ConnectorService.preset(id: $0.id) != nil }
            .map { entry(for: $0) }
    }

    public static func needsSignIn(
        _ connectors: [Connector],
        search: String,
        category: ConnectorInfo.Category?
    ) -> [ConnectorEntry] {
        let matchedIDs = Set(connectors.compactMap { match($0)?.id })
        return ConnectorCatalog.search(search, category: category)
            .filter { !matchedIDs.contains($0.id) && $0.needsSignIn }
            .map { signInEntry(for: $0) }
    }

    public static func entry(id: String, connectors: [Connector]) -> ConnectorEntry? {
        if id.hasPrefix("server:") {
            let connectorID = String(id.dropFirst("server:".count))
            guard let connector = connectors.first(where: { $0.id == connectorID }) else {
                return nil
            }
            return entry(for: connector)
        }
        if id.hasPrefix("planned:") {
            let infoID = String(id.dropFirst("planned:".count))
            let matchedIDs = Set(connectors.compactMap { match($0)?.id })
            guard !matchedIDs.contains(infoID),
                  let info = ConnectorCatalog.all.first(where: { $0.id == infoID }) else {
                return nil
            }
            return entry(for: info)
        }
        return nil
    }

    private static func normalise(_ text: String) -> String {
        let folded = ConnectorCatalog.folded(text)
        var words = folded
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
        while let last = words.last {
            let lower = last.lowercased()
            if lower == "mcp"
                || lower == "server"
                || lower == "connector"
                || last.allSatisfy({ $0.isNumber }) {
                words.removeLast()
            } else {
                break
            }
        }
        return words.joined()
    }

    private static func note(for source: ConnectorSource) -> String {
        switch source {
        case .managed:
            return "Added on your server."
        case .config:
            return "Set in the server's configuration."
        case .unknown:
            return "On your server."
        }
    }

    private static func summary(for connector: Connector) -> String {
        switch connector.status {
        case .connected:
            let count = connector.tools.count
            if count == 0 {
                return "No tools"
            }
            if count == 1 {
                return "1 tool"
            }
            return "\(count) tools"
        case .error:
            if connector.lastError == authErrorMessage {
                return "Key no longer works"
            }
            return "Couldn't connect"
        case .disabled:
            return "Turned off"
        case .disconnected:
            return "Not connected yet"
        case .unknown:
            return "Status unknown"
        }
    }
}
