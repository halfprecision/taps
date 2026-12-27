public enum AppSection: String, CaseIterable, Identifiable, Sendable {
    case chat
    case tasks
    case pages
    case connectors

    public var id: String {
        rawValue
    }

    public var title: String {
        switch self {
        case .chat:
            return "Chat"
        case .tasks:
            return "Tasks"
        case .pages:
            return "Pages"
        case .connectors:
            return "Connectors"
        }
    }

    public var index: Int {
        switch self {
        case .chat:
            return 0
        case .tasks:
            return 1
        case .pages:
            return 2
        case .connectors:
            return 3
        }
    }
}
