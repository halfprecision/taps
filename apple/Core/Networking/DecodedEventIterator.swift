import Foundation

public protocol StreamedEvent: Decodable, Sendable {
    var isTerminal: Bool { get }
    var isUnknown: Bool { get }
}

public struct DecodedEventIterator<Event: StreamedEvent>: AsyncIteratorProtocol {
    private var source: AsyncThrowingStream<Data, any Error>.Iterator
    private let cancelHandler: @Sendable () -> Void
    private let endsAtTerminal: Bool
    private var parser = EventStreamParser()
    private var pending: [Event] = []
    private var finished = false
    private var terminalReturned = false

    public init(
        chunks: AsyncThrowingStream<Data, any Error>,
        cancelHandler: @escaping @Sendable () -> Void,
        endsAtTerminal: Bool
    ) {
        self.source = chunks.makeAsyncIterator()
        self.cancelHandler = cancelHandler
        self.endsAtTerminal = endsAtTerminal
    }

    public mutating func next() async throws -> Event? {
        if finished {
            return nil
        }
        if endsAtTerminal && terminalReturned {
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
                if endsAtTerminal && event.isTerminal {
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
                let event: Event
                do {
                    event = try JSONCoding.makeDecoder().decode(
                        Event.self,
                        from: Data(serverEvent.data.utf8)
                    )
                } catch {
                    finished = true
                    cancelHandler()
                    throw TapsClientError.invalidResponse("The event stream contained invalid data.")
                }
                if event.isUnknown {
                    continue
                }
                pending.append(event)
                if endsAtTerminal && event.isTerminal {
                    break
                }
            }
        }
    }
}

extension TurnEvent: StreamedEvent {
    public var isUnknown: Bool {
        if case .unknown = self {
            return true
        }
        return false
    }
}

extension TaskStreamEvent: StreamedEvent {
    public var isUnknown: Bool {
        if case .unknown = self {
            return true
        }
        return false
    }
}
