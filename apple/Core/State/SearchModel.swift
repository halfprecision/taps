import Foundation
import Observation

@MainActor
@Observable
public final class SearchModel {
    public enum Phase: Equatable, Sendable {
        case idle
        case loading
        case loaded([SearchResult])
        case failed(ConnectionProblem)
    }

    public private(set) var query: String = ""
    public private(set) var phase: Phase = .idle

    @ObservationIgnored private let service: any TapsService
    @ObservationIgnored private let adminToken: @MainActor () -> String?
    @ObservationIgnored private let debounce: Duration
    @ObservationIgnored private let pause: @Sendable (Duration) async throws -> Void
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var generation = 0

    public init(
        service: any TapsService,
        adminToken: @escaping @MainActor () -> String? = { nil },
        debounce: Duration = .milliseconds(250),
        pause: @escaping @Sendable (Duration) async throws -> Void = {
            try await Task.sleep(for: $0)
        }
    ) {
        self.service = service
        self.adminToken = adminToken
        self.debounce = debounce
        self.pause = pause
    }

    public var groups: [SearchResultGroup] {
        guard case .loaded(let results) = phase else {
            return []
        }
        var groups: [SearchResultGroup] = []
        let chatsAndMessages = results.filter { $0.type == .chat || $0.type == .message }
        if !chatsAndMessages.isEmpty {
            groups.append(SearchResultGroup(kind: .chatsAndMessages, items: chatsAndMessages))
        }
        let pages = results.filter { $0.type == .page }
        if !pages.isEmpty {
            groups.append(SearchResultGroup(kind: .pages, items: pages))
        }
        let tasks = results.filter { $0.type == .task }
        if !tasks.isEmpty {
            groups.append(SearchResultGroup(kind: .tasks, items: tasks))
        }
        let memories = results.filter { $0.type == .memory }
        if !memories.isEmpty {
            groups.append(SearchResultGroup(kind: .memories, items: memories))
        }
        return groups
    }

    public func updateQuery(_ newQuery: String) {
        query = newQuery
        task?.cancel()
        task = nil
        generation += 1
        let currentGeneration = generation
        let trimmed = newQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            phase = .idle
            return
        }
        task = Task { [weak self] in
            guard let self else {
                return
            }
            do {
                try await self.pause(self.debounce)
            } catch {
                return
            }
            guard !Task.isCancelled, self.generation == currentGeneration else {
                return
            }
            self.phase = .loading
            let token = self.adminToken()
            do {
                let response = try await self.service.search(
                    query: trimmed,
                    types: nil,
                    limit: 20,
                    adminToken: token
                )
                guard !Task.isCancelled, self.generation == currentGeneration else {
                    return
                }
                self.phase = .loaded(response.results)
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, self.generation == currentGeneration else {
                    return
                }
                self.phase = .failed(ConnectionProblem(error))
            }
        }
    }

    public func retry() {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return
        }
        task?.cancel()
        task = nil
        generation += 1
        let currentGeneration = generation
        phase = .loading
        task = Task { [weak self] in
            guard let self else {
                return
            }
            let token = self.adminToken()
            do {
                let response = try await self.service.search(
                    query: trimmed,
                    types: nil,
                    limit: 20,
                    adminToken: token
                )
                guard !Task.isCancelled, self.generation == currentGeneration else {
                    return
                }
                self.phase = .loaded(response.results)
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, self.generation == currentGeneration else {
                    return
                }
                self.phase = .failed(ConnectionProblem(error))
            }
        }
    }

    public func clear() {
        task?.cancel()
        task = nil
        generation += 1
        query = ""
        phase = .idle
    }
}

public enum SearchNavigationAction: Equatable, Sendable {
    case openMainChat(messageId: String?)
    case openSideChat(chatId: String, messageId: String?)
    case openPage(pageId: String)
    case openTask(taskId: String)
    case showMemory(SearchResult)
}

public enum SearchNavigation {
    public static func resolve(result: SearchResult, mainChatId: String) -> SearchNavigationAction? {
        switch result.type {
        case .chat:
            let chatId = result.chatId ?? result.id
            if chatId == mainChatId {
                return .openMainChat(messageId: nil)
            }
            return .openSideChat(chatId: chatId, messageId: nil)
        case .message:
            guard let chatId = result.chatId else {
                return nil
            }
            let messageId = result.messageId ?? result.id
            if chatId == mainChatId {
                return .openMainChat(messageId: messageId)
            }
            return .openSideChat(chatId: chatId, messageId: messageId)
        case .page:
            return .openPage(pageId: result.pageId ?? result.id)
        case .task:
            return .openTask(taskId: result.taskId ?? result.id)
        case .memory:
            return .showMemory(result)
        }
    }

    @MainActor
    public static func dispatch(
        result: SearchResult,
        navigation: NavigationModel,
        mainChatId: String,
        onShowMemory: (SearchResult) -> Void
    ) {
        guard let action = resolve(result: result, mainChatId: mainChatId) else {
            return
        }
        switch action {
        case .openMainChat(let messageId):
            navigation.openMainChat(messageId: messageId)
        case .openSideChat(let chatId, let messageId):
            navigation.openSideChat(id: chatId, messageId: messageId)
        case .openPage(let pageId):
            navigation.openPage(id: pageId)
        case .openTask(let taskId):
            navigation.openTask(id: taskId)
        case .showMemory(let memory):
            onShowMemory(memory)
        }
    }
}
