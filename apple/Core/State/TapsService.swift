import Foundation

public protocol TapsService: AssistantService {
    func health() async throws -> ServerHealth
    func messages(chatId: String, limit: Int, before: Int?) async throws -> MessagePage
    func sendMessage(chatId: String, text: String, attachmentIds: [String]) async throws -> TurnEventStream
    func uploadAttachment(
        filename: String,
        mimeType: String,
        data: Data,
        chatId: String?
    ) async throws -> Attachment
    func downloadAttachment(id: String) async throws -> Data
    func deleteAttachment(id: String) async throws
    func updateBot(id: String, _ patch: BotPatch) async throws -> Bot
    func listConnectors() async throws -> ConnectorListing
    func createConnector(_ connector: ConnectorCreate, adminToken: String?) async throws -> Connector
    func updateConnector(id: String, _ patch: ConnectorPatch, adminToken: String?) async throws -> Connector
    func deleteConnector(id: String, adminToken: String?) async throws
    func refreshConnector(id: String, adminToken: String?) async throws -> Connector
    func providerListing() async throws -> ProviderListing
    func createProvider(_ provider: ProviderCreate, adminToken: String?) async throws -> Provider
    func updateProvider(id: String, _ patch: ProviderPatch, adminToken: String?) async throws -> Provider
    func deleteProvider(id: String, adminToken: String?) async throws
}

extension TapsClient: TapsService {}
