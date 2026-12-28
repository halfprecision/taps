import Foundation
import Testing
import TapsCore

@Suite("Work, tasks and routines")
@MainActor
struct WorkTests {
    private func taskItem(
        id: String,
        title: String = "Task",
        status: TaskStatus = .completed,
        createdAt: TimeInterval,
        updatedAt: TimeInterval,
        chatId: String? = nil,
        startedAt: TimeInterval? = nil,
        routineId: String? = nil,
        summary: String? = nil,
        error: TaskFailure? = nil
    ) -> TaskListItem {
        TaskListItem(
            id: id,
            botId: DemoSeed.botID,
            chatId: chatId,
            title: title,
            status: status,
            summary: summary,
            error: error,
            createdAt: Date(timeIntervalSince1970: createdAt),
            updatedAt: Date(timeIntervalSince1970: updatedAt),
            startedAt: startedAt.map { Date(timeIntervalSince1970: $0) },
            completedAt: status.isFinished ? Date(timeIntervalSince1970: updatedAt) : nil,
            routineId: routineId
        )
    }

    @Test func workListSectionsAndFormValidation() {
        let approval = Approval(
            id: "q-1",
            botId: DemoSeed.botID,
            chatId: "c-main",
            taskId: "t-wait",
            kind: .action,
            title: "Send mail?",
            detail: "Send the report.",
            facts: [ApprovalFact(label: "To", value: "ops@example.invalid")],
            actionLabel: "Send",
            status: .pending,
            createdAt: Date(timeIntervalSince1970: 10),
            expiresAt: Date(timeIntervalSince1970: 1000)
        )
        let resolved = Approval(
            id: "q-done",
            botId: DemoSeed.botID,
            chatId: "c-main",
            kind: .action,
            title: "Already answered?",
            actionLabel: "Send",
            status: .approved,
            execution: .ready,
            createdAt: Date(timeIntervalSince1970: 5),
            expiresAt: Date(timeIntervalSince1970: 1000)
        )
        #expect(QuestionAttention.pending([resolved, approval]).map(\.id) == ["q-1"])
        let chatQuestions = QuestionAttention.forChat([approval, resolved], chatId: "c-main")
        #expect(chatQuestions.map(\.id) == ["q-1"])
        #expect(QuestionAttention.lineTitle(chatQuestions) == "Send mail?")
        #expect(QuestionAttention.lineSubtitle(chatQuestions) == "To ops@example.invalid")
        let secondApproval = Approval(
            id: "q-2",
            botId: DemoSeed.botID,
            chatId: "c-main",
            kind: .action,
            title: "Delete file?",
            actionLabel: "Delete",
            status: .pending,
            createdAt: Date(timeIntervalSince1970: 20),
            expiresAt: Date(timeIntervalSince1970: 1000)
        )
        #expect(QuestionAttention.lineTitle([approval, secondApproval]) == "2 questions for you")
        #expect(QuestionAttention.lineSubtitle([approval, secondApproval]) == nil)
        let waitingWithQuestion = taskItem(
            id: "t-wait",
            title: "Waiting with question",
            status: .waitingApproval,
            createdAt: 5,
            updatedAt: 5
        )
        let orphanWaiting = taskItem(
            id: "t-orphan",
            title: "Waiting alone",
            status: .waitingApproval,
            createdAt: 30,
            updatedAt: 30
        )
        let running = taskItem(
            id: "t-run",
            title: "Running",
            status: .running,
            createdAt: 100,
            updatedAt: 100
        )
        let queuedNew = taskItem(
            id: "t-q1",
            title: "Queued new",
            status: .queued,
            createdAt: 200,
            updatedAt: 200
        )
        let queuedOld = taskItem(
            id: "t-q2",
            title: "Queued old",
            status: .queued,
            createdAt: 150,
            updatedAt: 150
        )
        let needs = QuestionAttention.needsYou(
            approvals: [approval, resolved],
            tasks: [orphanWaiting, waitingWithQuestion, running]
        )
        let needsTitles: [String] = needs.map(\.title)
        let needsTitlesMatch: Bool = needsTitles == ["Waiting alone", "Send mail?"]
            || needsTitles == ["Send mail?", "Waiting alone"]
        #expect(needsTitlesMatch)
        let byApproval = needs.first { $0.approvalId == "q-1" }
        let byFallback = needs.first { $0.taskId == "t-orphan" }
        #expect(byApproval?.subtitle == "To ops@example.invalid")
        #expect(byApproval?.taskId == "t-wait")
        #expect(byFallback?.approvalId == nil)
        #expect(byFallback?.subtitle == "Can't load the question. Tap to try again.")
        #expect(needs.count == 2)
        #expect(TaskListSections.inProgress([queuedOld, running, queuedNew]).map(\.id) == ["t-run", "t-q1", "t-q2"])
        let finishedNew = taskItem(
            id: "t-done-new",
            title: "Done new",
            status: .completed,
            createdAt: 10,
            updatedAt: 400
        )
        let failed = taskItem(
            id: "t-failed",
            title: "Failed",
            status: .failed,
            createdAt: 10,
            updatedAt: 500
        )
        let stopped = taskItem(
            id: "t-stopped",
            title: "Stopped",
            status: .canceled,
            createdAt: 10,
            updatedAt: 300
        )
        let finishedIDs: [String] = TaskListSections.finished(
            [stopped, finishedNew, failed, running]
        ).map(\.id)
        #expect(finishedIDs == ["t-failed", "t-done-new", "t-stopped"])
        let limitedFinishedIDs: [String] = TaskListSections.finished(
            [stopped, finishedNew, failed],
            limit: 2
        ).map(\.id)
        #expect(limitedFinishedIDs == ["t-failed", "t-done-new"])

        var taskDraft = TaskFormDraft()
        #expect(taskDraft.validate() == .failure(.taskTitleRequired))
        taskDraft.title = String(repeating: "a", count: 201)
        #expect(taskDraft.validate() == .failure(.titleTooLong))
        taskDraft.title = "Check the shelf"
        #expect(taskDraft.validate() == .failure(.taskPromptRequired))
        taskDraft.prompt = String(repeating: "p", count: 32_001)
        #expect(taskDraft.validate() == .failure(.promptTooLong))
        taskDraft.prompt = "  Check the shelf and report what changed.  "
        let taskValidation = taskDraft.validate()
        let expectedTaskPayload = TaskFormPayload(
            title: "Check the shelf",
            prompt: "Check the shelf and report what changed."
        )
        #expect(taskValidation == .success(expectedTaskPayload))
        let quick = TaskFormDraft.quickTask(from: "  one two three four five six seven eight  ")
        let expectedQuickPayload = TaskFormPayload(
            title: "one two three four five six",
            prompt: "one two three four five six seven eight"
        )
        #expect(quick == .success(expectedQuickPayload))
        #expect(TaskFormDraft.quickTask(from: "   ") == .failure(.taskPromptRequired))
        let longWord = String(repeating: "x", count: 300)
        #expect(TaskFormDraft.quickTitle(from: longWord).count == 200)

        var routineDraft = RoutineFormDraft()
        #expect(routineDraft.validate() == .failure(.routineTitleRequired))
        routineDraft.title = "Nightly backup"
        #expect(routineDraft.validate() == .failure(.routinePromptRequired))
        routineDraft.prompt = "Check the backup."
        var schedule = RoutineScheduleDraft(timeZone: "UTC")
        schedule.frequency = .day
        schedule.hour = 2
        schedule.minute = 0
        routineDraft.schedule = schedule
        let routineValidation = routineDraft.validate()
        let expectedRoutinePayload = RoutineFormPayload(
            title: "Nightly backup",
            prompt: "Check the backup.",
            schedule: .cron(expression: "0 2 * * *"),
            timeZone: "UTC",
            enabled: true
        )
        #expect(routineValidation == .success(expectedRoutinePayload))
        var invalidWeek = RoutineScheduleDraft(timeZone: "UTC")
        invalidWeek.frequency = .week
        invalidWeek.weekdays = []
        routineDraft.schedule = invalidWeek
        #expect(routineDraft.validate() == .failure(.schedule("Choose at least one day.")))
        var invalidZone = schedule
        invalidZone.timeZone = "Not/AZone"
        routineDraft.schedule = invalidZone
        #expect(routineDraft.validate() == .failure(.schedule("Enter a valid time zone, such as Europe/Oslo.")))
        let seeded = Routine(
            id: "r-test",
            botId: DemoSeed.botID,
            title: "Seeded",
            prompt: "Do it.",
            schedule: .interval(everyMinutes: 60),
            timeZone: "UTC",
            enabled: false,
            nextRunAt: nil,
            lastRun: nil,
            createdAt: Date(timeIntervalSince1970: 1),
            updatedAt: Date(timeIntervalSince1970: 1)
        )
        let fromRoutine = RoutineFormDraft(routine: seeded)
        #expect(fromRoutine.title == "Seeded")
        #expect(fromRoutine.enabled == false)
        let seededValidation = fromRoutine.validate()
        let expectedSeededPayload = RoutineFormPayload(
            title: "Seeded",
            prompt: "Do it.",
            schedule: .interval(everyMinutes: 60),
            timeZone: "UTC",
            enabled: false
        )
        #expect(seededValidation == .success(expectedSeededPayload))
    }

    @Test func cardOrderAndUniquenessStayStable() {
        let first = taskItem(id: "a", title: "First old", createdAt: 100, updatedAt: 100, chatId: "c")
        let firstUpdated = taskItem(id: "a", title: "First new", createdAt: 100, updatedAt: 300, chatId: "c")
        let second = taskItem(id: "b", title: "Second", createdAt: 200, updatedAt: 200, chatId: "c")
        let third = taskItem(id: "c", title: "Third", createdAt: 200, updatedAt: 250, chatId: "c")
        let otherChat = taskItem(id: "d", title: "Other", createdAt: 150, updatedAt: 150, chatId: "x")
        let ordered = WorkPresentation.orderedTasks([second, first, third, firstUpdated, otherChat])
        #expect(ordered.map(\.id) == ["a", "d", "b", "c"])
        #expect(ordered.first?.title == "First new")
        #expect(Set(ordered.map(\.id)).count == ordered.count)
        let reversed = WorkPresentation.orderedTasks([third, first, second, firstUpdated])
        #expect(reversed.map(\.id) == ["a", "b", "c"])
        let changed = taskItem(id: "b", title: "Second changed", createdAt: 200, updatedAt: 900, chatId: "c")
        let afterUpdate = WorkPresentation.orderedTasks([second, third, firstUpdated, changed])
        #expect(afterUpdate.map(\.id) == ["a", "b", "c"])
        let updatedTask: TaskListItem? = afterUpdate.first { (task: TaskListItem) -> Bool in
            task.id == "b"
        }
        #expect(updatedTask?.title == "Second changed")

        let activity = ActivityIndex()
        let item = taskItem(id: "a", title: "Card", status: .running, createdAt: 10, updatedAt: 20, chatId: "c-main")
        activity.applyProjection(
            tasks: [item, item],
            approvals: [],
            latestSteps: [:],
            receipts: [:],
            outcomes: [:],
            answeredElsewhere: []
        )
        #expect(activity.cards(inChatId: "c-main").map(\.id) == ["a"])
    }

    @Test func projectionDiffAnnouncesOnceFromBaseline() {
        let index = ActivityIndex()
        let baselineApproval = Approval(
            id: "q-base",
            botId: DemoSeed.botID,
            chatId: "c-main",
            kind: .action,
            title: "Send?",
            actionLabel: "Send",
            status: .pending,
            createdAt: Date(timeIntervalSince1970: 10),
            expiresAt: Date(timeIntervalSince1970: 1000)
        )
        let baselineFailed = taskItem(
            id: "t-base-failed",
            status: .failed,
            createdAt: 1,
            updatedAt: 2,
            error: TaskFailure(code: "e", message: "No answer.")
        )
        index.applyProjection(
            tasks: [baselineFailed],
            approvals: [baselineApproval],
            latestSteps: [:],
            receipts: [:],
            outcomes: [:],
            answeredElsewhere: []
        )
        #expect(index.announcements.isEmpty)
        #expect(index.announcement == nil)
        index.applyProjection(
            tasks: [baselineFailed],
            approvals: [baselineApproval],
            latestSteps: [:],
            receipts: [:],
            outcomes: [:],
            answeredElsewhere: []
        )
        #expect(index.announcements.isEmpty)
        let newApproval = Approval(
            id: "q-new",
            botId: DemoSeed.botID,
            chatId: "c-main",
            kind: .action,
            title: "Send report?",
            actionLabel: "Send",
            status: .pending,
            createdAt: Date(timeIntervalSince1970: 20),
            expiresAt: Date(timeIntervalSince1970: 2000)
        )
        let newFailed = taskItem(
            id: "t-new-failed",
            status: .failed,
            createdAt: 3,
            updatedAt: 4,
            error: TaskFailure(code: "e", message: "No answer.")
        )
        index.applyProjection(
            tasks: [baselineFailed, newFailed],
            approvals: [baselineApproval, newApproval],
            latestSteps: [:],
            receipts: [:],
            outcomes: [:],
            answeredElsewhere: []
        )
        #expect(index.announcements.count == 2)
        #expect(Set(index.announcements.map(\.text)) == ["Task failed", "Taps has a question"])
        let hasQuestionAnnouncement: Bool = index.announcements.contains {
            (item: ActivityAnnouncement) -> Bool in
            item.identity == "question|q-new"
        }
        #expect(hasQuestionAnnouncement)
        let hasFailedAnnouncement: Bool = index.announcements.contains {
            (item: ActivityAnnouncement) -> Bool in
            item.identity == "task-failed|t-new-failed|4000"
        }
        #expect(hasFailedAnnouncement)
        index.applyProjection(
            tasks: [baselineFailed, newFailed],
            approvals: [baselineApproval, newApproval],
            latestSteps: [:],
            receipts: [:],
            outcomes: [:],
            answeredElsewhere: []
        )
        #expect(index.announcements.count == 2)
    }

    @Test func chatAnnouncementsHappenOncePerEvent() {
        let index = ActivityIndex()
        #expect(index.announcements.isEmpty)
        #expect(index.announceTurnStarted(turnId: "turn-1")?.text == "Taps is answering")
        #expect(index.announceTurnStarted(turnId: "turn-1") == nil)
        #expect(index.announceTurnStarted(turnId: "turn-2")?.text == "Taps is answering")
        #expect(index.announceAnswerReady(messageId: "message-1")?.text == "Answer ready")
        #expect(index.announceAnswerReady(messageId: "message-1") == nil)
        #expect(index.announceAnswerReady(messageId: "message-2")?.text == "Answer ready")
        let announcementTexts: [String] = index.announcements.map(\.text)
        let expectedAnnouncementTexts: [String] = [
            "Taps is answering",
            "Taps is answering",
            "Answer ready",
            "Answer ready",
        ]
        #expect(announcementTexts == expectedAnnouncementTexts)
    }

    @Test func liveStepAndEveryStatusMapping() async {
        let index = ActivityIndex()
        let running = taskItem(
            id: "t1",
            title: "Run",
            status: .running,
            createdAt: 0,
            updatedAt: 10,
            startedAt: 0
        )
        let now = Date(timeIntervalSince1970: 240)
        let runningText: String = index.workPresentation(for: running, now: now).text
        #expect(runningText == "Running for 4 min")
        index.setLatestStep("Reading the log", forTaskId: "t1")
        #expect(index.workPresentation(for: running, now: now).text == "Reading the log")
        #expect(index.workPresentation(for: running, now: now).sign == .ring)
        let progress = TaskEventRecord(id: 1, taskId: "t1", kind: .progress, message: "Checking prices", createdAt: now)
        index.ingest(.progress(taskId: "t1", botId: DemoSeed.botID, chatId: nil, event: progress))
        #expect(index.latestStep(forTaskId: "t1") == "Checking prices")
        #expect(index.workPresentation(for: running, now: now).text == "Checking prices")

        let waiting = WorkPresentation.presentation(
            for: taskItem(id: "w", status: .waitingApproval, createdAt: 0, updatedAt: 0)
        )
        #expect(waiting.sign == .hand)
        #expect(waiting.text == "Needs you")
        #expect(waiting.tone == .waiting)
        let queued = WorkPresentation.presentation(
            for: taskItem(id: "q", status: .queued, createdAt: 0, updatedAt: 0)
        )
        #expect(queued.sign == .clock)
        #expect(queued.text == "Queued")
        #expect(queued.tone == .quiet)
        let done = WorkPresentation.presentation(
            for: taskItem(id: "d", status: .completed, createdAt: 0, updatedAt: 0)
        )
        #expect(done.sign == .check)
        #expect(done.text == "Done")
        #expect(done.tone == .quiet)
        let failed = WorkPresentation.presentation(
            for: taskItem(
                id: "f",
                status: .failed,
                createdAt: 0,
                updatedAt: 0,
                error: TaskFailure(code: "e", message: "The server didn't answer.")
            )
        )
        #expect(failed.sign == .triangle)
        #expect(failed.text == "Failed: The server didn't answer.")
        #expect(failed.tone == .danger)
        let failedNoReason = WorkPresentation.presentation(
            for: taskItem(id: "f2", status: .failed, createdAt: 0, updatedAt: 0)
        )
        #expect(failedNoReason.text == "Failed")
        let stopped = WorkPresentation.presentation(
            for: taskItem(id: "s", status: .canceled, createdAt: 0, updatedAt: 0)
        )
        #expect(stopped.sign == .minusCircle)
        #expect(stopped.text == "Stopped")
        #expect(stopped.tone == .quiet)
        let unknown = WorkPresentation.presentation(
            for: taskItem(id: "u", status: .unknown, createdAt: 0, updatedAt: 0)
        )
        #expect(unknown.sign == .questionMark)
        #expect(unknown.text == "Status unknown")
        #expect(unknown.tone == .quiet)
        #expect(WorkPresentation.durationText(seconds: 12) == "12 s")
        #expect(WorkPresentation.durationText(seconds: 240) == "4 min")
        #expect(WorkPresentation.durationText(seconds: 7_200) == "2 h")
        #expect(WorkPresentation.durationText(seconds: 172_800) == "2 d")

        let seed = DemoSeed.make(scenario: .standard, now: TestSupport.defaultNow, calendar: TestSupport.utcCalendar)
        let clock = DemoClock(mode: .manual(startingAt: seed.now))
        let service = DemoService(seed: seed, clock: clock, generation: 1)
        await service.advanceClock(by: 6)
        let snapshot = await service.projectionSnapshot()
        #expect(snapshot.latestSteps["t-capacity"] == "Checking available capacity")
        let activity = ActivityIndex()
        activity.applyProjection(
            tasks: snapshot.tasks,
            approvals: snapshot.approvals,
            latestSteps: snapshot.latestSteps,
            receipts: snapshot.receipts,
            outcomes: snapshot.outcomes,
            answeredElsewhere: snapshot.answeredElsewhere
        )
        #expect(activity.workPresentation(forTaskId: "t-capacity")?.text == "Checking available capacity")
        await service.advanceClock(by: 5)
        let finished = await service.projectionSnapshot()
        #expect(finished.latestSteps["t-capacity"] == nil)
        let doneTask = finished.tasks.first(where: { $0.id == "t-capacity" })
        #expect(doneTask?.status == .completed)
    }

    @Test func answerStepComesFromProjectionAndClears() {
        let index = ActivityIndex()
        let running = taskItem(
            id: "t-run",
            title: "Running task",
            status: .running,
            createdAt: 0,
            updatedAt: 10,
            startedAt: 0
        )
        index.applyProjection(
            tasks: [running],
            approvals: [],
            latestSteps: [:],
            receipts: [:],
            outcomes: [:],
            answeredElsewhere: [],
            answerSteps: ["turn-1": "Reading the backup log"]
        )
        #expect(index.answerStep(forTurnId: "turn-1") == "Reading the backup log")
        #expect(index.answerStep(forTurnId: "turn-2") == nil)
        index.applyProjection(
            tasks: [running],
            approvals: [],
            latestSteps: [:],
            receipts: [:],
            outcomes: [:],
            answeredElsewhere: [],
            answerSteps: ["turn-1": "   "]
        )
        #expect(index.answerStep(forTurnId: "turn-1") == nil)
        index.applyProjection(
            tasks: [running],
            approvals: [],
            latestSteps: [:],
            receipts: [:],
            outcomes: [:],
            answeredElsewhere: [],
            answerSteps: [:]
        )
        #expect(index.answerStep(forTurnId: "turn-1") == nil)
    }

    @Test func newTaskRetriesWithDraftAndCompletes() async throws {
        let seed = DemoSeed.make(scenario: .standard, now: TestSupport.defaultNow, calendar: TestSupport.utcCalendar)
        let clock = DemoClock(mode: .manual(startingAt: seed.now))
        let service = DemoService(seed: seed, clock: clock, generation: 1)
        let tasks = TasksModel(botId: seed.bot.id, service: service, pause: { _ in })
        await tasks.load()
        let initialCount = tasks.tasks.count
        await service.setOnline(false)
        let titleDraft = "New task from field"
        let promptDraft = "Check the shelf and report what changed."
        let failed = await tasks.create(
            title: titleDraft,
            prompt: promptDraft,
            chatId: seed.mainChat.id
        )
        #expect(failed == nil)
        #expect(tasks.actionProblem != nil)
        #expect(tasks.tasks.count == initialCount)
        #expect(titleDraft == "New task from field")
        #expect(promptDraft == "Check the shelf and report what changed.")
        await service.setOnline(true)
        let created = await tasks.create(
            title: titleDraft,
            prompt: promptDraft,
            chatId: seed.mainChat.id
        )
        let createdRecord = try #require(created)
        #expect(createdRecord.item.status == .queued)
        #expect(createdRecord.item.chatId == seed.mainChat.id)
        let hasCreatedTask: Bool = tasks.tasks.contains { (task: TaskListItem) -> Bool in
            task.id == createdRecord.id
        }
        #expect(hasCreatedTask)
        await service.advanceClock(by: 1.1)
        let running = try await service.getTask(id: createdRecord.id)
        #expect(running.task.item.status == .running)
        #expect(running.task.item.startedAt != nil)
        await service.advanceClock(by: 3.2)
        let done = try await service.getTask(id: createdRecord.id)
        #expect(done.task.item.status == .completed)
        #expect(done.task.result == "The sample task finished.\nNothing else needs attention.")
        #expect(done.events.map(\.kind).contains(.completed))
        await tasks.load()
        #expect(tasks.task(id: createdRecord.id)?.status == .completed)
    }

    @Test func bulkDeleteFailureLeavesRemainder() async throws {
        let seed = DemoSeed.make(scenario: .conflict, now: TestSupport.defaultNow, calendar: TestSupport.utcCalendar)
        let clock = DemoClock(mode: .manual(startingAt: seed.now))
        let service = DemoService(seed: seed, clock: clock, generation: 1)
        let tasks = TasksModel(botId: seed.bot.id, service: service, pause: { _ in })
        await tasks.load()
        let finishedBefore = tasks.tasks.filter { $0.status.isFinished }
        #expect(finishedBefore.count >= 24)
        let cleared = await tasks.clearFinished()
        #expect(!cleared)
        #expect(tasks.actionProblem == "One task could not be deleted.")
        let remaining = tasks.tasks.filter { $0.status.isFinished }
        #expect(!remaining.isEmpty)
        let remainingHasDoneTask: Bool = remaining.contains { (task: TaskListItem) -> Bool in
            task.id == "t-done-20"
        }
        #expect(remainingHasDoneTask)
        #expect(remaining.count < finishedBefore.count)
        let tasksHaveDoneTask: Bool = tasks.tasks.contains { (task: TaskListItem) -> Bool in
            task.id == "t-done-20"
        }
        #expect(tasksHaveDoneTask)
        await tasks.load()
        let reloadedTasksHaveDoneTask: Bool = tasks.tasks.contains {
            (task: TaskListItem) -> Bool in
            task.id == "t-done-20"
        }
        #expect(reloadedTasksHaveDoneTask)
    }

    @Test func terminalDeleteRules() async throws {
        let seed = DemoSeed.make(scenario: .standard, now: TestSupport.defaultNow, calendar: TestSupport.utcCalendar)
        let clock = DemoClock(mode: .manual(startingAt: seed.now))
        let service = DemoService(seed: seed, clock: clock, generation: 1)
        let tasks = TasksModel(botId: seed.bot.id, service: service, pause: { _ in })
        await tasks.load()
        let activeDeleted = await tasks.delete(id: "t-capacity")
        #expect(!activeDeleted)
        #expect(tasks.actionProblem == "Stop the task before deleting it.")
        let hasCapacityTask: Bool = tasks.tasks.contains { (task: TaskListItem) -> Bool in
            task.id == "t-capacity"
        }
        #expect(hasCapacityTask)
        do {
            try await service.deleteTask(id: "t-verify")
            Issue.record("Active task delete should fail")
        } catch let error as TapsClientError {
            #expect(error == .server(status: 409, code: "task_active", message: "Stop the task before deleting it."))
        }
        let finishedDeleted = await tasks.delete(id: "t-done-01")
        #expect(finishedDeleted)
        let hasDeletedDoneTask: Bool = tasks.tasks.contains { (task: TaskListItem) -> Bool in
            task.id == "t-done-01"
        }
        #expect(!hasDeletedDoneTask)
        do {
            _ = try await service.getTask(id: "t-done-01")
            Issue.record("Deleted task should be missing")
        } catch let error as TapsClientError {
            if case .server(status: 404, code: _, message: _) = error {
            } else {
                Issue.record("Expected 404")
            }
        }
        let record = try await service.createTask(
            botId: seed.bot.id,
            title: "Short lived",
            prompt: "Finish then remove.",
            chatId: seed.mainChat.id
        )
        await service.advanceClock(by: 4.5)
        let done = try await service.getTask(id: record.id)
        #expect(done.task.item.status == .completed)
        try await service.deleteTask(id: record.id)
    }

    @Test func routineRunSkipAndTimedTransitions() async throws {
        let seed = DemoSeed.make(scenario: .standard, now: TestSupport.defaultNow, calendar: TestSupport.utcCalendar)
        let clock = DemoClock(mode: .manual(startingAt: seed.now))
        let service = DemoService(seed: seed, clock: clock, generation: 1)
        let routines = RoutinesModel(botId: seed.bot.id, service: service)
        await routines.load()
        #expect(routines.routines.count == 3)
        await routines.loadDetail(id: "r-quote")
        #expect(routines.runs.map(\.status) == [.failed, .skipped])
        #expect(routines.runs.last?.skipReason == .serverOffline)
        #expect(routines.runs.last?.status.label == "Skipped")
        let ran = await routines.runNow(id: "r-nightly")
        let task = try #require(ran)
        #expect(task.item.routineId == "r-nightly")
        #expect(task.item.status == .queued)
        let runsAfterRun = try await service.listRoutineRuns(id: "r-nightly", limit: 10)
        #expect(runsAfterRun.first?.trigger == .manual)
        #expect(runsAfterRun.first?.status == .queued)
        #expect(runsAfterRun.first?.taskId == task.id)
        let routineAfterRun = try await service.getRoutine(id: "r-nightly")
        #expect(routineAfterRun.lastRun?.id == runsAfterRun.first?.id)
        #expect(routineAfterRun.nextRunAt != nil)
        await service.advanceClock(by: 1.1)
        let runningRun = try await service.listRoutineRuns(id: "r-nightly", limit: 10)
        #expect(runningRun.first?.status == .running)
        await service.advanceClock(by: 3.5)
        let completedTask = try await service.getTask(id: task.id)
        #expect(completedTask.task.item.status == .completed)
        let completedRun = try await service.listRoutineRuns(id: "r-nightly", limit: 10)
        #expect(completedRun.first?.status == .completed)
        #expect(completedRun.first?.summary == "The routine finished.")
        await routines.loadDetail(id: "r-nightly")
        #expect(routines.runs.first?.status == .completed)
        let nightlyAfterRun: Routine? = routines.routines.first { (routine: Routine) -> Bool in
            routine.id == "r-nightly"
        }
        #expect(nightlyAfterRun?.lastRun?.status == .completed)

        let nightly = try await service.getRoutine(id: "r-nightly")
        if let next = nightly.nextRunAt {
            await service.advanceClock(to: next.addingTimeInterval(5))
            let scheduled = try await service.listRoutineRuns(id: "r-nightly", limit: 10)
            let scheduledContainsNewRun: Bool = scheduled.contains {
                (run: RoutineRun) -> Bool in
                run.trigger == .scheduled
                    && run.status != .completed
                    && run.id != "run-nightly-1"
            }
            let hasScheduledRun: Bool = scheduledContainsNewRun
                || scheduled.first?.trigger == .scheduled
            #expect(hasScheduledRun)
            let refreshed = try await service.getRoutine(id: "r-nightly")
            #expect(refreshed.nextRunAt != nil)
            if let oldNext = nightly.nextRunAt, let newNext = refreshed.nextRunAt {
                #expect(newNext >= oldNext)
            }
        }
    }

    @Test func taskRemovalBreaksChatAndSearchLinks() async throws {
        let options = DemoOptions(appearance: .system, scenario: .standard)
        let clock = DemoClock(mode: .manual(startingAt: TestSupport.defaultNow))
        let runtime = DemoRuntime(
            options: options,
            clock: clock,
            startDate: TestSupport.defaultNow,
            calendar: TestSupport.utcCalendar
        )
        await runtime.start()
        let created = await runtime.session.tasks.create(
            title: "Linked card task",
            prompt: "Show in chat then remove.",
            chatId: DemoSeed.mainChatID
        )
        let record = try #require(created)
        await runtime.advance(by: 4.5)
        await runtime.reconcileOnForeground()
        let hasChatCard: Bool = runtime.activity.cards(inChatId: DemoSeed.mainChatID).contains {
            (task: TaskListItem) -> Bool in
            task.id == record.id
        }
        #expect(hasChatCard)
        let searchBefore = try await runtime.service.search(
            query: "Linked card task",
            types: [.task],
            limit: 20,
            adminToken: nil
        )
        let hasTaskInSearchBefore: Bool = searchBefore.results.contains {
            (result: SearchResult) -> Bool in
            result.taskId == record.id
        }
        #expect(hasTaskInSearchBefore)
        let deleted = await runtime.session.tasks.delete(id: record.id)
        #expect(deleted)
        await runtime.syncProjection()
        let hasDeletedChatCard: Bool = runtime.activity.cards(inChatId: DemoSeed.mainChatID).contains {
            (task: TaskListItem) -> Bool in
            task.id == record.id
        }
        #expect(!hasDeletedChatCard)
        let searchAfter = try await runtime.service.search(
            query: "Linked card task",
            types: [.task],
            limit: 20,
            adminToken: nil
        )
        let hasTaskInSearchAfter: Bool = searchAfter.results.contains {
            (result: SearchResult) -> Bool in
            result.taskId == record.id
        }
        #expect(!hasTaskInSearchAfter)
    }

    @Test func unknownResultStaysOutOfDone() async throws {
        let seed = DemoSeed.make(scenario: .unknownResult, now: TestSupport.defaultNow, calendar: TestSupport.utcCalendar)
        let clock = DemoClock(mode: .manual(startingAt: seed.now))
        let service = DemoService(seed: seed, clock: clock, generation: 1)
        let answerTask = Task {
            try await service.answerApproval(id: DemoSeed.mailApprovalID, .approve(optionId: nil))
        }
        await TestSupport.waitUntil {
            await service.pendingValidationCount() == 1
        }
        await service.advanceClock(by: 0.3)
        _ = try await answerTask.value
        await service.advanceClock(by: 2)
        let running = await service.approval(id: DemoSeed.mailApprovalID)
        #expect(running?.execution == .running)
        #expect(running?.status == .approved)
        await service.advanceClock(by: 4)
        let unknownApproval = await service.approval(id: DemoSeed.mailApprovalID)
        #expect(unknownApproval?.execution == .unknown)
        #expect(unknownApproval?.status == .approved)
        let outcome = await service.outcome(for: DemoSeed.mailApprovalID)
        #expect(outcome == .unknown)
        let detail = try await service.getTask(id: DemoSeed.reportTaskID)
        #expect(detail.task.item.status == .unknown)
        #expect(detail.task.item.status != .completed)
        let presentation = WorkPresentation.presentation(for: detail.task.item)
        #expect(presentation.text == "Status unknown")
        #expect(presentation.sign == .questionMark)
        let decisionText = DecisionPresentation.text(for: .unknown)
        #expect(decisionText == "May not have worked. Check before you try again.")
    }
}
