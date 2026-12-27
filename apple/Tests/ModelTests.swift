import Foundation
import Testing
@testable import TapsCore

struct ModelTests {
    private let messageJSON = #"{"id":"m2","chatId":"c1","turnId":"t1","seq":3,"role":"assistant","status":"complete","blocks":[{"type":"text","text":"Hello"}],"createdAt":"2026-01-02T03:04:05.678Z","completedAt":"2026-01-02T03:04:06Z"}"#

    private func expectedMessage() throws -> Message {
        let created = try Date.ISO8601FormatStyle(includingFractionalSeconds: true)
            .parse("2026-01-02T03:04:05.678Z")
        let completed = try Date.ISO8601FormatStyle(includingFractionalSeconds: false)
            .parse("2026-01-02T03:04:06Z")
        return Message(
            id: "m2",
            chatId: "c1",
            turnId: "t1",
            seq: 3,
            role: .assistant,
            status: .complete,
            blocks: [.text("Hello")],
            createdAt: created,
            completedAt: completed
        )
    }

    @Test func decodesEveryMessageBlock() throws {
        let textBlock = try decodeModel(MessageBlock.self, from: #"{"type":"text","text":"Hi"}"#)
        #expect(textBlock == .text("Hi"))

        let toolCall = try decodeModel(
            MessageBlock.self,
            from: #"{"type":"tool_call","callId":"c1","name":"send_message","arguments":{"text":"hi","count":2,"ok":true,"nested":null,"list":[1,"x",false]}}"#
        )
        #expect(toolCall == .toolCall(
            callId: "c1",
            name: "send_message",
            arguments: [
                "text": .string("hi"),
                "count": .number(2),
                "ok": .bool(true),
                "nested": .null,
                "list": .array([.number(1), .string("x"), .bool(false)]),
            ]
        ))

        let toolResult = try decodeModel(
            MessageBlock.self,
            from: #"{"type":"tool_result","callId":"c1","name":"read_file","ok":false,"output":"missing"}"#
        )
        #expect(toolResult == .toolResult(callId: "c1", name: "read_file", ok: false, output: "missing"))

        for (state, text) in [
            ("info", "Info"),
            ("working", "Working"),
            ("done", "Done"),
            ("error", "Error"),
        ] {
            let block = try decodeModel(
                MessageBlock.self,
                from: #"{"type":"status","state":"\#(state)","text":"\#(text)"}"#
            )
            let expectedState = try #require(MessageBlock.StatusState(rawValue: state))
            #expect(block == .status(state: expectedState, text: text))
        }

        for state in ["pending", "approved", "denied"] {
            let block = try decodeModel(
                MessageBlock.self,
                from: #"{"type":"approval","approvalId":"a1","title":"Run it?","state":"\#(state)"}"#
            )
            let expectedState = try #require(MessageBlock.ApprovalState(rawValue: state))
            #expect(block == .approval(
                approvalId: "a1",
                title: "Run it?",
                state: expectedState,
                answeredAt: nil,
                outcome: nil,
                choice: nil
            ))
        }
    }

    @Test func decodesUnknownBlockAndRejectsBadKnownBlock() throws {
        let unknown = try decodeModel(
            MessageBlock.self,
            from: #"{"type":"future_block","value":1}"#
        )
        #expect(unknown == .unknown(type: "future_block"))

        let badBlocks = [
            #"{"type":"text"}"#,
            #"{"type":"tool_call","callId":"c1","name":"x"}"#,
            #"{"type":"tool_result","callId":"c1","name":"x","ok":"yes","output":"o"}"#,
            #"{"type":"status","state":"strange","text":"x"}"#,
            #"{"type":"approval","approvalId":"a","title":"t","state":"maybe"}"#,
            #"{"text":"missing type"}"#,
        ]
        for json in badBlocks {
            do {
                _ = try decodeModel(MessageBlock.self, from: json)
                Issue.record("Expected decoding to fail for \(json)")
            } catch {
                // Any decoding error is expected here.
            }
        }
    }

    @Test func decodesMessageWithAndWithoutTurn() throws {
        let withTurnJSON = """
        {"id":"m1","chatId":"c1","turnId":"t1","seq":1,"role":"user","status":"complete","blocks":[{"type":"text","text":"Hi"}],"createdAt":"2026-01-02T03:04:05Z","completedAt":"2026-01-02T03:04:05Z","turn":{"id":"t1","status":"failed","error":{"code":"provider_error","message":"Boom"}}}
        """
        let withTurn = try decodeModel(Message.self, from: withTurnJSON)
        #expect(withTurn.role == .user)
        #expect(withTurn.status == .complete)
        #expect(withTurn.text == "Hi")
        #expect(withTurn.turn == MessageTurn(
            id: "t1",
            status: .failed,
            error: TurnFailure(code: "provider_error", message: "Boom")
        ))

        let withoutTurnJSON = """
        {"id":"m3","chatId":"c1","turnId":"t2","seq":2,"role":"assistant","status":"aborted","blocks":[{"type":"text","text":"A"},{"type":"status","state":"error","text":"!"},{"type":"text","text":"B"}],"createdAt":"2026-01-02T03:04:05Z"}
        """
        let withoutTurn = try decodeModel(Message.self, from: withoutTurnJSON)
        #expect(withoutTurn.role == .assistant)
        #expect(withoutTurn.status == .aborted)
        #expect(withoutTurn.completedAt == nil)
        #expect(withoutTurn.turn == nil)
        #expect(withoutTurn.text == "A\n\nB")
    }

    @Test func decodesJSONValueKinds() throws {
        let values = try decodeModel(
            [JSONValue].self,
            from: #"[true,false,1,2.5,"text",null,[1],{"a":true}]"#
        )
        #expect(values == [
            .bool(true),
            .bool(false),
            .number(1),
            .number(2.5),
            .string("text"),
            .null,
            .array([.number(1)]),
            .object(["a": .bool(true)]),
        ])
    }

    @Test func decodesDatesAndRejectsInvalidDate() throws {
        let botJSON = """
        {"id":"b1","name":"Taps","instructions":"","provider":"local","model":"m1","createdAt":"2026-01-02T03:04:05.678Z","updatedAt":"2026-01-02T03:04:05Z"}
        """
        let bot = try decodeModel(Bot.self, from: botJSON)
        let created = try Date.ISO8601FormatStyle(includingFractionalSeconds: true)
            .parse("2026-01-02T03:04:05.678Z")
        let updated = try Date.ISO8601FormatStyle(includingFractionalSeconds: false)
            .parse("2026-01-02T03:04:05Z")
        #expect(bot == Bot(
            id: "b1",
            name: "Taps",
            instructions: "",
            provider: "local",
            model: "m1",
            createdAt: created,
            updatedAt: updated
        ))

        let badJSON = """
        {"id":"b1","name":"Taps","instructions":"","provider":"local","model":"m1","createdAt":"yesterday","updatedAt":"2026-01-02T03:04:05Z"}
        """
        do {
            _ = try decodeModel(Bot.self, from: badJSON)
            Issue.record("Expected invalid date to throw")
        } catch {
            // DecodingError is expected.
        }
    }

    @Test func decodesSimpleModelsAndMessagePage() throws {
        let provider = try decodeModel(Provider.self, from: #"{"id":"local"}"#)
        #expect(provider == Provider(id: "local"))

        let health = try decodeModel(
            ServerHealth.self,
            from: #"{"status":"ok","version":"0.0.1","uptimeSeconds":12}"#
        )
        #expect(health == ServerHealth(status: "ok", version: "0.0.1", uptimeSeconds: 12))

        let chatJSON = """
        {"id":"c1","botId":"b1","title":"Main chat","createdAt":"2026-01-02T03:04:05Z","updatedAt":"2026-01-02T03:04:05Z"}
        """
        let chat = try decodeModel(Chat.self, from: chatJSON)
        let date = try Date.ISO8601FormatStyle(includingFractionalSeconds: false)
            .parse("2026-01-02T03:04:05Z")
        #expect(chat == Chat(
            id: "c1",
            botId: "b1",
            title: "Main chat",
            createdAt: date,
            updatedAt: date
        ))

        let pageJSON = """
        {"messages":[\(messageJSON)],"nextBefore":12}
        """
        let page = try decodeModel(MessagePage.self, from: pageJSON)
        let expected = try expectedMessage()
        #expect(page == MessagePage(messages: [expected], nextBefore: 12))

        let lastPage = try decodeModel(MessagePage.self, from: #"{"messages":[],"nextBefore":null}"#)
        #expect(lastPage == MessagePage(messages: [], nextBefore: nil))
    }

    @Test func decodesEveryTurnEvent() throws {
        let message = try expectedMessage()
        let failure = TurnFailure(code: "rate_limited", message: "Slow down.")

        let events: [(String, TurnEvent)] = [
            (
                "{\"type\":\"turn.started\",\"turnId\":\"t1\",\"chatId\":\"c1\",\"message\":\(messageJSON)}",
                .turnStarted(turnId: "t1", chatId: "c1", message: message)
            ),
            (
                "{\"type\":\"message.started\",\"turnId\":\"t1\",\"message\":\(messageJSON)}",
                .messageStarted(turnId: "t1", message: message)
            ),
            (
                #"{"type":"block.started","turnId":"t1","messageId":"m2","index":0,"block":{"type":"text","text":""}}"#,
                .blockStarted(turnId: "t1", messageId: "m2", index: 0, block: .text(""))
            ),
            (
                #"{"type":"block.delta","turnId":"t1","messageId":"m2","index":0,"delta":{"type":"text","text":"Hel"}}"#,
                .blockDelta(turnId: "t1", messageId: "m2", index: 0, text: "Hel")
            ),
            (
                #"{"type":"block.completed","turnId":"t1","messageId":"m2","index":0,"block":{"type":"text","text":"Hello"}}"#,
                .blockCompleted(turnId: "t1", messageId: "m2", index: 0, block: .text("Hello"))
            ),
            (
                "{\"type\":\"message.completed\",\"turnId\":\"t1\",\"message\":\(messageJSON)}",
                .messageCompleted(turnId: "t1", message: message)
            ),
            (
                "{\"type\":\"message.failed\",\"turnId\":\"t1\",\"message\":\(messageJSON),\"error\":{\"code\":\"rate_limited\",\"message\":\"Slow down.\"}}",
                .messageFailed(turnId: "t1", message: message, error: failure)
            ),
            (
                #"{"type":"turn.completed","turnId":"t1"}"#,
                .turnCompleted(turnId: "t1")
            ),
            (
                #"{"type":"turn.failed","turnId":"t1","error":{"code":"rate_limited","message":"Slow down."}}"#,
                .turnFailed(turnId: "t1", error: failure)
            ),
        ]

        for (json, expected) in events {
            let decoded = try decodeModel(TurnEvent.self, from: json)
            #expect(decoded == expected)
            if case .turnCompleted = expected {
                #expect(decoded.isTerminal)
            } else if case .turnFailed = expected {
                #expect(decoded.isTerminal)
            } else {
                #expect(!decoded.isTerminal)
            }
        }
    }

    @Test func decodesUnknownTurnEventsAndDeltaTypes() throws {
        let unknownEvent = try decodeModel(
            TurnEvent.self,
            from: #"{"type":"future.event","turnId":"t1"}"#
        )
        #expect(unknownEvent == .unknown(type: "future.event"))
        #expect(!unknownEvent.isTerminal)

        let unknownDelta = try decodeModel(
            TurnEvent.self,
            from: #"{"type":"block.delta","turnId":"t1","messageId":"m2","index":0,"delta":{"type":"json","value":1}}"#
        )
        #expect(unknownDelta == .unknown(type: "block.delta"))
        #expect(!unknownDelta.isTerminal)
    }
}
