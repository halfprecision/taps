import Foundation

/// The server does not provide tasks yet; these will be filled when it does.
public struct WorkItem: Identifiable, Equatable, Sendable {
    public enum State: String, Hashable, Sendable {
        case working
        case waiting
        case done
    }

    public struct Step: Equatable, Sendable {
        public let title: String
        public let note: String

        public init(title: String, note: String = "") {
            self.title = title
            self.note = note
        }
    }

    public let id: String
    public let title: String
    public let detail: String
    public let state: State
    public let note: String
    public let steps: [Step]

    public init(
        id: String,
        title: String,
        detail: String,
        state: State,
        note: String = "",
        steps: [Step] = []
    ) {
        self.id = id
        self.title = title
        self.detail = detail
        self.state = state
        self.note = note
        self.steps = steps
    }
}
