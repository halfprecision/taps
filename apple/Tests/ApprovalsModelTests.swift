import Foundation
import Testing
@testable import TapsCore

@MainActor
struct ApprovalsModelTests {
    private func makeModel(
        service: FakeTapsService,
        pause: @escaping @Sendable (Duration) async throws -> Void = { _ in }
    ) -> ApprovalsModel {
        ApprovalsModel(botId: "b1", service: service, pause: pause)
    }

    @Test func loadOrdersOldestFirstAndFiltersChatTaskAndPosition() async {
        let service = FakeTapsService()
        let newer = fixtureApproval(
            id: "a2",
            title: "Newer",
            createdAt: testDate(200)
        )
        let oldest = fixtureApproval(
            id: "a1",
            title: "Oldest",
            createdAt: testDate(100)
        )
        let tieB = fixtureApproval(
            id: "b2",
            chatId: "c2",
            taskId: "t1",
            title: "Tie B",
            createdAt: testDate(150)
        )
        let tieA = fixtureApproval(
            id: "a3",
            chatId: "c2",
            taskId: "t2",
            title: "Tie A",
            createdAt: testDate(150)
        )
        service.approvals.setApprovals([newer, oldest, tieB, tieA])
        let model = makeModel(service: service)
        await model.load()
        #expect(model.hasLoaded)
        #expect(!model.isLoading)
        #expect(model.loadProblem == nil)
        #expect(model.pending.map(\.id) == ["a1", "a3", "b2", "a2"])
        #expect(service.approvals.listCalls == [
            ApprovalListCall(botId: "b1", status: .pending, limit: 200),
        ])
        #expect(model.pending(chatId: "c1").map(\.id) == ["a1", "a2"])
        #expect(model.pending(chatId: "c2").map(\.id) == ["a3", "b2"])
        #expect(model.pending(taskId: "t1").map(\.id) == ["b2"])
        #expect(model.pending(taskId: "missing").isEmpty)

        #expect(model.position(of: oldest) == "1 of 4")
        #expect(model.position(of: newer) == "4 of 4")
        #expect(model.position(of: "missing") == nil)
        #expect(model.opened == nil)
        model.open(oldest)
        #expect(model.openedID == "a1")
        #expect(model.opened == oldest)
        model.close()
        #expect(model.openedID == nil)
        #expect(model.opened == nil)
    }

    @Test func onlyPendingApprovalsAreShownAndSingleHasNoPosition() async {
        let service = FakeTapsService()
        let pending = fixtureApproval(id: "a1", status: .pending)
        service.approvals.setApprovals([
            pending,
            fixtureApproval(id: "a2", status: .approved),
        ])
        let model = makeModel(service: service)
        await model.load()
        #expect(model.pending == [pending])
        #expect(model.position(of: pending) == nil)
    }

    @Test func oldServerWithoutApprovalsRouteShowsNoApprovalsAndNoError() async {
        let service = FakeTapsService()
        service.approvals.setListError(.server(status: 404, code: "not_found", message: "Not found."))
        let model = makeModel(service: service)
        await model.load()
        #expect(model.pending.isEmpty)
        #expect(model.loadProblem == nil)
        #expect(model.hasLoaded)
        #expect(!model.isLoading)
    }

    @Test func loadFailureKeepsPendingAndSetsProblem() async {
        let service = FakeTapsService()
        let one = fixtureApproval(id: "a1")
        service.approvals.setApprovals([one])
        let model = makeModel(service: service)
        await model.load()
        service.approvals.setListError(.unreachable(.notConnectedToInternet))
        await model.load()
        #expect(model.pending == [one])
        #expect(model.loadProblem == .offline)
        #expect(model.hasLoaded)
        #expect(!model.isLoading)
    }

    @Test func answerSuccessRemovesCardAndClosesSheet() async {
        let service = FakeTapsService()
        let approval = fixtureApproval(id: "a1")
        service.approvals.setApprovals([approval])
        service.approvals.setAnswerResult(fixtureApproval(id: "a1", status: .approved))
        let model = makeModel(service: service)
        await model.load()
        model.open(approval)
        await model.answer(approval, with: .approve(optionId: nil))
        #expect(service.approvals.answerCalls == [
            ApprovalAnswerCall(id: "a1", answer: .approve(optionId: nil)),
        ])
        #expect(model.pending.isEmpty)
        #expect(model.openedID == nil)
        #expect(model.opened == nil)
        #expect(model.workingIDs.isEmpty)
        #expect(model.problem(for: approval) == nil)
    }

    @Test func answer409RemovesCardClosesSheetAndReloads() async {
        let service = FakeTapsService()
        let approval = fixtureApproval(id: "a1")
        service.approvals.setApprovals([approval])
        service.approvals.setAnswerError(.server(
            status: 409,
            code: "approval_answered",
            message: "This question was already answered."
        ))
        let model = makeModel(service: service)
        await model.load()
        model.open(approval)
        await model.answer(approval, with: .deny)
        #expect(model.pending.isEmpty)
        #expect(model.openedID == nil)
        #expect(model.workingIDs.isEmpty)
        #expect(model.problem(for: approval) == nil)
        #expect(service.approvals.listCalls.count == 2)
    }

    @Test func answer404RemovesCardAndClosesSheet() async {
        let service = FakeTapsService()
        let approval = fixtureApproval(id: "a1")
        service.approvals.setApprovals([approval])
        service.approvals.setAnswerError(.server(status: 404, code: "not_found", message: "Not found."))
        let model = makeModel(service: service)
        await model.load()
        model.open(approval)
        await model.answer(approval, with: .deny)
        #expect(model.pending.isEmpty)
        #expect(model.openedID == nil)
        #expect(model.problem(for: approval) == nil)
        #expect(service.approvals.listCalls.count == 1)
    }

    @Test func answerNetworkFailureKeepsCardAndShowsProblem() async {
        let service = FakeTapsService()
        let approval = fixtureApproval(id: "a1")
        service.approvals.setApprovals([approval])
        service.approvals.setAnswerError(.unreachable(.notConnectedToInternet))
        let model = makeModel(service: service)
        await model.load()
        model.open(approval)
        await model.answer(approval, with: .approve(optionId: nil))
        #expect(model.pending == [approval])
        #expect(model.openedID == "a1")
        #expect(model.problem(for: approval) == "You're offline. Taps will be here when you're back.")
        #expect(model.problem(for: "a1") == "You're offline. Taps will be here when you're back.")
        #expect(model.workingIDs.isEmpty)

        service.approvals.setAnswerError(.server(status: 500, code: "internal_error", message: "Busy now."))
        await model.answer(approval, with: .approve(optionId: nil))
        #expect(model.pending == [approval])
        #expect(model.problem(for: approval) == "Busy now.")
    }

    @Test func answerOnlyAllowsOneRequestPerApprovalAtATime() async {
        let service = FakeTapsService()
        let approval = fixtureApproval(id: "a1")
        service.approvals.setApprovals([approval])
        service.approvals.setAnswerResult(fixtureApproval(id: "a1", status: .approved))
        let gate = AsyncGate()
        service.approvals.setAnswerGate(gate)
        let model = makeModel(service: service)
        await model.load()
        let first = Task {
            await model.answer(approval, with: .approve(optionId: nil))
        }
        await waitUntil { service.approvals.answerCalls.count == 1 && model.workingIDs.contains("a1") }
        await model.answer(approval, with: .deny)
        #expect(service.approvals.answerCalls.count == 1)
        #expect(model.workingIDs.contains("a1"))
        gate.open()
        await first.value
        #expect(model.pending.isEmpty)
        #expect(model.workingIDs.isEmpty)
    }

    @Test func slowListReplyDoesNotBringBackAnsweredCard() async {
        let service = FakeTapsService()
        let approval = fixtureApproval(id: "a1")
        service.approvals.setApprovals([approval])
        service.approvals.setAnswerResult(fixtureApproval(id: "a1", status: .approved))
        let model = makeModel(service: service)
        await model.load()

        let gate = AsyncGate()
        service.approvals.setListGate(gate)
        let slowLoad = Task {
            await model.load()
        }
        await waitUntil { service.approvals.listCalls.count == 2 && model.isLoading }
        await model.answer(approval, with: .approve(optionId: nil))
        #expect(model.pending.isEmpty)
        gate.open()
        await slowLoad.value
        #expect(model.pending.isEmpty)
        #expect(!model.isLoading)
    }

    @Test func streamEventsUpdatePendingAndNotifyChats() async {
        let service = FakeTapsService()
        let recorder = CancelRecorder()
        let (response, continuation) = makeTestStream(cancelRecorder: recorder)
        service.enqueueAllTaskStream(.stream(response))
        service.approvals.setApprovals([])
        let model = makeModel(service: service)
        var changedChats: [String] = []
        var reconnects = 0
        model.onChatChanged = { chatId in
            changedChats.append(chatId)
        }
        model.onReconnect = {
            reconnects += 1
        }
        let watchTask = Task {
            await model.watch()
        }
        await waitUntil { service.allTaskStreamCalls.count == 1 && service.approvals.listCalls.count == 1 }

        let first = fixtureApproval(id: "a2", chatId: "c1", createdAt: testDate(200))
        let second = fixtureApproval(id: "a1", chatId: "c2", createdAt: testDate(100))
        continuation.yield(approvalEventSSE(
            id: 1,
            type: "approval.created",
            approvalJSON: fixtureApprovalJSON(id: "a2", chatId: "c1", createdAt: "2023-11-14T22:13:20Z")
        ))
        continuation.yield(approvalEventSSE(
            id: 2,
            type: "approval.created",
            approvalJSON: fixtureApprovalJSON(id: "a1", chatId: "c2", createdAt: "2023-11-14T22:11:40Z")
        ))
        await waitUntil { model.pending.map(\.id) == ["a1", "a2"] }
        #expect(changedChats.isEmpty)

        let resolved = fixtureApprovalJSON(id: "a1", chatId: "c2", status: "denied", answeredAt: "2026-01-02T03:04:06Z")
        continuation.yield(approvalEventSSE(
            id: 3,
            type: "approval.updated",
            approvalJSON: resolved
        ))
        await waitUntil { model.pending.map(\.id) == ["a2"] }
        #expect(changedChats.contains("c2"))
        #expect(first.id == "a2")
        #expect(second.id == "a1")

        continuation.yield(taskCompletedSSE(
            id: 4,
            taskJSON: fixtureTaskJSON(id: "t1", chatId: "c9")
        ))
        continuation.yield(taskFailedSSE(
            id: 5,
            taskJSON: fixtureTaskJSON(id: "t2", chatId: "c8")
        ))
        await waitUntil { changedChats.contains("c8") && changedChats.contains("c9") }
        #expect(changedChats.contains("c8"))
        #expect(changedChats.contains("c9"))

        // A pending approval event for an already answered id does not resurrect the card.
        continuation.yield(approvalEventSSE(
            id: 6,
            type: "approval.created",
            approvalJSON: fixtureApprovalJSON(id: "a1", chatId: "c2")
        ))
        continuation.yield(approvalEventSSE(
            id: 7,
            type: "approval.created",
            approvalJSON: fixtureApprovalJSON(id: "a3", chatId: "c3", createdAt: "2023-11-14T22:14:00Z")
        ))
        await waitUntil { model.pending.map(\.id) == ["a2", "a3"] }
        #expect(model.pending.map(\.id) == ["a2", "a3"])

        watchTask.cancel()
        continuation.finish()
        await watchTask.value
        #expect(recorder.wasCancelled)
        #expect(reconnects == 0)
    }

    @Test func watchReconnectsAndCallsLoadAndReconnectCallback() async {
        let service = FakeTapsService()
        let recorderOne = CancelRecorder()
        let (responseOne, continuationOne) = makeTestStream(cancelRecorder: recorderOne)
        let recorderTwo = CancelRecorder()
        let (responseTwo, continuationTwo) = makeTestStream(cancelRecorder: recorderTwo)
        service.enqueueAllTaskStream(.stream(responseOne))
        service.enqueueAllTaskStream(.stream(responseTwo))
        service.approvals.setApprovals([])
        let pauseGate = AsyncGate()
        let model = makeModel(service: service, pause: { _ in
            await pauseGate.wait()
        })
        var reconnects = 0
        model.onReconnect = {
            reconnects += 1
        }
        let watchTask = Task {
            await model.watch()
        }
        await waitUntil { service.allTaskStreamCalls.count == 1 && service.approvals.listCalls.count == 1 }
        continuationOne.finish()
        await waitUntil { recorderOne.wasCancelled }
        pauseGate.open()
        await waitUntil { service.allTaskStreamCalls.count == 2 && service.approvals.listCalls.count == 2 }
        #expect(reconnects == 1)
        watchTask.cancel()
        continuationTwo.finish()
        await watchTask.value
    }

    @Test func sessionReloadHookOnlyReloadsLoadedChatsAndWaitsForIdle() async {
        let bot = fixtureBot(id: "b1")
        let main = fixtureChat(id: "main", botId: "b1", title: "Main")
        let side = fixtureChat(id: "side", botId: "b1", title: "Side")
        let service = FakeTapsService(
            providers: [Provider(id: "local")],
            bots: [bot],
            chats: ["b1": [side, main]]
        )
        let firstPage = fixturePage([fixtureUserMessage(text: "Hi", id: "m1", seq: 1)])
        let secondPage = fixturePage([
            fixtureUserMessage(text: "Hi", id: "m1", seq: 1),
            fixtureAssistantMessage(id: "m2", seq: 2, status: .complete, text: "There"),
        ])
        let thirdPage = fixturePage([
            fixtureUserMessage(text: "Hi", id: "m1", seq: 1),
            fixtureAssistantMessage(id: "m2", seq: 2, status: .complete, text: "There"),
            fixtureAssistantMessage(id: "m3", seq: 3, status: .complete, text: "Again"),
        ])
        let fourthPage = fixturePage([
            fixtureUserMessage(text: "Hi", id: "m1", seq: 1),
            fixtureAssistantMessage(id: "m2", seq: 2, status: .complete, text: "There"),
            fixtureAssistantMessage(id: "m3", seq: 3, status: .complete, text: "Again"),
            fixtureUserMessage(text: "Again", id: "m4", seq: 4, turnId: "t2"),
        ])
        let script = PageScript(pages: [firstPage, secondPage, thirdPage, fourthPage])
        service.setMessagesHandler(script.handler())
        let session = SessionModel(assistant: Assistant(bot: bot, mainChat: main), service: service)
        let sideModel = session.chatModel(for: side)
        await session.mainChat.load()
        #expect(session.mainChat.loadState == .loaded)
        #expect(sideModel.loadState == .notLoaded)
        #expect(service.messageCalls.count == 1)

        // Not loaded chats are ignored, even when a model exists.
        session.approvals.onChatChanged?("side")
        await Task.yield()
        #expect(service.messageCalls.count == 1)

        session.approvals.onChatChanged?("main")
        await waitUntil {
            service.messageCalls.count == 2
                && session.mainChat.transcript.messages.map(\.id) == ["m1", "m2"]
        }
        #expect(session.mainChat.transcript.messages.map(\.id) == ["m1", "m2"])

        session.approvals.onReconnect?()
        await waitUntil {
            service.messageCalls.count == 3
                && session.mainChat.transcript.messages.map(\.id) == ["m1", "m2", "m3"]
        }
        #expect(sideModel.loadState == .notLoaded)

        let sendGate = AsyncGate()
        service.setSendGate(sendGate)
        let recorder = CancelRecorder()
        let (response, continuation) = makeTestStream(cancelRecorder: recorder)
        continuation.yield(turnStartedSSE(
            id: 1,
            messageJSON: fixtureUserJSON(id: "m4", turnId: "t2", seq: 4, text: "Again")
        ))
        continuation.yield(turnCompletedSSE(id: 2, turnId: "t2"))
        continuation.finish()
        service.enqueueStream(.stream(response))
        session.mainChat.draftText = "Again"
        session.mainChat.send()
        await waitUntil { service.sendCalls.count == 1 && session.mainChat.activity == .sending }
        session.approvals.onChatChanged?("main")
        await Task.yield()
        #expect(service.messageCalls.count == 3)

        sendGate.open()
        await waitUntil {
            service.messageCalls.count == 4
                && session.mainChat.transcript.messages.map(\.id) == ["m1", "m2", "m3", "m4"]
        }
        #expect(session.mainChat.activity == .idle)
        #expect(session.mainChat.transcript.messages.map(\.id) == ["m1", "m2", "m3", "m4"])
    }

    @Test func connectorsModelSetApprovalWorksForManagedAndConfigConnectors() async throws {
        let address = try ServerAddress("http://connectors.test:8787")
        let service = FakeTapsService()
        let config = Connector(
            id: "config",
            name: "Config",
            transport: .streamableHTTP,
            enabled: true,
            source: .config,
            status: .connected
        )
        let managed = Connector(
            id: "managed",
            name: "Managed",
            transport: .streamableHTTP,
            enabled: true,
            source: .managed,
            status: .connected
        )
        service.connectors.setListing(ConnectorListing(
            connectors: [config, managed],
            canManageConnectors: true,
            requiresAdminToken: false,
            stdioConnectorsAllowed: false
        ))
        let model = ConnectorsModel(
            address: address,
            service: service,
            tokenStore: MemoryAdminTokenStore()
        )
        await model.load()
        let updatedConfig = await model.setApproval(id: "config", mode: .always)
        #expect(updatedConfig?.approval == .always)
        #expect(model.connectors.first { $0.id == "config" }?.approval == .always)
        #expect(service.connectors.updateCalls.last == ConnectorUpdateCall(
            id: "config",
            patch: ConnectorPatch(approval: .always),
            adminToken: nil
        ))
        let updatedManaged = await model.setApproval(id: "managed", mode: .never)
        #expect(updatedManaged?.approval == .never)
        #expect(model.problem == nil)
        #expect(service.connectors.listCalls == 3)

        let readonlyService = FakeTapsService()
        readonlyService.connectors.setListing(ConnectorListing(
            connectors: [config],
            canManageConnectors: false,
            requiresAdminToken: false,
            stdioConnectorsAllowed: false
        ))
        let readonly = ConnectorsModel(
            address: address,
            service: readonlyService,
            tokenStore: MemoryAdminTokenStore()
        )
        await readonly.load()
        let refused = await readonly.setApproval(id: "config", mode: .never)
        #expect(refused == nil)
        #expect(readonly.problem == "Connector settings are read-only on this server.")
        #expect(readonlyService.connectors.updateCalls.isEmpty)
    }
}
