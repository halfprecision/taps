import Foundation
import Synchronization
@testable import TapsCore

func fixtureBot(
    id: String = "b1",
    provider: String = "local",
    model: String = "m1"
) -> Bot {
    Bot(
        id: id,
        name: "Taps",
        instructions: "",
        provider: provider,
        model: model,
        createdAt: testDate(10),
        updatedAt: testDate(10)
    )
}

func fixtureChat(
    id: String = "c1",
    botId: String = "b1",
    title: String = "Chat",
    created: TimeInterval = 10
) -> Chat {
    Chat(
        id: id,
        botId: botId,
        title: title,
        createdAt: testDate(created),
        updatedAt: testDate(created)
    )
}

func fixtureMessage(
    id: String,
    chatId: String = "c1",
    turnId: String = "t1",
    seq: Int,
    role: Message.Role = .assistant,
    status: Message.Status = .complete,
    blocks: [MessageBlock] = [],
    turn: MessageTurn? = nil,
    completedAt: TimeInterval? = nil
) -> Message {
    Message(
        id: id,
        chatId: chatId,
        turnId: turnId,
        seq: seq,
        role: role,
        status: status,
        blocks: blocks,
        createdAt: testDate(100),
        completedAt: completedAt.map(testDate),
        turn: turn
    )
}

func fixtureUserMessage(
    text: String,
    id: String = "m1",
    seq: Int = 1,
    turnId: String = "t1",
    turnStatus: TurnStatus? = .completed,
    errorMessage: String? = nil
) -> Message {
    let turn: MessageTurn?
    if let turnStatus {
        let error: TurnFailure? = turnStatus == .failed
            ? TurnFailure(code: "provider_error", message: errorMessage ?? "Failed.")
            : nil
        turn = MessageTurn(id: turnId, status: turnStatus, error: error)
    } else {
        turn = nil
    }
    return fixtureMessage(
        id: id,
        turnId: turnId,
        seq: seq,
        role: .user,
        status: .complete,
        blocks: [.text(text)],
        turn: turn
    )
}

func fixtureAssistantMessage(
    id: String = "m2",
    seq: Int = 2,
    turnId: String = "t1",
    status: Message.Status = .streaming,
    text: String? = nil,
    blocks: [MessageBlock]? = nil,
    turnStatus: TurnStatus? = nil,
    errorMessage: String? = nil
) -> Message {
    let resolvedBlocks: [MessageBlock]
    if let blocks {
        resolvedBlocks = blocks
    } else if let text {
        resolvedBlocks = [.text(text)]
    } else {
        resolvedBlocks = []
    }
    let turn: MessageTurn?
    if let turnStatus {
        let error: TurnFailure? = turnStatus == .failed
            ? TurnFailure(code: "provider_error", message: errorMessage ?? "Failed.")
            : nil
        turn = MessageTurn(id: turnId, status: turnStatus, error: error)
    } else {
        turn = nil
    }
    return fixtureMessage(
        id: id,
        turnId: turnId,
        seq: seq,
        role: .assistant,
        status: status,
        blocks: resolvedBlocks,
        turn: turn
    )
}

func fixtureApproval(
    id: String = "a1",
    botId: String = "b1",
    chatId: String? = "c1",
    taskId: String? = nil,
    kind: ApprovalKind = .action,
    title: String = "Delete file?",
    detail: String = "Can't be undone",
    facts: [ApprovalFact] = [],
    factsCut: Bool = false,
    connectorId: String? = "github",
    connectorName: String? = "GitHub",
    toolName: String? = "delete_file",
    actionLabel: String = "Delete",
    risk: ApprovalRisk = .permanent,
    options: [ApprovalOption] = [],
    recommendedOptionId: String? = nil,
    selectedOptionId: String? = nil,
    status: ApprovalStatus = .pending,
    execution: ApprovalExecution = .none,
    createdAt: Date = testDate(100),
    expiresAt: Date = testDate(100 + 86_400),
    answeredAt: Date? = nil
) -> Approval {
    Approval(
        id: id,
        botId: botId,
        chatId: chatId,
        taskId: taskId,
        kind: kind,
        title: title,
        detail: detail,
        facts: facts,
        factsCut: factsCut,
        connectorId: connectorId,
        connectorName: connectorName,
        toolName: toolName,
        actionLabel: actionLabel,
        risk: risk,
        options: options,
        recommendedOptionId: recommendedOptionId,
        selectedOptionId: selectedOptionId,
        status: status,
        execution: execution,
        createdAt: createdAt,
        expiresAt: expiresAt,
        answeredAt: answeredAt
    )
}

func fixtureApprovalJSON(
    id: String = "a1",
    botId: String = "b1",
    chatId: String? = "c1",
    taskId: String? = nil,
    kind: String = "action",
    title: String = "Delete file?",
    detail: String = "",
    facts: String = "[]",
    factsCut: Bool = false,
    connectorId: String? = "github",
    connectorName: String? = "GitHub",
    toolName: String? = "delete_file",
    actionLabel: String = "Delete",
    risk: String = "normal",
    options: String = "[]",
    recommendedOptionId: String? = nil,
    selectedOptionId: String? = nil,
    status: String = "pending",
    execution: String = "none",
    createdAt: String = "2026-01-02T03:04:05Z",
    expiresAt: String = "2026-01-03T03:04:05Z",
    answeredAt: String? = nil
) -> String {
    return "{\"id\":\"\(jsonEscape(id))\",\"botId\":\"\(jsonEscape(botId))\",\"chatId\":\(fixtureJSONString(chatId)),\"taskId\":\(fixtureJSONString(taskId)),\"kind\":\"\(jsonEscape(kind))\",\"title\":\"\(jsonEscape(title))\",\"detail\":\"\(jsonEscape(detail))\",\"facts\":\(facts),\"factsCut\":\(factsCut ? "true" : "false"),\"connectorId\":\(fixtureJSONString(connectorId)),\"connectorName\":\(fixtureJSONString(connectorName)),\"toolName\":\(fixtureJSONString(toolName)),\"actionLabel\":\"\(jsonEscape(actionLabel))\",\"risk\":\"\(jsonEscape(risk))\",\"options\":\(options),\"recommendedOptionId\":\(fixtureJSONString(recommendedOptionId)),\"selectedOptionId\":\(fixtureJSONString(selectedOptionId)),\"status\":\"\(jsonEscape(status))\",\"execution\":\"\(jsonEscape(execution))\",\"createdAt\":\"\(createdAt)\",\"expiresAt\":\"\(expiresAt)\",\"answeredAt\":\(answeredAt.map { "\"\($0)\"" } ?? "null")}"
}

func approvalEventSSE(
    id: Int,
    type: String,
    approvalJSON: String
) -> Data {
    return fixtureSSE(
        id: id,
        type: type,
        fields: "\"approval\":\(approvalJSON)"
    )
}

func fixturePage(
    _ messages: [Message],
    nextBefore: Int? = nil
) -> MessagePage {
    MessagePage(messages: messages, nextBefore: nextBefore)
}

@MainActor
func waitUntil(
    _ condition: @escaping () -> Bool,
    timeout: Duration = .seconds(10)
) async {
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: timeout)
    var yields = 0
    while !condition() {
        if clock.now >= deadline {
            return
        }
        yields += 1
        if yields <= 100 {
            await Task.yield()
        } else {
            try? await Task.sleep(for: .milliseconds(1))
        }
    }
}

final class SleepRecorder: Sendable {
    private let state = Mutex<[Duration]>([])

    func sleep(_ duration: Duration) async throws {
        state.withLock { $0.append(duration) }
    }

    var durations: [Duration] {
        state.withLock { $0 }
    }
}

func jsonEscape(_ text: String) -> String {
    text
        .replacingOccurrences(of: "\\", with: "\\\\")
        .replacingOccurrences(of: "\"", with: "\\\"")
        .replacingOccurrences(of: "\n", with: "\\n")
        .replacingOccurrences(of: "\r", with: "\\r")
        .replacingOccurrences(of: "\t", with: "\\t")
}

func fixtureUserJSON(
    id: String = "m1",
    turnId: String = "t1",
    seq: Int = 1,
    text: String = "Hello",
    turnStatus: String? = nil,
    turnErrorMessage: String? = nil
) -> String {
    let escaped = jsonEscape(text)
    let blocks = "[{\"type\":\"text\",\"text\":\"\(escaped)\"}]"
    let turn: String
    if let turnStatus {
        let errorJSON: String
        if let turnErrorMessage {
            errorJSON = "{\"code\":\"provider_error\",\"message\":\"\(jsonEscape(turnErrorMessage))\"}"
        } else {
            errorJSON = "null"
        }
        turn = "{\"id\":\"\(turnId)\",\"status\":\"\(turnStatus)\",\"error\":\(errorJSON)}"
    } else {
        turn = "null"
    }
    return "{\"id\":\"\(id)\",\"chatId\":\"c1\",\"turnId\":\"\(turnId)\",\"seq\":\(seq),\"role\":\"user\",\"status\":\"complete\",\"blocks\":\(blocks),\"createdAt\":\"2023-11-14T22:13:20Z\",\"completedAt\":\"2023-11-14T22:13:20Z\",\"turn\":\(turn)}"
}

func fixtureAssistantJSON(
    id: String = "m2",
    turnId: String = "t1",
    seq: Int = 2,
    status: String = "streaming",
    text: String? = nil,
    turnStatus: String? = nil,
    turnErrorMessage: String? = nil
) -> String {
    let blocks: String
    if let text {
        blocks = "[{\"type\":\"text\",\"text\":\"\(jsonEscape(text))\"}]"
    } else {
        blocks = "[]"
    }
    let completedAt: String
    if status == "complete" || status == "failed" || status == "aborted" {
        completedAt = "\"2023-11-14T22:13:21Z\""
    } else {
        completedAt = "null"
    }
    let turn: String
    if let turnStatus {
        let errorJSON: String
        if let turnErrorMessage {
            errorJSON = "{\"code\":\"provider_error\",\"message\":\"\(jsonEscape(turnErrorMessage))\"}"
        } else {
            errorJSON = "null"
        }
        turn = "{\"id\":\"\(turnId)\",\"status\":\"\(turnStatus)\",\"error\":\(errorJSON)}"
    } else {
        turn = "null"
    }
    return "{\"id\":\"\(id)\",\"chatId\":\"c1\",\"turnId\":\"\(turnId)\",\"seq\":\(seq),\"role\":\"assistant\",\"status\":\"\(status)\",\"blocks\":\(blocks),\"createdAt\":\"2023-11-14T22:13:20Z\",\"completedAt\":\(completedAt),\"turn\":\(turn)}"
}

func fixtureSSE(id: Int, type: String, fields: String) -> Data {
    Data("id: \(id)\nevent: \(type)\ndata: {\"type\":\"\(type)\",\(fields)}\n\n".utf8)
}

func turnStartedSSE(
    id: Int = 1,
    turnId: String = "t1",
    messageJSON: String
) -> Data {
    fixtureSSE(
        id: id,
        type: "turn.started",
        fields: "\"turnId\":\"\(turnId)\",\"chatId\":\"c1\",\"message\":\(messageJSON)"
    )
}

func messageStartedSSE(
    id: Int = 2,
    turnId: String = "t1",
    messageJSON: String
) -> Data {
    fixtureSSE(
        id: id,
        type: "message.started",
        fields: "\"turnId\":\"\(turnId)\",\"message\":\(messageJSON)"
    )
}

func blockStartedSSE(
    id: Int = 3,
    turnId: String = "t1",
    messageId: String = "m2",
    index: Int = 0,
    type: String = "text",
    text: String = ""
) -> Data {
    fixtureSSE(
        id: id,
        type: "block.started",
        fields: "\"turnId\":\"\(turnId)\",\"messageId\":\"\(messageId)\",\"index\":\(index),\"block\":{\"type\":\"\(type)\",\"text\":\"\(jsonEscape(text))\"}"
    )
}

func blockDeltaSSE(
    id: Int = 4,
    turnId: String = "t1",
    messageId: String = "m2",
    index: Int = 0,
    text: String
) -> Data {
    fixtureSSE(
        id: id,
        type: "block.delta",
        fields: "\"turnId\":\"\(turnId)\",\"messageId\":\"\(messageId)\",\"index\":\(index),\"delta\":{\"type\":\"text\",\"text\":\"\(jsonEscape(text))\"}"
    )
}

func blockCompletedSSE(
    id: Int = 6,
    turnId: String = "t1",
    messageId: String = "m2",
    index: Int = 0,
    text: String
) -> Data {
    fixtureSSE(
        id: id,
        type: "block.completed",
        fields: "\"turnId\":\"\(turnId)\",\"messageId\":\"\(messageId)\",\"index\":\(index),\"block\":{\"type\":\"text\",\"text\":\"\(jsonEscape(text))\"}"
    )
}

func messageCompletedSSE(
    id: Int = 7,
    turnId: String = "t1",
    messageJSON: String
) -> Data {
    fixtureSSE(
        id: id,
        type: "message.completed",
        fields: "\"turnId\":\"\(turnId)\",\"message\":\(messageJSON)"
    )
}

func messageFailedSSE(
    id: Int = 7,
    turnId: String = "t1",
    messageJSON: String,
    errorMessage: String
) -> Data {
    fixtureSSE(
        id: id,
        type: "message.failed",
        fields: "\"turnId\":\"\(turnId)\",\"message\":\(messageJSON),\"error\":{\"code\":\"provider_error\",\"message\":\"\(jsonEscape(errorMessage))\"}"
    )
}

func turnCompletedSSE(id: Int = 8, turnId: String = "t1") -> Data {
    fixtureSSE(id: id, type: "turn.completed", fields: "\"turnId\":\"\(turnId)\"")
}

func turnFailedSSE(
    id: Int = 8,
    turnId: String = "t1",
    errorMessage: String
) -> Data {
    fixtureSSE(
        id: id,
        type: "turn.failed",
        fields: "\"turnId\":\"\(turnId)\",\"error\":{\"code\":\"provider_error\",\"message\":\"\(jsonEscape(errorMessage))\"}"
    )
}

func fixtureJSONString(_ value: String?) -> String {
    guard let value else {
        return "null"
    }
    return "\"\(jsonEscape(value))\""
}

func fixtureTask(
    id: String = "t1",
    botId: String = "b1",
    chatId: String? = nil,
    title: String = "Task",
    status: TaskStatus = .queued,
    summary: String? = nil,
    error: TaskFailure? = nil,
    created: TimeInterval = 1700000000,
    updated: TimeInterval? = nil,
    started: TimeInterval? = nil,
    completed: TimeInterval? = nil,
    routineId: String? = nil
) -> TaskListItem {
    TaskListItem(
        id: id,
        botId: botId,
        chatId: chatId,
        title: title,
        status: status,
        summary: summary,
        error: error,
        createdAt: testDate(created),
        updatedAt: testDate(updated ?? created),
        startedAt: started.map(testDate),
        completedAt: completed.map(testDate),
        routineId: routineId
    )
}

func fixtureTaskRecord(
    id: String = "t1",
    botId: String = "b1",
    chatId: String? = nil,
    title: String = "Task",
    status: TaskStatus = .queued,
    summary: String? = nil,
    error: TaskFailure? = nil,
    created: TimeInterval = 1700000000,
    updated: TimeInterval? = nil,
    started: TimeInterval? = nil,
    completed: TimeInterval? = nil,
    prompt: String = "Do the thing",
    result: String? = nil,
    routineId: String? = nil
) -> TaskRecord {
    TaskRecord(
        item: fixtureTask(
            id: id,
            botId: botId,
            chatId: chatId,
            title: title,
            status: status,
            summary: summary,
            error: error,
            created: created,
            updated: updated,
            started: started,
            completed: completed,
            routineId: routineId
        ),
        prompt: prompt,
        result: result
    )
}

func fixtureTaskJSON(
    id: String = "t1",
    botId: String = "b1",
    chatId: String? = nil,
    title: String = "Task",
    status: String = "queued",
    summary: String? = nil,
    error: TaskFailure? = nil,
    createdAt: String = "2023-11-14T22:13:20Z",
    updatedAt: String = "2023-11-14T22:13:20Z",
    startedAt: String? = nil,
    completedAt: String? = nil,
    routineId: String? = nil
) -> String {
    let errorJSON: String
    if let error {
        errorJSON = "{\"code\":\"\(jsonEscape(error.code))\",\"message\":\"\(jsonEscape(error.message))\"}"
    } else {
        errorJSON = "null"
    }
    return "{\"id\":\"\(jsonEscape(id))\",\"botId\":\"\(jsonEscape(botId))\",\"chatId\":\(fixtureJSONString(chatId)),\"title\":\"\(jsonEscape(title))\",\"status\":\"\(jsonEscape(status))\",\"summary\":\(fixtureJSONString(summary)),\"error\":\(errorJSON),\"createdAt\":\"\(createdAt)\",\"updatedAt\":\"\(updatedAt)\",\"startedAt\":\(fixtureJSONString(startedAt)),\"completedAt\":\(fixtureJSONString(completedAt)),\"routineId\":\(fixtureJSONString(routineId))}"
}

func fixtureTaskRecordJSON(
    id: String = "t1",
    botId: String = "b1",
    chatId: String? = nil,
    title: String = "Task",
    status: String = "queued",
    summary: String? = nil,
    error: TaskFailure? = nil,
    createdAt: String = "2023-11-14T22:13:20Z",
    updatedAt: String = "2023-11-14T22:13:20Z",
    startedAt: String? = nil,
    completedAt: String? = nil,
    prompt: String = "Do the thing",
    result: String? = nil,
    routineId: String? = nil
) -> String {
    let item = fixtureTaskJSON(
        id: id,
        botId: botId,
        chatId: chatId,
        title: title,
        status: status,
        summary: summary,
        error: error,
        createdAt: createdAt,
        updatedAt: updatedAt,
        startedAt: startedAt,
        completedAt: completedAt,
        routineId: routineId
    )
    return String(item.dropLast()) + ",\"prompt\":\"\(jsonEscape(prompt))\",\"result\":\(fixtureJSONString(result))}"
}

func fixtureTaskEvent(
    id: Int = 1,
    taskId: String = "t1",
    kind: TaskEventRecord.Kind = .created,
    message: String = "",
    created: TimeInterval = 1700000000
) -> TaskEventRecord {
    TaskEventRecord(
        id: id,
        taskId: taskId,
        kind: kind,
        message: message,
        createdAt: testDate(created)
    )
}

func fixtureTaskEventJSON(
    id: Int = 1,
    taskId: String = "t1",
    type: String = "created",
    message: String = "",
    createdAt: String = "2023-11-14T22:13:20Z"
) -> String {
    return "{\"id\":\(id),\"taskId\":\"\(jsonEscape(taskId))\",\"type\":\"\(jsonEscape(type))\",\"message\":\"\(jsonEscape(message))\",\"createdAt\":\"\(createdAt)\"}"
}

func taskSSE(id: Int = 1, type: String, fields: String) -> Data {
    return fixtureSSE(id: id, type: type, fields: fields)
}

func taskCreatedSSE(id: Int = 1, taskJSON: String) -> Data {
    return taskSSE(id: id, type: "task.created", fields: "\"task\":\(taskJSON)")
}

func taskUpdatedSSE(id: Int = 1, taskJSON: String) -> Data {
    return taskSSE(id: id, type: "task.updated", fields: "\"task\":\(taskJSON)")
}

func taskCompletedSSE(id: Int = 1, taskJSON: String) -> Data {
    return taskSSE(id: id, type: "task.completed", fields: "\"task\":\(taskJSON)")
}

func taskFailedSSE(id: Int = 1, taskJSON: String) -> Data {
    return taskSSE(id: id, type: "task.failed", fields: "\"task\":\(taskJSON)")
}

func taskCanceledSSE(id: Int = 1, taskJSON: String) -> Data {
    return taskSSE(id: id, type: "task.canceled", fields: "\"task\":\(taskJSON)")
}

func taskDeletedSSE(
    id: Int = 1,
    taskId: String = "t1",
    botId: String = "b1",
    chatId: String? = nil
) -> Data {
    return taskSSE(
        id: id,
        type: "task.deleted",
        fields: "\"taskId\":\"\(jsonEscape(taskId))\",\"botId\":\"\(jsonEscape(botId))\",\"chatId\":\(fixtureJSONString(chatId))"
    )
}

func fixtureRoutineRun(
    id: String = "run1",
    routineId: String = "r1",
    taskId: String? = "t1",
    trigger: RoutineRunTrigger = .scheduled,
    status: RoutineRunStatus = .completed,
    scheduledFor: Date? = nil,
    skipReason: RoutineSkipReason? = nil,
    summary: String? = nil,
    errorMessage: String? = nil,
    started: TimeInterval = 1000,
    completed: TimeInterval? = nil
) -> RoutineRun {
    RoutineRun(
        id: id,
        routineId: routineId,
        taskId: taskId,
        trigger: trigger,
        status: status,
        scheduledFor: scheduledFor,
        skipReason: skipReason,
        summary: summary,
        errorMessage: errorMessage,
        startedAt: testDate(started),
        completedAt: completed.map(testDate)
    )
}

func fixtureRoutine(
    id: String = "r1",
    botId: String = "b1",
    title: String = "Morning summary",
    prompt: String = "Summarize my day",
    schedule: RoutineSchedule = .cron(expression: "0 7 * * *"),
    timeZone: String = "Europe/Oslo",
    enabled: Bool = true,
    nextRunAt: Date? = testDate(2000),
    lastRun: RoutineRun? = nil,
    created: TimeInterval = 1000,
    updated: TimeInterval? = nil
) -> Routine {
    Routine(
        id: id,
        botId: botId,
        title: title,
        prompt: prompt,
        schedule: schedule,
        timeZone: timeZone,
        enabled: enabled,
        nextRunAt: nextRunAt,
        lastRun: lastRun,
        createdAt: testDate(created),
        updatedAt: testDate(updated ?? created)
    )
}

func taskProgressSSE(
    id: Int = 1,
    taskId: String = "t1",
    botId: String = "b1",
    chatId: String? = nil,
    eventId: Int = 1,
    kind: String = "progress",
    message: String = "Working",
    createdAt: String = "2023-11-14T22:13:20Z"
) -> Data {
    let event = fixtureTaskEventJSON(
        id: eventId,
        taskId: taskId,
        type: kind,
        message: message,
        createdAt: createdAt
    )
    return taskSSE(
        id: id,
        type: "task.progress",
        fields: "\"taskId\":\"\(jsonEscape(taskId))\",\"botId\":\"\(jsonEscape(botId))\",\"chatId\":\(fixtureJSONString(chatId)),\"event\":\(event)"
    )
}
