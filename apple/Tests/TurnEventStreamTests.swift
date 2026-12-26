import Foundation
import Testing
@testable import TapsCore

private let userMessageJSON = #"{"id":"m1","chatId":"c1","turnId":"t1","seq":1,"role":"user","status":"complete","blocks":[{"type":"text","text":"Hello"}],"createdAt":"2023-11-14T22:13:20Z","completedAt":"2023-11-14T22:13:20Z"}"#
private let assistantStreamingJSON = #"{"id":"m2","chatId":"c1","turnId":"t1","seq":2,"role":"assistant","status":"streaming","blocks":[],"createdAt":"2023-11-14T22:13:20Z","completedAt":null}"#
private let assistantCompleteJSON = #"{"id":"m2","chatId":"c1","turnId":"t1","seq":2,"role":"assistant","status":"complete","blocks":[{"type":"text","text":"Hello"}],"createdAt":"2023-11-14T22:13:20Z","completedAt":"2023-11-14T22:13:21Z"}"#

private func sseEvent(id: Int, type: String, fields: String) -> String {
    "id: \(id)\nevent: \(type)\ndata: {\"type\":\"\(type)\",\(fields)}\n\n"
}

private func expectedUserMessage() -> Message {
    Message(
        id: "m1",
        chatId: "c1",
        turnId: "t1",
        seq: 1,
        role: .user,
        status: .complete,
        blocks: [.text("Hello")],
        createdAt: testDate(1700000000),
        completedAt: testDate(1700000000)
    )
}

private func expectedAssistantStreaming() -> Message {
    Message(
        id: "m2",
        chatId: "c1",
        turnId: "t1",
        seq: 2,
        role: .assistant,
        status: .streaming,
        blocks: [],
        createdAt: testDate(1700000000)
    )
}

private func expectedAssistantComplete() -> Message {
    Message(
        id: "m2",
        chatId: "c1",
        turnId: "t1",
        seq: 2,
        role: .assistant,
        status: .complete,
        blocks: [.text("Hello")],
        createdAt: testDate(1700000000),
        completedAt: testDate(1700000001)
    )
}

private let happyStreamText: String = [
    sseEvent(
        id: 1,
        type: "turn.started",
        fields: #""turnId":"t1","chatId":"c1","message":\#(userMessageJSON)"#
    ),
    sseEvent(
        id: 2,
        type: "message.started",
        fields: #""turnId":"t1","message":\#(assistantStreamingJSON)"#
    ),
    sseEvent(
        id: 3,
        type: "block.started",
        fields: #""turnId":"t1","messageId":"m2","index":0,"block":{"type":"text","text":""}"#
    ),
    sseEvent(
        id: 4,
        type: "block.delta",
        fields: #""turnId":"t1","messageId":"m2","index":0,"delta":{"type":"text","text":"Hel"}"#
    ),
    sseEvent(
        id: 5,
        type: "block.delta",
        fields: #""turnId":"t1","messageId":"m2","index":0,"delta":{"type":"text","text":"lo"}"#
    ),
    sseEvent(
        id: 6,
        type: "block.completed",
        fields: #""turnId":"t1","messageId":"m2","index":0,"block":{"type":"text","text":"Hello"}"#
    ),
    sseEvent(
        id: 7,
        type: "message.completed",
        fields: #""turnId":"t1","message":\#(assistantCompleteJSON)"#
    ),
    sseEvent(id: 8, type: "turn.completed", fields: #""turnId":"t1""#),
].joined()

private let happyEvents: [TurnEvent] = [
    .turnStarted(turnId: "t1", chatId: "c1", message: expectedUserMessage()),
    .messageStarted(turnId: "t1", message: expectedAssistantStreaming()),
    .blockStarted(turnId: "t1", messageId: "m2", index: 0, block: .text("")),
    .blockDelta(turnId: "t1", messageId: "m2", index: 0, text: "Hel"),
    .blockDelta(turnId: "t1", messageId: "m2", index: 0, text: "lo"),
    .blockCompleted(turnId: "t1", messageId: "m2", index: 0, block: .text("Hello")),
    .messageCompleted(turnId: "t1", message: expectedAssistantComplete()),
    .turnCompleted(turnId: "t1"),
]

struct TurnEventStreamTests {
    @Test func happyPathFromDocumentedExample() async throws {
        let recorder = CancelRecorder()
        let response = makeStreamingResponse(
            url: testURL(),
            chunks: [Data(happyStreamText.utf8)],
            cancel: { recorder.cancel() }
        )
        let stream = TurnEventStream(response)
        var received: [TurnEvent] = []
        var iterator = stream.makeAsyncIterator()
        while let event = try await iterator.next() {
            received.append(event)
        }
        let afterTerminal = try await iterator.next()
        #expect(afterTerminal == nil)
        #expect(received == happyEvents)
        #expect(recorder.wasCancelled)
    }

    @Test func endsAfterTurnFailedAndIgnoresLaterEvents() async throws {
        let recorder = CancelRecorder()
        let terminal = sseEvent(
            id: 1,
            type: "turn.failed",
            fields: #""turnId":"t1","error":{"code":"provider_error","message":"Boom"}"#
        )
        let later = sseEvent(
            id: 2,
            type: "message.started",
            fields: #""turnId":"t1","message":\#(assistantStreamingJSON)"#
        )
        let response = makeStreamingResponse(
            url: testURL(),
            chunks: [Data((terminal + later).utf8)],
            cancel: { recorder.cancel() }
        )
        let stream = TurnEventStream(response)
        var iterator = stream.makeAsyncIterator()

        let first = try await iterator.next()
        #expect(first == TurnEvent.turnFailed(
            turnId: "t1",
            error: TurnFailure(code: "provider_error", message: "Boom")
        ))
        let second = try await iterator.next()
        #expect(second == nil)
        let third = try await iterator.next()
        #expect(third == nil)
        #expect(recorder.wasCancelled)
    }

    @Test func cleanEndBeforeTerminalIsConnectionDropped() async throws {
        let delta = sseEvent(
            id: 1,
            type: "block.delta",
            fields: #""turnId":"t1","messageId":"m2","index":0,"delta":{"type":"text","text":"Hi"}"#
        )
        let stream = TurnEventStream(makeStreamingResponse(
            url: testURL(),
            chunks: [Data(delta.utf8)]
        ))
        var iterator = stream.makeAsyncIterator()
        let first = try await iterator.next()
        #expect(first == TurnEvent.blockDelta(turnId: "t1", messageId: "m2", index: 0, text: "Hi"))

        do {
            _ = try await iterator.next()
            Issue.record("Expected connectionDropped")
        } catch let error as TapsClientError {
            #expect(error == .connectionDropped)
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
        let afterThrow = try await iterator.next()
        #expect(afterThrow == nil)

        let emptyStream = TurnEventStream(makeStreamingResponse(url: testURL(), chunks: []))
        var emptyIterator = emptyStream.makeAsyncIterator()
        do {
            _ = try await emptyIterator.next()
            Issue.record("Expected connectionDropped for empty stream")
        } catch let error as TapsClientError {
            #expect(error == .connectionDropped)
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
    }

    @Test func networkErrorMidStreamIsConnectionDropped() async throws {
        let delta = sseEvent(
            id: 1,
            type: "block.delta",
            fields: #""turnId":"t1","messageId":"m2","index":0,"delta":{"type":"text","text":"Hi"}"#
        )
        let stream = TurnEventStream(makeStreamingResponse(
            url: testURL(),
            chunks: [Data(delta.utf8)],
            failure: URLError(.networkConnectionLost)
        ))
        var iterator = stream.makeAsyncIterator()
        let first = try await iterator.next()
        #expect(first == TurnEvent.blockDelta(turnId: "t1", messageId: "m2", index: 0, text: "Hi"))

        do {
            _ = try await iterator.next()
            Issue.record("Expected connectionDropped")
        } catch let error as TapsClientError {
            #expect(error == .connectionDropped)
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
    }

    @Test func undecodableDataCancelsAndThrowsInvalidResponse() async throws {
        let recorder = CancelRecorder()
        let stream = TurnEventStream(makeStreamingResponse(
            url: testURL(),
            chunks: [Data("data: not-json\n\n".utf8)],
            cancel: { recorder.cancel() }
        ))
        var iterator = stream.makeAsyncIterator()
        do {
            _ = try await iterator.next()
            Issue.record("Expected invalidResponse")
        } catch let error as TapsClientError {
            if case .invalidResponse = error {
                // Expected.
            } else {
                Issue.record("Unexpected error: \(error)")
            }
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
        #expect(recorder.wasCancelled)
        let afterThrow = try await iterator.next()
        #expect(afterThrow == nil)
    }

    @Test func skipsUnknownEventsAndUnknownDeltas() async throws {
        let unknownEvent = sseEvent(id: 1, type: "future.event", fields: #""value":1"#)
        let unknownDelta = sseEvent(
            id: 2,
            type: "block.delta",
            fields: #""turnId":"t1","messageId":"m2","index":0,"delta":{"type":"json","value":1}"#
        )
        let completed = sseEvent(id: 3, type: "turn.completed", fields: #""turnId":"t1""#)
        let stream = TurnEventStream(makeStreamingResponse(
            url: testURL(),
            chunks: [Data((unknownEvent + unknownDelta + completed).utf8)]
        ))
        var iterator = stream.makeAsyncIterator()
        let first = try await iterator.next()
        #expect(first == TurnEvent.turnCompleted(turnId: "t1"))
        let second = try await iterator.next()
        #expect(second == nil)
    }

    @Test func sendMessageBuildsStreamRequest() async throws {
        let address = try ServerAddress("http://example.test:8787")
        let completed = sseEvent(id: 1, type: "turn.completed", fields: #""turnId":"t1""#)
        let transport = ScriptedTransport(stream: { request in
            makeStreamingResponse(url: request.url, chunks: [Data(completed.utf8)])
        })
        let client = TapsClient(address: address, transport: transport)
        let stream = try await client.sendMessage(chatId: "c1", text: "  Hi there  ")
        var events: [TurnEvent] = []
        for try await event in stream {
            events.append(event)
        }
        #expect(events == [TurnEvent.turnCompleted(turnId: "t1")])

        let request = try #require(transport.requests.first)
        #expect(request.method == "POST")
        #expect(request.url.path == "/v1/chats/c1/messages")
        #expect(request.headers["Accept"] == "text/event-stream")
        #expect(request.headers["Content-Type"] == "application/json")
        #expect(request.timeoutInterval == 60)
        let body = try decodeJSONObject(request.body)
        #expect(body == ["text": .string("  Hi there  ")])
    }

    @Test func sendMessageRejectsWrongContentType() async throws {
        let address = try ServerAddress("http://example.test:8787")
        let recorder = CancelRecorder()
        let transport = ScriptedTransport(stream: { request in
            makeStreamingResponse(
                url: request.url,
                headers: ["Content-Type": "application/json"],
                chunks: [],
                cancel: { recorder.cancel() }
            )
        })
        let client = TapsClient(address: address, transport: transport)
        do {
            _ = try await client.sendMessage(chatId: "c1", text: "Hi")
            Issue.record("Expected invalidResponse")
        } catch let error as TapsClientError {
            if case .invalidResponse = error {
                // Expected.
            } else {
                Issue.record("Unexpected error: \(error)")
            }
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
        #expect(recorder.wasCancelled)
    }

    @Test func sendMessageMapsStreamErrorResponses() async throws {
        let address = try ServerAddress("http://example.test:8787")

        let conflictRecorder = CancelRecorder()
        let conflictTransport = ScriptedTransport(stream: { request in
            makeStreamingResponse(
                url: request.url,
                status: 409,
                headers: ["Content-Type": "application/json"],
                chunks: [Data(#"{"error":"turn_in_progress","message":"Busy."}"#.utf8)],
                cancel: { conflictRecorder.cancel() }
            )
        })
        let conflictClient = TapsClient(address: address, transport: conflictTransport)
        do {
            _ = try await conflictClient.sendMessage(chatId: "c1", text: "Hi")
            Issue.record("Expected turnInProgress")
        } catch let error as TapsClientError {
            #expect(error == .turnInProgress)
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
        #expect(conflictRecorder.wasCancelled)

        let tooLargeRecorder = CancelRecorder()
        let tooLargeTransport = ScriptedTransport(stream: { request in
            makeStreamingResponse(
                url: request.url,
                status: 413,
                chunks: [],
                cancel: { tooLargeRecorder.cancel() }
            )
        })
        let tooLargeClient = TapsClient(address: address, transport: tooLargeTransport)
        do {
            _ = try await tooLargeClient.sendMessage(chatId: "c1", text: "Hi")
            Issue.record("Expected server error")
        } catch let error as TapsClientError {
            #expect(error == .server(status: 413, code: nil, message: nil))
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
        #expect(tooLargeRecorder.wasCancelled)

        let offlineTransport = ScriptedTransport(stream: { _ in
            throw URLError(.cannotConnectToHost)
        })
        let offlineClient = TapsClient(address: address, transport: offlineTransport)
        do {
            _ = try await offlineClient.sendMessage(chatId: "c1", text: "Hi")
            Issue.record("Expected unreachable")
        } catch let error as TapsClientError {
            #expect(error == .unreachable(.cannotConnectToHost))
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
    }

    @Test func cancellingReadingTaskCancelsAndThrowsCancellationError() async {
        let (chunks, continuation) = AsyncThrowingStream<Data, any Error>.makeStream()
        let recorder = CancelRecorder()
        let response = StreamingResponse(
            response: makeHTTPResponse(
                url: testURL(),
                headers: ["Content-Type": "text/event-stream"]
            ),
            chunks: chunks,
            cancel: { recorder.cancel() }
        )
        let stream = TurnEventStream(response)
        let task = Task<Bool, Never> {
            var iterator = stream.makeAsyncIterator()
            do {
                _ = try await iterator.next()
                return false
            } catch is CancellationError {
                do {
                    let after = try await iterator.next()
                    return after == nil && recorder.wasCancelled
                } catch {
                    return false
                }
            } catch {
                return false
            }
        }
        await Task.yield()
        task.cancel()
        let result = await task.value
        continuation.finish()
        #expect(result)
        #expect(recorder.wasCancelled)
    }

    @Test func cancellingWhileWaitingForMoreThrowsCancellationError() async {
        let (chunks, continuation) = AsyncThrowingStream<Data, any Error>.makeStream()
        let (started, startedContinuation) = AsyncStream<Void>.makeStream()
        let recorder = CancelRecorder()
        let stream = TurnEventStream(StreamingResponse(
            response: makeHTTPResponse(url: testURL()),
            chunks: chunks,
            cancel: { recorder.cancel() }
        ))
        continuation.yield(Data(sseEvent(
            id: 1,
            type: "message.started",
            fields: #""turnId":"t1","message":\#(assistantStreamingJSON)"#
        ).utf8))
        let task = Task<Bool, Never> {
            do {
                for try await _ in stream {
                    startedContinuation.yield()
                }
                return false
            } catch {
                return error is CancellationError
            }
        }
        for await _ in started {
            break
        }
        task.cancel()
        let threwCancellation = await task.value
        #expect(threwCancellation)
        #expect(recorder.wasCancelled)
        continuation.finish()
    }

    @Test func stoppedConnectionIsCancellationNotADrop() async {
        let (chunks, continuation) = AsyncThrowingStream<Data, any Error>.makeStream()
        let stream = TurnEventStream(StreamingResponse(
            response: makeHTTPResponse(url: testURL()),
            chunks: chunks,
            cancel: { continuation.finish(throwing: CancellationError()) }
        ))
        stream.stop()
        await #expect(throws: CancellationError.self) {
            for try await _ in stream {}
        }
    }

    @Test func stopCallsCancel() {
        let recorder = CancelRecorder()
        let stream = TurnEventStream(makeStreamingResponse(
            url: testURL(),
            cancel: { recorder.cancel() }
        ))
        stream.stop()
        #expect(recorder.wasCancelled)
    }
}
