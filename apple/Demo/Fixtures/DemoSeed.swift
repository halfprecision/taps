import Foundation
import TapsCore

enum DemoMemoryAvailability: Equatable, Sendable {
    case available
    case locked
    case serverNeedsUpdate
}

struct DemoConnectorOffer: Equatable, Sendable, Identifiable {
    let id: String
    let name: String
    let summary: String
    let detail: String
    let address: String?
    let available: Bool
    let note: String
}

struct DemoSeed: Sendable {
    let scenario: DemoScenario
    let now: Date
    let calendar: Calendar
    let bot: Bot
    let mainChat: Chat
    let chats: [Chat]
    let messages: [String: [Message]]
    let tasks: [TaskRecord]
    let taskEvents: [String: [TaskEventRecord]]
    let approvals: [Approval]
    let approvalFullFacts: [String: [ApprovalFact]]
    let routines: [Routine]
    let routineRuns: [String: [RoutineRun]]
    let pages: [PageRecord]
    let pageRevisions: [String: [PageRevision]]
    let connectors: [Connector]
    let connectorOffers: [DemoConnectorOffer]
    let memories: [MemoryItem]
    let memorySettings: DemoMemorySettings
    let memoryAvailability: DemoMemoryAvailability
    let provider: Provider
    let webSearchStatus: WebSearchStatus
    let serverVersion: String
    let initialDraftText: String?

    static let botID = "b-main"
    static let mainChatID = "c-main"
    static let storageChatID = "c-storage"
    static let rotaChatID = "c-rota"
    static let providerID = "local"
    static let modelID = "standard"
    static let providerName = "Local engine"
    static let modelName = "Standard"
    static let serverVersion = "0.1.0"
    static let sourceMessageID = "m-retention-source"
    static let reportTaskID = "t-report"
    static let mailApprovalID = "q-mail"
    static let handoverPageID = "p-handover"
    static let retentionMemoryID = "mem-retention"

    static func make(
        scenario: DemoScenario,
        now: Date,
        calendar: Calendar = Calendar(identifier: .gregorian)
    ) -> DemoSeed {
        let startOfToday = calendar.startOfDay(for: now)
        let yesterdayStart = calendar.date(byAdding: .day, value: -1, to: startOfToday)
            ?? startOfToday.addingTimeInterval(-86_400)
        let twoDaysStart = calendar.date(byAdding: .day, value: -2, to: startOfToday)
            ?? startOfToday.addingTimeInterval(-172_800)

        let bot = Bot(
            id: botID,
            name: "Taps",
            instructions: "",
            provider: providerID,
            model: modelID,
            createdAt: now.addingTimeInterval(-30 * 86_400),
            updatedAt: now.addingTimeInterval(-30 * 86_400)
        )

        let questionExpiry: Date? = scenario == .expired
            ? now.addingTimeInterval(3)
            : nil
        let questionCreated = questionExpiry.map { $0.addingTimeInterval(-24 * 60 * 60) }
            ?? now.addingTimeInterval(-20 * 60)
        let questionUserTime = questionCreated.addingTimeInterval(-60)

        let sideTitles: (String, String)
        if scenario == .longText {
            sideTitles = (
                "Speicherplatz-Überprüfung für die monatliche Sicherung",
                "Wochenplan für die Speicherprüfung am Wochenende"
            )
        } else {
            sideTitles = ("Storage renewal", "Weekend rota")
        }

        let mainChat = Chat(
            id: mainChatID,
            botId: botID,
            title: "Main chat",
            createdAt: now.addingTimeInterval(-30 * 86_400),
            updatedAt: questionCreated
        )
        let storageChat = Chat(
            id: storageChatID,
            botId: botID,
            title: sideTitles.0,
            createdAt: now.addingTimeInterval(-12 * 86_400),
            updatedAt: now.addingTimeInterval(-2 * 3_600)
        )
        let rotaChat = Chat(
            id: rotaChatID,
            botId: botID,
            title: sideTitles.1,
            createdAt: now.addingTimeInterval(-8 * 86_400),
            updatedAt: now.addingTimeInterval(-20 * 3_600)
        )
        let isEmpty = scenario == .empty
        let chats = isEmpty ? [mainChat] : [mainChat, storageChat, rotaChat]

        var messages: [String: [Message]] = [:]
        var allMessages: [Message] = []
        if !isEmpty {
            allMessages = mainMessages(
                scenario: scenario,
                now: now,
                calendar: calendar,
                startOfToday: startOfToday,
                yesterdayStart: yesterdayStart,
                twoDaysStart: twoDaysStart,
                questionCreated: questionCreated,
                questionUserTime: questionUserTime
            )
            messages[mainChatID] = allMessages
            messages[storageChatID] = sideMessages(
                chatId: storageChatID,
                lines: [
                    ("user", "Compare the storage boxes for the renewal."),
                    ("assistant", "There are three boxes to compare. I put the details in the workspace."),
                ],
                start: storageChat.updatedAt.addingTimeInterval(-600)
            )
            messages[rotaChatID] = sideMessages(
                chatId: rotaChatID,
                lines: [
                    ("user", "Plan the weekend rota."),
                    ("assistant", "Here is a simple rota for Saturday and Sunday."),
                ],
                start: rotaChat.updatedAt.addingTimeInterval(-600)
            )
        } else {
            messages[mainChatID] = []
        }

        var events: [TaskEventRecord] = []
        var nextEventID = 1
        func appendEvent(
            taskId: String,
            kind: TaskEventRecord.Kind,
            message: String,
            at date: Date,
            into events: inout [TaskEventRecord]
        ) -> Int {
            let id = nextEventID
            nextEventID += 1
            events.append(
                TaskEventRecord(
                    id: id,
                    taskId: taskId,
                    kind: kind,
                    message: message,
                    createdAt: date
                )
            )
            return id
        }

        var tasks: [TaskRecord] = []
        var taskEvents: [String: [TaskEventRecord]] = [:]
        let requestTaskTitle = scenario == .longText
            ? "Nächtlichen Speicherbericht an das Team-Postfach senden"
            : "Send the backup report"
        if !isEmpty {
            let reportItem = TaskListItem(
                id: reportTaskID,
                botId: botID,
                chatId: mainChatID,
                title: requestTaskTitle,
                status: .waitingApproval,
                summary: nil,
                error: nil,
                createdAt: questionCreated,
                updatedAt: questionCreated,
                startedAt: questionUserTime,
                completedAt: nil,
                routineId: nil
            )
            tasks.append(TaskRecord(item: reportItem, prompt: "Send the nightly backup report.", result: nil))
            var reportEvents: [TaskEventRecord] = []
            appendEvent(taskId: reportTaskID, kind: .created, message: "Task created", at: questionCreated.addingTimeInterval(-40), into: &reportEvents)
            appendEvent(taskId: reportTaskID, kind: .started, message: "Started", at: questionCreated.addingTimeInterval(-30), into: &reportEvents)
            appendEvent(taskId: reportTaskID, kind: .progress, message: "Reading the report", at: questionCreated.addingTimeInterval(-20), into: &reportEvents)
            appendEvent(taskId: reportTaskID, kind: .progress, message: "Checking the recipient", at: questionCreated.addingTimeInterval(-15), into: &reportEvents)
            appendEvent(taskId: reportTaskID, kind: .progress, message: "Preparing the mail", at: questionCreated.addingTimeInterval(-10), into: &reportEvents)
            appendEvent(taskId: reportTaskID, kind: .progress, message: "Waiting for your answer", at: questionCreated.addingTimeInterval(-5), into: &reportEvents)
            taskEvents[reportTaskID] = reportEvents

        }

        if !isEmpty {
            let capacityTitle = scenario == .longText
                ? "Speicherplätze für die nächste Sicherung vergleichen"
                : "Compare three storage boxes"
            let capacityItem = TaskListItem(
                id: "t-capacity",
                botId: botID,
                chatId: nil,
                title: capacityTitle,
                status: .running,
                summary: nil,
                error: nil,
                createdAt: now.addingTimeInterval(-5 * 60),
                updatedAt: now.addingTimeInterval(-60),
                startedAt: now.addingTimeInterval(-4 * 60),
                completedAt: nil,
                routineId: nil
            )
            tasks.append(TaskRecord(item: capacityItem, prompt: "Compare the three storage boxes.", result: nil))
            var capacityEvents: [TaskEventRecord] = []
            appendEvent(taskId: "t-capacity", kind: .created, message: "Task created", at: now.addingTimeInterval(-5 * 60), into: &capacityEvents)
            appendEvent(taskId: "t-capacity", kind: .started, message: "Started", at: now.addingTimeInterval(-4 * 60), into: &capacityEvents)
            appendEvent(taskId: "t-capacity", kind: .progress, message: "Checking prices", at: now.addingTimeInterval(-60), into: &capacityEvents)
            taskEvents["t-capacity"] = capacityEvents

            let verifyItem = TaskListItem(
                id: "t-verify",
                botId: botID,
                chatId: nil,
                title: "Verify the spare drive",
                status: .queued,
                summary: nil,
                error: nil,
                createdAt: now.addingTimeInterval(-60),
                updatedAt: now.addingTimeInterval(-60),
                startedAt: nil,
                completedAt: nil,
                routineId: nil
            )
            tasks.append(TaskRecord(item: verifyItem, prompt: "Check that the spare drive is readable.", result: nil))
            var verifyEvents: [TaskEventRecord] = []
            appendEvent(taskId: "t-verify", kind: .created, message: "Task created", at: now.addingTimeInterval(-60), into: &verifyEvents)
            taskEvents["t-verify"] = verifyEvents

            let quoteTitle = scenario == .longText
                ? "Speicherplatzangebot beim Lagerraum einholen"
                : "Fetch storage quote"
            let quoteItem = TaskListItem(
                id: "t-quote",
                botId: botID,
                chatId: nil,
                title: quoteTitle,
                status: .failed,
                summary: nil,
                error: TaskFailure(
                    code: "connector_error",
                    message: "Stock room didn't answer. Check the connection."
                ),
                createdAt: now.addingTimeInterval(-2 * 3_600),
                updatedAt: now.addingTimeInterval(-2 * 3_600 + 60),
                startedAt: now.addingTimeInterval(-2 * 3_600),
                completedAt: now.addingTimeInterval(-2 * 3_600 + 60),
                routineId: nil
            )
            tasks.append(TaskRecord(item: quoteItem, prompt: "Fetch the latest storage quote from Stock room.", result: nil))
            var quoteEvents: [TaskEventRecord] = []
            appendEvent(taskId: "t-quote", kind: .created, message: "Task created", at: quoteItem.createdAt, into: &quoteEvents)
            appendEvent(taskId: "t-quote", kind: .started, message: "Started", at: quoteItem.createdAt, into: &quoteEvents)
            appendEvent(taskId: "t-quote", kind: .failed, message: "Stock room didn't answer.", at: quoteItem.updatedAt, into: &quoteEvents)
            taskEvents["t-quote"] = quoteEvents

            let stoppedItem = TaskListItem(
                id: "t-stopped",
                botId: botID,
                chatId: nil,
                title: "Draft the handover note",
                status: .canceled,
                summary: nil,
                error: nil,
                createdAt: now.addingTimeInterval(-4 * 3_600),
                updatedAt: now.addingTimeInterval(-4 * 3_600 + 30),
                startedAt: now.addingTimeInterval(-4 * 3_600),
                completedAt: now.addingTimeInterval(-4 * 3_600 + 30),
                routineId: nil
            )
            tasks.append(TaskRecord(item: stoppedItem, prompt: "Draft a handover note for the storage shelf.", result: nil))
            var stoppedEvents: [TaskEventRecord] = []
            appendEvent(taskId: "t-stopped", kind: .created, message: "Task created", at: stoppedItem.createdAt, into: &stoppedEvents)
            appendEvent(taskId: "t-stopped", kind: .started, message: "Started", at: stoppedItem.createdAt, into: &stoppedEvents)
            appendEvent(taskId: "t-stopped", kind: .canceled, message: "Stopped.", at: stoppedItem.updatedAt, into: &stoppedEvents)
            taskEvents["t-stopped"] = stoppedEvents

            let completedTitles = [
                "Check last night's backup",
                "Tidy the report list",
                "Compare the weekly growth",
                "Check the spare drive label",
                "Verify the shelf inventory",
                "Review the storage notes",
                "Check the photo volume",
                "Prepare the renewal summary",
                "Check the mailbox receipt",
                "List the removed copies",
                "Check the backup schedule",
                "Verify the archive folder",
                "Check the daily copy list",
                "Prepare the monthly counts",
                "Check the oldest backup",
                "Sort the storage boxes",
                "Review the retention rule",
                "Check the photo count",
                "Verify the report address",
                "Check the night log",
                "Prepare the shelf labels",
                "Check the drive status",
                "Clean the report drafts",
            ]
            for index in 0..<23 {
                let id = String(format: "t-done-%02d", index + 1)
                let created = now.addingTimeInterval(-1_800 - Double(index) * 1_200)
                let completed = created.addingTimeInterval(240)
                let title = scenario == .longText && index == 0
                    ? "Nächtliche Sicherung für alle vier Speicherplätze prüfen"
                    : completedTitles[index]
                let summary = index == 0
                    ? "All four volumes are complete."
                    : "Checked item \(index + 1). Nothing needs attention."
                let item = TaskListItem(
                    id: id,
                    botId: botID,
                    chatId: nil,
                    title: title,
                    status: .completed,
                    summary: summary,
                    error: nil,
                    createdAt: created,
                    updatedAt: completed,
                    startedAt: created.addingTimeInterval(10),
                    completedAt: completed,
                    routineId: nil
                )
                tasks.append(TaskRecord(item: item, prompt: title, result: summary))
                var doneEvents: [TaskEventRecord] = []
                appendEvent(taskId: id, kind: .created, message: "Task created", at: created, into: &doneEvents)
                appendEvent(taskId: id, kind: .started, message: "Started", at: created.addingTimeInterval(10), into: &doneEvents)
                appendEvent(taskId: id, kind: .completed, message: summary, at: completed, into: &doneEvents)
                taskEvents[id] = doneEvents
            }
        }

        let mailFacts = [
            ApprovalFact(label: "To", value: "ops@example.invalid"),
            ApprovalFact(label: "Subject", value: "Nightly backup report"),
            ApprovalFact(
                label: "Text",
                value: "All four volumes finished at 02:14. The photo volume grew by 38 GB."
            ),
        ]
        let mailApproval = Approval(
            id: mailApprovalID,
            botId: botID,
            chatId: mainChatID,
            taskId: reportTaskID,
            kind: .action,
            title: "Send mail?",
            detail: "Send the nightly backup report to the team mailbox.",
            facts: mailFacts,
            factsCut: false,
            connectorId: "team-mail",
            connectorName: "Team mail",
            toolName: "send_mail",
            actionLabel: "Send",
            risk: .permanent,
            options: [],
            recommendedOptionId: nil,
            selectedOptionId: nil,
            status: .pending,
            execution: .none,
            createdAt: questionCreated,
            expiresAt: questionExpiry ?? questionCreated.addingTimeInterval(24 * 60 * 60),
            answeredAt: nil
        )
        let approvals = isEmpty ? [] : [mailApproval]
        let fullFacts: [String: [ApprovalFact]] = isEmpty
            ? [:]
            : [mailApprovalID: mailFacts]

        let routines = isEmpty ? [] : makeRoutines(now: now, scenario: scenario)
        let routineRuns = isEmpty ? [:] : makeRoutineRuns(now: now, routines: routines)

        let pages = isEmpty ? [] : makePages(
            now: now,
            calendar: calendar,
            scenario: scenario
        )
        let pageRevisions = isEmpty ? [:] : makePageRevisions(now: now, calendar: calendar)

        let connectors = makeConnectors(now: now, scenario: scenario)
        let offers = makeOffers()
        let memoryItems: [MemoryItem]
        if isEmpty {
            memoryItems = []
        } else {
            memoryItems = makeMemories(now: now, scenario: scenario)
        }
        let memoryAvailability: DemoMemoryAvailability = scenario == .memoryLocked
            ? .locked
            : .available
        let memorySettings = DemoMemorySettings(
            scopeKey: botID,
            botId: botID,
            learningPaused: false,
            allowSensitive: false,
            memoryProvider: providerID,
            memoryModel: modelID,
            learningWatermark: now.addingTimeInterval(-3_600),
            generation: 1,
            forgetGeneration: 0,
            updatedAt: now
        )

        let provider = Provider(
            id: providerID,
            name: providerName,
            kind: "chat-completions",
            available: true,
            source: "config",
            enabled: true,
            baseUrl: "https://provider.example.invalid/v1",
            hasApiKey: false,
            apiKeyPreview: nil,
            defaultModel: modelID,
            preset: nil,
            reasoningEffort: nil
        )
        let webSearch = WebSearchStatus(
            activeProvider: .auto,
            configuredProvider: .auto,
            provider: .auto,
            canManage: true,
            requiresAdminToken: false
        )

        let draftText: String? = scenario == .longText
            ? (1...40).map { "Line \($0): draft note for the storage review." }.joined(separator: "\n")
            : nil

        return DemoSeed(
            scenario: scenario,
            now: now,
            calendar: calendar,
            bot: bot,
            mainChat: mainChat,
            chats: chats,
            messages: messages,
            tasks: tasks,
            taskEvents: taskEvents,
            approvals: approvals,
            approvalFullFacts: fullFacts,
            routines: routines,
            routineRuns: routineRuns,
            pages: pages,
            pageRevisions: pageRevisions,
            connectors: connectors,
            connectorOffers: offers,
            memories: memoryItems,
            memorySettings: memorySettings,
            memoryAvailability: memoryAvailability,
            provider: provider,
            webSearchStatus: webSearch,
            serverVersion: serverVersion,
            initialDraftText: draftText
        )
    }

    private static func mainMessages(
        scenario: DemoScenario,
        now: Date,
        calendar: Calendar,
        startOfToday: Date,
        yesterdayStart: Date,
        twoDaysStart: Date,
        questionCreated: Date,
        questionUserTime: Date
    ) -> [Message] {
        var result: [Message] = []
        let earlierBase = twoDaysStart.addingTimeInterval(8 * 3_600)
        for index in 1...55 {
            let createdAt = earlierBase.addingTimeInterval(Double(index - 1) * 120)
            let role: Message.Role
            let text: String
            if index == 4 {
                role = .user
                text = "Keep daily copies for 14 days."
            } else if index == 5 {
                role = .assistant
                text = "I will keep daily copies for 14 days."
            } else if index == 12 {
                role = .assistant
                text = "Run this to list the volumes:\n\n```text\nls /backups\nls /backups/photos\n```"
            } else if index == 14 && scenario == .longText {
                role = .user
                text = "يرجى التحقق من النسخ الاحتياطية اليومية."
            } else if index == 15 && scenario == .longText {
                role = .assistant
                text = "Die täglichen Sicherungen wurden für alle vier Speicherplätze geprüft."
            } else if index % 2 == 0 {
                role = .user
                text = "Check the storage log item \(index)."
            } else {
                role = .assistant
                text = "I checked item \(index). Nothing needs attention."
            }
            let messageID = index == 4
                ? sourceMessageID
                : String(format: "m-main-%02d", index)
            result.append(
                Message(
                    id: messageID,
                    chatId: mainChatID,
                    turnId: String(format: "turn-main-%02d", index),
                    seq: index,
                    role: role,
                    status: .complete,
                    blocks: [.text(text)],
                    createdAt: createdAt,
                    completedAt: createdAt.addingTimeInterval(1)
                )
            )
        }

        let yesterdayRequestTime = yesterdayStart.addingTimeInterval(9 * 3_600)
        let yesterdayAnswerTime = yesterdayRequestTime.addingTimeInterval(120)
        let requestID = "m-ask-backup"
        let answerID = "m-answer-backup"
        result.append(
            Message(
                id: requestID,
                chatId: mainChatID,
                turnId: "turn-ask-backup",
                seq: 56,
                role: .user,
                status: .complete,
                blocks: [.text("Check last night's backup")],
                createdAt: yesterdayRequestTime,
                completedAt: yesterdayRequestTime
            )
        )
        result.append(
            Message(
                id: answerID,
                chatId: mainChatID,
                turnId: "turn-ask-backup",
                seq: 57,
                role: .assistant,
                status: .complete,
                blocks: [.text("All four volumes finished at 02:14. The photo volume grew by 38 GB.")],
                createdAt: yesterdayAnswerTime,
                completedAt: yesterdayAnswerTime
            )
        )

        if scenario != .expired {
            appendQuestionMessages(
                into: &result,
                userTime: questionUserTime,
                approvalTime: questionCreated
            )
        } else {
            appendQuestionMessages(
                into: &result,
                userTime: questionCreated.addingTimeInterval(-60),
                approvalTime: questionCreated
            )
        }
        return result
    }

    private static func appendQuestionMessages(
        into result: inout [Message],
        userTime: Date,
        approvalTime: Date
    ) {
        result.append(
            Message(
                id: "m-send-report",
                chatId: mainChatID,
                turnId: "turn-send-report",
                seq: 58,
                role: .user,
                status: .complete,
                blocks: [.text("Send the nightly backup report")],
                createdAt: userTime,
                completedAt: userTime
            )
        )
        result.append(
            Message(
                id: "m-mail-question",
                chatId: mainChatID,
                turnId: "turn-send-report",
                seq: 59,
                role: .assistant,
                status: .complete,
                blocks: [
                    .text("The report is ready to send."),
                    .approval(
                        approvalId: mailApprovalID,
                        title: "Send mail?",
                        state: .pending,
                        answeredAt: nil,
                        outcome: nil,
                        choice: nil
                    ),
                ],
                createdAt: approvalTime,
                completedAt: approvalTime
            )
        )
    }

    private static func sideMessages(
        chatId: String,
        lines: [(String, String)],
        start: Date
    ) -> [Message] {
        var result: [Message] = []
        for (index, line) in lines.enumerated() {
            let role: Message.Role = line.0 == "user" ? .user : .assistant
            let date = start.addingTimeInterval(Double(index) * 60)
            result.append(
                Message(
                    id: "\(chatId)-m-\(index + 1)",
                    chatId: chatId,
                    turnId: "\(chatId)-turn-\(index + 1)",
                    seq: index + 1,
                    role: role,
                    status: .complete,
                    blocks: [.text(line.1)],
                    createdAt: date,
                    completedAt: date
                )
            )
        }
        return result
    }

    private static func makeRoutines(
        now: Date,
        scenario: DemoScenario
    ) -> [Routine] {
        let long = scenario == .longText
        let nightlyNext = nextUTC(hour: 2, minute: 0, weekday: nil, after: now)
        let rotaNext = nextUTC(hour: 7, minute: 30, weekday: 2, after: now)
        let nightlyTitle = long
            ? "Nächtliche Sicherung aller Speicherplätze prüfen"
            : "Nightly backup check"
        let rotaTitle = long
            ? "Wöchentliche Überprüfung des Speicherplatzes"
            : "Weekly storage review"
        let quoteTitle = "Weekly storage quote"
        let nightlyRunDate = nightlyNext.addingTimeInterval(-86_400)
        let nightlyRun = RoutineRun(
            id: "run-nightly-1",
            routineId: "r-nightly",
            taskId: "t-done-01",
            trigger: .scheduled,
            status: .completed,
            scheduledFor: nightlyRunDate,
            summary: "All four volumes are complete.",
            startedAt: nightlyRunDate,
            completedAt: nightlyRunDate.addingTimeInterval(40)
        )
        let rotaRunDate = rotaNext.addingTimeInterval(-7 * 86_400)
        let rotaRun = RoutineRun(
            id: "run-rota-1",
            routineId: "r-rota",
            taskId: "t-done-02",
            trigger: .scheduled,
            status: .completed,
            scheduledFor: rotaRunDate,
            summary: "Storage review finished.",
            startedAt: rotaRunDate,
            completedAt: rotaRunDate.addingTimeInterval(120)
        )
        let failedRun = RoutineRun(
            id: "run-quote-failed",
            routineId: "r-quote",
            taskId: "t-quote",
            trigger: .scheduled,
            status: .failed,
            scheduledFor: now.addingTimeInterval(-3 * 86_400),
            errorMessage: "Stock room didn't answer.",
            startedAt: now.addingTimeInterval(-3 * 86_400),
            completedAt: now.addingTimeInterval(-3 * 86_400 + 60)
        )
        let nightly = Routine(
            id: "r-nightly",
            botId: botID,
            title: nightlyTitle,
            prompt: long
                ? "Prüfe die nächtliche Sicherung und melde jeden Datenträger, der ungewöhnlich gewachsen ist."
                : "Check last night's backup and report any volume that grew.",
            schedule: .cron(expression: "0 2 * * *"),
            timeZone: "UTC",
            enabled: true,
            nextRunAt: nightlyNext,
            lastRun: nightlyRun,
            createdAt: now.addingTimeInterval(-10 * 86_400),
            updatedAt: now.addingTimeInterval(-86_400)
        )
        let rota = Routine(
            id: "r-rota",
            botId: botID,
            title: rotaTitle,
            prompt: "Review storage growth and compare the boxes.",
            schedule: .cron(expression: "30 7 * * 1"),
            timeZone: "UTC",
            enabled: true,
            nextRunAt: rotaNext,
            lastRun: rotaRun,
            createdAt: now.addingTimeInterval(-20 * 86_400),
            updatedAt: now.addingTimeInterval(-7 * 86_400)
        )
        let quote = Routine(
            id: "r-quote",
            botId: botID,
            title: quoteTitle,
            prompt: "Fetch the latest storage quote from Stock room.",
            schedule: .cron(expression: "0 9 * * 1"),
            timeZone: "UTC",
            enabled: false,
            nextRunAt: nil,
            lastRun: failedRun,
            createdAt: now.addingTimeInterval(-30 * 86_400),
            updatedAt: now.addingTimeInterval(-3 * 86_400)
        )
        return [nightly, rota, quote]
    }

    private static func makeRoutineRuns(
        now: Date,
        routines: [Routine]
    ) -> [String: [RoutineRun]] {
        var runs: [String: [RoutineRun]] = [:]
        for routine in routines {
            switch routine.id {
            case "r-nightly":
                if let last = routine.lastRun {
                    runs[routine.id] = [last]
                }
            case "r-rota":
                if let last = routine.lastRun {
                    runs[routine.id] = [last]
                }
            case "r-quote":
                runs[routine.id] = [
                    RoutineRun(
                        id: "run-quote-failed",
                        routineId: "r-quote",
                        taskId: "t-quote",
                        trigger: .scheduled,
                        status: .failed,
                        scheduledFor: now.addingTimeInterval(-3 * 86_400),
                        errorMessage: "Stock room didn't answer.",
                        startedAt: now.addingTimeInterval(-3 * 86_400),
                        completedAt: now.addingTimeInterval(-3 * 86_400 + 60)
                    ),
                    RoutineRun(
                        id: "run-quote-skipped",
                        routineId: "r-quote",
                        trigger: .scheduled,
                        status: .skipped,
                        scheduledFor: now.addingTimeInterval(-10 * 86_400),
                        skipReason: .serverOffline,
                        startedAt: now.addingTimeInterval(-10 * 86_400),
                        completedAt: now.addingTimeInterval(-10 * 86_400)
                    ),
                ]
            default:
                break
            }
        }
        return runs
    }

    private static func makePages(
        now: Date,
        calendar: Calendar,
        scenario: DemoScenario
    ) -> [PageRecord] {
        let long = scenario == .longText
        let today = calendar.startOfDay(for: now)
        let storageTime = max(today.addingTimeInterval(60), now.addingTimeInterval(-3_600))
        let handoverTime = calendar.date(byAdding: .day, value: -2, to: now)
            ?? now.addingTimeInterval(-2 * 86_400)
        let checklistTime = calendar.date(byAdding: .day, value: -12, to: now)
            ?? now.addingTimeInterval(-12 * 86_400)

        let storageTitle = long
            ? "Speicherplatz erneuern und alle vier Datenträger prüfen"
            : "Storage renewal"
        let handoverTitle = "Backup handover"
        let checklistTitle = long
            ? "Wiederherstellungsliste für den nächsten Speicherplatz"
            : "Restore checklist"

        let storageBody = """
        # Storage renewal

        - Compare three boxes before Friday.
        - Confirm the photo volume needs 38 GB more.
        - Keep daily copies for 14 days.
        """
        let handoverBodyV3 = """
        # Backup handover

        Last night's backup finished at 02:14.

        The photo volume grew by 38 GB this week.
        Keep the report address ready for the team mailbox.
        """
        let checklistBody = """
        # Restore checklist

        1. Read the latest backup log.
        2. Check all four volumes.
        3. Restore one sample file.
        """

        func item(
            id: String,
            title: String,
            summary: String,
            version: Int,
            createdAt: Date,
            updatedAt: Date
        ) -> PageRecord {
            PageRecord(
                item: PageListItem(
                    id: id,
                    botId: botID,
                    chatId: nil,
                    title: title,
                    summary: summary,
                    contentType: .markdown,
                    version: version,
                    createdAt: createdAt,
                    updatedAt: updatedAt
                ),
                content: ""
            )
        }

        return [
            PageRecord(
                item: item(
                    id: "p-storage",
                    title: storageTitle,
                    summary: "Compare three boxes before Friday and keep daily copies for 14 days.",
                    version: 1,
                    createdAt: storageTime.addingTimeInterval(-86_400),
                    updatedAt: storageTime
                ).item,
                content: storageBody
            ),
            PageRecord(
                item: item(
                    id: handoverPageID,
                    title: handoverTitle,
                    summary: "Last night's backup finished at 02:14 and the photo volume grew by 38 GB.",
                    version: 3,
                    createdAt: handoverTime.addingTimeInterval(-8 * 86_400),
                    updatedAt: handoverTime
                ).item,
                content: handoverBodyV3
            ),
            PageRecord(
                item: item(
                    id: "p-checklist",
                    title: checklistTitle,
                    summary: "Read the latest backup log and restore one sample file.",
                    version: 2,
                    createdAt: checklistTime.addingTimeInterval(-2 * 86_400),
                    updatedAt: checklistTime
                ).item,
                content: checklistBody
            ),
        ]
    }

    private static func makePageRevisions(
        now: Date,
        calendar: Calendar
    ) -> [String: [PageRevision]] {
        let handoverTime = calendar.date(byAdding: .day, value: -2, to: now)
            ?? now.addingTimeInterval(-2 * 86_400)
        let revision1 = PageRevision(
            item: PageRevisionListItem(
                pageId: handoverPageID,
                version: 1,
                title: "Backup handover",
                summary: "Notes for the next backup keeper.",
                contentType: .markdown,
                author: .assistant,
                createdAt: handoverTime.addingTimeInterval(-8 * 86_400)
            ),
            content: "# Backup handover\n\nNotes for the next backup keeper."
        )
        let revision2 = PageRevision(
            item: PageRevisionListItem(
                pageId: handoverPageID,
                version: 2,
                title: "Backup handover",
                summary: "Last night's backup finished at 02:14.",
                contentType: .markdown,
                author: .assistant,
                createdAt: handoverTime.addingTimeInterval(-4 * 86_400)
            ),
            content: "# Backup handover\n\nLast night's backup finished at 02:14.\n\nThe photo volume grew by 24 GB this week."
        )
        let revision3 = PageRevision(
            item: PageRevisionListItem(
                pageId: handoverPageID,
                version: 3,
                title: "Backup handover",
                summary: "Last night's backup finished at 02:14 and the photo volume grew by 38 GB.",
                contentType: .markdown,
                author: .user,
                createdAt: handoverTime
            ),
            content: "# Backup handover\n\nLast night's backup finished at 02:14.\n\nThe photo volume grew by 38 GB this week.\nKeep the report address ready for the team mailbox."
        )
        let storageRevision = PageRevision(
            item: PageRevisionListItem(
                pageId: "p-storage",
                version: 1,
                title: "Storage renewal",
                summary: "Compare three boxes before Friday.",
                contentType: .markdown,
                author: .assistant,
                createdAt: now.addingTimeInterval(-2 * 86_400)
            ),
            content: "# Storage renewal\n\n- Compare three boxes before Friday.\n- Confirm the photo volume needs 38 GB more.\n- Keep daily copies for 14 days."
        )
        let checklistV1 = PageRevision(
            item: PageRevisionListItem(
                pageId: "p-checklist",
                version: 1,
                title: "Restore checklist",
                summary: "Read the latest backup log.",
                contentType: .markdown,
                author: .assistant,
                createdAt: now.addingTimeInterval(-14 * 86_400)
            ),
            content: "# Restore checklist\n\n1. Read the latest backup log.\n2. Check all four volumes."
        )
        let checklistV2 = PageRevision(
            item: PageRevisionListItem(
                pageId: "p-checklist",
                version: 2,
                title: "Restore checklist",
                summary: "Read the latest backup log and restore one sample file.",
                contentType: .markdown,
                author: .user,
                createdAt: now.addingTimeInterval(-12 * 86_400)
            ),
            content: "# Restore checklist\n\n1. Read the latest backup log.\n2. Check all four volumes.\n3. Restore one sample file."
        )
        return [
            handoverPageID: [revision1, revision2, revision3],
            "p-storage": [storageRevision],
            "p-checklist": [checklistV1, checklistV2],
        ]
    }

    private static func makeConnectors(
        now: Date,
        scenario: DemoScenario
    ) -> [Connector] {
        let long = scenario == .longText
        let teamMail = Connector(
            id: "team-mail",
            name: long ? "Team-Postfach für die Speicherberichte" : "Team mail",
            transport: .streamableHTTP,
            enabled: true,
            approval: .changes,
            supportsApproval: true,
            source: .managed,
            status: .connected,
            lastError: nil,
            tools: [
                ConnectorTool(
                    name: "send_mail",
                    description: "Send a message from the team mailbox.",
                    offeredAs: "team_mail_send",
                    access: "write"
                ),
                ConnectorTool(
                    name: "read_mail",
                    description: "Read recent messages in the team mailbox.",
                    offeredAs: "team_mail_read",
                    access: "read"
                ),
            ],
            url: "https://mail.example.invalid/mcp",
            headers: [ConnectorKeyPreview(name: "Authorization", preview: "••••a1b2")],
            command: nil,
            args: nil,
            env: nil,
            createdAt: now.addingTimeInterval(-20 * 86_400),
            updatedAt: now.addingTimeInterval(-2 * 86_400)
        )
        let stockRoom = Connector(
            id: "stock-room",
            name: "Stock room",
            transport: .streamableHTTP,
            enabled: true,
            approval: .changes,
            supportsApproval: true,
            source: .managed,
            status: .error,
            lastError: "Connection timed out",
            tools: [
                ConnectorTool(
                    name: "list_stock",
                    description: "List storage boxes in the stock room.",
                    offeredAs: "stock_list",
                    access: "read"
                ),
            ],
            url: "https://stock.example.invalid/mcp",
            headers: [ConnectorKeyPreview(name: "Authorization", preview: "••••7f3a")],
            command: nil,
            args: nil,
            env: nil,
            createdAt: now.addingTimeInterval(-25 * 86_400),
            updatedAt: now.addingTimeInterval(-2 * 3_600)
        )
        let config = Connector(
            id: "home-notes",
            name: "Home notes",
            transport: .streamableHTTP,
            enabled: true,
            approval: .always,
            supportsApproval: true,
            source: .config,
            status: .connected,
            lastError: nil,
            tools: [
                ConnectorTool(
                    name: "read_notes",
                    description: "Read notes from the configured shelf.",
                    offeredAs: "home_notes_read",
                    access: "read"
                ),
            ],
            url: "https://notes.example.invalid/mcp",
            headers: [],
            command: nil,
            args: nil,
            env: nil,
            createdAt: now.addingTimeInterval(-30 * 86_400),
            updatedAt: now.addingTimeInterval(-30 * 86_400)
        )
        return [teamMail, stockRoom, config]
    }

    private static func makeOffers() -> [DemoConnectorOffer] {
        [
            DemoConnectorOffer(
                id: "shared-notes",
                name: "Shared notes",
                summary: "Read notes and add checklists.",
                detail: "Connect a notes shelf with an address and a key.",
                address: "https://notes.example.invalid/mcp",
                available: true,
                note: "Connect with an address and a key."
            ),
            DemoConnectorOffer(
                id: "photo-shelf",
                name: "Photo shelf",
                summary: "Browse albums and pick pictures.",
                detail: "This service opens through its own sign-in page.",
                address: nil,
                available: false,
                note: "Taps can't open this sign-in page yet."
            ),
        ]
    }

    private static func makeMemories(
        now: Date,
        scenario: DemoScenario
    ) -> [MemoryItem] {
        let botScope = MemoryScope.bot(botID)
        let retention = MemoryItem(
            id: retentionMemoryID,
            scope: botScope,
            path: "rules",
            title: "Keep daily copies for 14 days",
            body: "Keep daily copies for 14 days.",
            status: .active,
            confidence: .inferred,
            provenance: DemoMemoryProvenance(
                origin: .auto,
                sourceChatId: mainChatID,
                sourceMessageId: sourceMessageID,
                sourceQuote: "Keep daily copies for 14 days."
            ),
            expiresAt: nil,
            archivedAt: nil,
            archiveReason: nil,
            supersededBy: nil,
            createdAt: now.addingTimeInterval(-86_400),
            updatedAt: now.addingTimeInterval(-86_400)
        )
        let projectTitle = scenario == .longText
            ? "Speicherplatz erneuern und die vier Datenträger vergleichen"
            : "Storage renewal"
        let project = MemoryItem(
            id: "mem-project",
            scope: botScope,
            path: "workstreams/storage-renewal",
            title: projectTitle,
            body: "Compare four storage boxes before the renewal date in spring.",
            status: .active,
            confidence: .confirmed,
            provenance: DemoMemoryProvenance(origin: .tool),
            expiresAt: nil,
            archivedAt: nil,
            archiveReason: nil,
            supersededBy: nil,
            createdAt: now.addingTimeInterval(-5 * 3_600),
            updatedAt: now.addingTimeInterval(-3 * 3_600)
        )
        let shared = MemoryItem(
            id: "mem-shared",
            scope: .shared,
            path: "notes",
            title: "Spare keys",
            body: "The spare drive is in the drawer beside the shelf.",
            status: .active,
            confidence: .confirmed,
            provenance: DemoMemoryProvenance(origin: .user),
            expiresAt: nil,
            archivedAt: nil,
            archiveReason: nil,
            supersededBy: nil,
            createdAt: now.addingTimeInterval(-2 * 86_400),
            updatedAt: now.addingTimeInterval(-2 * 86_400)
        )
        let archived = MemoryItem(
            id: "mem-archived",
            scope: botScope,
            path: "archive/old-quote",
            title: "Old storage quote",
            body: "Last year's quote is no longer needed.",
            status: .archived,
            confidence: .confirmed,
            provenance: DemoMemoryProvenance(origin: .user),
            expiresAt: nil,
            archivedAt: now.addingTimeInterval(-5 * 86_400),
            archiveReason: .manual,
            supersededBy: nil,
            createdAt: now.addingTimeInterval(-20 * 86_400),
            updatedAt: now.addingTimeInterval(-5 * 86_400)
        )
        var items = [retention, project, shared, archived]
        if scenario == .longText {
            for index in 0..<201 {
                let id = String(format: "m-note-%03d", index)
                let isOldest = index == 0
                let title = isOldest
                    ? "Harbour lantern"
                    : String(format: "Storage note %03d", index)
                let body: String
                if isOldest {
                    body = "The spare lantern is in the lower cupboard by the door."
                } else if index == 100 {
                    body = "Die Notiz beschreibt die Ordnung der Regale und die Beschriftung der Kisten."
                } else {
                    body = "Note \(index) about the shelf and the spare boxes."
                }
                let updated = now.addingTimeInterval(-5 * 86_400 - Double(201 - index) * 60)
                items.append(
                    MemoryItem(
                        id: id,
                        scope: botScope,
                        path: "notes",
                        title: title,
                        body: body,
                        status: .active,
                        confidence: .confirmed,
                        provenance: DemoMemoryProvenance(origin: .user),
                        expiresAt: nil,
                        archivedAt: nil,
                        archiveReason: nil,
                        supersededBy: nil,
                        createdAt: updated,
                        updatedAt: updated
                    )
                )
            }
        }
        return items
    }

    private static func nextUTC(
        hour: Int,
        minute: Int,
        weekday: Int?,
        after now: Date
    ) -> Date {
        let utc = MemoryExpiry.utcCalendar
        var calendar = utc
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? utc.timeZone
        var candidate = calendar.startOfDay(for: now)
        for offset in 0..<15 {
            let day = calendar.date(byAdding: .day, value: offset, to: calendar.startOfDay(for: now)) ?? candidate
            var components = calendar.dateComponents([.year, .month, .day], from: day)
            components.hour = hour
            components.minute = minute
            components.second = 0
            guard let date = calendar.date(from: components) else {
                continue
            }
            if date <= now {
                continue
            }
            if let weekday {
                let actual = calendar.component(.weekday, from: date)
                if actual != weekday {
                    continue
                }
            }
            candidate = date
            return candidate
        }
        return now.addingTimeInterval(86_400)
    }
}
