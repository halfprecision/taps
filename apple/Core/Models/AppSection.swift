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
}
