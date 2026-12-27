import Foundation
import Observation

public struct PendingDecision: Equatable, Sendable, Identifiable {
    public let approvalId: String
    public let title: String

    public var id: String {
        approvalId
    }

    public init(approvalId: String, title: String) {
        self.approvalId = approvalId
        self.title = title
    }
}

@MainActor
@Observable
public final class SessionModel {
    public private(set) var assistant: Assistant
    public let mainChat: ChatModel
    public let tasks: TasksModel
    public let approvals: ApprovalsModel
    public let routines: RoutinesModel
    public let search: SearchModel
    public let memory: MemoryModel
    public private(set) var sideChats: [Chat] = []
    public private(set) var sideChatsProblem: ConnectionProblem?
    /// Always empty now: the server has no routes for pages yet.
    public private(set) var pages: [PageDocument] = []

    let service: any TapsService
    public let pageLibrary: PagesModel
    public let pageEditor: PageEditor
    @ObservationIgnored var onChatCreated: (@MainActor (Chat) -> Void)?

    @ObservationIgnored private var cache: [String: ChatModel] = [:]
    @ObservationIgnored private var draft: ChatModel?

    public init(
        assistant: Assistant,
        service: any TapsService,
        adminToken: @escaping @MainActor () -> String? = { nil },
        address: ServerAddress? = nil,
        tokenStore: any AdminTokenStore = MemoryAdminTokenStore()
    ) {
        self.assistant = assistant
        self.service = service
        self.search = SearchModel(service: service, adminToken: adminToken)
        self.memory = MemoryModel(
            botId: assistant.bot.id,
            address: address,
            service: service,
            tokenStore: tokenStore
        )
        let library = PagesModel(botId: assistant.bot.id, service: service)
        self.pageLibrary = library
        self.pageEditor = PageEditor(pageLibrary: library)
        self.mainChat = ChatModel(
            chat: assistant.mainChat,
            service: service,
            isMain: true
        )
        self.tasks = TasksModel(
            botId: assistant.bot.id,
            service: service
        )
        self.approvals = ApprovalsModel(
            botId: assistant.bot.id,
            service: service
        )
        self.routines = RoutinesModel(
            botId: assistant.bot.id,
            service: service
        )
        self.tasks.onRoutineTaskChanged = { [weak self] routineId in
            self?.routineTaskDidChange(routineId)
        }
        self.approvals.onChatChanged = { [weak self] chatId in
            self?.reloadLoadedChat(id: chatId)
        }
        self.approvals.onReconnect = { [weak self] in
            self?.reloadLoadedChats()
        }
    }

    func routineTaskDidChange(_ routineId: String) {
        Task { [weak self] in
            guard let self else {
                return
            }
            await self.routines.load()
            if self.routines.openRoutine?.id == routineId {
                await self.routines.loadDetail(id: routineId)
            }
        }
    }

    public var pendingDecision: PendingDecision? {
        guard let first = approvals.pending.first else {
            return nil
        }
        return PendingDecision(approvalId: first.id, title: first.title)
    }

    func reloadLoadedChat(id: String) {
        guard let model = chatModel(forChatId: id),
              model.loadState == .loaded else {
            return
        }
        Task {
            await model.reloadWhenIdle()
        }
    }

    func reloadLoadedChats() {
        var models: [ChatModel] = [mainChat]
        models.append(contentsOf: cache.values)
        if let draft {
            models.append(draft)
        }
        var seen: Set<ObjectIdentifier> = []
        for model in models where model.loadState == .loaded {
            guard seen.insert(ObjectIdentifier(model)).inserted else {
                continue
            }
            Task {
                await model.reloadWhenIdle()
            }
        }
    }

    public var draftChat: ChatModel? {
        draft
    }

    public func refresh(includingRoutines: Bool = true) async {
        do {
            let chats = try await service.chats(botId: assistant.bot.id)
            let mainId = mainChat.chat?.id ?? assistant.mainChat.id
            sideChats = chats.filter { $0.id != mainId }
            sideChatsProblem = nil
        } catch is CancellationError {
            return
        } catch {
            sideChatsProblem = ConnectionProblem(error)
        }
        await mainChat.reload()
        let models = Array(cache.values)
        for model in models where model !== mainChat {
            await model.reload()
        }
        if pageLibrary.hasLoaded {
            await pageLibrary.load()
        }
        if includingRoutines && routines.hasLoaded {
            await routines.load()
        }
    }

    public func chatModel(for chat: Chat) -> ChatModel {
        if chat.id == mainChat.chat?.id {
            return mainChat
        }
        if let existing = cache[chat.id] {
            return existing
        }
        let model = ChatModel(chat: chat, service: service, isMain: false)
        cache[chat.id] = model
        return model
    }

    public func chatModel(for place: NavigationModel.ChatPlace) -> ChatModel? {
        switch place {
        case .main:
            return mainChat
        case .side(let id):
            return chatModel(forChatId: id)
        case .draft:
            return draft
        }
    }

    public func chatModel(forChatId id: String) -> ChatModel? {
        if mainChat.chat?.id == id {
            return mainChat
        }
        if let existing = cache[id] {
            return existing
        }
        if let chat = sideChats.first(where: { $0.id == id }) {
            return chatModel(for: chat)
        }
        return nil
    }

    public func startDraft() -> ChatModel {
        if let draft {
            return draft
        }
        let model = ChatModel(
            chat: nil,
            service: service,
            isMain: false,
            createChat: { [weak self] title in
                guard let self else {
                    throw CancellationError()
                }
                return try await self.service.createChat(
                    botId: self.assistant.bot.id,
                    title: title
                )
            }
        )
        model.onChatCreated = { [weak self, weak model] chat in
            guard let self, let model else {
                return
            }
            self.registerDraftChat(chat, model: model)
        }
        draft = model
        return model
    }

    public func stopAll() {
        mainChat.stop()
        for model in cache.values {
            model.stop()
        }
        draft?.stop()
    }

    public func updateAssistant(bot: Bot) {
        assistant = Assistant(bot: bot, mainChat: assistant.mainChat)
    }

    private func registerDraftChat(_ chat: Chat, model: ChatModel) {
        if draft === model {
            draft = nil
        }
        cache[chat.id] = model
        sideChats.removeAll { $0.id == chat.id }
        sideChats.insert(chat, at: 0)
        sideChatsProblem = nil
        onChatCreated?(chat)
    }
}
