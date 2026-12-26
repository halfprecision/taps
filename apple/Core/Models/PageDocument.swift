import Foundation

public struct PageDocument: Identifiable, Equatable, Sendable {
    public enum Kind: String, Hashable, Sendable {
        case plan
        case report
        case tracker

        public var filterTitle: String {
            switch self {
            case .plan:
                return "Plans"
            case .report:
                return "Reports"
            case .tracker:
                return "Trackers"
            }
        }
    }

    public let id: String
    public let title: String
    public let summary: String
    public let edited: Date
    /// The server does not sort pages into kinds, so its pages have none.
    public let kind: Kind?
    /// The page content. Markdown when `isPlainText` is false; otherwise show it exactly as written.
    public let body: String
    public let isPlainText: Bool

    public init(
        id: String,
        title: String,
        summary: String,
        edited: Date,
        kind: Kind? = nil,
        body: String,
        isPlainText: Bool = false
    ) {
        self.id = id
        self.title = title
        self.summary = summary
        self.edited = edited
        self.kind = kind
        self.body = body
        self.isPlainText = isPlainText
    }

    public init(item: PageListItem) {
        self.id = item.id
        self.title = item.title
        self.summary = item.summary
        self.edited = item.updatedAt
        self.kind = nil
        self.body = ""
        self.isPlainText = item.contentType != .markdown
    }

    public init(record: PageRecord) {
        self.id = record.item.id
        self.title = record.item.title
        self.summary = record.item.summary
        self.edited = record.item.updatedAt
        self.kind = nil
        self.body = record.content
        self.isPlainText = record.item.contentType != .markdown
    }
}
