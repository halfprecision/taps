import Foundation
import TapsCore

extension DemoService {
    func messages(
        chatId: String,
        limit: Int,
        before: Int?
    ) async throws -> MessagePage {
        try await warmUp()
        try ensureOnline()
        guard let stored = messages[chatId] else {
            throw serverError(status: 404, code: "not_found", message: "That chat no longer exists.")
        }
        let sorted = stored.sorted { lhs, rhs in
            if lhs.seq != rhs.seq {
                return lhs.seq < rhs.seq
            }
            return lhs.id < rhs.id
        }
        let filtered = sorted.filter { item in
            guard let before else {
                return true
            }
            return item.seq < before
        }
        let count = max(1, limit)
        let slice = Array(filtered.suffix(count))
        let firstSeq = slice.first?.seq
        let nextBefore: Int?
        if let firstSeq, sorted.contains(where: { $0.seq < firstSeq }) {
            nextBefore = firstSeq
        } else {
            nextBefore = nil
        }
        return MessagePage(messages: slice, nextBefore: nextBefore)
    }

    func sendMessage(
        chatId: String,
        text: String,
        attachmentIds: [String]
    ) async throws -> TurnEventStream {
        try await warmUp()
        try ensureOnline()
        guard messages[chatId] != nil, chats.contains(where: { $0.id == chatId }) else {
            throw serverError(status: 404, code: "not_found", message: "That chat no longer exists.")
        }
        if let chatTurn = activeTurnByChat[chatId] {
            _ = chatTurn
            throw TapsClientError.turnInProgress
        }
        if let placement = dropNextSendPlacement, placement == .beforeAcknowledgement {
            dropNextSendPlacement = nil
            throw TapsClientError.unreachable(.notConnectedToInternet)
        }
        if text.count > 32_000 {
            throw serverError(
                status: 400,
                code: "invalid_request",
                message: "A message can hold 32,000 characters or fewer."
            )
        }
        if attachmentIds.count > 10 {
            throw serverError(
                status: 400,
                code: "invalid_request",
                message: "A message can take up to 10 attachments."
            )
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty && attachmentIds.isEmpty {
            throw serverError(
                status: 400,
                code: "invalid_request",
                message: "Write a message first."
            )
        }
        var uniqueAttachmentIDs: [String] = []
        for id in attachmentIds where !uniqueAttachmentIDs.contains(id) {
            guard attachments[id] != nil else {
                throw serverError(
                    status: 400,
                    code: "invalid_request",
                    message: "An attachment is missing."
                )
            }
            uniqueAttachmentIDs.append(id)
        }
        let now = await clock.now()
        let turnId = "turn-new-\(nextTurnID)"
        nextTurnID += 1
        let midStreamDrop = dropNextSendPlacement == .midStream
        if midStreamDrop {
            dropNextSendPlacement = nil
        }
        let userSeq = reserveSeq(chatId: chatId)
        let assistantSeq = reserveSeq(chatId: chatId)
        let userMessageId = "m-\(chatId)-\(userSeq)"
        let assistantMessageId = "m-\(chatId)-\(assistantSeq)"
        var userBlocks: [MessageBlock] = []
        if !text.isEmpty {
            userBlocks.append(.text(text))
        }
        for id in uniqueAttachmentIDs {
            guard let record = attachments[id] else {
                continue
            }
            let updated = Attachment(
                id: record.attachment.id,
                chatId: chatId,
                messageId: userMessageId,
                filename: record.attachment.filename,
                mimeType: record.attachment.mimeType,
                sizeBytes: record.attachment.sizeBytes,
                sha256: record.attachment.sha256,
                createdAt: record.attachment.createdAt
            )
            attachments[id] = DemoAttachmentRecord(attachment: updated, data: record.data)
            let reference = AttachmentReference(
                attachmentId: updated.id,
                mimeType: updated.mimeType,
                filename: updated.filename,
                sizeBytes: updated.sizeBytes
            )
            if updated.mimeType.lowercased().hasPrefix("image/") {
                userBlocks.append(.image(reference))
            } else {
                userBlocks.append(.file(reference))
            }
        }
        let userMessage = Message(
            id: userMessageId,
            chatId: chatId,
            turnId: turnId,
            seq: userSeq,
            role: .user,
            status: .complete,
            blocks: userBlocks,
            createdAt: now,
            completedAt: now,
            turn: MessageTurn(id: turnId, status: .running, error: nil)
        )
        let assistantInitial = Message(
            id: assistantMessageId,
            chatId: chatId,
            turnId: turnId,
            seq: assistantSeq,
            role: .assistant,
            status: .streaming,
            blocks: [],
            createdAt: now,
            completedAt: nil,
            turn: nil
        )
        appendMessage(userMessage, chatId: chatId)
        appendMessage(assistantInitial, chatId: chatId)
        let step = DemoActiveTurn(
            turnId: turnId,
            chatId: chatId,
            userMessageId: userMessageId,
            assistantMessageId: assistantMessageId,
            startedAt: now,
            status: .running,
            partialText: "",
            step: nil,
            textCompleted: false,
            dropMidStream: midStreamDrop
        )
        activeTurns[turnId] = step
        activeTurnByChat[chatId] = turnId
        let streamed = try makeStream(kind: .turn(turnId: turnId), cancelTurnId: turnId)
        broadcastTurnEvent(
            .turnStarted(turnId: turnId, chatId: chatId, message: userMessage),
            turnId: turnId
        )
        broadcastTurnEvent(
            .messageStarted(turnId: turnId, message: assistantInitial),
            turnId: turnId
        )
        replaceMessage(chatId: chatId, id: assistantMessageId) { message in
            Message(
                id: message.id,
                chatId: message.chatId,
                turnId: message.turnId,
                seq: message.seq,
                role: message.role,
                status: message.status,
                blocks: [.text("")],
                createdAt: message.createdAt,
                completedAt: message.completedAt,
                turn: message.turn
            )
        }
        broadcastTurnEvent(
            .blockStarted(
                turnId: turnId,
                messageId: assistantMessageId,
                index: 0,
                block: .text("")
            ),
            turnId: turnId
        )
        let script = DemoStories.script(for: text, scenario: scenario)
        for event in script.events {
            switch event.kind {
            case .stepText(let stepText):
                schedule(
                    after: event.at,
                    from: now,
                    action: .turnStep(turnId: turnId, text: stepText)
                )
            case .token(let chunk):
                schedule(
                    after: event.at,
                    from: now,
                    action: .turnToken(turnId: turnId, chunk: chunk)
                )
            case .finish:
                schedule(
                    after: event.at,
                    from: now,
                    action: .turnFinish(turnId: turnId)
                )
            case .linkedTask(let plan):
                schedule(
                    after: event.at,
                    from: now,
                    action: .linkedTaskCreate(
                        turnId: turnId,
                        chatId: chatId,
                        plan: plan,
                        startAt: now.addingTimeInterval(plan.startDelay),
                        progressAt: now.addingTimeInterval(plan.progressDelay),
                        completeAt: now.addingTimeInterval(plan.completeDelay)
                    )
                )
            case .question(let plan):
                schedule(
                    after: event.at,
                    from: now,
                    action: .questionCreate(turnId: turnId, chatId: chatId, plan: plan)
                )
            }
        }
        publishProjection()
        return TurnEventStream(streamed.response)
    }

    func cancelTurn(id: String) async throws {
        try ensureOnline()
        guard activeTurns[id] != nil else {
            return
        }
        let now = await clock.now()
        cancelActiveTurn(turnId: id, at: now)
    }

    func cancelActiveTurn(turnId: String, at now: Date) {
        guard let turn = activeTurns.removeValue(forKey: turnId) else {
            return
        }
        if activeTurnByChat[turn.chatId] == turnId {
            activeTurnByChat.removeValue(forKey: turn.chatId)
        }
        cancelScheduled { action in
            switch action {
            case .turnToken(let id, _), .turnStep(let id, _), .turnFinish(let id),
                 .questionCreate(let id, _, _), .linkedTaskCreate(let id, _, _, _, _, _):
                return id == turnId
            case .approvalValidation, .approvalExpire, .approvalRunning, .approvalFinish,
                 .taskStart, .taskProgress, .taskComplete, .routineFire:
                return false
            }
        }
        replaceMessage(chatId: turn.chatId, id: turn.assistantMessageId) { message in
            Message(
                id: message.id,
                chatId: message.chatId,
                turnId: message.turnId,
                seq: message.seq,
                role: message.role,
                status: .aborted,
                blocks: [.text(turn.partialText)],
                createdAt: message.createdAt,
                completedAt: nil,
                turn: message.turn
            )
        }
        replaceMessage(chatId: turn.chatId, id: turn.userMessageId) { message in
            Message(
                id: message.id,
                chatId: message.chatId,
                turnId: message.turnId,
                seq: message.seq,
                role: message.role,
                status: message.status,
                blocks: message.blocks,
                createdAt: message.createdAt,
                completedAt: message.completedAt,
                turn: MessageTurn(id: turnId, status: .aborted, error: nil)
            )
        }
        updateChatActivity(chatId: turn.chatId, at: now)
        finishTurnSubscriptions(turnId: turnId)
        publishProjection()
    }

    func handleTurnStep(turnId: String, text: String, at now: Date) {
        guard var turn = activeTurns[turnId], turn.status == .running else {
            return
        }
        turn.step = text
        activeTurns[turnId] = turn
        publishProjection()
    }

    func handleTurnToken(turnId: String, chunk: String, at now: Date) {
        guard var turn = activeTurns[turnId], turn.status == .running else {
            return
        }
        turn.partialText += chunk
        activeTurns[turnId] = turn
        replaceMessage(chatId: turn.chatId, id: turn.assistantMessageId) { message in
            Message(
                id: message.id,
                chatId: message.chatId,
                turnId: message.turnId,
                seq: message.seq,
                role: message.role,
                status: message.status,
                blocks: [.text(turn.partialText)],
                createdAt: message.createdAt,
                completedAt: message.completedAt,
                turn: message.turn
            )
        }
        broadcastTurnEvent(
            .blockDelta(
                turnId: turnId,
                messageId: turn.assistantMessageId,
                index: 0,
                text: chunk
            ),
            turnId: turnId
        )
        if turn.dropMidStream {
            dropMidStreamTurn(turnId: turnId, at: now)
        }
    }

    func handleTurnFinish(turnId: String, at now: Date) {
        guard let turn = activeTurns[turnId] else {
            return
        }
        guard turn.status == .running else {
            return
        }
        activeTurns.removeValue(forKey: turnId)
        if activeTurnByChat[turn.chatId] == turnId {
            activeTurnByChat.removeValue(forKey: turn.chatId)
        }
        let fullText = turn.partialText
        let assistantFinal = Message(
            id: turn.assistantMessageId,
            chatId: turn.chatId,
            turnId: turnId,
            seq: storedMessage(chatId: turn.chatId, id: turn.assistantMessageId)?.seq ?? 0,
            role: .assistant,
            status: .complete,
            blocks: [.text(fullText)],
            createdAt: turn.startedAt,
            completedAt: now,
            turn: nil
        )
        replaceMessage(chatId: turn.chatId, id: turn.assistantMessageId) { _ in
            assistantFinal
        }
        replaceMessage(chatId: turn.chatId, id: turn.userMessageId) { message in
            Message(
                id: message.id,
                chatId: message.chatId,
                turnId: message.turnId,
                seq: message.seq,
                role: message.role,
                status: message.status,
                blocks: message.blocks,
                createdAt: message.createdAt,
                completedAt: message.completedAt,
                turn: MessageTurn(id: turnId, status: .completed, error: nil)
            )
        }
        broadcastTurnEvent(
            .blockCompleted(
                turnId: turnId,
                messageId: turn.assistantMessageId,
                index: 0,
                block: .text(fullText)
            ),
            turnId: turnId
        )
        broadcastTurnEvent(
            .messageCompleted(turnId: turnId, message: assistantFinal),
            turnId: turnId
        )
        broadcastTurnEvent(.turnCompleted(turnId: turnId), turnId: turnId)
        finishTurnSubscriptions(turnId: turnId)
        updateChatActivity(chatId: turn.chatId, at: now)
        publishProjection()
    }

    private func dropMidStreamTurn(turnId: String, at now: Date) {
        guard let turn = activeTurns.removeValue(forKey: turnId) else {
            return
        }
        if activeTurnByChat[turn.chatId] == turnId {
            activeTurnByChat.removeValue(forKey: turn.chatId)
        }
        cancelScheduled { action in
            switch action {
            case .turnToken(let id, _), .turnStep(let id, _), .turnFinish(let id),
                 .questionCreate(let id, _, _), .linkedTaskCreate(let id, _, _, _, _, _):
                return id == turnId
            default:
                return false
            }
        }
        replaceMessage(chatId: turn.chatId, id: turn.assistantMessageId) { message in
            Message(
                id: message.id,
                chatId: message.chatId,
                turnId: message.turnId,
                seq: message.seq,
                role: message.role,
                status: .aborted,
                blocks: [.text(turn.partialText)],
                createdAt: message.createdAt,
                completedAt: nil,
                turn: message.turn
            )
        }
        replaceMessage(chatId: turn.chatId, id: turn.userMessageId) { message in
            Message(
                id: message.id,
                chatId: message.chatId,
                turnId: message.turnId,
                seq: message.seq,
                role: message.role,
                status: message.status,
                blocks: message.blocks,
                createdAt: message.createdAt,
                completedAt: message.completedAt,
                turn: MessageTurn(id: turnId, status: .aborted, error: nil)
            )
        }
        updateChatActivity(chatId: turn.chatId, at: now)
        finishTurnSubscriptions(turnId: turnId)
        publishProjection()
    }

    func handleQuestionCreate(
        turnId: String,
        chatId: String,
        plan: DemoQuestionPlan,
        at now: Date
    ) {
        guard approvals.count < 20 else {
            return
        }
        let approvalID = "q-new-\(nextApprovalID)"
        nextApprovalID += 1
        let title = plan.title
        let approval = Approval(
            id: approvalID,
            botId: bot.id,
            chatId: chatId,
            taskId: nil,
            kind: plan.kind == .choice ? .choice : .action,
            title: title,
            detail: plan.detail,
            facts: plan.facts,
            factsCut: plan.factsCut,
            connectorId: plan.connectorId,
            connectorName: plan.connectorName,
            toolName: plan.toolName,
            actionLabel: plan.actionLabel,
            risk: plan.risk,
            options: plan.options,
            recommendedOptionId: plan.recommendedOptionId,
            selectedOptionId: nil,
            status: .pending,
            execution: .none,
            createdAt: now,
            expiresAt: now.addingTimeInterval(plan.expiryInterval),
            answeredAt: nil
        )
        approvals[approvalID] = approval
        approvalFullFacts[approvalID] = plan.fullFacts
        let seq = reserveSeq(chatId: chatId)
        let messageID = "m-\(chatId)-\(seq)"
        let message = Message(
            id: messageID,
            chatId: chatId,
            turnId: turnId,
            seq: seq,
            role: .assistant,
            status: .complete,
            blocks: [
                .approval(
                    approvalId: approvalID,
                    title: title,
                    state: .pending,
                    answeredAt: nil,
                    outcome: nil,
                    choice: nil
                ),
            ],
            createdAt: now,
            completedAt: now
        )
        appendMessage(message, chatId: chatId)
        schedule(at: approval.expiresAt, action: .approvalExpire(approvalId: approvalID))
        broadcastTaskEvent(.approvalCreated(approval))
        updateChatActivity(chatId: chatId, at: now)
        publishProjection()
    }

    func uploadAttachment(
        filename: String,
        mimeType: String,
        data: Data,
        chatId: String?
    ) async throws -> Attachment {
        try await warmUp()
        try ensureOnline()
        guard data.count <= AttachmentDraft.maxBytes else {
            throw TapsClientError.attachmentTooLarge(limitBytes: AttachmentDraft.maxBytes)
        }
        guard !data.isEmpty else {
            throw serverError(status: 400, code: "invalid_request", message: "That file is empty.")
        }
        if let chatId, !chats.contains(where: { $0.id == chatId }) {
            throw serverError(status: 404, code: "not_found", message: "That chat no longer exists.")
        }
        let now = await clock.now()
        let id = "att-\(nextAttachmentID)"
        nextAttachmentID += 1
        let attachment = Attachment(
            id: id,
            chatId: chatId,
            messageId: nil,
            filename: filename,
            mimeType: mimeType,
            sizeBytes: data.count,
            sha256: DemoDigest.nonCryptographicFingerprintHex(data),
            createdAt: now
        )
        attachments[id] = DemoAttachmentRecord(attachment: attachment, data: data)
        return attachment
    }

    func downloadAttachment(id: String) async throws -> Data {
        try await warmUp()
        try ensureOnline()
        guard let record = attachments[id] else {
            throw serverError(status: 404, code: "not_found", message: "That attachment no longer exists.")
        }
        return record.data
    }

    func deleteAttachment(id: String) async throws {
        try ensureOnline()
        guard attachments[id] != nil else {
            throw serverError(status: 404, code: "not_found", message: "That attachment no longer exists.")
        }
        attachments.removeValue(forKey: id)
    }

    func reserveSeq(chatId: String) -> Int {
        let seq = nextMessageSeq[chatId] ?? 1
        nextMessageSeq[chatId] = seq + 1
        return seq
    }

    func appendMessage(_ message: Message, chatId: String) {
        var list = messages[chatId] ?? []
        list.append(message)
        list.sort { lhs, rhs in
            if lhs.seq != rhs.seq {
                return lhs.seq < rhs.seq
            }
            return lhs.id < rhs.id
        }
        messages[chatId] = list
    }

    func storedMessage(chatId: String, id: String) -> Message? {
        messages[chatId]?.first(where: { $0.id == id })
    }

    func replaceMessage(
        chatId: String,
        id: String,
        transform: (Message) -> Message
    ) {
        guard var list = messages[chatId],
              let index = list.firstIndex(where: { $0.id == id }) else {
            return
        }
        list[index] = transform(list[index])
        messages[chatId] = list
    }

    func updateChatActivity(chatId: String, at now: Date) {
        guard let index = chats.firstIndex(where: { $0.id == chatId }) else {
            return
        }
        let current = chats[index]
        chats[index] = Chat(
            id: current.id,
            botId: current.botId,
            title: current.title,
            createdAt: current.createdAt,
            updatedAt: now
        )
    }
}

enum DemoDigest {
    static func nonCryptographicFingerprintHex(_ data: Data) -> String {
        let normalized = data.isEmpty ? Data([0]) : data
        var result = ""
        for seed in [UInt64(14695981039346656037), UInt64(9521211207457086692)] {
            var hash = seed
            for byte in normalized {
                hash ^= UInt64(byte)
                hash = hash &* 1099511628211
            }
            result += String(format: "%016llx", hash)
            for byte in normalized.reversed() {
                hash ^= UInt64(byte)
                hash = hash &* 1099511628211
            }
            result += String(format: "%016llx", hash)
        }
        return result
    }
}

extension DemoService {
    func cancelAllActiveTurns() async {
        let now = await clock.now()
        for turnId in Array(activeTurns.keys) {
            cancelActiveTurn(turnId: turnId, at: now)
        }
    }
}
