import Foundation

/// The events of one running turn. Iterate once. Cancelling the task that
/// reads the stream stops the turn on the server, because closing the
/// connection is the only way to stop a turn.
public struct TurnEventStream: AsyncSequence, Sendable {
    public typealias Element = TurnEvent

    private let chunks: AsyncThrowingStream<Data, any Error>
    private let cancelHandler: @Sendable () -> Void

    public init(_ response: StreamingResponse) {
        self.chunks = response.chunks
        self.cancelHandler = response.cancel
    }

    public func makeAsyncIterator() -> Iterator {
        Iterator(chunks: chunks, cancelHandler: cancelHandler)
    }

    /// Closes the connection, which stops the turn on the server.
    public func stop() {
        cancelHandler()
    }

    public struct Iterator: AsyncIteratorProtocol {
        private var source: AsyncThrowingStream<Data, any Error>.Iterator
        private let cancelHandler: @Sendable () -> Void
        private var parser = EventStreamParser()
        private var pending: [TurnEvent] = []
        private var finished = false
        private var terminalReturned = false

        init(chunks: AsyncThrowingStream<Data, any Error>, cancelHandler: @escaping @Sendable () -> Void) {
            self.source = chunks.makeAsyncIterator()
            self.cancelHandler = cancelHandler
        }

        public mutating func next() async throws -> TurnEvent? {
            if finished {
                return nil
            }
            if terminalReturned {
                finished = true
                cancelHandler()
                return nil
            }
            if Task.isCancelled {
                finished = true
                cancelHandler()
                throw CancellationError()
            }
            while true {
                if !pending.isEmpty {
                    let event = pending.removeFirst()
                    if event.isTerminal {
                        terminalReturned = true
                        pending.removeAll()
                    }
                    return event
                }
                let chunk: Data?
                do {
                    chunk = try await source.next()
                } catch {
                    finished = true
                    // Either the reading task was cancelled or `stop()` was called.
                    if Task.isCancelled || error is CancellationError {
                        cancelHandler()
                        throw CancellationError()
                    }
                    throw TapsClientError.connectionDropped
                }
                if Task.isCancelled {
                    finished = true
                    cancelHandler()
                    throw CancellationError()
                }
                guard let chunk else {
                    finished = true
                    throw TapsClientError.connectionDropped
                }
                let serverEvents = parser.append(chunk)
                for serverEvent in serverEvents {
                    let event: TurnEvent
                    do {
                        event = try JSONCoding.makeDecoder().decode(
                            TurnEvent.self,
                            from: Data(serverEvent.data.utf8)
                        )
                    } catch {
                        finished = true
                        cancelHandler()
                        throw TapsClientError.invalidResponse("The event stream contained invalid data.")
                    }
                    if case .unknown = event {
                        continue
                    }
                    pending.append(event)
                    if event.isTerminal {
                        break
                    }
                }
            }
        }
    }
}
