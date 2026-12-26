import Foundation

public protocol HTTPTransport: Sendable {
    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse)
    func stream(for request: URLRequest) async throws -> StreamingResponse
}

public struct StreamingResponse: Sendable {
    public let response: HTTPURLResponse
    public let chunks: AsyncThrowingStream<Data, any Error>
    /// Closes the connection. Safe to call more than once.
    public let cancel: @Sendable () -> Void

    public init(
        response: HTTPURLResponse,
        chunks: AsyncThrowingStream<Data, any Error>,
        cancel: @escaping @Sendable () -> Void
    ) {
        self.response = response
        self.chunks = chunks
        self.cancel = cancel
    }
}

public struct URLSessionTransport: HTTPTransport {
    private let session: URLSession

    public init(configuration: URLSessionConfiguration = .ephemeral) {
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.urlCache = nil
        self.session = URLSession(configuration: configuration)
    }

    public func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw URLError(.badServerResponse)
            }
            return (data, http)
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        }
    }

    public func stream(for request: URLRequest) async throws -> StreamingResponse {
        let pair: (URLSession.AsyncBytes, URLResponse)
        do {
            pair = try await session.bytes(for: request)
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        }
        let bytes = pair.0
        let response = pair.1
        guard let http = response as? HTTPURLResponse else {
            bytes.task.cancel()
            throw URLError(.badServerResponse)
        }

        let dataTask = bytes.task
        let (stream, continuation) = AsyncThrowingStream<Data, any Error>.makeStream()
        let task = Task {
            var buffer = Data()
            buffer.reserveCapacity(4096)
            do {
                for try await byte in bytes {
                    buffer.append(byte)
                    if byte == 0x0A || buffer.count >= 4096 {
                        continuation.yield(buffer)
                        buffer = Data()
                        buffer.reserveCapacity(4096)
                    }
                }
                try Task.checkCancellation()
                if !buffer.isEmpty {
                    continuation.yield(buffer)
                }
                continuation.finish()
            } catch let error as URLError where error.code == .cancelled {
                continuation.finish(throwing: CancellationError())
            } catch {
                continuation.finish(throwing: error)
            }
        }
        let cancel: @Sendable () -> Void = {
            task.cancel()
            dataTask.cancel()
        }
        continuation.onTermination = { _ in
            cancel()
        }
        return StreamingResponse(response: http, chunks: stream, cancel: cancel)
    }
}
