import Foundation
import TapsCore

extension DemoService {
    func listRoutines(
        botId: String?,
        limit: Int?
    ) async throws -> [Routine] {
        try await warmUp()
        try ensureOnline()
        let filtered = routines.values
            .filter { routine in
                if let botId, routine.botId != botId {
                    return false
                }
                return true
            }
            .sorted { lhs, rhs in
                if lhs.enabled != rhs.enabled {
                    return lhs.enabled && !rhs.enabled
                }
                switch (lhs.nextRunAt, rhs.nextRunAt) {
                case (nil, nil):
                    break
                case (nil, _):
                    return false
                case (_, nil):
                    return true
                case (.some(let left), .some(let right)):
                    if left != right {
                        return left < right
                    }
                }
                if lhs.createdAt != rhs.createdAt {
                    return lhs.createdAt > rhs.createdAt
                }
                return lhs.id > rhs.id
            }
        if let limit {
            return Array(filtered.prefix(max(0, limit)))
        }
        return filtered
    }

    func getRoutine(id: String) async throws -> Routine {
        try await warmUp()
        try ensureOnline()
        guard let routine = routines[id] else {
            throw serverError(status: 404, code: "not_found", message: "That routine no longer exists.")
        }
        return routine
    }

    func createRoutine(_ routine: RoutineCreate) async throws -> Routine {
        try await warmUp()
        try ensureOnline()
        guard routine.botId == bot.id else {
            throw serverError(status: 404, code: "not_found", message: "That assistant no longer exists.")
        }
        let title = routine.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else {
            throw serverError(status: 400, code: "invalid_request", message: "Give the routine a title.")
        }
        let prompt = routine.prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty else {
            throw serverError(status: 400, code: "invalid_request", message: "Say what the routine should do.")
        }
        let validated = try validateRoutineSchedule(
            schedule: routine.schedule,
            timeZone: routine.timeZone
        )
        let now = await clock.now()
        let enabled = routine.enabled ?? true
        let nextRun = enabled
            ? nextRunDate(schedule: validated, timeZone: routine.timeZone, after: now)
            : nil
        let id = "r-new-\(nextRoutineID)"
        nextRoutineID += 1
        let created = Routine(
            id: id,
            botId: routine.botId,
            title: title,
            prompt: prompt,
            schedule: validated,
            timeZone: routine.timeZone,
            enabled: enabled,
            nextRunAt: nextRun,
            lastRun: nil,
            createdAt: now,
            updatedAt: now
        )
        routines[id] = created
        if let nextRun {
            schedule(at: nextRun, action: .routineFire(routineId: id))
        }
        publishProjection()
        return created
    }

    func updateRoutine(id: String, _ patch: RoutinePatch) async throws -> Routine {
        try await warmUp()
        try ensureOnline()
        guard let current = routines[id] else {
            throw serverError(status: 404, code: "not_found", message: "That routine no longer exists.")
        }
        let newTitle = patch.title.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) } ?? current.title
        guard !newTitle.isEmpty else {
            throw serverError(status: 400, code: "invalid_request", message: "Give the routine a title.")
        }
        let newPrompt = patch.prompt.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) } ?? current.prompt
        guard !newPrompt.isEmpty else {
            throw serverError(status: 400, code: "invalid_request", message: "Say what the routine should do.")
        }
        let newTimeZone = patch.timeZone ?? current.timeZone
        let newSchedule = try validateRoutineSchedule(
            schedule: patch.schedule ?? current.schedule,
            timeZone: newTimeZone
        )
        let newEnabled = patch.enabled ?? current.enabled
        let scheduleChanged = patch.schedule != nil || patch.timeZone != nil
        let now = await clock.now()
        let nextRun: Date?
        if !newEnabled {
            nextRun = nil
        } else if scheduleChanged || !current.enabled || current.nextRunAt == nil {
            nextRun = nextRunDate(schedule: newSchedule, timeZone: newTimeZone, after: now)
        } else {
            nextRun = current.nextRunAt
        }
        let updated = Routine(
            id: current.id,
            botId: current.botId,
            title: newTitle,
            prompt: newPrompt,
            schedule: newSchedule,
            timeZone: newTimeZone,
            enabled: newEnabled,
            nextRunAt: nextRun,
            lastRun: current.lastRun,
            createdAt: current.createdAt,
            updatedAt: now
        )
        routines[id] = updated
        cancelScheduled { action in
            if case .routineFire(let compared) = action {
                return compared == id
            }
            return false
        }
        if let nextRun {
            schedule(at: nextRun, action: .routineFire(routineId: id))
        }
        publishProjection()
        return updated
    }

    func deleteRoutine(id: String) async throws {
        try await warmUp()
        try ensureOnline()
        guard routines[id] != nil else {
            throw serverError(status: 404, code: "not_found", message: "That routine no longer exists.")
        }
        routines.removeValue(forKey: id)
        routineRuns.removeValue(forKey: id)
        cancelScheduled { action in
            if case .routineFire(let compared) = action {
                return compared == id
            }
            return false
        }
        publishProjection()
    }

    func runRoutine(id: String) async throws -> TaskRecord {
        try await warmUp()
        try ensureOnline()
        guard let routine = routines[id] else {
            throw serverError(status: 404, code: "not_found", message: "That routine no longer exists.")
        }
        let now = await clock.now()
        let task = insertTask(
            title: routine.title,
            prompt: routine.prompt,
            chatId: nil,
            routineId: id,
            status: .queued,
            now: now
        )
        let run = RoutineRun(
            id: "run-new-\(nextRoutineRunID)",
            routineId: id,
            taskId: task.id,
            trigger: .manual,
            status: .queued,
            scheduledFor: nil,
            summary: nil,
            errorMessage: nil,
            startedAt: now,
            completedAt: nil
        )
        nextRoutineRunID += 1
        var runs = routineRuns[id] ?? []
        runs.insert(run, at: 0)
        routineRuns[id] = runs
        let nextRun = routine.enabled
            ? nextRunDate(schedule: routine.schedule, timeZone: routine.timeZone, after: now)
            : nil
        let updatedRoutine = Routine(
            id: routine.id,
            botId: routine.botId,
            title: routine.title,
            prompt: routine.prompt,
            schedule: routine.schedule,
            timeZone: routine.timeZone,
            enabled: routine.enabled,
            nextRunAt: nextRun,
            lastRun: run,
            createdAt: routine.createdAt,
            updatedAt: now
        )
        routines[id] = updatedRoutine
        if let nextRun, routine.enabled {
            cancelScheduled { action in
                if case .routineFire(let compared) = action {
                    return compared == id
                }
                return false
            }
            schedule(at: nextRun, action: .routineFire(routineId: id))
        }
        schedule(at: now.addingTimeInterval(1), action: .taskStart(taskId: task.id))
        schedule(
            at: now.addingTimeInterval(2),
            action: .taskProgress(taskId: task.id, message: "Running the routine")
        )
        schedule(
            at: now.addingTimeInterval(4),
            action: .taskComplete(
                taskId: task.id,
                summary: "The routine finished.",
                result: "The routine finished."
            )
        )
        publishProjection()
        return task
    }

    func listRoutineRuns(
        id: String,
        limit: Int?
    ) async throws -> [RoutineRun] {
        try await warmUp()
        try ensureOnline()
        guard routines[id] != nil else {
            throw serverError(status: 404, code: "not_found", message: "That routine no longer exists.")
        }
        let sorted = (routineRuns[id] ?? []).sorted { lhs, rhs in
            if lhs.startedAt != rhs.startedAt {
                return lhs.startedAt > rhs.startedAt
            }
            return lhs.id > rhs.id
        }
        if let limit {
            return Array(sorted.prefix(max(0, limit)))
        }
        return sorted
    }

    func handleRoutineFire(routineId: String, at now: Date) {
        guard let routine = routines[routineId], routine.enabled else {
            return
        }
        if let due = routine.nextRunAt, due > now {
            schedule(at: due, action: .routineFire(routineId: routineId))
            return
        }
        let existingRuns = routineRuns[routineId] ?? []
        let active = existingRuns.contains { $0.status.isActive }
        let nextRun = nextRunDate(
            schedule: routine.schedule,
            timeZone: routine.timeZone,
            after: now
        )
        if active {
            let skipped = RoutineRun(
                id: "run-skipped-\(nextRoutineRunID)",
                routineId: routineId,
                taskId: nil,
                trigger: .scheduled,
                status: .skipped,
                scheduledFor: now,
                skipReason: .stillRunning,
                summary: nil,
                errorMessage: nil,
                startedAt: now,
                completedAt: now
            )
            nextRoutineRunID += 1
            var runs = existingRuns
            runs.insert(skipped, at: 0)
            routineRuns[routineId] = runs
            routines[routineId] = Routine(
                id: routine.id,
                botId: routine.botId,
                title: routine.title,
                prompt: routine.prompt,
                schedule: routine.schedule,
                timeZone: routine.timeZone,
                enabled: routine.enabled,
                nextRunAt: nextRun,
                lastRun: skipped,
                createdAt: routine.createdAt,
                updatedAt: now
            )
        } else {
            let task = insertTask(
                title: routine.title,
                prompt: routine.prompt,
                chatId: nil,
                routineId: routineId,
                status: .queued,
                now: now
            )
            let run = RoutineRun(
                id: "run-new-\(nextRoutineRunID)",
                routineId: routineId,
                taskId: task.id,
                trigger: .scheduled,
                status: .queued,
                scheduledFor: now,
                summary: nil,
                errorMessage: nil,
                startedAt: now,
                completedAt: nil
            )
            nextRoutineRunID += 1
            var runs = existingRuns
            runs.insert(run, at: 0)
            routineRuns[routineId] = runs
            routines[routineId] = Routine(
                id: routine.id,
                botId: routine.botId,
                title: routine.title,
                prompt: routine.prompt,
                schedule: routine.schedule,
                timeZone: routine.timeZone,
                enabled: routine.enabled,
                nextRunAt: nextRun,
                lastRun: run,
                createdAt: routine.createdAt,
                updatedAt: now
            )
            schedule(at: now.addingTimeInterval(1), action: .taskStart(taskId: task.id))
            schedule(
                at: now.addingTimeInterval(2),
                action: .taskProgress(taskId: task.id, message: "Running the routine")
            )
            schedule(
                at: now.addingTimeInterval(4),
                action: .taskComplete(
                    taskId: task.id,
                    summary: "The routine finished.",
                    result: "The routine finished."
                )
            )
        }
        if let nextRun {
            schedule(at: nextRun, action: .routineFire(routineId: routineId))
        }
        publishProjection()
    }

    func syncRoutineRunForTask(
        taskId: String,
        status: RoutineRunStatus,
        summary: String?,
        errorMessage: String?,
        at now: Date
    ) {
        for (routineId, var runs) in routineRuns {
            guard let index = runs.firstIndex(where: { $0.taskId == taskId }) else {
                continue
            }
            let current = runs[index]
            let updated = RoutineRun(
                id: current.id,
                routineId: current.routineId,
                taskId: current.taskId,
                trigger: current.trigger,
                status: status,
                scheduledFor: current.scheduledFor,
                skipReason: current.skipReason,
                summary: summary ?? current.summary,
                errorMessage: errorMessage ?? current.errorMessage,
                startedAt: current.startedAt,
                completedAt: status.isActive ? nil : now
            )
            runs[index] = updated
            routineRuns[routineId] = runs
            if var routine = routines[routineId] {
                let lastRun: RoutineRun?
                if routine.lastRun?.id == updated.id {
                    lastRun = updated
                } else {
                    lastRun = routine.lastRun
                }
                routine = Routine(
                    id: routine.id,
                    botId: routine.botId,
                    title: routine.title,
                    prompt: routine.prompt,
                    schedule: routine.schedule,
                    timeZone: routine.timeZone,
                    enabled: routine.enabled,
                    nextRunAt: routine.nextRunAt,
                    lastRun: lastRun,
                    createdAt: routine.createdAt,
                    updatedAt: now
                )
                routines[routineId] = routine
            }
        }
    }

    private func validateRoutineSchedule(
        schedule: RoutineSchedule,
        timeZone: String
    ) throws -> RoutineSchedule {
        let draft = RoutineScheduleDraft(schedule: schedule, timeZone: timeZone)
        switch draft.buildSchedule() {
        case .success(let built):
            return built
        case .failure(let error):
            throw serverError(
                status: 400,
                code: "invalid_schedule",
                message: error.message
            )
        }
    }

    private func nextRunDate(
        schedule: RoutineSchedule,
        timeZone: String,
        after now: Date
    ) -> Date? {
        let draft = RoutineScheduleDraft(schedule: schedule, timeZone: timeZone)
        return draft.upcomingRuns(count: 1, from: now).first
    }
}
