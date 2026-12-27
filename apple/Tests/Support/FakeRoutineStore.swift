import Foundation
import Synchronization
@testable import TapsCore

struct RoutineListCall: Equatable, Sendable {
    let botId: String?
    let limit: Int?
}

struct RoutineRunListCall: Equatable, Sendable {
    let id: String
    let limit: Int?
}

struct RoutineUpdateCall: Equatable, Sendable {
    let id: String
    let patch: RoutinePatch
}

enum RoutineServiceCall: Equatable, Sendable {
    case list(botId: String?, limit: Int?)
    case get(id: String)
    case create(RoutineCreate)
    case update(id: String, patch: RoutinePatch)
    case delete(id: String)
    case runNow(id: String)
    case listRuns(id: String, limit: Int?)
}

final class FakeRoutineStore: Sendable {
    private struct State: Sendable {
        var routines: [Routine] = []
        var runsByRoutine: [String: [RoutineRun]] = [:]
        var listError: TapsClientError?
        var getError: TapsClientError?
        var createError: TapsClientError?
        var updateError: TapsClientError?
        var deleteError: TapsClientError?
        var runNowError: TapsClientError?
        var runsError: TapsClientError?
        var listGate: AsyncGate?
        var getGate: AsyncGate?
        var writeGate: AsyncGate?
        var runsGate: AsyncGate?
        var calls: [RoutineServiceCall] = []
        var nextNumber = 1
        var nextTaskNumber = 1
        var createResult: Routine?
        var updateResult: Routine?
        var runNowResult: TaskRecord?
    }

    private let state = Mutex(State())

    var calls: [RoutineServiceCall] {
        state.withLock { $0.calls }
    }

    var storedRoutines: [Routine] {
        state.withLock { $0.routines }
    }

    func setRoutines(_ routines: [Routine]) {
        state.withLock { $0.routines = routines }
    }

    func setRuns(_ runs: [RoutineRun], for routineId: String) {
        state.withLock { $0.runsByRoutine[routineId] = runs }
    }

    func setListError(_ error: TapsClientError?) {
        state.withLock { $0.listError = error }
    }

    func setGetError(_ error: TapsClientError?) {
        state.withLock { $0.getError = error }
    }

    func setCreateError(_ error: TapsClientError?) {
        state.withLock { $0.createError = error }
    }

    func setUpdateError(_ error: TapsClientError?) {
        state.withLock { $0.updateError = error }
    }

    func setDeleteError(_ error: TapsClientError?) {
        state.withLock { $0.deleteError = error }
    }

    func setRunNowError(_ error: TapsClientError?) {
        state.withLock { $0.runNowError = error }
    }

    func setRunsError(_ error: TapsClientError?) {
        state.withLock { $0.runsError = error }
    }

    func setListGate(_ gate: AsyncGate?) {
        state.withLock { $0.listGate = gate }
    }

    func setGetGate(_ gate: AsyncGate?) {
        state.withLock { $0.getGate = gate }
    }

    func setWriteGate(_ gate: AsyncGate?) {
        state.withLock { $0.writeGate = gate }
    }

    func setRunsGate(_ gate: AsyncGate?) {
        state.withLock { $0.runsGate = gate }
    }

    func setCreateResult(_ routine: Routine?) {
        state.withLock { $0.createResult = routine }
    }

    func setUpdateResult(_ routine: Routine?) {
        state.withLock { $0.updateResult = routine }
    }

    func setRunNowResult(_ task: TaskRecord?) {
        state.withLock { $0.runNowResult = task }
    }

    func listRoutines(botId: String?, limit: Int?) async throws -> [Routine] {
        let gate = state.withLock { state -> AsyncGate? in
            state.calls.append(.list(botId: botId, limit: limit))
            return state.listGate
        }
        if let gate {
            await gate.wait()
        }
        if Task.isCancelled {
            throw CancellationError()
        }
        let outcome = state.withLock { state -> Result<[Routine], TapsClientError> in
            if let error = state.listError {
                return .failure(error)
            }
            var matched = state.routines
            if let botId {
                matched = matched.filter { $0.botId == botId }
            }
            if let limit {
                matched = Array(matched.prefix(max(0, limit)))
            }
            return .success(matched)
        }
        return try outcome.get()
    }

    func getRoutine(id: String) async throws -> Routine {
        let gate = state.withLock { state -> AsyncGate? in
            state.calls.append(.get(id: id))
            return state.getGate
        }
        if let gate {
            await gate.wait()
        }
        if Task.isCancelled {
            throw CancellationError()
        }
        return try state.withLock { state in
            if let error = state.getError {
                throw error
            }
            guard let routine = state.routines.first(where: { $0.id == id }) else {
                throw Self.notFound()
            }
            return routine
        }
    }

    func createRoutine(_ create: RoutineCreate) async throws -> Routine {
        let gate = state.withLock { state -> AsyncGate? in
            state.calls.append(.create(create))
            return state.writeGate
        }
        if let gate {
            await gate.wait()
        }
        if Task.isCancelled {
            throw CancellationError()
        }
        return try state.withLock { state in
            if let error = state.createError {
                throw error
            }
            if let result = state.createResult {
                return result
            }
            let enabled = create.enabled ?? true
            let number = state.nextNumber
            state.nextNumber += 1
            let created = Routine(
                id: "r\(number)",
                botId: create.botId,
                title: create.title,
                prompt: create.prompt,
                schedule: create.schedule,
                timeZone: create.timeZone,
                enabled: enabled,
                nextRunAt: enabled ? testDate(2000) : nil,
                lastRun: nil,
                createdAt: testDate(Double(2000 + number)),
                updatedAt: testDate(Double(2000 + number))
            )
            state.routines.append(created)
            return created
        }
    }

    func updateRoutine(id: String, _ patch: RoutinePatch) async throws -> Routine {
        let gate = state.withLock { state -> AsyncGate? in
            state.calls.append(.update(id: id, patch: patch))
            return state.writeGate
        }
        if let gate {
            await gate.wait()
        }
        if Task.isCancelled {
            throw CancellationError()
        }
        return try state.withLock { state in
            if let error = state.updateError {
                throw error
            }
            guard let index = state.routines.firstIndex(where: { $0.id == id }) else {
                throw Self.notFound()
            }
            if let override = state.updateResult {
                state.routines[index] = override
                return override
            }
            let existing = state.routines[index]
            let title = patch.title ?? existing.title
            let prompt = patch.prompt ?? existing.prompt
            let schedule = patch.schedule ?? existing.schedule
            let timeZone = patch.timeZone ?? existing.timeZone
            let enabled = patch.enabled ?? existing.enabled
            let scheduleChanged = schedule != existing.schedule || timeZone != existing.timeZone
            let nextRunAt: Date?
            if !enabled {
                nextRunAt = nil
            } else if scheduleChanged || !existing.enabled || existing.nextRunAt == nil {
                nextRunAt = testDate(3000)
            } else {
                nextRunAt = existing.nextRunAt
            }
            let updated = Routine(
                id: existing.id,
                botId: existing.botId,
                title: title,
                prompt: prompt,
                schedule: schedule,
                timeZone: timeZone,
                enabled: enabled,
                nextRunAt: nextRunAt,
                lastRun: existing.lastRun,
                createdAt: existing.createdAt,
                updatedAt: testDate(existing.updatedAt.timeIntervalSince1970 + 1)
            )
            state.routines[index] = updated
            return updated
        }
    }

    func deleteRoutine(id: String) async throws {
        let gate = state.withLock { state -> AsyncGate? in
            state.calls.append(.delete(id: id))
            return state.writeGate
        }
        if let gate {
            await gate.wait()
        }
        if Task.isCancelled {
            throw CancellationError()
        }
        try state.withLock { state in
            if let error = state.deleteError {
                throw error
            }
            guard state.routines.contains(where: { $0.id == id }) else {
                throw Self.notFound()
            }
            state.routines.removeAll { $0.id == id }
            state.runsByRoutine.removeValue(forKey: id)
        }
    }

    func runRoutine(id: String) async throws -> TaskRecord {
        let gate = state.withLock { state -> AsyncGate? in
            state.calls.append(.runNow(id: id))
            return state.writeGate
        }
        if let gate {
            await gate.wait()
        }
        if Task.isCancelled {
            throw CancellationError()
        }
        return try state.withLock { state in
            if let error = state.runNowError {
                throw error
            }
            if let result = state.runNowResult {
                return result
            }
            guard let routine = state.routines.first(where: { $0.id == id }) else {
                throw Self.notFound()
            }
            let number = state.nextTaskNumber
            state.nextTaskNumber += 1
            let taskId = "rt\(number)"
            let item = TaskListItem(
                id: taskId,
                botId: routine.botId,
                chatId: nil,
                title: routine.title,
                status: .queued,
                summary: nil,
                error: nil,
                createdAt: testDate(4000),
                updatedAt: testDate(4000),
                startedAt: nil,
                completedAt: nil,
                routineId: routine.id
            )
            return TaskRecord(item: item, prompt: routine.prompt, result: nil)
        }
    }

    func listRoutineRuns(id: String, limit: Int?) async throws -> [RoutineRun] {
        let gate = state.withLock { state -> AsyncGate? in
            state.calls.append(.listRuns(id: id, limit: limit))
            return state.runsGate
        }
        if let gate {
            await gate.wait()
        }
        if Task.isCancelled {
            throw CancellationError()
        }
        return try state.withLock { state in
            if let error = state.runsError {
                throw error
            }
            guard state.routines.contains(where: { $0.id == id }) else {
                throw Self.notFound()
            }
            var runs = state.runsByRoutine[id] ?? []
            if let limit {
                runs = Array(runs.prefix(max(0, limit)))
            }
            return runs
        }
    }

    private static func notFound() -> TapsClientError {
        .server(status: 404, code: "not_found", message: "Not found.")
    }
}

extension FakeTapsService {
    func listRoutines(botId: String?, limit: Int?) async throws -> [Routine] {
        try await routineStore.listRoutines(botId: botId, limit: limit)
    }

    func getRoutine(id: String) async throws -> Routine {
        try await routineStore.getRoutine(id: id)
    }

    func createRoutine(_ routine: RoutineCreate) async throws -> Routine {
        try await routineStore.createRoutine(routine)
    }

    func updateRoutine(id: String, _ patch: RoutinePatch) async throws -> Routine {
        try await routineStore.updateRoutine(id: id, patch)
    }

    func deleteRoutine(id: String) async throws {
        try await routineStore.deleteRoutine(id: id)
    }

    func runRoutine(id: String) async throws -> TaskRecord {
        try await routineStore.runRoutine(id: id)
    }

    func listRoutineRuns(id: String, limit: Int?) async throws -> [RoutineRun] {
        try await routineStore.listRoutineRuns(id: id, limit: limit)
    }
}
