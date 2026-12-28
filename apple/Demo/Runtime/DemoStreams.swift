import Foundation
import TapsCore

struct DemoProjectionSnapshot: Equatable, Sendable {
    let generation: Int
    let revision: Int
    let tasks: [TaskListItem]
    let latestSteps: [String: String]
    let approvals: [Approval]
    let receipts: [String: DecisionReceipt]
    let outcomes: [String: DecisionOutcome]
    let answeredElsewhere: Set<String>
    let fullFacts: [String: [ApprovalFact]]
    let answerSteps: [String: String]
}

enum DemoSubscriptionKind: Equatable, Sendable {
    case allTasks(botId: String?)
    case detail(taskId: String)
    case turn(turnId: String)
}

struct DemoSubscription {
    let id: Int
    let kind: DemoSubscriptionKind
    let continuation: AsyncThrowingStream<Data, any Error>.Continuation
}

enum DemoWire {
    static func dateString(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        return formatter.string(from: date)
    }

    static func frame(_ object: [String: Any]) -> Data? {
        guard JSONSerialization.isValidJSONObject(object) else {
            return nil
        }
        let data: Data
        do {
            data = try JSONSerialization.data(withJSONObject: object, options: [])
        } catch {
            return nil
        }
        var frame = Data("data: ".utf8)
        frame.append(data)
        frame.append(Data("\n\n".utf8))
        return frame
    }

    static func jsonValue(_ value: JSONValue) -> Any {
        switch value {
        case .string(let text):
            return text
        case .number(let number):
            return number
        case .bool(let bool):
            return bool
        case .null:
            return NSNull()
        case .array(let items):
            return items.map(jsonValue)
        case .object(let dictionary):
            var result: [String: Any] = [:]
            for (key, item) in dictionary {
                result[key] = jsonValue(item)
            }
            return result
        }
    }

    static func block(_ block: MessageBlock) -> [String: Any] {
        switch block {
        case .text(let text):
            return ["type": "text", "text": text]
        case .toolCall(let callId, let name, let arguments):
            var mapped: [String: Any] = [:]
            for (key, value) in arguments {
                mapped[key] = jsonValue(value)
            }
            return [
                "type": "tool_call",
                "callId": callId,
                "name": name,
                "arguments": mapped,
            ]
        case .toolResult(let callId, let name, let ok, let output):
            return [
                "type": "tool_result",
                "callId": callId,
                "name": name,
                "ok": ok,
                "output": output,
            ]
        case .status(let state, let text):
            return ["type": "status", "state": state.rawValue, "text": text]
        case .approval(let approvalId, let title, let state, let answeredAt, let outcome, let choice):
            var object: [String: Any] = [
                "type": "approval",
                "approvalId": approvalId,
                "title": title,
                "state": state.rawValue,
            ]
            if let answeredAt {
                object["answeredAt"] = dateString(answeredAt)
            }
            if let outcome {
                object["outcome"] = outcome
            }
            if let choice {
                object["choice"] = choice
            }
            return object
        case .image(let reference):
            return attachmentReferenceWire(reference, type: "image")
        case .file(let reference):
            return attachmentReferenceWire(reference, type: "file")
        case .unknown(let type):
            return ["type": type]
        }
    }

    private static func attachmentReferenceWire(
        _ item: AttachmentReference,
        type: String
    ) -> [String: Any] {
        [
            "type": type,
            "attachmentId": item.attachmentId,
            "mimeType": item.mimeType,
            "filename": item.filename,
            "sizeBytes": item.sizeBytes,
        ]
    }

    static func message(_ message: Message) -> [String: Any] {
        var object: [String: Any] = [
            "id": message.id,
            "chatId": message.chatId,
            "turnId": message.turnId,
            "seq": message.seq,
            "role": message.role.rawValue,
            "status": message.status.rawValue,
            "blocks": message.blocks.map(block),
            "createdAt": dateString(message.createdAt),
        ]
        if let completedAt = message.completedAt {
            object["completedAt"] = dateString(completedAt)
        }
        if let turn = message.turn {
            var turnObject: [String: Any] = [
                "id": turn.id,
                "status": turn.status.rawValue,
            ]
            if let error = turn.error {
                turnObject["error"] = ["code": error.code, "message": error.message]
            }
            object["turn"] = turnObject
        }
        return object
    }

    static func taskItem(_ item: TaskListItem) -> [String: Any] {
        var object: [String: Any] = [
            "id": item.id,
            "botId": item.botId,
            "title": item.title,
            "status": item.status.rawValue,
            "createdAt": dateString(item.createdAt),
            "updatedAt": dateString(item.updatedAt),
        ]
        if let chatId = item.chatId {
            object["chatId"] = chatId
        }
        if let summary = item.summary {
            object["summary"] = summary
        }
        if let error = item.error {
            object["error"] = ["code": error.code, "message": error.message]
        }
        if let startedAt = item.startedAt {
            object["startedAt"] = dateString(startedAt)
        }
        if let completedAt = item.completedAt {
            object["completedAt"] = dateString(completedAt)
        }
        if let routineId = item.routineId {
            object["routineId"] = routineId
        }
        return object
    }

    static func taskEvent(_ record: TaskEventRecord) -> [String: Any] {
        [
            "id": record.id,
            "taskId": record.taskId,
            "type": record.kind.rawValue,
            "message": record.message,
            "createdAt": dateString(record.createdAt),
        ]
    }

    static func approvalWire(_ approval: Approval) -> [String: Any] {
        var object: [String: Any] = [
            "id": approval.id,
            "botId": approval.botId,
            "kind": approval.kind.rawValue,
            "title": approval.title,
            "detail": approval.detail,
            "facts": approval.facts.map { ["label": $0.label, "value": $0.value] },
            "factsCut": approval.factsCut,
            "actionLabel": approval.actionLabel,
            "risk": approval.risk.rawValue,
            "options": approval.options.map {
                ["id": $0.id, "label": $0.label, "detail": $0.detail]
            },
            "status": approval.status.rawValue,
            "execution": approval.execution.rawValue,
            "createdAt": dateString(approval.createdAt),
            "expiresAt": dateString(approval.expiresAt),
        ]
        if let chatId = approval.chatId {
            object["chatId"] = chatId
        }
        if let taskId = approval.taskId {
            object["taskId"] = taskId
        }
        if let connectorId = approval.connectorId {
            object["connectorId"] = connectorId
        }
        if let connectorName = approval.connectorName {
            object["connectorName"] = connectorName
        }
        if let toolName = approval.toolName {
            object["toolName"] = toolName
        }
        if let recommended = approval.recommendedOptionId {
            object["recommendedOptionId"] = recommended
        }
        if let selected = approval.selectedOptionId {
            object["selectedOptionId"] = selected
        }
        if let answeredAt = approval.answeredAt {
            object["answeredAt"] = dateString(answeredAt)
        }
        return object
    }

    static func taskStreamEvent(_ event: TaskStreamEvent) -> [String: Any]? {
        switch event {
        case .created(let item):
            return ["type": "task.created", "task": taskItem(item)]
        case .updated(let item):
            return ["type": "task.updated", "task": taskItem(item)]
        case .completed(let item):
            return ["type": "task.completed", "task": taskItem(item)]
        case .failed(let item):
            return ["type": "task.failed", "task": taskItem(item)]
        case .canceled(let item):
            return ["type": "task.canceled", "task": taskItem(item)]
        case .deleted(let taskId, let botId, let chatId):
            var object: [String: Any] = [
                "type": "task.deleted",
                "taskId": taskId,
                "botId": botId,
            ]
            if let chatId {
                object["chatId"] = chatId
            }
            return object
        case .progress(let taskId, let botId, let chatId, let record):
            var object: [String: Any] = [
                "type": "task.progress",
                "taskId": taskId,
                "botId": botId,
                "event": taskEvent(record),
            ]
            if let chatId {
                object["chatId"] = chatId
            }
            return object
        case .approvalCreated(let approval):
            return ["type": "approval.created", "approval": approvalWire(approval)]
        case .approvalUpdated(let approval):
            return ["type": "approval.updated", "approval": approvalWire(approval)]
        case .unknown(let type):
            return ["type": type]
        }
    }

    static func turnEvent(_ event: TurnEvent) -> [String: Any]? {
        switch event {
        case .turnStarted(let turnId, let chatId, let message):
            return [
                "type": "turn.started",
                "turnId": turnId,
                "chatId": chatId,
                "message": self.message(message),
            ]
        case .messageStarted(let turnId, let message):
            return [
                "type": "message.started",
                "turnId": turnId,
                "message": self.message(message),
            ]
        case .blockStarted(let turnId, let messageId, let index, let block):
            return [
                "type": "block.started",
                "turnId": turnId,
                "messageId": messageId,
                "index": index,
                "block": self.block(block),
            ]
        case .blockDelta(let turnId, let messageId, let index, let text):
            return [
                "type": "block.delta",
                "turnId": turnId,
                "messageId": messageId,
                "index": index,
                "delta": ["type": "text", "text": text],
            ]
        case .blockCompleted(let turnId, let messageId, let index, let block):
            return [
                "type": "block.completed",
                "turnId": turnId,
                "messageId": messageId,
                "index": index,
                "block": self.block(block),
            ]
        case .messageCompleted(let turnId, let message):
            return [
                "type": "message.completed",
                "turnId": turnId,
                "message": self.message(message),
            ]
        case .messageFailed(let turnId, let message, let error):
            return [
                "type": "message.failed",
                "turnId": turnId,
                "message": self.message(message),
                "error": ["code": error.code, "message": error.message],
            ]
        case .turnCompleted(let turnId):
            return ["type": "turn.completed", "turnId": turnId]
        case .turnFailed(let turnId, let error):
            return [
                "type": "turn.failed",
                "turnId": turnId,
                "error": ["code": error.code, "message": error.message],
            ]
        case .unknown(let type):
            return ["type": type]
        }
    }
}

extension DemoService {
    func makeStream(
        kind: DemoSubscriptionKind,
        cancelTurnId: String? = nil
    ) throws -> (response: StreamingResponse, id: Int) {
        let id = nextSubscriptionID
        nextSubscriptionID += 1
        let (chunks, continuation) = AsyncThrowingStream<Data, any Error>.makeStream()
        subscriptions[id] = DemoSubscription(id: id, kind: kind, continuation: continuation)
        continuation.onTermination = { [weak self] _ in
            Task { [weak self] in
                await self?.removeSubscription(id: id)
            }
        }
        guard let url = URL(string: "https://demo.invalid/stream/\(id)"),
              let response = HTTPURLResponse(
                  url: url,
                  statusCode: 200,
                  httpVersion: "HTTP/1.1",
                  headerFields: ["Content-Type": "text/event-stream"]
              ) else {
            continuation.finish()
            throw TapsClientError.invalidResponse("Could not build the event stream.")
        }
        let cancel: @Sendable () -> Void = { [weak self] in
            continuation.finish()
            guard let self else {
                return
            }
            Task {
                await self.subscriptionCancelled(id: id, cancelTurnId: cancelTurnId)
            }
        }
        let streaming = StreamingResponse(response: response, chunks: chunks, cancel: cancel)
        return (streaming, id)
    }

    func removeSubscription(id: Int) {
        subscriptions.removeValue(forKey: id)
    }

    func subscriptionCancelled(id: Int, cancelTurnId: String?) async {
        if let subscription = subscriptions.removeValue(forKey: id) {
            subscription.continuation.finish()
        }
        if let cancelTurnId {
            let now = await clock.now()
            cancelActiveTurn(turnId: cancelTurnId, at: now)
        }
    }

    func streamAllTaskEvents(botId: String?) async throws -> TaskEventStream {
        try await warmUp()
        try ensureOnline()
        let streamed = try makeStream(kind: .allTasks(botId: botId))
        return TaskEventStream(streamed.response, endsAtFinalEvent: false)
    }

    func streamTaskEvents(id: String) async throws -> TaskEventStream {
        try await warmUp()
        try ensureOnline()
        guard let record = tasks[id] else {
            throw serverError(status: 404, code: "not_found", message: "That task no longer exists.")
        }
        let streamed = try makeStream(kind: .detail(taskId: id))
        if record.item.status.isFinished {
            let event: TaskStreamEvent
            switch record.item.status {
            case .completed:
                event = .completed(record.item)
            case .failed:
                event = .failed(record.item)
            case .canceled:
                event = .canceled(record.item)
            default:
                event = .updated(record.item)
            }
            if let frame = DemoWire.taskStreamEvent(event).flatMap(DemoWire.frame),
               let subscription = subscriptions[streamed.id] {
                subscription.continuation.yield(frame)
                subscription.continuation.finish()
                subscriptions.removeValue(forKey: streamed.id)
            }
        }
        return TaskEventStream(streamed.response, endsAtFinalEvent: true)
    }

    func broadcastTaskEvent(_ event: TaskStreamEvent) {
        guard let object = DemoWire.taskStreamEvent(event),
              let frame = DemoWire.frame(object) else {
            return
        }
        let eventTaskId = taskIdentifier(for: event)
        let eventBot = botIdentifier(for: event)
        var removals: [Int] = []
        for (id, subscription) in subscriptions {
            switch subscription.kind {
            case .allTasks(let filter):
                if let filter, filter != eventBot {
                    continue
                }
                let result = subscription.continuation.yield(frame)
                if case .terminated = result {
                    removals.append(id)
                }
            case .detail(let taskId):
                guard eventTaskId == taskId else {
                    continue
                }
                let result = subscription.continuation.yield(frame)
                if case .terminated = result {
                    removals.append(id)
                }
                let finished: Bool
                switch event {
                case .completed, .failed, .canceled, .deleted:
                    finished = true
                default:
                    finished = false
                }
                if finished {
                    subscription.continuation.finish()
                    removals.append(id)
                }
            case .turn:
                continue
            }
        }
        for id in Set(removals) {
            subscriptions.removeValue(forKey: id)
        }
    }

    func broadcastTurnEvent(_ event: TurnEvent, turnId: String) {
        guard let object = DemoWire.turnEvent(event),
              let frame = DemoWire.frame(object) else {
            return
        }
        var removals: [Int] = []
        for (id, subscription) in subscriptions {
            guard case .turn(let compared) = subscription.kind, compared == turnId else {
                continue
            }
            let result = subscription.continuation.yield(frame)
            if case .terminated = result {
                removals.append(id)
            }
        }
        for id in removals {
            subscriptions.removeValue(forKey: id)
        }
    }

    func finishTurnSubscriptions(turnId: String) {
        var removals: [Int] = []
        for (id, subscription) in subscriptions {
            if case .turn(let compared) = subscription.kind, compared == turnId {
                subscription.continuation.finish()
                removals.append(id)
            }
        }
        for id in removals {
            subscriptions.removeValue(forKey: id)
        }
    }

    private func taskIdentifier(for event: TaskStreamEvent) -> String? {
        switch event {
        case .created(let item), .updated(let item), .completed(let item),
             .failed(let item), .canceled(let item):
            return item.id
        case .deleted(let taskId, _, _):
            return taskId
        case .progress(let taskId, _, _, _):
            return taskId
        case .approvalCreated, .approvalUpdated, .unknown:
            return nil
        }
    }

    private func botIdentifier(for event: TaskStreamEvent) -> String? {
        switch event {
        case .created(let item), .updated(let item), .completed(let item),
             .failed(let item), .canceled(let item):
            return item.botId
        case .deleted(_, let botId, _):
            return botId
        case .progress(_, let botId, _, _):
            return botId
        case .approvalCreated(let approval), .approvalUpdated(let approval):
            return approval.botId
        case .unknown:
            return nil
        }
    }
}

extension DemoService {
    func allTaskSubscriptionCount() -> Int {
        subscriptions.values.filter { subscription in
            if case .allTasks = subscription.kind {
                return true
            }
            return false
        }.count
    }

}
