import Foundation
import Synchronization
import Testing
@testable import TapsCore

private final class PauseControl: Sendable {
    private struct State: Sendable {
        var durations: [Duration] = []
        var pendingReleases = 0
        var waiters: [AsyncStream<Void>.Continuation] = []
    }

    private let state = Mutex(State())

    func pause(_ duration: Duration) async throws {
        let pair = AsyncStream<Void>.makeStream()
        let stream = pair.stream
        let continuation = pair.continuation
        let shouldWait = state.withLock { state -> Bool in
            state.durations.append(duration)
            if state.pendingReleases > 0 {
                state.pendingReleases -= 1
                return false
            }
            state.waiters.append(continuation)
            return true
        }
        if !shouldWait {
            continuation.finish()
            return
        }
        await withTaskCancellationHandler {
            for await _ in stream {
                break
            }
        } onCancel: {
            continuation.finish()
        }
    }

    var durations: [Duration] {
        state.withLock { $0.durations }
    }

    func releaseOne() {
        let waiter = state.withLock { state -> AsyncStream<Void>.Continuation? in
            if state.waiters.isEmpty {
                state.pendingReleases += 1
                return nil
            }
            return state.waiters.removeFirst()
        }
        if let waiter {
            waiter.yield(())
            waiter.finish()
        }
    }
}

@MainActor
struct TasksModelTests {
    private func makeModel(
        service: FakeTapsService,
        botId: String = "b1",
        pause: @escaping @Sendable (Duration) async throws -> Void = { _ in }
    ) -> TasksModel {
        return TasksModel(botId: botId, service: service, pause: pause)
    }

    @Test func workItemsMapEveryStatusNotesAndSteps() {
        let cases: [(TaskStatus, WorkItem.State, String)] = [
            (.queued, .waiting, "Queued"),
            (.running, .working, ""),
            (.waitingApproval, .waiting, "Needs your answer"),
            (.completed, .done, ""),
            (.canceled, .done, "Canceled"),
            (.unknown, .waiting, ""),
        ]
        for (status, state, note) in cases {
            let task = fixtureTask(status: status, summary: "Summary")
            let item = WorkItem(task: task)
            #expect(item.id == task.id)
            #expect(item.title == task.title)
            #expect(item.detail == "Summary")
            #expect(item.state == state)
            #expect(item.note == note)
            #expect(item.needsAnswer == (status == .waitingApproval))
            #expect(item.steps.isEmpty)
        }
        let noSummary = WorkItem(task: fixtureTask(summary: nil))
        #expect(noSummary.detail.isEmpty)

        let failed = WorkItem(task: fixtureTask(
            status: .failed,
            error: TaskFailure(code: "provider_error", message: "Boom")
        ))
        #expect(failed.note == "Failed. Boom")
        let failedWithoutMessage = WorkItem(task: fixtureTask(status: .failed))
        #expect(failedWithoutMessage.note == "Failed")
        let failedBlankMessage = WorkItem(task: fixtureTask(
            status: .failed,
            error: TaskFailure(code: "provider_error", message: "  ")
        ))
        #expect(failedBlankMessage.note == "Failed")

        let events = [
            fixtureTaskEvent(id: 1, kind: .created),
            fixtureTaskEvent(id: 2, kind: .started),
            fixtureTaskEvent(id: 3, kind: .progress, message: "Reading"),
            fixtureTaskEvent(id: 4, kind: .progress, message: "   "),
            fixtureTaskEvent(id: 5, kind: .unknown, message: "Ignored"),
            fixtureTaskEvent(id: 6, kind: .completed),
            fixtureTaskEvent(id: 7, kind: .failed),
            fixtureTaskEvent(id: 8, kind: .canceled),
        ]
        let withEvents = WorkItem(task: fixtureTask(status: .completed), events: events)
        #expect(withEvents.steps == [
            WorkItem.Step(title: "Created"),
            WorkItem.Step(title: "Started"),
            WorkItem.Step(title: "Reading"),
            WorkItem.Step(title: "Completed"),
            WorkItem.Step(title: "Failed"),
            WorkItem.Step(title: "Canceled"),
        ])
    }

    @Test func loadSuccessFailureKeepsListAndRecovers() async {
        let service = FakeTapsService()
        let newer = fixtureTask(id: "t2", status: .running, created: 1700000020, updated: 1700000020)
        let older = fixtureTask(id: "t1", status: .queued, created: 1700000010, updated: 1700000010)
        service.setTasks([older, newer])
        let model = makeModel(service: service)

        await model.load()
        #expect(!model.isLoading)
        #expect(model.hasLoaded)
        #expect(model.problem == nil)
        #expect(model.tasks.map(\.id) == ["t2", "t1"])
        #expect(service.taskListCalls == [TaskListCall(botId: "b1", status: nil, limit: 200)])

        service.setTasksError(.unreachable(.cannotConnectToHost))
        await model.load()
        #expect(!model.isLoading)
        #expect(model.hasLoaded)
        #expect(model.tasks.map(\.id) == ["t2", "t1"])
        #expect(model.problem == .cannotReach)

        service.setTasksError(nil)
        service.setTasks([newer])
        await model.load()
        #expect(model.problem == nil)
        #expect(model.tasks == [newer])
    }

    @Test func staleLoadGenerationCannotOverwriteANewerOne() async {
        let service = FakeTapsService()
        let gateOne = AsyncGate()
        let gateTwo = AsyncGate()
        let calls = Mutex(0)
        let stale = fixtureTask(id: "stale", created: 1700000010)
        let fresh = fixtureTask(id: "fresh", created: 1700000020)
        service.setTasksHandler { _, _, _ in
            let number = calls.withLock { state -> Int in
                state += 1
                return state
            }
            if number == 1 {
                await gateOne.wait()
                return [stale]
            }
            await gateTwo.wait()
            return [fresh]
        }
        let model = makeModel(service: service)
        let first = Task {
            await model.load()
        }
        await waitUntil {
            service.taskListCalls.count == 1 && calls.withLock { $0 } == 1
        }
        let second = Task {
            await model.load()
        }
        await waitUntil {
            service.taskListCalls.count == 2 && calls.withLock { $0 } == 2
        }
        gateTwo.open()
        await second.value
        #expect(model.tasks == [fresh])
        #expect(!model.isLoading)
        #expect(model.hasLoaded)
        gateOne.open()
        await first.value
        #expect(model.tasks == [fresh])
        #expect(!model.isLoading)
        #expect(model.problem == nil)
    }

    @Test func setFilterSendsStatusAndDropsItemsAtOnce() async {
        let service = FakeTapsService()
        let queued = fixtureTask(id: "t1", status: .queued, created: 1700000010, updated: 1700000010)
        let running = fixtureTask(id: "t2", status: .running, created: 1700000020, updated: 1700000020)
        service.setTasks([queued, running])
        let model = makeModel(service: service)
        await model.load()
        #expect(model.tasks.map(\.id) == ["t2", "t1"])

        let gate = AsyncGate()
        service.setTasksGate(gate)
        let filterTask = Task {
            await model.setFilter(.running)
        }
        await waitUntil {
            model.statusFilter == .running && model.tasks.map(\.id) == ["t2"]
        }
        #expect(model.tasks == [running])
        service.setTasks([running])
        service.setTasksGate(nil)
        gate.open()
        await filterTask.value
        #expect(service.taskListCalls.last == TaskListCall(botId: "b1", status: .running, limit: 200))
        #expect(model.tasks == [running])

        let callsBefore = service.taskListCalls.count
        await model.setFilter(.running)
        #expect(service.taskListCalls.count == callsBefore)
    }

    @Test func filterAppliesToLiveEvents() async {
        let service = FakeTapsService()
        service.setTasks([])
        let recorder = CancelRecorder()
        let (response, continuation) = makeTestStream(cancelRecorder: recorder)
        service.enqueueAllTaskStream(.stream(response))
        let model = makeModel(service: service)
        await model.setFilter(.completed)
        #expect(service.taskListCalls.last?.status == .completed)

        let watchTask = Task {
            await model.watch()
        }
        await waitUntil {
            service.taskListCalls.count == 2
        }
        continuation.yield(taskCreatedSSE(
            id: 1,
            taskJSON: fixtureTaskJSON(id: "t1", status: "running")
        ))
        continuation.yield(taskCreatedSSE(
            id: 2,
            taskJSON: fixtureTaskJSON(id: "t2", status: "completed", summary: "Done")
        ))
        await waitUntil {
            model.tasks.map(\.id) == ["t2"]
        }
        #expect(model.tasks.map(\.id) == ["t2"])
        #expect(model.tasks.first?.status == .completed)

        watchTask.cancel()
        await watchTask.value
        #expect(recorder.wasCancelled)
    }

    @Test func createValidatesTrimsReloadsAndReportsErrors() async {
        let service = FakeTapsService()
        let model = makeModel(service: service)

        let blankTitle = await model.create(title: "   ", prompt: "Do it")
        #expect(blankTitle == nil)
        #expect(model.actionProblem == "Give the task a title.")
        #expect(service.taskCreateCalls.isEmpty)

        let blankPrompt = await model.create(title: "Title", prompt: " \n ")
        #expect(blankPrompt == nil)
        #expect(model.actionProblem == "Say what the task should do.")
        #expect(service.taskCreateCalls.isEmpty)

        let created = fixtureTaskRecord(
            id: "t1",
            title: "Title",
            status: .queued,
            prompt: "Do it"
        )
        service.setCreateTaskResult(created)
        service.setTasks([created.item])
        let record = await model.create(title: "  Title  ", prompt: "  Do it  ", chatId: "c1")
        #expect(record == created)
        #expect(model.actionProblem == nil)
        #expect(!model.isWorking)
        #expect(model.tasks == [created.item])
        #expect(service.taskCreateCalls == [
            TaskCreateCall(botId: "b1", title: "Title", prompt: "Do it", chatId: "c1"),
        ])
        #expect(service.taskListCalls.count == 1)

        service.setCreateTaskError(.server(status: 404, code: "not_found", message: "Unknown bot."))
        let missingBot = await model.create(title: "Another", prompt: "Do it")
        #expect(missingBot == nil)
        #expect(model.actionProblem == "Unknown bot.")
        #expect(!model.isWorking)

        service.setCreateTaskError(.server(status: 404, code: "not_found", message: "  "))
        let blankNotFound = await model.create(title: "Another", prompt: "Do it")
        #expect(blankNotFound == nil)
        #expect(model.actionProblem == "The server had a problem. Try again in a moment.")

        service.setCreateTaskError(.unreachable(.notConnectedToInternet))
        let offline = await model.create(title: "Another", prompt: "Do it")
        #expect(offline == nil)
        #expect(model.actionProblem == "You're offline. Taps will be here when you're back.")

        model.clearActionProblem()
        #expect(model.actionProblem == nil)
    }

    @Test func cancellingCreateSetsNoProblem() async {
        let service = FakeTapsService()
        let gate = AsyncGate()
        service.setCreateTaskGate(gate)
        let model = makeModel(service: service)
        let task = Task {
            await model.create(title: "Title", prompt: "Prompt")
        }
        await waitUntil {
            service.taskCreateCalls.count == 1 && model.isWorking
        }
        task.cancel()
        gate.open()
        let result = await task.value
        #expect(result == nil)
        #expect(model.actionProblem == nil)
        #expect(!model.isWorking)
    }

    @Test func cancelSuccessConflictReloadsAndNotFoundRemoves() async {
        let service = FakeTapsService()
        let queued = fixtureTask(id: "t1", status: .queued, created: 1700000010, updated: 1700000010)
        let running = fixtureTask(id: "t2", status: .running, created: 1700000020, updated: 1700000020)
        service.setTasks([queued, running])
        let model = makeModel(service: service)
        await model.load()

        let canceled = fixtureTaskRecord(
            id: "t1",
            status: .canceled,
            created: 1700000010,
            updated: 1700000015,
            completed: 1700000015
        )
        service.setCancelTaskResult(canceled)
        service.setTasks([running, canceled.item])
        let success = await model.cancel(id: "t1")
        #expect(success)
        #expect(!model.isWorking)
        #expect(model.actionProblem == nil)
        #expect(model.tasks == [running, canceled.item])
        #expect(service.cancelTaskCalls == ["t1"])
        #expect(service.taskListCalls.count == 2)

        let finished = fixtureTask(
            id: "t2",
            status: .completed,
            created: 1700000020,
            updated: 1700000030,
            completed: 1700000030
        )
        service.setTasks([finished, canceled.item])
        service.setCancelTaskError(.server(
            status: 409,
            code: "task_finished",
            message: "The task has already finished."
        ))
        let callsBeforeConflict = service.taskListCalls.count
        let conflict = await model.cancel(id: "t2")
        #expect(!conflict)
        #expect(model.actionProblem == "The task has already finished.")
        #expect(!model.isWorking)
        #expect(service.taskListCalls.count == callsBeforeConflict + 1)
        #expect(model.tasks == [finished, canceled.item])

        service.setTasks([canceled.item])
        service.setCancelTaskError(.server(status: 404, code: "not_found", message: "Not found."))
        let missing = await model.cancel(id: "t2")
        #expect(!missing)
        #expect(model.actionProblem == "That task no longer exists.")
        #expect(model.tasks == [canceled.item])
    }

    @Test func staleEventsDoNotUndoFinishedOrNewerTasks() async {
        let service = FakeTapsService()
        let finished = fixtureTask(
            id: "t1",
            status: .completed,
            summary: "Done",
            created: 1700000010,
            updated: 1700000020,
            completed: 1700000020
        )
        let running = fixtureTask(
            id: "t2",
            title: "Current",
            status: .running,
            created: 1700000011,
            updated: 1700000020
        )
        service.setTasks([finished, running])
        let model = makeModel(service: service)
        await model.load()
        let recorder = CancelRecorder()
        let (response, continuation) = makeTestStream(cancelRecorder: recorder)
        service.enqueueAllTaskStream(.stream(response))
        let watchTask = Task {
            await model.watch()
        }
        await waitUntil {
            service.taskListCalls.count == 2
        }
        continuation.yield(taskUpdatedSSE(id: 1, taskJSON: fixtureTaskJSON(
            id: "t1",
            status: "running",
            createdAt: "2023-11-14T22:13:30Z",
            updatedAt: "2023-11-14T22:13:50Z"
        )))
        continuation.yield(taskUpdatedSSE(id: 2, taskJSON: fixtureTaskJSON(
            id: "t2",
            title: "Stale",
            status: "running",
            createdAt: "2023-11-14T22:13:31Z",
            updatedAt: "2023-11-14T22:13:39Z"
        )))
        continuation.yield(taskCreatedSSE(id: 3, taskJSON: fixtureTaskJSON(
            id: "t3",
            status: "queued",
            createdAt: "2023-11-14T22:13:45Z",
            updatedAt: "2023-11-14T22:13:45Z"
        )))
        await waitUntil {
            model.tasks.contains { $0.id == "t3" }
        }
        #expect(model.tasks.first(where: { $0.id == "t1" })?.status == .completed)
        #expect(model.tasks.first(where: { $0.id == "t1" })?.summary == "Done")
        #expect(model.tasks.first(where: { $0.id == "t2" })?.title == "Current")
        #expect(model.tasks.first(where: { $0.id == "t2" })?.updatedAt == testDate(1700000020))

        watchTask.cancel()
        await watchTask.value
        #expect(recorder.wasCancelled)
    }

    @Test func watchOpensStreamBeforeListingAndAppliesEvents() async {
        let service = FakeTapsService()
        service.setTasks([])
        let recorder = CancelRecorder()
        let (response, continuation) = makeTestStream(cancelRecorder: recorder)
        service.enqueueAllTaskStream(.stream(response))
        let model = makeModel(service: service)
        let watchTask = Task {
            await model.watch()
        }
        await waitUntil {
            service.taskListCalls.count == 1 && model.hasLoaded
        }
        #expect(Array(service.taskCalls.prefix(2)) == [
            .streamAll(botId: "b1"),
            .list(botId: "b1", status: nil, limit: 200),
        ])

        continuation.yield(taskCreatedSSE(
            id: 1,
            taskJSON: fixtureTaskJSON(id: "t1", status: "queued")
        ))
        await waitUntil {
            model.tasks.map(\.id) == ["t1"]
        }
        #expect(model.workItems.first?.state == .waiting)
        #expect(model.workItems.first?.note == "Queued")

        continuation.yield(taskUpdatedSSE(id: 2, taskJSON: fixtureTaskJSON(
            id: "t1",
            status: "running",
            updatedAt: "2023-11-14T22:13:21Z",
            startedAt: "2023-11-14T22:13:21Z"
        )))
        await waitUntil {
            model.tasks.first?.status == .running
        }
        #expect(model.workItems.first?.state == .working)

        continuation.yield(taskCompletedSSE(id: 3, taskJSON: fixtureTaskJSON(
            id: "t1",
            status: "completed",
            summary: "Finished the work",
            updatedAt: "2023-11-14T22:13:22Z",
            startedAt: "2023-11-14T22:13:21Z",
            completedAt: "2023-11-14T22:13:22Z"
        )))
        await waitUntil {
            model.tasks.first?.status == .completed
        }
        #expect(model.workItems.first?.state == .done)
        #expect(model.workItems.first?.detail == "Finished the work")

        watchTask.cancel()
        await watchTask.value
        #expect(recorder.wasCancelled)
    }

    @Test func watchReconnectsWithBackoffRefetchesAndResetsDelayAfterEvents() async {
        let service = FakeTapsService()
        service.setTasks([])
        let control = PauseControl()
        service.enqueueAllTaskStream(.failure(.unreachable(.cannotConnectToHost)))
        service.enqueueAllTaskStream(.failure(.unreachable(.cannotConnectToHost)))
        service.enqueueAllTaskStream(.failure(.unreachable(.cannotConnectToHost)))
        let recorder = CancelRecorder()
        let (response, continuation) = makeTestStream(cancelRecorder: recorder)
        service.enqueueAllTaskStream(.stream(response))
        let model = TasksModel(
            botId: "b1",
            service: service,
            pause: { duration in
                try await control.pause(duration)
            }
        )

        let watchTask = Task {
            await model.watch()
        }
        await waitUntil {
            control.durations.count == 1
        }
        #expect(control.durations == [.seconds(1)])
        #expect(service.taskListCalls.count == 1)
        control.releaseOne()

        await waitUntil {
            control.durations.count == 2
        }
        #expect(control.durations == [.seconds(1), .seconds(2)])
        #expect(service.taskListCalls.count == 2)
        control.releaseOne()

        await waitUntil {
            control.durations.count == 3
        }
        #expect(control.durations == [.seconds(1), .seconds(2), .seconds(4)])
        #expect(service.taskListCalls.count == 3)
        control.releaseOne()

        await waitUntil {
            service.taskListCalls.count == 4 && service.allTaskStreamCalls.count == 4
        }
        #expect(service.taskListCalls.count == 4)
        continuation.yield(taskCreatedSSE(id: 1, taskJSON: fixtureTaskJSON(
            id: "t1",
            status: "running",
            updatedAt: "2023-11-14T22:13:21Z",
            startedAt: "2023-11-14T22:13:21Z"
        )))
        await waitUntil {
            model.tasks.map(\.id) == ["t1"]
        }
        continuation.finish()
        await waitUntil {
            control.durations.count == 4
        }
        #expect(control.durations == [.seconds(1), .seconds(2), .seconds(4), .seconds(1)])

        watchTask.cancel()
        await watchTask.value
        #expect(recorder.wasCancelled)
    }

    @Test func watchDetailLoadsAppendsProgressOnceAndFinishesWithResult() async {
        let service = FakeTapsService()
        let initialTask = fixtureTask(
            id: "t1",
            status: .running,
            summary: "Working",
            created: 1700000010,
            updated: 1700000020,
            started: 1700000020
        )
        let initialDetail = TaskDetail(
            task: TaskRecord(item: initialTask, prompt: "Do it", result: nil),
            events: [
                fixtureTaskEvent(id: 1, taskId: "t1", kind: .started, created: 1700000020),
            ]
        )
        let finalTask = fixtureTask(
            id: "t1",
            status: .completed,
            summary: "Done",
            created: 1700000010,
            updated: 1700000030,
            started: 1700000020,
            completed: 1700000030
        )
        let finalDetail = TaskDetail(
            task: TaskRecord(item: finalTask, prompt: "Do it", result: "All done"),
            events: [
                fixtureTaskEvent(id: 1, taskId: "t1", kind: .started, created: 1700000020),
                fixtureTaskEvent(id: 3, taskId: "t1", kind: .progress, message: "Three"),
                fixtureTaskEvent(id: 4, taskId: "t1", kind: .progress, message: "Four"),
                fixtureTaskEvent(id: 5, taskId: "t1", kind: .progress, message: "Five"),
                fixtureTaskEvent(id: 6, taskId: "t1", kind: .completed, created: 1700000030),
            ]
        )
        let script = TaskDetailScript(details: [initialDetail, finalDetail])
        service.setTaskDetailHandler(script.handler())
        let recorder = CancelRecorder()
        let (response, continuation) = makeTestStream(cancelRecorder: recorder)
        service.enqueueTaskStream(.stream(response))
        let model = makeModel(service: service)

        let detailTask = Task {
            await model.watchDetail(id: "t1")
        }
        await waitUntil {
            model.detail?.task.id == "t1" && model.tasks.map(\.id) == ["t1"]
        }
        #expect(model.detail?.task.prompt == "Do it")
        #expect(model.detail?.task.result == nil)
        #expect(model.detailProblem == nil)
        #expect(Array(service.taskCalls.prefix(2)) == [
            .streamTask(id: "t1"),
            .get(id: "t1"),
        ])

        continuation.yield(taskProgressSSE(id: 10, eventId: 5, message: "Five"))
        await waitUntil {
            model.detail?.events.map(\.id) == [1, 5]
        }
        continuation.yield(taskProgressSSE(id: 11, eventId: 3, message: "Three"))
        await waitUntil {
            model.detail?.events.map(\.id) == [1, 3, 5]
        }
        continuation.yield(taskProgressSSE(id: 12, eventId: 3, message: "Three"))
        continuation.yield(taskProgressSSE(id: 13, eventId: 4, message: "Four"))
        await waitUntil {
            model.detail?.events.map(\.id) == [1, 3, 4, 5]
        }
        #expect(model.detail?.events.map(\.id) == [1, 3, 4, 5])

        continuation.yield(taskCompletedSSE(id: 14, taskJSON: fixtureTaskJSON(
            id: "t1",
            status: "completed",
            summary: "Done",
            createdAt: "2023-11-14T22:13:30Z",
            updatedAt: "2023-11-14T22:13:50Z",
            startedAt: "2023-11-14T22:13:40Z",
            completedAt: "2023-11-14T22:13:50Z"
        )))
        await detailTask.value
        #expect(model.detail?.task.result == "All done")
        #expect(model.detail?.task.item.status == .completed)
        #expect(model.detail?.events.map(\.id) == [1, 3, 4, 5, 6])
        #expect(model.workItem(id: "t1")?.steps.map(\.title) == [
            "Started",
            "Three",
            "Four",
            "Five",
            "Completed",
        ])
        #expect(model.tasks == [finalTask])
        #expect(recorder.wasCancelled)
        #expect(service.cancelTaskCalls.isEmpty)
    }

    @Test func watchDetailFetchesStartedRecordEvenWhenTheListSawItFirst() async {
        let service = FakeTapsService()
        let queued = fixtureTask(id: "t1", status: .queued)
        let running = fixtureTask(id: "t1", status: .running, updated: 1700000001, started: 1700000001)
        let created = fixtureTaskEvent(id: 1, kind: .created)
        let started = fixtureTaskEvent(id: 2, kind: .started, created: 1700000001)
        service.setTasks([queued])
        service.setTaskDetailHandler(TaskDetailScript(details: [
            TaskDetail(task: TaskRecord(item: queued, prompt: "Do it"), events: [created]),
            TaskDetail(task: TaskRecord(item: running, prompt: "Do it"), events: [created, started]),
        ]).handler())
        let (listResponse, listContinuation) = makeTestStream(cancelRecorder: CancelRecorder())
        service.enqueueAllTaskStream(.stream(listResponse))
        let (detailResponse, detailContinuation) = makeTestStream(cancelRecorder: CancelRecorder())
        service.enqueueTaskStream(.stream(detailResponse))
        let model = makeModel(service: service)
        let listTask = Task {
            await model.watch()
        }
        let detailTask = Task {
            await model.watchDetail(id: "t1")
        }
        await waitUntil {
            model.hasLoaded && model.detail != nil
        }

        let update = taskUpdatedSSE(id: 1, taskJSON: fixtureTaskJSON(
            id: "t1",
            status: "running",
            updatedAt: "2023-11-14T22:13:21Z",
            startedAt: "2023-11-14T22:13:21Z"
        ))
        listContinuation.yield(update)
        await waitUntil {
            model.detail?.task.item.status == .running
        }
        #expect(service.taskGetCalls.count == 1)
        detailContinuation.yield(update)
        await waitUntil {
            model.detail?.events.count == 2
        }
        #expect(model.workItem(id: "t1")?.steps.map(\.title) == ["Created", "Started"])
        #expect(service.taskGetCalls.count == 2)

        listTask.cancel()
        detailTask.cancel()
        await listTask.value
        await detailTask.value
    }

    @Test func watchDetailReturnsAtOnceForFinishedTask() async {
        let service = FakeTapsService()
        let finishedTask = fixtureTask(
            id: "t1",
            status: .completed,
            summary: "Done",
            created: 1700000010,
            updated: 1700000020,
            started: 1700000020,
            completed: 1700000020
        )
        let detail = TaskDetail(
            task: TaskRecord(item: finishedTask, prompt: "Do it", result: "All done"),
            events: [
                fixtureTaskEvent(id: 1, taskId: "t1", kind: .completed),
            ]
        )
        service.setTaskDetail(detail)
        let recorder = CancelRecorder()
        let (response, _) = makeTestStream(cancelRecorder: recorder)
        service.enqueueTaskStream(.stream(response))
        let model = makeModel(service: service)

        await model.watchDetail(id: "t1")
        #expect(model.detail == detail)
        #expect(model.tasks == [finishedTask])
        #expect(model.detailProblem == nil)
        #expect(recorder.wasCancelled)
        #expect(service.cancelTaskCalls.isEmpty)
    }

    @Test func watchDetailNotFoundRemovesTaskAndSetsProblem() async {
        let service = FakeTapsService()
        let t1 = fixtureTask(id: "t1", created: 1700000010)
        let t2 = fixtureTask(id: "t2", created: 1700000020)
        service.setTasks([t2, t1])
        let model = makeModel(service: service)
        await model.load()
        service.enqueueTaskStream(.failure(.server(
            status: 404,
            code: "not_found",
            message: "Not found."
        )))
        await model.watchDetail(id: "t1")
        #expect(model.detailProblem == "That task no longer exists.")
        #expect(model.detail == nil)
        #expect(model.tasks == [t2])
        #expect(service.taskGetCalls.isEmpty)

        let otherService = FakeTapsService()
        otherService.setTasks([t2, t1])
        let otherModel = makeModel(service: otherService)
        await otherModel.load()
        let recorder = CancelRecorder()
        let (response, _) = makeTestStream(cancelRecorder: recorder)
        otherService.enqueueTaskStream(.stream(response))
        otherService.setTaskDetailError(.server(status: 404, code: "not_found", message: "Not found."))
        await otherModel.watchDetail(id: "t1")
        #expect(otherModel.detailProblem == "That task no longer exists.")
        #expect(otherModel.detail == nil)
        #expect(otherModel.tasks == [t2])
        #expect(recorder.wasCancelled)
        #expect(otherService.cancelTaskCalls.isEmpty)
    }

    @Test func watchDetailReconnectsAfterDropAndKeepsEvents() async {
        let service = FakeTapsService()
        let initialTask = fixtureTask(
            id: "t1",
            status: .running,
            created: 1700000010,
            updated: 1700000020,
            started: 1700000020
        )
        let initialDetail = TaskDetail(
            task: TaskRecord(item: initialTask, prompt: "Do it"),
            events: [
                fixtureTaskEvent(id: 1, taskId: "t1", kind: .started, created: 1700000020),
            ]
        )
        let secondTask = fixtureTask(
            id: "t1",
            status: .running,
            summary: "Reconnected",
            created: 1700000010,
            updated: 1700000021,
            started: 1700000020
        )
        let secondDetail = TaskDetail(
            task: TaskRecord(item: secondTask, prompt: "Do it"),
            events: [
                fixtureTaskEvent(id: 1, taskId: "t1", kind: .started, created: 1700000020),
            ]
        )
        service.setTaskDetailHandler(TaskDetailScript(details: [initialDetail, secondDetail]).handler())
        let firstResponse = makeStreamingResponse(
            url: testURL(),
            chunks: [taskProgressSSE(id: 2, eventId: 2, message: "Working")]
        )
        service.enqueueTaskStream(.stream(firstResponse))
        let control = PauseControl()
        let recorder = CancelRecorder()
        let (secondResponse, continuation) = makeTestStream(cancelRecorder: recorder)
        service.enqueueTaskStream(.stream(secondResponse))
        let model = TasksModel(
            botId: "b1",
            service: service,
            pause: { duration in
                try await control.pause(duration)
            }
        )

        let detailTask = Task {
            await model.watchDetail(id: "t1")
        }
        await waitUntil {
            control.durations == [.seconds(1)]
        }
        #expect(model.detail?.events.map(\.id) == [1, 2])
        control.releaseOne()
        await waitUntil {
            service.taskStreamCalls.count == 2
                && service.taskGetCalls.count == 2
                && model.detail?.task.item.summary == "Reconnected"
        }
        #expect(model.detail?.events.map(\.id) == [1, 2])
        #expect(service.taskGetCalls == ["t1", "t1"])

        detailTask.cancel()
        await detailTask.value
        continuation.finish()
        #expect(recorder.wasCancelled)
        #expect(service.cancelTaskCalls.isEmpty)
    }

    @Test func cancellingWatchDetailClosesConnectionWithoutCancellingTask() async {
        let service = FakeTapsService()
        let task = fixtureTask(id: "t1", status: .running)
        service.setTaskDetail(TaskDetail(
            task: TaskRecord(item: task, prompt: "Do it"),
            events: []
        ))
        let recorder = CancelRecorder()
        let (response, _) = makeTestStream(cancelRecorder: recorder)
        service.enqueueTaskStream(.stream(response))
        let model = makeModel(service: service)

        let watchTask = Task {
            await model.watchDetail(id: "t1")
        }
        await waitUntil {
            model.detail?.task.id == "t1"
        }
        watchTask.cancel()
        await watchTask.value
        #expect(recorder.wasCancelled)
        #expect(service.cancelTaskCalls.isEmpty)
        #expect(!service.taskCalls.contains(.cancel(id: "t1")))
    }

    @Test func cancelledOlderWatchDoesNotOverwriteNewerDetail() async {
        let service = FakeTapsService()
        let t1 = fixtureTask(id: "t1", status: .running, created: 1700000010)
        let t1Final = fixtureTask(
            id: "t1",
            status: .completed,
            created: 1700000010,
            updated: 1700000030,
            completed: 1700000030
        )
        let t2 = fixtureTask(id: "t2", status: .running, created: 1700000020)
        let detailT1 = TaskDetail(task: TaskRecord(item: t1, prompt: "One"), events: [])
        let finalT1 = TaskDetail(
            task: TaskRecord(item: t1Final, prompt: "One", result: "Result one"),
            events: []
        )
        let detailT2 = TaskDetail(task: TaskRecord(item: t2, prompt: "Two"), events: [])
        let gate = AsyncGate()
        let getCalls = Mutex(0)
        service.setTaskDetailHandler { _ in
            let number = getCalls.withLock { state -> Int in
                state += 1
                return state
            }
            if number == 1 {
                return detailT1
            }
            if number == 2 {
                await gate.wait()
                return finalT1
            }
            return detailT2
        }
        let recorderOne = CancelRecorder()
        let (responseOne, continuationOne) = makeTestStream(cancelRecorder: recorderOne)
        service.enqueueTaskStream(.stream(responseOne))
        let recorderTwo = CancelRecorder()
        let (responseTwo, continuationTwo) = makeTestStream(cancelRecorder: recorderTwo)
        service.enqueueTaskStream(.stream(responseTwo))
        let model = makeModel(service: service)

        let oldTask = Task {
            await model.watchDetail(id: "t1")
        }
        await waitUntil {
            model.detail?.task.id == "t1"
        }
        continuationOne.yield(taskCompletedSSE(id: 1, taskJSON: fixtureTaskJSON(
            id: "t1",
            status: "completed",
            summary: nil,
            createdAt: "2023-11-14T22:13:30Z",
            updatedAt: "2023-11-14T22:13:50Z",
            completedAt: "2023-11-14T22:13:50Z"
        )))
        await waitUntil {
            service.taskGetCalls.count == 2 && getCalls.withLock { $0 } == 2
        }

        let newTask = Task {
            await model.watchDetail(id: "t2")
        }
        await waitUntil {
            model.detail?.task.id == "t2"
        }
        #expect(model.detail?.task.prompt == "Two")

        oldTask.cancel()
        gate.open()
        await oldTask.value
        #expect(model.detail?.task.id == "t2")
        #expect(model.detail?.task.prompt == "Two")

        newTask.cancel()
        await newTask.value
        continuationTwo.finish()
        #expect(recorderOne.wasCancelled)
        #expect(recorderTwo.wasCancelled)
        #expect(service.cancelTaskCalls.isEmpty)
    }

    @Test func taskLookupFallsBackToDetail() async {
        let service = FakeTapsService()
        let listed = fixtureTask(id: "t1", status: .running, created: 10)
        service.setTasks([listed])
        let model = makeModel(service: service)
        await model.load()
        #expect(model.task(id: "t1") == listed)
        #expect(model.task(id: "missing") == nil)

        let detailed = fixtureTask(id: "t2", status: .completed, created: 20, completed: 25)
        service.setTaskDetail(TaskDetail(
            task: TaskRecord(item: detailed, prompt: "Do it", result: "Done"),
            events: []
        ))
        let recorder = CancelRecorder()
        let (response, _) = makeTestStream(cancelRecorder: recorder)
        service.enqueueTaskStream(.stream(response))
        await model.watchDetail(id: "t2")
        #expect(model.task(id: "t2") == detailed)
        #expect(model.tasks.contains { $0.id == "t2" })
    }

    @Test func deleteRemovesOnSuccessAndReportsFailures() async {
        let service = FakeTapsService()
        let routineTask = fixtureTask(
            id: "t1",
            status: .completed,
            created: 10,
            updated: 20,
            completed: 20,
            routineId: "r1"
        )
        let running = fixtureTask(id: "t2", status: .running, created: 30)
        service.setTasks([running, routineTask])
        let model = makeModel(service: service)
        await model.load()
        let changed = Mutex<[String]>([])
        model.onRoutineTaskChanged = { routineId in
            changed.withLock { $0.append(routineId) }
        }

        let deleted = await model.delete(id: "t1")
        #expect(deleted)
        #expect(model.tasks == [running])
        #expect(service.deleteTaskCalls == ["t1"])
        #expect(changed.withLock { $0 } == ["r1"])
        #expect(model.actionProblem == nil)

        service.setDeleteTaskError(.unreachable(.cannotConnectToHost))
        let failed = await model.delete(id: "t2")
        #expect(!failed)
        #expect(model.tasks == [running])
        let connection = ConnectionProblem(.unreachable(.cannotConnectToHost))
        #expect(model.actionProblem == "\(connection.title). \(connection.advice)")

        service.setDeleteTaskError(.server(status: 404, code: "not_found", message: "Not found."))
        let missing = await model.delete(id: "t2")
        #expect(!missing)
        #expect(model.tasks.isEmpty)
        #expect(model.actionProblem == "That task no longer exists.")
    }

    @Test func clearFinishedDeletesOnlyFinishedTasksAndKeepsRunningOnError() async {
        let service = FakeTapsService()
        let running = fixtureTask(id: "t1", status: .running, created: 10)
        let done = fixtureTask(id: "t2", status: .completed, created: 20, completed: 30)
        let failed = fixtureTask(id: "t3", status: .failed, created: 40, completed: 50)
        service.setTasks([running, done, failed])
        let model = makeModel(service: service)
        await model.load()

        let cleared = await model.clearFinished()
        #expect(cleared)
        #expect(model.tasks.map(\.id) == ["t1"])
        #expect(Set(service.deleteTaskCalls) == Set(["t2", "t3"]))
        #expect(model.actionProblem == nil)

        let secondDone = fixtureTask(id: "t4", status: .canceled, created: 60, completed: 70)
        service.setTasks([running, secondDone])
        await model.load()
        service.setDeleteTaskError(.unreachable(.cannotConnectToHost))
        let failedClear = await model.clearFinished()
        #expect(!failedClear)
        #expect(model.tasks.contains { $0.id == "t4" })
        #expect(model.actionProblem != nil)

        service.setDeleteTaskError(nil)
        let empty = await model.clearFinished()
        #expect(empty)
        let noFinished = makeModel(service: service)
        let emptyAgain = await noFinished.clearFinished()
        #expect(emptyAgain)
    }

    @Test func watchHandlesDeletedTaskEventsAndReportsRoutineChanges() async {
        let service = FakeTapsService()
        let routineTask = fixtureTask(id: "t1", status: .completed, routineId: "r1")
        let other = fixtureTask(id: "t2", status: .running, created: 1700000010)
        service.setTasks([routineTask, other])
        let recorder = CancelRecorder()
        let (response, continuation) = makeTestStream(cancelRecorder: recorder)
        service.enqueueAllTaskStream(.stream(response))
        let model = makeModel(service: service)
        let changed = Mutex<[String]>([])
        model.onRoutineTaskChanged = { routineId in
            changed.withLock { $0.append(routineId) }
        }
        let watchTask = Task {
            await model.watch()
        }
        await waitUntil {
            service.taskListCalls.count == 1 && model.hasLoaded
        }
        continuation.yield(taskDeletedSSE(id: 1, taskId: "t1", botId: "b1"))
        await waitUntil {
            model.tasks.map(\.id) == ["t2"]
        }
        #expect(model.task(id: "t1") == nil)
        #expect(changed.withLock { $0 } == ["r1"])

        watchTask.cancel()
        await watchTask.value
        #expect(recorder.wasCancelled)
    }

    @Test func watchDetailClearsTaskOnDeletedEvent() async {
        let service = FakeTapsService()
        let running = fixtureTask(id: "t1", status: .running)
        service.setTasks([running])
        service.setTaskDetail(TaskDetail(
            task: TaskRecord(item: running, prompt: "Do it"),
            events: []
        ))
        let recorder = CancelRecorder()
        let (response, continuation) = makeTestStream(cancelRecorder: recorder)
        service.enqueueTaskStream(.stream(response))
        let model = makeModel(service: service)
        await model.load()
        let detailTask = Task {
            await model.watchDetail(id: "t1")
        }
        await waitUntil {
            model.detail?.task.id == "t1"
        }
        continuation.yield(taskDeletedSSE(id: 1, taskId: "t1", botId: "b1"))
        await detailTask.value
        #expect(model.detail == nil)
        #expect(model.tasks.isEmpty)
        #expect(recorder.wasCancelled)
    }
}
