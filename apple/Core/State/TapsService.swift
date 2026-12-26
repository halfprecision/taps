import Foundation

public protocol TapsService: AssistantService {
    func health() async throws -> ServerHealth
    func messages(chatId: String, limit: Int, before: Int?) async throws -> MessagePage
    func sendMessage(chatId: String, text: String) async throws -> TurnEventStream
    func updateBot(id: String, _ patch: BotPatch) async throws -> Bot
}

extension TapsClient: TapsService {}
