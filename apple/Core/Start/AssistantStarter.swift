import Foundation

public protocol AssistantService: Sendable {
    func providers() async throws -> [Provider]
    func bots() async throws -> [Bot]
    func createBot(name: String, instructions: String, provider: String, model: String) async throws -> Bot
    func chats(botId: String?) async throws -> [Chat]
    func createChat(botId: String, title: String) async throws -> Chat
}

public struct Assistant: Equatable, Sendable {
    public let bot: Bot
    public let mainChat: Chat

    public init(bot: Bot, mainChat: Chat) {
        self.bot = bot
        self.mainChat = mainChat
    }
}

public enum StartResult: Equatable, Sendable {
    case ready(Assistant)
    case needsSetup(providers: [Provider])
}

public struct AssistantStarter: Sendable {
    private let address: ServerAddress
    private let service: any AssistantService
    private let store: any MainChatStore

    public init(address: ServerAddress, service: any AssistantService, store: any MainChatStore) {
        self.address = address
        self.service = service
        self.store = store
    }

    /// Finds the assistant and its main chat; makes the chat if it is missing.
    /// One app model owns a starter and makes one call at a time.
    public func start() async throws -> StartResult {
        let bots = try await service.bots()
        guard let first = bots.first else {
            let providers = try await service.providers()
            return .needsSetup(providers: providers)
        }
        let stored = store.choice(for: address)
        let bot = chooseBot(from: bots, stored: stored) ?? first
        let assistant = try await resolveMainChat(for: bot, stored: stored)
        return .ready(assistant)
    }

    /// Creates the assistant after `needsSetup`. Uses one that appeared in the
    /// meantime instead of making a second. Not called while `start()` runs.
    public func setUp(provider: String, model: String) async throws -> Assistant {
        let bots = try await service.bots()
        let stored = store.choice(for: address)
        let bot: Bot
        if let existing = chooseBot(from: bots, stored: stored) {
            bot = existing
        } else {
            let trimmedProvider = provider.trimmingCharacters(in: .whitespacesAndNewlines)
            let trimmedModel = model.trimmingCharacters(in: .whitespacesAndNewlines)
            bot = try await service.createBot(
                name: "Taps",
                instructions: "",
                provider: trimmedProvider,
                model: trimmedModel
            )
        }
        return try await resolveMainChat(for: bot, stored: stored)
    }

    private func chooseBot(from bots: [Bot], stored: MainChatChoice?) -> Bot? {
        if let stored, let match = bots.first(where: { $0.id == stored.botId }) {
            return match
        }
        return bots.first
    }

    private func resolveMainChat(for bot: Bot, stored: MainChatChoice?) async throws -> Assistant {
        let chats = try await service.chats(botId: bot.id)
        let storedChatID: String?
        if let stored, stored.botId == bot.id {
            storedChatID = stored.chatId
        } else {
            storedChatID = nil
        }
        let chat: Chat
        if let storedChatID, let match = chats.first(where: { $0.id == storedChatID }) {
            chat = match
        } else if let oldest = oldestChat(in: chats) {
            chat = oldest
        } else {
            chat = try await service.createChat(botId: bot.id, title: "Main chat")
        }
        let choice = MainChatChoice(botId: bot.id, chatId: chat.id)
        if stored != choice {
            store.save(choice, for: address)
        }
        return Assistant(bot: bot, mainChat: chat)
    }

    /// The main chat is made first, so every device picks the same one.
    private func oldestChat(in chats: [Chat]) -> Chat? {
        chats.min { lhs, rhs in
            if lhs.createdAt != rhs.createdAt {
                return lhs.createdAt < rhs.createdAt
            }
            return lhs.id < rhs.id
        }
    }
}

extension TapsClient: AssistantService {}
