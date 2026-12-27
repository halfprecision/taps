import Foundation
import Observation

@MainActor
@Observable
public final class RoutinesModel {
    public private(set) var routines: [Routine] = []
    public private(set) var isLoading = false
    public private(set) var hasLoaded = false
    public private(set) var problem: ConnectionProblem?
    public private(set) var isWorking = false
    public private(set) var actionProblem: String?
    public private(set) var openRoutine: Routine?
    public private(set) var runs: [RoutineRun] = []
    public private(set) var runsLoading = false
    public private(set) var runsProblem: String?

    private let botId: String
    private let service: any TapsService
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var detailGeneration = 0

    public init(botId: String, service: any TapsService) {
        self.botId = botId
        self.service = service
    }

    public func routine(id: String) -> Routine? {
        if let openRoutine, openRoutine.id == id {
            return openRoutine
        }
        return routines.first(where: { $0.id == id })
    }

    public func load() async {
        generation += 1
        let currentGeneration = generation
        isLoading = true
        do {
            let fetched = try await service.listRoutines(botId: botId, limit: 200)
            if Task.isCancelled {
                if currentGeneration == generation {
                    isLoading = false
                }
                return
            }
            guard currentGeneration == generation else {
                return
            }
            routines = Self.sorted(fetched.filter { $0.botId == botId })
            if let openRoutine,
               let refreshed = routines.first(where: { $0.id == openRoutine.id }) {
                self.openRoutine = refreshed
            }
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

    public func loadDetail(id: String) async {
        detailGeneration += 1
        let currentGeneration = detailGeneration
        if openRoutine?.id != id {
            openRoutine = routines.first(where: { $0.id == id })
            runs = []
        }
        runsLoading = true
        runsProblem = nil
        do {
            let routine = try await service.getRoutine(id: id)
            if Task.isCancelled {
                if currentGeneration == detailGeneration {
                    runsLoading = false
                }
                return
            }
            guard currentGeneration == detailGeneration else {
                return
            }
            openRoutine = routine
            upsert(routine)
        } catch is CancellationError {
            if currentGeneration == detailGeneration {
                runsLoading = false
            }
            return
        } catch {
            if Task.isCancelled {
                if currentGeneration == detailGeneration {
                    runsLoading = false
                }
                return
            }
            guard currentGeneration == detailGeneration else {
                return
            }
            if Self.isNotFound(error) {
                removeRoutine(id: id)
                openRoutine = nil
                runs = []
                runsProblem = "That routine no longer exists."
            } else {
                runsProblem = Self.problemText(for: error)
            }
            runsLoading = false
            return
        }
        do {
            let fetchedRuns = try await service.listRoutineRuns(id: id, limit: 50)
            if Task.isCancelled {
                if currentGeneration == detailGeneration {
                    runsLoading = false
                }
                return
            }
            guard currentGeneration == detailGeneration else {
                return
            }
            runs = fetchedRuns
            runsLoading = false
        } catch is CancellationError {
            if currentGeneration == detailGeneration {
                runsLoading = false
            }
        } catch {
            if Task.isCancelled {
                if currentGeneration == detailGeneration {
                    runsLoading = false
                }
                return
            }
            guard currentGeneration == detailGeneration else {
                return
            }
            if Self.isNotFound(error) {
                removeRoutine(id: id)
                openRoutine = nil
                runs = []
                runsProblem = "That routine no longer exists."
            } else {
                runsProblem = Self.problemText(for: error)
            }
            runsLoading = false
        }
    }

    @discardableResult
    public func create(
        title: String,
        prompt: String,
        schedule: RoutineSchedule,
        timeZone: String,
        enabled: Bool = true
    ) async -> Routine? {
        guard !isWorking else {
            return nil
        }
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedTitle.isEmpty {
            actionProblem = "Give the routine a title."
            return nil
        }
        let trimmedPrompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedPrompt.isEmpty {
            actionProblem = "Say what the routine should do."
            return nil
        }
        isWorking = true
        actionProblem = nil
        defer {
            isWorking = false
        }
        do {
            let created = try await service.createRoutine(RoutineCreate(
                botId: botId,
                title: trimmedTitle,
                prompt: trimmedPrompt,
                schedule: schedule,
                timeZone: timeZone,
                enabled: enabled
            ))
            if Task.isCancelled {
                return nil
            }
            upsert(created)
            return created
        } catch {
            if Task.isCancelled || error is CancellationError {
                return nil
            }
            actionProblem = Self.problemText(for: error, isCreate: true)
            return nil
        }
    }

    @discardableResult
    public func update(id: String, _ patch: RoutinePatch) async -> Routine? {
        guard !isWorking else {
            return nil
        }
        isWorking = true
        actionProblem = nil
        defer {
            isWorking = false
        }
        do {
            let updated = try await service.updateRoutine(id: id, patch)
            if Task.isCancelled {
                return nil
            }
            upsert(updated)
            if openRoutine?.id == id {
                openRoutine = updated
            }
            return updated
        } catch {
            if Task.isCancelled || error is CancellationError {
                return nil
            }
            if Self.isNotFound(error) {
                removeRoutine(id: id)
                if openRoutine?.id == id {
                    openRoutine = nil
                }
                actionProblem = "That routine no longer exists."
            } else {
                actionProblem = Self.problemText(for: error)
            }
            return nil
        }
    }

    @discardableResult
    public func setEnabled(id: String, enabled: Bool) async -> Bool {
        guard !isWorking else {
            return false
        }
        guard let current = routine(id: id) else {
            return false
        }
        if current.enabled == enabled {
            return true
        }
        let previousRoutines = routines
        let previousOpen = openRoutine
        let optimistic = current.with(
            enabled: enabled,
            nextRunAt: enabled ? current.nextRunAt : nil
        )
        upsert(optimistic)
        if openRoutine?.id == id {
            openRoutine = optimistic
        }
        isWorking = true
        actionProblem = nil
        defer {
            isWorking = false
        }
        do {
            let updated = try await service.updateRoutine(
                id: id,
                RoutinePatch(enabled: enabled)
            )
            if Task.isCancelled {
                routines = previousRoutines
                openRoutine = previousOpen
                return false
            }
            upsert(updated)
            if openRoutine?.id == id {
                openRoutine = updated
            }
            return true
        } catch {
            routines = previousRoutines
            openRoutine = previousOpen
            if Task.isCancelled || error is CancellationError {
                return false
            }
            if Self.isNotFound(error) {
                removeRoutine(id: id)
                if openRoutine?.id == id {
                    openRoutine = nil
                }
                actionProblem = "That routine no longer exists."
            } else {
                actionProblem = Self.problemText(for: error)
            }
            return false
        }
    }

    @discardableResult
    public func delete(id: String) async -> Bool {
        guard !isWorking else {
            return false
        }
        isWorking = true
        actionProblem = nil
        defer {
            isWorking = false
        }
        do {
            try await service.deleteRoutine(id: id)
            if Task.isCancelled {
                return false
            }
            removeRoutine(id: id)
            if openRoutine?.id == id {
                openRoutine = nil
                runs = []
            }
            return true
        } catch {
            if Task.isCancelled || error is CancellationError {
                return false
            }
            if Self.isNotFound(error) {
                removeRoutine(id: id)
                if openRoutine?.id == id {
                    openRoutine = nil
                    runs = []
                }
                actionProblem = "That routine no longer exists."
            } else {
                actionProblem = Self.problemText(for: error)
            }
            return false
        }
    }

    @discardableResult
    public func runNow(id: String) async -> TaskRecord? {
        guard !isWorking else {
            return nil
        }
        isWorking = true
        actionProblem = nil
        defer {
            isWorking = false
        }
        do {
            let task = try await service.runRoutine(id: id)
            if Task.isCancelled {
                return nil
            }
            return task
        } catch {
            if Task.isCancelled || error is CancellationError {
                return nil
            }
            if Self.isNotFound(error) {
                removeRoutine(id: id)
                if openRoutine?.id == id {
                    openRoutine = nil
                }
                actionProblem = "That routine no longer exists."
            } else {
                actionProblem = Self.problemText(for: error)
            }
            return nil
        }
    }

    public func clearActionProblem() {
        actionProblem = nil
    }

    public func consecutiveFailures(for routine: Routine) -> Int {
        let source = openRoutine?.id == routine.id ? (openRoutine ?? routine) : routine
        guard let lastRun = source.lastRun, lastRun.status == .failed else {
            return 0
        }
        guard openRoutine?.id == routine.id, !runs.isEmpty else {
            return 1
        }
        var count = 0
        for run in runs {
            if run.status == .failed {
                count += 1
            } else {
                break
            }
        }
        return max(1, count)
    }

    private func upsert(_ routine: Routine) {
        if let index = routines.firstIndex(where: { $0.id == routine.id }) {
            routines[index] = routine
        } else {
            routines.append(routine)
        }
        routines = Self.sorted(routines)
    }

    private func removeRoutine(id: String) {
        routines.removeAll { $0.id == id }
    }

    private static func sorted(_ routines: [Routine]) -> [Routine] {
        routines.sorted { first, second in
            if first.enabled != second.enabled {
                return first.enabled && !second.enabled
            }
            switch (first.nextRunAt, second.nextRunAt) {
            case (nil, nil):
                break
            case (nil, _):
                return false
            case (_, nil):
                return true
            case (.some(let firstDate), .some(let secondDate)):
                if firstDate != secondDate {
                    return firstDate < secondDate
                }
            }
            if first.createdAt != second.createdAt {
                return first.createdAt > second.createdAt
            }
            return first.id > second.id
        }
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
                if isCreate {
                    if let message, !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        return message
                    }
                } else {
                    return "That routine no longer exists."
                }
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
