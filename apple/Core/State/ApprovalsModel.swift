import Foundation
import Observation

@MainActor
@Observable
public final class ApprovalsModel {
    public private(set) var pending: [Approval] = []
    public var openedID: String?
    public private(set) var workingIDs: Set<String> = []
    public private(set) var loadProblem: ConnectionProblem?
    public private(set) var isLoading = false
    public private(set) var hasLoaded = false

    @ObservationIgnored public var onChatChanged: (@MainActor (String) -> Void)?
    @ObservationIgnored public var onReconnect: (@MainActor () -> Void)?

    private let botId: String
    private let service: any TapsService
    private let pause: @Sendable (Duration) async throws -> Void
    private var actionProblems: [String: String] = [:]
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var resolvedIDs: Set<String> = []
    @ObservationIgnored private var pendingUpsertIDs: Set<String> = []

    public init(
        botId: String,
        service: any TapsService,
        pause: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.botId = botId
        self.service = service
        self.pause = pause
    }

    public var opened: Approval? {
        guard let openedID else {
            return nil
        }
        return pending.first { $0.id == openedID }
    }

    public func open(_ approval: Approval) {
        openedID = approval.id
    }

    public func close() {
        openedID = nil
    }

    public func isWorking(_ approval: Approval) -> Bool {
        workingIDs.contains(approval.id)
    }

    public func problem(for approval: Approval) -> String? {
        problem(for: approval.id)
    }

    public func problem(for id: String) -> String? {
        actionProblems[id]
    }

    public func pending(chatId: String) -> [Approval] {
        pending.filter { $0.chatId == chatId }
    }

    public func pending(taskId: String) -> [Approval] {
        pending.filter { $0.taskId == taskId }
    }

    public func position(of approval: Approval) -> String? {
        position(of: approval.id)
    }

    public func position(of id: String) -> String? {
        guard pending.count > 1,
              let index = pending.firstIndex(where: { $0.id == id }) else {
            return nil
        }
        return "\(index + 1) of \(pending.count)"
    }

    public func load() async {
        generation += 1
        let currentGeneration = generation
        pendingUpsertIDs.removeAll()
        isLoading = true
        do {
            let fetched = try await service.listApprovals(
                botId: botId,
                status: .pending,
                limit: 200
            )
            if Task.isCancelled {
                if currentGeneration == generation {
                    isLoading = false
                }
                return
            }
            guard currentGeneration == generation else {
                return
            }
            var byID: [String: Approval] = [:]
            let upserted = pendingUpsertIDs
            for item in fetched where item.status == .pending && !resolvedIDs.contains(item.id) {
                if upserted.contains(item.id),
                   let current = pending.first(where: { $0.id == item.id }) {
                    byID[item.id] = current
                } else {
                    byID[item.id] = item
                }
            }
            for id in upserted where !resolvedIDs.contains(id) {
                guard byID[id] == nil,
                      let current = pending.first(where: { $0.id == id }),
                      current.status == .pending else {
                    continue
                }
                byID[id] = current
            }
            pending = Self.sorted(Array(byID.values))
            reconcileOpened()
            loadProblem = nil
            hasLoaded = true
            isLoading = false
        } catch is CancellationError {
            if currentGeneration == generation {
                isLoading = false
            }
        } catch {
            if Task.isCancelled {
                if currentGeneration == generation {
                    isLoading = false
                }
                return
            }
            guard currentGeneration == generation else {
                return
            }
            if Self.isNotFound(error) {
                pending = []
                reconcileOpened()
                loadProblem = nil
                hasLoaded = true
                isLoading = false
                return
            }
            loadProblem = ConnectionProblem(error)
            isLoading = false
        }
    }

    public func answer(_ approval: Approval, with answer: ApprovalAnswer) async {
        guard !workingIDs.contains(approval.id) else {
            return
        }
        workingIDs.insert(approval.id)
        actionProblems.removeValue(forKey: approval.id)
        defer {
            workingIDs.remove(approval.id)
        }
        do {
            _ = try await service.answerApproval(id: approval.id, answer)
            rememberResolved(approval.id)
        } catch is CancellationError {
            return
        } catch {
            if Task.isCancelled {
                return
            }
            if let taps = error as? TapsClientError {
                switch taps {
                case .server(status: 404, code: _, message: _):
                    rememberResolved(approval.id)
                    return
                case .server(status: 409, code: _, message: _):
                    rememberResolved(approval.id)
                    await load()
                    return
                default:
                    break
                }
            }
            actionProblems[approval.id] = Self.problemText(for: error)
        }
    }

    /// Follows the bot's task and approval events until the Swift task is cancelled.
    /// Closing it only closes the connection; work keeps running on the server.
    public func watch() async {
        var delay: Duration = .seconds(1)
        var needsReconnect = false
        while !Task.isCancelled {
            var stream: TaskEventStream?
            do {
                let opened = try await service.streamAllTaskEvents(botId: botId)
                if Task.isCancelled {
                    opened.stop()
                    return
                }
                stream = opened
            } catch {
                if Task.isCancelled || error is CancellationError {
                    return
                }
                stream = nil
            }

            if stream != nil {
                if needsReconnect {
                    onReconnect?()
                }
                needsReconnect = false
            } else {
                needsReconnect = true
            }

            await load()
            if Task.isCancelled {
                stream?.stop()
                return
            }

            if let stream {
                do {
                    for try await event in stream {
                        if Task.isCancelled {
                            stream.stop()
                            return
                        }
                        delay = .seconds(1)
                        handle(event)
                    }
                } catch {
                    // Whatever closed the stream, only cancelling the task ends the watch.
                }
                stream.stop()
                if Task.isCancelled {
                    return
                }
                needsReconnect = true
            }

            guard let nextDelay = await pauseBeforeRetry(delay) else {
                return
            }
            delay = nextDelay
        }
    }

    private func handle(_ event: TaskStreamEvent) {
        switch event {
        case .approvalCreated(let approval):
            upsertPending(approval)
        case .approvalUpdated(let approval):
            if approval.status == .pending {
                upsertPending(approval)
            } else {
                rememberResolved(approval.id)
            }
            if let chatId = approval.chatId {
                onChatChanged?(chatId)
            }
        case .completed(let task), .failed(let task):
            if let chatId = task.chatId {
                onChatChanged?(chatId)
            }
        case .deleted(_, _, let chatId):
            if let chatId {
                onChatChanged?(chatId)
            }
        case .created, .updated, .canceled, .progress, .unknown:
            break
        }
    }

    private func upsertPending(_ approval: Approval) {
        guard approval.status == .pending else {
            rememberResolved(approval.id)
            return
        }
        guard !resolvedIDs.contains(approval.id) else {
            return
        }
        pending.removeAll { $0.id == approval.id }
        pending.append(approval)
        pending = Self.sorted(pending)
        pendingUpsertIDs.insert(approval.id)
        reconcileOpened()
    }

    private func rememberResolved(_ id: String) {
        resolvedIDs.insert(id)
        pending.removeAll { $0.id == id }
        pendingUpsertIDs.remove(id)
        actionProblems.removeValue(forKey: id)
        if openedID == id {
            openedID = nil
        }
    }

    private func reconcileOpened() {
        guard let openedID else {
            return
        }
        if !pending.contains(where: { $0.id == openedID }) {
            self.openedID = nil
        }
    }

    private static func sorted(_ approvals: [Approval]) -> [Approval] {
        approvals.sorted { first, second in
            if first.createdAt != second.createdAt {
                return first.createdAt < second.createdAt
            }
            return first.id < second.id
        }
    }

    private func pauseBeforeRetry(_ delay: Duration) async -> Duration? {
        if Task.isCancelled {
            return nil
        }
        do {
            try await pause(delay)
        } catch {
            return nil
        }
        if Task.isCancelled {
            return nil
        }
        return Self.nextDelay(after: delay)
    }

    private static func nextDelay(after delay: Duration) -> Duration {
        if delay < .seconds(2) {
            return .seconds(2)
        }
        if delay < .seconds(4) {
            return .seconds(4)
        }
        if delay < .seconds(8) {
            return .seconds(8)
        }
        return .seconds(15)
    }

    private static func isNotFound(_ error: any Error) -> Bool {
        if let taps = error as? TapsClientError,
           case .server(status: 404, code: _, message: _) = taps {
            return true
        }
        return false
    }

    private static func problemText(for error: any Error) -> String {
        if let taps = error as? TapsClientError {
            if case .server(status: _, code: _, message: let message) = taps,
               let message,
               !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return message
            }
        }
        let connection = ConnectionProblem(error)
        return "\(connection.title). \(connection.advice)"
    }
}
