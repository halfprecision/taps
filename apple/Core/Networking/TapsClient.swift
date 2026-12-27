import Foundation

public struct BotPatch: Encodable, Equatable, Sendable {
    public var name: String?
    public var instructions: String?
    public var provider: String?
    public var model: String?

    public init(
        name: String? = nil,
        instructions: String? = nil,
        provider: String? = nil,
        model: String? = nil
    ) {
        self.name = name
        self.instructions = instructions
        self.provider = provider
        self.model = model
    }
}

public struct TapsClient: Sendable {
    public let address: ServerAddress
    private let transport: any HTTPTransport

    public init(address: ServerAddress, transport: any HTTPTransport = URLSessionTransport()) {
        self.address = address
        self.transport = transport
    }

    public func health() async throws -> ServerHealth {
        let request = makeRequest(method: "GET", url: address.url.appending(components: "health"))
        return try await send(request, as: ServerHealth.self)
    }

    public func providers() async throws -> [Provider] {
        let request = makeRequest(method: "GET", url: address.url.appending(components: "v1", "providers"))
        return try await send(request, as: ProviderListEnvelope.self).providers
    }

    public func providerListing() async throws -> ProviderListing {
        let request = makeRequest(method: "GET", url: address.url.appending(components: "v1", "providers"))
        return try await send(request, as: ProviderListing.self)
    }

    public func detectedProviders() async throws -> [DetectedProvider] {
        let request = makeRequest(
            method: "GET",
            url: address.url.appending(components: "v1", "providers", "detected")
        )
        return try await send(request, as: DetectedProviderEnvelope.self).detected
    }

    public func checkProvider(
        _ check: ProviderCheck,
        adminToken: String? = nil
    ) async throws -> ProviderCheckReply {
        let body = try encode(check)
        let request = makeRequest(
            method: "POST",
            url: address.url.appending(components: "v1", "providers", "test"),
            body: body,
            timeout: 60,
            adminToken: adminToken
        )
        return try await send(request, as: ProviderCheckReply.self)
    }

    public func createProvider(_ provider: ProviderCreate, adminToken: String? = nil) async throws -> Provider {
        let body = try encode(provider)
        let request = makeRequest(
            method: "POST",
            url: address.url.appending(components: "v1", "providers"),
            body: body,
            adminToken: adminToken
        )
        return try await send(request, as: ProviderEnvelope.self).provider
    }

    public func updateProvider(
        id: String,
        _ patch: ProviderPatch,
        adminToken: String? = nil
    ) async throws -> Provider {
        let body = try encode(patch)
        let request = makeRequest(
            method: "PATCH",
            url: address.url.appending(components: "v1", "providers", id),
            body: body,
            adminToken: adminToken
        )
        return try await send(request, as: ProviderEnvelope.self).provider
    }

    public func deleteProvider(id: String, adminToken: String? = nil) async throws {
        let request = makeRequest(
            method: "DELETE",
            url: address.url.appending(components: "v1", "providers", id),
            adminToken: adminToken
        )
        _ = try await perform(request)
    }

    public func listPages(
        botId: String? = nil,
        chatId: String? = nil,
        query: String? = nil,
        limit: Int? = nil
    ) async throws -> [PageListItem] {
        var queryItems: [URLQueryItem] = []
        if let botId {
            queryItems.append(URLQueryItem(name: "botId", value: botId))
        }
        if let chatId {
            queryItems.append(URLQueryItem(name: "chatId", value: chatId))
        }
        if let query {
            queryItems.append(URLQueryItem(name: "q", value: query))
        }
        if let limit {
            queryItems.append(URLQueryItem(name: "limit", value: String(limit)))
        }
        let url = Self.pageURL(
            address.url.appending(components: "v1", "pages"),
            queryItems: queryItems
        )
        let request = makeRequest(method: "GET", url: url)
        return try await send(request, as: PageListEnvelope.self).pages
    }

    public func getPage(id: String) async throws -> PageRecord {
        let request = makeRequest(
            method: "GET",
            url: address.url.appending(components: "v1", "pages", id)
        )
        return try await send(request, as: PageEnvelope.self).page
    }

    public func createPage(_ page: PageCreate) async throws -> PageRecord {
        let body = try encode(page)
        let request = makeRequest(
            method: "POST",
            url: address.url.appending(components: "v1", "pages"),
            body: body
        )
        return try await send(request, as: PageEnvelope.self).page
    }

    public func updatePage(id: String, _ patch: PageUpdate) async throws -> PageRecord {
        let body = try encode(patch)
        let request = makeRequest(
            method: "PATCH",
            url: address.url.appending(components: "v1", "pages", id),
            body: body
        )
        return try await send(request, as: PageEnvelope.self).page
    }

    public func deletePage(id: String) async throws {
        let request = makeRequest(
            method: "DELETE",
            url: address.url.appending(components: "v1", "pages", id)
        )
        _ = try await perform(request)
    }

    public func listPageRevisions(
        pageId: String,
        limit: Int? = nil,
        before: Int? = nil
    ) async throws -> [PageRevisionListItem] {
        var queryItems: [URLQueryItem] = []
        if let limit {
            queryItems.append(URLQueryItem(name: "limit", value: String(limit)))
        }
        if let before {
            queryItems.append(URLQueryItem(name: "before", value: String(before)))
        }
        let request = makeRequest(
            method: "GET",
            url: address.url.appending(components: "v1", "pages", pageId, "revisions"),
            queryItems: queryItems
        )
        return try await send(request, as: PageRevisionListEnvelope.self).revisions
    }

    public func getPageRevision(pageId: String, version: Int) async throws -> PageRevision {
        let request = makeRequest(
            method: "GET",
            url: address.url.appending(
                components: "v1",
                "pages",
                pageId,
                "revisions",
                String(version)
            )
        )
        return try await send(request, as: PageRevisionEnvelope.self).revision
    }

    private static func pageURL(_ base: URL, queryItems: [URLQueryItem]) -> URL {
        guard !queryItems.isEmpty else {
            return base
        }
        guard var components = URLComponents(url: base, resolvingAgainstBaseURL: false) else {
            return base
        }
        components.queryItems = queryItems
        if let query = components.percentEncodedQuery {
            components.percentEncodedQuery = query.replacingOccurrences(of: "+", with: "%2B")
        }
        return components.url ?? base
    }

    // The server answers after its connection attempt and allows 60 seconds.
    private static let connectorTimeout: TimeInterval = 75

    public func listConnectors() async throws -> ConnectorListing {
        let request = makeRequest(
            method: "GET",
            url: address.url.appending(components: "v1", "connectors")
        )
        return try await send(request, as: ConnectorListing.self)
    }

    public func createConnector(
        _ connector: ConnectorCreate,
        adminToken: String? = nil
    ) async throws -> Connector {
        let body = try encode(connector)
        let request = makeRequest(
            method: "POST",
            url: address.url.appending(components: "v1", "connectors"),
            body: body,
            timeout: Self.connectorTimeout,
            adminToken: adminToken
        )
        return try await send(request, as: ConnectorEnvelope.self).connector
    }

    public func updateConnector(
        id: String,
        _ patch: ConnectorPatch,
        adminToken: String? = nil
    ) async throws -> Connector {
        let body = try encode(patch)
        let request = makeRequest(
            method: "PATCH",
            url: address.url.appending(components: "v1", "connectors", id),
            body: body,
            timeout: Self.connectorTimeout,
            adminToken: adminToken
        )
        return try await send(request, as: ConnectorEnvelope.self).connector
    }

    public func deleteConnector(id: String, adminToken: String? = nil) async throws {
        let request = makeRequest(
            method: "DELETE",
            url: address.url.appending(components: "v1", "connectors", id),
            adminToken: adminToken
        )
        _ = try await perform(request)
    }

    public func refreshConnector(id: String, adminToken: String? = nil) async throws -> Connector {
        let request = makeRequest(
            method: "POST",
            url: address.url.appending(components: "v1", "connectors", id, "refresh"),
            timeout: Self.connectorTimeout,
            adminToken: adminToken
        )
        return try await send(request, as: ConnectorEnvelope.self).connector
    }

    public func bots() async throws -> [Bot] {
        let request = makeRequest(method: "GET", url: address.url.appending(components: "v1", "bots"))
        return try await send(request, as: BotListEnvelope.self).bots
    }

    public func bot(id: String) async throws -> Bot {
        let request = makeRequest(method: "GET", url: address.url.appending(components: "v1", "bots", id))
        return try await send(request, as: BotEnvelope.self).bot
    }

    public func createBot(name: String, instructions: String, provider: String, model: String) async throws -> Bot {
        let body = try encode(CreateBotBody(
            name: name,
            instructions: instructions,
            provider: provider,
            model: model
        ))
        let request = makeRequest(
            method: "POST",
            url: address.url.appending(components: "v1", "bots"),
            body: body
        )
        return try await send(request, as: BotEnvelope.self).bot
    }

    public func updateBot(id: String, _ patch: BotPatch) async throws -> Bot {
        let body = try encode(patch)
        let request = makeRequest(
            method: "PATCH",
            url: address.url.appending(components: "v1", "bots", id),
            body: body
        )
        return try await send(request, as: BotEnvelope.self).bot
    }

    public func chats(botId: String? = nil) async throws -> [Chat] {
        var queryItems: [URLQueryItem] = []
        if let botId {
            queryItems.append(URLQueryItem(name: "botId", value: botId))
        }
        let request = makeRequest(
            method: "GET",
            url: address.url.appending(components: "v1", "chats"),
            queryItems: queryItems
        )
        return try await send(request, as: ChatListEnvelope.self).chats
    }

    public func chat(id: String) async throws -> Chat {
        let request = makeRequest(method: "GET", url: address.url.appending(components: "v1", "chats", id))
        return try await send(request, as: ChatEnvelope.self).chat
    }

    public func createChat(botId: String, title: String) async throws -> Chat {
        let body = try encode(CreateChatBody(botId: botId, title: title))
        let request = makeRequest(
            method: "POST",
            url: address.url.appending(components: "v1", "chats"),
            body: body
        )
        return try await send(request, as: ChatEnvelope.self).chat
    }

    public func renameChat(id: String, title: String) async throws -> Chat {
        let body = try encode(RenameChatBody(title: title))
        let request = makeRequest(
            method: "PATCH",
            url: address.url.appending(components: "v1", "chats", id),
            body: body
        )
        return try await send(request, as: ChatEnvelope.self).chat
    }

    public func messages(chatId: String, limit: Int = 50, before: Int? = nil) async throws -> MessagePage {
        var queryItems = [URLQueryItem(name: "limit", value: String(limit))]
        if let before {
            queryItems.append(URLQueryItem(name: "before", value: String(before)))
        }
        let request = makeRequest(
            method: "GET",
            url: address.url.appending(components: "v1", "chats", chatId, "messages"),
            queryItems: queryItems
        )
        return try await send(request, as: MessagePage.self)
    }

    /// Starts a turn and returns its event stream. Never retries by itself: after
    /// `unreachable` or `connectionDropped` the server may already have stored the
    /// message, so read the history before sending again.
    public func sendMessage(
        chatId: String,
        text: String,
        attachmentIds: [String] = []
    ) async throws -> TurnEventStream {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let body = try encode(SendMessageBody(
            text: trimmed.isEmpty && !attachmentIds.isEmpty ? nil : text,
            attachmentIds: attachmentIds.isEmpty ? nil : attachmentIds
        ))
        var request = makeRequest(
            method: "POST",
            url: address.url.appending(components: "v1", "chats", chatId, "messages"),
            body: body,
            accept: "text/event-stream",
            timeout: 60
        )
        request.setValue("1", forHTTPHeaderField: "X-Taps-Disconnect-Grace")
        let streaming = try await openStream(request)
        return TurnEventStream(streaming)
    }

    public func cancelTurn(id: String) async throws {
        let request = makeRequest(
            method: "POST",
            url: address.url.appending(components: "v1", "turns", id, "cancel")
        )
        _ = try await perform(request)
    }

    public func listTasks(
        botId: String? = nil,
        status: TaskStatus? = nil,
        limit: Int? = nil
    ) async throws -> [TaskListItem] {
        var queryItems: [URLQueryItem] = []
        if let botId {
            queryItems.append(URLQueryItem(name: "botId", value: botId))
        }
        if let status {
            queryItems.append(URLQueryItem(name: "status", value: status.rawValue))
        }
        if let limit {
            queryItems.append(URLQueryItem(name: "limit", value: String(limit)))
        }
        let request = makeRequest(
            method: "GET",
            url: address.url.appending(components: "v1", "tasks"),
            queryItems: queryItems
        )
        return try await send(request, as: TaskListEnvelope.self).tasks
    }

    public func getTask(id: String) async throws -> TaskDetail {
        let request = makeRequest(
            method: "GET",
            url: address.url.appending(components: "v1", "tasks", id)
        )
        return try await send(request, as: TaskDetail.self)
    }

    public func createTask(
        botId: String,
        title: String,
        prompt: String,
        chatId: String? = nil
    ) async throws -> TaskRecord {
        let body = try encode(CreateTaskBody(
            botId: botId,
            title: title,
            prompt: prompt,
            chatId: chatId
        ))
        let request = makeRequest(
            method: "POST",
            url: address.url.appending(components: "v1", "tasks"),
            body: body
        )
        return try await send(request, as: TaskEnvelope.self).task
    }

    public func cancelTask(id: String) async throws -> TaskRecord {
        let request = makeRequest(
            method: "POST",
            url: address.url.appending(components: "v1", "tasks", id, "cancel")
        )
        return try await send(request, as: TaskEnvelope.self).task
    }

    public func deleteTask(id: String) async throws {
        let request = makeRequest(
            method: "DELETE",
            url: address.url.appending(components: "v1", "tasks", id)
        )
        _ = try await perform(request)
    }

    public func listRoutines(
        botId: String? = nil,
        limit: Int? = nil
    ) async throws -> [Routine] {
        var queryItems: [URLQueryItem] = []
        if let botId {
            queryItems.append(URLQueryItem(name: "botId", value: botId))
        }
        if let limit {
            queryItems.append(URLQueryItem(name: "limit", value: String(limit)))
        }
        let request = makeRequest(
            method: "GET",
            url: address.url.appending(components: "v1", "routines"),
            queryItems: queryItems
        )
        return try await send(request, as: RoutineListEnvelope.self).routines
    }

    public func getRoutine(id: String) async throws -> Routine {
        let request = makeRequest(
            method: "GET",
            url: address.url.appending(components: "v1", "routines", id)
        )
        return try await send(request, as: RoutineEnvelope.self).routine
    }

    public func createRoutine(_ routine: RoutineCreate) async throws -> Routine {
        let body = try encode(routine)
        let request = makeRequest(
            method: "POST",
            url: address.url.appending(components: "v1", "routines"),
            body: body
        )
        return try await send(request, as: RoutineEnvelope.self).routine
    }

    public func updateRoutine(id: String, _ patch: RoutinePatch) async throws -> Routine {
        let body = try encode(patch)
        let request = makeRequest(
            method: "PATCH",
            url: address.url.appending(components: "v1", "routines", id),
            body: body
        )
        return try await send(request, as: RoutineEnvelope.self).routine
    }

    public func deleteRoutine(id: String) async throws {
        let request = makeRequest(
            method: "DELETE",
            url: address.url.appending(components: "v1", "routines", id)
        )
        _ = try await perform(request)
    }

    public func runRoutine(id: String) async throws -> TaskRecord {
        let request = makeRequest(
            method: "POST",
            url: address.url.appending(components: "v1", "routines", id, "run")
        )
        return try await send(request, as: TaskEnvelope.self).task
    }

    public func listRoutineRuns(
        id: String,
        limit: Int? = nil
    ) async throws -> [RoutineRun] {
        var queryItems: [URLQueryItem] = []
        if let limit {
            queryItems.append(URLQueryItem(name: "limit", value: String(limit)))
        }
        let request = makeRequest(
            method: "GET",
            url: address.url.appending(components: "v1", "routines", id, "runs"),
            queryItems: queryItems
        )
        return try await send(request, as: RoutineRunListEnvelope.self).runs
    }

    public func streamTaskEvents(id: String) async throws -> TaskEventStream {
        let request = makeRequest(
            method: "GET",
            url: address.url.appending(components: "v1", "tasks", id, "events"),
            accept: "text/event-stream",
            timeout: 60
        )
        let streaming = try await openStream(request)
        return TaskEventStream(streaming, endsAtFinalEvent: true)
    }

    public func listApprovals(
        botId: String? = nil,
        status: ApprovalStatus? = nil,
        limit: Int? = nil
    ) async throws -> [Approval] {
        var queryItems: [URLQueryItem] = []
        if let botId {
            queryItems.append(URLQueryItem(name: "botId", value: botId))
        }
        if let status {
            queryItems.append(URLQueryItem(name: "status", value: status.rawValue))
        }
        if let limit {
            queryItems.append(URLQueryItem(name: "limit", value: String(limit)))
        }
        let request = makeRequest(
            method: "GET",
            url: address.url.appending(components: "v1", "approvals"),
            queryItems: queryItems
        )
        return try await send(request, as: ApprovalListEnvelope.self).approvals
    }

    public func answerApproval(id: String, _ answer: ApprovalAnswer) async throws -> Approval {
        let body = try encode(answer)
        let request = makeRequest(
            method: "POST",
            url: address.url.appending(components: "v1", "approvals", id, "answer"),
            body: body
        )
        return try await send(request, as: ApprovalEnvelope.self).approval
    }

    public func streamAllTaskEvents(botId: String? = nil) async throws -> TaskEventStream {
        var queryItems: [URLQueryItem] = []
        if let botId {
            queryItems.append(URLQueryItem(name: "botId", value: botId))
        }
        let request = makeRequest(
            method: "GET",
            url: address.url.appending(components: "v1", "tasks", "events"),
            queryItems: queryItems,
            accept: "text/event-stream",
            timeout: 60
        )
        let streaming = try await openStream(request)
        return TaskEventStream(streaming, endsAtFinalEvent: false)
    }

    private func openStream(_ request: URLRequest) async throws -> StreamingResponse {
        let streaming: StreamingResponse
        try Task.checkCancellation()
        do {
            streaming = try await transport.stream(for: request)
        } catch let error as URLError {
            if error.code == .cancelled {
                throw CancellationError()
            }
            throw TapsClientError.unreachable(error.code)
        }
        if Task.isCancelled {
            streaming.cancel()
            throw CancellationError()
        }

        let response = streaming.response
        guard (200..<300).contains(response.statusCode) else {
            let body = await Self.collectErrorBody(streaming.chunks)
            streaming.cancel()
            try Task.checkCancellation()
            throw Self.error(for: response.statusCode, body: body)
        }
        let contentType = response.value(forHTTPHeaderField: "Content-Type") ?? ""
        guard contentType.lowercased().hasPrefix("text/event-stream") else {
            streaming.cancel()
            throw TapsClientError.invalidResponse("Expected an event stream response.")
        }
        return streaming
    }

    public func uploadAttachment(
        filename: String,
        mimeType: String,
        data: Data,
        chatId: String? = nil
    ) async throws -> Attachment {
        guard data.count <= AttachmentDraft.maxBytes else {
            throw TapsClientError.attachmentTooLarge(limitBytes: AttachmentDraft.maxBytes)
        }
        let body = MultipartBody(
            filename: filename,
            mimeType: mimeType,
            data: data,
            chatId: chatId
        )
        let request = makeRequest(
            method: "POST",
            url: address.url.appending(components: "v1", "attachments"),
            body: body.data,
            accept: "application/json",
            timeout: 120,
            contentType: body.contentType
        )
        return try await send(request, as: AttachmentEnvelope.self).attachment
    }

    public func attachmentURL(id: String) -> URL {
        address.url.appending(components: "v1", "attachments", id)
    }

    public func downloadAttachment(id: String) async throws -> Data {
        let request = makeRequest(
            method: "GET",
            url: attachmentURL(id: id),
            accept: "*/*",
            timeout: 120
        )
        let (data, _) = try await perform(request)
        return data
    }

    public func deleteAttachment(id: String) async throws {
        let request = makeRequest(
            method: "DELETE",
            url: attachmentURL(id: id)
        )
        _ = try await perform(request)
    }

    private func makeRequest(
        method: String,
        url: URL,
        queryItems: [URLQueryItem] = [],
        body: Data? = nil,
        accept: String = "application/json",
        timeout: TimeInterval = 30,
        adminToken: String? = nil,
        contentType: String = "application/json"
    ) -> URLRequest {
        let finalURL = queryItems.isEmpty ? url : url.appending(queryItems: queryItems)
        var request = URLRequest(url: finalURL)
        request.httpMethod = method
        request.timeoutInterval = timeout
        request.setValue(accept, forHTTPHeaderField: "Accept")
        if let body {
            request.setValue(contentType, forHTTPHeaderField: "Content-Type")
            request.httpBody = body
        }
        if let adminToken {
            request.setValue(adminToken, forHTTPHeaderField: "X-Taps-Admin-Token")
        }
        return request
    }

    private func encode<T: Encodable>(_ value: T) throws -> Data {
        do {
            return try JSONEncoder().encode(value)
        } catch {
            throw TapsClientError.invalidResponse("Could not encode the request body.")
        }
    }

    private func perform(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        try Task.checkCancellation()
        let pair: (Data, HTTPURLResponse)
        do {
            pair = try await transport.data(for: request)
        } catch let error as URLError {
            if error.code == .cancelled {
                throw CancellationError()
            }
            throw TapsClientError.unreachable(error.code)
        }
        let data = pair.0
        let response = pair.1
        try Task.checkCancellation()
        guard (200..<300).contains(response.statusCode) else {
            throw Self.error(for: response.statusCode, body: data)
        }
        return (data, response)
    }

    private func send<T: Decodable>(_ request: URLRequest, as type: T.Type) async throws -> T {
        let (data, _) = try await perform(request)
        do {
            return try JSONCoding.makeDecoder().decode(type, from: data)
        } catch {
            throw TapsClientError.invalidResponse("The server response could not be decoded.")
        }
    }

    private static func error(for status: Int, body: Data) -> TapsClientError {
        let parsed = try? JSONDecoder().decode(ServerErrorBody.self, from: body)
        if status == 409, parsed?.error == "turn_in_progress" {
            return .turnInProgress
        }
        return .server(status: status, code: parsed?.error, message: parsed?.message)
    }

    private static func collectErrorBody(_ chunks: AsyncThrowingStream<Data, any Error>) async -> Data {
        var body = Data()
        let limit = 64 * 1024
        do {
            for try await chunk in chunks {
                if body.count >= limit {
                    break
                }
                let remaining = limit - body.count
                body.append(contentsOf: chunk.prefix(remaining))
                if body.count >= limit {
                    break
                }
            }
        } catch {
            // The status code decides the error; keep whatever was read.
        }
        return body
    }
}

private struct CreateBotBody: Encodable {
    let name: String
    let instructions: String
    let provider: String
    let model: String
}

private struct CreateChatBody: Encodable {
    let botId: String
    let title: String
}

private struct RenameChatBody: Encodable {
    let title: String
}

private struct SendMessageBody: Encodable {
    let text: String?
    let attachmentIds: [String]?
}

private struct CreateTaskBody: Encodable {
    let botId: String
    let title: String
    let prompt: String
    let chatId: String?
}

private struct TaskEnvelope: Decodable {
    let task: TaskRecord
}

private struct TaskListEnvelope: Decodable {
    let tasks: [TaskListItem]
}

private struct ServerErrorBody: Decodable {
    let error: String
    let message: String
}

private struct BotEnvelope: Decodable {
    let bot: Bot
}

private struct BotListEnvelope: Decodable {
    let bots: [Bot]
}

private struct PageEnvelope: Decodable {
    let page: PageRecord
}

private struct PageListEnvelope: Decodable {
    let pages: [PageListItem]
}

private struct PageRevisionListEnvelope: Decodable {
    let revisions: [PageRevisionListItem]
}

private struct PageRevisionEnvelope: Decodable {
    let revision: PageRevision
}

private struct ProviderListEnvelope: Decodable {
    let providers: [Provider]
}

private struct ProviderEnvelope: Decodable {
    let provider: Provider
}

private struct DetectedProviderEnvelope: Decodable {
    let detected: [DetectedProvider]
}

private struct ConnectorEnvelope: Decodable {
    let connector: Connector
}

private struct ChatEnvelope: Decodable {
    let chat: Chat
}

private struct ChatListEnvelope: Decodable {
    let chats: [Chat]
}

private struct AttachmentEnvelope: Decodable {
    let attachment: Attachment
}

private struct ApprovalListEnvelope: Decodable {
    let approvals: [Approval]
}

private struct ApprovalEnvelope: Decodable {
    let approval: Approval
}

private struct RoutineEnvelope: Decodable {
    let routine: Routine
}

private struct RoutineListEnvelope: Decodable {
    let routines: [Routine]
}

private struct RoutineRunListEnvelope: Decodable {
    let runs: [RoutineRun]
}
