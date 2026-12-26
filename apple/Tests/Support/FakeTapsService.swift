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
}

struct BotUpdate: Equatable, Sendable {
    let id: String
    let patch: BotPatch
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
    let assistant: FakeAssistantService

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
        var updateCalls: [BotUpdate] = []
        var updateError: TapsClientError?
        var updateGate: AsyncGate?
        var botsGate: AsyncGate?
        var botEntryCount = 0
        var createChatGate: AsyncGate?
        var createChatEntries = 0
        var updatedBots: [String: Bot] = [:]
    }

    private let extra = Mutex(ExtraState())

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

    var messageCalls: [MessageCall] {
        extra.withLock { $0.messageCalls }
    }

    var sendCalls: [SendCall] {
        extra.withLock { $0.sendCalls }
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

    func sendMessage(chatId: String, text: String) async throws -> TurnEventStream {
        let gate = extra.withLock { state -> AsyncGate? in
            state.sendCalls.append(SendCall(chatId: chatId, text: text))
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
