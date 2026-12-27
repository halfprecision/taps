import Foundation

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
    public let needsAnswer: Bool

    public init(
        id: String,
        title: String,
        detail: String,
        state: State,
        note: String = "",
        steps: [Step] = [],
        needsAnswer: Bool = false
    ) {
        self.id = id
        self.title = title
        self.detail = detail
        self.state = state
        self.note = note
        self.steps = steps
        self.needsAnswer = needsAnswer
    }
}

extension WorkItem {
    public init(task: TaskListItem, events: [TaskEventRecord] = []) {
        self.init(
            id: task.id,
            title: task.title,
            detail: task.summary ?? "",
            state: Self.state(for: task.status),
            note: Self.note(for: task),
            steps: events.compactMap { event in
                Self.step(for: event)
            },
            needsAnswer: task.status == .waitingApproval
        )
    }

    private static func state(for status: TaskStatus) -> State {
        switch status {
        case .running:
            return .working
        case .queued, .waitingApproval, .unknown:
            return .waiting
        case .completed, .failed, .canceled:
            return .done
        }
    }

    private static func note(for task: TaskListItem) -> String {
        switch task.status {
        case .queued:
            return "Queued"
        case .waitingApproval:
            return "Needs your answer"
        case .failed:
            guard let message = task.error?.message,
                  !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return "Failed"
            }
            return "Failed. \(message)"
        case .canceled:
            return "Canceled"
        case .running, .completed, .unknown:
            return ""
        }
    }

    private static func step(for event: TaskEventRecord) -> Step? {
        switch event.kind {
        case .created:
            return Step(title: "Created")
        case .started:
            return Step(title: "Started")
        case .completed:
            return Step(title: "Completed")
        case .failed:
            return Step(title: "Failed")
        case .canceled:
            return Step(title: "Canceled")
        case .progress:
            let message = event.message
            guard !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return nil
            }
            return Step(title: message)
        case .unknown:
            return nil
        }
    }
}
