import Foundation
import Synchronization
@testable import TapsCore

enum FakeServiceError: Error, Equatable, Sendable {
    case failed
}

final class FakeAssistantService: AssistantService {
    enum Call: Equatable, Sendable {
        case providers
        case bots
        case createBot(name: String, instructions: String, provider: String, model: String)
        case chats(botId: String?)
        case createChat(botId: String, title: String)
    }

    private struct State: Sendable {
        var providersList: [Provider]
        var botsList: [Bot]
        var chatsByBot: [String: [Chat]]
        var calls: [Call] = []
        var nextBotNumber = 1
        var nextChatNumber = 1
        var failCreateChat = false
        var failCreateBot = false
        var failChats = false
        var failProviders = false
        var failBots = false
    }

    private let state: Mutex<State>

    init(
        providers: [Provider] = [],
        bots: [Bot] = [],
        chats: [String: [Chat]] = [:]
    ) {
        self.state = Mutex(State(
            providersList: providers,
            botsList: bots,
            chatsByBot: chats
        ))
    }

    var calls: [Call] {
        state.withLock { $0.calls }
    }

    var currentBots: [Bot] {
        state.withLock { $0.botsList }
    }

    func currentChats(botId: String) -> [Chat] {
        state.withLock { $0.chatsByBot[botId] ?? [] }
    }

    func setFailCreateChat(_ fail: Bool = true) {
        state.withLock { $0.failCreateChat = fail }
    }

    func setFailCreateBot(_ fail: Bool = true) {
        state.withLock { $0.failCreateBot = fail }
    }

    func setFailChats(_ fail: Bool = true) {
        state.withLock { $0.failChats = fail }
    }

    func setFailProviders(_ fail: Bool = true) {
        state.withLock { $0.failProviders = fail }
    }

    func setFailBots(_ fail: Bool = true) {
        state.withLock { $0.failBots = fail }
    }

    func providers() async throws -> [Provider] {
        let outcome = state.withLock { state -> Result<[Provider], FakeServiceError> in
            state.calls.append(.providers)
            if state.failProviders {
                return .failure(.failed)
            }
            return .success(state.providersList)
        }
        return try outcome.get()
    }

    func bots() async throws -> [Bot] {
        let outcome = state.withLock { state -> Result<[Bot], FakeServiceError> in
            state.calls.append(.bots)
            if state.failBots {
                return .failure(.failed)
            }
            return .success(state.botsList)
        }
        return try outcome.get()
    }

    func createBot(name: String, instructions: String, provider: String, model: String) async throws -> Bot {
        let outcome = state.withLock { state -> Result<Bot, FakeServiceError> in
            state.calls.append(.createBot(
                name: name,
                instructions: instructions,
                provider: provider,
                model: model
            ))
            if state.failCreateBot {
                return .failure(.failed)
            }
            let number = state.nextBotNumber
            state.nextBotNumber += 1
            let date = testDate(3000 + Double(number))
            let bot = Bot(
                id: "bot-\(number)",
                name: name,
                instructions: instructions,
                provider: provider,
                model: model,
                createdAt: date,
                updatedAt: date
            )
            state.botsList.append(bot)
            return .success(bot)
        }
        return try outcome.get()
    }

    func chats(botId: String?) async throws -> [Chat] {
        let outcome = state.withLock { state -> Result<[Chat], FakeServiceError> in
            state.calls.append(.chats(botId: botId))
            if state.failChats {
                return .failure(.failed)
            }
            return .success(botId.flatMap { state.chatsByBot[$0] } ?? [])
        }
        return try outcome.get()
    }

    func createChat(botId: String, title: String) async throws -> Chat {
        let outcome = state.withLock { state -> Result<Chat, FakeServiceError> in
            state.calls.append(.createChat(botId: botId, title: title))
            if state.failCreateChat {
                return .failure(.failed)
            }
            let number = state.nextChatNumber
            state.nextChatNumber += 1
            let date = testDate(100 + Double(number))
            let chat = Chat(
                id: "chat-\(number)",
                botId: botId,
                title: title,
                createdAt: date,
                updatedAt: date
            )
            state.chatsByBot[botId, default: []].append(chat)
            return .success(chat)
        }
        return try outcome.get()
    }
}

final class InMemoryMainChatStore: MainChatStore {
    private struct State: Sendable {
        var choices: [ServerAddress: MainChatChoice] = [:]
        var saves: [MainChatChoice] = []
    }

    private let state = Mutex(State())

    var saveCount: Int {
        state.withLock { $0.saves.count }
    }

    var savedChoices: [MainChatChoice] {
        state.withLock { $0.saves }
    }

    func choice(for address: ServerAddress) -> MainChatChoice? {
        state.withLock { $0.choices[address] }
    }

    func save(_ choice: MainChatChoice, for address: ServerAddress) {
        state.withLock { state in
            state.choices[address] = choice
            state.saves.append(choice)
        }
    }
}
