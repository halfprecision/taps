import Foundation
import Synchronization
@testable import TapsCore

struct RecordedRequest: Sendable {
    let method: String
    let url: URL
    let headers: [String: String]
    let body: Data
    let timeoutInterval: TimeInterval

    init(_ request: URLRequest) {
        self.method = request.httpMethod ?? "GET"
        self.url = request.url ?? URL(fileURLWithPath: "/")
        self.headers = request.allHTTPHeaderFields ?? [:]
        self.body = request.httpBody ?? Data()
        self.timeoutInterval = request.timeoutInterval
    }
}

final class ScriptedTransport: HTTPTransport {
    typealias DataHandler = @Sendable (RecordedRequest) throws -> (Data, HTTPURLResponse)
    typealias StreamHandler = @Sendable (RecordedRequest) throws -> StreamingResponse

    private struct State: Sendable {
        var requests: [RecordedRequest] = []
        var dataHandler: DataHandler?
        var streamHandler: StreamHandler?
    }

    private let state: Mutex<State>

    init(data: DataHandler? = nil, stream: StreamHandler? = nil) {
        self.state = Mutex(State(requests: [], dataHandler: data, streamHandler: stream))
    }

    var requests: [RecordedRequest] {
        state.withLock { $0.requests }
    }

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let recorded = RecordedRequest(request)
        let handler = state.withLock { state -> DataHandler? in
            state.requests.append(recorded)
            return state.dataHandler
        }
        guard let handler else {
            throw URLError(.unsupportedURL)
        }
        return try handler(recorded)
    }

    func stream(for request: URLRequest) async throws -> StreamingResponse {
        let recorded = RecordedRequest(request)
        let handler = state.withLock { state -> StreamHandler? in
            state.requests.append(recorded)
            return state.streamHandler
        }
        guard let handler else {
            throw URLError(.unsupportedURL)
        }
        return try handler(recorded)
    }
}

final class CancelRecorder: Sendable {
    private let state = Mutex(0)

    func cancel() {
        state.withLock { $0 += 1 }
    }

    var count: Int {
        state.withLock { $0 }
    }

    var wasCancelled: Bool {
        count > 0
    }
}

func makeHTTPResponse(
    url: URL,
    status: Int = 200,
    headers: [String: String] = [:]
) -> HTTPURLResponse {
    guard let response = HTTPURLResponse(
        url: url,
        statusCode: status,
        httpVersion: "HTTP/1.1",
        headerFields: headers
    ) else {
        preconditionFailure("Could not create an HTTP response.")
    }
    return response
}

func makeStreamingResponse(
    url: URL,
    status: Int = 200,
    headers: [String: String] = ["Content-Type": "text/event-stream; charset=utf-8"],
    chunks: [Data] = [],
    failure: URLError? = nil,
    cancel: @escaping @Sendable () -> Void = {}
) -> StreamingResponse {
    let (stream, continuation) = AsyncThrowingStream<Data, any Error>.makeStream()
    for chunk in chunks {
        continuation.yield(chunk)
    }
    if let failure {
        continuation.finish(throwing: failure)
    } else {
        continuation.finish()
    }
    return StreamingResponse(
        response: makeHTTPResponse(url: url, status: status, headers: headers),
        chunks: stream,
        cancel: cancel
    )
}

func decodeModel<T: Decodable>(_ type: T.Type, from json: String) throws -> T {
    try JSONCoding.makeDecoder().decode(type, from: Data(json.utf8))
}

func decodeJSONObject(_ data: Data) throws -> [String: JSONValue] {
    try JSONDecoder().decode([String: JSONValue].self, from: data)
}

func testDate(_ seconds: TimeInterval) -> Date {
    Date(timeIntervalSince1970: seconds)
}

func testURL(_ path: String = "/v1/chats/c1/messages") -> URL {
    guard let url = URL(string: "http://localhost:8787\(path)") else {
        preconditionFailure("Invalid test URL.")
    }
    return url
}
