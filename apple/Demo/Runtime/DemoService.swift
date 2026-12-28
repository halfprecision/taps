import Foundation
import TapsCore

enum DemoServiceError: Error, Equatable, Sendable {
    case unsupported(String)
    case offline
    case invalid(String)
    case notFound(String)
}

enum DemoDropPlacement: String, Equatable, Sendable {
    case beforeAcknowledgement
    case midStream
}

struct DemoActiveTurn: Sendable {
    let turnId: String
    let chatId: String
    let userMessageId: String
    let assistantMessageId: String
    let startedAt: Date
    var status: TurnStatus
    var partialText: String
    var step: String?
    var textCompleted: Bool
    var dropMidStream: Bool
}

struct DemoAttachmentRecord: Sendable {
    let attachment: Attachment
    let data: Data
}

struct DemoPendingValidation {
    let entryID: Int
    let answer: ApprovalAnswer
    let nonce: String?
    let continuation: CheckedContinuation<Approval, Error>
}

struct DemoScheduledItem: Sendable, Equatable {
    let id: Int
    let due: Date
    let serial: Int
    let action: DemoScheduledAction
}

enum DemoScheduledAction: Sendable, Equatable {
    case turnToken(turnId: String, chunk: String)
    case turnStep(turnId: String, text: String)
    case turnFinish(turnId: String)
    case linkedTaskCreate(
        turnId: String,
        chatId: String,
        plan: DemoLinkedTaskPlan,
        startAt: Date,
        progressAt: Date,
        completeAt: Date
    )
    case questionCreate(turnId: String, chatId: String, plan: DemoQuestionPlan)
    case approvalValidation(approvalId: String)
    case approvalExpire(approvalId: String)
    case approvalRunning(approvalId: String)
    case approvalFinish(approvalId: String)
    case taskStart(taskId: String)
    case taskProgress(taskId: String, message: String)
    case taskComplete(taskId: String, summary: String, result: String)
    case routineFire(routineId: String)
}

struct DemoPageState: Sendable {
    var record: PageRecord
    var revisions: [PageRevision]
}

struct DemoMemorySettingsOverride: Equatable, Sendable {
    var learningPaused: Bool?
    var allowSensitive: Bool?
    var memoryProvider: String?
    var memoryModel: String?
}

actor DemoService: TapsService {
    let scenario: DemoScenario
    let clock: DemoClock
    let generation: Int
    let launchDate: Date
    let seed: DemoSeed

    var bot: Bot
    var provider: Provider
    var serverVersion: String
    var webSearchStatus: WebSearchStatus
    var chats: [Chat]
    var messages: [String: [Message]]
    var nextMessageSeq: [String: Int]
    var attachments: [String: DemoAttachmentRecord]
    var nextAttachmentID: Int
    var nextTurnID: Int = 1
    var activeTurns: [String: DemoActiveTurn]
    var activeTurnByChat: [String: String]
    var tasks: [String: TaskRecord]
    var taskEvents: [String: [TaskEventRecord]]
    var taskLatestSteps: [String: String]
    var nextTaskEventID: Int
    var approvals: [String: Approval]
    var approvalFullFacts: [String: [ApprovalFact]]
    var receipts: [String: DecisionReceipt]
    var outcomes: [String: DecisionOutcome]
    var answeredElsewhere: Set<String>
    var pendingValidations: [String: DemoPendingValidation]
    var routines: [String: Routine]
    var routineRuns: [String: [RoutineRun]]
    var pages: [String: DemoPageState]
    var conflictInjectedPages: Set<String> = []
    var connectors: [Connector]
    var connectorOffers: [DemoConnectorOffer]
    var memories: [String: MemoryItem]
    var memoryAvailability: DemoMemoryAvailability
    var memorySettingsGlobal: DemoMemorySettings
    var memorySettingsOverrides: [String: DemoMemorySettingsOverride]
    var nextMemoryID = 1
    var nextTaskID = 1
    var nextApprovalID = 1
    var nextChatID = 1
    var nextRoutineID = 1
    var nextPageID = 1
    var nextConnectorID = 1
    var nextRoutineRunID = 1

    var online: Bool = true
    var dropNextSendPlacement: DemoDropPlacement?
    var closed: Bool = false

    var subscriptions: [Int: DemoSubscription] = [:]
    var nextSubscriptionID: Int = 1

    var scheduleItems: [DemoScheduledItem] = []
    var nextScheduleID: Int = 1
    var nextSerial: Int = 1
    var livePump: Task<Void, Never>?

    var projectionRevision: Int = 0
    var projectionObservers: [UUID: @MainActor @Sendable (DemoProjectionSnapshot) -> Void] = [:]

    init(seed: DemoSeed, clock: DemoClock, generation: Int) {
        self.seed = seed
        self.scenario = seed.scenario
        self.clock = clock
        self.generation = generation
        self.launchDate = seed.now
        self.bot = seed.bot
        self.provider = seed.provider
        self.serverVersion = seed.serverVersion
        self.webSearchStatus = seed.webSearchStatus
        self.chats = seed.chats
        self.messages = seed.messages
        self.nextMessageSeq = Dictionary(
            uniqueKeysWithValues: seed.chats.map { chat in
                let highest = (seed.messages[chat.id] ?? []).map(\.seq).max() ?? 0
                return (chat.id, highest + 1)
            }
        )
        self.attachments = [:]
        self.nextAttachmentID = 1
        self.activeTurns = [:]
        self.activeTurnByChat = [:]
        self.tasks = Dictionary(uniqueKeysWithValues: seed.tasks.map { ($0.id, $0) })
        self.taskEvents = seed.taskEvents
        var steps: [String: String] = [:]
        for (taskId, events) in seed.taskEvents {
            if let latest = events
                .sorted(by: { $0.id < $1.id })
                .last(where: { $0.kind == .progress })?.message
                .trimmingCharacters(in: .whitespacesAndNewlines),
               !latest.isEmpty {
                steps[taskId] = latest
            }
        }
        self.taskLatestSteps = steps
        self.nextTaskEventID = (seed.taskEvents.values.flatMap { $0 }.map(\.id).max() ?? 0) + 1
        self.approvals = Dictionary(uniqueKeysWithValues: seed.approvals.map { ($0.id, $0) })
        self.approvalFullFacts = seed.approvalFullFacts
        self.receipts = [:]
        self.outcomes = [:]
        self.answeredElsewhere = []
        self.pendingValidations = [:]
        self.routines = Dictionary(uniqueKeysWithValues: seed.routines.map { ($0.id, $0) })
        self.routineRuns = seed.routineRuns
        self.pages = Dictionary(
            uniqueKeysWithValues: seed.pages.map { page in
                let revisions = (seed.pageRevisions[page.id] ?? []).sorted { $0.item.version > $1.item.version }
                return (page.id, DemoPageState(record: page, revisions: revisions))
            }
        )
        self.connectors = seed.connectors
        self.connectorOffers = seed.connectorOffers
        self.memories = Dictionary(uniqueKeysWithValues: seed.memories.map { ($0.id, $0) })
        self.memoryAvailability = seed.memoryAvailability
        var global = seed.memorySettings
        global.scopeKey = "global"
        global.botId = nil
        self.memorySettingsGlobal = global
        self.memorySettingsOverrides = [:]
        var initialSchedule: [DemoScheduledItem] = []
        var scheduleID = 1
        var serial = 1
        func addInitial(_ due: Date, _ action: DemoScheduledAction, after base: Date) {
            let dueDate = max(due, base)
            initialSchedule.append(
                DemoScheduledItem(id: scheduleID, due: dueDate, serial: serial, action: action)
            )
            scheduleID += 1
            serial += 1
        }
        let base = seed.now
        for approval in seed.approvals where approval.status == .pending {
            addInitial(
                approval.expiresAt,
                .approvalExpire(approvalId: approval.id),
                after: base
            )
        }
        for routine in seed.routines where routine.enabled {
            if let next = routine.nextRunAt, next > base {
                addInitial(next, .routineFire(routineId: routine.id), after: base)
            }
        }
        if !seed.tasks.isEmpty && seed.approvals.contains(where: { $0.id == DemoSeed.mailApprovalID }) {
            addInitial(
                base.addingTimeInterval(5),
                .taskProgress(taskId: "t-capacity", message: "Checking available capacity"),
                after: base
            )
            addInitial(
                base.addingTimeInterval(10),
                .taskComplete(
                    taskId: "t-capacity",
                    summary: "Three boxes compared.",
                    result: "Three boxes compared.\nThe photo volume needs 38 GB more."
                ),
                after: base
            )
            addInitial(
                base.addingTimeInterval(12),
                .taskStart(taskId: "t-verify"),
                after: base
            )
            addInitial(
                base.addingTimeInterval(15),
                .taskProgress(taskId: "t-verify", message: "Checking the drive label"),
                after: base
            )
            addInitial(
                base.addingTimeInterval(20),
                .taskComplete(
                    taskId: "t-verify",
                    summary: "The spare drive is readable.",
                    result: "The spare drive is readable and labelled."
                ),
                after: base
            )
        }
        self.scheduleItems = initialSchedule
        self.nextScheduleID = scheduleID
        self.nextSerial = serial
    }

    func start() async {
        ensureLivePump()
    }

    func shutdown() async {
        closed = true
        livePump?.cancel()
        livePump = nil
        for (_, subscription) in subscriptions {
            subscription.continuation.finish()
        }
        subscriptions.removeAll()
        projectionObservers.removeAll()
        for (_, validation) in pendingValidations {
            validation.continuation.resume(throwing: CancellationError())
        }
        pendingValidations.removeAll()
        scheduleItems.removeAll()
    }

    func isOnline() -> Bool {
        online
    }

    func setOnline(_ value: Bool) {
        online = value
        if value {
            dropNextSendPlacement = nil
        }
    }

    func dropNextSend(_ placement: DemoDropPlacement? = .beforeAcknowledgement) {
        dropNextSendPlacement = placement
    }

    func ensureOnline() throws {
        if !online {
            throw TapsClientError.unreachable(.notConnectedToInternet)
        }
    }

    func warmUp() async throws {
        guard scenario == .slow else {
            return
        }
        let target = launchDate.addingTimeInterval(1.2)
        let current = await clock.now()
        if current < target {
            try await clock.sleep(until: target)
        }
    }

    func projectionSnapshot() -> DemoProjectionSnapshot {
        DemoProjectionSnapshot(
            generation: generation,
            revision: projectionRevision,
            tasks: tasks.values.map(\.item),
            latestSteps: taskLatestSteps,
            approvals: Array(approvals.values),
            receipts: receipts,
            outcomes: outcomes,
            answeredElsewhere: answeredElsewhere,
            fullFacts: approvalFullFacts,
            answerSteps: Dictionary(
                uniqueKeysWithValues: activeTurns.values.compactMap { turn in
                    guard let step = turn.step, !step.isEmpty else {
                        return nil
                    }
                    return (turn.turnId, step)
                }
            )
        )
    }

    func addProjectionObserver(
        _ handler: @escaping @MainActor @Sendable (DemoProjectionSnapshot) -> Void
    ) -> UUID {
        let id = UUID()
        projectionObservers[id] = handler
        return id
    }

    func removeProjectionObserver(_ id: UUID) {
        projectionObservers.removeValue(forKey: id)
    }

    func publishProjection() {
        projectionRevision += 1
        guard !projectionObservers.isEmpty else {
            return
        }
        let snapshot = projectionSnapshot()
        for handler in projectionObservers.values {
            Task { @MainActor in
                handler(snapshot)
            }
        }
    }

    @discardableResult
    func schedule(
        after interval: TimeInterval,
        from base: Date,
        action: DemoScheduledAction
    ) -> Int {
        let id = nextScheduleID
        let item = DemoScheduledItem(
            id: id,
            due: base.addingTimeInterval(interval),
            serial: nextSerial,
            action: action
        )
        nextScheduleID += 1
        nextSerial += 1
        scheduleItems.append(item)
        ensureLivePump()
        return id
    }

    @discardableResult
    func schedule(
        at date: Date,
        action: DemoScheduledAction
    ) -> Int {
        let id = nextScheduleID
        let item = DemoScheduledItem(
            id: id,
            due: date,
            serial: nextSerial,
            action: action
        )
        nextScheduleID += 1
        nextSerial += 1
        scheduleItems.append(item)
        ensureLivePump()
        return id
    }

    func cancelScheduled(where matches: (DemoScheduledAction) -> Bool) {
        scheduleItems.removeAll { matches($0.action) }
    }

    private func ensureLivePump() {
        guard !closed, !clock.isManualClock else {
            return
        }
        livePump?.cancel()
        livePump = Task { [weak self] in
            await self?.runLivePump()
        }
    }

    private func runLivePump() async {
        while !Task.isCancelled && !closed {
            guard !scheduleItems.isEmpty else {
                livePump = nil
                return
            }
            let next = scheduleItems.min { lhs, rhs in
                if lhs.due != rhs.due {
                    return lhs.due < rhs.due
                }
                if lhs.serial != rhs.serial {
                    return lhs.serial < rhs.serial
                }
                return lhs.id < rhs.id
            }
            guard let next else {
                livePump = nil
                return
            }
            do {
                try await clock.sleep(until: next.due)
            } catch {
                return
            }
            let now = await clock.now()
            processDue(at: now)
        }
    }

    func advanceClock(to date: Date) async {
        await clock.advance(to: date)
        let now = await clock.now()
        processDue(at: now)
    }

    func advanceClock(by interval: TimeInterval) async {
        let current = await clock.now()
        await advanceClock(to: current.addingTimeInterval(interval))
    }

    func reconcile(at date: Date) async -> DemoProjectionSnapshot {
        if await clock.isManual {
            await clock.advance(to: date)
        }
        let now = await clock.now()
        processDue(at: now)
        publishProjection()
        return projectionSnapshot()
    }

    private func processDue(at now: Date) {
        var guardCount = 0
        while guardCount < 20_000 {
            guardCount += 1
            let due = scheduleItems
                .filter { $0.due <= now }
                .sorted { lhs, rhs in
                    if lhs.due != rhs.due {
                        return lhs.due < rhs.due
                    }
                    if lhs.serial != rhs.serial {
                        return lhs.serial < rhs.serial
                    }
                    return lhs.id < rhs.id
                }
            guard let next = due.first else {
                break
            }
            scheduleItems.removeAll { $0.id == next.id }
            perform(next.action, at: next.due)
        }
    }

    func perform(_ action: DemoScheduledAction, at now: Date) {
        switch action {
        case .turnToken(let turnId, let chunk):
            handleTurnToken(turnId: turnId, chunk: chunk, at: now)
        case .turnStep(let turnId, let text):
            handleTurnStep(turnId: turnId, text: text, at: now)
        case .turnFinish(let turnId):
            handleTurnFinish(turnId: turnId, at: now)
        case .linkedTaskCreate(let turnId, let chatId, let plan, let startAt, let progressAt, let completeAt):
            handleLinkedTaskCreate(
                turnId: turnId,
                chatId: chatId,
                plan: plan,
                now: now,
                startAt: startAt,
                progressAt: progressAt,
                completeAt: completeAt
            )
        case .questionCreate(let turnId, let chatId, let plan):
            handleQuestionCreate(turnId: turnId, chatId: chatId, plan: plan, at: now)
        case .approvalValidation(let approvalId):
            handleApprovalValidation(approvalId: approvalId, at: now)
        case .approvalExpire(let approvalId):
            handleApprovalExpire(approvalId: approvalId, at: now)
        case .approvalRunning(let approvalId):
            handleApprovalRunning(approvalId: approvalId, at: now)
        case .approvalFinish(let approvalId):
            handleApprovalFinish(approvalId: approvalId, at: now)
        case .taskStart(let taskId):
            handleTaskStart(taskId: taskId, at: now)
        case .taskProgress(let taskId, let message):
            handleTaskProgress(taskId: taskId, message: message, at: now)
        case .taskComplete(let taskId, let summary, let result):
            handleTaskComplete(taskId: taskId, summary: summary, result: result, at: now)
        case .routineFire(let routineId):
            handleRoutineFire(routineId: routineId, at: now)
        }
    }

    func serverError(status: Int, code: String, message: String) -> TapsClientError {
        .server(status: status, code: code, message: message)
    }

    func health() async throws -> ServerHealth {
        try ensureOnline()
        let now = await clock.now()
        return ServerHealth(
            status: "ok",
            version: serverVersion,
            uptimeSeconds: max(0, Int(now.timeIntervalSince(launchDate)))
        )
    }

    func bots() async throws -> [Bot] {
        try await warmUp()
        try ensureOnline()
        return [bot]
    }

    func createBot(
        name: String,
        instructions: String,
        provider: String,
        model: String
    ) async throws -> Bot {
        try ensureOnline()
        throw DemoServiceError.unsupported("Adding an assistant isn't part of this demo.")
    }

    func updateBot(id: String, _ patch: BotPatch) async throws -> Bot {
        try await warmUp()
        try ensureOnline()
        guard id == bot.id else {
            throw serverError(status: 404, code: "not_found", message: "That assistant no longer exists.")
        }
        let now = await clock.now()
        let updated = Bot(
            id: bot.id,
            name: patch.name ?? bot.name,
            instructions: patch.instructions ?? bot.instructions,
            provider: patch.provider ?? bot.provider,
            model: patch.model ?? bot.model,
            createdAt: bot.createdAt,
            updatedAt: now
        )
        bot = updated
        publishProjection()
        return updated
    }

    func chats(botId: String?) async throws -> [Chat] {
        try await warmUp()
        try ensureOnline()
        let filtered = chats.filter { botId == nil || $0.botId == botId }
        return filtered.sorted { lhs, rhs in
            if lhs.updatedAt != rhs.updatedAt {
                return lhs.updatedAt > rhs.updatedAt
            }
            return lhs.id < rhs.id
        }
    }

    func createChat(botId: String, title: String) async throws -> Chat {
        try await warmUp()
        try ensureOnline()
        guard botId == bot.id else {
            throw serverError(status: 404, code: "not_found", message: "That assistant no longer exists.")
        }
        let now = await clock.now()
        let chat = Chat(
            id: "c-new-\(nextChatID)",
            botId: botId,
            title: title,
            createdAt: now,
            updatedAt: now
        )
        nextChatID += 1
        chats.append(chat)
        messages[chat.id] = []
        nextMessageSeq[chat.id] = 1
        publishProjection()
        return chat
    }

    func renameChat(id: String, title: String) async throws -> Chat {
        try await warmUp()
        try ensureOnline()
        guard let index = chats.firstIndex(where: { $0.id == id }) else {
            throw serverError(status: 404, code: "not_found", message: "That chat no longer exists.")
        }
        let current = chats[index]
        let updated = Chat(
            id: current.id,
            botId: current.botId,
            title: title,
            createdAt: current.createdAt,
            updatedAt: await clock.now()
        )
        chats[index] = updated
        publishProjection()
        return updated
    }
}
