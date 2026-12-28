import Foundation
import TapsCore

extension DemoService {
    func listApprovals(
        botId: String?,
        status: ApprovalStatus?,
        limit: Int?
    ) async throws -> [Approval] {
        try await warmUp()
        try ensureOnline()
        let filtered = approvals.values
            .filter { approval in
                if let botId, approval.botId != botId {
                    return false
                }
                if let status, approval.status != status {
                    return false
                }
                return true
            }
            .sorted { lhs, rhs in
                if lhs.createdAt != rhs.createdAt {
                    return lhs.createdAt < rhs.createdAt
                }
                return lhs.id < rhs.id
            }
        if let limit {
            return Array(filtered.prefix(max(0, limit)))
        }
        return filtered
    }

    func answerApproval(
        id: String,
        _ answer: ApprovalAnswer
    ) async throws -> Approval {
        try await warmUp()
        try ensureOnline()
        guard approvals[id] != nil else {
            throw serverError(status: 404, code: "not_found", message: "That question no longer exists.")
        }
        guard pendingValidations[id] == nil else {
            throw serverError(
                status: 409,
                code: "decision_in_progress",
                message: "This question is already being answered."
            )
        }
        let nonce = DecisionRequestContext.nonce
        let now = await clock.now()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Approval, Error>) in
                if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                let entryID = schedule(
                    after: 0.25,
                    from: now,
                    action: .approvalValidation(approvalId: id)
                )
                pendingValidations[id] = DemoPendingValidation(
                    entryID: entryID,
                    answer: answer,
                    nonce: nonce,
                    continuation: continuation
                )
                if Task.isCancelled {
                    cancelPendingValidation(approvalId: id)
                }
            }
        } onCancel: {
            Task { [weak self] in
                await self?.cancelPendingValidation(approvalId: id)
            }
        }
    }

    func cancelPendingValidation(approvalId: String) {
        guard let pending = pendingValidations.removeValue(forKey: approvalId) else {
            return
        }
        scheduleItems.removeAll { $0.id == pending.entryID }
        pending.continuation.resume(throwing: CancellationError())
    }

    func fullFacts(id: String) async throws -> [ApprovalFact] {
        try ensureOnline()
        guard let approval = approvals[id] else {
            throw serverError(status: 404, code: "not_found", message: "That question no longer exists.")
        }
        return approvalFullFacts[id] ?? approval.facts
    }

    func approval(id: String) -> Approval? {
        approvals[id]
    }

    func receipt(for id: String) -> DecisionReceipt? {
        receipts[id]
    }

    func outcome(for id: String) -> DecisionOutcome? {
        outcomes[id]
    }

    func handleApprovalValidation(approvalId: String, at now: Date) {
        guard let pending = pendingValidations.removeValue(forKey: approvalId) else {
            return
        }
        do {
            let approval = try validateAndApplyApproval(
                approvalId: approvalId,
                answer: pending.answer,
                nonce: pending.nonce,
                at: now
            )
            pending.continuation.resume(returning: approval)
        } catch {
            pending.continuation.resume(throwing: error)
        }
    }

    private func validateAndApplyApproval(
        approvalId: String,
        answer: ApprovalAnswer,
        nonce: String?,
        at now: Date
    ) throws -> Approval {
        guard let current = approvals[approvalId] else {
            recordReceipt(
                approvalId: approvalId,
                nonce: nonce,
                kind: .missing,
                at: now,
                answeredElsewhere: false
            )
            throw serverError(status: 404, code: "not_found", message: "That question no longer exists.")
        }
        if current.status == .pending, now >= current.expiresAt {
            expireApproval(approvalId: approvalId, at: now)
            recordReceipt(
                approvalId: approvalId,
                nonce: nonce,
                kind: .expired,
                at: now,
                answeredElsewhere: false
            )
            throw serverError(
                status: 409,
                code: "approval_expired",
                message: "No answer in 24 hours. Nothing was done."
            )
        }
        guard current.status == .pending else {
            if current.status == .expired {
                recordReceipt(
                    approvalId: approvalId,
                    nonce: nonce,
                    kind: .expired,
                    at: now,
                    answeredElsewhere: false
                )
                throw serverError(
                    status: 409,
                    code: "approval_expired",
                    message: "No answer in 24 hours. Nothing was done."
                )
            }
            recordReceipt(
                approvalId: approvalId,
                nonce: nonce,
                kind: .alreadyAnswered,
                at: now,
                answeredElsewhere: true
            )
            throw serverError(
                status: 409,
                code: "already_answered",
                message: "This question was already answered."
            )
        }
        if current.kind == .unknown || current.risk == .unknown {
            recordReceipt(
                approvalId: approvalId,
                nonce: nonce,
                kind: .unsupported,
                at: now,
                answeredElsewhere: false
            )
            throw serverError(
                status: 409,
                code: "unsupported",
                message: "This question can't be shown here."
            )
        }
        switch current.kind {
        case .choice:
            switch answer {
            case .deny:
                return finishDeny(current, nonce: nonce, at: now)
            case .approve(let optionId):
                guard let optionId,
                      current.options.contains(where: { $0.id == optionId }) else {
                    recordReceipt(
                        approvalId: approvalId,
                        nonce: nonce,
                        kind: .conflict,
                        at: now,
                        answeredElsewhere: false
                    )
                    throw serverError(status: 400, code: "invalid_request", message: "Choose one of the options.")
                }
                let option = current.options.first { $0.id == optionId }
                let updated = copyApproval(
                    current,
                    status: .approved,
                    execution: .none,
                    answeredAt: now,
                    selectedOptionId: optionId
                )
                approvals[approvalId] = updated
                outcomes[approvalId] = .choice(optionId: optionId, label: option?.label)
                removeExpiry(for: approvalId)
                recordReceipt(
                    approvalId: approvalId,
                    nonce: nonce,
                    kind: .accepted,
                    at: now,
                    answeredElsewhere: false
                )
                updateApprovalBlock(
                    approvalId: approvalId,
                    state: .approved,
                    answeredAt: now,
                    outcome: "choice",
                    choice: option?.label
                )
                broadcastTaskEvent(.approvalUpdated(updated))
                publishProjection()
                return updated
            }
        case .action:
            switch answer {
            case .deny:
                return finishDeny(current, nonce: nonce, at: now)
            case .approve:
                var approvalWithTask = current
                let taskID: String
                if let existingTaskId = current.taskId, tasks[existingTaskId] != nil {
                    taskID = existingTaskId
                } else {
                    let created = insertTask(
                        title: current.title,
                        prompt: current.detail.isEmpty ? current.actionLabel : current.detail,
                        chatId: current.chatId,
                        routineId: nil,
                        status: .queued,
                        now: now
                    )
                    taskID = created.id
                    approvalWithTask = copyApproval(
                        current,
                        status: current.status,
                        execution: current.execution,
                        answeredAt: current.answeredAt,
                        taskId: taskID
                    )
                    approvals[approvalId] = approvalWithTask
                }
                let approved = copyApproval(
                    approvalWithTask,
                    status: .approved,
                    execution: .ready,
                    answeredAt: now,
                    taskId: taskID
                )
                approvals[approvalId] = approved
                outcomes[approvalId] = .approvedReady
                removeExpiry(for: approvalId)
                recordReceipt(
                    approvalId: approvalId,
                    nonce: nonce,
                    kind: .accepted,
                    at: now,
                    answeredElsewhere: false
                )
                updateApprovalBlock(
                    approvalId: approvalId,
                    state: .approved,
                    answeredAt: now,
                    outcome: "ready",
                    choice: nil
                )
                markLinkedTaskQueued(taskID: taskID, at: now)
                broadcastTaskEvent(.approvalUpdated(approved))
                schedule(
                    after: 2,
                    from: now,
                    action: .approvalRunning(approvalId: approvalId)
                )
                schedule(
                    after: 6,
                    from: now,
                    action: .approvalFinish(approvalId: approvalId)
                )
                publishProjection()
                return approved
            }
        case .unknown:
            recordReceipt(
                approvalId: approvalId,
                nonce: nonce,
                kind: .unsupported,
                at: now,
                answeredElsewhere: false
            )
            throw serverError(
                status: 409,
                code: "unsupported",
                message: "This question can't be shown here."
            )
        }
    }

    private func finishDeny(
        _ current: Approval,
        nonce: String?,
        at now: Date
    ) -> Approval {
        let updated = copyApproval(
            current,
            status: .denied,
            execution: .none,
            answeredAt: now
        )
        approvals[current.id] = updated
        outcomes[current.id] = .denied
        removeExpiry(for: current.id)
        recordReceipt(
            approvalId: current.id,
            nonce: nonce,
            kind: .accepted,
            at: now,
            answeredElsewhere: false
        )
        updateApprovalBlock(
            approvalId: current.id,
            state: .denied,
            answeredAt: now,
            outcome: "denied",
            choice: nil
        )
        if let taskID = current.taskId,
           let record = tasks[taskID],
           !record.item.status.isFinished {
            let item = copyItem(
                record.item,
                status: .canceled,
                summary: "You said no.",
                error: nil,
                updatedAt: now,
                completedAt: now,
                startedAt: record.item.startedAt,
                routineId: record.item.routineId
            )
            let canceled = TaskRecord(item: item, prompt: record.prompt, result: record.result)
            tasks[taskID] = canceled
            cancelScheduledForTask(taskID)
            _ = appendTaskEvent(
                taskId: taskID,
                kind: .canceled,
                message: "You said no.",
                at: now
            )
            taskLatestSteps.removeValue(forKey: taskID)
            broadcastTaskEvent(.canceled(item))
            syncRoutineRunForTask(
                taskId: taskID,
                status: .canceled,
                summary: "You said no.",
                errorMessage: nil,
                at: now
            )
        }
        broadcastTaskEvent(.approvalUpdated(updated))
        publishProjection()
        return updated
    }

    private func markLinkedTaskQueued(taskID: String, at now: Date) {
        guard let record = tasks[taskID], !record.item.status.isFinished else {
            return
        }
        let item = copyItem(
            record.item,
            status: .queued,
            summary: nil,
            error: nil,
            updatedAt: now,
            completedAt: nil,
            startedAt: record.item.startedAt,
            routineId: record.item.routineId
        )
        let updated = TaskRecord(item: item, prompt: record.prompt, result: record.result)
        tasks[taskID] = updated
        broadcastTaskEvent(.updated(item))
        syncRoutineRunForTask(
            taskId: taskID,
            status: .queued,
            summary: nil,
            errorMessage: nil,
            at: now
        )
    }

    func handleApprovalExpire(approvalId: String, at now: Date) {
        guard let current = approvals[approvalId], current.status == .pending else {
            return
        }
        if now < current.expiresAt {
            schedule(at: current.expiresAt, action: .approvalExpire(approvalId: approvalId))
            return
        }
        expireApproval(approvalId: approvalId, at: now)
    }

    private func expireApproval(approvalId: String, at now: Date) {
        guard let current = approvals[approvalId], current.status == .pending else {
            return
        }
        let updated = copyApproval(
            current,
            status: .expired,
            execution: .none,
            answeredAt: nil
        )
        approvals[approvalId] = updated
        outcomes[approvalId] = .expired
        updateApprovalBlock(
            approvalId: approvalId,
            state: .denied,
            answeredAt: nil,
            outcome: "expired",
            choice: nil
        )
        if let taskID = current.taskId,
           let record = tasks[taskID],
           !record.item.status.isFinished {
            cancelScheduledForTask(taskID)
            let item = copyItem(
                record.item,
                status: .canceled,
                summary: "No answer in 24 hours.",
                error: nil,
                updatedAt: now,
                completedAt: now,
                startedAt: record.item.startedAt,
                routineId: record.item.routineId
            )
            let canceled = TaskRecord(item: item, prompt: record.prompt, result: record.result)
            tasks[taskID] = canceled
            _ = appendTaskEvent(
                taskId: taskID,
                kind: .canceled,
                message: "No answer in 24 hours. Nothing was done.",
                at: now
            )
            taskLatestSteps.removeValue(forKey: taskID)
            broadcastTaskEvent(.canceled(item))
            syncRoutineRunForTask(
                taskId: taskID,
                status: .canceled,
                summary: "No answer in 24 hours.",
                errorMessage: nil,
                at: now
            )
        }
        broadcastTaskEvent(.approvalUpdated(updated))
        publishProjection()
    }

    func handleApprovalRunning(approvalId: String, at now: Date) {
        guard let current = approvals[approvalId], current.status == .approved else {
            return
        }
        guard current.kind == .action else {
            return
        }
        let updated = copyApproval(
            current,
            status: .approved,
            execution: .running,
            answeredAt: current.answeredAt
        )
        approvals[approvalId] = updated
        outcomes[approvalId] = .approvedRunning
        updateApprovalBlock(
            approvalId: approvalId,
            state: .approved,
            answeredAt: current.answeredAt,
            outcome: "running",
            choice: nil
        )
        if let taskID = current.taskId {
            handleTaskStart(taskId: taskID, at: now)
        }
        broadcastTaskEvent(.approvalUpdated(updated))
        publishProjection()
    }

    func handleApprovalFinish(approvalId: String, at now: Date) {
        guard let current = approvals[approvalId], current.status == .approved else {
            return
        }
        guard current.kind == .action else {
            return
        }
        if scenario == .unknownResult {
            let updated = copyApproval(
                current,
                status: .approved,
                execution: .unknown,
                answeredAt: current.answeredAt
            )
            approvals[approvalId] = updated
            outcomes[approvalId] = .unknown
            updateApprovalBlock(
                approvalId: approvalId,
                state: .approved,
                answeredAt: current.answeredAt,
                outcome: "unknown",
                choice: nil
            )
            if let taskID = current.taskId, let record = tasks[taskID] {
                let item = copyItem(
                    record.item,
                    status: .unknown,
                    summary: record.item.summary,
                    error: nil,
                    updatedAt: now,
                    completedAt: nil,
                    startedAt: record.item.startedAt,
                    routineId: record.item.routineId
                )
                let changed = TaskRecord(item: item, prompt: record.prompt, result: record.result)
                tasks[taskID] = changed
                _ = appendTaskEvent(
                    taskId: taskID,
                    kind: .progress,
                    message: "Result unknown.",
                    at: now
                )
                taskLatestSteps[taskID] = "Result unknown."
                broadcastTaskEvent(.updated(item))
            }
            broadcastTaskEvent(.approvalUpdated(updated))
            publishProjection()
            return
        }
        let summary: String
        let result: String
        if approvalId == DemoSeed.mailApprovalID {
            summary = "Report sent to ops@example.invalid."
            result = "The nightly backup report was sent to ops@example.invalid."
        } else {
            summary = "The task finished."
            result = "The task finished."
        }
        let updated = copyApproval(
            current,
            status: .approved,
            execution: .succeeded,
            answeredAt: current.answeredAt
        )
        approvals[approvalId] = updated
        outcomes[approvalId] = .succeeded
        updateApprovalBlock(
            approvalId: approvalId,
            state: .approved,
            answeredAt: current.answeredAt,
            outcome: "succeeded",
            choice: nil
        )
        if let taskID = current.taskId, tasks[taskID] != nil {
            handleTaskComplete(
                taskId: taskID,
                summary: summary,
                result: result,
                at: now
            )
        }
        broadcastTaskEvent(.approvalUpdated(updated))
        publishProjection()
    }

    func simulateOtherDeviceDecision(id: String) async {
        let now = await clock.now()
        guard let current = approvals[id], current.status == .pending else {
            return
        }
        let updated: Approval
        if current.kind == .choice {
            let selected = current.recommendedOptionId ?? current.options.first?.id
            updated = copyApproval(
                current,
                status: .approved,
                execution: .none,
                answeredAt: now,
                selectedOptionId: selected
            )
            let label = current.options.first { $0.id == selected }?.label
            outcomes[id] = .choice(optionId: selected, label: label)
        } else {
            updated = copyApproval(
                current,
                status: .approved,
                execution: .succeeded,
                answeredAt: now
            )
            outcomes[id] = .succeeded
        }
        approvals[id] = updated
        removeExpiry(for: id)
        updateApprovalBlock(
            approvalId: id,
            state: .approved,
            answeredAt: now,
            outcome: current.kind == .choice ? "choice" : "succeeded",
            choice: current.kind == .choice ? current.options.first { $0.id == updated.selectedOptionId }?.label : nil
        )
        if let taskID = current.taskId, let record = tasks[taskID] {
            handleTaskComplete(
                taskId: taskID,
                summary: "The task finished.",
                result: "The task finished.",
                at: now
            )
            _ = record
        }
        broadcastTaskEvent(.approvalUpdated(updated))
        publishProjection()
    }

    private func recordReceipt(
        approvalId: String,
        nonce: String?,
        kind: DecisionReceiptKind,
        at now: Date,
        answeredElsewhere: Bool
    ) {
        let receipt = DecisionReceipt(
            approvalId: approvalId,
            nonce: nonce,
            kind: kind,
            recordedAt: now,
            answeredElsewhere: answeredElsewhere
        )
        receipts[approvalId] = receipt
    }

    private func removeExpiry(for approvalId: String) {
        cancelScheduled { action in
            if case .approvalExpire(let id) = action {
                return id == approvalId
            }
            return false
        }
    }

    func cancelScheduledForTask(_ taskId: String) {
        cancelScheduled { action in
            switch action {
            case .taskStart(let id), .taskProgress(let id, _), .taskComplete(let id, _, _):
                return id == taskId
            default:
                return false
            }
        }
    }

    func updateApprovalBlock(
        approvalId: String,
        state: MessageBlock.ApprovalState,
        answeredAt: Date?,
        outcome: String?,
        choice: String?
    ) {
        for chatId in Array(messages.keys) {
            guard let list = messages[chatId] else {
                continue
            }
            var changed = false
            var updatedList: [Message] = []
            updatedList.reserveCapacity(list.count)
            for message in list {
                var blocks = message.blocks
                var blockChanged = false
                for index in blocks.indices {
                    if case .approval(let id, let title, _, _, _, _) = blocks[index],
                       id == approvalId {
                        blocks[index] = .approval(
                            approvalId: approvalId,
                            title: title,
                            state: state,
                            answeredAt: answeredAt,
                            outcome: outcome,
                            choice: choice
                        )
                        blockChanged = true
                    }
                }
                if blockChanged {
                    changed = true
                    updatedList.append(
                        Message(
                            id: message.id,
                            chatId: message.chatId,
                            turnId: message.turnId,
                            seq: message.seq,
                            role: message.role,
                            status: message.status,
                            blocks: blocks,
                            createdAt: message.createdAt,
                            completedAt: message.completedAt,
                            turn: message.turn
                        )
                    )
                } else {
                    updatedList.append(message)
                }
            }
            if changed {
                messages[chatId] = updatedList
            }
        }
    }
}

extension DemoService {
    func pendingValidationCount() -> Int {
        pendingValidations.count
    }

    func answeredElsewhereIDs() -> Set<String> {
        answeredElsewhere
    }
}
