import Foundation
import Testing
@testable import TapsCore

private func attachmentMessageJSON(
    id: String = "m1",
    turnId: String = "t1",
    seq: Int = 1,
    text: String = "",
    attachments: [AttachmentReference]
) -> String {
    var blocks: [String] = []
    if !text.isEmpty {
        blocks.append("{\"type\":\"text\",\"text\":\"\(jsonEscape(text))\"}")
    }
    for attachment in attachments {
        blocks.append(
            "{\"type\":\"image\",\"attachmentId\":\"\(attachment.attachmentId)\",\"mimeType\":\"\(attachment.mimeType)\",\"filename\":\"\(jsonEscape(attachment.filename))\",\"sizeBytes\":\(attachment.sizeBytes)}"
        )
    }
    let blockList = blocks.joined(separator: ",")
    return "{\"id\":\"\(id)\",\"chatId\":\"c1\",\"turnId\":\"\(turnId)\",\"seq\":\(seq),\"role\":\"user\",\"status\":\"complete\",\"blocks\":[\(blockList)],\"createdAt\":\"2023-11-14T22:13:20Z\",\"completedAt\":\"2023-11-14T22:13:20Z\",\"turn\":null}"
}

@MainActor
struct ChatModelTests {
    private func makeModel(
        service: FakeTapsService,
        chat: Chat? = fixtureChat(id: "c1", botId: "b1", title: "Side"),
        script: PageScript? = nil,
        sleep: @escaping @Sendable (Duration) async throws -> Void = { _ in }
    ) -> ChatModel {
        if let script {
            service.setMessagesHandler(script.handler())
        }
        return ChatModel(chat: chat, service: service, sleep: sleep)
    }

    @Test func loadNewestPageOnceAndDraftLoadsEmpty() async {
        let service = FakeTapsService()
        let page = fixturePage([
            fixtureUserMessage(text: "Hi", id: "m1", seq: 1),
            fixtureAssistantMessage(id: "m2", seq: 2, status: .complete, text: "Hello"),
        ], nextBefore: 42)
        let model = makeModel(service: service, script: PageScript(pages: [page]))
        await model.load()
        #expect(model.loadState == .loaded)
        #expect(model.transcript.messages.count == 2)
        #expect(model.transcript.nextBefore == 42)
        #expect(service.messageCalls == [MessageCall(chatId: "c1", limit: 50, before: nil)])

        await model.load()
        #expect(service.messageCalls.count == 1)

        let draft = makeModel(service: service, chat: nil)
        await draft.load()
        #expect(draft.loadState == .loaded)
        #expect(draft.transcript.messages.isEmpty)
        #expect(service.messageCalls.count == 1)
    }

    @Test func loadFailureCanBeRetried() async {
        let service = FakeTapsService()
        let page = fixturePage([fixtureUserMessage(text: "Hi")])
        let script = PageScript([
            .failure(.unreachable(.cannotConnectToHost)),
            .success(page),
        ])
        let model = makeModel(service: service, script: script)
        await model.load()
        #expect(model.loadState == .failed(.cannotReach))
        #expect(model.transcript.messages.isEmpty)
        await model.load()
        #expect(model.loadState == .loaded)
        #expect(model.transcript.messages.count == 1)
        #expect(service.messageCalls.count == 2)
    }

    @Test func loadOlderUsesNextBeforeAndKeepsOrder() async {
        let service = FakeTapsService()
        let newest = fixturePage([
            fixtureMessage(id: "m3", seq: 3, blocks: [.text("three")]),
            fixtureMessage(id: "m4", seq: 4, blocks: [.text("four")]),
        ], nextBefore: 3)
        let older = fixturePage([
            fixtureMessage(id: "m1", seq: 1, blocks: [.text("one")]),
            fixtureMessage(id: "m2", seq: 2, blocks: [.text("two")]),
        ], nextBefore: nil)
        let model = makeModel(service: service, script: PageScript(pages: [newest, older]))
        await model.load()
        await model.loadOlder()
        #expect(model.transcript.messages.map(\.seq) == [1, 2, 3, 4])
        #expect(model.transcript.nextBefore == nil)
        #expect(!model.isLoadingOlder)
        #expect(service.messageCalls == [
            MessageCall(chatId: "c1", limit: 50, before: nil),
            MessageCall(chatId: "c1", limit: 50, before: 3),
        ])
    }

    @Test func loadOlderFailureKeepsEverythingAndCanRetry() async {
        let service = FakeTapsService()
        let newest = fixturePage([
            fixtureMessage(id: "m3", seq: 3),
            fixtureMessage(id: "m4", seq: 4),
        ], nextBefore: 3)
        let older = fixturePage([
            fixtureMessage(id: "m1", seq: 1),
            fixtureMessage(id: "m2", seq: 2),
        ], nextBefore: nil)
        let script = PageScript([
            .success(newest),
            .failure(.unreachable(.cannotConnectToHost)),
            .success(older),
        ])
        let model = makeModel(service: service, script: script)
        await model.load()
        await model.loadOlder()
        #expect(model.transcript.messages.map(\.seq) == [3, 4])
        #expect(model.transcript.nextBefore == 3)
        #expect(!model.isLoadingOlder)
        await model.loadOlder()
        #expect(model.transcript.messages.map(\.seq) == [1, 2, 3, 4])
        #expect(model.transcript.nextBefore == nil)
        #expect(service.messageCalls.count == 3)
    }

    @Test func loadOlderIgnoresASecondCallWhileLoading() async {
        let service = FakeTapsService()
        let newest = fixturePage([
            fixtureMessage(id: "m3", seq: 3),
            fixtureMessage(id: "m4", seq: 4),
        ], nextBefore: 3)
        let older = fixturePage([
            fixtureMessage(id: "m1", seq: 1),
            fixtureMessage(id: "m2", seq: 2),
        ], nextBefore: nil)
        let model = makeModel(service: service, script: PageScript(pages: [newest, older]))
        await model.load()
        let gate = AsyncGate()
        service.setMessagesGate(gate)
        let task = Task {
            await model.loadOlder()
        }
        await waitUntil { service.messageCalls.count == 2 }
        #expect(model.isLoadingOlder)
        await model.loadOlder()
        #expect(service.messageCalls.count == 2)
        gate.open()
        await task.value
        #expect(model.isLoadingOlder == false)
        #expect(model.transcript.messages.count == 4)
    }

    @Test func fullAnswerArrivesInSmallDeltas() async {
        let service = FakeTapsService()
        let model = makeModel(service: service, script: PageScript(pages: [fixturePage([])]))
        await model.load()
        let recorder = CancelRecorder()
        let (response, continuation) = makeTestStream(cancelRecorder: recorder)
        service.enqueueStream(.stream(response))
        let revisionBefore = model.revision
        model.draftText = "Hi there"
        model.send()
        #expect(model.draftText.isEmpty)
        #expect(model.pendingText == "Hi there")
        #expect(model.activity == .sending)
        await waitUntil { service.sendCalls.count == 1 && model.activity == .answering }
        #expect(model.activity == .answering)

        let chunks: [Data] = [
            turnStartedSSE(
                id: 1,
                messageJSON: fixtureUserJSON(
                    id: "m1",
                    seq: 1,
                    text: "Hi there",
                    turnStatus: "running"
                )
            ),
            messageStartedSSE(
                id: 2,
                messageJSON: fixtureAssistantJSON(id: "m2", seq: 2, status: "streaming")
            ),
            blockStartedSSE(id: 3, messageId: "m2", index: 0, text: ""),
            blockDeltaSSE(id: 4, text: "Hel"),
            blockDeltaSSE(id: 5, text: "lo"),
            blockCompletedSSE(id: 6, text: "Hello"),
            messageCompletedSSE(
                id: 7,
                messageJSON: fixtureAssistantJSON(
                    id: "m2",
                    seq: 2,
                    status: "complete",
                    text: "Hello"
                )
            ),
            turnCompletedSSE(id: 8),
        ]
        for chunk in chunks {
            continuation.yield(chunk)
            await Task.yield()
        }
        continuation.finish()
        await waitUntil { model.activity == .idle && model.transcript.messages.count == 2 }

        #expect(model.pendingText == nil)
        #expect(model.draftText.isEmpty)
        #expect(model.notice == nil)
        #expect(model.transcript.messages.count == 2)
        #expect(model.transcript.messages[0].role == .user)
        #expect(model.transcript.messages[0].text == "Hi there")
        #expect(model.transcript.messages[0].turn?.status == .completed)
        #expect(model.transcript.messages[1].status == .complete)
        #expect(model.transcript.messages[1].blocks == [.text("Hello")])
        #expect(model.revision > revisionBefore)
        #expect(service.sendCalls == [SendCall(chatId: "c1", text: "Hi there")])
    }

    @Test func stopCancelsTheStreamAndSettlesAfterSavedAbort() async {
        let service = FakeTapsService()
        let streamingPage = fixturePage([
            fixtureUserMessage(text: "Hi", turnStatus: .running),
            fixtureAssistantMessage(seq: 2, status: .streaming, text: "Hel"),
        ], nextBefore: nil)
        let finalPage = fixturePage([
            fixtureUserMessage(text: "Hi", turnStatus: .aborted),
            fixtureAssistantMessage(seq: 2, status: .aborted, text: "Hel"),
        ], nextBefore: nil)
        let script = PageScript([
            .success(fixturePage([])),
            .success(streamingPage),
            .success(finalPage),
        ])
        let recorder = SleepRecorder()
        let model = makeModel(
            service: service,
            script: script,
            sleep: { duration in
                try await recorder.sleep(duration)
            }
        )
        await model.load()
        let cancelRecorder = CancelRecorder()
        let (response, _) = makeTestStream(cancelRecorder: cancelRecorder)
        service.enqueueStream(.stream(response))
        model.draftText = "Hi"
        model.send()
        await waitUntil { service.sendCalls.count == 1 && model.activity == .answering }
        model.stop()
        #expect(model.activity == .stopping)
        await waitUntil { model.activity == .idle }
        await waitUntil { cancelRecorder.wasCancelled }

        #expect(cancelRecorder.wasCancelled)
        #expect(service.messageCalls.count == 3)
        #expect(recorder.durations == [.milliseconds(300)])
        #expect(model.notice == nil)
        #expect(model.draftText.isEmpty)
        #expect(model.transcript.messages.first?.turn?.status == .aborted)
        #expect(model.transcript.messages.last?.status == .aborted)
        #expect(model.transcript.messages.last?.blocks == [.text("Hel")])
    }

    @Test func stopMarksMessageAndTurnAbortedWhenReadingFails() async {
        let service = FakeTapsService()
        let script = PageScript(pages: [fixturePage([])])
        let model = makeModel(service: service, script: script)
        await model.load()
        let recorder = CancelRecorder()
        let (response, continuation) = makeTestStream(cancelRecorder: recorder)
        service.enqueueStream(.stream(response))
        model.draftText = "Hi"
        model.send()
        await waitUntil { service.sendCalls.count == 1 && model.activity == .answering }
        continuation.yield(turnStartedSSE(
            id: 1,
            messageJSON: fixtureUserJSON(id: "m1", seq: 1, text: "Hi", turnStatus: "running")
        ))
        continuation.yield(messageStartedSSE(
            id: 2,
            messageJSON: fixtureAssistantJSON(id: "m2", seq: 2, status: "streaming")
        ))
        await waitUntil {
            model.transcript.messages.count == 2 && model.pendingText == nil
        }
        service.setMessagesHandler { _, _, _ in
            throw TapsClientError.unreachable(.cannotConnectToHost)
        }
        model.stop()
        await waitUntil { model.activity == .idle }
        await waitUntil { recorder.wasCancelled }

        #expect(recorder.wasCancelled)
        #expect(model.notice == nil)
        #expect(model.transcript.messages[0].turn?.status == .aborted)
        #expect(model.transcript.messages[1].status == .aborted)
        #expect(model.draftText.isEmpty)
    }

    @Test func stopBeforeTheMessageIsStoredPutsTextBack() async {
        let service = FakeTapsService()
        let script = PageScript(pages: [
            fixturePage([]),
            fixturePage([]),
        ])
        let model = makeModel(service: service, script: script)
        await model.load()
        let recorder = CancelRecorder()
        let (response, _) = makeTestStream(cancelRecorder: recorder)
        service.enqueueStream(.stream(response))
        model.draftText = "Hello"
        model.send()
        await waitUntil { service.sendCalls.count == 1 && model.activity == .answering }
        #expect(model.pendingText == "Hello")
        model.stop()
        await waitUntil { model.activity == .idle }
        await waitUntil { recorder.wasCancelled }

        #expect(recorder.wasCancelled)
        #expect(model.draftText == "Hello")
        #expect(model.pendingText == nil)
        #expect(model.transcript.messages.isEmpty)
        #expect(model.notice == nil)
    }

    @Test func turnInProgressPutsTextBackWithStillAnswering() async {
        let service = FakeTapsService()
        let model = makeModel(service: service, script: PageScript(pages: [fixturePage([])]))
        await model.load()
        service.enqueueStream(.failure(.turnInProgress))
        model.draftText = "Hi"
        model.send()
        await waitUntil { model.activity == .idle && model.notice != nil }
        #expect(model.notice == .stillAnswering)
        #expect(model.draftText == "Hi")
        #expect(model.pendingText == nil)
        #expect(model.transcript.messages.isEmpty)
    }

    @Test func unreachableNotStoredKeepsTextTypedMeanwhile() async {
        let service = FakeTapsService()
        let script = PageScript(pages: [
            fixturePage([]),
            fixturePage([]),
        ])
        let model = makeModel(service: service, script: script)
        await model.load()
        service.enqueueStream(.failure(.unreachable(.notConnectedToInternet)))
        let gate = AsyncGate()
        service.setSendGate(gate)
        model.draftText = "Hi"
        model.send()
        await waitUntil { service.sendCalls.count == 1 }
        model.draftText = "typed meanwhile"
        gate.open()
        await waitUntil { model.activity == .idle && model.notice != nil }
        #expect(model.notice == .notSent(.offline))
        #expect(model.draftText == "Hi\ntyped meanwhile")
        #expect(model.pendingText == nil)
        #expect(model.transcript.messages.isEmpty)
    }

    @Test func unreachableStoredKeepsFieldEmptyAndMergesTheSavedMessage() async {
        let service = FakeTapsService()
        let old = fixtureUserMessage(text: "Old", id: "m0", seq: 1, turnId: "t0")
        let stored = fixtureUserMessage(
            text: "Hi",
            id: "m1",
            seq: 2,
            turnId: "t1",
            turnStatus: .running
        )
        let script = PageScript(pages: [
            fixturePage([old], nextBefore: nil),
            fixturePage([old, stored], nextBefore: nil),
        ])
        let model = makeModel(service: service, script: script)
        await model.load()
        service.enqueueStream(.failure(.unreachable(.cannotConnectToHost)))
        model.draftText = "Hi"
        model.send()
        await waitUntil { model.activity == .idle && model.notice != nil }
        #expect(model.notice == .lostConnection)
        #expect(model.draftText.isEmpty)
        #expect(model.pendingText == nil)
        #expect(model.transcript.messages.map(\.id) == ["m0", "m1"])
        #expect(service.messageCalls.count == 3)
    }

    @Test func droppedMidStreamReloadsAndReportsLostConnection() async {
        let service = FakeTapsService()
        let finalPage = fixturePage([
            fixtureUserMessage(text: "Hi", turnStatus: .aborted),
            fixtureAssistantMessage(seq: 2, status: .aborted, text: "Hel"),
        ], nextBefore: nil)
        let script = PageScript(pages: [
            fixturePage([]),
            finalPage,
        ])
        let model = makeModel(service: service, script: script)
        await model.load()
        let recorder = CancelRecorder()
        let (response, continuation) = makeTestStream(cancelRecorder: recorder)
        service.enqueueStream(.stream(response))
        model.draftText = "Hi"
        model.send()
        await waitUntil { service.sendCalls.count == 1 && model.activity == .answering }
        continuation.yield(turnStartedSSE(
            id: 1,
            messageJSON: fixtureUserJSON(id: "m1", seq: 1, text: "Hi", turnStatus: "running")
        ))
        continuation.yield(messageStartedSSE(
            id: 2,
            messageJSON: fixtureAssistantJSON(id: "m2", seq: 2, status: "streaming")
        ))
        await waitUntil { model.transcript.messages.count == 2 }
        continuation.finish(throwing: URLError(.networkConnectionLost))
        await waitUntil { model.activity == .idle && model.notice != nil }

        #expect(model.notice == .lostConnection)
        #expect(model.pendingText == nil)
        #expect(model.transcript.messages.last?.status == .aborted)
        #expect(model.transcript.messages.last?.blocks == [.text("Hel")])
        #expect(service.messageCalls.count == 2)
    }

    @Test func droppedMidStreamPollsUntilServerCompletesWithoutLostConnectionNotice() async {
        let service = FakeTapsService()
        let runningPage = fixturePage([
            fixtureUserMessage(text: "Hi", id: "m1", seq: 1, turnId: "t1", turnStatus: .running),
            fixtureAssistantMessage(seq: 2, turnId: "t1", status: .streaming, text: "Hel"),
        ], nextBefore: nil)
        let completedPage = fixturePage([
            fixtureUserMessage(text: "Hi", id: "m1", seq: 1, turnId: "t1", turnStatus: .completed),
            fixtureAssistantMessage(seq: 2, turnId: "t1", status: .complete, text: "Hello"),
        ], nextBefore: nil)
        let script = PageScript(pages: [
            fixturePage([]),
            runningPage,
            completedPage,
        ])
        let model = makeModel(service: service, script: script)
        await model.load()
        let recorder = CancelRecorder()
        let (response, continuation) = makeTestStream(cancelRecorder: recorder)
        service.enqueueStream(.stream(response))
        model.draftText = "Hi"
        model.send()
        await waitUntil { service.sendCalls.count == 1 && model.activity == .answering }
        continuation.yield(turnStartedSSE(
            id: 1,
            messageJSON: fixtureUserJSON(id: "m1", seq: 1, text: "Hi", turnStatus: "running")
        ))
        continuation.yield(messageStartedSSE(
            id: 2,
            messageJSON: fixtureAssistantJSON(id: "m2", seq: 2, status: "streaming")
        ))
        await waitUntil { model.transcript.messages.count == 2 }
        continuation.finish(throwing: URLError(.networkConnectionLost))
        await waitUntil { model.activity == .idle && service.messageCalls.count == 3 }

        #expect(model.notice == nil)
        #expect(model.activity == .idle)
        #expect(model.transcript.messages.contains { $0.role == .assistant && $0.text == "Hello" })
        #expect(model.transcript.messages.last?.blocks == [.text("Hello")])
        #expect(service.messageCalls.count == 3)
    }

    @Test func stopCallsCancelTurnEndpointImmediately() async {
        let service = FakeTapsService()
        let script = PageScript(pages: [
            fixturePage([]),
            fixturePage([
                fixtureUserMessage(text: "Hi", turnStatus: .aborted),
                fixtureAssistantMessage(seq: 2, status: .aborted, text: "Hel"),
            ], nextBefore: nil),
        ])
        let model = makeModel(service: service, script: script)
        await model.load()
        let recorder = CancelRecorder()
        let (response, continuation) = makeTestStream(cancelRecorder: recorder)
        service.enqueueStream(.stream(response))
        model.draftText = "Hi"
        model.send()
        await waitUntil { service.sendCalls.count == 1 && model.activity == .answering }
        continuation.yield(turnStartedSSE(
            id: 1,
            turnId: "t1",
            messageJSON: fixtureUserJSON(
                id: "m1",
                turnId: "t1",
                seq: 1,
                text: "Hi",
                turnStatus: "running"
            )
        ))
        await waitUntil { model.transcript.messages.first?.turn?.status == .running }
        model.stop()
        await waitUntil { service.cancelTurnCalls == ["t1"] }
        #expect(service.cancelTurnCalls == ["t1"])
        await waitUntil { model.activity == .idle }
    }

    @Test func stopBeforeTurnStartedCancelsDiscoveredTurnInSettle() async {
        let service = FakeTapsService()
        let firstPoll = fixturePage([
            fixtureUserMessage(text: "Old", id: "m0", seq: 1, turnId: "t0", turnStatus: .running),
            fixtureUserMessage(text: "Hi", id: "m2", seq: 2, turnId: "t2", turnStatus: .running),
        ], nextBefore: nil)
        let secondPoll = fixturePage([
            fixtureUserMessage(text: "Old", id: "m0", seq: 1, turnId: "t0", turnStatus: .completed),
            fixtureUserMessage(text: "Hi", id: "m2", seq: 2, turnId: "t2", turnStatus: .aborted),
        ], nextBefore: nil)
        let script = PageScript(pages: [
            fixturePage([]),
            firstPoll,
            secondPoll,
        ])
        let model = makeModel(service: service, script: script)
        await model.load()
        let recorder = CancelRecorder()
        let (response, _) = makeTestStream(cancelRecorder: recorder)
        service.enqueueStream(.stream(response))
        model.draftText = "Hi"
        model.send()
        await waitUntil { service.sendCalls.count == 1 && model.activity == .answering }
        model.stop()
        await waitUntil { model.activity == .idle }
        #expect(service.cancelTurnCalls == ["t2"])
    }

    @Test func stopDuringRecoveryCancelsDiscoveredTurn() async {
        let service = FakeTapsService()
        let storedPage = fixturePage([
            fixtureUserMessage(text: "Hi", id: "m2", seq: 2, turnId: "t2", turnStatus: .running),
        ], nextBefore: nil)
        let finalPage = fixturePage([
            fixtureUserMessage(text: "Hi", id: "m2", seq: 2, turnId: "t2", turnStatus: .aborted),
        ], nextBefore: nil)
        let script = PageScript(pages: [
            fixturePage([]),
            storedPage,
            finalPage,
        ])
        let gate = AsyncGate()
        let recorder = SleepRecorder()
        let model = makeModel(
            service: service,
            script: script,
            sleep: { duration in
                try await recorder.sleep(duration)
                await gate.wait()
            }
        )
        await model.load()
        service.enqueueStream(.failure(.unreachable(.cannotConnectToHost)))
        model.draftText = "Hi"
        model.send()
        await waitUntil { recorder.durations == [.milliseconds(500)] }
        model.stop()
        await waitUntil { model.activity == .idle && service.cancelTurnCalls == ["t2"] }
        #expect(service.cancelTurnCalls == ["t2"])
    }

    @Test func preStreamUnreachableStoredRunningTurnPollsUntilCompleted() async {
        let service = FakeTapsService()
        let runningPage = fixturePage([
            fixtureUserMessage(text: "Hi", id: "m1", seq: 1, turnId: "t1", turnStatus: .running),
        ], nextBefore: nil)
        let completedPage = fixturePage([
            fixtureUserMessage(text: "Hi", id: "m1", seq: 1, turnId: "t1", turnStatus: .completed),
            fixtureAssistantMessage(seq: 2, turnId: "t1", status: .complete, text: "Hello"),
        ], nextBefore: nil)
        let script = PageScript(pages: [
            fixturePage([]),
            runningPage,
            completedPage,
        ])
        let model = makeModel(service: service, script: script)
        await model.load()
        service.enqueueStream(.failure(.unreachable(.cannotConnectToHost)))
        model.draftText = "Hi"
        model.send()
        await waitUntil { model.activity == .idle && service.messageCalls.count == 3 }
        #expect(model.notice == nil)
        #expect(model.activity == .idle)
        #expect(model.transcript.messages.contains { $0.role == .assistant && $0.text == "Hello" })
    }

    @Test func failedTurnCanBeSentAgainWithoutTouchingTheField() async {
        let service = FakeTapsService()
        let script = PageScript(pages: [fixturePage([])])
        let model = makeModel(service: service, script: script)
        await model.load()

        let firstRecorder = CancelRecorder()
        let (firstResponse, firstContinuation) = makeTestStream(cancelRecorder: firstRecorder)
        service.enqueueStream(.stream(firstResponse))
        model.draftText = "Hi"
        model.send()
        await waitUntil { service.sendCalls.count == 1 && model.activity == .answering }
        firstContinuation.yield(turnStartedSSE(
            id: 1,
            messageJSON: fixtureUserJSON(id: "m1", seq: 1, text: "Hi", turnStatus: "running")
        ))
        firstContinuation.yield(turnFailedSSE(id: 2, errorMessage: "Boom."))
        await waitUntil { model.activity == .idle && model.transcript.messages.count == 1 }
        let failedUser = model.transcript.messages[0]
        #expect(failedUser.turn?.status == .failed)
        #expect(failedUser.turn?.error?.message == "Boom.")

        model.draftText = "draft"
        let secondRecorder = CancelRecorder()
        let (secondResponse, secondContinuation) = makeTestStream(cancelRecorder: secondRecorder)
        service.enqueueStream(.stream(secondResponse))
        model.sendAgain(failedUser)
        await waitUntil { service.sendCalls.count == 2 && model.activity == .answering }
        secondContinuation.yield(turnStartedSSE(
            id: 1,
            turnId: "t2",
            messageJSON: fixtureUserJSON(
                id: "m3",
                turnId: "t2",
                seq: 2,
                text: "Hi",
                turnStatus: "running"
            )
        ))
        secondContinuation.yield(turnCompletedSSE(id: 2, turnId: "t2"))
        await waitUntil { model.activity == .idle && model.transcript.messages.count == 2 }

        #expect(service.sendCalls == [
            SendCall(chatId: "c1", text: "Hi"),
            SendCall(chatId: "c1", text: "Hi"),
        ])
        #expect(model.draftText == "draft")
        #expect(model.notice == nil)
        #expect(model.transcript.messages.map(\.id) == ["m1", "m3"])
        #expect(model.transcript.messages[0].turn?.status == .failed)
        #expect(model.transcript.messages[1].turn?.status == .completed)
    }

    @Test func doubleSendIsIgnored() async {
        let service = FakeTapsService()
        let script = PageScript(pages: [
            fixturePage([]),
            fixturePage([]),
        ])
        let model = makeModel(service: service, script: script)
        await model.load()
        let recorder = CancelRecorder()
        let (response, _) = makeTestStream(cancelRecorder: recorder)
        service.enqueueStream(.stream(response))
        model.draftText = "Hi"
        model.send()
        model.draftText = "again"
        model.send()
        #expect(model.draftText == "again")
        await waitUntil { service.sendCalls.count == 1 && model.activity == .answering }
        #expect(service.sendCalls.count == 1)
        #expect(model.draftText == "again")
        await Task.yield()
        #expect(service.sendCalls.count == 1)
        model.stop()
        await waitUntil { model.activity == .idle }
    }

    private func draft(_ name: String) -> AttachmentDraft {
        AttachmentDraft(
            filename: name,
            mimeType: "image/jpeg",
            data: Data(name.utf8)
        )
    }

    private func reference(
        _ id: String,
        _ name: String,
        size: Int = 7,
        mimeType: String = "image/jpeg"
    ) -> AttachmentReference {
        AttachmentReference(
            attachmentId: id,
            mimeType: mimeType,
            filename: name,
            sizeBytes: size
        )
    }

    @Test func stageAddsIdleItemsAndClearsPickingNotice() {
        let model = makeModel(service: FakeTapsService())
        model.stage(.failure(.unreadable))
        #expect(model.notice == .attachment(.unreadable))
        #expect(model.stagedAttachments.isEmpty)

        model.stage(.success(draft("cat.jpg")))
        #expect(model.notice == nil)
        #expect(model.stagedAttachments.count == 1)
        #expect(model.stagedAttachments[0].draft == draft("cat.jpg"))
        #expect(model.stagedAttachments[0].state == .idle)
        #expect(model.waitingAttachments.map(\.id) == model.stagedAttachments.map(\.id))
    }

    @Test func stageLimitIsTen() {
        let model = makeModel(service: FakeTapsService())
        for index in 0..<10 {
            model.stage(.success(draft("photo-\(index).jpg")))
        }
        #expect(model.stagedAttachments.count == 10)
        #expect(model.notice == nil)

        model.stage(.success(draft("eleventh.jpg")))
        #expect(model.stagedAttachments.count == 10)
        #expect(model.notice == .attachment(.tooMany))
    }

    @Test func stageRejectsEmptyAndTooLarge() {
        let model = makeModel(service: FakeTapsService())
        let empty = AttachmentDraft(filename: "empty.txt", mimeType: "text/plain", data: Data())
        model.stage(.success(empty))
        #expect(model.stagedAttachments.isEmpty)
        #expect(model.notice == .attachment(.empty))

        let large = AttachmentDraft(
            filename: "big.bin",
            mimeType: "application/octet-stream",
            data: Data(repeating: 0, count: AttachmentDraft.maxBytes + 1)
        )
        model.stage(.success(large))
        #expect(model.stagedAttachments.isEmpty)
        #expect(model.notice == .attachment(.tooLarge))
    }

    @Test func canSendWithAttachmentsUsesTextAndAttachmentCount() {
        let model = makeModel(service: FakeTapsService())
        #expect(!model.canSend)
        model.stage(.success(draft("cat.jpg")))
        #expect(model.canSend)
        model.draftText = String(repeating: "a", count: 32001)
        #expect(!model.canSend)
        model.draftText = "Hi"
        #expect(model.canSend)
    }

    @Test func removeIdleAttachmentDoesNotCallServer() {
        let service = FakeTapsService()
        let model = makeModel(service: service)
        model.stage(.success(draft("one.jpg")))
        model.stage(.success(draft("two.jpg")))
        let secondID = model.stagedAttachments[1].id
        model.removeAttachment(id: secondID)
        #expect(model.stagedAttachments.map(\.draft.filename) == ["one.jpg"])
        #expect(service.deletedAttachments.isEmpty)
    }

    @Test func removeUploadedAttachmentDeletesOnServer() async {
        let service = FakeTapsService()
        let model = makeModel(
            service: service,
            script: PageScript(pages: [fixturePage([])])
        )
        await model.load()
        model.stage(.success(draft("cat.jpg")))
        service.enqueueStream(.failure(.invalidResponse("Failed.")))
        model.draftText = "Look"
        model.send()
        await waitUntil { model.activity == .idle && model.notice != nil }
        #expect(service.uploadCalls.count == 1)
        if case .some(.uploaded(let attachment)) = model.stagedAttachments.first?.state {
            #expect(attachment.id == "a1")
        } else {
            Issue.record("Expected an uploaded item")
        }
        let id = model.stagedAttachments[0].id
        model.removeAttachment(id: id)
        #expect(model.stagedAttachments.isEmpty)
        await waitUntil { service.deletedAttachments == ["a1"] }
        #expect(service.deletedAttachments == ["a1"])
    }

    @Test func sendWithTwoAttachmentsUploadsInOrderAndClearsOnTurnStarted() async {
        let service = FakeTapsService()
        let model = makeModel(
            service: service,
            script: PageScript(pages: [fixturePage([])])
        )
        await model.load()
        model.stage(.success(draft("one.jpg")))
        model.stage(.success(draft("two.jpg")))
        let recorder = CancelRecorder()
        let (response, continuation) = makeTestStream(cancelRecorder: recorder)
        service.enqueueStream(.stream(response))
        model.draftText = "Look"
        model.send()
        await waitUntil { service.sendCalls.count == 1 && model.activity == .answering }
        #expect(model.stagedAttachments.count == 2)
        #expect(service.uploadCalls.map(\.filename) == ["one.jpg", "two.jpg"])
        #expect(service.uploadCalls.map(\.chatId) == ["c1", "c1"])
        #expect(service.uploadCalls.map(\.data) == [draft("one.jpg").data, draft("two.jpg").data])
        #expect(service.sendCalls == [SendCall(
            chatId: "c1",
            text: "Look",
            attachmentIds: ["a1", "a2"]
        )])

        let references = [
            reference("a1", "one.jpg"),
            reference("a2", "two.jpg"),
        ]
        continuation.yield(turnStartedSSE(
            id: 1,
            messageJSON: attachmentMessageJSON(text: "Look", attachments: references)
        ))
        await waitUntil { model.stagedAttachments.isEmpty }
        #expect(model.stagedAttachments.isEmpty)
        #expect(model.pendingText == nil)
        continuation.yield(turnCompletedSSE(id: 2))
        continuation.finish()
        await waitUntil { model.activity == .idle }
    }

    @Test func attachmentOnlySendSendsNoText() async {
        let service = FakeTapsService()
        let model = makeModel(
            service: service,
            script: PageScript(pages: [fixturePage([])])
        )
        await model.load()
        model.stage(.success(draft("cat.jpg")))
        let recorder = CancelRecorder()
        let (response, continuation) = makeTestStream(cancelRecorder: recorder)
        service.enqueueStream(.stream(response))
        model.send()
        #expect(model.pendingText == "")
        #expect(model.draftText.isEmpty)
        await waitUntil { service.sendCalls.count == 1 && model.activity == .answering }
        #expect(service.sendCalls == [SendCall(
            chatId: "c1",
            text: "",
            attachmentIds: ["a1"]
        )])
        continuation.yield(turnStartedSSE(
            id: 1,
            messageJSON: attachmentMessageJSON(attachments: [reference("a1", "cat.jpg", size: 7)])
        ))
        await waitUntil { model.stagedAttachments.isEmpty }
        continuation.yield(turnCompletedSSE(id: 2))
        continuation.finish()
        await waitUntil { model.activity == .idle }
        #expect(model.draftText.isEmpty)
    }

    @Test func uploadFailureKeepsTextAndItemsAndRetryUploadsOnlyMissing() async {
        let service = FakeTapsService()
        let model = makeModel(
            service: service,
            script: PageScript(pages: [fixturePage([])])
        )
        await model.load()
        model.stage(.success(draft("one.jpg")))
        model.stage(.success(draft("two.jpg")))
        service.enqueueUploadError(nil)
        service.enqueueUploadError(.server(status: 500, code: nil, message: "Upload failed."))
        model.draftText = "Look"
        model.send()
        await waitUntil { model.activity == .idle && model.notice != nil }
        #expect(service.uploadCalls.count == 2)
        #expect(service.sendCalls.isEmpty)
        #expect(model.draftText == "Look")
        #expect(model.pendingText == nil)
        #expect(model.stagedAttachments.count == 2)
        #expect(model.stagedAttachments[0].state == .uploaded(TapsCore.Attachment(
            id: "a1",
            chatId: "c1",
            messageId: nil,
            filename: "one.jpg",
            mimeType: "image/jpeg",
            sizeBytes: draft("one.jpg").data.count,
            sha256: String(repeating: "0", count: 64),
            createdAt: testDate(1000)
        )))
        #expect(model.stagedAttachments[1].state == .failed(.connection(.server("Upload failed."))))
        #expect(model.notice == .attachmentNotSent(.connection(.server("Upload failed."))))

        let recorder = CancelRecorder()
        let (response, continuation) = makeTestStream(cancelRecorder: recorder)
        service.enqueueStream(.stream(response))
        model.send()
        await waitUntil { service.sendCalls.count == 1 && model.activity == .answering }
        #expect(service.uploadCalls.count == 3)
        #expect(service.uploadCalls.map(\.filename) == ["one.jpg", "two.jpg", "two.jpg"])
        #expect(service.sendCalls == [SendCall(
            chatId: "c1",
            text: "Look",
            attachmentIds: ["a1", "a2"]
        )])
        #expect(model.notice == nil)
        continuation.yield(turnCompletedSSE(id: 1))
        continuation.finish()
        await waitUntil { model.activity == .idle }
    }

    @Test func sendFailureKeepsUploadedItemsAndBlankTextStaysEmpty() async {
        let service = FakeTapsService()
        let model = makeModel(
            service: service,
            script: PageScript(pages: [
                fixturePage([]),
                fixturePage([]),
            ])
        )
        await model.load()
        model.stage(.success(draft("cat.jpg")))
        service.enqueueStream(.failure(.server(status: 500, code: nil, message: "Boom.")))
        model.draftText = "   "
        model.send()
        await waitUntil { model.activity == .idle && model.notice != nil }
        #expect(service.uploadCalls.count == 1)
        #expect(service.sendCalls.count == 1)
        #expect(model.stagedAttachments.count == 1)
        if case .some(.uploaded(let attachment)) = model.stagedAttachments.first?.state {
            #expect(attachment.id == "a1")
        } else {
            Issue.record("Expected an uploaded item")
        }
        #expect(model.draftText.isEmpty)
        #expect(model.notice == .notSent(.server("Boom.")))
        #expect(service.deletedAttachments.isEmpty)
    }

    @Test func send404ResetsItemsToIdleAndRetryUploadsAgain() async {
        let service = FakeTapsService()
        let model = makeModel(
            service: service,
            script: PageScript(pages: [fixturePage([])])
        )
        await model.load()
        model.stage(.success(draft("cat.jpg")))
        service.enqueueStream(.failure(.server(
            status: 404,
            code: "not_found",
            message: "Unknown attachment."
        )))
        model.draftText = "Look"
        model.send()
        await waitUntil { model.activity == .idle && model.notice != nil }
        #expect(model.notice == .attachmentNotSent(.rejected("Unknown attachment.")))
        #expect(model.draftText == "Look")
        #expect(model.stagedAttachments.count == 1)
        #expect(model.stagedAttachments[0].state == .idle)
        #expect(service.uploadCalls.count == 1)
        #expect(service.sendCalls.count == 1)

        let recorder = CancelRecorder()
        let (response, continuation) = makeTestStream(cancelRecorder: recorder)
        service.enqueueStream(.stream(response))
        model.send()
        await waitUntil { service.sendCalls.count == 2 && model.activity == .answering }
        #expect(service.uploadCalls.count == 2)
        #expect(service.sendCalls[1] == SendCall(
            chatId: "c1",
            text: "Look",
            attachmentIds: ["a2"]
        ))
        continuation.yield(turnCompletedSSE(id: 1))
        continuation.finish()
        await waitUntil { model.activity == .idle }
    }

    @Test func unreachableStoredByIDsClearsStagedAttachments() async {
        let service = FakeTapsService()
        let stored = fixtureMessage(
            id: "m1",
            turnId: "t1",
            seq: 1,
            role: .user,
            status: .complete,
            blocks: [
                .text("Look"),
                .image(reference("a1", "cat.jpg")),
            ],
            turn: MessageTurn(id: "t1", status: .running)
        )
        let model = makeModel(
            service: service,
            script: PageScript(pages: [
                fixturePage([]),
                fixturePage([stored]),
            ])
        )
        await model.load()
        model.stage(.success(draft("cat.jpg")))
        service.enqueueStream(.failure(.unreachable(.cannotConnectToHost)))
        model.draftText = "Look"
        model.send()
        await waitUntil { model.activity == .idle && model.notice != nil }
        #expect(model.notice == .lostConnection)
        #expect(model.draftText.isEmpty)
        #expect(model.stagedAttachments.isEmpty)
        #expect(model.transcript.messages.map(\.id) == ["m1"])
        #expect(service.messageCalls.count == 3)
        #expect(service.sendCalls == [SendCall(
            chatId: "c1",
            text: "Look",
            attachmentIds: ["a1"]
        )])
    }

    @Test func stopDuringUploadKeepsAttachmentsAndRestoresText() async {
        let service = FakeTapsService()
        let model = makeModel(
            service: service,
            script: PageScript(pages: [
                fixturePage([]),
                fixturePage([]),
            ])
        )
        await model.load()
        let gate = AsyncGate()
        service.setUploadGate(gate)
        model.stage(.success(draft("cat.jpg")))
        model.draftText = "Look"
        model.send()
        await waitUntil { service.uploadCalls.count == 1 && model.activity == .sending }
        if case .some(.uploading) = model.stagedAttachments.first?.state {
            // Expected while the upload is waiting.
        } else {
            Issue.record("Expected an uploading item")
        }
        model.stop()
        await waitUntil { model.activity == .idle }
        gate.open()
        #expect(model.draftText == "Look")
        #expect(model.pendingText == nil)
        #expect(model.notice == nil)
        #expect(model.stagedAttachments.count == 1)
        #expect(model.stagedAttachments[0].state == .idle)
        #expect(service.sendCalls.isEmpty)
        #expect(service.messageCalls.count == 2)
    }

    @Test func itemStagedDuringAnswerStaysStaged() async {
        let service = FakeTapsService()
        let model = makeModel(
            service: service,
            script: PageScript(pages: [fixturePage([])])
        )
        await model.load()
        model.stage(.success(draft("one.jpg")))
        let recorder = CancelRecorder()
        let (response, continuation) = makeTestStream(cancelRecorder: recorder)
        service.enqueueStream(.stream(response))
        model.draftText = "Look"
        model.send()
        await waitUntil { service.sendCalls.count == 1 && model.activity == .answering }
        model.stage(.success(draft("two.jpg")))
        #expect(model.stagedAttachments.count == 2)
        #expect(model.waitingAttachments.map(\.draft.filename) == ["two.jpg"])
        continuation.yield(turnStartedSSE(
            id: 1,
            messageJSON: attachmentMessageJSON(text: "Look", attachments: [
                reference("a1", "one.jpg"),
            ])
        ))
        await waitUntil { model.stagedAttachments.count == 1 }
        #expect(model.stagedAttachments.map(\.draft.filename) == ["two.jpg"])
        #expect(model.waitingAttachments.map(\.draft.filename) == ["two.jpg"])
        continuation.yield(turnCompletedSSE(id: 2))
        continuation.finish()
        await waitUntil { model.activity == .idle }
        #expect(model.stagedAttachments.map(\.draft.filename) == ["two.jpg"])
    }

    @Test func sendAgainWithAttachmentsReuploadsAndKeepsStagedItems() async {
        let service = FakeTapsService()
        let original = reference("old1", "cat.jpg", size: 3)
        let failed = fixtureMessage(
            id: "m1",
            turnId: "t1",
            seq: 1,
            role: .user,
            status: .failed,
            blocks: [
                .text("Look"),
                .image(original),
            ],
            turn: MessageTurn(
                id: "t1",
                status: .failed,
                error: TurnFailure(code: "provider_error", message: "Boom.")
            )
        )
        let model = makeModel(
            service: service,
            script: PageScript(pages: [fixturePage([failed])])
        )
        await model.load()
        model.stage(.success(draft("kept.jpg")))
        service.setDownloadData(Data([1, 2, 3]), for: "old1")
        let recorder = CancelRecorder()
        let (response, continuation) = makeTestStream(cancelRecorder: recorder)
        service.enqueueStream(.stream(response))

        model.sendAgain(failed)
        await waitUntil { service.sendCalls.count == 1 && model.activity == .answering }
        #expect(service.downloadCalls == ["old1"])
        #expect(service.uploadCalls.count == 1)
        #expect(service.uploadCalls[0].filename == "cat.jpg")
        #expect(service.uploadCalls[0].mimeType == "image/jpeg")
        #expect(service.uploadCalls[0].data == Data([1, 2, 3]))
        #expect(service.uploadCalls[0].chatId == "c1")
        #expect(service.sendCalls == [SendCall(
            chatId: "c1",
            text: "Look",
            attachmentIds: ["a1"]
        )])
        #expect(model.stagedAttachments.map(\.draft.filename) == ["kept.jpg"])
        #expect(model.waitingAttachments.map(\.draft.filename) == ["kept.jpg"])

        continuation.yield(turnStartedSSE(
            id: 1,
            messageJSON: attachmentMessageJSON(
                id: "m2",
                turnId: "t2",
                seq: 2,
                text: "Look",
                attachments: [reference("a1", "cat.jpg", size: 3)]
            )
        ))
        continuation.yield(turnCompletedSSE(id: 2, turnId: "t2"))
        continuation.finish()
        await waitUntil { model.activity == .idle }
        #expect(model.stagedAttachments.map(\.draft.filename) == ["kept.jpg"])
        #expect(model.waitingAttachments.map(\.draft.filename) == ["kept.jpg"])
        #expect(service.deletedAttachments.isEmpty)
    }

    @Test func sendAgainWithAttachmentsAllowsBlankText() async {
        let service = FakeTapsService()
        let original = reference("old1", "cat.jpg", size: 3)
        let failed = fixtureMessage(
            id: "m1",
            turnId: "t1",
            seq: 1,
            role: .user,
            status: .failed,
            blocks: [.image(original)],
            turn: MessageTurn(
                id: "t1",
                status: .failed,
                error: TurnFailure(code: "provider_error", message: "Boom.")
            )
        )
        let model = makeModel(
            service: service,
            script: PageScript(pages: [fixturePage([failed])])
        )
        await model.load()
        service.setDownloadData(Data([1, 2, 3]), for: "old1")
        service.enqueueStream(.failure(.server(status: 500, code: nil, message: "Boom.")))
        model.sendAgain(failed)
        await waitUntil { service.sendCalls.count == 1 && model.activity == .idle }
        #expect(service.sendCalls == [SendCall(
            chatId: "c1",
            text: "",
            attachmentIds: ["a1"]
        )])
        await waitUntil { service.deletedAttachments == ["a1"] }
        #expect(service.deletedAttachments == ["a1"])
        #expect(model.draftText.isEmpty)
        #expect(model.stagedAttachments.isEmpty)
    }

    @Test func sendAgainCleansUpNewUploadsWhenSendFails() async {
        let service = FakeTapsService()
        let first = reference("old1", "one.jpg", size: 2)
        let second = reference(
            "old2",
            "two.pdf",
            size: 2,
            mimeType: "application/pdf"
        )
        let failed = fixtureMessage(
            id: "m1",
            turnId: "t1",
            seq: 1,
            role: .user,
            status: .failed,
            blocks: [
                .text("Look"),
                .image(first),
                .file(second),
            ],
            turn: MessageTurn(
                id: "t1",
                status: .failed,
                error: TurnFailure(code: "provider_error", message: "Boom.")
            )
        )
        let model = makeModel(
            service: service,
            script: PageScript(pages: [fixturePage([failed])])
        )
        await model.load()
        service.setDownloadData(Data([1]), for: "old1")
        service.setDownloadData(Data([2, 3]), for: "old2")
        service.enqueueStream(.failure(.server(status: 500, code: nil, message: "Boom.")))
        model.sendAgain(failed)
        await waitUntil { model.activity == .idle && model.notice != nil }
        #expect(service.downloadCalls == ["old1", "old2"])
        #expect(service.uploadCalls.map(\.filename) == ["one.jpg", "two.pdf"])
        #expect(service.uploadCalls.map(\.mimeType) == ["image/jpeg", "application/pdf"])
        #expect(service.sendCalls == [SendCall(
            chatId: "c1",
            text: "Look",
            attachmentIds: ["a1", "a2"]
        )])
        await waitUntil { service.deletedAttachments.sorted() == ["a1", "a2"] }
        #expect(service.deletedAttachments.sorted() == ["a1", "a2"])
        #expect(model.draftText.isEmpty)
    }

    @Test func prepareDraftAppendsAndRequestsFocusOnce() {
        let service = FakeTapsService()
        let model = makeModel(service: service)
        #expect(model.focusRequest == 0)
        #expect(!model.takeFocusRequest())

        model.prepareDraft("Change my page “Report”: ")
        #expect(model.draftText == "Change my page “Report”: ")
        #expect(model.focusRequest == 1)
        #expect(model.takeFocusRequest())
        #expect(!model.takeFocusRequest())

        model.draftText = "Existing draft"
        model.prepareDraft("Change my page “Other”: ")
        #expect(model.draftText == "Existing draft\nChange my page “Other”: ")
        #expect(model.focusRequest == 2)
        #expect(model.takeFocusRequest())
        #expect(!model.takeFocusRequest())
    }
}
