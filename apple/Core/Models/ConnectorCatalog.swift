import Foundation

public struct ConnectorInfo: Identifiable, Equatable, Sendable {
    public enum Category: String, CaseIterable, Identifiable, Hashable, Sendable {
        case mail
        case calendar
        case home
        case files
        case work
        case music

        public var id: String {
            rawValue
        }

        public var title: String {
            switch self {
            case .mail:
                return "Mail"
            case .calendar:
                return "Calendar"
            case .home:
                return "Home"
            case .files:
                return "Files"
            case .work:
                return "Work"
            case .music:
                return "Music"
            }
        }
    }

    public let id: String
    public let name: String
    public let category: Category
    public let summary: String

    public init(id: String, name: String, category: Category, summary: String) {
        self.id = id
        self.name = name
        self.category = category
        self.summary = summary
    }

    public var imageName: String {
        "Connectors/" + id
    }

    public var needsSignIn: Bool {
        ConnectorService.preset(id: id) == nil
    }

    public var reason: String {
        guard needsSignIn else {
            return ""
        }
        if id == "gmail" || id.hasPrefix("google-") {
            return "Google doesn't hand out simple keys for this. Taps can't open such a sign-in yet."
        }
        return "\(name) only lets apps in through its own sign-in page. Taps can't open such a sign-in yet."
    }
}

public enum ConnectorCatalog {
    public static let all: [ConnectorInfo] = [
        ConnectorInfo(
            id: "gmail",
            name: "Gmail",
            category: .mail,
            summary: "Search, read and draft mail"
        ),
        ConnectorInfo(
            id: "google-calendar",
            name: "Google Calendar",
            category: .calendar,
            summary: "See free time and add events"
        ),
        ConnectorInfo(
            id: "home-assistant",
            name: "Home Assistant",
            category: .home,
            summary: "Lights, heating and sensors at home"
        ),
        ConnectorInfo(
            id: "google-drive",
            name: "Google Drive",
            category: .files,
            summary: "Find and read files in folders you choose"
        ),
        ConnectorInfo(
            id: "notion",
            name: "Notion",
            category: .files,
            summary: "Search pages and databases, and add to them"
        ),
        ConnectorInfo(
            id: "github",
            name: "GitHub",
            category: .work,
            summary: "Read issues and pull requests, and write replies"
        ),
        ConnectorInfo(
            id: "slack",
            name: "Slack",
            category: .work,
            summary: "Catch up on channels and draft messages"
        ),
        ConnectorInfo(
            id: "spotify",
            name: "Spotify",
            category: .music,
            summary: "Play music and build playlists"
        ),
        ConnectorInfo(
            id: "outlook",
            name: "Outlook",
            category: .mail,
            summary: "Search, read and draft mail"
        ),
        ConnectorInfo(
            id: "todoist",
            name: "Todoist",
            category: .work,
            summary: "Keep your to-dos the same in both places"
        ),
        ConnectorInfo(
            id: "linear",
            name: "Linear",
            category: .work,
            summary: "Follow projects and file new issues"
        ),
        ConnectorInfo(
            id: "dropbox",
            name: "Dropbox",
            category: .files,
            summary: "Find, read and share files"
        ),
    ]

    public static func search(_ text: String, category: ConnectorInfo.Category?) -> [ConnectorInfo] {
        let query = folded(text.trimmingCharacters(in: .whitespacesAndNewlines))
        return all.filter { info in
            if let category, info.category != category {
                return false
            }
            guard !query.isEmpty else {
                return true
            }
            return folded(info.name).contains(query) || folded(info.summary).contains(query)
        }
    }

    static func folded(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
    }
}
