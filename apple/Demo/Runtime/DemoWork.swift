import Foundation
import TapsCore

extension DemoService {
    func listTasks(
        botId: String?,
        status: TaskStatus?,
        limit: Int?
    ) async throws -> [TaskListItem] {
        try await warmUp()
        try ensureOnline()
        let filtered = tasks.values
            .map(\.item)
            .filter { item in
                if let botId, item.botId != botId {
                    return false
                }
                if let status, item.status != status {
                    return false
                }
                return true
            }
            .sorted { lhs, rhs in
                if lhs.createdAt != rhs.createdAt {
                    return lhs.createdAt > rhs.createdAt
                }
                return lhs.id < rhs.id
            }
        if let limit {
            return Array(filtered.prefix(max(0, limit)))
        }
        return filtered
    }

    func getTask(id: String) async throws -> TaskDetail {
        try await warmUp()
        try ensureOnline()
        guard let record = tasks[id] else {
            throw serverError(status: 404, code: "not_found", message: "That task no longer exists.")
        }
        let events = (taskEvents[id] ?? []).sorted { $0.id < $1.id }
        return TaskDetail(task: record, events: events)
    }

    func createTask(
        botId: String,
        title: String,
        prompt: String,
        chatId: String?
    ) async throws -> TaskRecord {
        try await warmUp()
        try ensureOnline()
        guard botId == bot.id else {
            throw serverError(status: 404, code: "not_found", message: "That assistant no longer exists.")
        }
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty else {
            throw serverError(status: 400, code: "invalid_request", message: "Give the task a title.")
        }
        guard trimmedTitle.count <= 200 else {
            throw serverError(
                status: 400,
                code: "invalid_request",
                message: "Keep the title to 200 characters or fewer."
            )
        }
        let trimmedPrompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedPrompt.isEmpty else {
            throw serverError(status: 400, code: "invalid_request", message: "Say what the task should do.")
        }
        guard trimmedPrompt.count <= 32_000 else {
            throw serverError(
                status: 400,
                code: "invalid_request",
                message: "A task prompt can hold 32,000 characters or fewer."
            )
        }
        if let chatId, !chats.contains(where: { $0.id == chatId }) {
            throw serverError(status: 404, code: "not_found", message: "That chat no longer exists.")
        }
        let now = await clock.now()
        let record = insertTask(
            title: trimmedTitle,
            prompt: trimmedPrompt,
            chatId: chatId,
            routineId: nil,
            status: .queued,
            now: now
        )
        schedule(
            at: now.addingTimeInterval(1),
            action: .taskStart(taskId: record.id)
        )
        schedule(
            at: now.addingTimeInterval(2),
            action: .taskProgress(taskId: record.id, message: "Working on it")
        )
        schedule(
            at: now.addingTimeInterval(4),
            action: .taskComplete(
                taskId: record.id,
                summary: "The sample task finished.",
                result: "The sample task finished.\nNothing else needs attention."
            )
        )
        publishProjection()
        return record
    }

    func cancelTask(id: String) async throws -> TaskRecord {
        try await warmUp()
        try ensureOnline()
        guard let record = tasks[id] else {
            throw serverError(status: 404, code: "not_found", message: "That task no longer exists.")
        }
        if record.item.status.isFinished {
            throw serverError(
                status: 409,
                code: "task_finished",
                message: "This task already finished."
            )
        }
        let now = await clock.now()
        cancelScheduled { action in
            switch action {
            case .taskStart(let taskId), .taskProgress(let taskId, _), .taskComplete(let taskId, _, _):
                return taskId == id
            default:
                return false
            }
        }
        if record.item.status == .waitingApproval {
            let linked = approvals.values.filter { $0.taskId == id && $0.status == .pending }
            for approval in linked {
                let canceled = copyApproval(
                    approval,
                    status: .canceled,
                    execution: .none,
                    answeredAt: nil
                )
                approvals[approval.id] = canceled
                cancelScheduled { action in
                    if case .approvalExpire(let approvalId) = action {
                        return approvalId == approval.id
                    }
                    return false
                }
                outcomes[approval.id] = .canceled
                updateApprovalBlock(approvalId: approval.id, state: .denied, answeredAt: nil, outcome: "canceled", choice: nil)
                broadcastTaskEvent(.approvalUpdated(canceled))
            }
        }
        let updatedItem = copyItem(
            record.item,
            status: .canceled,
            summary: record.item.summary,
            error: nil,
            updatedAt: now,
            completedAt: now,
            startedAt: record.item.startedAt,
            routineId: record.item.routineId
        )
        let updated = TaskRecord(item: updatedItem, prompt: record.prompt, result: record.result)
        tasks[id] = updated
        let event = appendTaskEvent(
            taskId: id,
            kind: .canceled,
            message: "Stopped.",
            at: now
        )
        _ = event
        broadcastTaskEvent(.canceled(updatedItem))
        syncRoutineRunForTask(
            taskId: id,
            status: .canceled,
            summary: nil,
            errorMessage: nil,
            at: now
        )
        publishProjection()
        return updated
    }

    func deleteTask(id: String) async throws {
        try await warmUp()
        try ensureOnline()
        guard let record = tasks[id] else {
            throw serverError(status: 404, code: "not_found", message: "That task no longer exists.")
        }
        if scenario == .conflict && id == "t-done-20" {
            throw serverError(
                status: 500,
                code: "server_error",
                message: "One task could not be deleted."
            )
        }
        guard record.item.status.isFinished else {
            throw serverError(
                status: 409,
                code: "task_active",
                message: "Stop the task before deleting it."
            )
        }
        tasks.removeValue(forKey: id)
        taskEvents.removeValue(forKey: id)
        taskLatestSteps.removeValue(forKey: id)
        cancelScheduled { action in
            switch action {
            case .taskStart(let taskId), .taskProgress(let taskId, _), .taskComplete(let taskId, _, _):
                return taskId == id
            default:
                return false
            }
        }
        broadcastTaskEvent(
            .deleted(taskId: record.item.id, botId: record.item.botId, chatId: record.item.chatId)
        )
        publishProjection()
    }

    func handleLinkedTaskCreate(
        turnId: String,
        chatId: String,
        plan: DemoLinkedTaskPlan,
        now: Date,
        startAt: Date,
        progressAt: Date,
        completeAt: Date
    ) {
        _ = turnId
        let record = insertTask(
            title: plan.title,
            prompt: plan.prompt,
            chatId: chatId,
            routineId: nil,
            status: .queued,
            now: now
        )
        let startDate = max(startAt, now)
        let progressDate = max(progressAt, startDate)
        let completeDate = max(completeAt, progressDate)
        schedule(at: startDate, action: .taskStart(taskId: record.id))
        schedule(
            at: progressDate,
            action: .taskProgress(taskId: record.id, message: plan.progress)
        )
        let lines = plan.result.split(separator: "\n", omittingEmptySubsequences: true)
        let summary = lines.first.map(String.init) ?? plan.result
        schedule(
            at: completeDate,
            action: .taskComplete(
                taskId: record.id,
                summary: summary,
                result: plan.result
            )
        )
        publishProjection()
    }

    func handleTaskStart(taskId: String, at now: Date) {
        guard let record = tasks[taskId] else {
            return
        }
        guard !record.item.status.isFinished else {
            return
        }
        guard record.item.status == .queued || record.item.status == .waitingApproval else {
            return
        }
        let startedAt = record.item.startedAt ?? now
        let updatedItem = copyItem(
            record.item,
            status: .running,
            summary: record.item.summary,
            error: nil,
            updatedAt: now,
            completedAt: nil,
            startedAt: startedAt,
            routineId: record.item.routineId
        )
        let updated = TaskRecord(item: updatedItem, prompt: record.prompt, result: record.result)
        tasks[taskId] = updated
        _ = appendTaskEvent(taskId: taskId, kind: .started, message: "Started", at: now)
        broadcastTaskEvent(.updated(updatedItem))
        syncRoutineRunForTask(
            taskId: taskId,
            status: .running,
            summary: nil,
            errorMessage: nil,
            at: now
        )
        publishProjection()
    }

    func handleTaskProgress(taskId: String, message: String, at now: Date) {
        guard let record = tasks[taskId] else {
            return
        }
        guard !record.item.status.isFinished else {
            return
        }
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return
        }
        let event = appendTaskEvent(taskId: taskId, kind: .progress, message: trimmed, at: now)
        taskLatestSteps[taskId] = trimmed
        let updatedItem = copyItem(
            record.item,
            status: record.item.status,
            summary: record.item.summary,
            error: record.item.error,
            updatedAt: now,
            completedAt: record.item.completedAt,
            startedAt: record.item.startedAt,
            routineId: record.item.routineId
        )
        let updated = TaskRecord(item: updatedItem, prompt: record.prompt, result: record.result)
        tasks[taskId] = updated
        broadcastTaskEvent(
            .progress(
                taskId: taskId,
                botId: record.item.botId,
                chatId: record.item.chatId,
                event: event
            )
        )
        publishProjection()
    }

    func handleTaskComplete(
        taskId: String,
        summary: String,
        result: String,
        at now: Date
    ) {
        guard let record = tasks[taskId] else {
            return
        }
        guard !record.item.status.isFinished else {
            return
        }
        let startedAt = record.item.startedAt ?? now
        let updatedItem = copyItem(
            record.item,
            status: .completed,
            summary: summary,
            error: nil,
            updatedAt: now,
            completedAt: now,
            startedAt: startedAt,
            routineId: record.item.routineId
        )
        let updated = TaskRecord(item: updatedItem, prompt: record.prompt, result: result)
        tasks[taskId] = updated
        _ = appendTaskEvent(taskId: taskId, kind: .completed, message: summary, at: now)
        taskLatestSteps.removeValue(forKey: taskId)
        broadcastTaskEvent(.completed(updatedItem))
        syncRoutineRunForTask(
            taskId: taskId,
            status: .completed,
            summary: summary,
            errorMessage: nil,
            at: now
        )
        publishProjection()
    }

    func insertTask(
        title: String,
        prompt: String,
        chatId: String?,
        routineId: String?,
        status: TaskStatus,
        now: Date
    ) -> TaskRecord {
        let id = "t-new-\(nextTaskID)"
        nextTaskID += 1
        let item = TaskListItem(
            id: id,
            botId: bot.id,
            chatId: chatId,
            title: title,
            status: status,
            summary: nil,
            error: nil,
            createdAt: now,
            updatedAt: now,
            startedAt: status == .running ? now : nil,
            completedAt: nil,
            routineId: routineId
        )
        let record = TaskRecord(item: item, prompt: prompt, result: nil)
        tasks[id] = record
        taskEvents[id] = []
        _ = appendTaskEvent(taskId: id, kind: .created, message: "Task created", at: now)
        broadcastTaskEvent(.created(item))
        return record
    }

    @discardableResult
    func appendTaskEvent(
        taskId: String,
        kind: TaskEventRecord.Kind,
        message: String,
        at now: Date
    ) -> TaskEventRecord {
        let event = TaskEventRecord(
            id: nextTaskEventID,
            taskId: taskId,
            kind: kind,
            message: message,
            createdAt: now
        )
        nextTaskEventID += 1
        var events = taskEvents[taskId] ?? []
        events.append(event)
        events.sort { $0.id < $1.id }
        taskEvents[taskId] = events
        return event
    }

    func copyItem(
        _ item: TaskListItem,
        status: TaskStatus,
        summary: String?,
        error: TaskFailure?,
        updatedAt: Date,
        completedAt: Date?,
        startedAt: Date?,
        routineId: String?
    ) -> TaskListItem {
        TaskListItem(
            id: item.id,
            botId: item.botId,
            chatId: item.chatId,
            title: item.title,
            status: status,
            summary: summary,
            error: error,
            createdAt: item.createdAt,
            updatedAt: updatedAt,
            startedAt: startedAt,
            completedAt: completedAt,
            routineId: routineId
        )
    }

    func copyApproval(
        _ approval: Approval,
        status: ApprovalStatus,
        execution: ApprovalExecution,
        answeredAt: Date?,
        selectedOptionId: String? = nil,
        taskId: String? = nil
    ) -> Approval {
        var resolvedTaskId = approval.taskId
        if let taskId {
            resolvedTaskId = taskId
        }
        var resolvedSelected = approval.selectedOptionId
        if let selectedOptionId {
            resolvedSelected = selectedOptionId
        }
        return Approval(
            id: approval.id,
            botId: approval.botId,
            chatId: approval.chatId,
            taskId: resolvedTaskId,
            kind: approval.kind,
            title: approval.title,
            detail: approval.detail,
            facts: approval.facts,
            factsCut: approval.factsCut,
            connectorId: approval.connectorId,
            connectorName: approval.connectorName,
            toolName: approval.toolName,
            actionLabel: approval.actionLabel,
            risk: approval.risk,
            options: approval.options,
            recommendedOptionId: approval.recommendedOptionId,
            selectedOptionId: resolvedSelected,
            status: status,
            execution: execution,
            createdAt: approval.createdAt,
            expiresAt: approval.expiresAt,
            answeredAt: answeredAt ?? approval.answeredAt
        )
    }
}
