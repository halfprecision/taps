import Foundation
import Observation

@MainActor
@Observable
public final class TasksModel {
    public private(set) var tasks: [TaskListItem] = []
    public private(set) var isLoading = false
    public private(set) var hasLoaded = false
    public private(set) var problem: ConnectionProblem?
    public private(set) var statusFilter: TaskStatus?
    public private(set) var isWorking = false
    public private(set) var actionProblem: String?
    public private(set) var detail: TaskDetail?
    public private(set) var detailProblem: String?
    @ObservationIgnored public var onRoutineTaskChanged: (@MainActor (String) -> Void)?

    private let botId: String
    private let service: any TapsService
    private let pause: @Sendable (Duration) async throws -> Void
    @ObservationIgnored private var generation = 0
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

    public var workItems: [WorkItem] {
        return tasks.map { task in
            WorkItem(task: task)
        }
    }

    public func workItem(id: String) -> WorkItem? {
        if let detail, detail.task.id == id {
            return WorkItem(task: detail.task.item, events: detail.events)
        }
        if let task = tasks.first(where: { $0.id == id }) {
            return WorkItem(task: task)
        }
        return nil
    }

    public func task(id: String) -> TaskListItem? {
        if let detail, detail.task.id == id {
            return detail.task.item
        }
        return tasks.first(where: { $0.id == id })
    }

    public func load() async {
        generation += 1
        let currentGeneration = generation
        pendingUpsertIDs.removeAll()
        isLoading = true
        do {
            let fetched = try await service.listTasks(
                botId: botId,
                status: statusFilter,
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
            tasks = mergedList(from: fetched)
            problem = nil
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
            problem = ConnectionProblem(error)
            isLoading = false
        }
    }

    public func setFilter(_ status: TaskStatus?) async {
        guard statusFilter != status else {
            return
        }
        statusFilter = status
        if let status {
            tasks.removeAll { $0.status != status }
        }
        await load()
    }

    public func create(
        title: String,
        prompt: String,
        chatId: String? = nil
    ) async -> TaskRecord? {
        guard !isWorking else {
            return nil
        }
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedTitle.isEmpty {
            actionProblem = "Give the task a title."
            return nil
        }
        let trimmedPrompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedPrompt.isEmpty {
            actionProblem = "Say what the task should do."
            return nil
        }
        isWorking = true
        actionProblem = nil
        defer {
            isWorking = false
        }
        do {
            let record = try await service.createTask(
                botId: botId,
                title: trimmedTitle,
                prompt: trimmedPrompt,
                chatId: chatId
            )
            if Task.isCancelled {
                return nil
            }
            upsert(record.item)
            await load()
            return record
        } catch {
            if Task.isCancelled || error is CancellationError {
                return nil
            }
            actionProblem = Self.problemText(for: error, isCreate: true)
            return nil
        }
    }

    public func cancel(id: String) async -> Bool {
        guard !isWorking else {
            return false
        }
        isWorking = true
        actionProblem = nil
        defer {
            isWorking = false
        }
        do {
            let record = try await service.cancelTask(id: id)
            if Task.isCancelled {
                return false
            }
            upsert(record.item)
            await load()
            return true
        } catch {
            if Task.isCancelled || error is CancellationError {
                return false
            }
            if let taps = error as? TapsClientError,
               case .server(status: 409, code: let code, message: _) = taps,
               code == "task_finished" {
                actionProblem = Self.problemText(for: error)
                await load()
                return false
            }
            if Self.isNotFound(error) {
                actionProblem = "That task no longer exists."
                removeTask(id: id)
                return false
            }
            actionProblem = Self.problemText(for: error)
            return false
        }
    }

    public func delete(id: String) async -> Bool {
        guard !isWorking else {
            return false
        }
        isWorking = true
        actionProblem = nil
        defer {
            isWorking = false
        }
        let routineId = task(id: id)?.routineId
        do {
            try await service.deleteTask(id: id)
            if Task.isCancelled {
                return false
            }
            pendingUpsertIDs.remove(id)
            removeTask(id: id)
            if let routineId {
                onRoutineTaskChanged?(routineId)
            }
            return true
        } catch {
            if Task.isCancelled || error is CancellationError {
                return false
            }
            if Self.isNotFound(error) {
                actionProblem = "That task no longer exists."
                pendingUpsertIDs.remove(id)
                removeTask(id: id)
                if let routineId {
                    onRoutineTaskChanged?(routineId)
                }
                return false
            }
            actionProblem = Self.problemText(for: error)
            return false
        }
    }

    public func clearFinished() async -> Bool {
        guard !isWorking else {
            return false
        }
        let finished = tasks.filter { $0.status.isFinished }
        guard !finished.isEmpty else {
            return true
        }
        isWorking = true
        actionProblem = nil
        defer {
            isWorking = false
        }
        for item in finished {
            if Task.isCancelled {
                return false
            }
            do {
                try await service.deleteTask(id: item.id)
                if Task.isCancelled {
                    return false
                }
                pendingUpsertIDs.remove(item.id)
                removeTask(id: item.id)
                if let routineId = item.routineId {
                    onRoutineTaskChanged?(routineId)
                }
            } catch {
                if Task.isCancelled || error is CancellationError {
                    return false
                }
                if Self.isNotFound(error) {
                    pendingUpsertIDs.remove(item.id)
                    removeTask(id: item.id)
                    if let routineId = item.routineId {
                        onRoutineTaskChanged?(routineId)
                    }
                    continue
                }
                actionProblem = Self.problemText(for: error)
                return false
            }
        }
        return true
    }

    public func clearActionProblem() {
        actionProblem = nil
    }

    /// Follows the bot's tasks until the Swift task is cancelled. Ending this
    /// closes the connection; the tasks keep running on the server.
    public func watch() async {
        var delay: Duration = .seconds(1)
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
                        if let item = event.task {
                            upsert(item)
                        } else if case .deleted(let taskId, let botId, _) = event {
                            guard botId == self.botId else {
                                continue
                            }
                            let routineId = task(id: taskId)?.routineId
                            pendingUpsertIDs.remove(taskId)
                            removeTask(id: taskId)
                            if let routineId {
                                onRoutineTaskChanged?(routineId)
                            }
                        }
                    }
                } catch {
                    // Whatever closed the stream, only cancelling the task ends the watch.
                }
                stream.stop()
                if Task.isCancelled {
                    return
                }
            }

            guard let nextDelay = await pauseBeforeRetry(delay) else {
                return
            }
            delay = nextDelay
        }
    }

    /// Follows one task until it finishes or the Swift task is cancelled.
    /// Ending this closes the connection; the task keeps running on the server.
    public func watchDetail(id: String) async {
        if let current = detail, current.task.id != id {
            detail = nil
        }
        detailProblem = nil
        var delay: Duration = .seconds(1)
        watchLoop: while !Task.isCancelled {
            var stream: TaskEventStream?
            do {
                stream = try await service.streamTaskEvents(id: id)
            } catch {
                if Task.isCancelled || error is CancellationError {
                    return
                }
                if Self.isNotFound(error) {
                    detailProblem = "That task no longer exists."
                    removeTask(id: id)
                    return
                }
                stream = nil
            }
            if Task.isCancelled {
                stream?.stop()
                return
            }

            let fetched: TaskDetail
            do {
                fetched = try await service.getTask(id: id)
            } catch {
                stream?.stop()
                if Task.isCancelled || error is CancellationError {
                    return
                }
                if Self.isNotFound(error) {
                    detailProblem = "That task no longer exists."
                    removeTask(id: id)
                    return
                }
                detailProblem = Self.problemText(for: error)
                guard let nextDelay = await pauseBeforeRetry(delay) else {
                    return
                }
                delay = nextDelay
                continue watchLoop
            }
            if Task.isCancelled {
                stream?.stop()
                return
            }
            detailProblem = nil
            let mergedItem = storeFetchedDetail(fetched)
            if mergedItem.status.isFinished && fetched.task.item.status.isFinished {
                stream?.stop()
                return
            }
            guard let opened = stream else {
                guard let nextDelay = await pauseBeforeRetry(delay) else {
                    return
                }
                delay = nextDelay
                continue watchLoop
            }

            // The list's own stream may already have changed the status in `detail`,
            // so compare with what was last fetched.
            var fetchedStatus = fetched.task.item.status
            var terminalFetchFailed = false
            do {
                for try await event in opened {
                    if Task.isCancelled {
                        opened.stop()
                        return
                    }
                    delay = .seconds(1)
                    switch event {
                    case .progress(let taskId, _, _, let record):
                        if taskId == id && record.taskId == id {
                            insertProgressEvent(record, taskID: id)
                        }
                    case .created(let item), .updated(let item):
                        upsert(item)
                        if item.status != fetchedStatus {
                            do {
                                let extra = try await service.getTask(id: id)
                                if Task.isCancelled {
                                    opened.stop()
                                    return
                                }
                                fetchedStatus = extra.task.item.status
                                storeFetchedDetail(extra)
                            } catch {
                                if Task.isCancelled || error is CancellationError {
                                    opened.stop()
                                    return
                                }
                            }
                        }
                    case .completed(let item), .failed(let item), .canceled(let item):
                        upsert(item)
                        do {
                            let final = try await service.getTask(id: id)
                            if Task.isCancelled {
                                opened.stop()
                                return
                            }
                            detailProblem = nil
                            storeFetchedDetail(final)
                            opened.stop()
                            return
                        } catch {
                            opened.stop()
                            if Task.isCancelled || error is CancellationError {
                                return
                            }
                            terminalFetchFailed = true
                        }
                    case .deleted(let taskId, _, _):
                        guard taskId == id else {
                            break
                        }
                        pendingUpsertIDs.remove(id)
                        removeTask(id: id)
                        detailProblem = nil
                        opened.stop()
                        return
                    case .approvalCreated, .approvalUpdated, .unknown:
                        break
                    }
                    if terminalFetchFailed {
                        break
                    }
                }
            } catch {
                // Whatever closed the stream, only cancelling the task ends the watch.
            }
            opened.stop()
            if Task.isCancelled {
                return
            }
            guard let nextDelay = await pauseBeforeRetry(delay) else {
                return
            }
            delay = nextDelay
        }
    }

    private func upsert(_ item: TaskListItem) {
        guard item.botId == botId else {
            return
        }
        let knownInList = tasks.first(where: { $0.id == item.id })
        var merged = Self.merged(known: knownInList, incoming: item)
        if let current = detail, current.task.id == item.id {
            let mergedForDetail = Self.merged(known: current.task.item, incoming: merged)
            detail = TaskDetail(
                task: TaskRecord(
                    item: mergedForDetail,
                    prompt: current.task.prompt,
                    result: current.task.result
                ),
                events: current.events
            )
            merged = mergedForDetail
        }
        pendingUpsertIDs.insert(merged.id)
        if let routineId = merged.routineId {
            onRoutineTaskChanged?(routineId)
        }
        if let statusFilter, merged.status != statusFilter {
            tasks.removeAll { $0.id == merged.id }
            return
        }
        if let index = tasks.firstIndex(where: { $0.id == merged.id }) {
            tasks[index] = merged
        } else {
            let index = tasks.firstIndex(where: { $0.createdAt <= merged.createdAt }) ?? tasks.endIndex
            tasks.insert(merged, at: index)
        }
    }

    private func mergedList(from fetched: [TaskListItem]) -> [TaskListItem] {
        let pendingIDs = pendingUpsertIDs
        var respondedIDs: Set<String> = []
        for item in fetched where item.botId == botId {
            respondedIDs.insert(item.id)
        }
        var entries: [(item: TaskListItem, order: Int, isPending: Bool)] = []
        var order = 0
        for incoming in fetched where incoming.botId == botId {
            let known = knownItem(for: incoming.id)
            let merged = Self.merged(known: known, incoming: incoming)
            if let statusFilter, merged.status != statusFilter {
                continue
            }
            entries.append((merged, order, false))
            order += 1
        }
        for id in pendingIDs where !respondedIDs.contains(id) {
            guard let current = tasks.first(where: { $0.id == id }) else {
                continue
            }
            if let statusFilter, current.status != statusFilter {
                continue
            }
            entries.append((current, order, true))
            order += 1
        }
        entries.sort { first, second in
            if first.item.createdAt != second.item.createdAt {
                return first.item.createdAt > second.item.createdAt
            }
            if first.isPending != second.isPending {
                return first.isPending
            }
            return first.order < second.order
        }
        return entries.map { entry in
            entry.item
        }
    }

    private func knownItem(for id: String) -> TaskListItem? {
        let listed = tasks.first(where: { $0.id == id })
        guard let detail, detail.task.id == id else {
            return listed
        }
        if let listed {
            return Self.merged(known: detail.task.item, incoming: listed)
        }
        return detail.task.item
    }

    @discardableResult
    private func storeFetchedDetail(_ fetched: TaskDetail) -> TaskListItem {
        let known = knownItem(for: fetched.task.id)
        let mergedItem = Self.merged(known: known, incoming: fetched.task.item)
        var eventsByID: [Int: TaskEventRecord] = [:]
        if let current = detail, current.task.id == fetched.task.id {
            for event in current.events {
                eventsByID[event.id] = event
            }
        }
        for event in fetched.events {
            eventsByID[event.id] = event
        }
        let events = eventsByID.values.sorted { first, second in
            return first.id < second.id
        }
        detail = TaskDetail(
            task: TaskRecord(
                item: mergedItem,
                prompt: fetched.task.prompt,
                result: fetched.task.result
            ),
            events: events
        )
        upsert(mergedItem)
        return mergedItem
    }

    private func insertProgressEvent(_ record: TaskEventRecord, taskID: String) {
        guard let current = detail, current.task.id == taskID else {
            return
        }
        if current.events.contains(where: { $0.id == record.id }) {
            return
        }
        var events = current.events
        let index = events.firstIndex(where: { $0.id > record.id }) ?? events.endIndex
        events.insert(record, at: index)
        detail = TaskDetail(task: current.task, events: events)
    }

    private func removeTask(id: String) {
        tasks.removeAll { $0.id == id }
        if let detail, detail.task.id == id {
            self.detail = nil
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

    private static func merged(known: TaskListItem?, incoming: TaskListItem) -> TaskListItem {
        guard let known else {
            return incoming
        }
        if known.status.isFinished && !incoming.status.isFinished {
            return known
        }
        if incoming.updatedAt < known.updatedAt {
            return known
        }
        return incoming
    }

    private static func isNotFound(_ error: any Error) -> Bool {
        if let taps = error as? TapsClientError,
           case .server(status: 404, code: _, message: _) = taps {
            return true
        }
        return false
    }

    private static func problemText(for error: any Error, isCreate: Bool = false) -> String {
        if let taps = error as? TapsClientError {
            if case .server(status: 404, code: _, message: let message) = taps {
                if !isCreate {
                    return "That task no longer exists."
                }
                if let message, !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    return message
                }
                let connection = ConnectionProblem.server(nil)
                return "\(connection.title). \(connection.advice)"
            }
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
