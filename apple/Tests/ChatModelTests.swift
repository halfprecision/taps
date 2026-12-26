import Foundation
import Testing
@testable import TapsCore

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
        #expect(service.messageCalls.count == 2)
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
}
