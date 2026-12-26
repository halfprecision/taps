import Foundation
import Testing
@testable import TapsCore

struct TaskEventStreamTests {
    private let queuedJSON = fixtureTaskJSON(
        id: "t1",
        status: "queued",
        createdAt: "2023-11-14T22:13:20Z",
        updatedAt: "2023-11-14T22:13:20Z"
    )
    private let runningJSON = fixtureTaskJSON(
        id: "t1",
        status: "running",
        createdAt: "2023-11-14T22:13:20Z",
        updatedAt: "2023-11-14T22:13:21Z",
        startedAt: "2023-11-14T22:13:21Z"
    )
    private let completedJSON = fixtureTaskJSON(
        id: "t1",
        status: "completed",
        summary: "Done",
        createdAt: "2023-11-14T22:13:20Z",
        updatedAt: "2023-11-14T22:13:22Z",
        startedAt: "2023-11-14T22:13:21Z",
        completedAt: "2023-11-14T22:13:22Z"
    )
    private let failedJSON = fixtureTaskJSON(
        id: "t2",
        status: "failed",
        error: TaskFailure(code: "provider_error", message: "Boom"),
        createdAt: "2023-11-14T22:13:30Z",
        updatedAt: "2023-11-14T22:13:31Z",
        completedAt: "2023-11-14T22:13:31Z"
    )
    private let canceledJSON = fixtureTaskJSON(
        id: "t3",
        status: "canceled",
        createdAt: "2023-11-14T22:13:40Z",
        updatedAt: "2023-11-14T22:13:41Z",
        completedAt: "2023-11-14T22:13:41Z"
    )

    @Test func decodesEveryTaskEventAndSkipsUnknownsAndComments() async throws {
        let created = fixtureTask(id: "t1", status: .queued)
        let running = fixtureTask(
            id: "t1",
            status: .running,
            updated: 1700000001,
            started: 1700000001
        )
        let completed = fixtureTask(
            id: "t1",
            status: .completed,
            summary: "Done",
            updated: 1700000002,
            started: 1700000001,
            completed: 1700000002
        )
        let failed = fixtureTask(
            id: "t2",
            status: .failed,
            error: TaskFailure(code: "provider_error", message: "Boom"),
            created: 1700000010,
            updated: 1700000011,
            completed: 1700000011
        )
        let canceled = fixtureTask(
            id: "t3",
            status: .canceled,
            created: 1700000020,
            updated: 1700000021,
            completed: 1700000021
        )
        let progress = fixtureTaskEvent(
            id: 10,
            taskId: "t1",
            kind: .progress,
            message: "Working"
        )
        let unknown = taskSSE(id: 99, type: "task.future", fields: "\"value\":1")
        let chunks = [
            taskCreatedSSE(id: 1, taskJSON: queuedJSON),
            taskUpdatedSSE(id: 2, taskJSON: runningJSON),
            taskProgressSSE(
                id: 3,
                taskId: "t1",
                botId: "b1",
                chatId: "c1",
                eventId: 10,
                message: "Working"
            ),
            taskCompletedSSE(id: 4, taskJSON: completedJSON),
            taskFailedSSE(id: 5, taskJSON: failedJSON),
            taskCanceledSSE(id: 6, taskJSON: canceledJSON),
        ]
        let ping = Data(": ping\n\n".utf8)
        var payload = Data(": connected\n\n".utf8)
        for part in [chunks[0], ping, chunks[1], unknown, ping, chunks[2], chunks[3], chunks[4], chunks[5]] {
            payload.append(part)
        }
        let recorder = CancelRecorder()
        let (response, continuation) = makeTestStream(cancelRecorder: recorder)
        let stream = TaskEventStream(response, endsAtFinalEvent: false)
        continuation.yield(payload)
        var iterator = stream.makeAsyncIterator()

        let first = try await iterator.next()
        #expect(first == .created(created))
        let second = try await iterator.next()
        #expect(second == .updated(running))
        let third = try await iterator.next()
        #expect(third == .progress(taskId: "t1", botId: "b1", chatId: "c1", event: progress))
        let fourth = try await iterator.next()
        #expect(fourth == .completed(completed))
        let fifth = try await iterator.next()
        #expect(fifth == .failed(failed))
        let sixth = try await iterator.next()
        #expect(sixth == .canceled(canceled))
        #expect(TaskStreamEvent.completed(completed).isTerminal)
        #expect(TaskStreamEvent.failed(failed).isTerminal)
        #expect(TaskStreamEvent.canceled(canceled).isTerminal)
        #expect(!TaskStreamEvent.created(created).isTerminal)
        #expect(!TaskStreamEvent.updated(running).isTerminal)
        #expect(!TaskStreamEvent.progress(
            taskId: "t1",
            botId: "b1",
            chatId: nil,
            event: progress
        ).isTerminal)
        #expect(TaskStreamEvent.completed(completed).task == completed)
        #expect(TaskStreamEvent.progress(
            taskId: "t1",
            botId: "b1",
            chatId: nil,
            event: progress
        ).task == nil)
        stream.stop()
        continuation.finish()
        #expect(recorder.wasCancelled)
    }

    @Test func perTaskStreamReturnsNilAfterItsFinalEventAndClosesConnection() async throws {
        let recorder = CancelRecorder()
        let response = makeStreamingResponse(
            url: testURL(),
            chunks: [
                taskCompletedSSE(id: 1, taskJSON: completedJSON),
                taskCreatedSSE(id: 2, taskJSON: queuedJSON),
            ],
            cancel: { recorder.cancel() }
        )
        let stream = TaskEventStream(response, endsAtFinalEvent: true)
        var iterator = stream.makeAsyncIterator()
        let first = try await iterator.next()
        #expect(first == .completed(fixtureTask(
            id: "t1",
            status: .completed,
            summary: "Done",
            updated: 1700000002,
            started: 1700000001,
            completed: 1700000002
        )))
        let second = try await iterator.next()
        #expect(second == nil)
        let third = try await iterator.next()
        #expect(third == nil)
        #expect(recorder.wasCancelled)
    }

    @Test func allTasksStreamGoesOnAfterAFinalEvent() async throws {
        let recorder = CancelRecorder()
        let (response, continuation) = makeTestStream(cancelRecorder: recorder)
        let stream = TaskEventStream(response, endsAtFinalEvent: false)
        continuation.yield(taskCompletedSSE(id: 1, taskJSON: completedJSON))
        continuation.yield(taskCreatedSSE(id: 2, taskJSON: queuedJSON))
        var iterator = stream.makeAsyncIterator()
        let first = try await iterator.next()
        #expect(first == .completed(fixtureTask(
            id: "t1",
            status: .completed,
            summary: "Done",
            updated: 1700000002,
            started: 1700000001,
            completed: 1700000002
        )))
        let second = try await iterator.next()
        #expect(second == .created(fixtureTask(id: "t1", status: .queued)))
        stream.stop()
        continuation.finish()
        #expect(recorder.wasCancelled)
    }

    @Test func endWithoutFinalEventIsConnectionDropped() async throws {
        let perTask = TaskEventStream(
            makeStreamingResponse(
                url: testURL(),
                chunks: [taskCreatedSSE(id: 1, taskJSON: queuedJSON)]
            ),
            endsAtFinalEvent: true
        )
        var perTaskIterator = perTask.makeAsyncIterator()
        let first = try await perTaskIterator.next()
        #expect(first == .created(fixtureTask(id: "t1", status: .queued)))
        do {
            _ = try await perTaskIterator.next()
            Issue.record("Expected connectionDropped")
        } catch let error as TapsClientError {
            #expect(error == .connectionDropped)
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
        let afterDrop = try await perTaskIterator.next()
        #expect(afterDrop == nil)

        let allTasks = TaskEventStream(
            makeStreamingResponse(
                url: testURL(),
                chunks: [taskCreatedSSE(id: 1, taskJSON: queuedJSON)]
            ),
            endsAtFinalEvent: false
        )
        var allIterator = allTasks.makeAsyncIterator()
        _ = try await allIterator.next()
        do {
            _ = try await allIterator.next()
            Issue.record("Expected connectionDropped")
        } catch let error as TapsClientError {
            #expect(error == .connectionDropped)
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
    }

    @Test func cancellingReaderClosesConnection() async {
        let recorder = CancelRecorder()
        let (response, continuation) = makeTestStream(cancelRecorder: recorder)
        let stream = TaskEventStream(response, endsAtFinalEvent: true)
        let task = Task<Bool, Never> {
            var iterator = stream.makeAsyncIterator()
            do {
                _ = try await iterator.next()
                return false
            } catch is CancellationError {
                do {
                    let after = try await iterator.next()
                    return after == nil && recorder.wasCancelled
                } catch {
                    return false
                }
            } catch {
                return false
            }
        }
        await Task.yield()
        task.cancel()
        let result = await task.value
        continuation.finish()
        #expect(result)
        #expect(recorder.wasCancelled)
    }

    @Test func stopCallsCancel() {
        let recorder = CancelRecorder()
        let stream = TaskEventStream(
            makeStreamingResponse(url: testURL(), cancel: { recorder.cancel() }),
            endsAtFinalEvent: false
        )
        stream.stop()
        #expect(recorder.wasCancelled)
    }
}
