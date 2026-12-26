import Foundation

/// The server does not provide pages yet; these will be filled when it does.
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
    public let kind: Kind
    /// In the format `AnswerContent` reads.
    public let body: String

    public init(
        id: String,
        title: String,
        summary: String,
        edited: Date,
        kind: Kind,
        body: String
    ) {
        self.id = id
        self.title = title
        self.summary = summary
        self.edited = edited
        self.kind = kind
        self.body = body
    }
}
