import Foundation

/// The events of one running turn. Iterate once. Cancelling the task that
/// reads the stream stops the turn on the server, because closing the
/// connection is the only way to stop a turn.
public struct TurnEventStream: AsyncSequence, Sendable {
    public typealias Element = TurnEvent
    public typealias Iterator = DecodedEventIterator<TurnEvent>

    private let chunks: AsyncThrowingStream<Data, any Error>
    private let cancelHandler: @Sendable () -> Void

    public init(_ response: StreamingResponse) {
        self.chunks = response.chunks
        self.cancelHandler = response.cancel
    }

    public func makeAsyncIterator() -> Iterator {
        return Iterator(
            chunks: chunks,
            cancelHandler: cancelHandler,
            endsAtTerminal: true
        )
    }

    /// Closes the connection, which stops the turn on the server.
    public func stop() {
        cancelHandler()
    }
}
