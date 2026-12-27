import Foundation
import Synchronization
@testable import TapsCore

enum StreamPlan: Sendable {
    case stream(StreamingResponse)
    case failure(TapsClientError)
}

struct MessageCall: Equatable, Sendable {
    let chatId: String
    let limit: Int
    let before: Int?
}

struct SendCall: Equatable, Sendable {
    let chatId: String
    let text: String
    let attachmentIds: [String]

    init(chatId: String, text: String, attachmentIds: [String] = []) {
        self.chatId = chatId
        self.text = text
        self.attachmentIds = attachmentIds
    }
}

struct UploadCall: Equatable, Sendable {
    let filename: String
    let mimeType: String
    let data: Data
    let chatId: String?
}

struct BotUpdate: Equatable, Sendable {
    let id: String
    let patch: BotPatch
}

struct ProviderCreateCall: Equatable, Sendable {
    let provider: ProviderCreate
    let adminToken: String?
}

struct ProviderUpdateCall: Equatable, Sendable {
    let id: String
    let patch: ProviderPatch
    let adminToken: String?
}

struct ProviderDeleteCall: Equatable, Sendable {
    let id: String
    let adminToken: String?
}

struct ProviderCheckCall: Equatable, Sendable {
    let check: ProviderCheck
    let adminToken: String?
}

struct WebSearchSettingsUpdateCall: Equatable, Sendable {
    let patch: WebSearchSettingsPatch
    let adminToken: String?
}

struct TaskListCall: Equatable, Sendable {
    let botId: String?
    let status: TaskStatus?
    let limit: Int?
}

struct TaskCreateCall: Equatable, Sendable {
    let botId: String
    let title: String
    let prompt: String
    let chatId: String?
}

struct SearchCall: Equatable, Sendable {
    let query: String
    let types: [SearchResultType]?
    let limit: Int?
    let adminToken: String?
}

typealias SearchHandler = @Sendable (
    String,
    [SearchResultType]?,
    Int?,
    String?
) async throws -> SearchResponse

enum TaskServiceCall: Equatable, Sendable {
    case list(botId: String?, status: TaskStatus?, limit: Int?)
    case get(id: String)
    case create(botId: String, title: String, prompt: String, chatId: String?)
    case cancel(id: String)
    case delete(id: String)
    case streamTask(id: String)
    case streamAll(botId: String?)
}

final class AsyncGate: Sendable {
    private struct State: Sendable {
        var isOpen = false
        var waiters: [AsyncStream<Void>.Continuation] = []
    }

    private let state = Mutex(State())

    func open() {
        let waiters = state.withLock { state -> [AsyncStream<Void>.Continuation] in
            state.isOpen = true
            let existing = state.waiters
            state.waiters.removeAll()
            return existing
        }
        for waiter in waiters {
            waiter.yield(())
            waiter.finish()
        }
    }

    func wait() async {
        if Task.isCancelled {
            return
        }
        let pair = AsyncStream<Void>.makeStream()
        let stream = pair.stream
        let continuation = pair.continuation
        let alreadyOpen = state.withLock { state -> Bool in
            if state.isOpen {
                return true
            }
            state.waiters.append(continuation)
            return false
        }
        if alreadyOpen {
            continuation.finish()
            return
        }
        await withTaskCancellationHandler {
            for await _ in stream {
                break
            }
        } onCancel: {
            continuation.finish()
        }
    }
}

final class FakeTapsService: TapsService {
    let connectors = FakeConnectorStore()
    let approvals = FakeApprovalStore()
    let assistant: FakeAssistantService
    let pageStore = FakePageStore()
    let routineStore = FakeRoutineStore()
    let memoryStore = FakeMemoryStore()

    private struct ExtraState: Sendable {
        var health = ServerHealth(status: "ok", version: "0.1.0", uptimeSeconds: 1)
        var healthError: TapsClientError?
        var healthGate: AsyncGate?
        var healthCalls = 0
        var messagesHandler: (@Sendable (String, Int, Int?) async throws -> MessagePage)?
        var messagesGate: AsyncGate?
        var messageCalls: [MessageCall] = []
        var streamPlans: [StreamPlan] = []
        var sendGate: AsyncGate?
        var sendCalls: [SendCall] = []
        var cancelTurnCalls: [String] = []
        var uploadCalls: [UploadCall] = []
        var uploadErrors: [TapsClientError?] = []
        var uploadGate: AsyncGate?
        var nextUploadNumber = 1
        var downloadData: [String: Data] = [:]
        var downloadCalls: [String] = []
        var deletedAttachments: [String] = []
        var deleteAttachmentError: TapsClientError?
        var updateCalls: [BotUpdate] = []
        var updateError: TapsClientError?
        var updateGate: AsyncGate?
        var botsGate: AsyncGate?
        var botEntryCount = 0
        var createChatGate: AsyncGate?
        var createChatEntries = 0
        var updatedBots: [String: Bot] = [:]
        var providerListingValue: ProviderListing?
        var providerListingError: TapsClientError?
        var providerListingGate: AsyncGate?
        var providerListingCallCount = 0
        var createProviderCalls: [ProviderCreateCall] = []
        var updateProviderCalls: [ProviderUpdateCall] = []
        var deleteProviderCalls: [ProviderDeleteCall] = []
        var createProviderError: TapsClientError?
        var updateProviderError: TapsClientError?
        var deleteProviderError: TapsClientError?
        var createProviderGate: AsyncGate?
        var updateProviderGate: AsyncGate?
        var detectedProvidersValue: [DetectedProvider] = []
        var detectedProvidersQueue: [[DetectedProvider]] = []
        var detectedProvidersError: TapsClientError?
        var detectedProvidersGate: AsyncGate?
        var detectedProviderCallCount = 0
        var checkProviderReplies: [ProviderCheckReply] = []
        var checkProviderDefault: ProviderCheckReply?
        var checkProviderError: TapsClientError?
        var checkProviderGate: AsyncGate?
        var checkProviderCalls: [ProviderCheckCall] = []
        var searchHandler: SearchHandler?
        var searchResponse: SearchResponse?
        var searchError: TapsClientError?
        var searchGate: AsyncGate?
        var searchCalls: [SearchCall] = []
        var webSearchSettingsValue: WebSearchConfigResponse?
        var webSearchSettingsError: TapsClientError?
        var webSearchSettingsGate: AsyncGate?
        var webSearchSettingsCalls: [String?] = []
        var webSearchSettingsUpdateResult: WebSearchConfigResponse?
        var webSearchSettingsUpdateError: TapsClientError?
        var webSearchSettingsUpdateGate: AsyncGate?
        var webSearchSettingsUpdates: [WebSearchSettingsUpdateCall] = []
    }

    private struct TaskState: Sendable {
        var listValue: [TaskListItem] = []
        var listError: TapsClientError?
        var listHandler: (@Sendable (String?, TaskStatus?, Int?) async throws -> [TaskListItem])?
        var listGate: AsyncGate?
        var detailValue: TaskDetail?
        var detailError: TapsClientError?
        var detailHandler: (@Sendable (String) async throws -> TaskDetail)?
        var detailGate: AsyncGate?
        var createValue: TaskRecord?
        var createError: TapsClientError?
        var createHandler: (@Sendable (String, String, String, String?) async throws -> TaskRecord)?
        var createGate: AsyncGate?
        var cancelValue: TaskRecord?
        var cancelError: TapsClientError?
        var cancelHandler: (@Sendable (String) async throws -> TaskRecord)?
        var cancelGate: AsyncGate?
        var deleteError: TapsClientError?
        var deleteHandler: (@Sendable (String) async throws -> Void)?
        var deleteGate: AsyncGate?
        var taskStreamPlans: [StreamPlan] = []
        var taskStreamGate: AsyncGate?
        var allTaskStreamPlans: [StreamPlan] = []
        var allTaskStreamGate: AsyncGate?
        var calls: [TaskServiceCall] = []
        var cancelCalls: [String] = []
    }

    private let extra = Mutex(ExtraState())
    private let taskExtra = Mutex(TaskState())

    init(
        providers: [Provider] = [],
        bots: [Bot] = [],
        chats: [String: [Chat]] = [:]
    ) {
        self.assistant = FakeAssistantService(providers: providers, bots: bots, chats: chats)
    }

    var healthCalls: Int {
        extra.withLock { $0.healthCalls }
    }

    var searchCalls: [SearchCall] {
        extra.withLock { $0.searchCalls }
    }

    var webSearchSettingsCalls: [String?] {
        extra.withLock { $0.webSearchSettingsCalls }
    }

    var webSearchSettingsUpdates: [WebSearchSettingsUpdateCall] {
        extra.withLock { $0.webSearchSettingsUpdates }
    }

    var updateWebSearchSettingsCalls: [WebSearchSettingsUpdateCall] {
        webSearchSettingsUpdates
    }

    var messageCalls: [MessageCall] {
        extra.withLock { $0.messageCalls }
    }

    var sendCalls: [SendCall] {
        extra.withLock { $0.sendCalls }
    }

    var cancelTurnCalls: [String] {
        extra.withLock { $0.cancelTurnCalls }
    }

    var uploadCalls: [UploadCall] {
        extra.withLock { $0.uploadCalls }
    }

    var downloadCalls: [String] {
        extra.withLock { $0.downloadCalls }
    }

    var deletedAttachments: [String] {
        extra.withLock { $0.deletedAttachments }
    }

    var updateCalls: [BotUpdate] {
        extra.withLock { $0.updateCalls }
    }

    var botEntryCount: Int {
        extra.withLock { $0.botEntryCount }
    }

    var createChatEntries: Int {
        extra.withLock { $0.createChatEntries }
    }

    var providerListingCalls: Int {
        extra.withLock { $0.providerListingCallCount }
    }

    var createProviderCalls: [ProviderCreateCall] {
        extra.withLock { $0.createProviderCalls }
    }

    var updateProviderCalls: [ProviderUpdateCall] {
        extra.withLock { $0.updateProviderCalls }
    }

    var deleteProviderCalls: [ProviderDeleteCall] {
        extra.withLock { $0.deleteProviderCalls }
    }

    var detectedProviderCalls: Int {
        extra.withLock { $0.detectedProviderCallCount }
    }

    var checkProviderCalls: [ProviderCheckCall] {
        extra.withLock { $0.checkProviderCalls }
    }

    func setHealth(_ health: ServerHealth) {
        extra.withLock { $0.health = health }
    }

    func setHealthError(_ error: TapsClientError?) {
        extra.withLock { $0.healthError = error }
    }

    func setHealthGate(_ gate: AsyncGate?) {
        extra.withLock { $0.healthGate = gate }
    }

    func setMessagesHandler(
        _ handler: (@Sendable (String, Int, Int?) async throws -> MessagePage)?
    ) {
        extra.withLock { $0.messagesHandler = handler }
    }

    func setMessagesGate(_ gate: AsyncGate?) {
        extra.withLock { $0.messagesGate = gate }
    }

    func enqueueStream(_ plan: StreamPlan) {
        extra.withLock { $0.streamPlans.append(plan) }
    }

    func setSendGate(_ gate: AsyncGate?) {
        extra.withLock { $0.sendGate = gate }
    }

    func enqueueUploadError(_ error: TapsClientError?) {
        extra.withLock { $0.uploadErrors.append(error) }
    }

    func setUploadGate(_ gate: AsyncGate?) {
        extra.withLock { $0.uploadGate = gate }
    }

    func setDownloadData(_ data: Data, for id: String) {
        extra.withLock { $0.downloadData[id] = data }
    }

    func setDeleteAttachmentError(_ error: TapsClientError?) {
        extra.withLock { $0.deleteAttachmentError = error }
    }

    func setUpdateError(_ error: TapsClientError?) {
        extra.withLock { $0.updateError = error }
    }

    func setUpdateGate(_ gate: AsyncGate?) {
        extra.withLock { $0.updateGate = gate }
    }

    func setBotsGate(_ gate: AsyncGate?) {
        extra.withLock { $0.botsGate = gate }
    }

    func setCreateChatGate(_ gate: AsyncGate?) {
        extra.withLock { $0.createChatGate = gate }
    }

    func setProviderListing(_ listing: ProviderListing?) {
        extra.withLock { $0.providerListingValue = listing }
    }

    func setProviderListingError(_ error: TapsClientError?) {
        extra.withLock { $0.providerListingError = error }
    }

    func setProviderListingGate(_ gate: AsyncGate?) {
        extra.withLock { $0.providerListingGate = gate }
    }

    func setCreateProviderError(_ error: TapsClientError?) {
        extra.withLock { $0.createProviderError = error }
    }

    func setUpdateProviderError(_ error: TapsClientError?) {
        extra.withLock { $0.updateProviderError = error }
    }

    func setDeleteProviderError(_ error: TapsClientError?) {
        extra.withLock { $0.deleteProviderError = error }
    }

    func setCreateProviderGate(_ gate: AsyncGate?) {
        extra.withLock { $0.createProviderGate = gate }
    }

    func setUpdateProviderGate(_ gate: AsyncGate?) {
        extra.withLock { $0.updateProviderGate = gate }
    }

    func setDetectedProviders(_ detected: [DetectedProvider]) {
        extra.withLock { $0.detectedProvidersValue = detected }
    }

    func enqueueDetectedProviders(_ detected: [DetectedProvider]) {
        extra.withLock { $0.detectedProvidersQueue.append(detected) }
    }

    func setDetectedProvidersError(_ error: TapsClientError?) {
        extra.withLock { $0.detectedProvidersError = error }
    }

    func setDetectedProvidersGate(_ gate: AsyncGate?) {
        extra.withLock { $0.detectedProvidersGate = gate }
    }

    func enqueueCheckReply(_ reply: ProviderCheckReply) {
        extra.withLock { $0.checkProviderReplies.append(reply) }
    }

    func setCheckReply(_ reply: ProviderCheckReply?) {
        extra.withLock { $0.checkProviderDefault = reply }
    }

    func setCheckProviderError(_ error: TapsClientError?) {
        extra.withLock { $0.checkProviderError = error }
    }

    func setCheckProviderGate(_ gate: AsyncGate?) {
        extra.withLock { $0.checkProviderGate = gate }
    }

    func setSearchResponse(_ response: SearchResponse?) {
        extra.withLock { $0.searchResponse = response }
    }

    func setSearchResults(_ results: [SearchResult], query: String = "") {
        extra.withLock { $0.searchResponse = SearchResponse(query: query, results: results) }
    }

    func setSearchError(_ error: TapsClientError?) {
        extra.withLock { $0.searchError = error }
    }

    func setSearchGate(_ gate: AsyncGate?) {
        extra.withLock { $0.searchGate = gate }
    }

    func setSearchHandler(_ handler: SearchHandler?) {
        extra.withLock { $0.searchHandler = handler }
    }

    func setWebSearchSettings(_ response: WebSearchConfigResponse?) {
        extra.withLock { $0.webSearchSettingsValue = response }
    }

    func setWebSearchSettingsError(_ error: TapsClientError?) {
        extra.withLock { $0.webSearchSettingsError = error }
    }

    func setWebSearchSettingsGate(_ gate: AsyncGate?) {
        extra.withLock { $0.webSearchSettingsGate = gate }
    }

    func setUpdateWebSearchSettingsResult(_ response: WebSearchConfigResponse?) {
        extra.withLock { $0.webSearchSettingsUpdateResult = response }
    }

    func setUpdateWebSearchSettingsError(_ error: TapsClientError?) {
        extra.withLock { $0.webSearchSettingsUpdateError = error }
    }

    func setUpdateWebSearchSettingsGate(_ gate: AsyncGate?) {
        extra.withLock { $0.webSearchSettingsUpdateGate = gate }
    }

    func webSearchSettings(adminToken: String? = nil) async throws -> WebSearchConfigResponse {
        let outcome = extra.withLock { state -> (WebSearchConfigResponse?, TapsClientError?, AsyncGate?) in
            state.webSearchSettingsCalls.append(adminToken)
            return (state.webSearchSettingsValue, state.webSearchSettingsError, state.webSearchSettingsGate)
        }
        if let gate = outcome.2 {
            await gate.wait()
        }
        if Task.isCancelled {
            throw CancellationError()
        }
        if let error = outcome.1 {
            throw error
        }
        return outcome.0 ?? WebSearchConfigResponse()
    }

    func updateWebSearchSettings(
        _ patch: WebSearchSettingsPatch,
        adminToken: String? = nil
    ) async throws -> WebSearchConfigResponse {
        let outcome = extra.withLock {
            state -> (WebSearchConfigResponse?, TapsClientError?, AsyncGate?, WebSearchConfigResponse?) in
            state.webSearchSettingsUpdates.append(
                WebSearchSettingsUpdateCall(patch: patch, adminToken: adminToken)
            )
            return (
                state.webSearchSettingsUpdateResult,
                state.webSearchSettingsUpdateError,
                state.webSearchSettingsUpdateGate,
                state.webSearchSettingsValue
            )
        }
        if let gate = outcome.2 {
            await gate.wait()
        }
        if Task.isCancelled {
            throw CancellationError()
        }
        if let error = outcome.1 {
            throw error
        }
        if let result = outcome.0 {
            return result
        }
        let updated = Self.applying(patch, to: outcome.3 ?? WebSearchConfigResponse())
        extra.withLock { $0.webSearchSettingsValue = updated }
        return updated
    }

    func search(
        query: String,
        types: [SearchResultType]? = nil,
        limit: Int? = nil,
        adminToken: String? = nil
    ) async throws -> SearchResponse {
        let outcome = extra.withLock { state -> (AsyncGate?, SearchHandler?, SearchResponse?, TapsClientError?) in
            state.searchCalls.append(
                SearchCall(query: query, types: types, limit: limit, adminToken: adminToken)
            )
            return (state.searchGate, state.searchHandler, state.searchResponse, state.searchError)
        }
        if let gate = outcome.0 {
            await gate.wait()
        }
        if Task.isCancelled {
            throw CancellationError()
        }
        if let handler = outcome.1 {
            return try await handler(query, types, limit, adminToken)
        }
        if let error = outcome.3 {
            throw error
        }
        if let response = outcome.2 {
            return response
        }
        return SearchResponse(query: query, results: [])
    }

    func providers() async throws -> [Provider] {
        try await assistant.providers()
    }

    func bots() async throws -> [Bot] {
        let gate = extra.withLock { state -> AsyncGate? in
            state.botEntryCount += 1
            return state.botsGate
        }
        if let gate {
            await gate.wait()
        }
        if Task.isCancelled {
            throw CancellationError()
        }
        return try await assistant.bots()
    }

    func createBot(name: String, instructions: String, provider: String, model: String) async throws -> Bot {
        try await assistant.createBot(
            name: name,
            instructions: instructions,
            provider: provider,
            model: model
        )
    }

    func chats(botId: String?) async throws -> [Chat] {
        try await assistant.chats(botId: botId)
    }

    func createChat(botId: String, title: String) async throws -> Chat {
        let gate = extra.withLock { state -> AsyncGate? in
            state.createChatEntries += 1
            return state.createChatGate
        }
        if let gate {
            await gate.wait()
        }
        return try await assistant.createChat(botId: botId, title: title)
    }

    func health() async throws -> ServerHealth {
        let gate = extra.withLock { state -> AsyncGate? in
            state.healthCalls += 1
            return state.healthGate
        }
        if let gate {
            await gate.wait()
        }
        if Task.isCancelled {
            throw CancellationError()
        }
        let outcome = extra.withLock { state -> Result<ServerHealth, TapsClientError> in
            if let error = state.healthError {
                return .failure(error)
            }
            return .success(state.health)
        }
        return try outcome.get()
    }

    func messages(chatId: String, limit: Int, before: Int?) async throws -> MessagePage {
        let (gate, handler) = extra.withLock { state -> (AsyncGate?, (@Sendable (String, Int, Int?) async throws -> MessagePage)?) in
            state.messageCalls.append(MessageCall(chatId: chatId, limit: limit, before: before))
            return (state.messagesGate, state.messagesHandler)
        }
        if let gate {
            await gate.wait()
        }
        if Task.isCancelled {
            throw CancellationError()
        }
        guard let handler else {
            return MessagePage(messages: [], nextBefore: nil)
        }
        return try await handler(chatId, limit, before)
    }

    func sendMessage(
        chatId: String,
        text: String,
        attachmentIds: [String]
    ) async throws -> TurnEventStream {
        let gate = extra.withLock { state -> AsyncGate? in
            state.sendCalls.append(SendCall(
                chatId: chatId,
                text: text,
                attachmentIds: attachmentIds
            ))
            return state.sendGate
        }
        if let gate {
            await gate.wait()
        }
        if Task.isCancelled {
            throw CancellationError()
        }
        let plan = extra.withLock { state -> StreamPlan in
            if state.streamPlans.isEmpty {
                return .failure(.invalidResponse("No stream scripted."))
            }
            return state.streamPlans.removeFirst()
        }
        switch plan {
        case .stream(let response):
            return TurnEventStream(response)
        case .failure(let error):
            throw error
        }
    }

    func cancelTurn(id: String) async throws {
        extra.withLock { $0.cancelTurnCalls.append(id) }
    }

    func uploadAttachment(
        filename: String,
        mimeType: String,
        data: Data,
        chatId: String?
    ) async throws -> Attachment {
        let (gate, error) = extra.withLock { state -> (AsyncGate?, TapsClientError?) in
            state.uploadCalls.append(UploadCall(
                filename: filename,
                mimeType: mimeType,
                data: data,
                chatId: chatId
            ))
            let scripted: TapsClientError?
            if state.uploadErrors.isEmpty {
                scripted = nil
            } else {
                scripted = state.uploadErrors.removeFirst()
            }
            return (state.uploadGate, scripted)
        }
        if let gate {
            await gate.wait()
        }
        if Task.isCancelled {
            throw CancellationError()
        }
        if let error {
            throw error
        }
        return extra.withLock { state in
            let id = "a\(state.nextUploadNumber)"
            state.nextUploadNumber += 1
            return Attachment(
                id: id,
                chatId: chatId,
                messageId: nil,
                filename: filename,
                mimeType: mimeType,
                sizeBytes: data.count,
                sha256: String(repeating: "0", count: 64),
                createdAt: testDate(1000)
            )
        }
    }

    func downloadAttachment(id: String) async throws -> Data {
        let data = extra.withLock { state -> Data? in
            state.downloadCalls.append(id)
            return state.downloadData[id]
        }
        if Task.isCancelled {
            throw CancellationError()
        }
        guard let data else {
            throw TapsClientError.server(status: 404, code: "not_found", message: "Not found.")
        }
        return data
    }

    func deleteAttachment(id: String) async throws {
        let error = extra.withLock { state -> TapsClientError? in
            state.deletedAttachments.append(id)
            return state.deleteAttachmentError
        }
        if Task.isCancelled {
            throw CancellationError()
        }
        if let error {
            throw error
        }
    }

    func updateBot(id: String, _ patch: BotPatch) async throws -> Bot {
        let gate = extra.withLock { state -> AsyncGate? in
            state.updateCalls.append(BotUpdate(id: id, patch: patch))
            return state.updateGate
        }
        if let gate {
            await gate.wait()
        }
        if Task.isCancelled {
            throw CancellationError()
        }
        let error = extra.withLock { $0.updateError }
        if let error {
            throw error
        }
        let override = extra.withLock { $0.updatedBots[id] }
        let existing: Bot?
        if let override {
            existing = override
        } else {
            let bots = try await assistant.bots()
            existing = bots.first(where: { $0.id == id })
        }
        guard let existing else {
            throw TapsClientError.server(status: 404, code: "not_found", message: nil)
        }
        let updated = Bot(
            id: existing.id,
            name: patch.name ?? existing.name,
            instructions: patch.instructions ?? existing.instructions,
            provider: patch.provider ?? existing.provider,
            model: patch.model ?? existing.model,
            createdAt: existing.createdAt,
            updatedAt: testDate(9999)
        )
        extra.withLock { $0.updatedBots[id] = updated }
        return updated
    }

    func providerListing() async throws -> ProviderListing {
        let outcome = extra.withLock { state -> (ProviderListing?, TapsClientError?, AsyncGate?) in
            state.providerListingCallCount += 1
            return (state.providerListingValue, state.providerListingError, state.providerListingGate)
        }
        if let gate = outcome.2 {
            await gate.wait()
        }
        if Task.isCancelled {
            throw CancellationError()
        }
        if let error = outcome.1 {
            throw error
        }
        if let listing = outcome.0 {
            return listing
        }
        let providers = try await assistant.providers()
        return ProviderListing(
            providers: providers,
            canManageProviders: false,
            requiresAdminToken: false,
            commandProviders: [],
            supportsManagement: false
        )
    }

    func detectedProviders() async throws -> [DetectedProvider] {
        let outcome = extra.withLock { state -> ([DetectedProvider], TapsClientError?, AsyncGate?) in
            state.detectedProviderCallCount += 1
            var value: [DetectedProvider]
            if !state.detectedProvidersQueue.isEmpty {
                value = state.detectedProvidersQueue.removeFirst()
            } else {
                value = state.detectedProvidersValue
            }
            return (value, state.detectedProvidersError, state.detectedProvidersGate)
        }
        if let gate = outcome.2 {
            await gate.wait()
        }
        if Task.isCancelled {
            throw CancellationError()
        }
        if let error = outcome.1 {
            throw error
        }
        return outcome.0
    }

    func checkProvider(
        _ check: ProviderCheck,
        adminToken: String? = nil
    ) async throws -> ProviderCheckReply {
        let outcome = extra.withLock { state -> (ProviderCheckReply?, TapsClientError?, AsyncGate?) in
            state.checkProviderCalls.append(ProviderCheckCall(check: check, adminToken: adminToken))
            var reply = state.checkProviderDefault
            if !state.checkProviderReplies.isEmpty {
                reply = state.checkProviderReplies.removeFirst()
            }
            return (reply, state.checkProviderError, state.checkProviderGate)
        }
        if let gate = outcome.2 {
            await gate.wait()
        }
        if Task.isCancelled {
            throw CancellationError()
        }
        if let error = outcome.1 {
            throw error
        }
        guard let reply = outcome.0 else {
            throw TapsClientError.invalidResponse("No provider check reply scripted.")
        }
        return reply
    }

    func createProvider(_ provider: ProviderCreate, adminToken: String? = nil) async throws -> Provider {
        let outcome = extra.withLock { state -> (TapsClientError?, AsyncGate?) in
            state.createProviderCalls.append(ProviderCreateCall(provider: provider, adminToken: adminToken))
            return (state.createProviderError, state.createProviderGate)
        }
        if let gate = outcome.1 {
            await gate.wait()
        }
        if Task.isCancelled {
            throw CancellationError()
        }
        if let error = outcome.0 {
            throw error
        }
        return extra.withLock { state in
            let listing = state.providerListingValue
            let created = Self.makeCreatedProvider(
                provider,
                existing: listing?.providers ?? [],
                presets: listing?.presets ?? []
            )
            if let listing {
                var providers = listing.providers
                if let index = providers.firstIndex(where: { $0.id == created.id }) {
                    providers[index] = created
                } else {
                    providers.append(created)
                }
                state.providerListingValue = ProviderListing(
                    providers: providers,
                    canManageProviders: listing.canManageProviders,
                    requiresAdminToken: listing.requiresAdminToken,
                    commandProviders: listing.commandProviders,
                    supportsManagement: listing.supportsManagement,
                    presets: listing.presets,
                    supportsSetup: listing.supportsSetup
                )
            }
            return created
        }
    }

    func updateProvider(
        id: String,
        _ patch: ProviderPatch,
        adminToken: String? = nil
    ) async throws -> Provider {
        let outcome = extra.withLock { state -> (TapsClientError?, AsyncGate?) in
            state.updateProviderCalls.append(ProviderUpdateCall(id: id, patch: patch, adminToken: adminToken))
            return (state.updateProviderError, state.updateProviderGate)
        }
        if let gate = outcome.1 {
            await gate.wait()
        }
        if Task.isCancelled {
            throw CancellationError()
        }
        if let error = outcome.0 {
            throw error
        }
        return try extra.withLock { state in
            guard let listing = state.providerListingValue,
                  let existing = listing.providers.first(where: { $0.id == id }) else {
                throw TapsClientError.server(status: 404, code: "not_found", message: "Not found.")
            }
            let updated = Self.applying(patch, to: existing)
            let providers = listing.providers.map { provider in
                provider.id == id ? updated : provider
            }
            state.providerListingValue = ProviderListing(
                providers: providers,
                canManageProviders: listing.canManageProviders,
                requiresAdminToken: listing.requiresAdminToken,
                commandProviders: listing.commandProviders,
                supportsManagement: listing.supportsManagement,
                presets: listing.presets,
                supportsSetup: listing.supportsSetup
            )
            return updated
        }
    }

    func deleteProvider(id: String, adminToken: String? = nil) async throws {
        let error = extra.withLock { state -> TapsClientError? in
            state.deleteProviderCalls.append(ProviderDeleteCall(id: id, adminToken: adminToken))
            return state.deleteProviderError
        }
        if Task.isCancelled {
            throw CancellationError()
        }
        if let error {
            throw error
        }
        try extra.withLock { state in
            guard let listing = state.providerListingValue,
                  listing.providers.contains(where: { $0.id == id }) else {
                throw TapsClientError.server(status: 404, code: "not_found", message: "Not found.")
            }
            state.providerListingValue = ProviderListing(
                providers: listing.providers.filter { $0.id != id },
                canManageProviders: listing.canManageProviders,
                requiresAdminToken: listing.requiresAdminToken,
                commandProviders: listing.commandProviders,
                supportsManagement: listing.supportsManagement,
                presets: listing.presets,
                supportsSetup: listing.supportsSetup
            )
        }
    }

    var taskCalls: [TaskServiceCall] {
        taskExtra.withLock { $0.calls }
    }

    var cancelTaskCalls: [String] {
        taskExtra.withLock { $0.cancelCalls }
    }

    var deleteTaskCalls: [String] {
        taskExtra.withLock { state in
            var ids: [String] = []
            for call in state.calls {
                if case .delete(let id) = call {
                    ids.append(id)
                }
            }
            return ids
        }
    }

    var taskListCalls: [TaskListCall] {
        taskExtra.withLock { state in
            var calls: [TaskListCall] = []
            for call in state.calls {
                if case .list(let botId, let status, let limit) = call {
                    calls.append(TaskListCall(botId: botId, status: status, limit: limit))
                }
            }
            return calls
        }
    }

    var taskGetCalls: [String] {
        taskExtra.withLock { state in
            var calls: [String] = []
            for call in state.calls {
                if case .get(let id) = call {
                    calls.append(id)
                }
            }
            return calls
        }
    }

    var taskCreateCalls: [TaskCreateCall] {
        taskExtra.withLock { state in
            var calls: [TaskCreateCall] = []
            for call in state.calls {
                if case .create(let botId, let title, let prompt, let chatId) = call {
                    calls.append(TaskCreateCall(botId: botId, title: title, prompt: prompt, chatId: chatId))
                }
            }
            return calls
        }
    }

    var taskStreamCalls: [String] {
        taskExtra.withLock { state in
            var calls: [String] = []
            for call in state.calls {
                if case .streamTask(let id) = call {
                    calls.append(id)
                }
            }
            return calls
        }
    }

    var allTaskStreamCalls: [String?] {
        taskExtra.withLock { state in
            var calls: [String?] = []
            for call in state.calls {
                if case .streamAll(let botId) = call {
                    calls.append(botId)
                }
            }
            return calls
        }
    }

    func setTasks(_ tasks: [TaskListItem]) {
        taskExtra.withLock { $0.listValue = tasks }
    }

    func setTasksError(_ error: TapsClientError?) {
        taskExtra.withLock { $0.listError = error }
    }

    func setTasksHandler(
        _ handler: (@Sendable (String?, TaskStatus?, Int?) async throws -> [TaskListItem])?
    ) {
        taskExtra.withLock { $0.listHandler = handler }
    }

    func setTasksGate(_ gate: AsyncGate?) {
        taskExtra.withLock { $0.listGate = gate }
    }

    func setTaskDetail(_ detail: TaskDetail?) {
        taskExtra.withLock { $0.detailValue = detail }
    }

    func setTaskDetailError(_ error: TapsClientError?) {
        taskExtra.withLock { $0.detailError = error }
    }

    func setTaskDetailHandler(_ handler: (@Sendable (String) async throws -> TaskDetail)?) {
        taskExtra.withLock { $0.detailHandler = handler }
    }

    func setTaskDetailGate(_ gate: AsyncGate?) {
        taskExtra.withLock { $0.detailGate = gate }
    }

    func setCreateTaskResult(_ record: TaskRecord?) {
        taskExtra.withLock { $0.createValue = record }
    }

    func setCreateTaskError(_ error: TapsClientError?) {
        taskExtra.withLock { $0.createError = error }
    }

    func setCreateTaskHandler(
        _ handler: (@Sendable (String, String, String, String?) async throws -> TaskRecord)?
    ) {
        taskExtra.withLock { $0.createHandler = handler }
    }

    func setCreateTaskGate(_ gate: AsyncGate?) {
        taskExtra.withLock { $0.createGate = gate }
    }

    func setCancelTaskResult(_ record: TaskRecord?) {
        taskExtra.withLock { $0.cancelValue = record }
    }

    func setCancelTaskError(_ error: TapsClientError?) {
        taskExtra.withLock { $0.cancelError = error }
    }

    func setCancelTaskHandler(_ handler: (@Sendable (String) async throws -> TaskRecord)?) {
        taskExtra.withLock { $0.cancelHandler = handler }
    }

    func setCancelTaskGate(_ gate: AsyncGate?) {
        taskExtra.withLock { $0.cancelGate = gate }
    }

    func setDeleteTaskError(_ error: TapsClientError?) {
        taskExtra.withLock { $0.deleteError = error }
    }

    func setDeleteTaskHandler(_ handler: (@Sendable (String) async throws -> Void)?) {
        taskExtra.withLock { $0.deleteHandler = handler }
    }

    func setDeleteTaskGate(_ gate: AsyncGate?) {
        taskExtra.withLock { $0.deleteGate = gate }
    }

    func enqueueTaskStream(_ plan: StreamPlan) {
        taskExtra.withLock { $0.taskStreamPlans.append(plan) }
    }

    func enqueueAllTaskStream(_ plan: StreamPlan) {
        taskExtra.withLock { $0.allTaskStreamPlans.append(plan) }
    }

    func setTaskStreamGate(_ gate: AsyncGate?) {
        taskExtra.withLock { $0.taskStreamGate = gate }
    }

    func setAllTaskStreamGate(_ gate: AsyncGate?) {
        taskExtra.withLock { $0.allTaskStreamGate = gate }
    }

    func listTasks(botId: String?, status: TaskStatus?, limit: Int?) async throws -> [TaskListItem] {
        let gate = taskExtra.withLock { state -> AsyncGate? in
            state.calls.append(.list(botId: botId, status: status, limit: limit))
            return state.listGate
        }
        if let gate {
            await gate.wait()
        }
        if Task.isCancelled {
            throw CancellationError()
        }
        let handler = taskExtra.withLock { $0.listHandler }
        if let handler {
            return try await handler(botId, status, limit)
        }
        let error = taskExtra.withLock { $0.listError }
        if let error {
            throw error
        }
        return taskExtra.withLock { $0.listValue }
    }

    func getTask(id: String) async throws -> TaskDetail {
        let gate = taskExtra.withLock { state -> AsyncGate? in
            state.calls.append(.get(id: id))
            return state.detailGate
        }
        if let gate {
            await gate.wait()
        }
        if Task.isCancelled {
            throw CancellationError()
        }
        let handler = taskExtra.withLock { $0.detailHandler }
        if let handler {
            return try await handler(id)
        }
        let error = taskExtra.withLock { $0.detailError }
        if let error {
            throw error
        }
        if let value = taskExtra.withLock({ $0.detailValue }) {
            return value
        }
        throw TapsClientError.invalidResponse("No task detail scripted.")
    }

    func createTask(
        botId: String,
        title: String,
        prompt: String,
        chatId: String?
    ) async throws -> TaskRecord {
        let gate = taskExtra.withLock { state -> AsyncGate? in
            state.calls.append(.create(botId: botId, title: title, prompt: prompt, chatId: chatId))
            return state.createGate
        }
        if let gate {
            await gate.wait()
        }
        if Task.isCancelled {
            throw CancellationError()
        }
        let handler = taskExtra.withLock { $0.createHandler }
        if let handler {
            return try await handler(botId, title, prompt, chatId)
        }
        let error = taskExtra.withLock { $0.createError }
        if let error {
            throw error
        }
        if let value = taskExtra.withLock({ $0.createValue }) {
            return value
        }
        throw TapsClientError.invalidResponse("No created task scripted.")
    }

    func cancelTask(id: String) async throws -> TaskRecord {
        let gate = taskExtra.withLock { state -> AsyncGate? in
            state.calls.append(.cancel(id: id))
            state.cancelCalls.append(id)
            return state.cancelGate
        }
        if let gate {
            await gate.wait()
        }
        if Task.isCancelled {
            throw CancellationError()
        }
        let handler = taskExtra.withLock { $0.cancelHandler }
        if let handler {
            return try await handler(id)
        }
        let error = taskExtra.withLock { $0.cancelError }
        if let error {
            throw error
        }
        if let value = taskExtra.withLock({ $0.cancelValue }) {
            return value
        }
        throw TapsClientError.invalidResponse("No cancelled task scripted.")
    }

    func deleteTask(id: String) async throws {
        let gate = taskExtra.withLock { state -> AsyncGate? in
            state.calls.append(.delete(id: id))
            return state.deleteGate
        }
        if let gate {
            await gate.wait()
        }
        if Task.isCancelled {
            throw CancellationError()
        }
        let handler = taskExtra.withLock { $0.deleteHandler }
        if let handler {
            try await handler(id)
            taskExtra.withLock { state in
                state.listValue.removeAll { $0.id == id }
            }
            return
        }
        try taskExtra.withLock { state in
            if let error = state.deleteError {
                throw error
            }
            guard state.listValue.contains(where: { $0.id == id }) else {
                throw TapsClientError.server(
                    status: 404,
                    code: "not_found",
                    message: "Not found."
                )
            }
            state.listValue.removeAll { $0.id == id }
        }
    }

    func streamTaskEvents(id: String) async throws -> TaskEventStream {
        let gate = taskExtra.withLock { state -> AsyncGate? in
            state.calls.append(.streamTask(id: id))
            return state.taskStreamGate
        }
        if let gate {
            await gate.wait()
        }
        if Task.isCancelled {
            throw CancellationError()
        }
        let plan = taskExtra.withLock { state -> StreamPlan in
            if state.taskStreamPlans.isEmpty {
                return .failure(.invalidResponse("No stream scripted."))
            }
            return state.taskStreamPlans.removeFirst()
        }
        switch plan {
        case .stream(let response):
            return TaskEventStream(response, endsAtFinalEvent: true)
        case .failure(let error):
            throw error
        }
    }

    func streamAllTaskEvents(botId: String?) async throws -> TaskEventStream {
        let gate = taskExtra.withLock { state -> AsyncGate? in
            state.calls.append(.streamAll(botId: botId))
            return state.allTaskStreamGate
        }
        if let gate {
            await gate.wait()
        }
        if Task.isCancelled {
            throw CancellationError()
        }
        let plan = taskExtra.withLock { state -> StreamPlan in
            if state.allTaskStreamPlans.isEmpty {
                return .failure(.invalidResponse("No stream scripted."))
            }
            return state.allTaskStreamPlans.removeFirst()
        }
        switch plan {
        case .stream(let response):
            return TaskEventStream(response, endsAtFinalEvent: false)
        case .failure(let error):
            throw error
        }
    }

    private static func makeCreatedProvider(
        _ create: ProviderCreate,
        existing: [Provider],
        presets: [ProviderPreset]
    ) -> Provider {
        let isAPI = create.kind == "chat-completions" || create.kind == "openai-responses"
        let base: String
        if isAPI {
            let lowered = (create.name ?? "").lowercased()
            let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789")
            let parts = lowered.components(separatedBy: allowed.inverted).filter { !$0.isEmpty }
            var slug = parts.joined(separator: "-")
            if slug.count > 48 {
                slug = String(slug.prefix(48))
            }
            base = slug.isEmpty ? "provider" : slug
        } else {
            base = create.kind
        }
        var taken = Set(existing.map(\.id))
        taken.insert("chat-completions")
        taken.insert("openai-responses")
        var id = base
        var number = 2
        while taken.contains(id) {
            id = "\(base)-\(number)"
            number += 1
        }
        let baseUrl: String?
        if create.kind == "openai-responses" {
            baseUrl = create.baseUrl ?? "https://api.openai.com/v1"
        } else {
            baseUrl = create.kind == "chat-completions" ? create.baseUrl : nil
        }
        return Provider(
            id: id,
            name: create.name ?? (isAPI ? id : base),
            kind: create.kind,
            available: true,
            source: "managed",
            enabled: true,
            baseUrl: baseUrl,
            hasApiKey: create.apiKey != nil,
            apiKeyPreview: Self.preview(for: create.apiKey),
            defaultModel: create.defaultModel,
            preset: isAPI ? Self.presetId(for: baseUrl, presets: presets) : nil,
            reasoningEffort: create.kind == "openai-responses" ? create.reasoningEffort : nil
        )
    }

    private static func applying(_ patch: ProviderPatch, to existing: Provider) -> Provider {
        let defaultModel: String?
        switch patch.defaultModel {
        case .keep:
            defaultModel = existing.defaultModel
        case .set(let value):
            defaultModel = value
        case .remove:
            defaultModel = nil
        }
        let hasApiKey: Bool?
        let apiKeyPreview: String?
        switch patch.apiKey {
        case .keep:
            hasApiKey = existing.hasApiKey
            apiKeyPreview = existing.apiKeyPreview
        case .set(let value):
            hasApiKey = true
            apiKeyPreview = Self.preview(for: value)
        case .remove:
            hasApiKey = false
            apiKeyPreview = nil
        }
        let reasoningEffort: ReasoningEffort?
        switch patch.reasoningEffort {
        case .keep:
            reasoningEffort = existing.reasoningEffort
        case .set(let value):
            reasoningEffort = value
        case .remove:
            reasoningEffort = nil
        }
        return Provider(
            id: existing.id,
            name: patch.name ?? existing.name,
            kind: existing.kind,
            available: existing.available,
            source: existing.source,
            enabled: patch.enabled ?? existing.enabled,
            baseUrl: patch.baseUrl ?? existing.baseUrl,
            hasApiKey: hasApiKey,
            apiKeyPreview: apiKeyPreview,
            defaultModel: defaultModel,
            preset: existing.preset,
            reasoningEffort: reasoningEffort
        )
    }

    private static func applying(
        _ patch: WebSearchSettingsPatch,
        to response: WebSearchConfigResponse
    ) -> WebSearchConfigResponse {
        let current = response.search
        let provider = patch.provider ?? current.configuredProvider
        var hasBrave = current.hasBraveApiKey
        var braveSource = current.braveApiKeySource
        switch patch.braveApiKey {
        case .keep:
            break
        case .set:
            hasBrave = true
            braveSource = .saved
        case .remove:
            hasBrave = false
            braveSource = .none
        }
        var hasTavily = current.hasTavilyApiKey
        var tavilySource = current.tavilyApiKeySource
        switch patch.tavilyApiKey {
        case .keep:
            break
        case .set:
            hasTavily = true
            tavilySource = .saved
        case .remove:
            hasTavily = false
            tavilySource = .none
        }
        var searxngUrl = current.searxngUrl
        var searxngSource = current.searxngUrlSource
        switch patch.searxngUrl {
        case .keep:
            break
        case .set(let value):
            searxngUrl = value
            searxngSource = .saved
        case .remove:
            searxngUrl = nil
            searxngSource = .none
        }
        let active: WebSearchProvider
        if provider != .auto {
            active = provider
        } else if searxngUrl != nil {
            active = .searxng
        } else if hasBrave {
            active = .brave
        } else if hasTavily {
            active = .tavily
        } else {
            active = .duckduckgo
        }
        return WebSearchConfigResponse(
            search: WebSearchStatus(
                activeProvider: active,
                configuredProvider: provider,
                provider: provider,
                hasBraveApiKey: hasBrave,
                hasTavilyApiKey: hasTavily,
                braveApiKeySource: braveSource,
                tavilyApiKeySource: tavilySource,
                searxngUrl: searxngUrl,
                searxngUrlSource: searxngSource,
                canManage: current.canManage,
                requiresAdminToken: current.requiresAdminToken
            )
        )
    }

    private static func presetId(for baseUrl: String?, presets: [ProviderPreset]) -> String? {
        guard let baseUrl,
              let url = URL(string: baseUrl),
              let scheme = url.scheme?.lowercased(),
              let host = url.host?.lowercased() else {
            return nil
        }
        let port = Self.port(of: url, scheme: scheme)
        for preset in presets {
            guard let presetURL = URL(string: preset.baseUrl),
                  let presetScheme = presetURL.scheme?.lowercased(),
                  let presetHost = presetURL.host?.lowercased() else {
                continue
            }
            if presetScheme == scheme,
               presetHost == host,
               Self.port(of: presetURL, scheme: presetScheme) == port {
                return preset.id
            }
        }
        return nil
    }

    private static func port(of url: URL, scheme: String) -> Int? {
        if let port = url.port {
            return port
        }
        if scheme == "https" {
            return 443
        }
        if scheme == "http" {
            return 80
        }
        return nil
    }

    private static func preview(for key: String?) -> String? {
        guard let key else {
            return nil
        }
        if key.count >= 16 {
            return "\(key.prefix(3))...\(key.suffix(4))"
        }
        return "..."
    }
}

final class InMemoryServerAddressStore: ServerAddressStore {
    private struct State: Sendable {
        var address: ServerAddress?
        var saves: [ServerAddress] = []
    }

    private let state = Mutex(State())

    init(initial: ServerAddress? = nil) {
        state.withLock { $0.address = initial }
    }

    func load() -> ServerAddress? {
        state.withLock { $0.address }
    }

    func save(_ address: ServerAddress) {
        state.withLock { state in
            state.address = address
            state.saves.append(address)
        }
    }

    var saves: [ServerAddress] {
        state.withLock { $0.saves }
    }

    var saveCount: Int {
        state.withLock { $0.saves.count }
    }
}

final class PageScript: Sendable {
    private struct State: Sendable {
        var results: [Result<MessagePage, TapsClientError>]
    }

    private let state: Mutex<State>

    init(_ results: [Result<MessagePage, TapsClientError>]) {
        self.state = Mutex(State(results: results))
    }

    convenience init(pages: [MessagePage]) {
        self.init(pages.map { Result<MessagePage, TapsClientError>.success($0) })
    }

    func next() throws -> MessagePage {
        let result: Result<MessagePage, TapsClientError>? = state.withLock { state in
            guard !state.results.isEmpty else {
                return nil
            }
            return state.results.removeFirst()
        }
        guard let result else {
            throw TapsClientError.invalidResponse("No scripted page.")
        }
        return try result.get()
    }

    func handler() -> @Sendable (String, Int, Int?) async throws -> MessagePage {
        { [self] _, _, _ in
            try self.next()
        }
    }
}

final class TaskDetailScript: Sendable {
    private struct State: Sendable {
        var results: [Result<TaskDetail, TapsClientError>]
    }

    private let state: Mutex<State>

    init(_ results: [Result<TaskDetail, TapsClientError>]) {
        self.state = Mutex(State(results: results))
    }

    convenience init(details: [TaskDetail]) {
        self.init(details.map { Result<TaskDetail, TapsClientError>.success($0) })
    }

    func next() throws -> TaskDetail {
        let result: Result<TaskDetail, TapsClientError>? = state.withLock { state in
            guard !state.results.isEmpty else {
                return nil
            }
            return state.results.removeFirst()
        }
        guard let result else {
            throw TapsClientError.invalidResponse("No scripted task detail.")
        }
        return try result.get()
    }

    func handler() -> @Sendable (String) async throws -> TaskDetail {
        { [self] _ in
            try self.next()
        }
    }
}

func makeTestStream(
    cancelRecorder: CancelRecorder
) -> (StreamingResponse, AsyncThrowingStream<Data, any Error>.Continuation) {
    let (stream, continuation) = AsyncThrowingStream<Data, any Error>.makeStream()
    let response = StreamingResponse(
        response: makeHTTPResponse(
            url: testURL(),
            headers: ["Content-Type": "text/event-stream"]
        ),
        chunks: stream,
        cancel: {
            cancelRecorder.cancel()
            continuation.finish()
        }
    )
    return (response, continuation)
}
