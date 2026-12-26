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
