import Foundation

public struct ServerSentEvent: Equatable, Sendable {
    public let id: String?
    public let event: String
    public let data: String

    public init(id: String? = nil, event: String, data: String) {
        self.id = id
        self.event = event
        self.data = data
    }
}

/// An incremental Server-Sent Events parser. Chunks may end anywhere, even inside
/// a character. An unfinished event at the end of the stream is never returned.
public struct EventStreamParser: Sendable {
    private var lineBytes: [UInt8] = []
    private var skipNextLineFeed = false
    private var isFirstLine = true
    private var eventName = ""
    private var dataLines: [String] = []
    private var hasData = false
    private var lastEventID: String?

    public init() {}

    public mutating func append(_ chunk: Data) -> [ServerSentEvent] {
        var events: [ServerSentEvent] = []
        for byte in chunk {
            if skipNextLineFeed {
                skipNextLineFeed = false
                if byte == 0x0A {
                    continue
                }
            }
            switch byte {
            case 0x0A:
                processLine(into: &events)
            case 0x0D:
                processLine(into: &events)
                skipNextLineFeed = true
            default:
                lineBytes.append(byte)
            }
        }
        return events
    }

    /// Splits on bytes, because a character can merge a colon with what follows it.
    private mutating func processLine(into events: inout [ServerSentEvent]) {
        var line = lineBytes[...]
        if isFirstLine {
            isFirstLine = false
            if line.starts(with: [0xEF, 0xBB, 0xBF]) {
                line = line.dropFirst(3)
            }
        }
        defer {
            lineBytes.removeAll(keepingCapacity: true)
        }
        if line.isEmpty {
            dispatch(into: &events)
            return
        }
        guard let colon = line.firstIndex(of: 0x3A) else {
            handle(field: String(decoding: line, as: UTF8.self), value: "")
            return
        }
        // A line that starts with a colon is a comment.
        if colon == line.startIndex {
            return
        }
        var value = line[line.index(after: colon)...]
        if value.first == 0x20 {
            value = value.dropFirst()
        }
        handle(
            field: String(decoding: line[..<colon], as: UTF8.self),
            value: String(decoding: value, as: UTF8.self)
        )
    }

    private mutating func handle(field: String, value: String) {
        switch field {
        case "data":
            dataLines.append(value)
            hasData = true
        case "event":
            eventName = value
        case "id":
            if !value.contains("\u{0}") {
                lastEventID = value
            }
        default:
            break
        }
    }

    private mutating func dispatch(into events: inout [ServerSentEvent]) {
        defer {
            eventName = ""
            dataLines.removeAll(keepingCapacity: true)
            hasData = false
        }
        guard hasData else {
            return
        }
        let name = eventName.isEmpty ? "message" : eventName
        let event = ServerSentEvent(
            id: lastEventID,
            event: name,
            data: dataLines.joined(separator: "\n")
        )
        events.append(event)
    }
}
