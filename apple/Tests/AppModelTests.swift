import Foundation
import Testing
@testable import TapsCore

@MainActor
struct AppModelTests {
    private func readyService(
        botId: String = "b1",
        chatId: String = "main"
    ) -> (FakeTapsService, Bot, Chat) {
        let bot = fixtureBot(id: botId)
        let chat = fixtureChat(id: chatId, botId: botId, title: "Main chat")
        let service = FakeTapsService(
            providers: [Provider(id: "local")],
            bots: [bot],
            chats: [botId: [chat]]
        )
        return (service, bot, chat)
    }

    @Test func launchWithoutAddressShowsAddressSetup() async {
        let store = InMemoryServerAddressStore()
        let app = AppModel(
            addressStore: store,
            mainChatStore: InMemoryMainChatStore(),
            makeService: { _ in FakeTapsService() }
        )
        await app.launch()
        #expect(app.phase == .setup)
        #expect(app.setup?.step == .address)
        #expect(app.setup?.showsWelcome == true)
        #expect(app.setup?.addressText == SetupModel.defaultAddress)
        #expect(app.session == nil)
        #expect(app.serverAddress == nil)
        #expect(store.saves.isEmpty)
    }

    @Test func launchWithStoredAddressGoesReadyAndResetsNavigation() async throws {
        let address = try ServerAddress("http://ready.test:8787")
        let store = InMemoryServerAddressStore(initial: address)
        let (service, bot, chat) = readyService()
        let mainStore = InMemoryMainChatStore()
        let app = AppModel(
            addressStore: store,
            mainChatStore: mainStore,
            makeService: { _ in service }
        )
        app.navigation.isSidebarOpen = true
        app.navigation.openTaskId = "task"
        app.navigation.select(.tasks)
        app.navigation.openSideChat(id: "side")

        await app.launch()
        #expect(app.phase == .ready)
        #expect(app.session?.assistant.bot == bot)
        #expect(app.session?.assistant.mainChat == chat)
        #expect(app.session?.mainChat.chat == chat)
        #expect(app.serverAddress == address)
        #expect(app.setup == nil)
        #expect(app.navigation.section == .chat)
        #expect(app.navigation.chatPlace == .main)
        #expect(!app.navigation.isSidebarOpen)
        #expect(app.navigation.openTaskId == nil)
        #expect(mainStore.saveCount == 1)
    }

    @Test func launchWithNoAssistantShowsAssistantSetup() async throws {
        let address = try ServerAddress("http://needs.test:8787")
        let store = InMemoryServerAddressStore(initial: address)
        let service = FakeTapsService(providers: [Provider(id: "local")])
        let app = AppModel(
            addressStore: store,
            mainChatStore: InMemoryMainChatStore(),
            makeService: { _ in service }
        )
        await app.launch()
        #expect(app.phase == .setup)
        #expect(app.setup?.step == .assistant)
        #expect(app.setup?.showsWelcome == true)
        #expect(app.setup?.providers == [Provider(id: "local")])
        #expect(app.setup?.addressText == address.url.absoluteString)
        #expect(app.session == nil)
        #expect(app.serverAddress == address)
    }

    @Test func launchFailureGoesUnavailable() async throws {
        let address = try ServerAddress("http://down.test:8787")
        let store = InMemoryServerAddressStore(initial: address)
        let service = FakeTapsService()
        service.assistant.setFailBots()
        let app = AppModel(
            addressStore: store,
            mainChatStore: InMemoryMainChatStore(),
            makeService: { _ in service }
        )
        await app.launch()
        #expect(app.phase == .unavailable(.server(nil)))
        #expect(app.session == nil)
        #expect(app.setup == nil)
        #expect(app.serverAddress == address)
    }

    @Test func secondLaunchDoesNothingAfterSuccess() async throws {
        let address = try ServerAddress("http://ready.test:8787")
        let store = InMemoryServerAddressStore(initial: address)
        let (service, _, _) = readyService()
        let app = AppModel(
            addressStore: store,
            mainChatStore: InMemoryMainChatStore(),
            makeService: { _ in service }
        )
        await app.launch()
        let calls = service.assistant.calls
        let entries = service.botEntryCount
        await app.launch()
        #expect(service.assistant.calls == calls)
        #expect(service.botEntryCount == entries)
        #expect(app.phase == .ready)
    }

    @Test func secondLaunchWhileRunningDoesNothing() async throws {
        let address = try ServerAddress("http://ready.test:8787")
        let store = InMemoryServerAddressStore(initial: address)
        let (service, _, _) = readyService()
        let gate = AsyncGate()
        service.setBotsGate(gate)
        let app = AppModel(
            addressStore: store,
            mainChatStore: InMemoryMainChatStore(),
            makeService: { _ in service }
        )
        let first = Task {
            await app.launch()
        }
        await waitUntil { service.botEntryCount == 1 }
        let second = Task {
            await app.launch()
        }
        await second.value
        gate.open()
        await first.value
        #expect(service.botEntryCount == 1)
        #expect(app.phase == .ready)
    }

    @Test func retrySucceedsAfterTheServerComesBack() async throws {
        let address = try ServerAddress("http://ready.test:8787")
        let store = InMemoryServerAddressStore(initial: address)
        let (service, bot, _) = readyService()
        service.assistant.setFailBots()
        let app = AppModel(
            addressStore: store,
            mainChatStore: InMemoryMainChatStore(),
            makeService: { _ in service }
        )
        await app.launch()
        #expect(app.phase == .unavailable(.server(nil)))
        service.assistant.setFailBots(false)
        await app.retry()
        #expect(app.phase == .ready)
        #expect(app.session?.assistant.bot == bot)
        #expect(app.serverAddress == address)
    }

    @Test func changeServerShowsAddressSetupWithTheStoredAddress() async throws {
        let address = try ServerAddress("http://down.test:8787")
        let store = InMemoryServerAddressStore(initial: address)
        let service = FakeTapsService()
        service.assistant.setFailBots()
        let app = AppModel(
            addressStore: store,
            mainChatStore: InMemoryMainChatStore(),
            makeService: { _ in service }
        )
        await app.launch()
        #expect(app.phase == .unavailable(.server(nil)))
        app.changeServer()
        #expect(app.phase == .setup)
        #expect(app.setup?.step == .address)
        #expect(app.setup?.showsWelcome == false)
        #expect(app.setup?.addressText == address.url.absoluteString)
        #expect(app.session == nil)
        #expect(store.load() == address)
    }

    @Test func connectSuccessSavesAddressAndStopsOldTurns() async throws {
        let oldAddress = try ServerAddress("http://old.test:8787")
        let newAddress = try ServerAddress("http://new.test:8787")
        let store = InMemoryServerAddressStore(initial: oldAddress)
        let (oldService, _, _) = readyService(botId: "b1", chatId: "main")
        let (newService, newBot, newChat) = readyService(botId: "b2", chatId: "main-2")
        let app = AppModel(
            addressStore: store,
            mainChatStore: InMemoryMainChatStore(),
            makeService: { address in
                if address.url.host == "old.test" {
                    return oldService
                }
                return newService
            }
        )
        await app.launch()
        guard let oldSession = app.session else {
            Issue.record("Expected an old session")
            return
        }
        let recorder = CancelRecorder()
        let (response, _) = makeTestStream(cancelRecorder: recorder)
        oldService.enqueueStream(.stream(response))
        oldService.setMessagesHandler(
            PageScript(pages: [fixturePage([], nextBefore: nil)]).handler()
        )
        oldSession.mainChat.draftText = "Hi"
        oldSession.mainChat.send()
        await waitUntil { oldSession.mainChat.activity == .answering }
        #expect(oldSession.mainChat.activity == .answering)

        let result = await app.connect(to: newAddress.url.absoluteString)
        #expect(result == nil)
        #expect(app.phase == .ready)
        #expect(app.serverAddress == newAddress)
        #expect(store.load() == newAddress)
        #expect(store.saves == [newAddress])
        #expect(app.session !== oldSession)
        #expect(app.session?.assistant.bot == newBot)
        #expect(app.session?.assistant.mainChat == newChat)
        await waitUntil { recorder.wasCancelled }
        #expect(recorder.wasCancelled)
        await waitUntil { oldSession.mainChat.activity == .idle }
        #expect(oldSession.mainChat.activity == .idle)
    }

    @Test func connectFailureChangesNothing() async throws {
        let oldAddress = try ServerAddress("http://old.test:8787")
        let store = InMemoryServerAddressStore(initial: oldAddress)
        let (oldService, _, _) = readyService(botId: "b1", chatId: "main")
        let badService = FakeTapsService()
        badService.setHealthError(.unreachable(.notConnectedToInternet))
        let app = AppModel(
            addressStore: store,
            mainChatStore: InMemoryMainChatStore(),
            makeService: { address in
                if address.url.host == "old.test" {
                    return oldService
                }
                return badService
            }
        )
        await app.launch()
        guard let oldSession = app.session else {
            Issue.record("Expected an old session")
            return
        }
        let recorder = CancelRecorder()
        let (response, _) = makeTestStream(cancelRecorder: recorder)
        oldService.enqueueStream(.stream(response))
        oldService.setMessagesHandler(
            PageScript(pages: [fixturePage([], nextBefore: nil)]).handler()
        )
        oldSession.mainChat.draftText = "Still running"
        oldSession.mainChat.send()
        await waitUntil { oldSession.mainChat.activity == .answering }

        let result = await app.connect(to: "http://bad.test:8787")
        #expect(result == .offline)
        #expect(app.phase == .ready)
        #expect(app.session === oldSession)
        #expect(app.serverAddress == oldAddress)
        #expect(store.load() == oldAddress)
        #expect(store.saves.isEmpty)
        #expect(!recorder.wasCancelled)
        #expect(oldSession.mainChat.activity == .answering)

        let invalid = await app.connect(to: "ftp://example.test")
        #expect(invalid == .invalidAddress)
        #expect(app.session === oldSession)
        #expect(app.serverAddress == oldAddress)

        oldSession.mainChat.stop()
        await waitUntil { oldSession.mainChat.activity == .idle }
    }

    @Test func connectRejectsHealthThatIsNotOk() async throws {
        let address = try ServerAddress("http://strange.test:8787")
        let store = InMemoryServerAddressStore()
        let service = FakeTapsService()
        service.setHealth(ServerHealth(status: "degraded", version: "0.1.0", uptimeSeconds: 1))
        let app = AppModel(
            addressStore: store,
            mainChatStore: InMemoryMainChatStore(),
            makeService: { _ in service }
        )
        await app.launch()
        let result = await app.connect(to: address.url.absoluteString)
        #expect(result == .notTaps)
        #expect(app.phase == .setup)
        #expect(store.saves.isEmpty)
    }

    @Test func overlappingConnectCallsLetTheLaterOneWin() async throws {
        let store = InMemoryServerAddressStore()
        let gate = AsyncGate()
        let (serviceA, _, _) = readyService(botId: "bA", chatId: "chatA")
        let (serviceB, botB, _) = readyService(botId: "bB", chatId: "chatB")
        serviceA.setHealthGate(gate)
        let app = AppModel(
            addressStore: store,
            mainChatStore: InMemoryMainChatStore(),
            makeService: { address in
                if address.url.host == "a.test" {
                    return serviceA
                }
                return serviceB
            }
        )
        await app.launch()
        #expect(app.phase == .setup)

        let first = Task {
            await app.connect(to: "http://a.test:8787")
        }
        await waitUntil { serviceA.healthCalls == 1 }
        let secondResult = await app.connect(to: "http://b.test:8787")
        #expect(secondResult == nil)
        #expect(app.phase == .ready)
        #expect(app.session?.assistant.bot == botB)
        gate.open()
        let firstResult = await first.value
        #expect(firstResult == nil)
        #expect(app.phase == .ready)
        #expect(app.session?.assistant.bot == botB)
        #expect(app.serverAddress?.url.host == "b.test")
        #expect(store.saves.compactMap { $0.url.host } == ["b.test"])
    }

    @Test func connectingToAServerThatNeedsSetupSkipsTheWelcome() async throws {
        let store = InMemoryServerAddressStore()
        let service = FakeTapsService(providers: [Provider(id: "local")])
        let app = AppModel(
            addressStore: store,
            mainChatStore: InMemoryMainChatStore(),
            makeService: { _ in service }
        )
        await app.launch()
        #expect(app.setup?.showsWelcome == true)
        let result = await app.connect(to: "http://needs.test:8787")
        #expect(result == nil)
        #expect(app.phase == .setup)
        #expect(app.setup?.step == .assistant)
        #expect(app.setup?.showsWelcome == false)
        guard let setup = app.setup else {
            Issue.record("Expected setup")
            return
        }
        setup.back()
        #expect(setup.step == .address)
        setup.back()
        #expect(setup.showsWelcome == true)
    }

    @Test func finishSetupCreatesTheAssistantAndMovesToReady() async throws {
        let address = try ServerAddress("http://needs.test:8787")
        let store = InMemoryServerAddressStore(initial: address)
        let service = FakeTapsService(providers: [Provider(id: "local")])
        let app = AppModel(
            addressStore: store,
            mainChatStore: InMemoryMainChatStore(),
            makeService: { _ in service }
        )
        await app.launch()
        #expect(app.phase == .setup)
        #expect(app.setup?.step == .assistant)

        service.assistant.setFailCreateBot()
        let failed = await app.finishSetup(provider: "local", model: "m1")
        #expect(failed == .server(nil))
        #expect(app.phase == .setup)
        #expect(app.session == nil)

        service.assistant.setFailCreateBot(false)
        let finished = await app.finishSetup(provider: "local", model: "m1")
        #expect(finished == nil)
        #expect(app.phase == .ready)
        #expect(app.session?.assistant.bot.provider == "local")
        #expect(app.session?.assistant.bot.model == "m1")
        #expect(app.session?.assistant.mainChat.title == "Main chat")
        #expect(app.setup == nil)
        #expect(app.serverAddress == address)
    }

    @Test func resumeRefreshesAReadySession() async throws {
        let address = try ServerAddress("http://ready.test:8787")
        let store = InMemoryServerAddressStore(initial: address)
        let (service, _, _) = readyService()
        let app = AppModel(
            addressStore: store,
            mainChatStore: InMemoryMainChatStore(),
            makeService: { _ in service }
        )
        await app.launch()
        let chatsBefore = service.assistant.calls.filter { call in
            if case .chats(_) = call {
                return true
            }
            return false
        }.count
        let messagesBefore = service.messageCalls.count
        await app.resume()
        let chatsAfter = service.assistant.calls.filter { call in
            if case .chats(_) = call {
                return true
            }
            return false
        }.count
        #expect(chatsAfter > chatsBefore)
        #expect(service.messageCalls.count > messagesBefore)
    }

    @Test func resumeRetriesWhenUnavailable() async throws {
        let address = try ServerAddress("http://ready.test:8787")
        let store = InMemoryServerAddressStore(initial: address)
        let (service, _, _) = readyService()
        service.assistant.setFailBots()
        let app = AppModel(
            addressStore: store,
            mainChatStore: InMemoryMainChatStore(),
            makeService: { _ in service }
        )
        await app.launch()
        #expect(app.phase == .unavailable(.server(nil)))
        service.assistant.setFailBots(false)
        await app.resume()
        #expect(app.phase == .ready)
    }

    @Test func newChatStartsANewDraftInTheChatSection() async throws {
        let address = try ServerAddress("http://ready.test:8787")
        let store = InMemoryServerAddressStore(initial: address)
        let (service, _, _) = readyService()
        let app = AppModel(
            addressStore: store,
            mainChatStore: InMemoryMainChatStore(),
            makeService: { _ in service }
        )
        await app.launch()
        app.navigation.select(.tasks)
        app.newChat()
        #expect(app.navigation.section == .chat)
        #expect(app.navigation.chatPlace == .draft)
        #expect(app.session?.draftChat != nil)
    }

    @Test func cancelledLaunchCanStartAgain() async throws {
        let address = try ServerAddress("http://ready.test:8787")
        let store = InMemoryServerAddressStore(initial: address)
        let (service, bot, _) = readyService()
        let gate = AsyncGate()
        service.setBotsGate(gate)
        let app = AppModel(
            addressStore: store,
            mainChatStore: InMemoryMainChatStore(),
            makeService: { _ in service }
        )
        let task = Task {
            await app.launch()
        }
        await waitUntil { service.botEntryCount == 1 }
        task.cancel()
        await task.value
        #expect(app.phase == .starting)
        #expect(service.botEntryCount == 1)
        service.setBotsGate(nil)
        await app.launch()
        #expect(app.phase == .ready)
        #expect(app.session?.assistant.bot == bot)
        #expect(service.botEntryCount == 2)
    }

    @Test func slowLaunchDoesNotOverrideANewerConnect() async throws {
        let oldAddress = try ServerAddress("http://old.test:8787")
        let newAddress = try ServerAddress("http://new.test:8787")
        let store = InMemoryServerAddressStore(initial: oldAddress)
        let (oldService, oldBot, _) = readyService(botId: "bold", chatId: "oldmain")
        let (newService, newBot, _) = readyService(botId: "bnew", chatId: "newmain")
        let gate = AsyncGate()
        oldService.setBotsGate(gate)
        let app = AppModel(
            addressStore: store,
            mainChatStore: InMemoryMainChatStore(),
            makeService: { address in
                if address.url.host == "new.test" {
                    return newService
                }
                return oldService
            }
        )
        let launchTask = Task {
            await app.launch()
        }
        await waitUntil { oldService.botEntryCount == 1 }
        let result = await app.connect(to: newAddress.url.absoluteString)
        #expect(result == nil)
        #expect(app.phase == .ready)
        #expect(app.session?.assistant.bot == newBot)
        #expect(app.serverAddress == newAddress)
        let newEntries = newService.botEntryCount
        gate.open()
        await launchTask.value
        #expect(app.phase == .ready)
        #expect(app.session?.assistant.bot == newBot)
        #expect(app.serverAddress == newAddress)
        #expect(oldService.assistant.currentBots.first?.id == oldBot.id)
        #expect(oldService.botEntryCount == 1)
        await app.launch()
        #expect(oldService.botEntryCount == 1)
        #expect(newService.botEntryCount == newEntries)
    }

    @Test func stopOpenAnswerStopsOnlyTheOpenChat() async throws {
        let address = try ServerAddress("http://ready.test:8787")
        let store = InMemoryServerAddressStore(initial: address)
        let bot = fixtureBot(id: "b1")
        let main = fixtureChat(id: "main", botId: "b1", title: "Main chat", created: 10)
        let side = fixtureChat(id: "side", botId: "b1", title: "Side chat", created: 20)
        let service = FakeTapsService(
            providers: [Provider(id: "local")],
            bots: [bot],
            chats: ["b1": [side, main]]
        )
        let app = AppModel(
            addressStore: store,
            mainChatStore: InMemoryMainChatStore(),
            makeService: { _ in service }
        )
        await app.launch()
        guard let session = app.session else {
            Issue.record("Expected a session")
            return
        }
        let sideModel = session.chatModel(for: side)
        let mainModel = session.mainChat
        service.setMessagesHandler(
            PageScript(pages: [
                fixturePage([]),
                fixturePage([]),
                fixturePage([]),
            ]).handler()
        )
        let sideRecorder = CancelRecorder()
        let (sideResponse, _) = makeTestStream(cancelRecorder: sideRecorder)
        service.enqueueStream(.stream(sideResponse))
        sideModel.draftText = "Side"
        sideModel.send()
        await waitUntil { service.sendCalls.count == 1 && sideModel.activity == .answering }
        let mainRecorder = CancelRecorder()
        let (mainResponse, _) = makeTestStream(cancelRecorder: mainRecorder)
        service.enqueueStream(.stream(mainResponse))
        mainModel.draftText = "Main"
        mainModel.send()
        await waitUntil { service.sendCalls.count == 2 && mainModel.activity == .answering }

        app.navigation.openSideChat(id: "side")
        #expect(app.canStopOpenAnswer)
        app.stopOpenAnswer()
        #expect(!app.canStopOpenAnswer)
        await waitUntil { sideModel.activity == .idle }
        #expect(sideModel.activity == .idle)
        #expect(mainModel.activity == .answering)
        await waitUntil { sideRecorder.wasCancelled }
        #expect(sideRecorder.wasCancelled)
        #expect(!mainRecorder.wasCancelled)

        app.navigation.openMainChat()
        #expect(app.canStopOpenAnswer)
        app.stopOpenAnswer()
        await waitUntil { mainModel.activity == .idle }
        #expect(mainModel.activity == .idle)
        await waitUntil { mainRecorder.wasCancelled }
        #expect(mainRecorder.wasCancelled)
        #expect(!app.canStopOpenAnswer)
    }

    @Test func setupCanCreateAProviderThroughTheManagerAndUseIt() async throws {
        let address = try ServerAddress("http://needs.test:8787")
        let store = InMemoryServerAddressStore(initial: address)
        let service = FakeTapsService(providers: [], bots: [])
        service.setProviderListing(ProviderListing(
            providers: [],
            canManageProviders: true,
            requiresAdminToken: false,
            commandProviders: [],
            supportsManagement: true
        ))
        let app = AppModel(
            addressStore: store,
            mainChatStore: InMemoryMainChatStore(),
            makeService: { _ in service }
        )
        await app.launch()
        #expect(app.phase == .setup)
        #expect(app.setup?.step == .assistant)
        #expect(app.setup?.providers.isEmpty == true)
        guard let setup = app.setup else {
            Issue.record("Expected assistant setup")
            return
        }
        let manager = try #require(app.providerManager)
        await manager.load()
        #expect(manager.canManage)
        var draft = ProviderDraft()
        draft.name = "My API"
        draft.baseUrl = "https://api.example.com/v1"
        draft.apiKey = "key-value"
        draft.defaultModel = "m-default"
        let saved = await manager.save(draft, editing: nil)
        let provider = try #require(saved)
        #expect(provider.id == "my-api")
        let finished = await setup.finish(provider: provider.id, model: "m-default")
        #expect(finished == nil)
        #expect(app.phase == .ready)
        #expect(app.session?.assistant.bot.provider == "my-api")
        #expect(app.session?.assistant.bot.model == "m-default")
        #expect(service.createProviderCalls.count == 1)
        #expect(service.assistant.calls.contains(.createBot(
            name: "Taps",
            instructions: "",
            provider: "my-api",
            model: "m-default"
        )))
    }

    @Test func connectingToAnotherAddressReplacesTheConnectorManager() async throws {
        let oldAddress = try ServerAddress("http://old.test:8787")
        let newAddress = try ServerAddress("http://new.test:8787")
        let store = InMemoryServerAddressStore(initial: oldAddress)
        let tokenStore = MemoryAdminTokenStore()
        tokenStore.save("new-token", for: newAddress)
        let (oldService, _, _) = readyService(botId: "b1", chatId: "main")
        let (newService, _, _) = readyService(botId: "b2", chatId: "main-2")
        let listing = ConnectorListing(
            connectors: [],
            canManageConnectors: true,
            requiresAdminToken: true,
            stdioConnectorsAllowed: false
        )
        oldService.connectors.setListing(listing)
        newService.connectors.setListing(listing)
        let app = AppModel(
            addressStore: store,
            mainChatStore: InMemoryMainChatStore(),
            makeService: { address in
                if address.url.host == "old.test" {
                    return oldService
                }
                return newService
            },
            adminTokenStore: tokenStore
        )
        await app.launch()
        let oldManager = try #require(app.connectorManager)
        await oldManager.load()
        #expect(oldManager.needsAdminToken)

        let result = await app.connect(to: newAddress.url.absoluteString)
        #expect(result == nil)
        let newManager = try #require(app.connectorManager)
        #expect(newManager !== oldManager)
        await newManager.load()
        #expect(!newManager.needsAdminToken)
    }

    @Test func startFailureClearsTheConnectorManager() async throws {
        let address = try ServerAddress("http://down.test:8787")
        let store = InMemoryServerAddressStore(initial: address)
        let service = FakeTapsService()
        service.assistant.setFailBots()
        let app = AppModel(
            addressStore: store,
            mainChatStore: InMemoryMainChatStore(),
            makeService: { _ in service }
        )
        await app.launch()
        #expect(app.phase == .unavailable(.server(nil)))
        #expect(app.connectorManager == nil)
    }

    @Test func connectingToAnotherAddressReplacesTheProviderManager() async throws {
        let oldAddress = try ServerAddress("http://old.test:8787")
        let newAddress = try ServerAddress("http://new.test:8787")
        let store = InMemoryServerAddressStore(initial: oldAddress)
        let tokenStore = MemoryAdminTokenStore()
        tokenStore.save("new-token", for: newAddress)
        let (oldService, _, _) = readyService(botId: "b1", chatId: "main")
        let (newService, _, _) = readyService(botId: "b2", chatId: "main-2")
        let listing = ProviderListing(
            providers: [],
            canManageProviders: true,
            requiresAdminToken: true,
            commandProviders: [],
            supportsManagement: true
        )
        oldService.setProviderListing(listing)
        newService.setProviderListing(listing)
        let app = AppModel(
            addressStore: store,
            mainChatStore: InMemoryMainChatStore(),
            makeService: { address in
                if address.url.host == "old.test" {
                    return oldService
                }
                return newService
            },
            adminTokenStore: tokenStore
        )
        await app.launch()
        let oldManager = try #require(app.providerManager)
        await oldManager.load()
        #expect(oldManager.needsAdminToken)

        let result = await app.connect(to: newAddress.url.absoluteString)
        #expect(result == nil)
        let newManager = try #require(app.providerManager)
        #expect(newManager !== oldManager)
        await newManager.load()
        #expect(!newManager.needsAdminToken)
    }

    @Test func startFailureClearsTheProviderManager() async throws {
        let address = try ServerAddress("http://down.test:8787")
        let store = InMemoryServerAddressStore(initial: address)
        let service = FakeTapsService()
        service.assistant.setFailBots()
        let app = AppModel(
            addressStore: store,
            mainChatStore: InMemoryMainChatStore(),
            makeService: { _ in service }
        )
        await app.launch()
        #expect(app.phase == .unavailable(.server(nil)))
        #expect(app.providerManager == nil)
    }

    @Test func resumeReloadsTasksOnlyAfterTheyWereLoaded() async throws {
        let address = try ServerAddress("http://ready.test:8787")
        let store = InMemoryServerAddressStore(initial: address)
        let (service, _, _) = readyService()
        let firstTask = fixtureTask(id: "t1", status: .queued)
        let secondTask = fixtureTask(id: "t2", status: .running, created: 1700000010)
        service.setTasks([firstTask])
        let app = AppModel(
            addressStore: store,
            mainChatStore: InMemoryMainChatStore(),
            makeService: { _ in service }
        )
        await app.launch()
        guard let session = app.session else {
            Issue.record("Expected a session")
            return
        }
        #expect(!session.tasks.hasLoaded)
        await app.resume()
        #expect(service.taskListCalls.isEmpty)
        #expect(!session.tasks.hasLoaded)

        await session.tasks.load()
        #expect(session.tasks.hasLoaded)
        #expect(session.tasks.tasks == [firstTask])
        #expect(service.taskListCalls.count == 1)

        service.setTasks([secondTask])
        await app.resume()
        #expect(service.taskListCalls.count == 2)
        #expect(session.tasks.tasks == [secondTask])
    }

    @Test func navigationGuardUsesTheCurrentSessionPageEditor() async throws {
        let address = try ServerAddress("http://ready.test:8787")
        let store = InMemoryServerAddressStore(initial: address)
        let (service, _, _) = readyService()
        let app = AppModel(
            addressStore: store,
            mainChatStore: InMemoryMainChatStore(),
            makeService: { _ in service }
        )
        await app.launch()
        guard let session = app.session else {
            Issue.record("Expected a session")
            return
        }
        let record = fixturePageRecord(id: "p1", title: "Report", version: 1, content: "Body")
        session.pageEditor.begin(record)
        session.pageEditor.title = "Changed"
        #expect(session.pageEditor.hasChanges)

        app.navigation.select(.pages)
        #expect(app.navigation.section == .chat)
        #expect(app.navigation.isConfirmingLeave)
        app.navigation.cancelLeave()
        #expect(!app.navigation.isConfirmingLeave)

        app.navigation.select(.pages)
        app.navigation.confirmLeave()
        #expect(app.navigation.section == .pages)

        session.pageEditor.discard()
        app.navigation.select(.tasks)
        #expect(app.navigation.section == .tasks)
        #expect(!app.navigation.isConfirmingLeave)
    }
}
