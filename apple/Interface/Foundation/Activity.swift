import CoreGraphics
import Foundation
import Observation
import TapsCore

enum DecisionOutcome: Equatable, Sendable {
    case approvedReady
    case approvedRunning
    case succeeded
    case failed
    case skipped
    case unknown
    case denied
    case choice(optionId: String?, label: String?)
    case expired
    case canceled

    var text: String {
        DecisionPresentation.text(for: self)
    }
}

enum DecisionSupport: Equatable, Sendable {
    case supported
    case unsupported(String)

    var isSupported: Bool {
        if case .supported = self {
            return true
        }
        return false
    }

    var message: String? {
        if case .unsupported(let message) = self {
            return message
        }
        return nil
    }
}

struct DecisionPresentation: Equatable, Sendable {
    let support: DecisionSupport
    let confirmLabel: String
    let declineLabel: String
    let isDestructive: Bool
    let isChoice: Bool
    let factsCut: Bool
    let serviceText: String?
    let consequenceText: String?
    let footnote: String?
    let factsCutNotice: String?
    let facts: [ApprovalFact]
    let recommendedOptionId: String?
    let options: [ApprovalOption]

    static let factsCutNoticeText = "Some values are not shown in full."
    static let showEverythingLabel = "Show everything"
    static let chooseLabel = "Choose"
    static let noneOptionLabel = "None of these"

    static let destructiveFirstWords: Set<String> = [
        "delete",
        "remove",
        "destroy",
        "drop",
        "purge",
        "erase",
        "wipe",
        "revoke",
    ]

    static func support(for approval: Approval) -> DecisionSupport {
        if approval.kind == .unknown || approval.risk == .unknown {
            return .unsupported("This question can't be shown here.")
        }
        switch approval.kind {
        case .action:
            if approval.actionLabel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return .unsupported("This question can't be shown here.")
            }
        case .choice:
            if approval.options.count < 2 || approval.options.count > 6 {
                return .unsupported("This question can't be shown here.")
            }
        case .unknown:
            return .unsupported("This question can't be shown here.")
        }
        return .supported
    }

    static func destructiveActionLabel(_ label: String) -> Bool {
        let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = trimmed.split(whereSeparator: { $0.isWhitespace }).first else {
            return false
        }
        let word = first
            .trimmingCharacters(in: CharacterSet.punctuationCharacters)
            .lowercased()
        return destructiveFirstWords.contains(word)
    }

    init(approval: Approval) {
        let resolution = Self.support(for: approval)
        self.support = resolution
        self.isChoice = approval.kind == .choice
        self.factsCut = approval.factsCut
        self.facts = approval.facts
        self.options = approval.options
        self.recommendedOptionId = approval.recommendedOptionId
        self.isDestructive = approval.kind == .action
            && Self.destructiveActionLabel(approval.actionLabel)
        if approval.kind == .choice {
            self.confirmLabel = Self.chooseLabel
            self.declineLabel = Self.noneOptionLabel
        } else {
            let trimmedAction = approval.actionLabel.trimmingCharacters(in: .whitespacesAndNewlines)
            self.confirmLabel = trimmedAction.isEmpty ? "Approve" : trimmedAction
            let lowered = trimmedAction.lowercased()
            self.declineLabel = lowered.isEmpty ? "Don't" : "Don't \(lowered)"
        }
        let name = (approval.connectorName ?? approval.connectorId ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        self.serviceText = name.isEmpty ? nil : "Uses \(name)."
        self.consequenceText = approval.risk == .permanent ? "This can't be undone." : nil
        let parts = [serviceText, consequenceText].compactMap { $0 }
        self.footnote = parts.isEmpty ? nil : parts.joined(separator: " ")
        self.factsCutNotice = approval.factsCut ? Self.factsCutNoticeText : nil
    }

    static func outcome(for approval: Approval) -> DecisionOutcome? {
        switch approval.status {
        case .pending:
            return nil
        case .approved:
            if approval.kind == .choice {
                let label = approval.options.first { $0.id == approval.selectedOptionId }?.label
                return .choice(optionId: approval.selectedOptionId, label: label)
            }
            switch approval.execution {
            case .ready, .none:
                return .approvedReady
            case .running:
                return .approvedRunning
            case .succeeded:
                return .succeeded
            case .failed:
                return .failed
            case .skipped:
                return .skipped
            case .unknown:
                return .unknown
            }
        case .denied:
            return .denied
        case .expired:
            return .expired
        case .canceled:
            return .canceled
        case .unknown:
            return .unknown
        }
    }

    static func outcome(
        for approval: Approval,
        localOutcome: DecisionOutcome?
    ) -> DecisionOutcome? {
        if let localOutcome {
            return localOutcome
        }
        return outcome(for: approval)
    }

    static func text(
        for outcome: DecisionOutcome,
        answeredElsewhere: Bool = false
    ) -> String {
        switch outcome {
        case .approvedReady:
            return "Approved. Not done yet."
        case .approvedRunning:
            return "Approved. Running."
        case .succeeded:
            return "Done"
        case .failed:
            return "Approved, but it failed"
        case .skipped:
            return "Approved, but not done"
        case .unknown:
            return "May not have worked. Check before you try again."
        case .denied:
            return answeredElsewhere ? "Denied" : "You said no"
        case .choice(let optionId, let label):
            let value = label ?? optionId ?? "an option"
            if answeredElsewhere {
                return "Chose “\(value)”"
            }
            return "You chose “\(value)”"
        case .expired:
            return "No answer in 24 hours. Nothing was done."
        case .canceled:
            return "No longer needed"
        }
    }

    static func optionLabel(
        optionId: String?,
        in approval: Approval
    ) -> String? {
        guard let optionId else {
            return nil
        }
        return approval.options.first { $0.id == optionId }?.label
    }
}


enum ActivitySign: String, Equatable, Sendable {
    case hand
    case clock
    case ring
    case check
    case triangle
    case minusCircle
    case questionMark
}

enum ActivityTone: Equatable, Sendable {
    case waiting
    case quiet
    case danger
}

struct WorkPresentation: Equatable, Sendable {
    let sign: ActivitySign
    let text: String
    let tone: ActivityTone
    let latestStep: String?
    let status: TaskStatus

    init(
        sign: ActivitySign,
        text: String,
        tone: ActivityTone,
        latestStep: String? = nil,
        status: TaskStatus
    ) {
        self.sign = sign
        self.text = text
        self.tone = tone
        self.latestStep = latestStep
        self.status = status
    }

    static func durationText(seconds: Int) -> String {
        let value = max(0, seconds)
        if value < 60 {
            return "\(value) s"
        }
        if value < 3600 {
            return "\(value / 60) min"
        }
        if value < 86_400 {
            return "\(value / 3600) h"
        }
        return "\(value / 86_400) d"
    }

    static func runningText(
        startedAt: Date?,
        now: Date?
    ) -> String {
        guard let startedAt, let now else {
            return "Running"
        }
        let seconds = max(0, Int(now.timeIntervalSince(startedAt)))
        return "Running for \(durationText(seconds: seconds))"
    }

    static func presentation(
        for task: TaskListItem,
        latestStep: String? = nil,
        now: Date? = nil
    ) -> WorkPresentation {
        let step = latestStep?.trimmingCharacters(in: .whitespacesAndNewlines)
        let usableStep = (step?.isEmpty ?? true) ? nil : step
        switch task.status {
        case .waitingApproval:
            return WorkPresentation(
                sign: .hand,
                text: "Needs you",
                tone: .waiting,
                latestStep: usableStep,
                status: task.status
            )
        case .queued:
            return WorkPresentation(
                sign: .clock,
                text: "Queued",
                tone: .quiet,
                latestStep: usableStep,
                status: task.status
            )
        case .running:
            let text: String
            if let usableStep {
                text = usableStep
            } else {
                text = runningText(startedAt: task.startedAt, now: now)
            }
            return WorkPresentation(
                sign: .ring,
                text: text,
                tone: .quiet,
                latestStep: usableStep,
                status: task.status
            )
        case .completed:
            return WorkPresentation(
                sign: .check,
                text: "Done",
                tone: .quiet,
                latestStep: usableStep,
                status: task.status
            )
        case .failed:
            let reason = task.error?.message
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let text = reason.isEmpty ? "Failed" : "Failed: \(reason)"
            return WorkPresentation(
                sign: .triangle,
                text: text,
                tone: .danger,
                latestStep: usableStep,
                status: task.status
            )
        case .canceled:
            return WorkPresentation(
                sign: .minusCircle,
                text: "Stopped",
                tone: .quiet,
                latestStep: usableStep,
                status: task.status
            )
        case .unknown:
            return WorkPresentation(
                sign: .questionMark,
                text: "Status unknown",
                tone: .quiet,
                latestStep: usableStep,
                status: task.status
            )
        }
    }

    static func orderedTasks(_ tasks: [TaskListItem]) -> [TaskListItem] {
        var byID: [String: TaskListItem] = [:]
        for task in tasks {
            if let existing = byID[task.id] {
                if task.updatedAt >= existing.updatedAt {
                    byID[task.id] = task
                }
            } else {
                byID[task.id] = task
            }
        }
        return byID.values.sorted { first, second in
            if first.createdAt != second.createdAt {
                return first.createdAt < second.createdAt
            }
            return first.id < second.id
        }
    }
}

struct ActivityAnnouncement: Equatable, Sendable, Identifiable {
    let identity: String
    let text: String

    var id: String {
        identity
    }

    init(identity: String, text: String) {
        self.identity = identity
        self.text = text
    }
}

@MainActor
@Observable
final class ActivityIndex {
    private(set) var tasks: [String: TaskListItem] = [:]
    private(set) var latestSteps: [String: String] = [:]
    private(set) var approvals: [String: Approval] = [:]
    private(set) var receipts: [String: DecisionReceipt] = [:]
    private(set) var outcomes: [String: DecisionOutcome] = [:]
    private(set) var answerSteps: [String: String] = [:]
    private(set) var answeredElsewhere: Set<String> = []
    private(set) var announcement: ActivityAnnouncement?
    private(set) var announcements: [ActivityAnnouncement] = []
    private(set) var revision = 0

    @ObservationIgnored private var announced: Set<String> = []
    @ObservationIgnored private var hasProjectionBaseline = false

    init() {}

    var pendingApprovals: [Approval] {
        approvals.values
            .filter { $0.status == .pending }
            .sorted { first, second in
                if first.createdAt != second.createdAt {
                    return first.createdAt < second.createdAt
                }
                return first.id < second.id
            }
    }

    func questions(forChatId chatId: String) -> [Approval] {
        pendingApprovals.filter { $0.chatId == chatId }
    }

    func task(id: String) -> TaskListItem? {
        tasks[id]
    }

    func latestStep(forTaskId id: String) -> String? {
        latestSteps[id]
    }

    func answerStep(forTurnId id: String?) -> String? {
        guard let id else {
            return nil
        }
        let value = answerSteps[id]?.trimmingCharacters(in: .whitespacesAndNewlines)
        return value?.isEmpty == false ? value : nil
    }

    func workPresentation(
        for task: TaskListItem,
        now: Date? = nil
    ) -> WorkPresentation {
        WorkPresentation.presentation(
            for: task,
            latestStep: latestSteps[task.id],
            now: now
        )
    }

    func workPresentation(
        forTaskId id: String,
        now: Date? = nil
    ) -> WorkPresentation? {
        guard let task = tasks[id] else {
            return nil
        }
        return workPresentation(for: task, now: now)
    }

    func decisionOutcome(for approval: Approval) -> DecisionOutcome? {
        outcomes[approval.id] ?? DecisionPresentation.outcome(for: approval)
    }

    func outcomeText(for approval: Approval) -> String? {
        guard let outcome = decisionOutcome(for: approval) else {
            return nil
        }
        return DecisionPresentation.text(
            for: outcome,
            answeredElsewhere: answeredElsewhere.contains(approval.id)
        )
    }

    func cards(inChatId chatId: String) -> [TaskListItem] {
        WorkPresentation.orderedTasks(
            tasks.values.filter { $0.chatId == chatId }
        )
    }

    @discardableResult
    func ingest(_ event: TaskStreamEvent) -> ActivityAnnouncement? {
        var result: ActivityAnnouncement?
        switch event {
        case .created(let item), .updated(let item), .completed(let item), .canceled(let item):
            storeTask(item)
        case .failed(let item):
            storeTask(item)
            result = announceTaskFailed(item)
        case .deleted(let taskId, _, _):
            tasks.removeValue(forKey: taskId)
            latestSteps.removeValue(forKey: taskId)
        case .progress(let taskId, _, _, let record):
            guard record.taskId == taskId else {
                revision += 1
                return nil
            }
            let text = record.message.trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty {
                latestSteps[taskId] = text
            }
        case .approvalCreated(let approval):
            approvals[approval.id] = approval
            if approval.status == .pending {
                result = announceQuestion(approval)
            } else if let outcome = DecisionPresentation.outcome(for: approval) {
                outcomes[approval.id] = outcome
            }
        case .approvalUpdated(let approval):
            approvals[approval.id] = approval
            if let outcome = DecisionPresentation.outcome(for: approval) {
                outcomes[approval.id] = outcome
            }
        case .unknown:
            break
        }
        revision += 1
        if let result {
            announcement = result
        }
        return result
    }

    func storeTask(_ item: TaskListItem) {
        tasks[item.id] = item
        if item.status.isFinished {
            latestSteps.removeValue(forKey: item.id)
        }
    }

    func setLatestStep(_ text: String?, forTaskId id: String) {
        let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let trimmed, !trimmed.isEmpty {
            latestSteps[id] = trimmed
        } else {
            latestSteps.removeValue(forKey: id)
        }
        revision += 1
    }

    func applyProjection(
        tasks items: [TaskListItem],
        approvals approvalsList: [Approval],
        latestSteps steps: [String: String],
        receipts receiptMap: [String: DecisionReceipt],
        outcomes outcomeMap: [String: DecisionOutcome],
        answeredElsewhere elsewhere: Set<String>,
        answerSteps answerStepMap: [String: String] = [:]
    ) {
        var nextTasks: [String: TaskListItem] = [:]
        for item in items {
            nextTasks[item.id] = item
        }
        var nextApprovals: [String: Approval] = [:]
        for approval in approvalsList {
            nextApprovals[approval.id] = approval
        }
        if hasProjectionBaseline {
            for item in items where item.status == .failed {
                let previous = tasks[item.id]
                if previous?.status != .failed {
                    announceTaskFailed(item)
                }
            }
            for approval in approvalsList where approval.status == .pending {
                let previous = approvals[approval.id]
                if previous?.status != .pending {
                    announceQuestion(approval)
                }
            }
        }
        tasks = nextTasks
        approvals = nextApprovals
        latestSteps = steps
        receipts = receiptMap
        outcomes = outcomeMap
        answeredElsewhere = elsewhere
        answerSteps = answerStepMap
        hasProjectionBaseline = true
        revision += 1
    }

    func record(receipt: DecisionReceipt) {
        receipts[receipt.approvalId] = receipt
        if receipt.answeredElsewhere || receipt.kind == .alreadyAnswered {
            answeredElsewhere.insert(receipt.approvalId)
        }
        if receipt.kind == .expired {
            outcomes[receipt.approvalId] = .expired
        }
        revision += 1
    }

    func record(outcome: DecisionOutcome, forApprovalId id: String) {
        outcomes[id] = outcome
        revision += 1
    }

    @discardableResult
    func announce(identity: String, text: String) -> ActivityAnnouncement? {
        guard announced.insert(identity).inserted else {
            return nil
        }
        let item = ActivityAnnouncement(identity: identity, text: text)
        announcement = item
        announcements.append(item)
        return item
    }

    @discardableResult
    func announceTurnStarted(turnId: String) -> ActivityAnnouncement? {
        announce(identity: "turn-started|\(turnId)", text: "Taps is answering")
    }

    @discardableResult
    func announceAnswerReady(messageId: String) -> ActivityAnnouncement? {
        announce(identity: "answer-ready|\(messageId)", text: "Answer ready")
    }

    @discardableResult
    func announceTaskFailed(_ task: TaskListItem) -> ActivityAnnouncement? {
        let millis = Int64((task.updatedAt.timeIntervalSince1970 * 1000).rounded())
        return announce(
            identity: "task-failed|\(task.id)|\(millis)",
            text: "Task failed"
        )
    }

    @discardableResult
    func announceQuestion(_ approval: Approval) -> ActivityAnnouncement? {
        announce(identity: "question|\(approval.id)", text: "Taps has a question")
    }
}

struct NeedsYouItem: Equatable, Sendable, Identifiable {
    let id: String
    let title: String
    let subtitle: String?
    let createdAt: Date
    let approvalId: String?
    let taskId: String?

    init(
        id: String,
        title: String,
        subtitle: String?,
        createdAt: Date,
        approvalId: String?,
        taskId: String?
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.createdAt = createdAt
        self.approvalId = approvalId
        self.taskId = taskId
    }
}

enum QuestionAttention {
    static func pending(_ approvals: [Approval]) -> [Approval] {
        approvals
            .filter { $0.status == .pending }
            .sorted { first, second in
                if first.createdAt != second.createdAt {
                    return first.createdAt < second.createdAt
                }
                return first.id < second.id
            }
    }

    static func forChat(_ approvals: [Approval], chatId: String) -> [Approval] {
        pending(approvals).filter { $0.chatId == chatId }
    }

    static func lineTitle(_ questions: [Approval]) -> String {
        if questions.count == 1, let first = questions.first {
            return first.title
        }
        return "\(questions.count) questions for you"
    }

    static func lineSubtitle(_ questions: [Approval]) -> String? {
        guard questions.count == 1, let first = questions.first else {
            return nil
        }
        return firstFactLine(for: first)
    }

    static func firstFactLine(for approval: Approval) -> String? {
        if let fact = approval.facts.first {
            let label = fact.label.trimmingCharacters(in: .whitespacesAndNewlines)
            let value = fact.value.trimmingCharacters(in: .whitespacesAndNewlines)
            if !value.isEmpty {
                return label.isEmpty ? value : "\(label) \(value)"
            }
        }
        let detail = approval.detail.trimmingCharacters(in: .whitespacesAndNewlines)
        return detail.isEmpty ? nil : detail
    }

    static func needsYou(
        approvals: [Approval],
        tasks: [TaskListItem]
    ) -> [NeedsYouItem] {
        let open = pending(approvals)
        let approvalTaskIDs = Set(open.compactMap(\.taskId))
        var items: [NeedsYouItem] = open.map { approval in
            NeedsYouItem(
                id: "approval-\(approval.id)",
                title: approval.title,
                subtitle: firstFactLine(for: approval),
                createdAt: approval.createdAt,
                approvalId: approval.id,
                taskId: approval.taskId
            )
        }
        for task in tasks where task.status == .waitingApproval {
            guard !approvalTaskIDs.contains(task.id) else {
                continue
            }
            items.append(
                NeedsYouItem(
                    id: "task-\(task.id)",
                    title: task.title,
                    subtitle: "Can't load the question. Tap to try again.",
                    createdAt: task.createdAt,
                    approvalId: nil,
                    taskId: task.id
                )
            )
        }
        return items.sorted { first, second in
            if first.createdAt != second.createdAt {
                return first.createdAt < second.createdAt
            }
            return first.id < second.id
        }
    }
}

enum TaskListSections {
    static func inProgress(_ tasks: [TaskListItem]) -> [TaskListItem] {
        tasks
            .filter { $0.status == .running || $0.status == .queued }
            .sorted { first, second in
                let firstRank = first.status == .running ? 0 : 1
                let secondRank = second.status == .running ? 0 : 1
                if firstRank != secondRank {
                    return firstRank < secondRank
                }
                if first.createdAt != second.createdAt {
                    return first.createdAt > second.createdAt
                }
                return first.id < second.id
            }
    }

    static func finished(
        _ tasks: [TaskListItem],
        limit: Int? = nil
    ) -> [TaskListItem] {
        let finished = tasks
            .filter { item in
                switch item.status {
                case .completed, .failed, .canceled, .unknown:
                    return true
                case .queued, .running, .waitingApproval:
                    return false
                }
            }
            .sorted { first, second in
                let firstDate = first.completedAt ?? first.updatedAt
                let secondDate = second.completedAt ?? second.updatedAt
                if firstDate != secondDate {
                    return firstDate > secondDate
                }
                return first.id < second.id
            }
        guard let limit else {
            return finished
        }
        return Array(finished.prefix(max(0, limit)))
    }
}

enum WorkFormValidationError: Error, Equatable, Sendable {
    case taskTitleRequired
    case routineTitleRequired
    case titleTooLong
    case taskPromptRequired
    case routinePromptRequired
    case promptTooLong
    case schedule(String)

    var message: String {
        switch self {
        case .taskTitleRequired:
            return "Give the task a title."
        case .routineTitleRequired:
            return "Give the routine a title."
        case .titleTooLong:
            return "Keep the title to 200 characters or fewer."
        case .taskPromptRequired:
            return "Say what the task should do."
        case .routinePromptRequired:
            return "Say what the routine should do."
        case .promptTooLong:
            return "The prompt can hold 32,000 characters or fewer."
        case .schedule(let message):
            return message
        }
    }
}

struct TaskFormPayload: Equatable, Sendable {
    let title: String
    let prompt: String
}

struct TaskFormDraft: Equatable, Sendable {
    static let titleLimit = 200
    static let promptLimit = 32_000

    var title: String
    var prompt: String

    init(title: String = "", prompt: String = "") {
        self.title = title
        self.prompt = prompt
    }

    func validate() -> Result<TaskFormPayload, WorkFormValidationError> {
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty else {
            return .failure(.taskTitleRequired)
        }
        guard trimmedTitle.count <= Self.titleLimit else {
            return .failure(.titleTooLong)
        }
        let trimmedPrompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedPrompt.isEmpty else {
            return .failure(.taskPromptRequired)
        }
        guard trimmedPrompt.count <= Self.promptLimit else {
            return .failure(.promptTooLong)
        }
        return .success(TaskFormPayload(title: trimmedTitle, prompt: trimmedPrompt))
    }

    static func quickTask(from text: String) -> Result<TaskFormPayload, WorkFormValidationError> {
        let trimmedPrompt = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedPrompt.isEmpty else {
            return .failure(.taskPromptRequired)
        }
        guard trimmedPrompt.count <= promptLimit else {
            return .failure(.promptTooLong)
        }
        let title = quickTitle(from: trimmedPrompt)
        return .success(TaskFormPayload(title: title, prompt: trimmedPrompt))
    }

    static func quickTitle(from text: String) -> String {
        let words = text
            .split(whereSeparator: { $0.isWhitespace || $0.isNewline })
            .prefix(6)
            .map(String.init)
        var result = words.joined(separator: " ")
        if result.count > titleLimit {
            result = String(result.prefix(titleLimit))
            result = result.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return result.isEmpty ? "New task" : result
    }
}

struct RoutineFormPayload: Equatable, Sendable {
    let title: String
    let prompt: String
    let schedule: RoutineSchedule
    let timeZone: String
    let enabled: Bool
}

struct RoutineFormDraft: Equatable, Sendable {
    static let titleLimit = 200
    static let promptLimit = 32_000

    var title: String
    var prompt: String
    var schedule: RoutineScheduleDraft
    var enabled: Bool

    init(
        title: String = "",
        prompt: String = "",
        schedule: RoutineScheduleDraft = RoutineScheduleDraft(),
        enabled: Bool = true
    ) {
        self.title = title
        self.prompt = prompt
        self.schedule = schedule
        self.enabled = enabled
    }

    init(routine: Routine) {
        self.title = routine.title
        self.prompt = routine.prompt
        self.schedule = RoutineScheduleDraft(
            schedule: routine.schedule,
            timeZone: routine.timeZone
        )
        self.enabled = routine.enabled
    }

    func validate() -> Result<RoutineFormPayload, WorkFormValidationError> {
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty else {
            return .failure(.routineTitleRequired)
        }
        guard trimmedTitle.count <= Self.titleLimit else {
            return .failure(.titleTooLong)
        }
        let trimmedPrompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedPrompt.isEmpty else {
            return .failure(.routinePromptRequired)
        }
        guard trimmedPrompt.count <= Self.promptLimit else {
            return .failure(.promptTooLong)
        }
        let zone = schedule.timeZone.trimmingCharacters(in: .whitespacesAndNewlines)
        switch schedule.buildSchedule() {
        case .failure(let error):
            return .failure(.schedule(error.message))
        case .success(let built):
            return .success(
                RoutineFormPayload(
                    title: trimmedTitle,
                    prompt: trimmedPrompt,
                    schedule: built,
                    timeZone: zone,
                    enabled: enabled
                )
            )
        }
    }
}

enum ThinkingPresentation {
    static let elapsedThreshold: TimeInterval = 5

    static func text(step: String?, elapsed: TimeInterval) -> String {
        let trimmed = step?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !trimmed.isEmpty {
            return trimmed
        }
        if elapsed >= elapsedThreshold {
            let seconds = max(0, Int(elapsed))
            return "Thinking · \(seconds) s"
        }
        return "Thinking"
    }
}
