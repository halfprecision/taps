import Foundation

public protocol TapsService: AssistantService {
    func health() async throws -> ServerHealth
    func search(
        query: String,
        types: [SearchResultType]?,
        limit: Int?,
        adminToken: String?
    ) async throws -> SearchResponse
    func messages(chatId: String, limit: Int, before: Int?) async throws -> MessagePage
    func sendMessage(chatId: String, text: String, attachmentIds: [String]) async throws -> TurnEventStream
    func cancelTurn(id: String) async throws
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
    func detectedProviders() async throws -> [DetectedProvider]
    func checkProvider(_ check: ProviderCheck, adminToken: String?) async throws -> ProviderCheckReply
    func webSearchSettings(adminToken: String?) async throws -> WebSearchConfigResponse
    func updateWebSearchSettings(
        _ patch: WebSearchSettingsPatch,
        adminToken: String?
    ) async throws -> WebSearchConfigResponse
    func listPages(botId: String?, chatId: String?, query: String?, limit: Int?) async throws -> [PageListItem]
    func getPage(id: String) async throws -> PageRecord
    func createPage(_ page: PageCreate) async throws -> PageRecord
    func updatePage(id: String, _ patch: PageUpdate) async throws -> PageRecord
    func deletePage(id: String) async throws
    func listPageRevisions(pageId: String, limit: Int?, before: Int?) async throws -> [PageRevisionListItem]
    func getPageRevision(pageId: String, version: Int) async throws -> PageRevision
    func createProvider(_ provider: ProviderCreate, adminToken: String?) async throws -> Provider
    func updateProvider(id: String, _ patch: ProviderPatch, adminToken: String?) async throws -> Provider
    func deleteProvider(id: String, adminToken: String?) async throws
    func listTasks(botId: String?, status: TaskStatus?, limit: Int?) async throws -> [TaskListItem]
    func getTask(id: String) async throws -> TaskDetail
    func createTask(botId: String, title: String, prompt: String, chatId: String?) async throws -> TaskRecord
    func cancelTask(id: String) async throws -> TaskRecord
    func deleteTask(id: String) async throws
    func streamTaskEvents(id: String) async throws -> TaskEventStream
    func streamAllTaskEvents(botId: String?) async throws -> TaskEventStream
    func listApprovals(botId: String?, status: ApprovalStatus?, limit: Int?) async throws -> [Approval]
    func answerApproval(id: String, _ answer: ApprovalAnswer) async throws -> Approval
    func listRoutines(botId: String?, limit: Int?) async throws -> [Routine]
    func getRoutine(id: String) async throws -> Routine
    func createRoutine(_ routine: RoutineCreate) async throws -> Routine
    func updateRoutine(id: String, _ patch: RoutinePatch) async throws -> Routine
    func deleteRoutine(id: String) async throws
    func runRoutine(id: String) async throws -> TaskRecord
    func listRoutineRuns(id: String, limit: Int?) async throws -> [RoutineRun]
    func listMemories(
        botId: String?,
        scope: String?,
        status: MemoryStatus?,
        confidence: MemoryConfidence?,
        path: String?,
        query: String?,
        includeExpired: Bool?,
        limit: Int?,
        adminToken: String?
    ) async throws -> [MemoryRecord]
    func getMemory(id: String, botId: String?, adminToken: String?) async throws -> MemoryRecord
    func createMemory(_ memory: MemoryCreate, adminToken: String?) async throws -> MemoryRecord
    func updateMemory(
        id: String,
        botId: String?,
        _ patch: MemoryPatch,
        adminToken: String?
    ) async throws -> MemoryRecord
    func confirmMemory(id: String, botId: String?, adminToken: String?) async throws -> MemoryRecord
    func archiveMemory(id: String, botId: String?, adminToken: String?) async throws -> MemoryRecord
    func restoreMemory(id: String, botId: String?, adminToken: String?) async throws -> MemoryRecord
    func deleteMemory(id: String, botId: String?, adminToken: String?) async throws
    func memorySettings(botId: String?, adminToken: String?) async throws -> MemorySettings
    func updateMemorySettings(
        botId: String?,
        _ patch: MemorySettingsPatch,
        adminToken: String?
    ) async throws -> MemorySettings
    func exportMemories(
        botId: String?,
        includeArchived: Bool,
        includeShared: Bool,
        adminToken: String?
    ) async throws -> Data
}

public extension TapsService {
    func cancelTurn(id: String) async throws {}

    func search(
        query: String,
        types: [SearchResultType]? = nil,
        limit: Int? = nil,
        adminToken: String? = nil
    ) async throws -> SearchResponse {
        try await search(query: query, types: types, limit: limit, adminToken: adminToken)
    }
}

extension TapsClient: TapsService {}
