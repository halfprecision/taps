import Foundation

/// The events of the task streams. Closing it only closes the connection; the
/// task keeps running on the server.
public struct TaskEventStream: AsyncSequence, Sendable {
    public typealias Element = TaskStreamEvent
    public typealias Iterator = DecodedEventIterator<TaskStreamEvent>

    private let chunks: AsyncThrowingStream<Data, any Error>
    private let cancelHandler: @Sendable () -> Void
    private let endsAtFinalEvent: Bool

    public init(_ response: StreamingResponse, endsAtFinalEvent: Bool) {
        self.chunks = response.chunks
        self.cancelHandler = response.cancel
        self.endsAtFinalEvent = endsAtFinalEvent
    }

    public func makeAsyncIterator() -> Iterator {
        return Iterator(
            chunks: chunks,
            cancelHandler: cancelHandler,
            endsAtTerminal: endsAtFinalEvent
        )
    }

    /// Closes the connection. The task keeps running on the server.
    public func stop() {
        cancelHandler()
    }
}
