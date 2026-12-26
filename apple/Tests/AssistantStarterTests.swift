import Foundation
import Testing
@testable import TapsCore

private func makeBot(_ id: String, created: TimeInterval = 0) -> Bot {
    Bot(
        id: id,
        name: "Bot \(id)",
        instructions: "",
        provider: "local",
        model: "m1",
        createdAt: testDate(created),
        updatedAt: testDate(created)
    )
}

private func makeChat(
    _ id: String,
    botId: String,
    title: String = "Chat",
    created: TimeInterval
) -> Chat {
    Chat(
        id: id,
        botId: botId,
        title: title,
        createdAt: testDate(created),
        updatedAt: testDate(created)
    )
}

struct AssistantStarterTests {
    @Test func startWithoutBotsReturnsNeedsSetup() async throws {
        let address = try ServerAddress("http://example.test:8787")
        let providers = [Provider(id: "local"), Provider(id: "remote")]
        let service = FakeAssistantService(providers: providers)
        let store = InMemoryMainChatStore()
        let starter = AssistantStarter(address: address, service: service, store: store)

        let result = try await starter.start()
        #expect(result == .needsSetup(providers: providers))
        #expect(service.calls == [.bots, .providers])
        #expect(store.saveCount == 0)

        let emptyService = FakeAssistantService(providers: [])
        let emptyStore = InMemoryMainChatStore()
        let emptyStarter = AssistantStarter(address: address, service: emptyService, store: emptyStore)
        let emptyResult = try await emptyStarter.start()
        #expect(emptyResult == .needsSetup(providers: []))
        #expect(emptyStore.saveCount == 0)
    }

    @Test func startUsesStoredBotAndStoredChat() async throws {
        let address = try ServerAddress("http://example.test:8787")
        let b1 = makeBot("b1", created: 10)
        let b2 = makeBot("b2", created: 20)
        let cOld = makeChat("cOld", botId: "b2", created: 20)
        let cStored = makeChat("cStored", botId: "b2", created: 25)
        let cNew = makeChat("cNew", botId: "b2", created: 30)
        let service = FakeAssistantService(
            bots: [b1, b2],
            chats: ["b2": [cNew, cStored, cOld]]
        )
        let store = InMemoryMainChatStore()
        store.save(MainChatChoice(botId: "b2", chatId: "cStored"), for: address)
        let starter = AssistantStarter(address: address, service: service, store: store)

        let result = try await starter.start()
        #expect(result == .ready(Assistant(bot: b2, mainChat: cStored)))
        #expect(store.saveCount == 1)
        #expect(service.calls == [.bots, .chats(botId: "b2")])
    }

    @Test func startPicksFirstBotAndOldestChatThenSaves() async throws {
        let address = try ServerAddress("http://example.test:8787")
        let bOld = makeBot("bOld", created: 10)
        let bNew = makeBot("bNew", created: 20)
        let cRecent = makeChat("cRecent", botId: "bOld", created: 30)
        let cOld = makeChat("cOld", botId: "bOld", created: 10)
        let service = FakeAssistantService(
            bots: [bOld, bNew],
            chats: ["bOld": [cRecent, cOld]]
        )
        let store = InMemoryMainChatStore()
        let starter = AssistantStarter(address: address, service: service, store: store)

        let result = try await starter.start()
        #expect(result == .ready(Assistant(bot: bOld, mainChat: cOld)))
        #expect(store.saveCount == 1)
        #expect(store.savedChoices == [MainChatChoice(botId: "bOld", chatId: "cOld")])
        #expect(service.calls == [.bots, .chats(botId: "bOld")])
    }

    @Test func startBreaksOldestChatTiesBySmallestID() async throws {
        let address = try ServerAddress("http://example.test:8787")
        let bot = makeBot("b1", created: 10)
        let cB = makeChat("cB", botId: "b1", created: 10)
        let cA = makeChat("cA", botId: "b1", created: 10)
        let service = FakeAssistantService(bots: [bot], chats: ["b1": [cB, cA]])
        let store = InMemoryMainChatStore()
        let starter = AssistantStarter(address: address, service: service, store: store)

        let result = try await starter.start()
        #expect(result == .ready(Assistant(bot: bot, mainChat: cA)))
        #expect(store.savedChoices.last == MainChatChoice(botId: "b1", chatId: "cA"))
    }

    @Test func startIgnoresStoredChatWhenStoredBotIsGone() async throws {
        let address = try ServerAddress("http://example.test:8787")
        let bot = makeBot("b1", created: 10)
        let c1 = makeChat("c1", botId: "b1", created: 20)
        let c0 = makeChat("c0", botId: "b1", created: 10)
        let service = FakeAssistantService(bots: [bot], chats: ["b1": [c1, c0]])
        let store = InMemoryMainChatStore()
        store.save(MainChatChoice(botId: "gone", chatId: "c1"), for: address)
        let starter = AssistantStarter(address: address, service: service, store: store)

        let result = try await starter.start()
        #expect(result == .ready(Assistant(bot: bot, mainChat: c0)))
        #expect(store.saveCount == 2)
        #expect(store.savedChoices.last == MainChatChoice(botId: "b1", chatId: "c0"))
    }

    @Test func startPicksOldestChatWhenStoredChatIsGone() async throws {
        let address = try ServerAddress("http://example.test:8787")
        let bot = makeBot("b1", created: 10)
        let cRecent = makeChat("cRecent", botId: "b1", created: 20)
        let cOld = makeChat("cOld", botId: "b1", created: 10)
        let service = FakeAssistantService(
            bots: [bot],
            chats: ["b1": [cRecent, cOld]]
        )
        let store = InMemoryMainChatStore()
        store.save(MainChatChoice(botId: "b1", chatId: "gone"), for: address)
        let starter = AssistantStarter(address: address, service: service, store: store)

        let result = try await starter.start()
        #expect(result == .ready(Assistant(bot: bot, mainChat: cOld)))
        #expect(store.saveCount == 2)
        #expect(store.savedChoices.last == MainChatChoice(botId: "b1", chatId: "cOld"))
    }

    @Test func startCreatesMainChatWhenBotHasNoChats() async throws {
        let address = try ServerAddress("http://example.test:8787")
        let bot = makeBot("b1", created: 10)
        let service = FakeAssistantService(bots: [bot])
        let store = InMemoryMainChatStore()
        let starter = AssistantStarter(address: address, service: service, store: store)

        let result = try await starter.start()
        let assistant = Assistant(
            bot: bot,
            mainChat: Chat(
                id: "chat-1",
                botId: "b1",
                title: "Main chat",
                createdAt: testDate(101),
                updatedAt: testDate(101)
            )
        )
        #expect(result == .ready(assistant))
        #expect(service.calls == [
            .bots,
            .chats(botId: "b1"),
            .createChat(botId: "b1", title: "Main chat"),
        ])
        #expect(store.savedChoices == [MainChatChoice(botId: "b1", chatId: "chat-1")])
    }

    @Test func startPropagatesErrorsAndSavesNothing() async throws {
        let address = try ServerAddress("http://example.test:8787")

        let chatFailService = FakeAssistantService(bots: [makeBot("b1")])
        chatFailService.setFailChats()
        let chatFailStore = InMemoryMainChatStore()
        let chatFailStarter = AssistantStarter(
            address: address,
            service: chatFailService,
            store: chatFailStore
        )
        do {
            _ = try await chatFailStarter.start()
            Issue.record("Expected failure")
        } catch let error as FakeServiceError {
            #expect(error == .failed)
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
        #expect(chatFailStore.saveCount == 0)

        let createFailService = FakeAssistantService(bots: [makeBot("b1")])
        createFailService.setFailCreateChat()
        let createFailStore = InMemoryMainChatStore()
        let createFailStarter = AssistantStarter(
            address: address,
            service: createFailService,
            store: createFailStore
        )
        do {
            _ = try await createFailStarter.start()
            Issue.record("Expected failure")
        } catch let error as FakeServiceError {
            #expect(error == .failed)
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
        #expect(createFailStore.saveCount == 0)
        #expect(createFailService.calls == [
            .bots,
            .chats(botId: "b1"),
            .createChat(botId: "b1", title: "Main chat"),
        ])

        let providerFailService = FakeAssistantService()
        providerFailService.setFailProviders()
        let providerFailStore = InMemoryMainChatStore()
        let providerFailStarter = AssistantStarter(
            address: address,
            service: providerFailService,
            store: providerFailStore
        )
        do {
            _ = try await providerFailStarter.start()
            Issue.record("Expected failure")
        } catch let error as FakeServiceError {
            #expect(error == .failed)
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
        #expect(providerFailStore.saveCount == 0)

        let botsFailService = FakeAssistantService(bots: [makeBot("b1")])
        botsFailService.setFailBots()
        let botsFailStore = InMemoryMainChatStore()
        let botsFailStarter = AssistantStarter(
            address: address,
            service: botsFailService,
            store: botsFailStore
        )
        do {
            _ = try await botsFailStarter.start()
            Issue.record("Expected failure")
        } catch let error as FakeServiceError {
            #expect(error == .failed)
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
        #expect(botsFailStore.saveCount == 0)
    }

    @Test func setUpCreatesBotAndMainChat() async throws {
        let address = try ServerAddress("http://example.test:8787")
        let service = FakeAssistantService()
        let store = InMemoryMainChatStore()
        let starter = AssistantStarter(address: address, service: service, store: store)

        let assistant = try await starter.setUp(provider: "  local  ", model: " m1 ")
        let expectedBot = Bot(
            id: "bot-1",
            name: "Taps",
            instructions: "",
            provider: "local",
            model: "m1",
            createdAt: testDate(3001),
            updatedAt: testDate(3001)
        )
        let expectedChat = Chat(
            id: "chat-1",
            botId: "bot-1",
            title: "Main chat",
            createdAt: testDate(101),
            updatedAt: testDate(101)
        )
        #expect(assistant == Assistant(bot: expectedBot, mainChat: expectedChat))
        #expect(service.calls == [
            .bots,
            .createBot(name: "Taps", instructions: "", provider: "local", model: "m1"),
            .chats(botId: "bot-1"),
            .createChat(botId: "bot-1", title: "Main chat"),
        ])
        #expect(store.savedChoices == [MainChatChoice(botId: "bot-1", chatId: "chat-1")])
    }

    @Test func setUpUsesExistingBotWithoutCreatingOne() async throws {
        let address = try ServerAddress("http://example.test:8787")
        let bot = makeBot("b1", created: 10)
        let chat = makeChat("c1", botId: "b1", created: 10)
        let service = FakeAssistantService(bots: [bot], chats: ["b1": [chat]])
        let store = InMemoryMainChatStore()
        let starter = AssistantStarter(address: address, service: service, store: store)

        let assistant = try await starter.setUp(provider: "local", model: "m1")
        #expect(assistant == Assistant(bot: bot, mainChat: chat))
        #expect(service.calls == [.bots, .chats(botId: "b1")])
        #expect(store.savedChoices == [MainChatChoice(botId: "b1", chatId: "c1")])
    }

    @Test func setUpFinishesMainChatOnNextStartAfterChatFailure() async throws {
        let address = try ServerAddress("http://example.test:8787")
        let service = FakeAssistantService()
        let store = InMemoryMainChatStore()
        let starter = AssistantStarter(address: address, service: service, store: store)
        service.setFailCreateChat()

        do {
            _ = try await starter.setUp(provider: "local", model: "m1")
            Issue.record("Expected failure")
        } catch let error as FakeServiceError {
            #expect(error == .failed)
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
        #expect(service.currentBots.count == 1)
        #expect(store.saveCount == 0)
        #expect(service.calls == [
            .bots,
            .createBot(name: "Taps", instructions: "", provider: "local", model: "m1"),
            .chats(botId: "bot-1"),
            .createChat(botId: "bot-1", title: "Main chat"),
        ])

        service.setFailCreateChat(false)
        let result = try await starter.start()
        guard case .ready(let assistant) = result else {
            Issue.record("Expected ready")
            return
        }
        #expect(assistant.bot.id == "bot-1")
        #expect(assistant.mainChat.id == "chat-1")
        #expect(assistant.mainChat.title == "Main chat")
        #expect(service.currentBots.count == 1)
        #expect(store.saveCount == 1)
        #expect(store.savedChoices.last == MainChatChoice(botId: "bot-1", chatId: "chat-1"))
        let botCreations = service.calls.filter { call in
            if case .createBot = call {
                return true
            }
            return false
        }
        #expect(botCreations.count == 1)
    }

    @Test func userDefaultsStoreKeepsChoicesPerAddressAndIgnoresBadData() throws {
        let suite = "TapsTests.\(UUID().uuidString)"
        defer {
            UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
        }
        let store = UserDefaultsMainChatStore(suiteName: suite)
        let addressA = try ServerAddress("http://a.example.test:8787")
        let addressB = try ServerAddress("http://b.example.test:8787")
        let choiceA = MainChatChoice(botId: "b1", chatId: "c1")
        let choiceB = MainChatChoice(botId: "b2", chatId: "c2")

        #expect(store.choice(for: addressA) == nil)
        store.save(choiceA, for: addressA)
        store.save(choiceB, for: addressB)
        #expect(store.choice(for: addressA) == choiceA)
        #expect(store.choice(for: addressB) == choiceB)

        let defaults = try #require(UserDefaults(suiteName: suite))
        #expect(defaults.data(forKey: "mainChat." + addressA.url.absoluteString) != nil)
        defaults.set(Data("not json".utf8), forKey: "mainChat." + addressA.url.absoluteString)
        #expect(store.choice(for: addressA) == nil)
        #expect(store.choice(for: addressB) == choiceB)
    }
}
